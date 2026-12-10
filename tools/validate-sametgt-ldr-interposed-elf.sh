#!/usr/bin/env bash
set -euo pipefail

elf=${1:-target/rp1/release/RP1.elf}
src=${2:-examples/minimal/src/exclusive_proc0_dsram_sametgt_ldr_interposed.rs}
main_src=${3:-examples/minimal/src/main.rs}

die() {
    printf 'FAIL: %s\n' "$1" >&2
    exit 1
}

validate_source_layout() {
    local src_file=$1
    local main_file=$2

    [[ -f "$src_file" ]] || die "missing source: $src_file"
    [[ -f "$main_file" ]] || die "missing main source: $main_file"

    grep -q 'const MAGIC: u32 = u32::from_le_bytes(\*b"EXS4");' "$src_file" || die "source missing EXS4 magic"
    grep -q 'const FORMAT: u32 = (24 << 16) | 1;' "$src_file" || die "source missing 24-word format"
    grep -q 'const TARGET_ADDR: u32 = 0x1000_3ff0;' "$src_file" || die "source missing target"
    ! grep -q 'const OTHER_ADDR' "$src_file" || die "source still has other target"
    grep -q 'const DELTA: u32 = 0;' "$src_file" || die "source missing zero delta"
    grep -q 'const STREX_MASK: u32 = 0x5a5a_a5a5;' "$src_file" || die "source missing strex mask"
    grep -q 'const WINDOW_KIND_SAME_TARGET_LDR: u32 = 4;' "$src_file" || die "source missing kind 4"
    ! grep -q '#-16' "$src_file" || die "source contains different-target offset"
    awk '
        /\[repr\(C\)\]/ { repr = 1; next }
        repr && /struct CriticalResult/ { in_struct = 1; next }
        in_struct && /\}/ { exit }
        in_struct && /: u32,/ {
            sub(/^[[:space:]]*/, "")
            sub(/: u32,.*/, "")
            fields[++count] = $0
        }
        END {
            want[1] = "interposed_ldr_loaded"
            want[2] = "status"
            want[3] = "target_after"
            want[4] = "target_restored"
            want[5] = "primask_before"
            want[6] = "primask_masked"
            want[7] = "primask_restored"
            want[8] = "target_loaded"
            if (count != 8) exit 1
            for (i = 1; i <= 8; i++) if (fields[i] != want[i]) exit 1
        }
    ' "$src_file" || die "CriticalResult repr(C) field order mismatch"
    grep -Fq '"ldrex {loaded}, [{target}]"' "$src_file" || die "source missing exact LDREX target"
    grep -Fq '"ldr {scratch}, [{target}]"' "$src_file" || die "source missing exact same-target LDR"
    grep -Fq '"strex {status}, {target_strex}, [{target}]"' "$src_file" || die "source missing exact STREX target"
    grep -Fq '"str {scratch}, [{result_words}, #16]"' "$src_file" || die "source missing primask_before #16 store"
    grep -Fq '"str {scratch}, [{result_words}, #20]"' "$src_file" || die "source missing primask_masked #20 store"
    grep -Fq '"str {loaded}, [{result_words}, #28]"' "$src_file" || die "source missing target_loaded #28 store"
    grep -Fq '"ldr {scratch}, [{result_words}, #16]"' "$src_file" || die "source missing PRIMASK restore load from #16"
    grep -Fq '"msr PRIMASK, {scratch}"' "$src_file" || die "source missing PRIMASK restore from scratch"
    grep -Fq '"str {scratch}, [{result_words}, #24]"' "$src_file" || die "source missing primask_restored #24 store"
    awk '
        /core::arch::asm!\(/ { in_asm = 1; next }
        in_asm && /\);/ { exit }
        in_asm && step == 0 && /"mrs \{scratch\}, PRIMASK"/ { step = 1; next }
        in_asm && step == 1 && /"str \{scratch\}, \[\{result_words\}, #16\]"/ { step = 2; next }
        in_asm && step == 2 && /"cpsid i"/ { step = 3; next }
        in_asm && step == 4 && /"str \{scratch\}, \[\{result_words\}, #20\]"/ { step = 5; next }
        in_asm && step == 5 && /"dmb sy"/ { step = 6; next }
        in_asm && step == 6 && /"ldrex \{loaded\}, \[\{target\}\]"/ { step = 7; next }
        in_asm && step == 7 && /"ldr \{scratch\}, \[\{target\}\]"/ { step = 8; next }
        in_asm && step == 8 && /"strex \{status\}, \{target_strex\}, \[\{target\}\]"/ { step = 9; next }
        in_asm && step == 9 && /"str \{scratch\}, \[\{result_words\}, #0\]"/ { step = 10; next }
        in_asm && step == 10 && /"str \{status\}, \[\{result_words\}, #4\]"/ { step = 11; next }
        in_asm && step == 11 && /"str \{loaded\}, \[\{result_words\}, #28\]"/ { step = 12; next }
        in_asm && step == 12 && /"dmb sy"/ { step = 13; next }
        in_asm && step == 13 && /"ldr \{scratch\}, \[\{target\}\]"/ { step = 14; next }
        in_asm && step == 14 && /"str \{scratch\}, \[\{result_words\}, #8\]"/ { step = 15; next }
        in_asm && step == 15 && /"str \{target_original\}, \[\{target\}\]"/ { step = 16; next }
        in_asm && step == 16 && /"dmb sy"/ { step = 17; next }
        in_asm && step == 17 && /"ldr \{scratch\}, \[\{target\}\]"/ { step = 18; next }
        in_asm && step == 18 && /"str \{scratch\}, \[\{result_words\}, #12\]"/ { step = 19; next }
        in_asm && step == 3 && /"mrs \{scratch\}, PRIMASK"/ { step = 4; next }
        in_asm && step == 19 && /"ldr \{scratch\}, \[\{result_words\}, #16\]"/ { step = 22; next }
        in_asm && step == 22 && /"msr PRIMASK, \{scratch\}"/ { step = 23; next }
        in_asm && step == 23 && /"mrs \{scratch\}, PRIMASK"/ { step = 24; next }
        in_asm && step == 24 && /"str \{scratch\}, \[\{result_words\}, #24\]"/ { step = 25; next }
        END { exit step == 25 ? 0 : 1 }
    ' "$src_file" || die "source critical asm order mismatch"
    grep -q 'critical.primask_before == 0' "$src_file" || die "source does not require PRIMASK before=0"
    grep -q 'critical.primask_masked == 1' "$src_file" || die "source does not require PRIMASK masked=1"
    grep -q 'critical.primask_restored == 0' "$src_file" || die "source does not require PRIMASK restored=0"
    grep -q 'critical.target_restored == target_original' "$src_file" || die "source missing target restore prerequisite"
    grep -q 'critical.interposed_ldr_loaded == target_original' "$src_file" || die "source does not require interposed same-target load"
    grep -q 'record\[23\] = checksum(&record);' "$src_file" || die "source missing checksum publish"
    grep -q 'core::ptr::write_volatile(mailbox, 0);' "$src_file" || die "source does not clear magic before publish"
    grep -q 'core::ptr::write_volatile(mailbox, MAGIC);' "$src_file" || die "source does not publish magic last"
    grep -q 'exclusive-proc0-dsram-sametgt-ldr-interposed' examples/minimal/Cargo.toml || die "Cargo feature missing"
    grep -q 'mod exclusive_proc0_dsram_sametgt_ldr_interposed;' "$main_file" || die "main module gate missing"
    grep -q 'let marker = if decision == u32::from_le_bytes(\*b"PASS")' "$main_file" || die "main missing PASS marker"
    grep -q '401' "$main_file" || die "main missing PASS marker width 401"
    grep -q '417' "$main_file" || die "main missing coherent-fail marker width 417"
    grep -q '433' "$main_file" || die "main missing split marker width 433"
    grep -q '449' "$main_file" || die "main missing FAIL marker width 449"
    awk '
        /exclusive_proc0_dsram_sametgt_ldr_interposed::run_and_publish/ { in_dispatch = 1 }
        in_dispatch && /pulse_width\(&mut gpio22, 360\);/ {
            calibration = NR
            next
        }
        in_dispatch && /pulse_width\(&mut gpio22, marker\);/ {
            marker = NR
            exit
        }
        END {
            if (calibration && marker && calibration + 1 == marker) {
                exit 0
            }
            exit 1
        }
    ' "$main_file" || die "main missing adjacent 360 calibration before STR marker"
}

