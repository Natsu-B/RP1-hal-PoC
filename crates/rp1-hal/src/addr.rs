pub const RP1_PERI_BASE: usize = 0x4000_0000;

pub const IO_BANK0_BASE: usize = RP1_PERI_BASE + 0x000d_0000;
pub const SYS_RIO0_BASE: usize = RP1_PERI_BASE + 0x000e_0000;
pub const PADS_BANK0_BASE: usize = RP1_PERI_BASE + 0x000f_0000;

pub const GPIO_BASE: usize = IO_BANK0_BASE;
pub const UART0_BASE: usize = RP1_PERI_BASE + 0x0003_0000;
pub const UART1_BASE: usize = RP1_PERI_BASE + 0x0003_4000;
pub const I2C0_BASE: usize = RP1_PERI_BASE + 0x0007_0000;
pub const I2C1_BASE: usize = RP1_PERI_BASE + 0x0007_4000;
pub const SPI0_BASE: usize = RP1_PERI_BASE + 0x0005_0000;
pub const PIO0_BASE: usize = RP1_PERI_BASE + 0x0017_8000;
pub const DMA_BASE: usize = RP1_PERI_BASE + 0x0018_8000;

// Linux pinctrl-rp1.c は bank0 の IO_BANK0/SYS_RIO0/PADS_BANK0 offset を
// それぞれ 0x0000/0x0000/0x0004 として扱う。ここでは GPIO0..27 だけを
// 対象にするため、bank1/bank2 の offset はまだ定義しない。
