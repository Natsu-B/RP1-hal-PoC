#!/usr/bin/env bash
set -euo pipefail

mode=validate
if [[ "${1:-}" == "--selftest" ]]; then
    mode=selftest
    shift
fi
elf=${1:-target/rp1/release/RP1.elf}
src=${2:-examples/minimal/src/exclusive_shsram_alias17_ldrex_canonical_strex.rs}
main_src=${3:-examples/minimal/src/main.rs}
no_note_fixture_elf=${NO_NOTE_FIXTURE_ELF:-$elf}

die() {
    printf 'FAIL: %s\n' "$1" >&2
    exit 1
}

validate_source_layout() {
    local src_file=$1
    local main_file=$2

    [[ -f "$src_file" ]] || die "missing source: $src_file"
    [[ -f "$main_file" ]] || die "missing main source: $main_file"

    grep -q 'const MAGIC: u32 = u32::from_le_bytes(\*b"EXA1");' "$src_file" || die "source missing EXA1 magic"
    grep -q 'const FORMAT: u32 = (24 << 16) | 2;' "$src_file" || die "source missing v3 24-word format"
    grep -q 'const PRECHECK_MASK: u32 = 0x5a5a_a5a5;' "$src_file" || die "source missing precheck mask"
    grep -q 'const STREX_MASK: u32 = 0xa5a5_5a5a;' "$src_file" || die "source missing STREX mask"
    grep -q 'const CANONICAL_ADDR: u32 = 0x2000_f800;' "$src_file" || die "source missing canonical address"
    grep -q 'const ALIAS_ADDR: u32 = 0x2002_f800;' "$src_file" || die "source missing bit17 alias address"
    grep -q 'const KIND_ALIAS_BIT17: u32 = 17;' "$src_file" || die "source missing kind bit17"
    grep -q 'const FLAG_REVERSE_DIR: u32 = 1 << 14;' "$src_file" || die "source missing reverse-direction flag"
    grep -Fq '"ldrex {loaded}, [{canonical}]"' "$src_file" || die "source missing LDREX canonical"
    grep -Fq '"strex {status}, {test_value}, [{alias}]"' "$src_file" || die "source missing STREX alias"
    grep -Fq 'flags |= FLAG_REVERSE_DIR;' "$src_file" || die "source does not set reverse-direction flag"
    grep -Fq '"dsb sy",' "$src_file" || die "source missing DSB SY"
    ! grep -Fq '"str' "$src_file" || true
    ! grep -F '"str ' "$src_file" | grep -Fq '[{alias}]' || die "source writes alias"
    grep -Fq '"str {scratch}, [{result_words}, #24]"' "$src_file" || die "source missing primask_before #24"
    grep -Fq '"str {scratch}, [{result_words}, #28]"' "$src_file" || die "source missing primask_masked #28"
    grep -Fq '"ldr {scratch}, [{result_words}, #24]"' "$src_file" || die "source missing PRIMASK restore load"
    grep -Fq '"msr PRIMASK, {scratch}"' "$src_file" || die "source missing PRIMASK restore"
    grep -Fq '"str {scratch}, [{result_words}, #32]"' "$src_file" || die "source missing primask_restored #32"
    grep -q 'core::ptr::write_volatile(canonical, precheck_value);' "$src_file" || die "source missing canonical-only precheck write"
    grep -q 'core::ptr::write_volatile(canonical, original);' "$src_file" || die "source missing canonical restore write"
    ! grep -q 'write_volatile(alias' "$src_file" || die "source has volatile alias write"
    grep -q 'record\[23\] = checksum(&record);' "$src_file" || die "source missing checksum"
    grep -q 'core::ptr::write_volatile(mailbox, 0);' "$src_file" || die "source does not clear magic"
    grep -q 'core::ptr::write_volatile(mailbox, MAGIC);' "$src_file" || die "source does not publish magic last"
    grep -q 'pub const MAILBOX_ADDR: u32 = 0x2000_fc00;' crates/rp1-abi/src/debug.rs || die "debug mailbox base is not 0x2000fc00"
    grep -q 'const WORDS: usize = 24;' "$src_file" || die "record is not 24 words"
    grep -q 'exclusive-shsram-alias17-ldrex-canonical-strex' examples/minimal/Cargo.toml || die "Cargo feature missing"
    grep -q 'mod exclusive_shsram_alias17_ldrex_canonical_strex;' "$main_file" || die "main module gate missing"
    grep -q 'exclusive_shsram_alias17_ldrex_canonical_strex::run_and_publish' "$main_file" || die "main dispatch missing"
    grep -q '401' "$main_file" || die "main missing ZERO marker 401"
    grep -q '417' "$main_file" || die "main missing FAIL marker 417"
    grep -q '425' "$main_file" || die "main missing SFX marker 425"
    grep -q '433' "$main_file" || die "main missing SPLT marker 433"
    grep -q '449' "$main_file" || die "main missing precheck/invalid marker 449"
    awk '
        /exclusive_shsram_alias17_ldrex_canonical_strex::run_and_publish/ { in_dispatch = 1 }
        in_dispatch && /u32::from_le_bytes\(\*b"ZERO"\)/ { zero = 1 }
        in_dispatch && /u32::from_le_bytes\(\*b"FAIL"\)/ { fail = 1 }
        in_dispatch && /u32::from_le_bytes\(\*b"SFX "\)/ { sfx = 1 }
        in_dispatch && /u32::from_le_bytes\(\*b"SPLT"\)/ { splt = 1 }
        in_dispatch && /401/ { m401++ }
        in_dispatch && /417/ { m417++ }
        in_dispatch && /425/ { m425++ }
        in_dispatch && /433/ { m433++ }
        in_dispatch && /449/ { m449++ }
        in_dispatch && /quiet_stop\(\);/ { exit }
        END { exit zero && fail && sfx && splt && m401 == 1 && m417 == 1 && m425 == 1 && m433 == 1 && m449 == 1 ? 0 : 1 }
    ' "$main_file" || die "main missing explicit unique ZERO/FAIL/SFX/SPLT/fallback markers"
    awk '
        /exclusive_shsram_alias17_ldrex_canonical_strex::run_and_publish/ { in_dispatch = 1 }
        in_dispatch && /pulse_width\(&mut gpio22, 360\);/ { calibration = NR; next }
        in_dispatch && /pulse_width\(&mut gpio22, marker\);/ { marker = NR; exit }
        END { exit calibration && marker && calibration + 1 == marker ? 0 : 1 }
    ' "$main_file" || die "main missing adjacent 360 calibration before marker"
    awk '
        /core::arch::asm!\(/ { in_asm = 1; next }
        in_asm && /\);/ { exit }
        in_asm && /"ldrex \{loaded\}, \[\{canonical\}\]"/ { if (seen_strex) exit 1; seen_ldrex = NR; next }
        in_asm && /"strex \{status\}, \{test_value\}, \[\{alias\}\]"/ { seen_strex = NR; next }
        END { exit seen_ldrex && seen_strex == seen_ldrex + 1 ? 0 : 1 }
    ' "$src_file" || die "source LDREX canonical and STREX alias are not adjacent"
}

