const MAGIC: u32 = u32::from_le_bytes(*b"EXD1");
const FORMAT: u32 = (16 << 16) | 1;
const WORDS: usize = 16;
#[cfg(target_arch = "arm")]
const TEST_MASK: u32 = 0xa5a5_5a5a;
#[cfg(target_arch = "arm")]
const PASS: u32 = u32::from_le_bytes(*b"PASS");
#[cfg(target_arch = "arm")]
const NNEG: u32 = u32::from_le_bytes(*b"NNEG");
#[cfg(target_arch = "arm")]
const INCN: u32 = u32::from_le_bytes(*b"INCN");
#[cfg(target_arch = "arm")]
const FAIL: u32 = u32::from_le_bytes(*b"FAIL");
#[cfg(target_arch = "arm")]
const TARGET_ADDR: u32 = 0x1000_3ff0;

#[cfg(target_arch = "arm")]
#[derive(Clone, Copy)]
#[repr(C)]
struct CriticalResult {
    loaded: u32,
    status: u32,
    primask_before: u32,
    primask_masked: u32,
    primask_restored: u32,
}

#[cfg(target_arch = "arm")]
#[unsafe(no_mangle)]
#[inline(never)]
unsafe extern "C" fn exd1_proc0_dsram_critical(
    target: *mut u32,
    test_value: u32,
) -> CriticalResult {
    let loaded: u32;
    let status: u32;
    let primask_before: u32;
    let primask_masked: u32;
    let primask_restored: u32;
    unsafe {
        core::arch::asm!(
            "mrs {primask_before}, PRIMASK",
            "cpsid i",
            "mrs {primask_masked}, PRIMASK",
            "dmb sy",
            "ldrex {loaded}, [{target}]",
            "strex {status}, {test_value}, [{target}]",
            "dmb sy",
            "msr PRIMASK, {primask_before}",
            "mrs {primask_restored}, PRIMASK",
            target = in(reg) target,
            test_value = in(reg) test_value,
            loaded = out(reg) loaded,
            status = out(reg) status,
            primask_before = out(reg) primask_before,
            primask_masked = out(reg) primask_masked,
            primask_restored = out(reg) primask_restored,
            options(nostack, preserves_flags),
        );
    }
    CriticalResult {
        loaded,
        status,
        primask_before,
        primask_masked,
        primask_restored,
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
pub fn run_and_publish() -> u32 {
    const _: () = assert!(WORDS * core::mem::size_of::<u32>() <= rp1_hal::debug::MAILBOX_SIZE);

    let target = TARGET_ADDR as usize as *mut u32;
    let original = unsafe { core::ptr::read_volatile(target) };
    let test_value = original ^ TEST_MASK;
    let critical = unsafe { exd1_proc0_dsram_critical(target, test_value) };
    let after_strex = unsafe { core::ptr::read_volatile(target) };
    unsafe {
        core::ptr::write_volatile(target, original);
        core::arch::asm!("dsb sy", options(nostack, preserves_flags));
    }
    let restored = unsafe { core::ptr::read_volatile(target) };
    let sequence_count = 1;

    let mut flags = 0u32;
    flags |= u32::from(target as usize as u32 == TARGET_ADDR);
    flags |= u32::from(TARGET_ADDR & 3 == 0) << 1;
    flags |= u32::from(sequence_count == 1) << 2;
    flags |= u32::from(critical.loaded == original) << 3;
    flags |= u32::from(after_strex == test_value) << 4;
    flags |= u32::from(restored == original) << 5;
    flags |= u32::from(critical.primask_masked & 1 == 1) << 6;
    flags |= u32::from(critical.primask_restored == critical.primask_before) << 7;
    flags |= 1 << 8;

    let restored_ok = restored == original && critical.primask_restored == critical.primask_before;
    let completion = if !restored_ok {
        FAIL
    } else if critical.loaded == original && after_strex == test_value {
        PASS
    } else if critical.loaded == original && after_strex == original {
        NNEG
    } else {
        INCN
    };

    let mut record = [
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
        critical.primask_before,
        critical.primask_masked,
        critical.primask_restored,
        sequence_count,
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
    fn xor_checksum_covers_words_0_to_14() {
        let mut words = [0u32; super::WORDS];
        words[0] = super::MAGIC;
        words[1] = super::FORMAT;
        words[4] = 268_451_824;
        words[14] = 1;
        assert_eq!(
            super::checksum(&words),
            super::MAGIC ^ super::FORMAT ^ 268_451_824 ^ 1
        );
    }
}
