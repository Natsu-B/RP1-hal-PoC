#!/usr/bin/env python3
"""Fail-closed Phase 11 I2C1 STOP_DET local-NVIC candidate validator."""

from __future__ import annotations

import json
import re
import struct
import sys
import tempfile
from pathlib import Path


STAMP = re.compile(rb"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:[+-]\d{4}|Z)?[ \t]+")
FATAL = re.compile(
    rb"Kernel panic|\bpanic:|\bOops\b|\bBUG\b|Call trace|Unable to handle|"
    rb"watchdog[^\n]*(?:lockup|reset|panic|timeout(?! of [0-9])|fail)|"
    rb"\b(?:HardFault|MemManage|BusFault|UsageFault|SecureFault)\b|Unhandled exception|"
    rb"assert(?:ion)?(?: failed|:)|RP1FW_[A-Z0-9_]*FAIL|"
    rb"(?:RP1|I2C1?|IRQ8?|NVIC)[^\n]{0,80}\bFAIL(?:ED)?\b|"
    rb"RP1 not found|PCIe timeout|hash mismatch|bootloader failed",
    re.I,
)
READ = re.compile(
    rb"\[RP1PLLRESULT:post-rp1-reload-reinit\+500ms\] addr=(0x2000fc[0-3]0) "
    rb"result=Ok\(\(\)\) data=\[([0-9a-fA-F]{2}(?:, [0-9a-fA-F]{2}){15})\]"
)
GDB_HEAD = re.compile(
    rb"\[RP1GDB\] probe post-rp1-reload-reinit\+500ms mailbox=Ok\(\(\)\) "
    rb"head=\[([0-9a-fA-F]{2}(?:, [0-9a-fA-F]{2}){15})\]"
)
STATUS = re.compile(
    rb"trace_count=(\d+) overflow=(\d+) gpio_edges=(\d+) "
    rb"i2c_rx=(\d+) i2c_bytes=(\d+)"
)
ANSI = re.compile(rb"\x1b\[[0-9;]*m")
UPTIME = rb"\[\s*[0-9]+\.[0-9]+\] "

MAGIC = 0x31513149
PASS = 1
FAIL_TIMEOUT = 0x304
VECTOR_INDEX = 24
TRANSFER_WITNESS = 0x8249142D
I2C_PACK_MASK = 0x00071333
I2C_KNOWN_MASK = 0x00001333
ROUTE_PACK_MASK = 0x00000F1F
ROUTE_ENABLED = 0x11
ROUTE_CLEAN = 0x10
POSITIVE_FLAGS = 0x800001EF
TIMEOUT_FLAGS = 0x000001FB

LINUX_NEGATIVE = (
    (b"pci 0002:01:00.0: [1de4:0001]", b"pci 0002:01:00.0: [1de4:0001] type 00 class 0x000000 PCIe Endpoint", 1),
    (b"pci 0002:01:00.0: BAR 0", b"pci 0002:01:00.0: BAR 0 [mem 0x1f00000000-0x1f00003fff]", 1),
    (b"pci 0002:01:00.0: BAR 1", b"pci 0002:01:00.0: BAR 1 [mem 0x1f00000000-0x1f0003ffff]", 1),
    (b"pci 0002:01:00.0: BAR 2", b"pci 0002:01:00.0: BAR 2 [mem 0x1f00000000-0x1f007fffff]", 1),
    (
        b"rp1 0002:01:00.0: BAR 0",
        b"rp1 0002:01:00.0: BAR 0 [mem 0x1f00000000-0x1f00003fff]: not claimed; can't enable device",
        2,
    ),
    (b"rp1 0002:01:00.0: Enabling PCI device", b"rp1 0002:01:00.0: Enabling PCI device has failed: -22", 2),
    (
        b"rp1 0002:01:00.0: probe with driver rp1",
        b"rp1 0002:01:00.0: probe with driver rp1 failed with error -22",
        2,
    ),
)


def fail(message: str) -> None:
    raise ValueError(message)


def require(ok: bool, message: str) -> None:
    if not ok:
        fail(message)


def norm(path: Path) -> list[bytes]:
    lines: list[bytes] = []
    for raw in path.read_bytes().splitlines():
        line = raw.lstrip(b"\0").replace(b"\r", b"")
        line = STAMP.sub(b"", line, count=1).lstrip(b"\0")
        require(b"\0" not in line, "non-leading NUL in log")
        lines.append(line)
    return lines


