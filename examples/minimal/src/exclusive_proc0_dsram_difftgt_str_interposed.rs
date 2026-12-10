const MAGIC: u32 = u32::from_le_bytes(*b"EXD2");
const FORMAT: u32 = (24 << 16) | 1;
const WORDS: usize = 24;
const OTHER_MASK: u32 = 0xa5a5_5a5a;
const STREX_MASK: u32 = 0x5a5a_a5a5;
const PASS: u32 = u32::from_le_bytes(*b"PASS");
const COHF: u32 = u32::from_le_bytes(*b"COHF");
const SPLT: u32 = u32::from_le_bytes(*b"SPLT");
const FAIL: u32 = u32::from_le_bytes(*b"FAIL");

#[cfg(target_arch = "arm")]
const TARGET_ADDR: u32 = 0x1000_3ff0;
#[cfg(target_arch = "arm")]
const OTHER_ADDR: u32 = 0x1000_3fe0;
const DELTA: u32 = 0x10;
const WINDOW_KIND_DIFF_TARGET_STR: u32 = 2;

#[cfg(target_arch = "arm")]
#[derive(Clone, Copy)]
#[repr(C)]
struct CriticalResult {
    loaded: u32,
    status: u32,
    target_after: u32,
    other_after: u32,
    target_restored: u32,
    other_restored: u32,
    primask_before: u32,
    primask_masked: u32,
    primask_restored: u32,
}

#[cfg(target_arch = "arm")]
#[unsafe(no_mangle)]
#[inline(never)]
unsafe extern "C" fn exd2_proc0_dsram_difftgt_critical(
    target: *mut u32,
    target_original: u32,
    other_original: u32,
    other_store: u32,
    target_strex: u32,
) -> CriticalResult {
    let mut result = CriticalResult {
        loaded: 0,
        status: 0xffff_ffff,
        target_after: 0,
        other_after: 0,
        target_restored: 0,
        other_restored: 0,
        primask_before: 0xffff_ffff,
        primask_masked: 0xffff_ffff,
        primask_restored: 0xffff_ffff,
    };
    let result_words = (&mut result as *mut CriticalResult).cast::<u32>();
    unsafe {
        core::arch::asm!(
            "mrs {scratch}, PRIMASK",
            "str {scratch}, [{result_words}, #24]",
            "cpsid i",
            "mrs {scratch}, PRIMASK",
            "str {scratch}, [{result_words}, #28]",
            "dmb sy",
            "ldrex {loaded}, [{target}]",
            "str {other_store}, [{target}, #-16]",
            "strex {status}, {target_strex}, [{target}]",
            "str {loaded}, [{result_words}, #0]",
            "str {status}, [{result_words}, #4]",
            "dmb sy",
            "ldr {scratch}, [{target}]",
            "str {scratch}, [{result_words}, #8]",
            "ldr {scratch}, [{target}, #-16]",
            "str {scratch}, [{result_words}, #12]",
            "str {target_original}, [{target}]",
            "str {other_original}, [{target}, #-16]",
            "dmb sy",
            "ldr {scratch}, [{target}]",
            "str {scratch}, [{result_words}, #16]",
            "ldr {scratch}, [{target}, #-16]",
            "str {scratch}, [{result_words}, #20]",
            "ldr {scratch}, [{result_words}, #24]",
            "msr PRIMASK, {scratch}",
            "mrs {scratch}, PRIMASK",
            "str {scratch}, [{result_words}, #32]",
            target = in(reg) target,
            result_words = in(reg) result_words,
            target_original = in(reg) target_original,
            other_original = in(reg) other_original,
            other_store = in(reg) other_store,
            target_strex = in(reg) target_strex,
            loaded = out(reg) _,
            status = out(reg) _,
            scratch = out(reg) _,
            options(nostack, preserves_flags),
        );
    }
    result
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
    target_original: u32,
    other_original: u32,
    other_store: u32,
    target_strex: u32,
    loaded: u32,
    status: u32,
    target_after: u32,
    other_after: u32,
    target_restored: u32,
    other_restored: u32,
    primask_before: u32,
    primask_masked: u32,
    primask_restored: u32,
) -> u32 {
    let values_distinct = target_original != target_strex
        && other_original != other_store
        && target_original != other_store
        && other_original != target_strex;
    let primask_ok = primask_before == 0 && primask_masked == 1 && primask_restored == 0;
    let restore_ok = target_restored == target_original && other_restored == other_original;
    let zero_success = status == 0 && target_after == target_strex && other_after == other_store;
    let coherent_fail =
        status != 0 && target_after == target_original && other_after == other_store;
    let split = (status == 0 && target_after != target_strex)
        || (status != 0 && target_after != target_original)
        || other_after != other_store;

    if !values_distinct || loaded != target_original || !restore_ok || !primask_ok {
        FAIL
    } else if zero_success {
        PASS
    } else if coherent_fail {
        COHF
    } else if split {
        SPLT
    } else {
        FAIL
    }
}

