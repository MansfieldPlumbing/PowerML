# Weights of 2 bits and 1 bit, straight into Hexagon's matrix unit

HMX on a Hexagon V73 (Snapdragon 8 Gen 2) reads 2-bit and 1-bit weights itself, with no unpacking on HVX. One 2-bit load holds -2, -1, 0 and 1, so ternary weights fit; one 1-bit load holds 1 and -1.

LLVM lists the loads `weight.c`, `weight.sc`, `weight.ubit`, `weight.sbit` and `weight.sm` with their instruction words, but not what they do. The scripts here run them on a phone, without a model, and read the sums back whole.

Everything below was measured on one OnePlus 11 (SM8550) on December 26, 2026.

## What each load does

| Load | Weight codes | Bytes for 32 x 32 weights |
|---|---|---|
| `weight.b` | 8 bits: -128 to 127 | 1,024 |
| `weight.n` | 4 bits: -8 to 7 | 512 |
| `weight.c` | 2 bits: 00 is 0, 01 is 1, 10 is -2, 11 is -1 | 256 |
| `weight.sc` | 2 bits: 00 is 2, 01 is 1, 10 is -2, 11 is -1 | 256 |
| `weight.ubit` | 1 bit: 0 is 0, 1 is 1 | 128 |
| `weight.sbit` | 1 bit: 0 is 1, 1 is -1 | 128 |
| `weight.sm` | 8 bits: 00 to 7F are 0 to 127, 80 to FF are -1 to -128 (14 values tried) | 1,024 |

**The order of the codes**, lowest bits first:

- 2 bits: 16 codes for output 0, then 16 for output 1, up to output 31, all for inputs 1 to 16; the second 128 bytes hold the same for inputs 17 to 32. Within the 16, the inputs come as 1 5 9 13, 2 6 10 14, 3 7 11 15, 4 8 12 16.
- 1 bit: 32 codes for output 0, then 32 for output 1, up to output 31. Within the 32, the inputs come as 1 5 9 13 17 21 25 29, 2 6 10 and so on to 30, 3 to 31, 4 to 32.

## Random numbers

Random weights times random activations from 0 to 255, 1 to 512 blocks deep (up to 16,384 inputs), every output compared with plain arithmetic on the PC, in the order above:

| Load | Runs | Outputs compared | Wrong |
|---|---|---|---|
| `weight.c` | 2 cool, 1 hot | 737,280 | 0 |
| `weight.sc` | 2 cool, 1 hot | 737,280 | 0 |
| `weight.ubit` | 2 cool, 1 hot | 737,280 | 0 |
| `weight.sbit` | 2 cool, 1 hot | 737,280 | 0 |
| `weight.b` | beside each of the 12 | 393,216 | 0 |
| `weight.n` | beside each of the 12 | 393,216 | 0 |

Each run has its own random numbers. The hot runs came after 20 seconds of matrix work without a pause, which had slowed the chip to between 1,143 and 1,395 MHz.

Sums past 2^31 don't stop at a largest value, they wrap around. The test reads back bits 0 to 30, so it can tell sums up to about 1.07 billion either way apart; larger ones, up to 4.35 billion, came back right apart from whole multiples of 2^31. Within 1.07 billion the worst case has room for 65,793 blocks of 2-bit weights (2.1 million inputs), or 131,586 blocks of 1-bit weights.

## How long the matrix unit waits

Weights either stay in fast memory (VTCM), or stream from 64 MB of main memory by DMA, 1 MB at a time and always one block ahead. "Rows" is how many rows of activations go through a block of weights before it is replaced. A multiply is 64 rows of 32 inputs times 32 x 32 weights. Medians of 5 rounds at 1,402 MHz; for 8 and 4 bits, of the 5 rounds beside `weight.c`.

