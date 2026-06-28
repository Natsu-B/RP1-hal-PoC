use core::marker::PhantomData;

use crate::addr::{IO_BANK0_BASE, PADS_BANK0_BASE, SYS_RIO0_BASE};
use crate::mmio::{read32, write32};

pub const GPIO_COUNT: u8 = 28;

pub const ATOMIC_XOR: usize = 0x1000;
pub const ATOMIC_SET: usize = 0x2000;
pub const ATOMIC_CLEAR: usize = 0x3000;

pub const GPIO_STATUS_OFFSET: usize = 0x000;
pub const GPIO_CTRL_OFFSET: usize = 0x004;
pub const GPIO_STRIDE: usize = 8;

pub const GPIO_CTRL_FUNCSEL_MASK: u32 = 0x0000_001f;
pub const GPIO_CTRL_OUTOVER_MASK: u32 = 0x0000_3000;
pub const GPIO_CTRL_OEOVER_MASK: u32 = 0x0000_c000;
const GPIO_CTRL_OUTOVER_PERI: u32 = 0;
const GPIO_CTRL_OEOVER_PERI: u32 = 0;
const GPIO_CTRL_FUNCSEL_MAX: u8 = 8;

pub const RIO_OUT: usize = 0x00;
pub const RIO_OE: usize = 0x04;
pub const RIO_NOSYNC_IN: usize = 0x08;
pub const RIO_SYNC_IN: usize = 0x0c;

pub const PAD_BANK0_OFFSET: usize = 0x004;
pub const PAD_STRIDE: usize = 4;
pub const PAD_IN_ENABLE: u32 = 0x0000_0040;
pub const PAD_OUT_DISABLE: u32 = 0x0000_0080;

pub struct Gpio {
    _private: (),
}

pub struct Pin<const N: u8> {
    _private: (),
}

pub struct Input;
pub struct Output;
pub struct Function<const F: u8>;
pub struct SysRio;
pub struct ProcRio;
pub struct Pio;

pub struct ConfiguredPin<const N: u8, Mode> {
    _mode: PhantomData<Mode>,
}

pub trait ValidPin: private::SealedPin {}

pub trait FunctionSelect: private::SealedFunction {
    const FUNCSEL: u8;
}

mod private {
    pub trait SealedPin {}
    pub trait SealedFunction {}
}

macro_rules! valid_pins {
    ($($pin:literal),* $(,)?) => {
        $(
            impl private::SealedPin for Pin<$pin> {}
            impl ValidPin for Pin<$pin> {}
        )*
    };
}

valid_pins!(
    0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25,
    26, 27,
);

impl private::SealedFunction for SysRio {}
impl private::SealedFunction for ProcRio {}
impl private::SealedFunction for Pio {}

impl FunctionSelect for SysRio {
    const FUNCSEL: u8 = 5;
}

impl FunctionSelect for ProcRio {
    const FUNCSEL: u8 = 6;
}

impl FunctionSelect for Pio {
    const FUNCSEL: u8 = 7;
}

impl Gpio {
    pub(crate) const unsafe fn new() -> Self {
        Self { _private: () }
    }

    pub fn pin<const N: u8>(&mut self) -> Pin<N>
    where
        Pin<N>: ValidPin,
    {
        Pin { _private: () }
    }
}

impl<const N: u8> Pin<N>
where
    Pin<N>: ValidPin,
{
    pub fn into_input(self) -> ConfiguredPin<N, Input> {
        set_function::<N>(SysRio::FUNCSEL);
        write32(rio_addr(RIO_OE + ATOMIC_CLEAR), pin_mask::<N>());
        set_pad_bits::<N>(PAD_IN_ENABLE, PAD_IN_ENABLE);
        ConfiguredPin { _mode: PhantomData }
    }

    pub fn into_output(self) -> ConfiguredPin<N, Output> {
        set_function::<N>(SysRio::FUNCSEL);
        update_pad::<N>(|value| (value | PAD_IN_ENABLE) & !PAD_OUT_DISABLE);
        write32(rio_addr(RIO_OE + ATOMIC_SET), pin_mask::<N>());
        ConfiguredPin { _mode: PhantomData }
    }

    pub fn into_function<const F: u8>(self) -> ConfiguredPin<N, Function<F>> {
        assert!(F <= GPIO_CTRL_FUNCSEL_MAX);
        set_function::<N>(F);
        ConfiguredPin { _mode: PhantomData }
    }

    pub fn into_function_select<F>(self) -> ConfiguredPin<N, F>
    where
        F: FunctionSelect,
    {
        set_function::<N>(F::FUNCSEL);
        ConfiguredPin { _mode: PhantomData }
    }
}

impl<const N: u8> ConfiguredPin<N, Output>
where
    Pin<N>: ValidPin,
{
    pub fn set_high(&mut self) {
        write32(rio_addr(RIO_OUT + ATOMIC_SET), pin_mask::<N>());
    }

    pub fn set_low(&mut self) {
        write32(rio_addr(RIO_OUT + ATOMIC_CLEAR), pin_mask::<N>());
    }

    pub fn toggle(&mut self) {
        write32(rio_addr(RIO_OUT + ATOMIC_XOR), pin_mask::<N>());
    }
}

impl<const N: u8> ConfiguredPin<N, Input>
where
    Pin<N>: ValidPin,
{
    pub fn is_high(&self) -> bool {
        read32(rio_addr(RIO_SYNC_IN)) & pin_mask::<N>() != 0
    }

    pub fn is_low(&self) -> bool {
        !self.is_high()
    }
}

#[inline(always)]
const fn pin_mask<const N: u8>() -> u32 {
    1u32 << N
}

#[inline(always)]
const fn gpio_addr<const N: u8>(offset: usize) -> usize {
    IO_BANK0_BASE + GPIO_STRIDE * N as usize + offset
}

#[inline(always)]
const fn pad_addr<const N: u8>() -> usize {
    PADS_BANK0_BASE + PAD_BANK0_OFFSET + PAD_STRIDE * N as usize
}

#[inline(always)]
const fn rio_addr(offset: usize) -> usize {
    SYS_RIO0_BASE + offset
}

fn set_function<const N: u8>(funcsel: u8)
where
    Pin<N>: ValidPin,
{
    let ctrl_addr = gpio_addr::<N>(GPIO_CTRL_OFFSET);
    let ctrl = read32(ctrl_addr);
    let ctrl = (ctrl & !(GPIO_CTRL_FUNCSEL_MASK | GPIO_CTRL_OUTOVER_MASK | GPIO_CTRL_OEOVER_MASK))
        | u32::from(funcsel)
        | GPIO_CTRL_OUTOVER_PERI
        | GPIO_CTRL_OEOVER_PERI;
    write32(ctrl_addr, ctrl);
}

fn set_pad_bits<const N: u8>(mask: u32, value: u32)
where
    Pin<N>: ValidPin,
{
    update_pad::<N>(|pad| (pad & !mask) | (value & mask));
}

fn update_pad<const N: u8>(f: impl FnOnce(u32) -> u32)
where
    Pin<N>: ValidPin,
{
    let addr = pad_addr::<N>();
    let value = read32(addr);
    write32(addr, f(value));
}
