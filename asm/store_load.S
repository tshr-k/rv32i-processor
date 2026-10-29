# Loads straight after a store to the same word, which in the pipeline need the store-to-load bypass
# The loop runs twice, as only cache hits leave no bubble between a store and load, and each
# store changes its word on the second pass
.equ DATA_BASE, 0x80000200  # mem[] offsets in the comments below are relative to DATA_BASE

.section .text
.globl _start

_start:
    li   x31, DATA_BASE  # Data base address, clear of the code
    li   x1, 0x11223344
    addi x3, x0, 0x55
    addi x5, x0, -1
    addi x12, x0, 2      # Loop counter
loop:
    sw   x1, 0(x31)      # mem[0x00] = 0x11223344
    lw   x2, 0(x31)      # Whole word from the store: x2 = 0x11223344
    sb   x3, 1(x31)      # mem[0x00] = 0x11225544
    lw   x4, 0(x31)      # One byte from the store, three from memory: x4 = 0x11225544
    sh   x5, 2(x31)      # mem[0x00] = 0xffff5544
    lhu  x6, 2(x31)      # x6 = 0xffff
    sw   x12, 12(x31)    # mem[0x0c] = 2, then 1
    lw   x10, 12(x31)    # x10 = 2, then 1
    add  x11, x10, x10   # Load-use on a load from the store: x11 = 4, then 2
    addi x12, x12, -1
    bne  x12, x0, loop   # Taken once
1:
    jal  x0, 1b          # Halt
