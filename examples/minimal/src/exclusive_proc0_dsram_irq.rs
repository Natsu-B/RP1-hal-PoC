#[cfg(target_arch = "arm")]
use core::sync::atomic::{AtomicU32, Ordering};

const MAGIC: u32 = u32::from_le_bytes(*b"EXI1");
const FORMAT: u32 = (16 << 16) | 1;
const WORDS: usize = 16;
const TARGET_ADDR: u32 = 0x1000_3ff0;
const TEST_MASK: u32 = 0x5a5a_a5a5;
const PASS: u32 = u32::from_le_bytes(*b"PASS");
const NNEG: u32 = u32::from_le_bytes(*b"NNEG");
const INCN: u32 = u32::from_le_bytes(*b"INCN");
const FAIL: u32 = u32::from_le_bytes(*b"FAIL");
const TIMER_BASE: usize = 0x400a_c000;
const ALARM0: *mut u32 = (TIMER_BASE + 0x10) as *mut u32;
const INTR: *mut u32 = (TIMER_BASE + 0x34) as *mut u32;
const INTE: *mut u32 = (TIMER_BASE + 0x38) as *mut u32;
const BIT0: u32 = 1;
const TIMEOUT_US: u64 = 250_000;

#[cfg(target_arch = "arm")]
static ISR_COUNT: AtomicU32 = AtomicU32::new(0);
#[cfg(target_arch = "arm")]
static ISR_IPSR: AtomicU32 = AtomicU32::new(0);
#[cfg(target_arch = "arm")]
static ISR_TIMER: AtomicU32 = AtomicU32::new(0);
#[cfg(target_arch = "arm")]
static ISR_ROUTE: AtomicU32 = AtomicU32::new(0);
#[cfg(target_arch = "arm")]
static ISR_PHASE: AtomicU32 = AtomicU32::new(0);

#[cfg(target_arch = "arm")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn TIMER0_ALARM0_IRQ26_CANDIDATE_IRQHandler() {
    let ipsr: u32;
    unsafe {
        core::arch::asm!("mrs {}, IPSR", out(reg) ipsr, options(nomem, nostack, preserves_flags));
    }
    let old = ISR_COUNT.fetch_add(1, Ordering::AcqRel);
    if old == 0 {
        ISR_IPSR.store(ipsr, Ordering::Relaxed);
        ISR_TIMER.store(super::read_timer0_interrupt_state().pack(), Ordering::Relaxed);
        ISR_ROUTE.store(
            rp1_rt::timer0_alarm0_irq26_candidate_route_snapshot().pack(),
            Ordering::Relaxed,
        );
        ISR_PHASE.store(1, Ordering::Release);
    }
    unsafe {
        core::ptr::write_volatile(INTE, 0);
        core::ptr::write_volatile(INTR, BIT0);
        core::arch::asm!("dsb sy", options(nostack, preserves_flags));
    }
}

fn checksum(words: &[u32; WORDS]) -> u32 {
    let mut value = 0;
    let mut index = 0;
    while index < WORDS - 1 {
        value ^= words[index];
        index += 1;
    }
    value
}

#[cfg(target_arch = "arm")]
fn wait_until_pending(start: u64) -> bool {
    while super::raw_timer_us().wrapping_sub(start) < TIMEOUT_US {
        let timer = super::read_timer0_interrupt_state();
        let route = rp1_rt::timer0_alarm0_irq26_candidate_route_snapshot();
        if timer.intr & BIT0 != 0 && timer.ints & BIT0 != 0 && route.ispr0 & (1 << 26) != 0 {
            return true;
        }
        core::hint::spin_loop();
    }
    false
}

#[cfg(target_arch = "arm")]
fn wait_until_isr(start: u64) -> bool {
    while super::raw_timer_us().wrapping_sub(start) < TIMEOUT_US {
        if ISR_PHASE.load(Ordering::Acquire) == 1 {
            return true;
        }
        core::hint::spin_loop();
    }
    false
}

#[cfg(target_arch = "arm")]
#[inline(never)]
unsafe fn ldrex_irq_strex(target: *mut u32, test_value: u32) -> (u32, u32) {
    let loaded: u32;
    let status: u32;
    unsafe {
        core::arch::asm!(
            "ldrex {loaded}, [{target}]",
            "cpsie i",
            "isb",
            "nop",
            "cpsid i",
            "strex {status}, {test_value}, [{target}]",
            loaded = out(reg) loaded,
            status = out(reg) status,
            target = in(reg) target,
            test_value = in(reg) test_value,
            options(nostack, preserves_flags),
        );
    }
    (loaded, status)
}

