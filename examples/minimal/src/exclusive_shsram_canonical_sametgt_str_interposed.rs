const MAGIC: u32 = u32::from_le_bytes(*b"EXC1");
const FORMAT: u32 = (24 << 16) | 4;
const WORDS: usize = 24;
const PRECHECK_MASK: u32 = 0x5a5a_a5a5;
const STORE_MASK: u32 = 0x3c3c_c3c3;
const STREX_MASK: u32 = 0xa5a5_5a5a;
const ZERO: u32 = u32::from_le_bytes(*b"ZERO");
const FAIL: u32 = u32::from_le_bytes(*b"FAIL");
const SFX: u32 = u32::from_le_bytes(*b"SFX ");
const PRES: u32 = u32::from_le_bytes(*b"PRES");
const SPLT: u32 = u32::from_le_bytes(*b"SPLT");
const PFLT: u32 = u32::from_le_bytes(*b"PFLT");
const KIND_CANONICAL_SAMETGT_STR: u32 = 4;

const TARGET_ADDR: u32 = 0x2000_f800;

#[cfg(target_arch = "arm")]
#[derive(Clone, Copy)]
#[repr(C)]
struct CriticalResult {
    status: u32,
    ldrex_loaded: u32,
    post_after: u32,
    post_repeat: u32,
    restored: u32,
    restored_repeat: u32,
    primask_before: u32,
    primask_masked: u32,
    primask_restored: u32,
}

