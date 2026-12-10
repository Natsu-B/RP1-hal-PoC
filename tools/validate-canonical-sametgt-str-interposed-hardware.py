#!/usr/bin/env python3
from __future__ import annotations

import argparse
import importlib.util
import json
import re
import sys
import tempfile
from pathlib import Path


sys.dont_write_bytecode = True

SHA_LINE = re.compile(r"^([0-9a-f]{64}) [ *](.+)$")
MARKERS = {"ZERO": 401, "FAIL": 417, "SFX": 425, "SPLIT": 433, "PRES": 449, "PRECHECK_FAIL": 449}
EXPECTED_EVENTS = 100
RC = {"ZERO": 0, "FAIL": 0, "SFX": 0, "INVALID": 1, "SPLIT": 81, "PRES": 81, "PRECHECK_FAIL": 81}


def require(ok: bool, msg: str) -> None:
    if not ok:
        raise ValueError(msg)


def load_record_validator():
    path = Path(__file__).with_name("validate-canonical-sametgt-str-interposed-record.py")
    spec = importlib.util.spec_from_file_location("exc1_record_validator", path)
    require(spec is not None and spec.loader is not None, "record validator import failed")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def read(path: Path) -> str:
    require(path.is_file() and not path.is_symlink() and path.stat().st_size > 0, f"missing evidence: {path}")
    return path.read_text(errors="replace")


def sha_rows(path: Path) -> list[tuple[str, str]]:
    rows = []
    for line in path.read_text().splitlines():
        match = SHA_LINE.fullmatch(line)
        require(match is not None, f"malformed SHA line in {path.name}")
        rows.append((Path(match.group(2)).name, match.group(1)))
    return rows


def check_expected_hashes(run: Path, rp1_sha256: str | None, kernel_sha256: str | None) -> None:
    expected = {k: v for k, v in (("RP1.elf", rp1_sha256), ("kernel_2712.img", kernel_sha256)) if v}
    if not expected:
        return
    manifests = [path for name in ("selected-inputs.sha256", "tftp-deployed.sha256") if (path := run / name).exists()]
    require(manifests, "expected hashes provided but no staged hash metadata found")
    for name, expected_sha in expected.items():
        require(any((name, expected_sha) in sha_rows(manifest) for manifest in manifests), f"expected staged hash not found for {name}")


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


def validate_gpio(run: Path, classification: str) -> None:
    values = status_values(read(run / "debug-run" / "esp32-status-after.txt"))
    require(values.get("trace_count") == EXPECTED_EVENTS, "GPIO trace_count is not 100")
    require(values.get("gpio_edges") == EXPECTED_EVENTS, "GPIO gpio_edges is not 100")
    require(values.get("overflow") == 0, "GPIO trace overflowed")
    require(values.get("i2c_rx") == 0 and values.get("i2c_bytes") == 0, "I2C counters changed")
    events = json.loads(read(run / "debug-run" / "esp32-trace.json"))
    require(isinstance(events, list) and len(events) == EXPECTED_EVENTS, "GPIO trace must contain 100 events")
    previous_ts = -1
    for sequence, event in enumerate(events, 1):
        require(event.get("seq") == sequence, "GPIO sequence gap")
        require(event.get("source") == "gpio25", "GPIO source is not gpio25")
        timestamp = event.get("timestamp_us")
        require(isinstance(timestamp, int) and timestamp > previous_ts, "GPIO timestamp is not increasing")
        previous_ts = timestamp
        want_rising = sequence % 2 == 1
        require(event.get("edge") == ("rising" if want_rising else "falling"), "GPIO edge alternation mismatch")
        require(event.get("level") == (1 if want_rising else 0), "GPIO level alternation mismatch")
    require(events[-1].get("level") == 0, "GPIO final level is not low")
    calibration = events[-3]["timestamp_us"] - events[-4]["timestamp_us"]
    decision = events[-1]["timestamp_us"] - events[-2]["timestamp_us"]
    require(calibration > 0 and decision > 0, "GPIO terminal pulse timing is not positive")
    observed = round((decision / calibration) * 360)
    require(observed == MARKERS[classification], f"GPIO marker {observed} != {MARKERS[classification]}")


