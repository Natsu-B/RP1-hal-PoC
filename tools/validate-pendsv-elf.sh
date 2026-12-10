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
grep -q 'const MAGIC: u32 = u32::from_le_bytes(\*b"EXP2");' "$src" || die "source missing EXP2 magic"
grep -q 'const FORMAT: u32 = (40 << 16) | 2;' "$src" || die "source missing EXP2 format"
grep -q 'const WORDS: usize = 40;' "$src" || die "source missing 40-word ABI"
grep -q 'const ICSR_VECTPENDING_SHIFT: u32 = 12;' "$src" || die "source missing VECTPENDING_SHIFT"
grep -q '== PENDSV_EXCEPTION' "$src" || die "source missing exact PendSV pending vector gate"
grep -q 'should_clear_pendsv(no_relevant_exception, final_icsr_ok)' "$src" || die "cleanup is not attempt-scoped"
grep -q 'const SCB_ICTR: \*const u32 = 0xe000_e004 as \*const u32;' "$src" || die "source missing ICTR read contract"
grep -q 'const NVIC_ISER0: \*const u32 = 0xe000_e100 as \*const u32;' "$src" || die "source missing ISER0 read contract"
grep -q 'const NVIC_ISER1: \*const u32 = 0xe000_e104 as \*const u32;' "$src" || die "source missing ISER1 read contract"
grep -q 'const NVIC_ISPR0: \*const u32 = 0xe000_e200 as \*const u32;' "$src" || die "source missing ISPR0 read contract"
grep -q 'const NVIC_ISPR1: \*const u32 = 0xe000_e204 as \*const u32;' "$src" || die "source missing ISPR1 read contract"
grep -q 'const NVIC_IABR0: \*const u32 = 0xe000_e300 as \*const u32;' "$src" || die "source missing IABR0 read contract"
grep -q 'const NVIC_IABR1: \*const u32 = 0xe000_e304 as \*const u32;' "$src" || die "source missing IABR1 read contract"
grep -q 'nvic.ispr1 == IRQ53_PENDING' "$src" || die "source missing exact IRQ53 pending preflight"
grep -q 'icsr_after == icsr_before' "$src" || die "source missing exact final ICSR equality"
grep -q 'nvic_after_equals_before(&nvic_before, &nvic_after)' "$src" || die "source missing exact final NVIC equality"
grep -q 'stacked_pc_is_legal(pendsv_stacked_pc, isb_pc, strex_pc)' "$src" || die "source missing dual legal stacked-PC gate"
if grep -Eq 'write_volatile\([^;]*(NVIC|SCB_ICTR|ISER|ISPR|IABR)' "$src"; then
    die "source writes read-only audit register"
fi

disasm=$(llvm-objdump -d "$elf")
ldrex_count=$(grep -Eci '(^|[[:space:]])ldrex([[:space:]]|$)' <<<"$disasm" || true)
strex_count=$(grep -Eci '(^|[[:space:]])strex([[:space:]]|$)' <<<"$disasm" || true)
clrex_count=$(grep -Eci '(^|[[:space:]])clrex([[:space:]]|$)' <<<"$disasm" || true)
[[ "$ldrex_count" == 1 ]] || die "LDREX count $ldrex_count, expected 1"
[[ "$strex_count" == 1 ]] || die "STREX count $strex_count, expected 1"
[[ "$clrex_count" == 0 ]] || die "CLREX count $clrex_count, expected 0"

handler_hex=$(llvm-nm -n "$elf" | awk '$3 == "EXP1_PendSV_Handler" { print "0x" $1; exit }')
[[ -n "$handler_hex" ]] || die "missing EXP1_PendSV_Handler"
isb_hex=$(llvm-nm -n "$elf" | awk '$3 == "EXP2PendSvIsbBeforeStrex" { print "0x" $1; exit }')
strex_hex=$(llvm-nm -n "$elf" | awk '$3 == "EXP2PendSvStrex" { print "0x" $1; exit }')
[[ -n "$isb_hex" ]] || die "missing EXP2PendSvIsbBeforeStrex"
[[ -n "$strex_hex" ]] || die "missing EXP2PendSvStrex"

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
grep -Eq '<EXP2PendSvIsbBeforeStrex>' <<<"$window" || die "exclusive window missing ISB legal-PC symbol"
grep -Eq '<EXP2PendSvStrex>' <<<"$disasm" || die "exclusive window missing STREX legal-PC symbol"

handler=$(sed -n '/<EXP1_PendSV_Handler>/,/<EXP1LdrexPendSvStrex>/p' <<<"$disasm")
handler="$handler"$'\n'"$(sed -n '/<exp1_pendsv_rust>/,/^$/p' <<<"$disasm")"
if grep -Eiq '(^|[[:space:]])(ldrex|strex|clrex)([[:space:].]|$)' <<<"$handler"; then
    die "handler contains exclusive instruction"
fi
if grep -Eiq 'e000ed1[89c]|e000ed20|shpr|basepri|faultmask' <<<"$handler"; then
    die "handler touches forbidden priority/mask register"
fi

printf 'PASS: EXP2/40 LDREX=%s STREX=%s CLREX=%s vector14=%s handler=0x%x isb=%s strex=%s\n' \
    "$ldrex_count" "$strex_count" "$clrex_count" "$vector14" "$handler_hex" "$isb_hex" "$strex_hex"
