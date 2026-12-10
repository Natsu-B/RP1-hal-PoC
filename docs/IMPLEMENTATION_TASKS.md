# IMPLEMENTATION_TASKS

## Scope

Implement the host-only static/build package for the proc0 shared SRAM alias bit17 exclusive-monitor experiment.

No hardware, TFTP, serial devices, openocd, system services, or protected WIP repositories may be touched.

## Experiment

- Canonical shared SRAM scratch word: `0x2000f800`
- Bit17 read alias: `0x2002f800`
- Alias is read-only for this experiment; all writes use the canonical address.
- Runtime precheck must prove canonical/alias equality, canonical scratch write visibility through both views, and canonical restore visibility through both views.
- Critical PRIMASK-held window must be adjacent `LDREX [alias]` then `STREX [canonical]`.
- Publish a 24-word `EXA1` record, checksumed, with magic written last.
- GPIO markers: calibration `360`, ZERO `401`, FAIL `417`, SPLIT `433`, precheck/invalid `449`.

## Required Gates

- Build firmware ELF.
- Run source mutation validator.
- Run ELF validator.
- Run host Rust tests where available.
- Save `reports/build.log`.
- Save artifact path and sha256 in `reports/last-artifact.json`.
- Keep hardware stage directories empty and mark hardware evidence OPEN.
