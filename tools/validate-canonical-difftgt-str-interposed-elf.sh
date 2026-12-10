#!/usr/bin/env bash
set -euo pipefail

mode=validate
if [[ "${1:-}" == "--selftest" ]]; then
    mode=selftest
    shift
fi
elf=${1:-target/rp1/release/RP1.elf}
src=${2:-examples/minimal/src/exclusive_shsram_canonical_difftgt_str_interposed.rs}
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
    grep -q 'const MAGIC: u32 = u32::from_le_bytes(\*b"EXC2");' "$src_file" || die "source missing EXC2 magic"
    grep -q 'const FORMAT: u32 = (40 << 16) | 5;' "$src_file" || die "source missing 40-word format/kind"
    grep -q 'const TARGET_ADDR: u32 = 0x2000_f800;' "$src_file" || die "source missing canonical target"
    grep -q 'const OTHER_ADDR: u32 = 0x2000_f810;' "$src_file" || die "source missing canonical other"
    grep -q 'const TARGET_ALIAS_ADDR: u32 = 0x2002_f800;' "$src_file" || die "source missing target alias"
    grep -q 'const OTHER_ALIAS_ADDR: u32 = 0x2002_f810;' "$src_file" || die "source missing other alias"
    grep -q 'const WORDS: usize = 40;' "$src_file" || die "record is not 40 words"
    grep -q 'record\[39\] = checksum(&record);' "$src_file" || die "source missing checksum word39"
    grep -q 'core::ptr::write_volatile(mailbox, 0);' "$src_file" || die "source does not clear magic first"
    grep -q 'core::ptr::write_volatile(mailbox, MAGIC);' "$src_file" || die "source does not publish magic last"
    grep -Fq '"ldrex {loaded}, [{target}]"' "$src_file" || die "source missing LDREX target"
    grep -Fq '"str {other_store}, [{other}]"' "$src_file" || die "source missing ordinary STR other"
    grep -Fq '"strex {status}, {target_strex}, [{target}]"' "$src_file" || die "source missing STREX target"
    grep -Fq '"dsb sy",' "$src_file" || die "source missing DSB SY"
    ! grep -F '"str ' "$src_file" | grep -Fq '[{target_alias}]' || die "source writes target alias"
    ! grep -F '"str ' "$src_file" | grep -Fq '[{other_alias}]' || die "source writes other alias"
    grep -q 'core::ptr::write_volatile(target, target_precheck);' "$src_file" || die "source missing target precheck write"
    grep -q 'core::ptr::write_volatile(other, other_precheck);' "$src_file" || die "source missing other precheck write"
    grep -q 'core::ptr::write_volatile(target, target_original);' "$src_file" || die "source missing target restore write"
    grep -q 'core::ptr::write_volatile(other, other_original);' "$src_file" || die "source missing other restore write"
    grep -q 'pub const MAILBOX_ADDR: u32 = 0x2000_fc00;' crates/rp1-abi/src/debug.rs || die "debug mailbox base is not 0x2000fc00"
    grep -q 'exclusive-shsram-canonical-difftgt-str-interposed' examples/minimal/Cargo.toml || die "Cargo feature missing"
    grep -q 'mod exclusive_shsram_canonical_difftgt_str_interposed;' "$main_file" || die "main module gate missing"
    grep -q 'exclusive_shsram_canonical_difftgt_str_interposed::run_and_publish' "$main_file" || die "main dispatch missing"
    ! grep -q 'pulse_width22_50_edges' "$main_file" || die "main contains obsolete EXC2 50-edge helper"
    awk '
        /exclusive_shsram_canonical_difftgt_str_interposed::run_and_publish\(\)/ { seen_run = 1; next }
        seen_run && /pulse_width\(&mut gpio22, 360\);/ && !cal { cal = NR; next }
        seen_run && /pulse_width\(&mut gpio22, marker\);/ && cal && !mark { mark = NR; next }
        seen_run && /quiet_stop\(\);/ { exit cal && mark == cal + 1 ? 0 : 1 }
        END { exit cal && mark == cal + 1 ? 0 : 1 }
    ' "$main_file" || die "main missing exact EXC2 terminal pulse_width order"
    grep -q '401' "$main_file" || die "main missing ZERO marker 401"
    grep -q '417' "$main_file" || die "main missing FAIL marker 417"
    grep -q '425' "$main_file" || die "main missing SFX marker 425"
    grep -q '433' "$main_file" || die "main missing SPLT marker 433"
    grep -q '449' "$main_file" || die "main missing PFLT/fallback marker 449"
    awk '
        /core::arch::asm!\(/ { in_asm = 1; next }
        in_asm && /\);/ { exit }
        in_asm && index($0, "\"ldrex {loaded}, [{target}]\"") { ldrex = NR; next }
        in_asm && index($0, "\"str {other_store}, [{other}]\"") { strn = NR; next }
        in_asm && index($0, "\"strex {status}, {target_strex}, [{target}]\"") { strex = NR; next }
        in_asm && index($0, "\"dsb sy\"") && strex && !dsb { dsb = NR; next }
        END { exit ldrex && strn == ldrex + 1 && strex == strn + 1 && dsb == strex + 1 ? 0 : 1 }
    ' "$src_file" || die "source window is not adjacent LDREX/STR/STREX/DSB"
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
    cp "$main_src" "$tmp/main.rs"

    sed 's/"str {other_store}, \[{other}\]"/"str {other_store}, [{target}]"/' "$src" > "$tmp/same-target-str.rs"
    if ( validate_source_layout "$tmp/same-target-str.rs" "$main_src" ) >/dev/null 2>&1; then die "selftest accepted same-target STR"; fi
    sed 's/"ldrex {loaded}, \[{target}\]"/"ldrex {loaded}, [{target_alias}]"/' "$src" > "$tmp/alias-ldrex.rs"
    if ( validate_source_layout "$tmp/alias-ldrex.rs" "$main_src" ) >/dev/null 2>&1; then die "selftest accepted alias LDREX"; fi
    sed 's/"strex {status}, {target_strex}, \[{target}\]"/"strex {status}, {target_strex}, [{target_alias}]"/' "$src" > "$tmp/alias-strex.rs"
    if ( validate_source_layout "$tmp/alias-strex.rs" "$main_src" ) >/dev/null 2>&1; then die "selftest accepted alias STREX"; fi
    sed 's/0x2000_f810/0x2000_f820/' "$src" > "$tmp/wrong-other.rs"
    if ( validate_source_layout "$tmp/wrong-other.rs" "$main_src" ) >/dev/null 2>&1; then die "selftest accepted wrong other address"; fi
    sed '/"strex {status}, {target_strex}, \[{target}\]"/a\\            "nop",' "$src" > "$tmp/inserted.rs"
    if ( validate_source_layout "$tmp/inserted.rs" "$main_src" ) >/dev/null 2>&1; then die "selftest accepted inserted instruction"; fi
    sed 's/"dsb sy",//' "$src" > "$tmp/no-dsb.rs"
    if ( validate_source_layout "$tmp/no-dsb.rs" "$main_src" ) >/dev/null 2>&1; then die "selftest accepted missing DSB"; fi
    sed '/core::ptr::write_volatile(other, other_precheck);/d' "$src" > "$tmp/no-dual-precheck.rs"
    if ( validate_source_layout "$tmp/no-dual-precheck.rs" "$main_src" ) >/dev/null 2>&1; then die "selftest accepted missing dual precheck"; fi
    sed '/core::ptr::write_volatile(other, other_original);/d' "$src" > "$tmp/no-dual-restore.rs"
    if ( validate_source_layout "$tmp/no-dual-restore.rs" "$main_src" ) >/dev/null 2>&1; then die "selftest accepted missing dual restore"; fi
    sed 's/const FORMAT: u32 = (40 << 16) | 5;/const FORMAT: u32 = (40 << 16) | 4;/' "$src" > "$tmp/wrong-format.rs"
    if ( validate_source_layout "$tmp/wrong-format.rs" "$main_src" ) >/dev/null 2>&1; then die "selftest accepted wrong format"; fi
    sed 's/record\[39\] = checksum(&record);//' "$src" > "$tmp/no-checksum.rs"
    if ( validate_source_layout "$tmp/no-checksum.rs" "$main_src" ) >/dev/null 2>&1; then die "selftest accepted missing checksum"; fi
    sed '/core::ptr::write_volatile(mailbox, MAGIC);/d' "$src" > "$tmp/no-magic-last.rs"
    if ( validate_source_layout "$tmp/no-magic-last.rs" "$main_src" ) >/dev/null 2>&1; then die "selftest accepted missing magic-last"; fi
    sed '/pulse_width(&mut gpio22, 360);/d' "$main_src" > "$tmp/no-calibration.rs"
    if ( validate_source_layout "$src" "$tmp/no-calibration.rs" ) >/dev/null 2>&1; then die "selftest accepted marker conflation"; fi
    sed 's/pulse_width(&mut gpio22, marker);/pulse_width22_50_edges(&mut gpio22, marker);/' "$main_src" > "$tmp/obsolete-helper-call.rs"
    if ( validate_source_layout "$src" "$tmp/obsolete-helper-call.rs" ) >/dev/null 2>&1; then die "selftest accepted obsolete helper call"; fi
    cp "$main_src" "$tmp/obsolete-helper-def.rs"
    printf '\nfn pulse_width22_50_edges(_pin: &mut ConfiguredPin<22, Output>, _units: u32) {}\n' >> "$tmp/obsolete-helper-def.rs"
    if ( validate_source_layout "$src" "$tmp/obsolete-helper-def.rs" ) >/dev/null 2>&1; then die "selftest accepted obsolete helper definition"; fi
    if [[ -f "$no_note_fixture_elf" ]]; then
        cp "$no_note_fixture_elf" "$tmp/no-note.elf"
        llvm-objcopy --remove-section .note.rp1 "$tmp/no-note.elf"
        if ( validate_rp1_note "$tmp/no-note.elf" ) >/dev/null 2>&1; then die "selftest accepted no-note ELF fixture"; fi
    fi

    validate_source_layout "$src" "$tmp/main.rs"
    printf 'PASS: EXC2 source mutation selftest rejects unsafe variants\n'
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
sections=$(llvm-objdump -h "$elf")
ldrex_count=$(grep -Eci '(^|[[:space:]])ldrex([[:space:]]|$)' <<<"$disasm" || true)
str_count=$(grep -Eci '(^|[[:space:]])str(\.w)?([[:space:]]|$)' <<<"$(sed -n '/ldrex[[:space:]]/,+3p' <<<"$disasm")" || true)
strex_count=$(grep -Eci '(^|[[:space:]])strex([[:space:]]|$)' <<<"$disasm" || true)
clrex_count=$(grep -Eci '(^|[[:space:]])clrex([[:space:]]|$)' <<<"$disasm" || true)
[[ "$ldrex_count" == 1 ]] || die "LDREX count $ldrex_count, expected 1"
[[ "$str_count" == 1 ]] || die "window STR count $str_count, expected 1"
[[ "$strex_count" == 1 ]] || die "STREX count $strex_count, expected 1"
[[ "$clrex_count" == 0 ]] || die "CLREX count $clrex_count, expected 0"
helper=$(awk '/^[0-9a-f]+ <exc2_shsram_canonical_difftgt_str_critical>:/ { keep = 1 } keep { print } keep && /^$/ { exit }' <<<"$disasm")
[[ -n "$helper" ]] || die "missing exc2 critical helper"
grep -Eq 'cpsid[[:space:]]+i' <<<"$helper" || die "critical helper missing cpsid i"
grep -Eq 'dsb[[:space:]]+sy' <<<"$helper" || die "critical helper missing dsb sy"
grep -Eiq 'msr[[:space:]]+primask' <<<"$helper" || die "critical helper missing PRIMASK restore"
window=$(sed -n '/ldrex[[:space:]]/,+3p' <<<"$helper")
[[ "$(wc -l <<<"$window" | tr -d ' ')" == 4 ]] || die "critical window is not exactly four instructions"
grep -Eq 'ldrex[[:space:]]+[^,]+, \[[^]]+\]' <<<"$window" || die "window missing LDREX"
grep -Eq 'str(\.w)?[[:space:]]+[^,]+, \[[^]]+\]' <<<"$window" || die "window missing ordinary STR"
grep -Eq 'strex[[:space:]]+[^,]+, [^,]+, \[[^]]+\]' <<<"$window" || die "window missing STREX"
grep -Eq 'dsb[[:space:]]+sy' <<<"$window" || die "window missing final DSB"
if grep -Eiq '(^|[[:space:]])(ldr|ldm|stm|push|pop|b|bl|bx|cbz|cbnz|svc|clrex|nop)([[:space:].]|$)' <<<"$window"; then
    die "forbidden instruction inside LDREX/STR/STREX/DSB window"
