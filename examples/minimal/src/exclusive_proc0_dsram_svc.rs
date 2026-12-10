use core::sync::atomic::{AtomicU32, Ordering};

const MAGIC: u32 = u32::from_le_bytes(*b"EXS1");
const FORMAT: u32 = (24 << 16) | 1;
const WORDS: usize = 24;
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
const SCB_ICSR: *const u32 = 0xe000_ed04 as *const u32;
#[cfg(target_arch = "arm")]
const SCB_SHCSR: *const u32 = 0xe000_ed24 as *const u32;
#[cfg(target_arch = "arm")]
const ICSR_RELEVANT_PENDING: u32 = (0x1ff << 12) | (1 << 26) | (1 << 28);
#[cfg(target_arch = "arm")]
const SHCSR_RELEVANT_SVC: u32 = (1 << 7) | (1 << 15);

#[cfg(target_arch = "arm")]
#[repr(C)]
struct CriticalResult {
    loaded: u32,
    status: u32,
}

#[cfg(target_arch = "arm")]
static SVC_COUNT: AtomicU32 = AtomicU32::new(0);
#[cfg(target_arch = "arm")]
static SVC_IPSR: AtomicU32 = AtomicU32::new(0);
#[cfg(target_arch = "arm")]
static SVC_ICSR: AtomicU32 = AtomicU32::new(0);
#[cfg(target_arch = "arm")]
static SVC_SHCSR: AtomicU32 = AtomicU32::new(0);
#[cfg(target_arch = "arm")]
static SVC_STACKED_PC: AtomicU32 = AtomicU32::new(0);
#[cfg(target_arch = "arm")]
static SVC_EXC_RETURN: AtomicU32 = AtomicU32::new(0);

#[cfg(target_arch = "arm")]
unsafe extern "C" {
    fn EXS1LdrexSvcStrex(target: *mut u32, test_value: u32, result: *mut CriticalResult);
    static EXS1SvcResume: u8;
}

