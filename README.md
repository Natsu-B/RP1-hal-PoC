# RP1 HAL

This repository is the workspace for RP1 firmware HAL work. It contains the
shared ABI definitions, a minimal runtime, a small HAL facade, entry-point
macro support, build-time RP1 note generation, and a minimal firmware example.

## `rp1-abi`

`crates/rp1-abi` defines the initial fixed `.note.rp1` ABI shared by RP1
firmware images and the CM5 RP1 bootloader PoC. It is `#![no_std]` and currently
contains only the boot note layout and owner bitmap device constants.

## Minimal Firmware

`examples/minimal` builds a `thumbv7m-none-eabi` no-std firmware ELF and uses
`rp1-build` to generate an RP1 boot note from `examples/minimal/rp1.toml`.

Recommended build flow:

```sh
nix develop
cargo run -p cargo-rp1 -- build --example minimal
```

This builds the example, attaches `.note.rp1`, checks the minimal bootloader
compatibility rules, and writes:

```text
target/rp1/release/RP1.elf
```

The minimal example now exercises the first HAL API surface:

- `Peripherals` owns `gpio`.
- `gpio.pin::<0>().into_output()` type-checks as an owned GPIO output pin.
- the loop calls `ConfiguredPin::toggle()` and `mailbox::poll()`.

GPIO output and input now use RP1 MMIO through IO_BANK0, SYS_RIO0, and
PADS_BANK0. `set_high`, `set_low`, and `toggle` write the SYS_RIO atomic SET,
CLEAR, and XOR aliases, so they do not perform read-modify-write on `RIO_OUT`.
The mailbox module is still a version responder skeleton only: it exposes the
non-PIO firmware version shape and reports `GET_FEATURE("PIO ")` as unsupported,
but it is not connected to an RP1 mailbox shared buffer yet.

GPIO scope:

- supported pins: GPIO0..GPIO27, bank0 only
- supported modes: input, output, basic function select
- output methods: `set_high`, `set_low`, `toggle`
- input methods: `is_high`, `is_low`
- default output value: `into_output()` preserves the existing `RIO_OUT` bit and
  only enables output
- function select values follow Raspberry Pi `pinctrl-rp1.c`: SYS_RIO/GPIO is
  function 5, PROC_RIO is function 6, and PIO is function 7

Not implemented yet:

- pull-up/down API
- drive strength API
- slew rate API
- interrupt API
- debounce/filter API
- mailbox transport

The current register offsets are based on Raspberry Pi `pinctrl-rp1.c` and the
RP1 peripheral address map:

```text
IO_BANK0_BASE   = 0x400d0000
SYS_RIO0_BASE   = 0x400e0000
PADS_BANK0_BASE = 0x400f0000
GPIO_CTRL(N)    = IO_BANK0_BASE + 0x004 + 8 * N
RIO_OUT         = SYS_RIO0_BASE + 0x00
RIO_OE          = SYS_RIO0_BASE + 0x04
RIO_NOSYNC_IN   = SYS_RIO0_BASE + 0x08
RIO_SYNC_IN     = SYS_RIO0_BASE + 0x0c
PAD(N)          = PADS_BANK0_BASE + 0x004 + 4 * N
```

Manual build fallback:

```sh
nix develop -c cargo build -p rp1-example-minimal --release --target thumbv7m-none-eabi
```

Attach the generated note to the ELF:

```sh
NOTE_BIN=$(find target/thumbv7m-none-eabi/release/build/rp1-example-minimal-* -name rp1_note.bin | head -n1)
tools/attach-rp1-note.sh \
  target/thumbv7m-none-eabi/release/rp1-example-minimal \
  "$NOTE_BIN" \
  target/thumbv7m-none-eabi/release/rp1-example-minimal-note.elf
```

Or build and attach the note in one step:

```sh
nix develop -c tools/build-minimal-note.sh
```

Build the GPIO blink example with the same cargo-rp1 flow:

```sh
nix develop -c cargo run -p cargo-rp1 -- build --example gpio_blink
```

`examples/gpio_blink` toggles `gpio.pin::<0>()`. Change the const generic pin
number in the example to match the GPIO that is safely wired on the target
board.

The firmware linker places all loadable segments in RP1 SRAM starting at
`0x20000000`, so `RP1-bootloader-PoC` can materialize the ELF into a contiguous
bootstrap image.

Earlier minimal ELF builds kept `.bss` in a separate `PT_LOAD` at `0x20040000`.
That address is outside the PoC RP1 materializer window, which starts at
`0x20000000` and is capped at the RP1 bootstrap scratch size, so the bootloader
reported `Rp1ImageInvalid`. The runtime linker script now keeps `.vector_table`,
`.text`, `.data`, and `.bss` in the same 64 KiB RP1 SRAM image.

The minimal owner bitmap generated from `examples/minimal/rp1.toml` is:

```text
owner_rp1      = 0xc0
owner_linux    = 0x33f
owner_disabled = 0x0
mailbox         = 0x1
version_kind    = 0
```

This is the Linux handoff policy used by the TFTP reload smoke path:
`gpio`, `uart0`, `uart1`, `i2c0`, `i2c1`, `spi0`, `dma`, and `timer` are
Linux-owned; `pio0` and `pio1` remain RP1-owned because Linux PIO ownership is
not accepted by the current policy validator.

To smoke-test the ELF with `RP1-bootloader-PoC`, copy the note-attached ELF to
the TFTP root as `RP1.elf` and boot a TFTP-enabled PoC image:

```sh
cp target/rp1/release/RP1.elf /opt/rpi-cm5-hack/tftpboot/RP1.elf
```

Expected UART markers:

```text
[RP1NOTE] valid: owner_rp1=0xc0 owner_linux=0x33f owner_disabled=0x0 mailbox=0x1 version_kind=0
[RP1NOTE] owner gpio=linux
[RP1NOTE] owner pio0=rp1
[RP1NOTE] owner pio1=rp1
[RP1ELF] load_base=0x20000000 image_len=... entry=0x20000069 stack=0x100030d0
[RP1BOOT] proc0 started
```

## Development Shell

Enter the Nix shell before building RP1 firmware code:

```sh
nix develop
```

The shell provides:

- nightly Rust
- `rust-src`
- `llvm-tools-preview`
- `thumbv7m-none-eabi`
- `cargo-binutils`
- `llvm-objcopy` / `rust-objcopy`
- `readelf`
- `xxd`
- `dtc`

The standard build command is:

```sh
cargo build --workspace
```

Build the firmware target explicitly when producing RP1 images:

```sh
cargo build -p rp1-example-minimal --release --target thumbv7m-none-eabi
```

The shell also provides a convenience wrapper:

```sh
build-rp1-hal
```

`build-rp1-hal` runs the same target build through the Nix-provided toolchain.
