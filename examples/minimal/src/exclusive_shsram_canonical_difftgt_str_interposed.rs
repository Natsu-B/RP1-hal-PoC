const MAGIC: u32 = u32::from_le_bytes(*b"EXC2");
const FORMAT: u32 = (40 << 16) | 5;
const WORDS: usize = 40;
const PRECHECK_MASK: u32 = 0x5a5a_a5a5;
const OTHER_PRECHECK_MASK: u32 = 0xc3c3_3c3c;
const OTHER_STORE_MASK: u32 = 0x3c3c_c3c3;
const STREX_MASK: u32 = 0xa5a5_5a5a;
const ZERO: u32 = u32::from_le_bytes(*b"ZERO");
const FAIL: u32 = u32::from_le_bytes(*b"FAIL");
const SFX: u32 = u32::from_le_bytes(*b"SFX ");
const SPLT: u32 = u32::from_le_bytes(*b"SPLT");
const PFLT: u32 = u32::from_le_bytes(*b"PFLT");

const TARGET_ADDR: u32 = 0x2000_f800;
const OTHER_ADDR: u32 = 0x2000_f810;
const TARGET_ALIAS_ADDR: u32 = 0x2002_f800;
const OTHER_ALIAS_ADDR: u32 = 0x2002_f810;

#[cfg(target_arch = "arm")]
#[derive(Clone, Copy)]
#[repr(C)]
struct CriticalResult {
    loaded: u32,
    status: u32,
    target_post: u32,
    target_alias_post: u32,
    other_post: u32,
    other_alias_post: u32,
    target_repeat: u32,
    target_alias_repeat: u32,
    other_repeat: u32,
    other_alias_repeat: u32,
    target_restored: u32,
    target_alias_restored: u32,
    other_restored: u32,
    other_alias_restored: u32,
    primask_before: u32,
    primask_masked: u32,
    primask_restored: u32,
}