def parse_bytes(text: bytes) -> bytes:
    return bytes(int(part.strip(), 16) for part in text.split(b",") if part.strip())


def exact_one(lines: list[bytes], family: bytes, pattern: bytes) -> re.Match[bytes]:
    rows = [line for line in lines if family in line]
    require(len(rows) == 1, f"missing or duplicate family: {family!r}")
    match = re.fullmatch(pattern, rows[0])
    require(match is not None, f"malformed family: {family!r}")
    return match


def known_linux_negative(lines: list[bytes]) -> set[int]:
    plain = [ANSI.sub(b"", line) for line in lines]
    raw_order: list[int] = []
    allowed_fatal: set[int] = set()
    for family, body, copies in LINUX_NEGATIVE:
        rows = [(index, line) for index, line in enumerate(plain) if family in line]
        require(len(rows) == copies, f"known Linux negative family count mismatch: {family!r}")
        raw = [(index, line) for index, line in rows if re.fullmatch(UPTIME + re.escape(body), line)]
        duplicate = [(index, line) for index, line in rows if re.fullmatch(re.escape(body), line)]
        require(len(raw) == 1 and len(duplicate) == copies - 1, f"malformed Linux negative family: {family!r}")
        raw_order.append(raw[0][0])
        if b"failed" in body:
            allowed_fatal.update(index for index, _line in rows)
    require(raw_order == sorted(raw_order), "Linux negative family order mismatch")
    return allowed_fatal


def check_fatal(lines: list[bytes], allow_known_linux_negative: bool) -> None:
    allowed = known_linux_negative(lines) if allow_known_linux_negative else set()
    data = b"\n".join(line for index, line in enumerate(lines) if index not in allowed)
    require(not FATAL.search(data), "fatal marker in UART log")


def words_from_reads(lines: list[bytes]) -> list[int]:
    reads: dict[int, bytes] = {}
    rows = [line for line in lines if b"[RP1PLLRESULT:post-rp1-reload-reinit+500ms]" in line]
    require(len(rows) == 4, "mailbox result line count mismatch")
    order: list[int] = []
    for line in rows:
        match = re.fullmatch(READ, line)
        require(match is not None, "malformed mailbox result line")
        address = int(match.group(1), 16)
        data = parse_bytes(match.group(2))
        require(len(data) == 16, f"mailbox read at 0x{address:x} is not 16 bytes")
        require(address not in reads, f"duplicate mailbox read at 0x{address:x}")
        reads[address] = data
        order.append(address)
    require(sorted(reads) == [0x2000FC00, 0x2000FC10, 0x2000FC20, 0x2000FC30], "missing mailbox lines")
    require(order == sorted(order), "mailbox result address order mismatch")
    blob = b"".join(reads[address] for address in sorted(reads))

    generic_rows = [
        line for line in lines if b"[RP1PCIE:post-rp1-reload-reinit+500ms] read 0x2000fc00" in line
    ]
    require(len(generic_rows) == 1, "missing or duplicate generic mailbox read")
    generic = re.fullmatch(
        rb"\[RP1PCIE:post-rp1-reload-reinit\+500ms\] read 0x2000fc00 result=Ok\(\(\)\) "
        rb"data=\[([0-9a-fA-F]{2}(?:, [0-9a-fA-F]{2}){15})\]",
        generic_rows[0],
    )
    require(generic is not None, "malformed generic mailbox read")
    gdb_rows = [
        (index, line)
        for index, line in enumerate(lines)
        if b"post-rp1-reload-reinit+500ms mailbox=" in line
    ]
    require(len(gdb_rows) == 1, "missing or duplicate final GDB mailbox head")
    gdb = re.fullmatch(GDB_HEAD, gdb_rows[0][1])
    require(gdb is not None, "malformed final GDB mailbox head")
    generic_index = lines.index(generic_rows[0])
    result_index = lines.index(rows[0])
    require(gdb_rows[0][0] < generic_index < result_index, "final mailbox evidence order mismatch")
    require(parse_bytes(gdb.group(1)) == parse_bytes(generic.group(1)) == blob[:16], "final mailbox heads conflict")
    return list(struct.unpack("<16I", blob))