def validate(mode: str, run: Path, rp1_sha256: str | None = None, kernel_sha256: str | None = None) -> str:
    require(mode in {"commissioning", "run-01", "run-02"}, "bad mode")
    text = "\n".join(re.sub(r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:Z|[+-]\d{2}:?\d{2}) ", "", line) for line in read(run / "uart10.log").splitlines())
    for pattern in ("[RP1NOTE] valid", "[RP1BOOT] proc0 started", "result=success", "link_up=true", "ep_id=0x00011de4", "bar2_cpu=0x1f00400000 size=0x10000"):
        require(pattern in text, f"missing health marker: {pattern}")
    check_expected_hashes(run, rp1_sha256, kernel_sha256)
    record = load_record_validator()
    classification = str(record.decode(record.parse(text))["classification"])
    validate_gpio(run, classification)
    return classification


def gpio_events(width: int) -> list[dict[str, object]]:
    events = []
    for seq in range(1, 101):
        rising = seq % 2 == 1
        events.append({"seq": seq, "timestamp_us": seq * 10, "source": "gpio25", "edge": "rising" if rising else "falling", "level": 1 if rising else 0})
    events[-4]["timestamp_us"] = 1_000_000
    events[-3]["timestamp_us"] = 1_100_800
    events[-2]["timestamp_us"] = 2_000_000
    events[-1]["timestamp_us"] = 2_000_000 + width
    return events


def write_run(run: Path, text: str, marker: int) -> None:
    (run / "debug-run").mkdir(parents=True, exist_ok=True)
    health = "\n".join((
        "[RP1NOTE] valid: owner_rp1=0x343 owner_linux=0x3c owner_disabled=0x80 mailbox=0x1 version_kind=0",
        "[RP1BOOT] proc0 started",
        "[RP1PCIE:post-rp1-reload-reinit] attempt=0 result=success",
        "[RP1PCIE:post-rp1-reload-reinit] root status=0x0003e0b0 link_up=true",
        "[RP1PCIE:post-rp1-reload-reinit] ep_id=0x00011de4",
        "[RP1PCIE:post-rp1-reload-reinit] bar2_cpu=0x1f00400000 size=0x10000",
    ))
    (run / "uart10.log").write_text(health + "\n" + text)
    (run / "selected-inputs.sha256").write_text(f"{'a' * 64}  /tmp/RP1.elf\n{'b' * 64}  /tmp/kernel_2712.img\n")
    (run / "debug-run" / "esp32-trace.json").write_text(json.dumps(gpio_events(marker * 280)))
    (run / "debug-run" / "esp32-status-after.txt").write_text("trace_count=100 overflow=0 gpio_edges=100 i2c_rx=0 i2c_bytes=0\n")


def selftest() -> None:
    record = load_record_validator()
    with tempfile.TemporaryDirectory() as directory:
        run = Path(directory)
        for kind, marker, want in (("zero", 401, "ZERO"), ("fail", 417, "FAIL"), ("sfx", 425, "SFX")):
            write_run(run, record.dump_words(record.fixture(kind)), marker)
            require(validate("run-01", run, "a" * 64, "b" * 64) == want, f"{want} rejected")
        for kind, marker in (("split", 433), ("pres", 449), ("pflt", 449)):
            write_run(run, record.dump_words(record.fixture(kind)), marker)
            classification = validate("run-01", run, "a" * 64, "b" * 64)
            require(classification in {"SPLIT", "PRES", "PRECHECK_FAIL"} and RC[classification] != 0, f"{classification} was admitted")
        require(len({MARKERS["ZERO"], MARKERS["FAIL"], MARKERS["SFX"]}) == 3, "admitted markers are not unique")
        write_run(run, record.dump_words(record.fixture()), 401)
        try:
            validate("run-01", run, "0" * 64, "b" * 64)
        except ValueError:
            pass
        else:
            raise AssertionError("mismatched RP1 hash accepted")
        for label, mutate in {
            "wrong source": lambda e: e[0].update(source="gpio24"),
            "seq gap": lambda e: e[49].update(seq=51),
            "nonmonotonic timestamp": lambda e: e[10].update(timestamp_us=e[9]["timestamp_us"]),
            "duplicate edge": lambda e: e[1].update(edge="rising", level=1),
            "wrong final level": lambda e: e[-1].update(level=1),
        }.items():
            write_run(run, record.dump_words(record.fixture()), 401)
            trace = run / "debug-run" / "esp32-trace.json"
            events = json.loads(trace.read_text())
            mutate(events)
            trace.write_text(json.dumps(events))
            try:
                validate("run-01", run, "a" * 64, "b" * 64)
            except ValueError:
                continue
            raise AssertionError(f"{label} fixture accepted")


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", nargs="?")
    parser.add_argument("run_dir", nargs="?", type=Path)
    parser.add_argument("--expected-rp1-sha256")
    parser.add_argument("--expected-kernel-sha256")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args(argv)
    try:
        if args.self_test:
            selftest()
            print("result=pass validation=exc1-hardware selftest=pass")
            return 0
        require(args.mode and args.run_dir, "usage: MODE RUN_DIR")
        classification = validate(args.mode, args.run_dir, args.expected_rp1_sha256, args.expected_kernel_sha256)
        result = "pass" if classification in {"ZERO", "FAIL", "SFX"} else "deauthorized"
        print(f"result={result} validation=exc1-hardware status=EXC1_{classification}")
        return RC[classification]
    except Exception as error:
        print(f"result=fail validation=exc1-hardware reason={error}", file=sys.stderr)
        return RC["INVALID"]


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
