use core::marker::PhantomData;
use core::ptr::{read_volatile, write_volatile};

#[inline(always)]
pub fn read32(addr: usize) -> u32 {
    let ptr = addr as *const u32;
    // SAFETY: 呼び出し側はRP1から見える32bit alignedなMMIO register addressだけを渡す。
    // volatile readなのでコンパイラ最適化でアクセスは削除されない。
    unsafe { read_volatile(ptr) }
}

#[inline(always)]
pub fn write32(addr: usize, value: u32) {
    let ptr = addr as *mut u32;
    // SAFETY: 呼び出し側はRP1から見える32bit alignedなMMIO register addressだけを渡す。
    // volatile writeなのでコンパイラ最適化でアクセスは削除されない。
    unsafe { write_volatile(ptr, value) }
}

#[repr(transparent)]
pub struct Reg<T> {
    addr: *mut T,
    _not_send_sync: PhantomData<*mut ()>,
}

impl<T> Reg<T> {
    /// # Safety
    ///
    /// 呼び出し側は `addr` が `T` のvolatile accessに有効なMMIO registerであり、
    /// aliasingが対象peripheralのregister semanticsに従うことを保証する。
    pub const unsafe fn new(addr: usize) -> Self {
        Self {
            addr: addr as *mut T,
            _not_send_sync: PhantomData,
        }
    }
}

impl Reg<u32> {
    #[inline(always)]
    pub fn read(&self) -> u32 {
        read32(self.addr as usize)
    }

    #[inline(always)]
    pub fn write(&self, value: u32) {
        write32(self.addr as usize, value)
    }

    #[inline(always)]
    pub fn modify(&self, f: impl FnOnce(u32) -> u32) {
        let value = self.read();
        self.write(f(value));
    }
}