#[cfg(target_arch = "arm")]
pub fn run_and_publish() -> u32 {
    const _: () = assert!(WORDS * core::mem::size_of::<u32>() <= rp1_hal::debug::MAILBOX_SIZE);

    ISR_COUNT.store(0, Ordering::Relaxed);
    ISR_IPSR.store(0, Ordering::Relaxed);
    ISR_TIMER.store(0, Ordering::Relaxed);
    ISR_ROUTE.store(0, Ordering::Relaxed);
    ISR_PHASE.store(0, Ordering::Relaxed);

    let target = TARGET_ADDR as usize as *mut u32;
    let original = unsafe { core::ptr::read_volatile(target) };
    let test_value = original ^ TEST_MASK;
    let timer_before = super::read_timer0_interrupt_state();
    let route_before = rp1_rt::timer0_alarm0_irq26_candidate_route_snapshot();
    let mut route_saved = None;
    let mut flags = 0u32;
    let mut loaded = 0;
    let mut status = u32::MAX;
    let mut after_strex = original;
    let mut pending_timer = 0;
    let mut pending_route = 0;
    let mut elapsed = 0;
    let mut completion = FAIL;

    unsafe {
        core::ptr::write_volatile(target, original);
        core::ptr::write_volatile(INTE, 0);
        if timer_before.intr & BIT0 != 0 {
            core::ptr::write_volatile(INTR, BIT0);
        }
        core::arch::asm!("dsb sy", options(nostack, preserves_flags));
    }

    if timer_before.armed == 0 && timer_before.inte == 0 && timer_before.intf == 0 {
        flags |= 1 << 0;
    }
    if route_before.vtor == 0x2000_0000 {
        flags |= 1 << 1;
    }

    if flags & 0x3 == 0x3 {
        unsafe {
            route_saved = rp1_rt::prepare_timer0_alarm0_irq26_candidate_masked();
        }
    }

    if let Some(saved_primask) = route_saved {
        flags |= 1 << 2;
        unsafe {
            core::ptr::write_volatile(INTE, BIT0);
            core::ptr::write_volatile(ALARM0, super::raw_timer_us() as u32);
            core::arch::asm!("dsb sy", options(nostack, preserves_flags));
        }
        let start = super::raw_timer_us();
        if wait_until_pending(start) {
            flags |= 1 << 3;
            pending_timer = super::read_timer0_interrupt_state().pack();
            pending_route = rp1_rt::timer0_alarm0_irq26_candidate_route_snapshot().pack();
            unsafe {
                rp1_rt::enable_timer0_alarm0_irq26_candidate();
                (loaded, status) = ldrex_irq_strex(target, test_value);
            }
            let isr_seen = wait_until_isr(start);
            elapsed = core::cmp::min(super::raw_timer_us().wrapping_sub(start), TIMEOUT_US) as u32;
            after_strex = unsafe { core::ptr::read_volatile(target) };
            if isr_seen {
                flags |= 1 << 4;
            }
            unsafe {
                core::ptr::write_volatile(INTE, 0);
                core::ptr::write_volatile(INTR, BIT0);
                rp1_rt::restore_timer0_alarm0_irq26_candidate_masked(saved_primask);
                core::ptr::write_volatile(target, original);
                core::arch::asm!("dsb sy", options(nostack, preserves_flags));
            }
            let route_final = rp1_rt::timer0_alarm0_irq26_candidate_route_snapshot();
            let timer_final = super::read_timer0_interrupt_state();
            let restored = unsafe { core::ptr::read_volatile(target) };
            if ISR_COUNT.load(Ordering::Acquire) == 1 {
                flags |= 1 << 5;
            }
            if ISR_IPSR.load(Ordering::Relaxed)
                == rp1_rt::TIMER0_ALARM0_IRQ26_CANDIDATE_VECTOR_INDEX as u32
            {
                flags |= 1 << 6;
            }
            if loaded == original {
                flags |= 1 << 7;
            }
            if (status == 0 && after_strex == test_value)
                || (status != 0 && after_strex == original)
            {
                flags |= 1 << 8;
            }
            if restored == original {
                flags |= 1 << 9;
            }
            if route_final.pack() == 0x10 && timer_final.clean() {
                flags |= 1 << 10;
            }
            completion = if flags & 0x7ff == 0x7ff {
                PASS
            } else if isr_seen && loaded == original && after_strex == original {
                NNEG
            } else {
                INCN
            };
        } else {
            unsafe {
                core::ptr::write_volatile(INTE, 0);
                rp1_rt::restore_timer0_alarm0_irq26_candidate_masked(saved_primask);
                core::ptr::write_volatile(target, original);
                core::arch::asm!("dsb sy", options(nostack, preserves_flags));
            }
        }
    }

    let final_timer = super::read_timer0_interrupt_state().pack();
    let final_route = rp1_rt::timer0_alarm0_irq26_candidate_route_snapshot().pack();
    let restored = unsafe { core::ptr::read_volatile(target) };
    let mut record = [
        MAGIC,
        FORMAT,
        flags,
        completion,
        TARGET_ADDR,
        original,
        test_value,
        loaded,
        status,
        after_strex,
        restored,
        pending_timer,
        pending_route,
        final_timer,
        final_route,
        ISR_IPSR.load(Ordering::Relaxed),
        (ISR_COUNT.load(Ordering::Acquire) & 0xffff) | (core::cmp::min(elapsed, 0xffff) << 16),
        0,
    ];
    record[15] = checksum(&record);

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
    completion
}

#[cfg(test)]
mod tests {
    #[test]
    fn checksum_xors_words_0_to_14() {
        let mut words = [0u32; super::WORDS];
        words[0] = super::MAGIC;
        words[1] = super::FORMAT;
        words[4] = super::TARGET_ADDR;
        words[14] = 1;
        assert_eq!(
            super::checksum(&words),
            super::MAGIC ^ super::FORMAT ^ super::TARGET_ADDR ^ 1
        );
    }
}
