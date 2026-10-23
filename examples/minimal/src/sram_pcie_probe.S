/*
 * Shared-SRAM-during-PCIe-init sampler (diagnostic only).
 *
 * Copied by proc1 into its own ISRAM (0x10000000) and called there with r0 = address of a
 * one-instruction function located in shared SRAM (fetch target). During the
 * sampling window it uses no stack and touches shared SRAM only through the
 * measured accesses (TEST word store/load and the fetch call). All state lives
 * in the calling core's DSRAM at STATE (0x10002000). Interrupts are masked for the window.
 *
 * STATE word offsets (bytes):
 *   0 max_store_cycles   4 max_load_cycles   8 max_fetch_cycles  12 max_gap_us
 *  16 mismatches        20 first_mm_ts      24 first_mm_value   28 last_mm_ts
 *  32 max_total_ts      36 min_total        40 max_total        44 first_mm_expected
 *  48 scratch           52 iterations       56 end_ts           60 start_ts
 *  64..163 bucket codes (100 x u8, 30 ms each, max per-iteration total cycles)
 * 164 saved SYST_CSR   168 saved SYST_RVR  172 final_word      176 final_expected
 */
    .syntax unified
    .thumb
    .section .text.rp1_sram_pcie_probe,"ax",%progbits
    .balign 4
    .global rp1_sram_pcie_probe_start
    .global rp1_sram_pcie_probe_end
    .thumb_func
rp1_sram_pcie_probe_start:
    push    {r4-r11, lr}
    mrs     r1, primask
    push    {r1}
    cpsid   i

    mov     r9, r0                  /* fetch target (thumb bit set by caller) */
    movw    r4, #0xf5c0             /* TEST = 0x2000f5c0 */
    movt    r4, #0x2000
    movw    r5, #0xe018             /* SYST_CVR */
    movt    r5, #0xe000
    movw    r6, #0xc028             /* RP1 TIMER raw low (1 MHz) */
    movt    r6, #0x400a
    movw    r7, #0x2000             /* STATE = 0x10002000 (proc0 DSRAM) */
    movt    r7, #0x1000

    /* zero STATE[0..180) */
    movs    r0, #0
    movs    r1, #0