#[cfg(target_arch = "arm")]
#[unsafe(no_mangle)]
#[inline(never)]
unsafe extern "C" fn exc1_shsram_canonical_sametgt_str_critical(
    target: *mut u32,
    original: u32,
    store_value: u32,
    test_value: u32,
) -> CriticalResult {
    let mut result = CriticalResult {
        status: 0xffff_ffff,
        ldrex_loaded: 0,
        post_after: 0,
        post_repeat: 0,
        restored: 0,
        restored_repeat: 0,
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
            "dsb sy",
            "ldrex {loaded}, [{target}]",
            "str {store_value}, [{target}]",
            "strex {status}, {test_value}, [{target}]",
            "dsb sy",
            "str {status}, [{result_words}, #0]",
            "str {loaded}, [{result_words}, #4]",
            "ldr {scratch}, [{target}]",
            "str {scratch}, [{result_words}, #8]",
            "ldr {scratch}, [{target}]",
            "str {scratch}, [{result_words}, #12]",
            "str {original}, [{target}]",
            "dsb sy",
            "ldr {scratch}, [{target}]",
            "str {scratch}, [{result_words}, #16]",
            "ldr {scratch}, [{target}]",
            "str {scratch}, [{result_words}, #20]",
            "ldr {scratch}, [{result_words}, #24]",
            "msr PRIMASK, {scratch}",
            "mrs {scratch}, PRIMASK",
            "str {scratch}, [{result_words}, #32]",
            target = in(reg) target,
            result_words = in(reg) result_words,
            original = in(reg) original,
            store_value = in(reg) store_value,
            test_value = in(reg) test_value,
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
    original: u32,
    precheck_value: u32,
    store_value: u32,
    strex_value: u32,
    ldrex_loaded: u32,
    status: u32,
    post_after: u32,
    post_repeat: u32,
    restored: u32,
    restored_repeat: u32,
    primask_before: u32,
    primask_masked: u32,
    primask_restored: u32,
) -> u32 {
    let primask_ok = primask_before == 0 && primask_masked == 1 && primask_restored == 0;
    let restore_ok = restored == original && restored_repeat == original;
    let loaded_ok = ldrex_loaded == original;
    let zero_success = status == 0 && post_after == strex_value && post_repeat == strex_value;
    let coherent_fail = status == 1 && post_after == store_value && post_repeat == store_value;
    let status_fail_effect = status == 1 && post_after == strex_value && post_repeat == strex_value;
    let precheck_residue =
        status == 1 && post_after == precheck_value && post_repeat == precheck_value;

    if precheck_value == original
        || store_value == original
        || strex_value == original
        || precheck_value == store_value
        || precheck_value == strex_value
        || store_value == strex_value
        || !loaded_ok
        || !restore_ok
        || !primask_ok
    {
        SPLT
    } else if zero_success {
        ZERO
    } else if coherent_fail {
        FAIL
    } else if status_fail_effect {
        SFX
    } else if precheck_residue {
        PRES
    } else {
        SPLT
    }
}

#[cfg(target_arch = "arm")]
pub fn run_and_publish() -> u32 {
    const _: () = assert!(WORDS * core::mem::size_of::<u32>() <= rp1_hal::debug::MAILBOX_SIZE);

    let target = TARGET_ADDR as usize as *mut u32;
    let original = unsafe { core::ptr::read_volatile(target) };
    let precheck_value = original ^ PRECHECK_MASK;
    let store_value = original ^ STORE_MASK;
    let strex_value = original ^ STREX_MASK;
    let mut pre_status = 0u32;
    let mut pre_after = 0;
    let mut pre_restore = 0;
    let mut restored = 0;
    let mut restored_repeat = 0;

    if precheck_value == original
        || store_value == original
        || strex_value == original
        || precheck_value == store_value
        || precheck_value == strex_value
        || store_value == strex_value
    {
        pre_status = 1;
    } else {
        unsafe {
            core::ptr::write_volatile(target, precheck_value);
            core::arch::asm!("dsb sy", options(nostack, preserves_flags));
            pre_after = core::ptr::read_volatile(target);
            core::ptr::write_volatile(target, original);
            core::arch::asm!("dsb sy", options(nostack, preserves_flags));
            pre_restore = core::ptr::read_volatile(target);
        }
        if pre_after != precheck_value || pre_restore != original {
            pre_status = 2;
        }
    }

    let (
        done,
        ldrex_loaded,
        strex_status,
        post_after,
        post_repeat,
        primask_before,
        primask_masked,
        primask_restored,
    ) = if pre_status != 0 {
        (
            PFLT,
            0,
            0xffff_ffff,
            pre_restore,
            pre_restore,
            0xffff_ffff,
            0xffff_ffff,
            0xffff_ffff,
        )
    } else {
        let critical = unsafe {
            exc1_shsram_canonical_sametgt_str_critical(
                target,
                original,
                store_value,
                strex_value,
            )
        };
        restored = critical.restored;
        restored_repeat = critical.restored_repeat;
        (
            completion(
                original,
                precheck_value,
                store_value,
                strex_value,
                critical.ldrex_loaded,
                critical.status,
                critical.post_after,
                critical.post_repeat,
                critical.restored,
                critical.restored_repeat,
                critical.primask_before,
                critical.primask_masked,
                critical.primask_restored,
            ),
            critical.ldrex_loaded,
            critical.status,
            critical.post_after,
            critical.post_repeat,
            critical.primask_before,
            critical.primask_masked,
            critical.primask_restored,
        )
    };

    let mut flags = 0u32;
    flags |= u32::from(TARGET_ADDR == 0x2000_f800);
    flags |= u32::from((TARGET_ADDR & 3) == 0) << 1;
    flags |= u32::from(pre_status == 0) << 2;
    flags |= u32::from(pre_after == precheck_value) << 3;
    flags |= u32::from(pre_restore == original) << 4;
    flags |= u32::from(ldrex_loaded == original) << 5;
    flags |= u32::from(strex_status == 0 && post_after == strex_value && post_repeat == strex_value)
        << 6;
    flags |= u32::from(strex_status == 1 && post_after == store_value && post_repeat == store_value)
        << 7;
    flags |= u32::from(strex_status == 1 && post_after == strex_value && post_repeat == strex_value)
        << 8;
    flags |= u32::from(restored == original && restored_repeat == original) << 9;
    flags |= u32::from(primask_before == 0) << 10;
    flags |= u32::from(primask_masked == 1) << 11;
    flags |= u32::from(primask_restored == 0) << 12;

    let mut record = [
        MAGIC,
        FORMAT,
        flags,
        done,
        TARGET_ADDR,
        KIND_CANONICAL_SAMETGT_STR,
        original,
        original,
        precheck_value,
        pre_after,
        pre_restore,
        pre_status,
        store_value,
        strex_value,
        ldrex_loaded,
        strex_status,
        post_after,
        post_repeat,
        restored,
        restored_repeat,
        primask_before,
        primask_masked,
        primask_restored,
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
    fn checksum_covers_first_23_words() {
        let mut words = [0u32; super::WORDS];
        words[0] = super::MAGIC;
        words[1] = super::FORMAT;
        words[4] = super::TARGET_ADDR;
        words[5] = super::KIND_CANONICAL_SAMETGT_STR;
        assert_eq!(
            super::checksum(&words),
            super::MAGIC ^ super::FORMAT ^ super::TARGET_ADDR ^ super::KIND_CANONICAL_SAMETGT_STR
        );
    }

    #[test]
    fn classifies_zero_status_effect_as_zero() {
        let original = 0x1122_3344;
        let precheck = original ^ super::PRECHECK_MASK;
        let store = original ^ super::STORE_MASK;
        let strex = original ^ super::STREX_MASK;
        assert_eq!(
            super::completion(
                original, precheck, store, strex, original, 0, strex, strex, original, original, 0,
                1, 0
            ),
            super::ZERO
        );
    }

    #[test]
    fn classifies_nonzero_status_no_effect_as_fail() {
        let original = 0x1122_3344;
        let precheck = original ^ super::PRECHECK_MASK;
        let store = original ^ super::STORE_MASK;
        let strex = original ^ super::STREX_MASK;
        assert_eq!(
            super::completion(
                original, precheck, store, strex, original, 1, store, store, original, original, 0,
                1, 0
            ),
            super::FAIL
        );
    }

    #[test]
    fn classifies_status_fail_effect_as_sfx() {
        let original = 0x1122_3344;
        let precheck = original ^ super::PRECHECK_MASK;
        let store = original ^ super::STORE_MASK;
        let strex = original ^ super::STREX_MASK;
        assert_eq!(
            super::completion(
                original, precheck, store, strex, original, 1, strex, strex, original, original, 0,
                1, 0
            ),
            super::SFX
        );
    }

    #[test]
    fn classifies_precheck_residue_as_pres() {
        let original = 0x1122_3344;
        let precheck = original ^ super::PRECHECK_MASK;
        let store = original ^ super::STORE_MASK;
        let strex = original ^ super::STREX_MASK;
        assert_eq!(
            super::completion(
                original, precheck, store, strex, original, 1, precheck, precheck, original,
                original, 0, 1, 0
            ),
            super::PRES
        );
    }

    #[test]
    fn rejects_unknown_strex_status_as_split() {
        let original = 0x1122_3344;
        let precheck = original ^ super::PRECHECK_MASK;
        let store = original ^ super::STORE_MASK;
        let strex = original ^ super::STREX_MASK;
        assert_eq!(
            super::completion(
                original, precheck, store, strex, original, 2, original, original, original,
                original, 0, 1, 0
            ),
            super::SPLT
        );
    }

    #[test]
    fn has_precheck_fail_classification_word() {
        assert_ne!(super::PFLT, super::SPLT);
    }
}