def boot_ok(lines: list[bytes]) -> None:
    exact_one(lines, b"[TFTP] RP1 ELF download complete", rb"\[TFTP\] RP1 ELF download complete len=103512")
    exact_one(lines, b"[TFTP] optional config_rp1.txt", rb"\[TFTP\] optional config_rp1\.txt not found")
    exact_one(
        lines,
        b"[RP1HASH] rp1.selected.file",
        rb"\[RP1HASH\] rp1\.selected\.file sha256=66996b0cb78be0deba2cdbc19ad82539c9412f761476b192a6e896582ccbf539 len=103512",
    )
    exact_one(
        lines,
        b"[RP1NOTE] valid:",
        rb"\[RP1NOTE\] valid: owner_rp1=0xc0 owner_linux=0x33f owner_disabled=0x0 mailbox=0x1 version_kind=0",
    )
    exact_one(
        lines,
        b"[RP1PCIE:post-rp1-reload-reinit] attempt=",
        rb"\[RP1PCIE:post-rp1-reload-reinit\] attempt=0 result=success",
    )
    exact_one(
        lines,
        b"[RP1PCIE:post-rp1-reload-reinit] bar2_cpu=",
        rb"\[RP1PCIE:post-rp1-reload-reinit\] bar2_cpu=0x1f00400000 size=0x10000",
    )
    memory = exact_one(
        lines,
        b"[RP1PCIE:post-rp1-reload-reinit] read 0x20000000",
        rb"\[RP1PCIE:post-rp1-reload-reinit\] read 0x20000000 result=Ok\(\(\)\) data=\[([0-9a-fA-F, ]+)\]",
    )
    head = parse_bytes(memory.group(1))
    require(len(head) == 16 and head[:4] == b"\x00\xf8\x00\x20", "BAR2 memory read head mismatch")


def fatal_only(path: Path, allow_known_linux_negative: bool = False) -> None:
    check_fatal(norm(path), allow_known_linux_negative)


def check_external(run: Path, positive: bool) -> None:
    events = json.loads((run / "debug-run" / "esp32-trace.json").read_text())
    require(isinstance(events, list) and len(events) == 107, "mixed trace must contain 107 events")
    previous = -1
    for sequence, event in enumerate(events, 1):
        require(event.get("seq") == sequence, "mixed trace sequence gap")
        timestamp = event.get("timestamp_us")
        require(isinstance(timestamp, int) and timestamp > previous, "mixed trace timestamp not increasing")
        previous = timestamp

    gpio = [event for event in events if event.get("source") == "gpio25"]
    i2c = [event for event in events if event.get("source") == "i2c"]
    require(len(gpio) == 106, "GPIO25 trace must contain 106 edges")
    require(len(i2c) == 1 and len(gpio) + len(i2c) == len(events), "mixed trace source count mismatch")
    for index, event in enumerate(gpio, 1):
        if index % 2:
            require(event.get("edge") == "rising" and event.get("level") == 1, "GPIO rising edge mismatch")
        else:
            require(event.get("edge") == "falling" and event.get("level") == 0, "GPIO falling edge mismatch")
    require(gpio[-1]["level"] == 0, "GPIO final level is not low")

    packet = i2c[0]
    require(
        packet.get("event_id") == 2305
        and packet.get("arg0") == 0x13579BDF
        and packet.get("arg1") == 0x2468ACE0
        and packet.get("arg2") == 0x49324331,
        "I2C exposed 12-byte suffix mismatch",
    )
    require(
        gpio[-3]["timestamp_us"] < packet["timestamp_us"] < gpio[-2]["timestamp_us"],
        "I2C event is not between calibration and decision pulses",
    )
    calibration_us = gpio[-3]["timestamp_us"] - gpio[-4]["timestamp_us"]
    decision_us = gpio[-1]["timestamp_us"] - gpio[-2]["timestamp_us"]
    require(calibration_us > 0 and decision_us > 0, "GPIO pulse width invalid")
    expected_ratio = (369 if positive else 505) / 360
    require(abs(decision_us / calibration_us - expected_ratio) / expected_ratio <= 0.02, "GPIO decision marker mismatch")

    status = STATUS.findall((run / "debug-run" / "esp32-status-after.txt").read_bytes())
    require(len(status) == 1, "missing or duplicate ESP32 status counters")
    require(tuple(map(int, status[0])) == (107, 0, 106, 1, 20), "ESP32 trace counters mismatch")
    stats = (run / "i2c-stats-after.txt").read_text().splitlines()
    require(len(stats) == 2 and stats[1] == "OK", "malformed I2C stats response")
    match = re.fullmatch(
        r"i2c_addr=0x2d rx=1 bytes=20 short=0 bad_magic=0 overflow=0 last_event_us=(\d+)",
        stats[0],
    )
    require(match is not None and int(match.group(1)) > 0, "I2C parser stats mismatch")


