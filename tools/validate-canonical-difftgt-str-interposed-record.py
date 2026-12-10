#!/usr/bin/env python3
from __future__ import annotations

import argparse
import re
import struct

MAGIC = int.from_bytes(b"EXC2", "little")
ZERO = int.from_bytes(b"ZERO", "little")
FAIL = int.from_bytes(b"FAIL", "little")
SFX = int.from_bytes(b"SFX ", "little")
SPLT = int.from_bytes(b"SPLT", "little")
PFLT = int.from_bytes(b"PFLT", "little")
FORMAT = (40 << 16) | 5
WORDS = 40
MAILBOX = 0x2000_FC00
TARGET = 0x2000_F800
OTHER = 0x2000_F810
TARGET_ALIAS = 0x2002_F800
OTHER_ALIAS = 0x2002_F810
PRECHECK_MASK = 0x5A5A_A5A5
OTHER_PRECHECK_MASK = 0xC3C3_3C3C
OTHER_STORE_MASK = 0x3C3C_C3C3
STREX_MASK = 0xA5A5_5A5A
ROWS = tuple(range(MAILBOX, MAILBOX + WORDS * 4, 16))


def require(ok: bool, msg: str) -> None:
    if not ok:
        raise ValueError(msg)


def checksum(words: list[int]) -> int:
    value = 0
    for word in words[:39]:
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
    require(tuple(order) == ROWS, "EXC2 rows missing or out of order")
    return list(struct.unpack("<40I", b"".join(chunks[address] for address in ROWS)))


def flags_for(words: list[int]) -> int:
    flags = 0
    flags |= int(words[4] == TARGET)
    flags |= int(words[5] == OTHER) << 1
    flags |= int(words[6] == TARGET_ALIAS) << 2
    flags |= int(words[7] == OTHER_ALIAS) << 3
    flags |= int(words[8] == words[9]) << 4
    flags |= int(words[10] == words[11]) << 5
    flags |= int(
        words[12] == (words[8] ^ PRECHECK_MASK)
        and words[13] == (words[8] ^ PRECHECK_MASK)
        and words[14] == (words[10] ^ OTHER_PRECHECK_MASK)
        and words[15] == (words[10] ^ OTHER_PRECHECK_MASK)
        and words[16] == words[8]
        and words[17] == words[8]
        and words[18] == words[10]
        and words[19] == words[10]
    ) << 6
    flags |= int(words[22] == words[8]) << 7
    flags |= int(words[23] == 0 and words[24] == words[21]) << 8
    flags |= int(words[23] == 1 and words[24] == words[8]) << 9
    flags |= int(words[23] == 1 and words[24] == words[21]) << 10
    flags |= int(words[26] == words[20] and words[27] == words[20]) << 11
    flags |= int(words[32] == words[8] and words[33] == words[8]) << 12
    flags |= int(words[34] == words[10] and words[35] == words[10]) << 13
    flags |= int(words[36] == 0 and words[37] == 1 and words[38] == 0) << 14
    return flags


def decode(words: list[int]) -> dict[str, int | str]:
    require(len(words) == WORDS, "word count mismatch")
    require(words[0] == MAGIC, "magic mismatch")
    require(words[1] == FORMAT, "format mismatch")
    require(words[4:8] == [TARGET, OTHER, TARGET_ALIAS, OTHER_ALIAS], "address quartet mismatch")
    require(words[8] == words[9], "target original alias mismatch")
    require(words[10] == words[11], "other original alias mismatch")
    require(words[12] == (words[8] ^ PRECHECK_MASK), "target precheck canonical mismatch")
    require(words[13] == words[12], "target precheck alias mismatch")
    require(words[14] == (words[10] ^ OTHER_PRECHECK_MASK), "other precheck canonical mismatch")
    require(words[15] == words[14], "other precheck alias mismatch")
    require(words[16] == words[8] and words[17] == words[8], "target pre-restore mismatch")
    require(words[18] == words[10] and words[19] == words[10], "other pre-restore mismatch")
    require(words[20] == (words[10] ^ OTHER_STORE_MASK), "other store mismatch")
    require(words[21] == (words[8] ^ STREX_MASK), "target strex mismatch")
    require(words[22] == words[8], "LDREX loaded mismatch")
    require(words[23] in (0, 1) or words[3] == SPLT, "status >1 admitted outside SPLT")
    require(words[24] == words[25], "target post canonical/alias mismatch")
    require(words[26] == words[27], "other post canonical/alias mismatch")
    require(words[28] == words[29] == words[24] == words[25], "target repeat instability")
    require(words[30] == words[31] == words[26] == words[27], "other repeat instability")
    require(words[26] == words[20] and words[27] == words[20], "other store not effective")
    require(words[32] == words[8] and words[33] == words[8], "target restore mismatch")
    require(words[34] == words[10] and words[35] == words[10], "other restore mismatch")
    require(words[36] == 0 and words[37] == 1 and words[38] == 0, "PRIMASK contract mismatch")
    require(words[39] == checksum(words), "checksum mismatch")
    require(words[2] == flags_for(words), "flags mismatch")
    zero = words[23] == 0 and words[24] == words[21]
    fail = words[23] == 1 and words[24] == words[8]
    sfx = words[23] == 1 and words[24] == words[21]
    want = ZERO if zero else FAIL if fail else SFX if sfx else SPLT
    require(words[3] == want, "completion/class mismatch")
    return {
        "classification": "ZERO" if zero else "FAIL" if fail else "SFX" if sfx else "SPLIT",
        "strex_status": words[23],
        "checksum": words[39],
    }


