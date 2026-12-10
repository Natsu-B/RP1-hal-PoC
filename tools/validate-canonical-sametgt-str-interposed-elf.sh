#!/usr/bin/env bash
set -euo pipefail

elf=${1:-target/rp1/release/RP1.elf}
src=${2:-examples/minimal/src/exclusive_shsram_canonical_sametgt_str_interposed.rs}
main_src=${3:-examples/minimal/src/main.rs}
raw_no_note_elf=${RAW_NO_NOTE_ELF:-/opt/rpi-cm5-hack/artifacts/20260830-140409-rp1-exclusive-shsram-canonical-ldrex-clrex-strex/build/RP1-exclusive-shsram-canonical-ldrex-clrex-strex.elf}

die() {
    printf 'FAIL: %s\n' "$1" >&2
    exit 1
}

validate_source_layout() {
    local src_file=$1
    local main_file=$2
    [[ -f "$src_file" ]] || die "missing source: $src_file"
    [[ -f "$main_file" ]] || die "missing main source: $main_file"

    grep -q 'const MAGIC: u32 = u32::from_le_bytes(\*b"EXC1");' "$src_file" || die "source missing EXC1 magic"
    grep -q 'const FORMAT: u32 = (24 << 16) | 4;' "$src_file" || die "source missing 24-word kind4 format"
    grep -q 'const KIND_CANONICAL_SAMETGT_STR: u32 = 4;' "$src_file" || die "source missing kind 4"
    grep -q 'const WORDS: usize = 24;' "$src_file" || die "record is not 24 words"
    grep -q 'const PRECHECK_MASK: u32 = 0x5a5a_a5a5;' "$src_file" || die "source missing precheck mask"
    grep -q 'const STORE_MASK: u32 = 0x3c3c_c3c3;' "$src_file" || die "source missing STR mask"
    grep -q 'const STREX_MASK: u32 = 0xa5a5_5a5a;' "$src_file" || die "source missing STREX mask"
    grep -q 'const TARGET_ADDR: u32 = 0x2000_f800;' "$src_file" || die "source missing canonical target"
    ! grep -Eiq '0x2002_?f800|0x2000_?f900|ALIAS_ADDR|alias' "$src_file" || die "source contains alias/f900 literal/name"
    ! grep -Fq '"clrex"' "$src_file" || die "source contains CLREX"
    grep -Fq '"ldrex {loaded}, [{target}]"' "$src_file" || die "source missing LDREX target"
    grep -Fq '"str {store_value}, [{target}]"' "$src_file" || die "source missing same-target STR"
    grep -Fq '"strex {status}, {test_value}, [{target}]"' "$src_file" || die "source missing STREX target"
    grep -Fq '"dsb sy",' "$src_file" || die "source missing DSB SY"
    grep -Fq 'core::ptr::write_volatile(target, precheck_value);' "$src_file" || die "source missing precheck write"
    grep -Fq 'core::ptr::write_volatile(target, original);' "$src_file" || die "source missing precheck restore"
    grep -Fq '"str {original}, [{target}]"' "$src_file" || die "critical restore is not target STR"
    grep -Fq 'record[23] = checksum(&record);' "$src_file" || die "source missing checksum"
    grep -Fq 'core::ptr::write_volatile(mailbox, 0);' "$src_file" || die "source does not clear magic"
    grep -Fq 'core::ptr::write_volatile(mailbox, MAGIC);' "$src_file" || die "source does not publish magic last"
    grep -q 'pub const MAILBOX_ADDR: u32 = 0x2000_fc00;' crates/rp1-abi/src/debug.rs || die "debug mailbox base is not 0x2000fc00"
    grep -q 'pub const MAILBOX_SIZE: usize = 1024;' crates/rp1-abi/src/debug.rs || die "debug mailbox size is not 1024"
    python3 - <<'PY' || die "target overlaps debug mailbox"
target = 0x2000_f800
mailbox = 0x2000_fc00
mailbox_size = 1024
raise SystemExit(not (target + 4 <= mailbox or target >= mailbox + mailbox_size))
PY
    grep -q 'exclusive-shsram-canonical-sametgt-str-interposed' examples/minimal/Cargo.toml || die "Cargo feature missing"
    grep -q 'mod exclusive_shsram_canonical_sametgt_str_interposed;' "$main_file" || die "main module gate missing"
    grep -q 'exclusive_shsram_canonical_sametgt_str_interposed::run_and_publish' "$main_file" || die "main dispatch missing"
    awk '
        /exclusive_shsram_canonical_sametgt_str_interposed::run_and_publish/ { in_dispatch = 1 }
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
        /exclusive_shsram_canonical_sametgt_str_interposed::run_and_publish/ { in_dispatch = 1 }
        in_dispatch && /pulse_width\(&mut gpio22, 360\);/ { calibration = NR; next }
        in_dispatch && /pulse_width\(&mut gpio22, marker\);/ { marker = NR; exit }
        END { exit calibration && marker && calibration + 1 == marker ? 0 : 1 }
    ' "$main_file" || die "main missing adjacent 360 calibration before marker"
    awk '
        /core::arch::asm!\(/ { in_asm = 1; next }
        in_asm && /\);/ { exit }
        in_asm && /"ldrex \{loaded\}, \[\{target\}\]"/ { seen_ldrex = NR; next }
        in_asm && /"str \{store_value\}, \[\{target\}\]"/ { seen_str = NR; next }
        in_asm && /"strex \{status\}, \{test_value\}, \[\{target\}\]"/ { seen_strex = NR; next }
        END { exit seen_ldrex && seen_str == seen_ldrex + 1 && seen_strex == seen_str + 1 ? 0 : 1 }
    ' "$src_file" || die "source LDREX/STR/STREX are not adjacent"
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

selftest_source_layout() {
    local tmp
    tmp=$(mktemp -d)
    trap "rm -rf '$tmp'" EXIT

    sed '/"ldrex {loaded}, \[{target}\]"/a\            "nop",' "$src" >"$tmp/extra.rs"
    if ( validate_source_layout "$tmp/extra.rs" "$main_src" ) >/dev/null 2>&1; then die "selftest accepted extra window instruction"; fi
    sed '/"str {store_value}, \[{target}\]"/d' "$src" >"$tmp/no-str.rs"
    if ( validate_source_layout "$tmp/no-str.rs" "$main_src" ) >/dev/null 2>&1; then die "selftest accepted missing STR"; fi
    sed 's/"str {store_value}, \[{target}\]"/"str {store_value}, [{result_words}]"/' "$src" >"$tmp/wrong-str.rs"
    if ( validate_source_layout "$tmp/wrong-str.rs" "$main_src" ) >/dev/null 2>&1; then die "selftest accepted wrong-target STR"; fi
    sed '/"strex {status}, {test_value}, \[{target}\]"/a\            "clrex",' "$src" >"$tmp/clrex.rs"
    if ( validate_source_layout "$tmp/clrex.rs" "$main_src" ) >/dev/null 2>&1; then die "selftest accepted CLREX"; fi
    sed 's/0x2000_f800/0x2000_f900/' "$src" >"$tmp/f900.rs"
    if ( validate_source_layout "$tmp/f900.rs" "$main_src" ) >/dev/null 2>&1; then die "selftest accepted f900 literal"; fi
    sed 's/0x2000_f800/0x2002_f800/' "$src" >"$tmp/alias.rs"
    if ( validate_source_layout "$tmp/alias.rs" "$main_src" ) >/dev/null 2>&1; then die "selftest accepted alias literal"; fi
    sed '/core::ptr::write_volatile(target, original);/d' "$src" >"$tmp/no-pre-restore.rs"
    if ( validate_source_layout "$tmp/no-pre-restore.rs" "$main_src" ) >/dev/null 2>&1; then die "selftest accepted missing precheck restore"; fi
    sed '/"str {original}, \[{target}\]"/d' "$src" >"$tmp/no-critical-restore.rs"
    if ( validate_source_layout "$tmp/no-critical-restore.rs" "$main_src" ) >/dev/null 2>&1; then die "selftest accepted missing critical restore"; fi
    sed 's/record\[23\] = checksum(&record);//' "$src" >"$tmp/no-checksum.rs"
    if ( validate_source_layout "$tmp/no-checksum.rs" "$main_src" ) >/dev/null 2>&1; then die "selftest accepted missing checksum"; fi
    sed '/core::ptr::write_volatile(mailbox, MAGIC);/d' "$src" >"$tmp/no-magic-last.rs"
    if ( validate_source_layout "$tmp/no-magic-last.rs" "$main_src" ) >/dev/null 2>&1; then die "selftest accepted missing magic-last"; fi
    sed 's/(24 << 16) | 4/(24 << 16) | 3/' "$src" >"$tmp/bad-format.rs"
    if ( validate_source_layout "$tmp/bad-format.rs" "$main_src" ) >/dev/null 2>&1; then die "selftest accepted wrong format"; fi
    sed 's/KIND_CANONICAL_SAMETGT_STR: u32 = 4/KIND_CANONICAL_SAMETGT_STR: u32 = 3/' "$src" >"$tmp/bad-kind.rs"
    if ( validate_source_layout "$tmp/bad-kind.rs" "$main_src" ) >/dev/null 2>&1; then die "selftest accepted wrong kind"; fi
    sed '/u32::from_le_bytes(\*b"SFX ")/,+1d' "$main_src" >"$tmp/no-sfx.rs"
    if ( validate_source_layout "$src" "$tmp/no-sfx.rs" ) >/dev/null 2>&1; then die "selftest accepted missing SFX marker"; fi
    awk '/u32::from_le_bytes\(\*b"SFX "\)/ { in_sfx = 1; print; next } in_sfx && /425/ { sub(/425/, "417"); in_sfx = 0 } { print }' "$main_src" >"$tmp/sfx-conflated.rs"
    if ( validate_source_layout "$src" "$tmp/sfx-conflated.rs" ) >/dev/null 2>&1; then die "selftest accepted conflated SFX marker"; fi
    if [[ -f "$raw_no_note_elf" ]] && ( validate_rp1_note "$raw_no_note_elf" ) >/dev/null 2>&1; then die "selftest accepted raw/no-note ELF"; fi
    validate_source_layout "$src" "$main_src"
    printf 'PASS: EXC1 sametgt STR source mutation selftest rejects unsafe variants\n'
}

if [[ "${1:-}" == "--selftest" ]]; then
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
full_dump=$(llvm-objdump -s "$elf")

! grep -Eiq '2002f800|00 f8 02 20|00f80220|2000f900|00 f9 00 20|00f90020' <<<"$full_dump" || die "ELF contains alias/f900 literal"
ldrex_count=$(grep -Eci '(^|[[:space:]])ldrex([[:space:]]|$)' <<<"$disasm" || true)
strex_count=$(grep -Eci '(^|[[:space:]])strex([[:space:]]|$)' <<<"$disasm" || true)
clrex_count=$(grep -Eci '(^|[[:space:]])clrex([[:space:]]|$)' <<<"$disasm" || true)
[[ "$ldrex_count" == 1 ]] || die "LDREX count $ldrex_count, expected 1"
[[ "$strex_count" == 1 ]] || die "STREX count $strex_count, expected 1"
[[ "$clrex_count" == 0 ]] || die "CLREX count $clrex_count, expected 0"

helper=$(awk '/^[0-9a-f]+ <exc1_shsram_canonical_sametgt_str_critical>:/ { keep = 1 } keep { print } keep && /^$/ { exit }' <<<"$disasm")
[[ -n "$helper" ]] || die "missing EXC1 critical helper"
grep -Eq 'cpsid[[:space:]]+i' <<<"$helper" || die "critical helper missing cpsid i"
grep -Eq 'dsb[[:space:]]+sy' <<<"$helper" || die "critical helper missing dsb sy"
grep -Eiq 'msr[[:space:]]+primask' <<<"$helper" || die "critical helper missing PRIMASK restore"

window=$(sed -n '/ldrex[[:space:]]/,+3p' <<<"$helper")
[[ "$(wc -l <<<"$window" | tr -d ' ')" == 4 ]] || die "critical window is not exactly LDREX/STR/STREX/DSB"
awk 'NR == 1 { ok = /ldrex[[:space:]]+[^,]+, \[[^],]+\]/ } NR == 2 { ok = ok && /str[[:space:]]+[^,]+, \[[^],]+\]/ } NR == 3 { ok = ok && /strex[[:space:]]+[^,]+, [^,]+, \[[^]]+\]/ } NR == 4 { ok = ok && /dsb[[:space:]]+sy/ } END { exit ok ? 0 : 1 }' <<<"$window" ||
    die "window is not LDREX; STR; STREX; DSB"
if grep -Eiq '(^|[[:space:]])(clrex|ldr|ldm|stm|push|pop|b|bl|bx|cbz|cbnz|svc|nop)([[:space:].]|$)' <<<"$window"; then
    die "forbidden instruction inside LDREX/STR/STREX/DSB window"
fi

grep -q '00f80020' <<<"$vector_dump" || die "MSP is not expected shared SRAM 0x2000f800"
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
run_count=$(grep -c 'exclusive_shsram_canonical_sametgt_str_interposed.*run_and_publish' <<<"$nm" || true)
[[ "$run_count" == 1 ]] || die "unexpected run_and_publish symbol count $run_count"

printf 'PASS: EXC1 canonical-sametgt-str LDREX=%s CLREX=%s STREX=%s window="%s"\n' \
    "$ldrex_count" "$clrex_count" "$strex_count" "$(tr '\n' ';' <<<"$window")"
printf 'PASS: RP1NOTE valid section=.note.rp1 size=0x0000c0 data=0x000000b0 type=0x52503101\n'