def check_experiment(words: list[int]) -> str:
    require(len(words) == 16 and words[0] == MAGIC, "I1Q1 mailbox magic mismatch")
    for index in (4, 5, 9, 12):
        require(words[index] & ~I2C_PACK_MASK == 0, f"word{index} reserved I2C bits set")
    for index in (7, 8, 13):
        require(words[index] & ~ROUTE_PACK_MASK == 0, f"word{index} reserved route bits set")
    require(words[4] & I2C_KNOWN_MASK == 0x1001, "armed I2C state mismatch")
    require(words[6] == 0 and words[10] == 0, "TX_ABRT source is nonzero")
    require(words[7] == ROUTE_ENABLED and words[8] == ROUTE_ENABLED, "candidate8 route state mismatch")
    require(words[11] == TRANSFER_WITNESS, "queued transfer witness mismatch")
    require(words[12] & I2C_KNOWN_MASK == 0x1000, "I2C cleanup state mismatch")
    require(words[13] == ROUTE_CLEAN, "candidate8 cleanup state mismatch")

    if words[1] == PASS:
        require(words[2] == words[14] == 1 and words[3] == VECTOR_INDEX, "handler count/IPSR mismatch")
        require(words[5] & I2C_KNOWN_MASK == 0x1111, "first-handler STOP_DET state mismatch")
        terminal_stop = words[9] & 0x110 == 0x110
        require(words[9] & 0x220 == 0, "terminal TX_ABRT state mismatch")
        require(words[9] & 0x1000 != 0, "terminal I2C enable state mismatch")
        require(words[15] & ~0x10 == POSITIVE_FLAGS, "positive flags core mismatch")
        require(bool(words[15] & 0x10) == terminal_stop, "terminal STOP diagnostic mismatch")
        return "I2C1_IRQ8_PASS"

    if words[1] == FAIL_TIMEOUT:
        require(words[2] == words[3] == words[5] == words[14] == 0, "timeout handler state mismatch")
        require(words[9] & I2C_KNOWN_MASK == 0x1111, "timeout STOP_DET state mismatch")
        require(words[15] == TIMEOUT_FLAGS, "timeout flags mismatch")
        return "I2C1_IRQ8_TIMEOUT_STOP_DET"

    fail(f"unsupported decision: 0x{words[1]:x}")


def validate(mode: str, run: Path) -> str:
    require(mode in {"commissioning", "run-01", "run-02"}, "bad mode")
    lines = norm(run / "uart10.log")
    check_fatal(lines, True)
    boot_ok(lines)
    result = check_experiment(words_from_reads(lines))
    check_external(run, result == "I2C1_IRQ8_PASS")
    return result