def recalc(words: list[int]) -> None:
    words[2] = flags_for(words)
    words[39] = checksum(words)


def fixture(kind: str = "zero") -> list[int]:
    target = 0x1122_3344
    other = 0x8877_6655
    target_pre = target ^ PRECHECK_MASK
    other_pre = other ^ OTHER_PRECHECK_MASK
    store = other ^ OTHER_STORE_MASK
    strex = target ^ STREX_MASK
    status = 0 if kind == "zero" else 1 if kind in {"fail", "sfx"} else 2
    target_after = strex if kind in {"zero", "sfx"} else target if kind == "fail" else target ^ 1
    done = ZERO if kind == "zero" else FAIL if kind == "fail" else SFX if kind == "sfx" else SPLT
    words = [
        MAGIC, FORMAT, 0, done, TARGET, OTHER, TARGET_ALIAS, OTHER_ALIAS,
        target, target, other, other, target_pre, target_pre, other_pre, other_pre,
        target, target, other, other, store, strex, target, status,
        target_after, target_after, store, store, target_after, target_after, store, store,
        target, target, other, other, 0, 1, 0, 0,
    ]
    if kind == "pflt":
        words[3] = PFLT
        words[13] ^= 1
    recalc(words)
    return words


def dump_words(words: list[int]) -> str:
    blob = struct.pack("<40I", *words)
    return "".join(
        f"[RP1PLLRESULT:exc2] read addr=0x{MAILBOX + off:08x} data=[{', '.join(f'{b:02x}' for b in blob[off:off+16])}]\n"
        for off in range(0, len(blob), 16)
    )


def must_reject(words: list[int], label: str) -> None:
    try:
        decode(words)
    except ValueError:
        return
    raise AssertionError(f"{label} accepted")


def selftest() -> None:
    assert decode(fixture("zero"))["classification"] == "ZERO"
    assert decode(fixture("fail"))["classification"] == "FAIL"
    assert decode(fixture("sfx"))["classification"] == "SFX"
    assert decode(fixture("split"))["classification"] == "SPLIT"
    assert decode(parse(dump_words(fixture("sfx"))))["classification"] == "SFX"
    for label, mutate, redo in (
        ("bad magic", lambda w: w.__setitem__(0, 0), True),
        ("bad format", lambda w: w.__setitem__(1, 0), True),
        ("bad flags", lambda w: w.__setitem__(2, w[2] ^ 1), False),
        ("bad class", lambda w: w.__setitem__(3, ZERO), True),
        ("bad addresses", lambda w: w.__setitem__(5, OTHER + 4), True),
        ("bad original alias", lambda w: w.__setitem__(9, w[9] ^ 1), True),
        ("bad other alias", lambda w: w.__setitem__(11, w[11] ^ 1), True),
        ("bad target precheck", lambda w: w.__setitem__(12, w[12] ^ 1), True),
        ("bad other precheck", lambda w: w.__setitem__(14, w[14] ^ 1), True),
        ("bad pre-restore", lambda w: w.__setitem__(17, w[17] ^ 1), True),
        ("bad other store", lambda w: w.__setitem__(20, w[20] ^ 1), True),
        ("bad strex value", lambda w: w.__setitem__(21, w[21] ^ 1), True),
        ("bad loaded", lambda w: w.__setitem__(22, w[22] ^ 1), True),
        ("status2 non-splt", lambda w: (w.__setitem__(23, 2), w.__setitem__(3, FAIL)), True),
        ("bad target mirror", lambda w: w.__setitem__(25, w[25] ^ 1), True),
        ("bad target repeat", lambda w: w.__setitem__(28, w[28] ^ 1), True),
        ("bad other effective", lambda w: w.__setitem__(26, w[26] ^ 1), True),
        ("bad restore", lambda w: w.__setitem__(32, w[32] ^ 1), True),
        ("bad primask", lambda w: w.__setitem__(37, 0), True),
        ("bad checksum", lambda w: w.__setitem__(39, w[39] ^ 1), False),
    ):
        bad = fixture("sfx")
        mutate(bad)
        if redo:
            recalc(bad)
        must_reject(bad, label)
    bad = fixture("sfx")
    bad[3] = FAIL
    recalc(bad)
    must_reject(bad, "deliberately bad SFX classified FAIL")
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
