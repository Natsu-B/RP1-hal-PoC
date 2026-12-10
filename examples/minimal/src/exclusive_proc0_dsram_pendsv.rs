#[cfg(target_arch = "arm")]
const MAGIC: u32 = u32::from_le_bytes(*b"EXP2");
const FORMAT: u32 = (40 << 16) | 2;
const WORDS: usize = 40;
const CHECKSUM_INDEX: usize = WORDS - 1;

#[cfg(target_arch = "arm")]
const TEST_MASK: u32 = 0xa5a5_5a5a;
#[cfg(target_arch = "arm")]
const DONE: u32 = u32::from_le_bytes(*b"DONE");
#[cfg(target_arch = "arm")]
const SKIP: u32 = u32::from_le_bytes(*b"SKIP");
#[cfg(target_arch = "arm")]
const FAIL: u32 = u32::from_le_bytes(*b"FAIL");
#[cfg(target_arch = "arm")]
const TARGET_ADDR: u32 = 0x1000_3ff0;

#[cfg(target_arch = "arm")]
const SCB_ICSR: *mut u32 = 0xe000_ed04 as *mut u32;
#[cfg(target_arch = "arm")]
const SCB_SHCSR: *const u32 = 0xe000_ed24 as *const u32;
#[cfg(target_arch = "arm")]
const SCB_ICTR: *const u32 = 0xe000_e004 as *const u32;
#[cfg(target_arch = "arm")]
const NVIC_ISER0: *const u32 = 0xe000_e100 as *const u32;
#[cfg(target_arch = "arm")]
const NVIC_ISER1: *const u32 = 0xe000_e104 as *const u32;
#[cfg(target_arch = "arm")]
const NVIC_ISPR0: *const u32 = 0xe000_e200 as *const u32;
#[cfg(target_arch = "arm")]
const NVIC_ISPR1: *const u32 = 0xe000_e204 as *const u32;
#[cfg(target_arch = "arm")]
const NVIC_IABR0: *const u32 = 0xe000_e300 as *const u32;
#[cfg(target_arch = "arm")]
const NVIC_IABR1: *const u32 = 0xe000_e304 as *const u32;
const PENDSVSET: u32 = 1 << 28;
#[cfg(target_arch = "arm")]
const PENDSVCLR: u32 = 1 << 27;
const PENDSTSET: u32 = 1 << 26;
const ISRPENDING: u32 = 1 << 22;
const NMIPENDSET: u32 = 1 << 31;
const ICSR_VECTACTIVE_MASK: u32 = 0x1ff;
const ICSR_VECTPENDING_SHIFT: u32 = 12;
const ICSR_VECTPENDING_MASK: u32 = 0x1ff << 12;
const PENDSV_EXCEPTION: u32 = 14;
#[cfg(target_arch = "arm")]
const SHCSR_PENDSVACT: u32 = 1 << 10;
const IRQ53_PENDING: u32 = 1 << 21;

#[cfg(target_arch = "arm")]
#[repr(C)]
struct CriticalResult {
    loaded: u32,
    status: u32,
    saved_primask: u32,
    pending_readback: u32,
}

#[derive(Clone, Copy)]
struct NvicSnapshot {
    ictr: u32,
    iser0: u32,
    iser1: u32,
    ispr0: u32,
    ispr1: u32,
    iabr0: u32,
    iabr1: u32,
}

#[cfg(target_arch = "arm")]
#[unsafe(no_mangle)]
static mut EXP1_PENDSV_COUNT: u32 = 0;

#[cfg(target_arch = "arm")]
#[unsafe(no_mangle)]
static mut EXP1_PENDSV_IPSR: u32 = 0;

#[cfg(target_arch = "arm")]
#[unsafe(no_mangle)]
static mut EXP1_PENDSV_ICSR: u32 = 0;

#[cfg(target_arch = "arm")]
#[unsafe(no_mangle)]
static mut EXP1_PENDSV_SHCSR: u32 = 0;