#[cfg(target_arch = "arm")]
#[unsafe(no_mangle)]
#[inline(never)]
unsafe extern "C" fn exc2_shsram_canonical_difftgt_str_critical(
    target: *mut u32,
    target_alias: *const u32,
    other: *mut u32,
    other_alias: *const u32,
    target_original: u32,
    other_original: u32,
    other_store: u32,
    target_strex: u32,
) -> CriticalResult {
    let mut result = CriticalResult {
        loaded: 0,
        status: 0xffff_ffff,
        target_post: 0,
        target_alias_post: 0,
        other_post: 0,
        other_alias_post: 0,
        target_repeat: 0,
        target_alias_repeat: 0,
        other_repeat: 0,
        other_alias_repeat: 0,
        target_restored: 0,
        target_alias_restored: 0,
        other_restored: 0,
        other_alias_restored: 0,
        primask_before: 0xffff_ffff,
        primask_masked: 0xffff_ffff,
        primask_restored: 0xffff_ffff,
    };
    let result_words = (&mut result as *mut CriticalResult).cast::<u32>();
    unsafe {
        core::arch::asm!(
            "mrs {scratch}, PRIMASK",
            "str {scratch}, [{result_words}, #56]",
            "cpsid i",
            "mrs {scratch}, PRIMASK",
            "str {scratch}, [{result_words}, #60]",
            "dsb sy",
            "ldrex {loaded}, [{target}]",
            "str {other_store}, [{other}]",
            "strex {status}, {target_strex}, [{target}]",
            "dsb sy",
            "str {loaded}, [{result_words}, #0]",
            "str {status}, [{result_words}, #4]",
            "ldr {scratch}, [{target}]",
            "str {scratch}, [{result_words}, #8]",
            "ldr {scratch}, [{target_alias}]",
            "str {scratch}, [{result_words}, #12]",
            "ldr {scratch}, [{other}]",
            "str {scratch}, [{result_words}, #16]",
            "ldr {scratch}, [{other_alias}]",
            "str {scratch}, [{result_words}, #20]",
            "ldr {scratch}, [{target}]",
            "str {scratch}, [{result_words}, #24]",
            "ldr {scratch}, [{target_alias}]",
            "str {scratch}, [{result_words}, #28]",
            "ldr {scratch}, [{other}]",
            "str {scratch}, [{result_words}, #32]",
            "ldr {scratch}, [{other_alias}]",
            "str {scratch}, [{result_words}, #36]",
            "str {target_original}, [{target}]",
            "str {other_original}, [{other}]",
            "dsb sy",
            "ldr {scratch}, [{target}]",
            "str {scratch}, [{result_words}, #40]",
            "ldr {scratch}, [{target_alias}]",
            "str {scratch}, [{result_words}, #44]",
            "ldr {scratch}, [{other}]",
            "str {scratch}, [{result_words}, #48]",
            "ldr {scratch}, [{other_alias}]",
            "str {scratch}, [{result_words}, #52]",
            "ldr {scratch}, [{result_words}, #56]",
            "msr PRIMASK, {scratch}",
            "mrs {scratch}, PRIMASK",
            "str {scratch}, [{result_words}, #64]",
            target = in(reg) target,
            target_alias = in(reg) target_alias,
            other = in(reg) other,
            other_alias = in(reg) other_alias,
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
    target_post: u32,
    target_alias_post: u32,
    other_post: u32,
    other_alias_post: u32,
    target_repeat: u32,
    target_alias_repeat: u32,
    other_repeat: u32,
    other_alias_repeat: u32,
    target_restored: u32,
    target_alias_restored: u32,
    other_restored: u32,
    other_alias_restored: u32,
    primask_before: u32,
    primask_masked: u32,
    primask_restored: u32,
) -> u32 {
    let values_ok = target_original != target_strex
        && other_original != other_store
        && target_original != other_store
        && other_original != target_strex;
    let loaded_ok = loaded == target_original;
    let primask_ok = primask_before == 0 && primask_masked == 1 && primask_restored == 0;
    let restore_ok = target_restored == target_original
        && target_alias_restored == target_original
        && other_restored == other_original
        && other_alias_restored == other_original;
    let zero = status == 0
        && target_post == target_strex
        && target_alias_post == target_strex
        && other_post == other_store
        && other_alias_post == other_store
        && target_repeat == target_strex
        && target_alias_repeat == target_strex
        && other_repeat == other_store
        && other_alias_repeat == other_store;
    let fail = status == 1
        && target_post == target_original
        && target_alias_post == target_original
        && other_post == other_store
        && other_alias_post == other_store
        && target_repeat == target_original
        && target_alias_repeat == target_original
        && other_repeat == other_store
        && other_alias_repeat == other_store;
    let sfx = status == 1
        && target_post == target_strex
        && target_alias_post == target_strex
        && other_post == other_store
        && other_alias_post == other_store
        && target_repeat == target_strex
        && target_alias_repeat == target_strex
        && other_repeat == other_store
        && other_alias_repeat == other_store;

    if !values_ok || !loaded_ok || !primask_ok || !restore_ok {
        SPLT
    } else if zero {
        ZERO
    } else if fail {
        FAIL
    } else if sfx {
        SFX
    } else {
        SPLT
    }
}

#[cfg(target_arch = "arm")]
pub fn run_and_publish() -> u32 {
    const _: () = assert!(WORDS * core::mem::size_of::<u32>() <= rp1_hal::debug::MAILBOX_SIZE);

    let target = TARGET_ADDR as usize as *mut u32;
    let other = OTHER_ADDR as usize as *mut u32;
    let target_alias = TARGET_ALIAS_ADDR as usize as *const u32;
    let other_alias = OTHER_ALIAS_ADDR as usize as *const u32;
    let target_original = unsafe { core::ptr::read_volatile(target) };
    let target_alias_original = unsafe { core::ptr::read_volatile(target_alias) };
    let other_original = unsafe { core::ptr::read_volatile(other) };
    let other_alias_original = unsafe { core::ptr::read_volatile(other_alias) };
    let target_precheck = target_original ^ PRECHECK_MASK;
    let other_precheck = other_original ^ OTHER_PRECHECK_MASK;
    let other_store = other_original ^ OTHER_STORE_MASK;
    let target_strex = target_original ^ STREX_MASK;
    let mut pre_status = 0u32;
    let mut target_pre_after = 0;
    let mut target_alias_pre_after = 0;
    let mut other_pre_after = 0;
    let mut other_alias_pre_after = 0;
    let mut target_pre_restore = 0;
    let mut target_alias_pre_restore = 0;
    let mut other_pre_restore = 0;
    let mut other_alias_pre_restore = 0;

    if target_original != target_alias_original
        || other_original != other_alias_original
        || target_precheck == target_original
        || other_precheck == other_original
        || other_store == other_original
        || target_strex == target_original
        || target_original == other_store
        || other_original == target_strex
    {
        pre_status = 1;
    } else {
        unsafe {
            core::ptr::write_volatile(target, target_precheck);
            core::ptr::write_volatile(other, other_precheck);
            core::arch::asm!("dsb sy", options(nostack, preserves_flags));
            target_pre_after = core::ptr::read_volatile(target);
            target_alias_pre_after = core::ptr::read_volatile(target_alias);
            other_pre_after = core::ptr::read_volatile(other);
            other_alias_pre_after = core::ptr::read_volatile(other_alias);
            core::ptr::write_volatile(target, target_original);
            core::ptr::write_volatile(other, other_original);
            core::arch::asm!("dsb sy", options(nostack, preserves_flags));
            target_pre_restore = core::ptr::read_volatile(target);
            target_alias_pre_restore = core::ptr::read_volatile(target_alias);
            other_pre_restore = core::ptr::read_volatile(other);
            other_alias_pre_restore = core::ptr::read_volatile(other_alias);
        }
        if target_pre_after != target_precheck
            || target_alias_pre_after != target_precheck
            || other_pre_after != other_precheck
            || other_alias_pre_after != other_precheck
            || target_pre_restore != target_original
            || target_alias_pre_restore != target_original
            || other_pre_restore != other_original
            || other_alias_pre_restore != other_original
        {
            pre_status = 2;
        }
    }

    let (
        done,
        loaded,
        status,
        target_post,
        target_alias_post,
        other_post,
        other_alias_post,
        target_repeat,
        target_alias_repeat,
        other_repeat,
        other_alias_repeat,
        target_restored,
        target_alias_restored,
        other_restored,
        other_alias_restored,
        primask_before,
        primask_masked,
        primask_restored,
    ) = if pre_status != 0 {
        (
            PFLT,
            0,
            0xffff_ffff,
            target_pre_restore,
            target_alias_pre_restore,
            other_pre_restore,
            other_alias_pre_restore,
            target_pre_restore,
            target_alias_pre_restore,
            other_pre_restore,
            other_alias_pre_restore,
            target_pre_restore,
            target_alias_pre_restore,
            other_pre_restore,
            other_alias_pre_restore,
            0xffff_ffff,
            0xffff_ffff,
            0xffff_ffff,
        )
    } else {
        let critical = unsafe {
            exc2_shsram_canonical_difftgt_str_critical(
                target,
                target_alias,
                other,
                other_alias,
                target_original,
                other_original,
                other_store,
                target_strex,
            )
        };
        (
            completion(
                target_original,
                other_original,
                other_store,
                target_strex,
                critical.loaded,
                critical.status,
                critical.target_post,
                critical.target_alias_post,
                critical.other_post,
                critical.other_alias_post,
                critical.target_repeat,
                critical.target_alias_repeat,
                critical.other_repeat,
                critical.other_alias_repeat,
                critical.target_restored,
                critical.target_alias_restored,
                critical.other_restored,
                critical.other_alias_restored,
                critical.primask_before,
                critical.primask_masked,
                critical.primask_restored,
            ),
            critical.loaded,
            critical.status,
            critical.target_post,
            critical.target_alias_post,
            critical.other_post,
            critical.other_alias_post,
            critical.target_repeat,
            critical.target_alias_repeat,
            critical.other_repeat,
            critical.other_alias_repeat,
            critical.target_restored,
            critical.target_alias_restored,
            critical.other_restored,
            critical.other_alias_restored,
            critical.primask_before,
            critical.primask_masked,
            critical.primask_restored,
        )
    };

    let mut flags = 0u32;
    flags |= u32::from(TARGET_ADDR == 0x2000_f800);
    flags |= u32::from(OTHER_ADDR == 0x2000_f810) << 1;
    flags |= u32::from(TARGET_ALIAS_ADDR == 0x2002_f800) << 2;
    flags |= u32::from(OTHER_ALIAS_ADDR == 0x2002_f810) << 3;
    flags |= u32::from(target_original == target_alias_original) << 4;
    flags |= u32::from(other_original == other_alias_original) << 5;
    flags |= u32::from(pre_status == 0) << 6;
    flags |= u32::from(loaded == target_original) << 7;
    flags |= u32::from(status == 0 && target_post == target_strex) << 8;
    flags |= u32::from(status == 1 && target_post == target_original) << 9;
    flags |= u32::from(status == 1 && target_post == target_strex) << 10;
    flags |= u32::from(other_post == other_store && other_alias_post == other_store) << 11;
    flags |=
        u32::from(target_restored == target_original && target_alias_restored == target_original)
            << 12;
    flags |=
        u32::from(other_restored == other_original && other_alias_restored == other_original) << 13;
    flags |= u32::from(primask_before == 0 && primask_masked == 1 && primask_restored == 0) << 14;

    let mut record = [
        MAGIC,
        FORMAT,
        flags,
        done,
        TARGET_ADDR,
        OTHER_ADDR,
        TARGET_ALIAS_ADDR,
        OTHER_ALIAS_ADDR,
        target_original,
        target_alias_original,
        other_original,
        other_alias_original,
        target_pre_after,
        target_alias_pre_after,
        other_pre_after,
        other_alias_pre_after,
        target_pre_restore,
        target_alias_pre_restore,
        other_pre_restore,
        other_alias_pre_restore,
        other_store,
        target_strex,
        loaded,
        status,
        target_post,
        target_alias_post,
        other_post,
        other_alias_post,
        target_repeat,
        target_alias_repeat,
        other_repeat,
        other_alias_repeat,
        target_restored,
        target_alias_restored,
        other_restored,
        other_alias_restored,
        primask_before,
        primask_masked,
        primask_restored,
        0,
    ];
    record[39] = checksum(&record);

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
    fn checksum_covers_first_39_words() {
        let mut words = [0u32; super::WORDS];
        words[0] = super::MAGIC;
        words[1] = super::FORMAT;
        words[4] = super::TARGET_ADDR;
        words[5] = super::OTHER_ADDR;
        words[6] = super::TARGET_ALIAS_ADDR;
        words[7] = super::OTHER_ALIAS_ADDR;
        assert_eq!(
            super::checksum(&words),
            super::MAGIC
                ^ super::FORMAT
                ^ super::TARGET_ADDR
                ^ super::OTHER_ADDR
                ^ super::TARGET_ALIAS_ADDR
                ^ super::OTHER_ALIAS_ADDR
        );
    }

    #[test]
    fn classifies_zero_status_effect_as_zero() {
        let target = 0x1122_3344;
        let other = 0x8877_6655;
        let store = other ^ super::OTHER_STORE_MASK;
        let strex = target ^ super::STREX_MASK;
        assert_eq!(
            super::completion(
                target, other, store, strex, target, 0, strex, strex, store, store, strex, strex,
                store, store, target, target, other, other, 0, 1, 0
            ),
            super::ZERO
        );
    }

    #[test]
    fn classifies_failed_strex_other_store_as_fail() {
        let target = 0x1122_3344;
        let other = 0x8877_6655;
        let store = other ^ super::OTHER_STORE_MASK;
        let strex = target ^ super::STREX_MASK;
        assert_eq!(
            super::completion(
                target, other, store, strex, target, 1, target, target, store, store, target,
                target, store, store, target, target, other, other, 0, 1, 0
            ),
            super::FAIL
        );
    }

    #[test]
    fn classifies_status_fail_effect_as_sfx() {
        let target = 0x1122_3344;
        let other = 0x8877_6655;
        let store = other ^ super::OTHER_STORE_MASK;
        let strex = target ^ super::STREX_MASK;
        assert_eq!(
            super::completion(
                target, other, store, strex, target, 1, strex, strex, store, store, strex, strex,
                store, store, target, target, other, other, 0, 1, 0
            ),
            super::SFX
        );
    }
}
