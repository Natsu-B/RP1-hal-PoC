#!/usr/bin/env python3
from __future__ import annotations

import argparse
import re
import struct

MAGIC = int.from_bytes(b"EXC1", "little")
ZERO = int.from_bytes(b"ZERO", "little")
FAIL = int.from_bytes(b"FAIL", "little")
SFX = int.from_bytes(b"SFX ", "little")
PRES = int.from_bytes(b"PRES", "little")
SPLT = int.from_bytes(b"SPLT", "little")
PFLT = int.from_bytes(b"PFLT", "little")
FORMAT = (24 << 16) | 4
WORDS = 24
MAILBOX = 0x2000_FC00
TARGET = 0x2000_F800
KIND = 4
PRECHECK_MASK = 0x5A5A_A5A5
STORE_MASK = 0x3C3C_C3C3
STREX_MASK = 0xA5A5_5A5A
ROWS = tuple(range(MAILBOX, MAILBOX + WORDS * 4, 16))


def require(ok: bool, msg: str) -> None:
    if not ok:
        raise ValueError(msg)


def checksum(words: list[int]) -> int:
    value = 0
    for word in words[:23]:
        value ^= word
    return value & 0xFFFF_FFFF


def parse(text: str) -> list[int]:
    chunks: dict[int, bytes] = {}
    order = []
    for line in text.splitlines():
        if "RP1PLLRESULT" not in line:
            continue
        match = re.search(r"addr=0x([0-9a-fA-F]{8}).*data=\[([^]]+)]", line)
        if not match:
            continue
        address = int(match.group(1), 16)
        if address not in ROWS:
            continue
        data = bytes(int(item, 16) for item in re.findall(r"\b[0-9a-fA-F]{2}\b", match.group(2)))
        require(len(data) == 16, f"row 0x{address:08x} length mismatch")
        require(address not in chunks, f"duplicate row 0x{address:08x}")
        chunks[address] = data
        order.append(address)
    require(tuple(order) == ROWS, "EXC1 rows missing or out of order")
    return list(struct.unpack("<24I", b"".join(chunks[address] for address in ROWS)))


def flags_for(words: list[int]) -> int:
    flags = 0
    flags |= int(words[4] == TARGET)
    flags |= int((words[4] & 3) == 0) << 1
    flags |= int(words[11] == 0) << 2
    flags |= int(words[9] == words[8]) << 3
    flags |= int(words[10] == words[6]) << 4
    flags |= int(words[14] == words[6]) << 5
    flags |= int(words[15] == 0 and words[16] == words[13] and words[17] == words[13]) << 6
    flags |= int(words[15] == 1 and words[16] == words[12] and words[17] == words[12]) << 7
    flags |= int(words[15] == 1 and words[16] == words[13] and words[17] == words[13]) << 8
    flags |= int(words[18] == words[6] and words[19] == words[6]) << 9
    flags |= int(words[20] == 0) << 10
    flags |= int(words[21] == 1) << 11
    flags |= int(words[22] == 0) << 12
    return flags


def decode(words: list[int]) -> dict[str, int | str]:
    require(len(words) == WORDS, "word count mismatch")
    require(words[0] == MAGIC, "magic mismatch")
    require(words[1] == FORMAT, "format mismatch")
    require(words[4] == TARGET, "target address mismatch")
    require(words[5] == KIND, "kind mismatch")
    require(words[6] == words[7], "raw original duplicate mismatch")
    require(words[8] == (words[6] ^ PRECHECK_MASK), "precheck value mismatch")
    require(words[12] == (words[6] ^ STORE_MASK), "STR value mismatch")
    require(words[13] == (words[6] ^ STREX_MASK), "STREX value mismatch")
    require(len({words[6], words[8], words[12], words[13]}) == 4, "original/precheck/STR/STREX values not distinct")
    require(words[23] == checksum(words), "checksum mismatch")
    require(words[2] == flags_for(words), "flags mismatch")
    precheck_ok = words[9] == words[8] and words[10] == words[6] and words[11] == 0
    restore_ok = words[18] == words[6] and words[19] == words[6]
    primask_ok = words[20] == 0 and words[21] == 1 and words[22] == 0
    if words[3] == PFLT:
        require(not precheck_ok, "false PFLT with passing precheck")
        return {"classification": "PRECHECK_FAIL", "strex_status": words[15], "checksum": words[23]}
    require(precheck_ok, "precheck failed")
    require(restore_ok, "restore failed")
    require(primask_ok, "PRIMASK contract failed")
    require(words[14] == words[6], "LDREX loaded mismatch")
    zero = words[15] == 0 and words[16] == words[13] and words[17] == words[13]
    fail = words[15] == 1 and words[16] == words[12] and words[17] == words[12]
    sfx = words[15] == 1 and words[16] == words[13] and words[17] == words[13]
    pres = words[15] == 1 and words[16] == words[8] and words[17] == words[8]
    require(words[15] in (0, 1) or words[3] == SPLT, "status>1 admitted outside SPLT")
    want = ZERO if zero else FAIL if fail else SFX if sfx else PRES if pres else SPLT
    require(words[3] == want, "completion/class mismatch")
    classification = "ZERO" if zero else "FAIL" if fail else "SFX" if sfx else "PRES" if pres else "SPLIT"
    return {"classification": classification, "strex_status": words[15], "checksum": words[23]}


