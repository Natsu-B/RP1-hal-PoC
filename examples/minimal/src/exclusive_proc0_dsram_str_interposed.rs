const MAGIC: u32 = u32::from_le_bytes(*b"EXI1");
const FORMAT: u32 = (16 << 16) | 1;
const WORDS: usize = 16;
const STORE_MASK: u32 = 0xa5a5_5a5a;
const STREX_MASK: u32 = 0x5a5a_a5a5;
const PASS: u32 = u32::from_le_bytes(*b"PASS");
const NNEG: u32 = u32::from_le_bytes(*b"NNEG");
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
unsafe extern "C" fn exi1_proc0_dsram_critical(
    target: *mut u32,
    store_value: u32,
    strex_value: u32,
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
            "str {store_value}, [{target}]",
            "strex {status}, {strex_value}, [{target}]",
            "dmb sy",
            "msr PRIMASK, {primask_before}",
            "mrs {primask_restored}, PRIMASK",
            target = in(reg) target,
            store_value = in(reg) store_value,
            strex_value = in(reg) strex_value,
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

fn completion(
    original: u32,
    store_value: u32,
    strex_value: u32,
    loaded: u32,
    status: u32,
    after: u32,
    restored: u32,
    primask_before: u32,
    primask_masked: u32,
    primask_restored: u32,
) -> u32 {
    let values_distinct =
        original != store_value && original != strex_value && store_value != strex_value;
    let primask_ok = primask_before == 0 && primask_masked == 1 && primask_restored == 0;

    if !values_distinct || loaded != original || restored != original || !primask_ok {
        FAIL
    } else if status == 0 && after == strex_value {
        PASS
    } else if status == 1 && after == store_value {
        NNEG
    } else {
        FAIL
    }
}

#[cfg(target_arch = "arm")]
pub fn run_and_publish() -> u32 {
    const _: () = assert!(WORDS * core::mem::size_of::<u32>() <= rp1_hal::debug::MAILBOX_SIZE);

    let target = TARGET_ADDR as usize as *mut u32;
    let original = unsafe { core::ptr::read_volatile(target) };
    let store_value = original ^ STORE_MASK;
    let strex_value = original ^ STREX_MASK;
    let critical = unsafe { exi1_proc0_dsram_critical(target, store_value, strex_value) };
    let after = unsafe { core::ptr::read_volatile(target) };
    unsafe {
        core::ptr::write_volatile(target, original);
        core::arch::asm!("dsb sy", options(nostack, preserves_flags));
    }
    let restored = unsafe { core::ptr::read_volatile(target) };

    let done = completion(
        original,
        store_value,
        strex_value,
        critical.loaded,
        critical.status,
        after,
        restored,
        critical.primask_before,
        critical.primask_masked,
        critical.primask_restored,
    );

    let mut flags = 0u32;
    flags |= u32::from(target as usize as u32 == TARGET_ADDR);
    flags |= u32::from(TARGET_ADDR & 3 == 0) << 1;
    flags |= u32::from(original != store_value) << 2;
    flags |= u32::from(original != strex_value) << 3;
    flags |= u32::from(store_value != strex_value) << 4;
    flags |= u32::from(critical.loaded == original) << 5;
    flags |= u32::from(critical.status == 0 && after == strex_value) << 6;
    flags |= u32::from(critical.status == 1 && after == store_value) << 7;
    flags |= u32::from(restored == original) << 8;
    flags |= u32::from(critical.primask_before == 0) << 9;
    flags |= u32::from(critical.primask_masked == 1) << 10;
    flags |= u32::from(critical.primask_restored == 0) << 11;
    flags |= u32::from(done == PASS || done == NNEG) << 12;

    let mut record = [
        MAGIC,
        FORMAT,
        flags,
        done,
        TARGET_ADDR,
        original,
        store_value,
        strex_value,
        critical.loaded,
        critical.status,
        after,
        restored,
        critical.primask_before,
        critical.primask_masked,
        critical.primask_restored,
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
    done
}

#[cfg(test)]
mod tests {
    #[test]
    fn xor_checksum_covers_words_0_to_14() {
        let mut words = [0u32; super::WORDS];
        words[0] = super::MAGIC;
        words[1] = super::FORMAT;
        words[4] = 0x1000_3ff0;
        words[14] = 1;
        assert_eq!(
            super::checksum(&words),
            super::MAGIC ^ super::FORMAT ^ 0x1000_3ff0 ^ 1
        );
    }

    #[test]
    fn classifies_zero_status_strex_effect_as_pass() {
        let original = 0x1122_3344;
        let store = original ^ super::STORE_MASK;
        let strex = original ^ super::STREX_MASK;
        assert_eq!(
            super::completion(
                original, store, strex, original, 0, strex, original, 0, 1, 0
            ),
            super::PASS
        );
    }

    #[test]
    fn classifies_failed_strex_with_store_effect_as_negative() {
        let original = 0x1122_3344;
        let store = original ^ super::STORE_MASK;
        let strex = original ^ super::STREX_MASK;
        assert_eq!(
            super::completion(
                original, store, strex, original, 1, store, original, 0, 1, 0
            ),
            super::NNEG
        );
    }
}