#[cfg(target_arch = "arm")]
pub fn run_and_publish() -> u32 {
    const _: () = assert!(WORDS * core::mem::size_of::<u32>() <= rp1_hal::debug::MAILBOX_SIZE);

    let target = TARGET_ADDR as usize as *mut u32;
    let other = OTHER_ADDR as usize as *mut u32;
    let target_original = unsafe { core::ptr::read_volatile(target) };
    let other_original = unsafe { core::ptr::read_volatile(other) };
    let other_store = other_original ^ OTHER_MASK;
    let target_strex = target_original ^ STREX_MASK;
    let critical = unsafe {
        exd2_proc0_dsram_difftgt_critical(
            target,
            target_original,
            other_original,
            other_store,
            target_strex,
        )
    };

    let done = completion(
        target_original,
        other_original,
        other_store,
        target_strex,
        critical.loaded,
        critical.status,
        critical.target_after,
        critical.other_after,
        critical.target_restored,
        critical.other_restored,
        critical.primask_before,
        critical.primask_masked,
        critical.primask_restored,
    );

    let mut flags = 0u32;
    flags |= u32::from(target as usize as u32 == TARGET_ADDR);
    flags |= u32::from(other as usize as u32 == OTHER_ADDR) << 1;
    flags |= u32::from((TARGET_ADDR | OTHER_ADDR) & 3 == 0) << 2;
    flags |= u32::from(TARGET_ADDR - OTHER_ADDR == DELTA) << 3;
    flags |= u32::from(target_original != target_strex && other_original != other_store) << 4;
    flags |= u32::from(critical.loaded == target_original) << 5;
    flags |= u32::from(critical.status == 0 && critical.target_after == target_strex) << 6;
    flags |= u32::from(critical.status != 0 && critical.target_after == target_original) << 7;
    flags |= u32::from(critical.other_after == other_store) << 8;
    flags |= u32::from(critical.target_restored == target_original) << 9;
    flags |= u32::from(critical.other_restored == other_original) << 10;
    flags |= u32::from(critical.primask_before == 0) << 11;
    flags |= u32::from(critical.primask_masked == 1) << 12;
    flags |= u32::from(critical.primask_restored == 0) << 13;
    flags |= u32::from(done == PASS || done == COHF || done == SPLT) << 14;

    let mut record = [
        MAGIC,
        FORMAT,
        flags,
        done,
        TARGET_ADDR,
        OTHER_ADDR,
        target_original,
        other_original,
        other_store,
        target_strex,
        critical.loaded,
        critical.status,
        critical.target_after,
        critical.other_after,
        critical.target_restored,
        critical.other_restored,
        critical.primask_before,
        critical.primask_masked,
        critical.primask_restored,
        1,
        WINDOW_KIND_DIFF_TARGET_STR,
        DELTA,
        0,
        0,
    ];
    record[23] = checksum(&record);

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
        words[21] = 0x10;
        assert_eq!(
            super::checksum(&words),
            super::MAGIC ^ super::FORMAT ^ 0x1000_3ff0 ^ 0x10
        );
    }

    #[test]
    fn classifies_zero_status_strex_effect_as_pass() {
        let original = 0x1122_3344;
        let other_original = 0x8877_6655;
        let store = other_original ^ super::OTHER_MASK;
        let strex = original ^ super::STREX_MASK;
        assert_eq!(
            super::completion(
                original,
                other_original,
                store,
                strex,
                original,
                0,
                strex,
                store,
                original,
                other_original,
                0,
                1,
                0
            ),
            super::PASS
        );
    }

    #[test]
    fn classifies_failed_strex_with_other_store_effect_as_coherent_fail() {
        let original = 0x1122_3344;
        let other_original = 0x8877_6655;
        let store = other_original ^ super::OTHER_MASK;
        let strex = original ^ super::STREX_MASK;
        assert_eq!(
            super::completion(
                original,
                other_original,
                store,
                strex,
                original,
                1,
                original,
                store,
                original,
                other_original,
                0,
                1,
                0
            ),
            super::COHF
        );
    }

    #[test]
    fn classifies_status_effect_mismatch_as_split() {
        let original = 0x1122_3344;
        let other_original = 0x8877_6655;
        let store = other_original ^ super::OTHER_MASK;
        let strex = original ^ super::STREX_MASK;
        assert_eq!(
            super::completion(
                original,
                other_original,
                store,
                strex,
                original,
                1,
                strex,
                store,
                original,
                other_original,
                0,
                1,
                0
            ),
            super::SPLT
        );
    }
}
