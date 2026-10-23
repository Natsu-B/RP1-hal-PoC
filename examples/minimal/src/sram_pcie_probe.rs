//! Diagnostic: does shared SRAM misbehave, seen from an M3 core, while PCIe is
//! (re)initialised (proc0's endpoint bring-up and the host's re-init after RP1
//! reload)? proc0 starts proc1 at the top of `main`; proc1 runs the sampler
//! (sram_pcie_probe.S) for 3 s from its own ISRAM, state in its own DSRAM,
//! no stack use, while proc0 continues the normal endpoint bring-up. After the window this module publishes a
//! summary to shared SRAM RESULT (0x2000f400, read by the host over BAR2) and
//! writes MAGIC last.

const ISRAM: usize = 0x1000_0000;
const STATE: usize = 0x1000_2000;
const RESULT: usize = 0x2000_f400;
const RESULT_WORDS: usize = 64;
const MAGIC: u32 = u32::from_le_bytes(*b"SPP1");

unsafe extern "C" {
    static rp1_sram_pcie_probe_start: u8;
    static rp1_sram_pcie_probe_end: u8;
    fn rp1_sram_pcie_fetch_target();
}

fn rd(addr: usize) -> u32 {
    unsafe { core::ptr::read_volatile(addr as *const u32) }
}

fn wr(addr: usize, value: u32) {
    unsafe { core::ptr::write_volatile(addr as *mut u32, value) }
}

const FLAG: usize = 0x2000_f5f0;
const P1GO: u32 = u32::from_le_bytes(*b"P1GO");
const CTRL: usize = 0x4001_4000;
const DONE: usize = 0x4001_4018;
const RAW_LOW: usize = 0x400a_c028;

unsafe extern "C" {
    fn rp1_sram_pcie_p1_entry();
}

/// proc0: start the sampler on proc1 and wait (bounded, 100 ms) until it runs
/// from proc1 ISRAM. Returns normally either way; the result word 2 records
/// the launch status for the host.
pub fn launch_proc1() {
    for i in 0..RESULT_WORDS {
        wr(RESULT + 4 * i, 0);
    }
    wr(FLAG, 0);
    let start = core::ptr::addr_of!(rp1_sram_pcie_probe_start) as usize & !1;
    let end = core::ptr::addr_of!(rp1_sram_pcie_probe_end) as usize;
    wr(RESULT + 4, (end - start) as u32);
    let ctrl = rd(CTRL);
    let done = rd(DONE);
    wr(RESULT + 4 * 52, ctrl);
    wr(RESULT + 4 * 53, done);
    if ctrl & (1 << 31) == 0 || done & (1 << 31) != 0 {
        wr(RESULT + 4 * 54, 0xbad0_0001); // proc1 not held in reset
        return;
    }
    unsafe { core::arch::asm!("dsb sy", options(nostack, preserves_flags)) };
    wr(0x4015_400c, 0xb007_c0de);
    wr(0x4015_401c, 0x1000_30d0);
    let entry = rp1_sram_pcie_p1_entry as usize as u32 | 1;
    wr(0x4015_4014, entry ^ 0x4ff8_3f2d);
    unsafe { core::arch::asm!("dsb sy", options(nostack, preserves_flags)) };
    wr(CTRL, ctrl & !(1 << 31));
    unsafe { core::arch::asm!("dsb sy", "sev", options(nostack, preserves_flags)) };
    let t0 = rd(RAW_LOW);
    loop {
        if rd(FLAG) == P1GO {
            wr(RESULT + 4 * 54, rd(RAW_LOW).wrapping_sub(t0)); // launch latency, us
            return;
        }
        if rd(RAW_LOW).wrapping_sub(t0) > 100_000 {
            wr(RESULT + 4 * 54, 0xbad0_0002); // proc1 did not report
            return;
        }
    }
}

/// proc1, after the window: publish STATE (proc1 DSRAM) to shared SRAM RESULT.
/// Words 2..47 = STATE words 0..45, 48..51 = final TEST / expected / SysTick CSR / RVR.
#[unsafe(no_mangle)]
extern "C" fn rp1_sram_pcie_probe_publish() {
    for i in 0..46 {
        wr(RESULT + 4 * (2 + i), rd(STATE + 4 * i));
    }
    wr(RESULT + 4 * 48, rd(STATE + 172));
    wr(RESULT + 4 * 49, rd(STATE + 176));
    wr(RESULT + 4 * 50, rd(STATE + 164));
    wr(RESULT + 4 * 51, rd(STATE + 168));
    unsafe { core::arch::asm!("dsb sy", options(nostack, preserves_flags)) };
    wr(RESULT, MAGIC);
    unsafe { core::arch::asm!("dsb sy", options(nostack, preserves_flags)) };
}

core::arch::global_asm!(include_str!("sram_pcie_probe.S"), options(raw));
