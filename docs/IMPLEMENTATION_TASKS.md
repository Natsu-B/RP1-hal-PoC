# IMPLEMENTATION_TASKS

## Scope

Implement the host-only static/build package for the RP1 shared SRAM canonical LDREX-CLREX-STREX exclusive-monitor experiment.

No hardware, TFTP, serial devices, openocd, system services, or protected WIP repositories may be touched.

## Experiment

- Canonical shared SRAM scratch word: `0x2000f800`
- No alias address is used; reject alias `0x2002f800` and neighboring `0x2000f900`.
- Runtime precheck must prove canonical scratch write and restore visibility.
- Critical PRIMASK-held window must be adjacent `LDREX [canonical]`, `CLREX`, `STREX [canonical]`, `DSB SY`, exactly one each.
- Publish a 24-word `EXC1` record, checksumed, with magic written last.
- Record format low version is `3`; kind is unique to CLREX.
- GPIO markers: calibration `360`, ZERO `401`, FAIL `417`, SFX `425`, SPLIT `433`, precheck/invalid `449`.
- Hardware GO classifications are ZERO, FAIL, and SFX only. PRES, SPLIT, and PFLT are invalid for hardware GO.

## Required Gates

- Build firmware ELF.
- Run source mutation validator.
- Run ELF validator.
- Run host Rust tests where available.
- Save `reports/build.log`.
- Save artifact path and sha256 in `reports/last-artifact.json`.
- Keep hardware stage directories empty and mark hardware evidence OPEN.