0:  str     r0, [r7, r1]
    adds    r1, r1, #4
    cmp     r1, #180
    blo     0b
    mvn     r0, #0
    str     r0, [r7, #36]           /* min_total = ~0 */

    /* SysTick: free-running 24-bit down counter on the core clock */
    movw    r2, #0xe010
    movt    r2, #0xe000
    ldr     r0, [r2]
    str     r0, [r7, #164]
    ldr     r0, [r2, #4]
    str     r0, [r7, #168]
    movs    r0, #0
    str     r0, [r2]
    mvn     r0, #0xff000000         /* 0x00ffffff */
    str     r0, [r2, #4]
    movs    r0, #0
    str     r0, [r2, #8]
    movs    r0, #5
    str     r0, [r2]

    movw    r10, #0x0000            /* pattern */
    movt    r10, #0x5a5a
    ldr     r8, [r6]                /* start */
    str     r8, [r7, #60]
    mov     r11, r8                 /* last iteration timestamp */

1:  ldr     r0, [r6]
    sub     r1, r0, r8
    movw    r2, #0xc6c0             /* 3,000,000 us window */
    movt    r2, #0x002d
    cmp     r1, r2
    bhs     9f

    sub     r2, r0, r11             /* gap since previous iteration */
    mov     r11, r0
    ldr     r3, [r7, #12]
    cmp     r2, r3
    it      hi
    strhi   r2, [r7, #12]

    movw    r2, #30000
    udiv    r1, r1, r2              /* bucket index 0..99 (30 ms) */

    /* store */
    ldr     r2, [r5]
    str     r10, [r4]
    dsb     sy
    ldr     r3, [r5]
    sub     r0, r2, r3
    bfc     r0, #24, #8
    str     r0, [r7, #48]
    ldr     r2, [r7, #0]
    cmp     r0, r2
    it      hi
    strhi   r0, [r7, #0]

    /* load (value consumed before the second timestamp) */
    ldr     r2, [r5]
    ldr     r12, [r4]
    cmp     r12, r10
    ldr     r3, [r5]
    beq     3f
    ldr     r0, [r7, #16]
    adds    r0, r0, #1
    str     r0, [r7, #16]
    cmp     r0, #1
    bne     2f
    ldr     r0, [r6]
    str     r0, [r7, #20]
    str     r12, [r7, #24]
    str     r10, [r7, #44]
2:  ldr     r0, [r6]
    str     r0, [r7, #28]
3:  sub     r0, r2, r3
    bfc     r0, #24, #8
    ldr     r2, [r7, #4]
    cmp     r0, r2
    it      hi
    strhi   r0, [r7, #4]
    ldr     r2, [r7, #48]
    add     r0, r0, r2
    str     r0, [r7, #48]

    /* instruction fetch from shared SRAM */
    ldr     r2, [r5]
    blx     r9
    ldr     r3, [r5]
    sub     r2, r2, r3
    bfc     r2, #24, #8
    ldr     r3, [r7, #8]
    cmp     r2, r3
    it      hi
    strhi   r2, [r7, #8]
    ldr     r0, [r7, #48]
    add     r0, r0, r2              /* total cycles of this iteration */

    ldr     r3, [r7, #36]
    cmp     r0, r3
    it      lo
    strlo   r0, [r7, #36]
    ldr     r3, [r7, #40]
    cmp     r0, r3
    bls     4f
    str     r0, [r7, #40]
    ldr     r3, [r6]
    str     r3, [r7, #32]
4:
    /* bucket code: <128 exact, else 128 + 8*(log2-7) + 3-bit mantissa */
    cmp     r0, #128
    blo     5f
    clz     r2, r0
    rsb     r2, r2, #31             /* e = floor(log2(total)) >= 7 */
    sub     r3, r2, #3
    lsr     r3, r0, r3
    and     r3, r3, #7
    sub     r2, r2, #7
    lsl     r2, r2, #3
    add     r2, r2, #128
    add     r2, r2, r3
    cmp     r2, #255
    it      hi
    movhi   r2, #255
    b       6f
5:  mov     r2, r0
6:  add     r3, r7, #64
    add     r3, r3, r1
    ldrb    r12, [r3]
    cmp     r2, r12
    it      hi
    strbhi  r2, [r3]

    ldr     r2, [r7, #52]
    adds    r2, r2, #1
    str     r2, [r7, #52]
    add     r10, r10, #0x01010101
    b       1b

9:  str     r0, [r7, #56]           /* end timestamp */
    sub     r10, r10, #0x01010101   /* last value written to TEST */
    ldr     r12, [r4]
    str     r12, [r7, #172]
    str     r10, [r7, #176]

    movw    r2, #0xe010             /* restore SysTick */
    movt    r2, #0xe000
    movs    r0, #0
    str     r0, [r2]
    ldr     r0, [r7, #168]
    str     r0, [r2, #4]
    ldr     r0, [r7, #164]
    str     r0, [r2]

    pop     {r1}
    msr     primask, r1
    pop     {r4-r11, pc}
    .balign 4
rp1_sram_pcie_probe_end:

    .section .text.rp1_sram_pcie_fetch,"ax",%progbits
    .balign 4
    .global rp1_sram_pcie_fetch_target
    .thumb_func
rp1_sram_pcie_fetch_target:
    bx      lr

/*
 * proc1 entry (runs from shared SRAM only until the sampler is copied).
 * ROM enters with r0 = 1 and MSP in proc1's own DSRAM (0x100030d0).
 */
    .section .text.rp1_sram_pcie_p1,"ax",%progbits
    .balign 4
    .global rp1_sram_pcie_p1_entry
    .thumb_func
rp1_sram_pcie_p1_entry:
    cpsid   i
    cmp     r0, #1
    bne     8f
    ldr     r1, =rp1_sram_pcie_probe_start
    bic     r1, r1, #1              /* symbol carries the Thumb bit */
    ldr     r2, =rp1_sram_pcie_probe_end
    movw    r3, #0x0000
    movt    r3, #0x1000
7:  ldr     r12, [r1], #4
    str     r12, [r3], #4
    cmp     r1, r2
    blo     7b
    dsb     sy
    isb     sy
    ldr     r1, =0x2000f5f0         /* FLAG: proc1 started */
    ldr     r2, =0x4f473150         /* "P1GO" */
    str     r2, [r1]
    dsb     sy
    ldr     r0, =rp1_sram_pcie_fetch_target
    movw    r1, #0x0001
    movt    r1, #0x1000
    blx     r1
    bl      rp1_sram_pcie_probe_publish
8:  wfe
    b       8b
    .ltorg