| Rows | Load | From fast memory: million multiplies/s | cycles | From main memory: million multiplies/s, median (slowest) | cycles | waiting, median (most) | GB/s read |
|---|---|---|---|---|---|---|---|
| 64 | `weight.b` | 196 | 7.16 | 50 (50) | 28.04 | 71.3% (71.5%) | 51.2 |
| 64 | `weight.n` | 244 | 5.74 | 100 (100) | 14.00 | 53.4% (53.4%) | 51.3 |
| 64 | `weight.c` | 251 | 5.58 | 201 (201) | 6.97 | 13.9% (14.2%) | 51.5 |
| 64 | `weight.sc` | 251 | 5.58 | 201 (200) | 6.98 | 14.1% (14.5%) | 51.4 |
| 64 | `weight.ubit` | 248 | 5.65 | 235 (234) | 5.97 | 2.4% (2.5%) | 30.1 |
| 64 | `weight.sbit` | 266 | 5.27 | 250 (249) | 5.61 | 2.2% (2.6%) | 32.0 |
| 128 | `weight.b` | 196 | 7.16 | 100 (100) | 13.98 | 45.7% (45.9%) | 51.3 |
| 128 | `weight.n` | 244 | 5.74 | 201 (201) | 6.97 | 9.9% (10.1%) | 51.4 |
| 128 | `weight.c` | 251 | 5.58 | 238 (237) | 5.90 | 2.4% (2.7%) | 30.4 |
| 128 | `weight.sc` | 251 | 5.58 | 238 (237) | 5.89 | 2.3% (2.6%) | 30.5 |
| 128 | `weight.ubit` | 248 | 5.65 | 239 (239) | 5.86 | 1.2% (1.3%) | 15.3 |
| 128 | `weight.sbit` | 266 | 5.27 | 257 (256) | 5.46 | 1.3% (1.4%) | 16.4 |
| 256 | `weight.b` | 196 | 7.15 | 189 (189) | 7.43 | 2.6% (2.6%) | 48.3 |
| 256 | `weight.n` | 244 | 5.74 | 229 (227) | 6.13 | 2.3% (2.8%) | 29.2 |
| 256 | `weight.c` | 251 | 5.58 | 244 (243) | 5.75 | 1.2% (1.4%) | 15.6 |
| 256 | `weight.sc` | 251 | 5.58 | 244 (243) | 5.74 | 1.1% (1.5%) | 15.6 |
| 256 | `weight.ubit` | 248 | 5.65 | 242 (242) | 5.80 | 0.6% (0.6%) | 7.7 |
| 256 | `weight.sbit` | 266 | 5.27 | 261 (261) | 5.36 | 0.6% (0.7%) | 8.4 |
| 512 | `weight.b` | 196 | 7.15 | 191 (190) | 7.35 | 1.9% (2.2%) | 24.4 |
| 512 | `weight.n` | 244 | 5.73 | 236 (236) | 5.94 | 1.2% (1.3%) | 15.1 |
| 512 | `weight.c` | 251 | 5.58 | 247 (247) | 5.67 | 0.7% (0.7%) | 7.9 |
| 512 | `weight.sc` | 251 | 5.58 | 247 (247) | 5.67 | 0.7% (0.7%) | 7.9 |
| 512 | `weight.ubit` | 248 | 5.65 | 243 (243) | 5.77 | 0.3% (0.4%) | 3.9 |
| 512 | `weight.sbit` | 266 | 5.27 | 263 (263) | 5.32 | 0.4% (0.4%) | 4.2 |

From fast memory, 4 bits are 25% faster than 8, and fewer bits add little. What they save is reading: main memory gives about 51 GB/s, and at 64 rows that is enough for a quarter of the 8-bit speed, but for 80% of the 2-bit speed and 94 to 95% of the 1-bit speed.

**Why 2 bits are 4 times as fast as 8 at 64 rows.** Both read at the memory's limit, about 51 GB/s, and a 2-bit block is a quarter of the size. In cycles: a multiply takes 28.04 with 8 bits, of which 20.0 are waiting, and 6.97 with 2 bits, of which 1.0 is waiting. So the unit works 3.0 times as much of the time, and each multiply takes 1.34 times fewer cycles of work (8.0 against 6.0). The clock was the same.

**How waiting is counted.** Before each block the program reads the cycle counter, asks the DMA engine until the block has arrived, and reads the counter again. The sum over all blocks, divided by the cycles of the whole task, is the share in the table. It includes a few hundred cycles a block for asking even when the block is there. Sending the next request counts as work, not as waiting.

**Fewer than 64 rows.** A multiply as used here always takes in 64 rows, filled or not. With 1, 4, 16 or 32 rows a block the unit does the same and waits the same as with 64; it only gives fewer useful sums. That follows from how the program works and was not measured apart.

**Two times for one load.** From fast memory, `New-LowBitProbe.ps1` gave 6.44 cycles a multiply for 4 bits and 6.40 for 2 bits, where this table has 5.74 and 5.58; for 8 bits both gave 7.15 or 7.16. The first script multiplies by one and the same block of 32 x 32 weights 1,000 times; this one goes on to the next block of weights each time, through 1 MB, as a model would. Why that is faster for small weights was not looked into. The numbers to quote are the ones in the table.

Nothing else ran on the chip: one thread, no vector work, and the activations stayed the same.
## What this does not show

Other chips, a second phone, or what 2-bit or 1-bit weights do to a model's quality. No model has run on this.

## Other work

