const MAGIC: u32 = u32::from_le_bytes(*b"EXA1");
const FORMAT: u32 = (24 << 16) | 1;
const WORDS: usize = 24;
const SCRATCH_MASK: u32 = 0x5a5a_a5a5;
const ZERO: u32 = u32::from_le_bytes(*b"ZERO");
const FAIL: u32 = u32::from_le_bytes(*b"FAIL");
const SPLT: u32 = u32::from_le_bytes(*b"SPLT");
const PFLT: u32 = u32::from_le_bytes(*b"PFLT");
const KIND_ALIAS_BIT17: u32 = 17;

const CANONICAL_ADDR: u32 = 0x2000_f800;
const ALIAS_ADDR: u32 = 0x2002_f800;

#[cfg(target_arch = "arm")]
#[derive(Clone, Copy)]
#[repr(C)]
struct CriticalResult {
    status: u32,
    ldrex_loaded: u32,
    canonical_after: u32,
    alias_after: u32,
    canonical_restored: u32,
    alias_restored: u32,
    primask_before: u32,
    primask_masked: u32,
    primask_restored: u32,
}

#[cfg(target_arch = "arm")]
#[unsafe(no_mangle)]
#[inline(never)]
unsafe extern "C" fn exa1_shsram_alias17_critical(
    canonical: *mut u32,
    alias: *const u32,
    original: u32,
    test_value: u32,
) -> CriticalResult {
    let mut result = CriticalResult {
        status: 0xffff_ffff,
        ldrex_loaded: 0,
        canonical_after: 0,
        alias_after: 0,
        canonical_restored: 0,
        alias_restored: 0,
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
            "ldrex {loaded}, [{alias}]",
            "strex {status}, {test_value}, [{canonical}]",
            "str {status}, [{result_words}, #0]",
            "str {loaded}, [{result_words}, #4]",
            "dmb sy",
            "ldr {scratch}, [{canonical}]",
            "str {scratch}, [{result_words}, #8]",
            "ldr {scratch}, [{alias}]",
            "str {scratch}, [{result_words}, #12]",
            "str {original}, [{canonical}]",
            "dmb sy",
            "ldr {scratch}, [{canonical}]",
            "str {scratch}, [{result_words}, #16]",
            "ldr {scratch}, [{alias}]",
            "str {scratch}, [{result_words}, #20]",
            "ldr {scratch}, [{result_words}, #24]",
            "msr PRIMASK, {scratch}",
            "mrs {scratch}, PRIMASK",
            "str {scratch}, [{result_words}, #32]",
            canonical = in(reg) canonical,
            alias = in(reg) alias,
            result_words = in(reg) result_words,
            original = in(reg) original,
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
    test_value: u32,
    ldrex_loaded: u32,
    status: u32,
    canonical_after: u32,
    alias_after: u32,
    canonical_restored: u32,
    alias_restored: u32,
    primask_before: u32,
    primask_masked: u32,
    primask_restored: u32,
) -> u32 {
    let primask_ok = primask_before == 0 && primask_masked == 1 && primask_restored == 0;
    let restore_ok = canonical_restored == original && alias_restored == original;
    let loaded_ok = ldrex_loaded == original;
    let zero_success = status == 0 && canonical_after == test_value && alias_after == test_value;
    let coherent_fail = status == 1 && canonical_after == original && alias_after == original;
    let split = (status == 0 && (canonical_after != test_value || alias_after != test_value))
        || (status != 0 && (canonical_after != original || alias_after != original))
        || status > 1;

    if test_value == original || !loaded_ok || !restore_ok || !primask_ok {
        SPLT
    } else if zero_success {
        ZERO
    } else if coherent_fail {
        FAIL
    } else if split {
        SPLT
    } else {
        SPLT
    }
}

#[cfg(target_arch = "arm")]
pub fn run_and_publish() -> u32 {
    const _: () = assert!(WORDS * core::mem::size_of::<u32>() <= rp1_hal::debug::MAILBOX_SIZE);

    let canonical = CANONICAL_ADDR as usize as *mut u32;
    let alias = ALIAS_ADDR as usize as *const u32;
    let original = unsafe { core::ptr::read_volatile(canonical) };
    let alias_original = unsafe { core::ptr::read_volatile(alias) };
    let pre_scratch = original ^ SCRATCH_MASK;
    let mut pre_status = 0u32;
    let mut pre_canonical_after_scratch = 0;
    let mut pre_alias_after_scratch = 0;
    let mut restored_canonical = 0;
    let mut restored_alias = 0;

    if original != alias_original || pre_scratch == original {
        pre_status = 1;
    } else {
        unsafe {
            core::ptr::write_volatile(canonical, pre_scratch);
            core::arch::asm!("dmb sy", options(nostack, preserves_flags));
            pre_canonical_after_scratch = core::ptr::read_volatile(canonical);
            pre_alias_after_scratch = core::ptr::read_volatile(alias);
            core::ptr::write_volatile(canonical, original);
            core::arch::asm!("dmb sy", options(nostack, preserves_flags));
            restored_canonical = core::ptr::read_volatile(canonical);
            restored_alias = core::ptr::read_volatile(alias);
        }
        if pre_canonical_after_scratch != pre_scratch
            || pre_alias_after_scratch != pre_scratch
            || restored_canonical != original
            || restored_alias != original
        {
            pre_status = 2;
        }
    }

    let (
        done,
        ldrex_loaded,
        strex_status,
        canonical_after,
        alias_after,
        primask_before,
        primask_masked,
        primask_restored,
    ) = if pre_status != 0 {
        (
            PFLT,
            0,
            0xffff_ffff,
            restored_canonical,
            restored_alias,
            0xffff_ffff,
            0xffff_ffff,
            0xffff_ffff,
        )
    } else {
        let critical =
            unsafe { exa1_shsram_alias17_critical(canonical, alias, original, pre_scratch) };
        restored_canonical = critical.canonical_restored;
        restored_alias = critical.alias_restored;
        (
            completion(
                original,
                pre_scratch,
                critical.ldrex_loaded,
                critical.status,
                critical.canonical_after,
                critical.alias_after,
                critical.canonical_restored,
                critical.alias_restored,
                critical.primask_before,
                critical.primask_masked,
                critical.primask_restored,
            ),
            critical.ldrex_loaded,
            critical.status,
            critical.canonical_after,
            critical.alias_after,
            critical.primask_before,
            critical.primask_masked,
            critical.primask_restored,
        )
    };

    let mut flags = 0u32;
    flags |= u32::from(CANONICAL_ADDR == 0x2000_f800);
    flags |= u32::from(ALIAS_ADDR == 0x2002_f800) << 1;
    flags |= u32::from((CANONICAL_ADDR & 3) == 0 && (ALIAS_ADDR & 3) == 0) << 2;
    flags |= u32::from(original == alias_original) << 3;
    flags |= u32::from(pre_status == 0) << 4;
    flags |= u32::from(pre_canonical_after_scratch == pre_scratch) << 5;
    flags |= u32::from(pre_alias_after_scratch == pre_scratch) << 6;
    flags |= u32::from(ldrex_loaded == original) << 7;
    flags |= u32::from(
        strex_status == 0 && canonical_after == pre_scratch && alias_after == pre_scratch,
    ) << 8;
    flags |=
        u32::from(strex_status == 1 && canonical_after == original && alias_after == original) << 9;
    flags |= u32::from(restored_canonical == original && restored_alias == original) << 10;
    flags |= u32::from(primask_before == 0) << 11;
    flags |= u32::from(primask_masked == 1) << 12;
    flags |= u32::from(primask_restored == 0) << 13;

    let mut record = [
        MAGIC,
        FORMAT,
        flags,
        done,
        CANONICAL_ADDR,
        ALIAS_ADDR,
        original,
        alias_original,
        pre_scratch,
        pre_canonical_after_scratch,
        pre_alias_after_scratch,
        pre_status,
        pre_scratch,
        ldrex_loaded,
        strex_status,
        canonical_after,
        alias_after,
        restored_canonical,
        restored_alias,
        primask_before,
        primask_masked,
        primask_restored,
        KIND_ALIAS_BIT17 | (flags << 8),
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
    fn xor_checksum_covers_first_23_words() {
        let mut words = [0u32; super::WORDS];
        words[0] = super::MAGIC;
        words[1] = super::FORMAT;
        words[4] = super::CANONICAL_ADDR;
        words[5] = super::ALIAS_ADDR;
        words[22] = super::KIND_ALIAS_BIT17;
        assert_eq!(
            super::checksum(&words),
            super::MAGIC
                ^ super::FORMAT
                ^ super::CANONICAL_ADDR
                ^ super::ALIAS_ADDR
                ^ super::KIND_ALIAS_BIT17
        );
    }

    #[test]
    fn classifies_zero_status_effect_as_zero() {
        let original = 0x1122_3344;
        let test = original ^ super::SCRATCH_MASK;
        assert_eq!(
            super::completion(
                original, test, original, 0, test, test, original, original, 0, 1, 0
            ),
            super::ZERO
        );
    }

    #[test]
    fn classifies_nonzero_status_no_effect_as_fail() {
        let original = 0x1122_3344;
        let test = original ^ super::SCRATCH_MASK;
        assert_eq!(
            super::completion(
                original, test, original, 1, original, original, original, original, 0, 1, 0
            ),
            super::FAIL
        );
    }

    #[test]
    fn classifies_mixed_status_effect_as_split() {
        let original = 0x1122_3344;
        let test = original ^ super::SCRATCH_MASK;
        assert_eq!(
            super::completion(
                original, test, original, 1, test, original, original, original, 0, 1, 0
            ),
            super::SPLT
        );
    }

    #[test]
    fn rejects_unknown_strex_status_as_split() {
        let original = 0x1122_3344;
        let test = original ^ super::SCRATCH_MASK;
        assert_eq!(
            super::completion(
                original, test, original, 2, original, original, original, original, 0, 1, 0
            ),
            super::SPLT
        );
    }
}