validate_rp1_note() {
    local elf_file=$1 sections notes
    sections=$(llvm-readelf -S "$elf_file")
    notes=$(llvm-readelf -n "$elf_file")
    grep -Eq '\[[[:space:]]*[0-9]+\][[:space:]]+\.note\.rp1[[:space:]]+NOTE[[:space:]]+00000000[[:space:]]+[0-9a-fA-F]+[[:space:]]+0000c0' <<<"$sections" ||
        die "missing/invalid .note.rp1 section"
    grep -Fq 'Displaying notes found in: .note.rp1' <<<"$notes" || die "readelf did not decode .note.rp1"
    grep -Eq 'RP1[[:space:]]+0x000000b0[[:space:]]+Unknown note type: \(0x52503101\)' <<<"$notes" ||
        die "invalid RP1 note owner/type/size"
    grep -Fq '52 50 31 4e 4f 54 45 00' <<<"$notes" || die "RP1NOTE payload marker missing"
}

prove_no_note_rejected() {
    local tmp=$1 fixture=$2
    [[ -f "$fixture" ]] || die "missing no-note fixture ELF: $fixture"
    cp "$fixture" "$tmp/no-note.elf"
    llvm-objcopy --remove-section .note.rp1 "$tmp/no-note.elf"
    if ( validate_rp1_note "$tmp/no-note.elf" ) >/dev/null 2>&1; then
        die "selftest accepted no-note ELF fixture"
    fi
    printf 'PASS: no-note ELF fixture rejected: %s\n' "$fixture"
}