[MixFold](https://arxiv.org/abs/2611.26976v3) (Kim, Seo, Kim, You and Chen, November 2026) runs native 2-bit weights with the values -2, -1, 0 and 1 on the matrix unit of a Snapdragon 8 Elite Gen 5, in whole language models. What is here is about the V73: the raw instructions, their packing order, and a test anyone can run again.

## Files

- `results.txt`: what the scripts printed for every run
- `receipts/`: what the phone runner wrote for each run, with the SHA-256 of the library and of what came back
- `../New-LowBitProbe.ps1`: constant weights: what a load does, its order, its time (see "Two times for one load")
- `../New-LowBitCheck.ps1`: the random numbers
- `../New-FeedTest.ps1`: the waiting
- `../LowBit.Common.ps1`: what the last two share

## Run it again

It needs PowerShell 7.4 or later, PSC's main beside this checkout, the phone app installed and an SM8550 phone on USB. In `yue2/phone-test`:

```powershell
./New-LowBitProbe.ps1 -Out ../../build/low-bit -PowerML ../.. -Load c -Test Values
./New-LowBitProbe.ps1 -Out ../../build/low-bit -PowerML ../.. -Load c -Test Order -Base 0 -Other 1
./New-LowBitCheck.ps1 -Out ../../build/low-bit -PowerML ../.. -Load c -Seed 1
./New-FeedTest.ps1 -Out ../../build/low-bit -PowerML ../.. -Load c
```

`-Load` is `c`, `sc`, `ubit` or `sbit`; `New-LowBitProbe.ps1` also takes `n` and `sm`. For `Order` and `Time` it wants `-End 384` with `n`, `-End 896` with `sm` and `-End 0` with the 1-bit loads. `-BuildOnly` needs no phone. The runs here used PSC 967da68.

### Check the baseline before measuring concurrent work

The offline checks exercise packed tile decoding and the baseline gate with synthetic data. They need no phone.

```powershell
./Test-FeedOracle.ps1
./Test-FeedBaselineGate.ps1
./New-FeedTest.ps1 -Out ../../build/low-bit -PowerML ../.. -Load c -BuildOnly
```

With an authorized SM8550 phone, run `New-FeedTest.ps1` separately with `-Load c` and `-Load sbit` and the default five rounds. Supply the two resulting folders to the gate.

```powershell
./New-FeedTest.ps1 -Out ../../build/low-bit -PowerML ../.. -Load c
./New-FeedTest.ps1 -Out ../../build/low-bit -PowerML ../.. -Load sbit
./Test-FeedBaseline.ps1 -TwoBitFolder <feed-c-folder> -SignedBitFolder <feed-sbit-folder>
```

The gate checks all task results, five rounds per group, the 64-row streamed medians against 50/100/201/250 million HMX operations per second within 5%, and hashes of the recorded source and fixture files. One operation multiplies a 64-by-32 activation matrix by a 32-by-32 weight matrix. It checks CSV and recorded file consistency. It does not authenticate a device or establish a new hardware measurement. Fresh runs are required for the gate. Historical `-Again` replay remains available for inspection.

### Concurrent feed experiment

Test 1 uses a 64 MiB ring of 1 MiB weight blocks, with 64 activation rows per HMX operation. It tests c (2-bit) and sbit (1-bit), in that order. Each load runs A, C3 and C6 in order, with the requested rounds inside each mode. A streams weights alone. C3 and C6 add a copy worker targeting 3 and 6 GB/s of aggregate DDR reads plus writes.

The separate verification pass checks every signed sum in all 64 source blocks against the CPU-derived reference table. The timed pass uses 2,048 blocks and records an ordered checksum from each sum shifted right by 11 bits. The PC checks the first captured block, checksum, completion and checked-element count. Ring initialization and exact verification are outside the timed HMX interval.

Rates use millions of HMX operations per second, decimal GB/s for weight reads and aggregate DDR traffic, and MHz from cycles divided by elapsed time. The report pairs median and slowest rates with their wait percentage, traffic and clock. Each mode also reports the 1-bit to 2-bit median rate ratio. The gate requires active copy rates within 5% of target, copy coverage within 90–110% of the HMX interval and full-interval DDR rates within 10% of target. Failed checks stop the report.

Run the offline fixture test and build from `yue2/phone-test`.

```powershell
./Test-FeedBusyFixture.ps1
./New-FeedTest.ps1 -Out ../../build/low-bit -PowerML ../.. -Busy -Rounds 1 -BuildOnly
```

For an authorized SM8550 run, first produce fresh five-round legacy `-Load c` and `-Load sbit` folders and pass the baseline gate above. Set `$two` and `$signed` to those folders. The busy command checks the baseline before running.

```powershell
./New-FeedTest.ps1 -Out ../../build/low-bit -PowerML ../.. -Busy -Rounds 1 -TwoBitFolder $two -SignedBitFolder $signed
```

The one-round run has a 60-second host watchdog. A timeout fails the run. After a successful one-round run, use the same output directory for the five-round run.

```powershell
./New-FeedTest.ps1 -Out ../../build/low-bit -PowerML ../.. -Busy -Rounds 5 -TwoBitFolder $two -SignedBitFolder $signed
```

The host records task and phase progress during the run. To recheck a capture offline, set `$busyFolder` to the build folder and choose the matching round count.

```powershell
./Test-FeedBusyResults.ps1 -Folder $busyFolder -ResultPath (Join-Path $busyFolder 'capture.bin') -Rounds 5
```

The offline fixture test uses synthetic data to exercise arithmetic and reject corrupted sums, counters, pacing, overlap, receipts and truncated results. It does not measure hardware speed.