def fixture(kind: str = "zero") -> list[int]:
    original = 0x1122_3344
    precheck = original ^ PRECHECK_MASK
    store = original ^ STORE_MASK
    strex = original ^ STREX_MASK
    status = 0 if kind == "zero" else 1 if kind in {"fail", "sfx", "pres"} else 2
    after = strex if kind in {"zero", "sfx"} else store if kind == "fail" else precheck if kind == "pres" else original
    done = ZERO if kind == "zero" else FAIL if kind == "fail" else SFX if kind == "sfx" else PRES if kind == "pres" else PFLT if kind == "pflt" else SPLT
    pre_status = 1 if kind == "pflt" else 0
    pre_read = original if kind == "bad_precheck" else precheck
    restored = original ^ 1 if kind == "bad_restore" else original
    primask_masked = 0 if kind == "bad_mask" else 1
    words = [
        MAGIC, FORMAT, 0, done, TARGET, KIND, original, original, precheck, pre_read,
        original, pre_status, store, strex, original, status, after, after, restored, restored,
        0, primask_masked, 0, 0,
    ]
    recalc(words)
    return words


def dump_words(words: list[int]) -> str:
    blob = struct.pack("<24I", *words)
    return "".join(
        f"[RP1PLLRESULT:exc1] read addr=0x{MAILBOX + off:08x} data=[{', '.join(f'{b:02x}' for b in blob[off:off+16])}]\n"
        for off in range(0, len(blob), 16)
    )


def must_reject(words: list[int], label: str) -> None:
    try:
        decode(words)
    except ValueError:
        return
    raise AssertionError(f"{label} accepted")


def recalc(words: list[int]) -> None:
    words[2] = flags_for(words)
    words[23] = checksum(words)


def selftest() -> None:
    assert decode(fixture("zero"))["classification"] == "ZERO"
    assert decode(fixture("fail"))["classification"] == "FAIL"
    assert decode(fixture("sfx"))["classification"] == "SFX"
    assert decode(fixture("pres"))["classification"] == "PRES"
    assert decode(fixture("split"))["classification"] == "SPLIT"
    assert decode(fixture("pflt"))["classification"] == "PRECHECK_FAIL"
    assert decode(parse(dump_words(fixture("zero"))))["classification"] == "ZERO"
    for label, mutate, redo in (
        ("bad magic", lambda w: w.__setitem__(0, 0), True),
        ("bad format", lambda w: w.__setitem__(1, 0), True),
        ("bad checksum", lambda w: w.__setitem__(23, w[23] ^ 1), False),
        ("wrong target", lambda w: w.__setitem__(4, TARGET + 4), True),
        ("wrong kind", lambda w: w.__setitem__(5, 3), True),
        ("bad original duplicate", lambda w: w.__setitem__(7, w[7] ^ 1), True),
        ("bad store value", lambda w: w.__setitem__(12, w[12] ^ 1), True),
        ("bad strex value", lambda w: w.__setitem__(13, w[13] ^ 1), True),
        ("not distinct", lambda w: w.__setitem__(12, w[8]), True),
        ("bad precheck", lambda w: w.__setitem__(9, w[9] ^ 1), True),
        ("bad restore", lambda w: w.__setitem__(18, w[18] ^ 1), True),
        ("bad mask", lambda w: w.__setitem__(21, 0), True),
        ("false flags", lambda w: w.__setitem__(2, w[2] ^ 1), False),
        ("status2 admitted", lambda w: (w.__setitem__(3, FAIL), w.__setitem__(15, 2)), True),
    ):
        bad = fixture("fail")
        mutate(bad)
        if redo:
            recalc(bad)
        must_reject(bad, label)
    try:
        parse(dump_words(fixture())[:-20])
    except Exception:
        pass
    else:
        raise AssertionError("truncated rows accepted")
    extra = dump_words(fixture()) + dump_words(fixture()).splitlines()[0] + "\n"
    try:
        parse(extra)
    except Exception:
        pass
    else:
        raise AssertionError("extra duplicate row accepted")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("log", nargs="?")
    parser.add_argument("--selftest", action="store_true")
    args = parser.parse_args()
    if args.selftest:
        selftest()
        print("SELFTEST PASS")
        return 0
    require(args.log is not None, "missing log path")
    with open(args.log, "r", encoding="utf-8", errors="replace") as handle:
        info = decode(parse(handle.read()))
    for key, value in info.items():
        print(f"{key}=0x{value:08x}" if isinstance(value, int) else f"{key}={value}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