selftest_source_layout() {
    local tmp
    tmp=$(mktemp -d)
    trap "rm -rf '$tmp'" EXIT
    cp "$main_src" "$tmp/main.rs"
    cp "$src" "$tmp/source.rs"

    sed 's/"ldrex {loaded}, \[{canonical}\]"/"ldrex {loaded}, [{alias}]"/; s/"strex {status}, {test_value}, \[{alias}\]"/"strex {status}, {test_value}, [{canonical}]"/' "$src" > "$tmp/old-direction.rs"
    if ( validate_source_layout "$tmp/old-direction.rs" "$main_src" ) >/dev/null 2>&1; then
        die "selftest accepted old alias-LDREX/canonical-STREX direction"
    fi

    sed 's/"strex {status}, {test_value}, \[{alias}\]"/"strex {status}, {test_value}, [{canonical}]"/' "$src" > "$tmp/strex-canonical.rs"
    if ( validate_source_layout "$tmp/strex-canonical.rs" "$main_src" ) >/dev/null 2>&1; then
        die "selftest accepted STREX-to-canonical"
    fi

    sed 's/"ldrex {loaded}, \[{canonical}\]"/"ldrex {loaded}, [{alias}]"/' "$src" > "$tmp/ldrex-alias.rs"
    if ( validate_source_layout "$tmp/ldrex-alias.rs" "$main_src" ) >/dev/null 2>&1; then
        die "selftest accepted LDREX-from-alias"
    fi

    sed '/"ldrex {loaded}, \[{canonical}\]"/a\\            "nop",' "$src" > "$tmp/intervening.rs"
    if ( validate_source_layout "$tmp/intervening.rs" "$main_src" ) >/dev/null 2>&1; then
        die "selftest accepted intervening instruction"
    fi

    sed 's/0x2002_f800/0x2000_f800/' "$src" > "$tmp/swapped.rs"
    if ( validate_source_layout "$tmp/swapped.rs" "$main_src" ) >/dev/null 2>&1; then
        die "selftest accepted wrong alias"
    fi

    sed '0,/#24/s//#20/' "$src" > "$tmp/mask-wrong.rs"
    if ( validate_source_layout "$tmp/mask-wrong.rs" "$main_src" ) >/dev/null 2>&1; then
        die "selftest accepted wrong PRIMASK offset"
    fi

    sed '/core::ptr::write_volatile(canonical, original);/d' "$src" > "$tmp/no-restore.rs"
    if ( validate_source_layout "$tmp/no-restore.rs" "$main_src" ) >/dev/null 2>&1; then
        die "selftest accepted missing restore"
    fi

    sed 's/core::ptr::write_volatile(canonical, pre_scratch);/core::ptr::write_volatile(alias as *mut u32, pre_scratch);/' "$src" > "$tmp/alias-write.rs"
    sed -i 's/core::ptr::write_volatile(canonical, precheck_value);/core::ptr::write_volatile(alias as *mut u32, precheck_value);/' "$tmp/alias-write.rs"
    if ( validate_source_layout "$tmp/alias-write.rs" "$main_src" ) >/dev/null 2>&1; then
        die "selftest accepted volatile alias write"
    fi

    sed 's/record\[23\] = checksum(&record);//' "$src" > "$tmp/no-checksum.rs"
    if ( validate_source_layout "$tmp/no-checksum.rs" "$main_src" ) >/dev/null 2>&1; then
        die "selftest accepted missing checksum"
    fi

    sed '/flags |= FLAG_REVERSE_DIR;/d' "$src" > "$tmp/no-reverse-flag.rs"
    if ( validate_source_layout "$tmp/no-reverse-flag.rs" "$main_src" ) >/dev/null 2>&1; then
        die "selftest accepted missing reverse flag"
    fi

    sed '/pulse_width(&mut gpio22, 360);/d' "$main_src" > "$tmp/no-calibration.rs"
    if ( validate_source_layout "$src" "$tmp/no-calibration.rs" ) >/dev/null 2>&1; then
        die "selftest accepted missing calibration"
    fi

    sed '/u32::from_le_bytes(\*b"SFX ")/,+1d' "$main_src" > "$tmp/no-sfx.rs"
    if ( validate_source_layout "$src" "$tmp/no-sfx.rs" ) >/dev/null 2>&1; then
        die "selftest accepted missing SFX marker"
    fi

    awk '
        /u32::from_le_bytes\(\*b"SFX "\)/ { in_sfx = 1; print; next }
        in_sfx && /425/ { sub(/425/, "417"); in_sfx = 0 }
        { print }
    ' "$main_src" > "$tmp/sfx-conflated.rs"
    if ( validate_source_layout "$src" "$tmp/sfx-conflated.rs" ) >/dev/null 2>&1; then
        die "selftest accepted conflated SFX marker"
    fi

    prove_no_note_rejected "$tmp" "$no_note_fixture_elf"

    validate_source_layout "$src" "$tmp/main.rs"
    printf 'PASS: EXA1 source mutation selftest rejects unsafe variants\n'
}