#[cfg(target_arch = "arm")]
#[unsafe(no_mangle)]
static mut EXP1_PENDSV_STACKED_PC: u32 = 0;

#[cfg(target_arch = "arm")]
#[unsafe(no_mangle)]
static mut EXP1_PENDSV_EXC_RETURN: u32 = 0;

#[cfg(target_arch = "arm")]
unsafe extern "C" {
    fn EXP1LdrexPendSvStrex(target: *mut u32, test_value: u32, result: *mut CriticalResult);
    static EXP2PendSvIsbBeforeStrex: u8;
    static EXP2PendSvStrex: u8;
}

#[cfg(target_arch = "arm")]
core::arch::global_asm!(
    r#"
    .syntax unified
    .thumb

    .section .text.EXP1_PendSV_Handler,"ax",%progbits
    .global EXP1_PendSV_Handler
    .type EXP1_PendSV_Handler,%function
    .thumb_func
EXP1_PendSV_Handler:
    mov r1, lr
    tst r1, #4
    ite eq
    mrseq r0, msp
    mrsne r0, psp
    mrs r2, ipsr
    b exp1_pendsv_rust
    .size EXP1_PendSV_Handler, . - EXP1_PendSV_Handler

    .section .text.EXP1LdrexPendSvStrex,"ax",%progbits
    .global EXP1LdrexPendSvStrex
    .type EXP1LdrexPendSvStrex,%function
    .thumb_func
EXP1LdrexPendSvStrex:
    push {{r4, r5, r6, lr}}
    mrs r4, primask
    str r4, [r2, #8]
    cpsid i
    ldr r5, =0xe000ed04
    ldr r6, =0x10000000
    str r6, [r5]
    dsb sy
    isb
    ldr r6, [r5]
    str r6, [r2, #12]
    ldrex r3, [r0]
    cpsie i
    .global EXP2PendSvIsbBeforeStrex
    .type EXP2PendSvIsbBeforeStrex,%function
EXP2PendSvIsbBeforeStrex:
    isb
    .global EXP2PendSvStrex
    .type EXP2PendSvStrex,%function
EXP2PendSvStrex:
    strex r12, r1, [r0]
    msr primask, r4
    dsb sy
    isb
    str r3, [r2, #0]
    str r12, [r2, #4]
    pop {{r4, r5, r6, pc}}
    .size EXP2PendSvIsbBeforeStrex, . - EXP2PendSvIsbBeforeStrex
    .size EXP2PendSvStrex, . - EXP2PendSvStrex
    .size EXP1LdrexPendSvStrex, . - EXP1LdrexPendSvStrex
"#
);

#[cfg(target_arch = "arm")]
#[inline(always)]
fn ipsr() -> u32 {
    let value: u32;
    unsafe {
        core::arch::asm!("mrs {}, ipsr", out(reg) value, options(nomem, nostack, preserves_flags));
    }
    value
}

#[cfg(target_arch = "arm")]
#[inline(always)]
fn masks() -> u32 {
    let primask: u32;
    let basepri: u32;
    let faultmask: u32;
    unsafe {
        core::arch::asm!("mrs {}, primask", out(reg) primask, options(nomem, nostack, preserves_flags));
        core::arch::asm!("mrs {}, basepri", out(reg) basepri, options(nomem, nostack, preserves_flags));
        core::arch::asm!("mrs {}, faultmask", out(reg) faultmask, options(nomem, nostack, preserves_flags));
    }
    primask | (basepri << 8) | (faultmask << 16)
}

#[cfg(target_arch = "arm")]
fn pack_masks(before: u32, after: u32) -> u32 {
    let before_pack = (before & 1) | (((before >> 16) & 1) << 1) | (before & 0xff00);
    let after_pack = (after & 1) | (((after >> 16) & 1) << 1) | (after & 0xff00);
    before_pack | (after_pack << 16)
}

fn checksum(words: &[u32; WORDS]) -> u32 {
    let mut value = 0;
    let mut index = 0;
    while index < CHECKSUM_INDEX {
        value ^= words[index];
        index += 1;
    }
    value
}

fn should_clear_pendsv(attempted: bool, final_icsr_ok: bool) -> bool {
    attempted && !final_icsr_ok
}

fn stacked_pc_is_legal(stacked_pc: u32, isb_pc: u32, strex_pc: u32) -> bool {
    stacked_pc == isb_pc || stacked_pc == strex_pc
}

#[cfg(target_arch = "arm")]
fn nvic_snapshot() -> NvicSnapshot {
    unsafe {
        NvicSnapshot {
            ictr: core::ptr::read_volatile(SCB_ICTR),
            iser0: core::ptr::read_volatile(NVIC_ISER0),
            iser1: core::ptr::read_volatile(NVIC_ISER1),
            ispr0: core::ptr::read_volatile(NVIC_ISPR0),
            ispr1: core::ptr::read_volatile(NVIC_ISPR1),
            iabr0: core::ptr::read_volatile(NVIC_IABR0),
            iabr1: core::ptr::read_volatile(NVIC_IABR1),
        }
    }
}

fn nvic_after_equals_before(before: &NvicSnapshot, after: &NvicSnapshot) -> bool {
    before.ictr == after.ictr
        && before.iser0 == after.iser0
        && before.iser1 == after.iser1
        && before.ispr0 == after.ispr0
        && before.ispr1 == after.ispr1
        && before.iabr0 == after.iabr0
        && before.iabr1 == after.iabr1
}

fn nvic_preflight_ok(nvic: &NvicSnapshot, icsr: u32) -> bool {
    let banks = (nvic.ictr & 0xf).wrapping_add(1);
    banks == 2
        && nvic.iser0 == 0
        && nvic.iser1 == 0
        && nvic.iabr0 == 0
        && nvic.iabr1 == 0
        && nvic.ispr0 == 0
        && nvic.ispr1 == IRQ53_PENDING
        && icsr
            & (ICSR_VECTACTIVE_MASK | ICSR_VECTPENDING_MASK | PENDSVSET | PENDSTSET | NMIPENDSET)
            == 0
        && icsr & ISRPENDING != 0
}

#[cfg(target_arch = "arm")]
#[unsafe(no_mangle)]
unsafe extern "C" fn exp1_pendsv_rust(frame: *const u32, exc_return: u32, handler_ipsr: u32) {
    let count = unsafe { core::ptr::read_volatile(core::ptr::addr_of!(EXP1_PENDSV_COUNT)) };
    unsafe {
        core::ptr::write_volatile(
            core::ptr::addr_of_mut!(EXP1_PENDSV_COUNT),
            count.wrapping_add(1),
        );
        core::ptr::write_volatile(core::ptr::addr_of_mut!(EXP1_PENDSV_IPSR), handler_ipsr);
        core::ptr::write_volatile(
            core::ptr::addr_of_mut!(EXP1_PENDSV_ICSR),
            core::ptr::read_volatile(SCB_ICSR),
        );
        core::ptr::write_volatile(
            core::ptr::addr_of_mut!(EXP1_PENDSV_SHCSR),
            core::ptr::read_volatile(SCB_SHCSR),
        );
        core::ptr::write_volatile(
            core::ptr::addr_of_mut!(EXP1_PENDSV_STACKED_PC),
            core::ptr::read_volatile(frame.add(6)),
        );
        core::ptr::write_volatile(core::ptr::addr_of_mut!(EXP1_PENDSV_EXC_RETURN), exc_return);
    }
}

#[cfg(target_arch = "arm")]
fn publish(mut record: [u32; WORDS]) {
    record[CHECKSUM_INDEX] = checksum(&record);
    let mailbox = rp1_hal::debug::MAILBOX_ADDR as usize as *mut u32;
    unsafe {
        core::ptr::write_volatile(mailbox, 0);
        let mut index = 1;
        while index < WORDS {
            core::ptr::write_volatile(mailbox.add(index), record[index]);
            index += 1;
        }
        core::arch::asm!("dsb sy", options(nostack, preserves_flags));
        core::ptr::write_volatile(mailbox, MAGIC);
        core::arch::asm!("dsb sy", options(nostack, preserves_flags));
    }
}

#[cfg(target_arch = "arm")]
pub fn run_and_publish() -> u32 {
    const _: () = assert!(WORDS * core::mem::size_of::<u32>() <= rp1_hal::debug::MAILBOX_SIZE);

    unsafe {
        core::ptr::write_volatile(core::ptr::addr_of_mut!(EXP1_PENDSV_COUNT), 0);
        core::ptr::write_volatile(core::ptr::addr_of_mut!(EXP1_PENDSV_IPSR), 0);
        core::ptr::write_volatile(core::ptr::addr_of_mut!(EXP1_PENDSV_ICSR), 0);
        core::ptr::write_volatile(core::ptr::addr_of_mut!(EXP1_PENDSV_SHCSR), 0);
        core::ptr::write_volatile(core::ptr::addr_of_mut!(EXP1_PENDSV_STACKED_PC), 0);
        core::ptr::write_volatile(core::ptr::addr_of_mut!(EXP1_PENDSV_EXC_RETURN), 0);
    }

    let target = TARGET_ADDR as usize as *mut u32;
    let original = unsafe { core::ptr::read_volatile(target) };
    let test_value = original ^ TEST_MASK;
    let nvic_before = nvic_snapshot();
    let thread_ipsr = ipsr();
    let thread_masks = masks();
    let icsr_before = unsafe { core::ptr::read_volatile(SCB_ICSR) };
    let shcsr_before = unsafe { core::ptr::read_volatile(SCB_SHCSR) };
    let audit_preflight = nvic_preflight_ok(&nvic_before, icsr_before);
    let no_relevant_exception = audit_preflight
        && thread_ipsr == 0
        && thread_masks == 0
        && shcsr_before & SHCSR_PENDSVACT == 0;

    let mut critical = CriticalResult {
        loaded: 0,
        status: 0xffff_ffff,
        saved_primask: 0xffff_ffff,
        pending_readback: 0,
    };
    let mut after_strex = original;
    let mut restored = original;

    if no_relevant_exception {
        unsafe {
            EXP1LdrexPendSvStrex(target, test_value, &mut critical);
            after_strex = core::ptr::read_volatile(target);
            core::ptr::write_volatile(target, original);
            core::arch::asm!("dsb sy", options(nostack, preserves_flags));
            restored = core::ptr::read_volatile(target);
        }
    }

    let icsr_after = unsafe { core::ptr::read_volatile(SCB_ICSR) };
    let thread_masks_after = masks();
    let packed_masks = pack_masks(thread_masks, thread_masks_after);
    let pendsv_count = unsafe { core::ptr::read_volatile(core::ptr::addr_of!(EXP1_PENDSV_COUNT)) };
    let pendsv_ipsr = unsafe { core::ptr::read_volatile(core::ptr::addr_of!(EXP1_PENDSV_IPSR)) };
    let pendsv_icsr = unsafe { core::ptr::read_volatile(core::ptr::addr_of!(EXP1_PENDSV_ICSR)) };
    let pendsv_shcsr = unsafe { core::ptr::read_volatile(core::ptr::addr_of!(EXP1_PENDSV_SHCSR)) };
    let pendsv_stacked_pc =
        unsafe { core::ptr::read_volatile(core::ptr::addr_of!(EXP1_PENDSV_STACKED_PC)) };
    let pendsv_exc_return =
        unsafe { core::ptr::read_volatile(core::ptr::addr_of!(EXP1_PENDSV_EXC_RETURN)) };
    let isb_pc = (core::ptr::addr_of!(EXP2PendSvIsbBeforeStrex) as usize as u32) & !1;
    let strex_pc = (core::ptr::addr_of!(EXP2PendSvStrex) as usize as u32) & !1;
    let pending_readback_ok = critical.pending_readback & PENDSVSET != 0
        && critical.pending_readback & ICSR_VECTACTIVE_MASK == 0
        && ((critical.pending_readback & ICSR_VECTPENDING_MASK) >> ICSR_VECTPENDING_SHIFT)
            == PENDSV_EXCEPTION;
    let final_icsr_ok = icsr_after == icsr_before;
    let nvic_after = nvic_snapshot();
    let nvic_restored = nvic_after_equals_before(&nvic_before, &nvic_after);
    let stacked_pc_ok = stacked_pc_is_legal(pendsv_stacked_pc, isb_pc, strex_pc);
    let handler_context = (pendsv_icsr & ICSR_VECTACTIVE_MASK) == PENDSV_EXCEPTION
        && pendsv_shcsr & SHCSR_PENDSVACT != 0
        && pendsv_exc_return == 0xffff_fff9;
    let pendsv_context = pendsv_ipsr == PENDSV_EXCEPTION && stacked_pc_ok && handler_context;
    let strex_zero = critical.status == 0 && after_strex == test_value;
    let strex_failed = critical.status == 1 && after_strex == original;
    let coherent = strex_zero || strex_failed;
    let clean_setup = no_relevant_exception && pending_readback_ok;
    let masks_ok = thread_masks == 0 && thread_masks_after == 0;

    let mut flags = 0u32;
    flags |= u32::from(target as usize as u32 == TARGET_ADDR);
    flags |= u32::from(TARGET_ADDR & 3 == 0) << 1;
    flags |= u32::from(thread_ipsr == 0) << 2;
    flags |= u32::from(masks_ok) << 3;
    flags |= u32::from(clean_setup) << 4;
    flags |= u32::from(pendsv_count == 1) << 5;
    flags |= u32::from(pendsv_ipsr == PENDSV_EXCEPTION) << 6;
    flags |= u32::from(stacked_pc_ok) << 7;
    flags |= u32::from(critical.loaded == original) << 8;
    flags |= u32::from(restored == original) << 9;
    flags |= u32::from(strex_zero) << 10;
    flags |= u32::from(strex_failed) << 11;
    flags |= u32::from(coherent) << 12;
    flags |= u32::from(handler_context) << 13;
    flags |= u32::from(final_icsr_ok) << 14;
    flags |= u32::from(audit_preflight) << 15;
    flags |= u32::from(nvic_restored) << 16;

    let completion = if !no_relevant_exception {
        SKIP
    } else if pendsv_count == 1
        && pendsv_context
        && final_icsr_ok
        && critical.saved_primask == 0
        && masks_ok
        && pending_readback_ok
        && critical.loaded == original
        && restored == original
        && coherent
        && nvic_restored
    {
        DONE
    } else {
        FAIL
    };

    if should_clear_pendsv(no_relevant_exception, final_icsr_ok) {
        unsafe {
            core::ptr::write_volatile(SCB_ICSR, PENDSVCLR);
            core::arch::asm!("dsb sy", "isb", options(nostack, preserves_flags));
        }
    }

    publish([
        MAGIC,
        FORMAT,
        flags,
        completion,
        TARGET_ADDR,
        original,
        test_value,
        critical.loaded,
        critical.status,
        after_strex,
        restored,
        thread_ipsr,
        packed_masks,
        icsr_before,
        critical.pending_readback,
        icsr_after,
        pendsv_count,
        pendsv_ipsr,
        pendsv_icsr,
        pendsv_shcsr,
        pendsv_stacked_pc,
        isb_pc,
        strex_pc,
        pendsv_exc_return,
        nvic_before.ictr,
        nvic_before.iser0,
        nvic_before.iser1,
        nvic_before.ispr0,
        nvic_before.ispr1,
        nvic_before.iabr0,
        nvic_before.iabr1,
        nvic_after.ictr,
        nvic_after.iser0,
        nvic_after.iser1,
        nvic_after.ispr0,
        nvic_after.ispr1,
        nvic_after.iabr0,
        nvic_after.iabr1,
        u32::from(audit_preflight) | (u32::from(nvic_restored) << 1),
        0,
    ]);
    completion
}

#[cfg(test)]
mod tests {
    #[test]
    fn xor_checksum_covers_words_0_to_38() {
        let mut words = [0u32; super::WORDS];
        words[0] = u32::from_le_bytes(*b"EXP2");
        words[1] = super::FORMAT;
        words[4] = 0x1000_3ff0;
        words[38] = 1;
        assert_eq!(
            super::checksum(&words),
            u32::from_le_bytes(*b"EXP2") ^ super::FORMAT ^ 0x1000_3ff0 ^ 1
        );
    }

    fn pending_vector(value: u32) -> u32 {
        (value & super::ICSR_VECTPENDING_MASK) >> super::ICSR_VECTPENDING_SHIFT
    }

    #[test]
    fn exact_flags_match_zero_and_fail_contract() {
        let common = (1 << 0)
            | (1 << 1)
            | (1 << 2)
            | (1 << 3)
            | (1 << 4)
            | (1 << 5)
            | (1 << 6)
            | (1 << 7)
            | (1 << 8)
            | (1 << 9)
            | (1 << 12)
            | (1 << 13)
            | (1 << 14)
            | (1 << 15)
            | (1 << 16);
        assert_eq!(common | (1 << 10), 0x1f7ff);
        assert_eq!(common | (1 << 11), 0x1fbff);
    }

    #[test]
    fn pending_readback_requires_pendsv_vector() {
        let ok = super::PENDSVSET | (super::PENDSV_EXCEPTION << super::ICSR_VECTPENDING_SHIFT);
        let wrong = super::PENDSVSET | (15 << super::ICSR_VECTPENDING_SHIFT);
        assert_eq!(pending_vector(ok), super::PENDSV_EXCEPTION);
        assert_ne!(pending_vector(wrong), super::PENDSV_EXCEPTION);
    }

    #[test]
    fn pendsv_cleanup_is_attempt_scoped() {
        assert!(!super::should_clear_pendsv(false, false));
        assert!(!super::should_clear_pendsv(false, true));
        assert!(!super::should_clear_pendsv(true, true));
        assert!(super::should_clear_pendsv(true, false));
    }

    #[test]
    fn stacked_pc_accepts_only_isb_or_strex() {
        assert!(super::stacked_pc_is_legal(
            0x2000_008c,
            0x2000_008c,
            0x2000_0090
        ));
        assert!(super::stacked_pc_is_legal(
            0x2000_0090,
            0x2000_008c,
            0x2000_0090
        ));
        assert!(!super::stacked_pc_is_legal(
            0x2000_008a,
            0x2000_008c,
            0x2000_0090
        ));
    }

    #[test]
    fn audit_preflight_requires_exact_disabled_irq53_state() {
        let ok = super::NvicSnapshot {
            ictr: 1,
            iser0: 0,
            iser1: 0,
            ispr0: 0,
            ispr1: super::IRQ53_PENDING,
            iabr0: 0,
            iabr1: 0,
        };
        assert!(super::nvic_preflight_ok(&ok, super::ISRPENDING));

        let mut enabled = ok;
        enabled.iser1 = 1 << 21;
        assert!(!super::nvic_preflight_ok(&enabled, super::ISRPENDING));

        let mut no_irq53 = ok;
        no_irq53.ispr1 = 0;
        assert!(!super::nvic_preflight_ok(&no_irq53, 0));

        assert!(!super::nvic_preflight_ok(
            &ok,
            super::ISRPENDING | (14 << 12)
        ));
        assert!(!super::nvic_preflight_ok(
            &ok,
            super::ISRPENDING | super::PENDSVSET
        ));
    }

    #[test]
    fn nvic_after_snapshot_must_match_before() {
        let before = super::NvicSnapshot {
            ictr: 1,
            iser0: 0,
            iser1: 0,
            ispr0: 0,
            ispr1: super::IRQ53_PENDING,
            iabr0: 0,
            iabr1: 0,
        };
        let mut after = before;
        assert!(super::nvic_after_equals_before(&before, &after));
        after.ispr1 = 0;
        assert!(!super::nvic_after_equals_before(&before, &after));
    }
}