#[cfg(target_arch = "arm")]
core::arch::global_asm!(
    r#"
    .syntax unified
    .thumb

    .section .text.EXS1_SVCall_Handler,"ax",%progbits
    .global EXS1_SVCall_Handler
    .type EXS1_SVCall_Handler,%function
    .thumb_func
EXS1_SVCall_Handler:
    mov r1, lr
    tst r1, #4
    ite eq
    mrseq r0, msp
    mrsne r0, psp
    b exs1_svc_rust
    .size EXS1_SVCall_Handler, . - EXS1_SVCall_Handler

    .section .text.EXS1LdrexSvcStrex,"ax",%progbits
    .global EXS1LdrexSvcStrex
    .type EXS1LdrexSvcStrex,%function
    .thumb_func
EXS1LdrexSvcStrex:
    ldrex r3, [r0]
    svc #0
    .global EXS1SvcResume
    .type EXS1SvcResume,%function
EXS1SvcResume:
    strex r12, r1, [r0]
    str r3, [r2, #0]
    str r12, [r2, #4]
    bx lr
    .size EXS1SvcResume, . - EXS1SvcResume
    .size EXS1LdrexSvcStrex, . - EXS1LdrexSvcStrex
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

fn checksum(words: &[u32; WORDS]) -> u32 {
    let mut value = 0;
    let mut index = 0;
    while index < CHECKSUM_INDEX {
        value ^= words[index];
        index += 1;
    }
    value
}

#[cfg(target_arch = "arm")]
#[unsafe(no_mangle)]
unsafe extern "C" fn exs1_svc_rust(frame: *const u32, exc_return: u32) {
    let svc_count = SVC_COUNT.load(Ordering::Relaxed).wrapping_add(1);
    SVC_COUNT.store(svc_count, Ordering::Relaxed);
    SVC_IPSR.store(ipsr(), Ordering::Relaxed);
    unsafe {
        SVC_ICSR.store(core::ptr::read_volatile(SCB_ICSR), Ordering::Relaxed);
        SVC_SHCSR.store(core::ptr::read_volatile(SCB_SHCSR), Ordering::Relaxed);
        SVC_STACKED_PC.store(core::ptr::read_volatile(frame.add(6)), Ordering::Relaxed);
    }
    SVC_EXC_RETURN.store(exc_return, Ordering::Relaxed);
    unsafe {
        core::arch::asm!("dsb sy", "isb", options(nostack, preserves_flags));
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

    SVC_COUNT.store(0, Ordering::Relaxed);
    SVC_IPSR.store(0, Ordering::Relaxed);
    SVC_ICSR.store(0, Ordering::Relaxed);
    SVC_SHCSR.store(0, Ordering::Relaxed);
    SVC_STACKED_PC.store(0, Ordering::Relaxed);
    SVC_EXC_RETURN.store(0, Ordering::Relaxed);

    let target = TARGET_ADDR as usize as *mut u32;
    let original = unsafe { core::ptr::read_volatile(target) };
    let test_value = original ^ TEST_MASK;
    let thread_ipsr = ipsr();
    let thread_masks = masks();
    let icsr_before = unsafe { core::ptr::read_volatile(SCB_ICSR) };
    let shcsr_before = unsafe { core::ptr::read_volatile(SCB_SHCSR) };
    let no_relevant_exception = thread_ipsr == 0
        && thread_masks == 0
        && icsr_before & (0x1ff | ICSR_RELEVANT_PENDING) == 0
        && shcsr_before & SHCSR_RELEVANT_SVC == 0;

    let mut critical = CriticalResult {
        loaded: 0,
        status: 0xffff_ffff,
    };
    let mut after_strex = original;
    let mut restored = original;

    if no_relevant_exception {
        unsafe {
            EXS1LdrexSvcStrex(target, test_value, &mut critical);
            after_strex = core::ptr::read_volatile(target);
            core::ptr::write_volatile(target, original);
            core::arch::asm!("dsb sy", options(nostack, preserves_flags));
            restored = core::ptr::read_volatile(target);
        }
    }

    let svc_count = SVC_COUNT.load(Ordering::Relaxed);
    let svc_ipsr = SVC_IPSR.load(Ordering::Relaxed);
    let svc_icsr = SVC_ICSR.load(Ordering::Relaxed);
    let svc_shcsr = SVC_SHCSR.load(Ordering::Relaxed);
    let svc_stacked_pc = SVC_STACKED_PC.load(Ordering::Relaxed);
    let svc_exc_return = SVC_EXC_RETURN.load(Ordering::Relaxed);
    let expected_resume = (core::ptr::addr_of!(EXS1SvcResume) as usize as u32) & !1;
    let strex_zero = critical.status == 0 && after_strex == test_value;
    let strex_failed = critical.status == 1 && after_strex == original;
    let coherent = strex_zero || strex_failed;
    let svc_context = (svc_icsr & 0x1ff) == 11
        && (svc_shcsr & (1 << 7)) != 0
        && svc_exc_return == 0xffff_fff9;

    let mut flags = 0u32;
    flags |= u32::from(target as usize as u32 == TARGET_ADDR);
    flags |= u32::from(TARGET_ADDR & 3 == 0) << 1;
    flags |= u32::from(thread_ipsr == 0) << 2;
    flags |= u32::from(thread_masks == 0) << 3;
    flags |= u32::from(no_relevant_exception) << 4;
    flags |= u32::from(svc_count == 1) << 5;
    flags |= u32::from(svc_ipsr == 11) << 6;
    flags |= u32::from(svc_stacked_pc == expected_resume) << 7;
    flags |= u32::from(critical.loaded == original) << 8;
    flags |= u32::from(restored == original) << 9;
    flags |= u32::from(strex_zero) << 10;
    flags |= u32::from(strex_failed) << 11;
    flags |= u32::from(coherent) << 12;

    let completion = if !no_relevant_exception {
        SKIP
    } else if svc_count == 1
        && svc_ipsr == 11
        && svc_stacked_pc == expected_resume
        && svc_context
        && critical.loaded == original
        && restored == original
        && coherent
    {
        DONE
    } else {
        FAIL
    };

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
        thread_masks,
        icsr_before,
        shcsr_before,
        svc_count,
        svc_ipsr,
        svc_icsr,
        svc_shcsr,
        svc_stacked_pc,
        expected_resume,
        svc_exc_return,
        1,
        0,
    ]);
    completion
}

#[cfg(test)]
mod tests {
    #[test]
    fn xor_checksum_covers_words_0_to_22() {
        let mut words = [0u32; super::WORDS];
        words[0] = super::MAGIC;
        words[1] = super::FORMAT;
        words[4] = 0x1000_3ff0;
        words[22] = 1;
        assert_eq!(
            super::checksum(&words),
            super::MAGIC ^ super::FORMAT ^ 0x1000_3ff0 ^ 1
        );
    }
}