if [[ "$mode" == "selftest" ]]; then
    selftest_source_layout
    exit 0
fi

[[ -f "$elf" ]] || die "missing ELF: $elf"
validate_source_layout "$src" "$main_src"
validate_rp1_note "$elf"

disasm=$(llvm-objdump -d "$elf")
nm=$(llvm-nm -n "$elf")
vector_dump=$(llvm-objdump -s --section .vector_table "$elf")
sections=$(llvm-objdump -h "$elf")

ldrex_count=$(grep -Eci '(^|[[:space:]])ldrex([[:space:]]|$)' <<<"$disasm" || true)
strex_count=$(grep -Eci '(^|[[:space:]])strex([[:space:]]|$)' <<<"$disasm" || true)
clrex_count=$(grep -Eci '(^|[[:space:]])clrex([[:space:]]|$)' <<<"$disasm" || true)
[[ "$ldrex_count" == 1 ]] || die "LDREX count $ldrex_count, expected 1"
[[ "$strex_count" == 1 ]] || die "STREX count $strex_count, expected 1"
[[ "$clrex_count" == 0 ]] || die "CLREX count $clrex_count, expected 0"

helper=$(awk '
    /^[0-9a-f]+ <exa1_shsram_alias17_critical>:/ { keep = 1 }
    keep { print }
    keep && /^$/ { exit }
' <<<"$disasm")
[[ -n "$helper" ]] || die "missing exa1 critical helper"
grep -Eq 'cpsid[[:space:]]+i' <<<"$helper" || die "critical helper missing cpsid i"
grep -Eq 'dsb[[:space:]]+sy' <<<"$helper" || die "critical helper missing dsb sy"
grep -Eiq 'msr[[:space:]]+primask' <<<"$helper" || die "critical helper missing PRIMASK restore"

window=$(sed -n '/ldrex[[:space:]]/,+2p' <<<"$helper")
[[ "$(wc -l <<<"$window" | tr -d ' ')" == 3 ]] || die "critical window is not exactly LDREX/STREX/DSB"
grep -Eq 'ldrex[[:space:]]+[^,]+, \[[^],]+\]' <<<"$window" || die "window missing LDREX"
grep -Eq 'strex[[:space:]]+[^,]+, [^,]+, \[[^]]+\]' <<<"$window" || die "window missing STREX"
grep -Eq 'dsb[[:space:]]+sy' <<<"$window" || die "window missing post-STREX DSB"
if grep -Eiq '(^|[[:space:]])(ldr|str|ldm|stm|push|pop|b|bl|bx|cbz|cbnz|svc|clrex|nop)([[:space:].]|$)' <<<"$window"; then
    die "forbidden instruction inside LDREX/STREX/DSB window"
fi

grep -q '00f80020' <<<"$vector_dump" || die "MSP is not expected shared SRAM 0x2000f800"
if grep -Eq 'f03f0010|e03f0010' <<<"$vector_dump"; then
    die "vector table appears to point MSP at old local DSRAM window"
fi
SECTIONS="$sections" python3 - <<'PY' || die "loadable section overlaps scratch word 0x2000f800"
import os
import re
SCRATCH = 0x2000F800
for line in os.environ["SECTIONS"].splitlines():
    m = re.match(r"\s*\d+\s+\S+\s+([0-9a-fA-F]+)\s+([0-9a-fA-F]+)\s+", line)
    if not m:
        continue
    size = int(m.group(1), 16)
    vma = int(m.group(2), 16)
    if size and vma < SCRATCH + 4 and vma + size > SCRATCH:
        raise SystemExit(1)
PY
run_count=$(grep -c 'exclusive_shsram_alias17_ldrex_canonical_strex.*run_and_publish' <<<"$nm" || true)
[[ "$run_count" == 1 ]] || die "unexpected run_and_publish symbol count $run_count"

printf 'PASS: EXA1/24 reverse canonical-LDREX alias17-STREX LDREX=%s STREX=%s CLREX=%s window="%s"\n' \
    "$ldrex_count" "$strex_count" "$clrex_count" "$(tr '\n' ';' <<<"$window")"
printf 'PASS: RP1NOTE valid section=.note.rp1 size=0x0000c0 data=0x000000b0 type=0x52503101\n'