fi
SECTIONS="$sections" python3 - <<'PY' || die "loadable section overlaps scratch/mailbox"
import os, re
regions = [(0x2000F800, 0x2000F814), (0x2000FC00, 0x2000FCA0)]
for line in os.environ["SECTIONS"].splitlines():
    m = re.match(r"\s*\d+\s+\S+\s+([0-9a-fA-F]+)\s+([0-9a-fA-F]+)\s+", line)
    if not m:
        continue
    size = int(m.group(1), 16)
    vma = int(m.group(2), 16)
    for start, end in regions:
        if size and vma < end and vma + size > start:
            raise SystemExit(1)
PY
run_count=$(grep -c 'exclusive_shsram_canonical_difftgt_str_interposed.*run_and_publish' <<<"$nm" || true)
[[ "$run_count" == 1 ]] || die "unexpected run_and_publish symbol count $run_count"
printf 'PASS: EXC2/40 canonical SHSRAM difftgt STR LDREX=%s STR=%s STREX=%s CLREX=%s window="%s"\n' \
    "$ldrex_count" "$str_count" "$strex_count" "$clrex_count" "$(tr '\n' ';' <<<"$window")"
printf 'PASS: RP1NOTE valid section=.note.rp1 size=0x0000c0 data=0x000000b0 type=0x52503101\n'