selftest_source_layout() {
    local tmp
    tmp=$(mktemp -d)
    trap "rm -rf '$tmp'" EXIT
    cp "$main_src" "$tmp/main.rs"
    cp "$src" "$tmp/source.rs"

    sed 's/"ldr {scratch}, \[{target}\]"/"ldr {scratch}, [{target}, #-16]"/' "$src" > "$tmp/source-offset.rs"
    if ( validate_source_layout "$tmp/source-offset.rs" "$main_src" ) >/dev/null 2>&1; then
        die "selftest accepted -16 source offset"
    fi

    awk '
        /interposed_ldr_loaded:/ { print "    status: u32,"; next }
        /status:/ { print "    interposed_ldr_loaded: u32,"; next }
        { print }
    ' "$src" > "$tmp/field-reorder.rs"
    if ( validate_source_layout "$tmp/field-reorder.rs" "$main_src" ) >/dev/null 2>&1; then
        die "selftest accepted CriticalResult field reorder"
    fi

    sed '0,/#16/s//#24/' "$src" > "$tmp/primask-before-wrong.rs"
    if ( validate_source_layout "$tmp/primask-before-wrong.rs" "$main_src" ) >/dev/null 2>&1; then
        die "selftest accepted primask_before #16 to #24"
    fi

    sed '0,/#20/s//#28/' "$src" > "$tmp/primask-masked-wrong.rs"
    if ( validate_source_layout "$tmp/primask-masked-wrong.rs" "$main_src" ) >/dev/null 2>&1; then
        die "selftest accepted primask_masked #20 to #28"
    fi

    sed 's/"str {loaded}, \[{result_words}, #28\]"/"str {loaded}, [{result_words}, #20]"/' "$src" > "$tmp/loaded-wrong.rs"
    if ( validate_source_layout "$tmp/loaded-wrong.rs" "$main_src" ) >/dev/null 2>&1; then
        die "selftest accepted target_loaded #28 to #20"
    fi

    sed 's/"ldr {scratch}, \[{result_words}, #16\]"/"ldr {scratch}, [{result_words}, #24]"/' "$src" > "$tmp/restore-load-wrong.rs"
    if ( validate_source_layout "$tmp/restore-load-wrong.rs" "$main_src" ) >/dev/null 2>&1; then
        die "selftest accepted restore load #16 to #24"
    fi

    sed 's/"msr PRIMASK, {scratch}"/"msr PRIMASK, {loaded}"/' "$src" > "$tmp/msr-wrong.rs"
    if ( validate_source_layout "$tmp/msr-wrong.rs" "$main_src" ) >/dev/null 2>&1; then
        die "selftest accepted wrong MSR source"
    fi

    sed '/"msr PRIMASK, {scratch}"/d' "$src" > "$tmp/msr-deleted.rs"
    if ( validate_source_layout "$tmp/msr-deleted.rs" "$main_src" ) >/dev/null 2>&1; then
        die "selftest accepted deleted MSR"
    fi

    awk '
        /"msr PRIMASK, \{scratch\}"/ { after = 1; print; next }
        after && /#24/ { sub(/#24/, "#16"); after = 0 }
        { print }
    ' "$src" > "$tmp/post-primask-wrong.rs"
    if ( validate_source_layout "$tmp/post-primask-wrong.rs" "$main_src" ) >/dev/null 2>&1; then
        die "selftest accepted post-restore #24 to #16"
    fi

    sed '/pulse_width(&mut gpio22, 360);/d' "$main_src" > "$tmp/no-calibration.rs"
    if ( validate_source_layout "$src" "$tmp/no-calibration.rs" ) >/dev/null 2>&1; then
        die "selftest accepted missing calibration"
    fi

    awk '
        /pulse_width\(&mut gpio22, 360\);/ { saved = $0; next }
        /pulse_width\(&mut gpio22, marker\);/ && saved {
            print
            print saved
            saved = ""
            next
        }
        { print }
    ' "$main_src" > "$tmp/relocated-calibration.rs"
    if ( validate_source_layout "$src" "$tmp/relocated-calibration.rs" ) >/dev/null 2>&1; then
        die "selftest accepted relocated calibration"
    fi

    validate_source_layout "$src" "$tmp/main.rs"
    printf 'PASS: source layout selftest rejects missing/relocated calibration\n'
}