def selftest() -> None:
    positive = [
        MAGIC, PASS, 1, VECTOR_INDEX, 0x1001, 0x1111, 0, ROUTE_ENABLED,
        ROUTE_ENABLED, 0x1000, 0, TRANSFER_WITNESS, 0x1000, ROUTE_CLEAN,
        1, POSITIVE_FLAGS,
    ]
    timeout = [
        MAGIC, FAIL_TIMEOUT, 0, 0, 0x1001, 0, 0, ROUTE_ENABLED,
        ROUTE_ENABLED, 0x1111, 0, TRANSFER_WITNESS, 0x1000, ROUTE_CLEAN,
        0, TIMEOUT_FLAGS,
    ]
    ff = ", ".join(["ff"] * 16)
    d1rp = "44, 31, 52, 50, 01, 00, 00, 00, 7c, 01, 00, 00, 00, 00, 00, 00"
    linux_negative = [
        "[    2.700000] pci 0002:01:00.0: [1de4:0001] type 00 class 0x000000 PCIe Endpoint",
        "[    2.710000] pci 0002:01:00.0: BAR 0 [mem 0x1f00000000-0x1f00003fff]",
        "[    2.720000] pci 0002:01:00.0: BAR 1 [mem 0x1f00000000-0x1f0003ffff]",
        "[    2.730000] pci 0002:01:00.0: BAR 2 [mem 0x1f00000000-0x1f007fffff]",
        "[    2.740000] rp1 0002:01:00.0: BAR 0 [mem 0x1f00000000-0x1f00003fff]: not claimed; can't enable device",
        "[    2.750000] rp1 0002:01:00.0: Enabling PCI device has failed: -22",
        "[    2.760000] rp1 0002:01:00.0: probe with driver rp1 failed with error -22",
        "\x1b[0;21;31mrp1 0002:01:00.0: BAR 0 [mem 0x1f00000000-0x1f00003fff]: not claimed; can't enable device\x1b[0m",
        "\x1b[0;21;31mrp1 0002:01:00.0: Enabling PCI device has failed: -22\x1b[0m",
        "\x1b[0;21;31mrp1 0002:01:00.0: probe with driver rp1 failed with error -22\x1b[0m",
    ]

    def chunks(words: list[int]) -> tuple[str, list[str]]:
        blob = struct.pack("<16I", *words)
        first = ", ".join(f"{byte:02x}" for byte in blob[:16])
        reads = []
        for offset in range(0, 64, 16):
            chunk = ", ".join(f"{byte:02x}" for byte in blob[offset : offset + 16])
            reads.append(
                f"[RP1PLLRESULT:post-rp1-reload-reinit+500ms] addr=0x{0x2000FC00+offset:08x} "
                f"result=Ok(()) data=[{chunk}]"
            )
        return first, reads

    def make_uart(words: list[int]) -> str:
        first, reads = chunks(words)
        return "\n".join(
            [
                "[TFTP] RP1 ELF download complete len=103512",
                "[TFTP] optional config_rp1.txt not found",
                "[RP1HASH] rp1.selected.file sha256=66996b0cb78be0deba2cdbc19ad82539c9412f761476b192a6e896582ccbf539 len=103512",
                "[RP1NOTE] valid: owner_rp1=0xc0 owner_linux=0x33f owner_disabled=0x0 mailbox=0x1 version_kind=0",
                "[RP1PCIE:post-rp1-reload-reinit] attempt=0 result=success",
                "[RP1PCIE:post-rp1-reload-reinit] bar2_cpu=0x1f00400000 size=0x10000",
                "[RP1PCIE:post-rp1-reload-reinit] read 0x20000000 result=Ok(()) data=[00, f8, 00, 20, 2d, 5f, 00, 20, 1f, 5f, 00, 20, 1f, 5f, 00, 20]",
                f"[RP1GDB] probe after-rp1-proc0-start mailbox=Ok(()) head=[{ff}]",
                f"[RP1GDB] probe after-rp1-proc0-start+10ms mailbox=Ok(()) head=[{ff}]",
                f"[RP1GDB] probe post-rp1-reload-reinit mailbox=Ok(()) head=[{d1rp}]",
                f"[RP1GDB] probe post-rp1-reload-reinit+500ms mailbox=Ok(()) head=[{first}]",
                f"[RP1PCIE:post-rp1-reload-reinit+500ms] read 0x2000fc00 result=Ok(()) data=[{first}]",
                *reads,
                *linux_negative,
            ]
        )

    def make_events(positive_result: bool) -> list[dict[str, object]]:
        events: list[dict[str, object]] = []
        timestamp = 1
        for gpio_index in range(1, 107):
            events.append(
                {
                    "timestamp_us": timestamp,
                    "source": "gpio25",
                    "edge": "rising" if gpio_index % 2 else "falling",
                    "level": 1 if gpio_index % 2 else 0,
                }
            )
            if gpio_index == 104:
                events.append(
                    {
                        "timestamp_us": timestamp + 5,
                        "source": "i2c",
                        "event_id": 2305,
                        "arg0": 0x13579BDF,
                        "arg1": 0x2468ACE0,
                        "arg2": 0x49324331,
                    }
                )
            if gpio_index == 103:
                timestamp += 360
            elif gpio_index == 105:
                timestamp += 369 if positive_result else 505
            else:
                timestamp += 10
        for sequence, event in enumerate(events, 1):
            event["seq"] = sequence
        return events

    with tempfile.TemporaryDirectory() as directory:
        run = Path(directory) / "run-01"
        (run / "debug-run").mkdir(parents=True)

        def write_fixture(words: list[int], positive_result: bool) -> None:
            (run / "uart10.log").write_text(make_uart(words))
            (run / "debug-run" / "esp32-trace.json").write_text(json.dumps(make_events(positive_result)))
            (run / "debug-run" / "esp32-status-after.txt").write_text(
                "trace_count=107 overflow=0 gpio_edges=106 i2c_rx=1 i2c_bytes=20\n"
            )
            (run / "i2c-stats-after.txt").write_text(
                "i2c_addr=0x2d rx=1 bytes=20 short=0 bad_magic=0 overflow=0 last_event_us=123\nOK\n"
            )

        write_fixture(positive, True)
        require(validate("run-01", run) == "I2C1_IRQ8_PASS", "positive selftest failed")
        positive_terminal_stop = list(positive)
        positive_terminal_stop[9] = 0x1111
        positive_terminal_stop[15] |= 0x10
        write_fixture(positive_terminal_stop, True)
        require(validate("run-01", run) == "I2C1_IRQ8_PASS", "positive terminal diagnostic selftest failed")
        write_fixture(timeout, False)
        require(validate("commissioning", run) == "I2C1_IRQ8_TIMEOUT_STOP_DET", "timeout selftest failed")

        def rejected(label: str, words: list[int], positive_result: bool) -> None:
            write_fixture(words, positive_result)
            try:
                validate("run-01", run)
            except ValueError:
                return
            fail(f"negative fixture accepted: {label}")

        for index, value in (
            (0, 0), (1, 0x305), (2, 0), (3, 0), (5, 0), (6, 1),
            (7, 0x10), (8, 0x13), (11, 0), (12, 0x1001), (13, 0x11),
            (14, 0), (15, POSITIVE_FLAGS ^ 1),
        ):
            bad = list(positive)
            bad[index] = value
            rejected(f"positive word{index}", bad, True)
        bad = list(positive)
        bad[9] = 0x1111
        rejected("positive terminal diagnostic flag mismatch", bad, True)
        for index, value in (
            (2, 1), (3, VECTOR_INDEX), (5, 0x1111), (9, 0x1000),
            (14, 1), (15, TIMEOUT_FLAGS | (1 << 31)),
        ):
            bad = list(timeout)
            bad[index] = value
            rejected(f"timeout word{index}", bad, False)

        write_fixture(positive, True)
        events = make_events(True)
        events[-3]["arg0"] = 0
        (run / "debug-run" / "esp32-trace.json").write_text(json.dumps(events))
        try:
            validate("run-01", run)
        except ValueError:
            pass
        else:
            fail("bad I2C suffix accepted")

        write_fixture(positive, True)
        (run / "i2c-stats-after.txt").write_text(
            "i2c_addr=0x2d rx=1 bytes=20 short=0 bad_magic=1 overflow=0 last_event_us=123\nOK\n"
        )
        try:
            validate("run-01", run)
        except ValueError:
            pass
        else:
            fail("bad parser stats accepted")

        write_fixture(positive, True)
        fatal_only(run / "uart10.log", True)
        try:
            fatal_only(run / "uart10.log")
        except ValueError:
            pass
        else:
            fail("baseline fatal gate accepted Linux negative")
    print("selftest=pass")


def main(argv: list[str]) -> int:
    try:
        if argv == ["--self-test"]:
            selftest()
        elif len(argv) == 2 and argv[0] == "--fatal-only":
            fatal_only(Path(argv[1]))
            print("result=pass validation=phase11-common-fatal")
        elif len(argv) == 2 and argv[0] == "--fatal-only-experiment":
            fatal_only(Path(argv[1]), True)
            print("result=pass validation=phase11-common-fatal")
        elif len(argv) == 2:
            result = validate(argv[0], Path(argv[1]))
            print(f"result=pass validation=phase11-i2c1-local-nvic-irq8 status={result}")
        else:
            fail(
                "usage: validate-phase11-i2c1-irq.py --self-test | "
                "--fatal-only[-experiment] UART10 | MODE RUN_DIR"
            )
        return 0
    except Exception as error:
        print(f"result=fail validation=phase11-i2c1-local-nvic-irq8 reason={error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
