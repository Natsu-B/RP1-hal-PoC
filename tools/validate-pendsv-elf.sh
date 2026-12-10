#!/usr/bin/env bash
set -euo pipefail

elf=${1:-target/rp1/release/RP1.elf}
src=${2:-examples/minimal/src/exclusive_proc0_dsram_pendsv.rs}
tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT

die() {
    printf 'FAIL: %s\n' "$1" >&2
    exit 1
}

[[ -f "$elf" ]] || die "missing ELF: $elf"
[[ -f "$src" ]] || die "missing source: $src"
grep -q 'const ICSR_VECTPENDING_SHIFT: u32 = 12;' "$src" || die "source missing VECTPENDING_SHIFT"
grep -q '== PENDSV_EXCEPTION' "$src" || die "source missing exact PendSV pending vector gate"
grep -q 'should_clear_pendsv(no_relevant_exception, final_icsr_ok)' "$src" || die "cleanup is not attempt-scoped"

disasm=$(llvm-objdump -d "$elf")
ldrex_count=$(grep -Eci '(^|[[:space:]])ldrex([[:space:]]|$)' <<<"$disasm" || true)
strex_count=$(grep -Eci '(^|[[:space:]])strex([[:space:]]|$)' <<<"$disasm" || true)
clrex_count=$(grep -Eci '(^|[[:space:]])clrex([[:space:]]|$)' <<<"$disasm" || true)
[[ "$ldrex_count" == 1 ]] || die "LDREX count $ldrex_count, expected 1"
[[ "$strex_count" == 1 ]] || die "STREX count $strex_count, expected 1"
[[ "$clrex_count" == 0 ]] || die "CLREX count $clrex_count, expected 0"

handler_hex=$(llvm-nm -n "$elf" | awk '$3 == "EXP1_PendSV_Handler" { print "0x" $1; exit }')
[[ -n "$handler_hex" ]] || die "missing EXP1_PendSV_Handler"

llvm-objcopy --dump-section .vector_table="$tmp" "$elf"
vector14=$(od -An -j56 -N4 -tu4 "$tmp" | tr -d ' ')
expected=$((handler_hex + 1))
[[ "$vector14" == "$expected" ]] || die "vector14 $vector14, expected $expected"

helper=$(sed -n '/<EXP1LdrexPendSvStrex>/,/<_ZN/p' <<<"$disasm")
grep -Eq 'push[[:space:]]+\{r4, r5, r6, lr\}' <<<"$helper" || die "helper does not save r4-r6/lr"
grep -Eq 'pop[[:space:]]+\{r4, r5, r6, pc\}' <<<"$helper" || die "helper does not restore r4-r6/pc"
grep -Eq 'cpsid[[:space:]]+i' <<<"$helper" || die "helper does not mask before pending set"
grep -Eq 'str[[:space:]].*\[r5\]' <<<"$helper" || die "helper does not set ICSR before LDREX"
grep -Eq 'ldrex[[:space:]]+r3, \[r0\]' <<<"$helper" || die "missing expected LDREX form"
grep -Eq 'cpsie[[:space:]]+i' <<<"$helper" || die "missing CPSIE in exclusive window"
grep -Eq 'strex[[:space:]]+r12, r1, \[r0\]' <<<"$disasm" || die "missing expected STREX form"

push_line=$(grep -En 'push[[:space:]]+\{r4, r5, r6, lr\}' <<<"$disasm" | head -1 | cut -d: -f1)
ldrex_line=$(grep -En 'ldrex[[:space:]]+r3, \[r0\]' <<<"$disasm" | head -1 | cut -d: -f1)
strex_line=$(grep -En 'strex[[:space:]]+r12, r1, \[r0\]' <<<"$disasm" | head -1 | cut -d: -f1)
pop_line=$(grep -En 'pop[[:space:]]+\{r4, r5, r6, pc\}' <<<"$disasm" | head -1 | cut -d: -f1)
[[ "$push_line" -lt "$ldrex_line" ]] || die "save is not before LDREX"
[[ "$strex_line" -lt "$pop_line" ]] || die "restore is not after STREX"

window=$(sed -n '/ldrex[[:space:]]\+r3, \[r0\]/,/strex[[:space:]]\+r12, r1, \[r0\]/p' <<<"$disasm" | sed '1d;$d')
if grep -Eiq '(^|[[:space:]])(ldr|str|ldm|stm|push|pop|b|bl|bx|cbz|cbnz)([[:space:].]|$)' <<<"$window"; then
    die "memory or branch instruction inside LDREX/STREX window"
fi
grep -Eq 'cpsie[[:space:]]+i' <<<"$window" || die "exclusive window missing CPSIE"
grep -Eq 'isb' <<<"$window" || die "exclusive window missing ISB"

handler=$(sed -n '/<EXP1_PendSV_Handler>/,/<EXP1LdrexPendSvStrex>/p' <<<"$disasm")
handler="$handler"$'\n'"$(sed -n '/<exp1_pendsv_rust>/,/^$/p' <<<"$disasm")"
if grep -Eiq '(^|[[:space:]])(ldrex|strex|clrex)([[:space:].]|$)' <<<"$handler"; then
    die "handler contains exclusive instruction"
fi
if grep -Eiq 'e000ed1[89c]|e000ed20|shpr|basepri|faultmask' <<<"$handler"; then
    die "handler touches forbidden priority/mask register"
fi

printf 'PASS: exclusive inventory LDREX=%s STREX=%s CLREX=%s vector14=%s handler=0x%x\n' \
    "$ldrex_count" "$strex_count" "$clrex_count" "$vector14" "$handler_hex"
