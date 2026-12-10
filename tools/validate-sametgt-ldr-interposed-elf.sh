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
    grep -Fq '"ldrex {loaded}, [{target}]"' "$src_file" || die "source missing exact LDREX target"
    grep -Fq '"ldr {scratch}, [{target}]"' "$src_file" || die "source missing exact same-target LDR"
    grep -Fq '"strex {status}, {target_strex}, [{target}]"' "$src_file" || die "source missing exact STREX target"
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
