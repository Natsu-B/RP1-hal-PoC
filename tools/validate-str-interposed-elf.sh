#!/usr/bin/env bash
set -euo pipefail

elf=${1:-target/rp1/release/RP1.elf}
src=${2:-examples/minimal/src/exclusive_proc0_dsram_str_interposed.rs}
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

    grep -q 'const MAGIC: u32 = u32::from_le_bytes(\*b"EXI1");' "$src_file" || die "source missing EXI1 magic"
    grep -q 'const FORMAT: u32 = (16 << 16) | 1;' "$src_file" || die "source missing 16-word format"
    grep -q 'const TARGET_ADDR: u32 = 0x1000_3ff0;' "$src_file" || die "source missing target"
    grep -q 'const STORE_MASK: u32 = 0xa5a5_5a5a;' "$src_file" || die "source missing store mask"
    grep -q 'const STREX_MASK: u32 = 0x5a5a_a5a5;' "$src_file" || die "source missing strex mask"
    grep -q 'critical.primask_before == 0' "$src_file" || die "source does not require PRIMASK before=0"
    grep -q 'critical.primask_masked == 1' "$src_file" || die "source does not require PRIMASK masked=1"
    grep -q 'critical.primask_restored == 0' "$src_file" || die "source does not require PRIMASK restored=0"
    grep -q 'record\[15\] = checksum(&record);' "$src_file" || die "source missing checksum publish"
    grep -q 'core::ptr::write_volatile(mailbox, 0);' "$src_file" || die "source does not clear magic before publish"
    grep -q 'core::ptr::write_volatile(mailbox, MAGIC);' "$src_file" || die "source does not publish magic last"
    grep -q 'exclusive-proc0-dsram-str-interposed' examples/minimal/Cargo.toml || die "Cargo feature missing"
    grep -q 'mod exclusive_proc0_dsram_str_interposed;' "$main_file" || die "main module gate missing"
    grep -q 'let marker = if decision == u32::from_le_bytes(\*b"PASS")' "$main_file" || die "main missing PASS marker"
    grep -q '401' "$main_file" || die "main missing PASS marker width 401"
    grep -q '417' "$main_file" || die "main missing NNEG marker width 417"
    grep -q '449' "$main_file" || die "main missing FAIL marker width 449"
    awk '
        /exclusive_proc0_dsram_str_interposed::run_and_publish/ { in_dispatch = 1 }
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

ldrex_count=$(grep -Eci '(^|[[:space:]])ldrex([[:space:]]|$)' <<<"$disasm" || true)
strex_count=$(grep -Eci '(^|[[:space:]])strex([[:space:]]|$)' <<<"$disasm" || true)
clrex_count=$(grep -Eci '(^|[[:space:]])clrex([[:space:]]|$)' <<<"$disasm" || true)
[[ "$ldrex_count" == 1 ]] || die "LDREX count $ldrex_count, expected 1"
[[ "$strex_count" == 1 ]] || die "STREX count $strex_count, expected 1"
[[ "$clrex_count" == 0 ]] || die "CLREX count $clrex_count, expected 0"

helper=$(awk '
    /^[0-9a-f]+ <exi1_proc0_dsram_critical>:/ { keep = 1 }
    keep { print }
    keep && /^$/ { exit }
' <<<"$disasm")
[[ -n "$helper" ]] || die "missing exi1 critical helper"
grep -Eq 'cpsid[[:space:]]+i' <<<"$helper" || die "critical helper missing cpsid i"
grep -Eq 'dmb[[:space:]]+sy' <<<"$helper" || die "critical helper missing dmb sy"
grep -Eiq 'msr[[:space:]]+primask' <<<"$helper" || die "critical helper missing PRIMASK restore"

window=$(sed -n '/ldrex[[:space:]]/,+2p' <<<"$helper")
window_count=$(wc -l <<<"$window" | tr -d ' ')
[[ "$window_count" == 3 ]] || die "critical window is not exactly three instructions"
grep -Eq 'ldrex[[:space:]]+[^,]+, \[[^]]+\]' <<<"$window" || die "window missing LDREX"
grep -Eq 'str[[:space:]]+[^,]+, \[[^]]+\]' <<<"$window" || die "window missing ordinary STR"
grep -Eq 'strex[[:space:]]+[^,]+, [^,]+, \[[^]]+\]' <<<"$window" || die "window missing STREX"
if grep -Eiq '(^|[[:space:]])(ldr|ldm|stm|push|pop|b|bl|bx|cbz|cbnz|svc|clrex)([[:space:].]|$)' <<<"$window"; then
    die "forbidden instruction inside LDREX/STR/STREX window"
fi

run_count=$(grep -c 'exclusive_proc0_dsram_str_interposed.*run_and_publish' <<<"$nm" || true)
[[ "$run_count" == 1 ]] || die "unexpected run_and_publish symbol count $run_count"

printf 'PASS: EXI1/16 LDREX=%s STREX=%s CLREX=%s window=\"%s\"\n' \
    "$ldrex_count" "$strex_count" "$clrex_count" "$(tr '\n' ';' <<<"$window")"