if [[ "${1:-}" == "--selftest" ]]; then
    selftest_source_layout
    exit 0
fi

[[ -f "$elf" ]] || die "missing ELF: $elf"
validate_source_layout "$src" "$main_src"

disasm=$(llvm-objdump -d "$elf")
nm=$(llvm-nm -n "$elf")
vector_dump=$(llvm-objdump -s --section .vector_table "$elf")

ldrex_count=$(grep -Eci '(^|[[:space:]])ldrex([[:space:]]|$)' <<<"$disasm" || true)
strex_count=$(grep -Eci '(^|[[:space:]])strex([[:space:]]|$)' <<<"$disasm" || true)
clrex_count=$(grep -Eci '(^|[[:space:]])clrex([[:space:]]|$)' <<<"$disasm" || true)
[[ "$ldrex_count" == 1 ]] || die "LDREX count $ldrex_count, expected 1"
[[ "$strex_count" == 1 ]] || die "STREX count $strex_count, expected 1"
[[ "$clrex_count" == 0 ]] || die "CLREX count $clrex_count, expected 0"

helper=$(awk '
    /^[0-9a-f]+ <exs4_proc0_dsram_sametgt_critical>:/ { keep = 1 }
    keep { print }
    keep && /^$/ { exit }
' <<<"$disasm")
[[ -n "$helper" ]] || die "missing exs4 critical helper"
grep -Eq 'cpsid[[:space:]]+i' <<<"$helper" || die "critical helper missing cpsid i"
grep -Eq 'dmb[[:space:]]+sy' <<<"$helper" || die "critical helper missing dmb sy"
grep -Eiq 'msr[[:space:]]+primask' <<<"$helper" || die "critical helper missing PRIMASK restore"
HELPER_TEXT="$helper" python3 - <<'PY' || die "critical helper disassembly order mismatch"
import os
import re
import sys

ops = []
for line in os.environ["HELPER_TEXT"].splitlines():
    if "\t" in line:
        ops.append(line.split("\t", 1)[1].strip().lower())

def find_after(start, pattern):
    regex = re.compile(pattern)
    for index in range(start, len(ops)):
        if regex.search(ops[index]):
            return index, ops[index]
    raise SystemExit(1)

checks = [
    r"mrs\s+(\w+),\s*primask",
    r"str.*\[.*, #0x10\]",
    r"cpsid\s+i",
    r"mrs\s+\w+,\s*primask",
    r"str.*\[.*, #0x14\]",
    r"dmb\s+sy",
    r"ldrex\s+\w+,\s*\[(\w+)\]",
    r"ldr\s+\w+,\s*\[\w+\]",
    r"strex\s+\w+,\s*\w+,\s*\[\w+\]",
    r"str.*\[.*\]$",
    r"str.*\[.*, #0x4\]",
    r"str.*\[.*, #0x1c\]",
    r"dmb\s+sy",
    r"ldr\s+\w+,\s*\[\w+\]",
    r"str.*\[.*, #0x8\]",
    r"str\s+\w+,\s*\[\w+\]",
    r"dmb\s+sy",
    r"ldr\s+\w+,\s*\[\w+\]",
    r"str.*\[.*, #0xc\]",
    r"ldr.*\[.*, #0x10\]",
]
pos = 0
seen = []
for pattern in checks:
    pos, op = find_after(pos, pattern)
    seen.append((pos, op))
    pos += 1
msr_index, msr = find_after(pos, r"msr\s+primask,\s*\w+")
post_mrs_index, _ = find_after(msr_index + 1, r"mrs\s+\w+,\s*primask")
find_after(post_mrs_index + 1, r"str.*\[.*, #0x18\]")

restore = seen[-1][1]
load_reg = re.search(r"ldr(?:\.w)?\s+(\w+),", restore)
msr_reg = re.search(r"msr\s+primask,\s*(\w+)", msr)
if not load_reg or not msr_reg or load_reg.group(1) != msr_reg.group(1):
    raise SystemExit(1)

window = [op for _idx, op in seen[6:9]]
bases = []
for op in window:
    match = re.search(r"\[(\w+)\]", op)
    if not match:
        raise SystemExit(1)
    bases.append(match.group(1))
if len(set(bases)) != 1:
    raise SystemExit(1)
PY

window=$(sed -n '/ldrex[[:space:]]/,+2p' <<<"$helper")
window_count=$(wc -l <<<"$window" | tr -d ' ')
[[ "$window_count" == 3 ]] || die "critical window is not exactly three instructions"
ldrex_base=$(sed -nE 's/.*ldrex[[:space:]]+[^,]+, \[([^],]+)\].*/\1/ip' <<<"$window")
ldr_base=$(sed -nE 's/.*ldr[[:space:]]+[^,]+, \[([^],]+)\].*/\1/ip' <<<"$window")
strex_base=$(sed -nE 's/.*strex[[:space:]]+[^,]+, [^,]+, \[([^],]+)\].*/\1/ip' <<<"$window")
[[ -n "$ldrex_base" && "$ldrex_base" == "$ldr_base" && "$ldrex_base" == "$strex_base" ]] || die "window is not same-base LDREX/LDR/STREX"
grep -Eq 'ldrex[[:space:]]+[^,]+, \[[^],]+\]' <<<"$window" || die "window missing LDREX"
grep -Eq 'ldr[[:space:]]+[^,]+, \[[^],]+\]' <<<"$window" || die "window missing zero-offset same-target LDR"
grep -Eq 'strex[[:space:]]+[^,]+, [^,]+, \[[^]]+\]' <<<"$window" || die "window missing STREX"
if grep -Eq '#-16|#16|, #' <<<"$window"; then
    die "window contains an offset"
fi
if grep -Eiq '(^|[[:space:]])(str|ldm|stm|push|pop|b|bl|bx|cbz|cbnz|svc|clrex)([[:space:].]|$)' <<<"$window"; then
    die "forbidden instruction inside LDREX/STR/STREX window"
fi

grep -Eq 'str[[:space:]]+[^,]+, \[[^]]+\]' <<<"$helper" || die "helper missing target restore"
! grep -Eq '\[[^]]+, #-16\]' <<<"$helper" || die "helper still references distinct -16 target"
grep -q '00f80020' <<<"$vector_dump" || die "MSP is not expected shared SRAM 0x2000f800"
if grep -Eq 'f03f0010|e03f0010' <<<"$vector_dump"; then
    die "vector table appears to point MSP at local DSRAM target window"
fi

run_count=$(grep -c 'exclusive_proc0_dsram_sametgt_ldr_interposed.*run_and_publish' <<<"$nm" || true)
[[ "$run_count" == 1 ]] || die "unexpected run_and_publish symbol count $run_count"

printf 'PASS: EXS4/24 LDREX=%s STREX=%s CLREX=%s window=\"%s\"\n' \
    "$ldrex_count" "$strex_count" "$clrex_count" "$(tr '\n' ';' <<<"$window")"
