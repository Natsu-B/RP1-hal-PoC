#!/usr/bin/env python3
"""Baseline validator with strict GPIO25 96-edge external liveness evidence."""

from __future__ import annotations

import argparse
import json
import re
import tempfile
from pathlib import Path


STAMP = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:Z|[+-]\d{2}:?\d{2}) ")
EXPECTED_EVENTS = 96


def require(ok: bool, message: str) -> None:
    if not ok:
        raise ValueError(message)


def read(path: Path) -> str:
    require(path.is_file() and not path.is_symlink() and path.stat().st_size > 0, f"missing evidence: {path}")
    return path.read_text(errors="replace")


def payload(text: str) -> str:
    return "\n".join(STAMP.sub("", line, count=1) for line in text.splitlines())


def one(pattern: str, text: str, label: str) -> None:
    matches = list(re.finditer(pattern, text, re.MULTILINE))
    require(len(matches) == 1, f"{label}: expected one match, got {len(matches)}")


def status_values(text: str) -> dict[str, int]:
    lines = [line.strip() for line in text.splitlines() if line.strip().startswith("trace_count=")]
    require(len(lines) == 1, f"GPIO trace: expected one status line, got {len(lines)}")
    values: dict[str, int] = {}
    for token in lines[0].split():
        require(token.count("=") == 1, f"GPIO trace: malformed token {token!r}")
        key, value = token.split("=", 1)
        require(key not in values and re.fullmatch(r"(?:0x[0-9a-fA-F]+|[0-9]+)", value), f"GPIO trace: bad {key}")
        values[key] = int(value, 0)
    return values


def validate_gpio(status: str, trace_json: str) -> tuple[int, int, int]:
    values = status_values(status)
    require(values.get("trace_count") == EXPECTED_EVENTS, "GPIO trace_count is not 96")
    require(values.get("gpio_edges") == EXPECTED_EVENTS, "GPIO gpio_edges is not 96")
    require(values.get("overflow") == 0, "GPIO trace overflowed")
    require(values.get("i2c_rx") == 0 and values.get("i2c_bytes") == 0, "I2C counters changed")
    events = json.loads(trace_json)
    require(isinstance(events, list) and len(events) == EXPECTED_EVENTS, "GPIO JSON event count is not 96")
    rising = falling = 0
    previous_ts = -1
    for sequence, event in enumerate(events, 1):
        require(event.get("seq") == sequence, "GPIO sequence gap")
        require(event.get("source") == "gpio25", "GPIO source is not gpio25")
        timestamp = event.get("timestamp_us")
        require(isinstance(timestamp, int) and timestamp > previous_ts, "GPIO timestamp is not increasing")
        previous_ts = timestamp
        want_rising = sequence % 2 == 1
        want_edge = "rising" if want_rising else "falling"
        require(event.get("edge") == want_edge, "GPIO edge alternation mismatch")
        if "level" in event:
            require(event.get("level") == (1 if want_rising else 0), "GPIO level alternation mismatch")
        rising += int(want_rising)
        falling += int(not want_rising)
    require(rising == 48 and falling == 48, "GPIO rising/falling count mismatch")
    return EXPECTED_EVENTS, rising, falling


def validate(uart10: Path, esp32_status: Path, esp32_trace: Path) -> tuple[int, int, int]:
    text = payload(read(uart10))
    one(r"^\[RP1PCIE:pre-rp1-reload\] root .*\blink_up=true\b.*$", text, "initial link")
    one(r"^\[RP1PCIE:pre-rp1-reload\] ep_id=0x00011de4\b.*$", text, "endpoint ID")
    one(r"^\[RP1PCIE:post-rp1-reload-reinit\] attempt=0 result=success$", text, "full RP1 init")
    one(r"^\[RP1PCIE:post-rp1-reload-reinit\] bar2_cpu=0x1f00400000 size=0x10000$", text, "BAR2")
    return validate_gpio(read(esp32_status), read(esp32_trace))


def fixture_events(
    count: int = EXPECTED_EVENTS,
    *,
    source: str = "gpio25",
    nonalternating: bool = False,
    wrong_rise_fall: bool = False,
) -> list[dict[str, object]]:
    events = []
    for sequence in range(1, count + 1):
        rising = sequence % 2 == 1
        edge = "rising" if rising else "falling"
        if nonalternating and sequence == 2:
            edge = "rising"
        if wrong_rise_fall and sequence == 1:
            edge = "falling"
        events.append({"seq": sequence, "timestamp_us": sequence * 1000, "source": source, "edge": edge, "level": 1 if edge == "rising" else 0})
    return events


def write_fixture(
    run: Path,
    *,
    count: int = EXPECTED_EVENTS,
    source: str = "gpio25",
    status_edges: int = EXPECTED_EVENTS,
    nonalternating: bool = False,
    wrong_rise_fall: bool = False,
) -> None:
    run.mkdir(parents=True, exist_ok=True)
    (run / "uart10.log").write_text("\n".join((
        "[RP1PCIE:pre-rp1-reload] root status=0x0003e0b0 link_up=true",
        "[RP1PCIE:pre-rp1-reload] ep_id=0x00011de4",
        "[RP1PCIE:post-rp1-reload-reinit] attempt=0 result=success",
        "[RP1PCIE:post-rp1-reload-reinit] bar2_cpu=0x1f00400000 size=0x10000",
    )))
    (run / "esp32-status-after.txt").write_text(f"trace_count={count} overflow=0 gpio_edges={status_edges} i2c_rx=0 i2c_bytes=0\n")
    (run / "esp32-trace.json").write_text(json.dumps(fixture_events(count, source=source, nonalternating=nonalternating, wrong_rise_fall=wrong_rise_fall)))


def selftest() -> None:
    with tempfile.TemporaryDirectory() as directory:
        run = Path(directory)
        write_fixture(run)
        assert validate(run / "uart10.log", run / "esp32-status-after.txt", run / "esp32-trace.json") == (96, 48, 48)
        for label, kwargs in {
            "wrong total": {"count": 94, "status_edges": 94},
            "wrong rise/fall": {"wrong_rise_fall": True},
            "wrong source": {"source": "gpio24"},
            "nonalternating": {"nonalternating": True},
            "wrong edge count": {"status_edges": 94},
        }.items():
            write_fixture(run, **kwargs)
            try:
                validate(run / "uart10.log", run / "esp32-status-after.txt", run / "esp32-trace.json")
            except ValueError:
                continue
            raise AssertionError(f"{label} fixture accepted")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--baseline", nargs=3, metavar=("UART10", "ESP32_STATUS", "ESP32_TRACE"))
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    try:
        if args.self_test:
            selftest()
            print("result=pass validation=baseline-gpio96 selftest=pass")
            return 0
        require(args.baseline is not None, "usage: --baseline UART10 ESP32_STATUS ESP32_TRACE")
        count, rising, falling = validate(*(Path(path) for path in args.baseline))
        print(f"result=pass validation=baseline gpio25_events={count} rising={rising} falling={falling}")
        return 0
    except Exception as error:
        print(f"result=fail validation=baseline reason={error}")
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
