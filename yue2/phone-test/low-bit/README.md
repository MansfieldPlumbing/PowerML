# Weights of 2 bits, straight into Hexagon's matrix unit

HMX on a Hexagon V73 (Snapdragon 8 Gen 2) can read 2-bit weights itself, with no unpacking on HVX. One of its two 2-bit loads holds -2, -1, 0 and 1, so ternary weights fit.

LLVM lists the loads `weight.c`, `weight.sc` and `weight.sm` with their instruction words, but not what they do. This test runs each on a phone with constant bytes and no model, and reads the sums back whole.

Measured on one OnePlus 11 (SM8550), December 26, 2026, one run for each part:

| Load | Weight codes | Bytes for 32 x 32 weights | Cycles a multiply, median (slowest) |
|---|---|---|---|
| `weight.b` | 8 bits: -128 to 127 | 1,024 | 7.15 (7.15) |
| `weight.n` | 4 bits: -8 to 7 | 512 | 6.44 (6.74) |
| `weight.c` | 2 bits: 00 is 0, 01 is 1, 10 is -2, 11 is -1 | 256 | 6.40 (6.44) |
| `weight.sc` | 2 bits: 00 is 2, 01 is 1, 10 is -2, 11 is -1 | 256 | 6.40 (6.40) |
| `weight.sm` | 8 bits: 00 to 7F are 0 to 127, 80 to FF are -1 to -128 (14 values tried) | 1,024 | 7.16 (7.16) |

A multiply is 64 rows of 32 unsigned bytes times 32 x 32 weights. The times are of 15 rounds of 1,000 multiplies with the weights already in fast memory (VTCM), over and over the same weights. `weight.b` and `weight.n` ran beside each of the others: 45 rounds.

So 2 bits hardly multiply faster than 4. What they save is reading: half of 4 bits, a quarter of 8.

**The order of the codes** in `weight.c` and `weight.sc`, lowest bits first: 16 codes for output 0, then 16 for output 1, up to output 31, all for inputs 1 to 16; the second 128 bytes hold the same for inputs 17 to 32. Within the 16, the inputs come as 1 5 9 13, 2 6 10 14, 3 7 11 15, 4 8 12 16. That was read from 28 of the 1,024 places; the rest is the pattern they show.

What this does not show: other chips, a second phone, a model, or what 2-bit weights do to a model's quality. `weight.sm` was tried with 14 of its 256 values.

## Files

- `results.txt`: every sum, as the script prints it
- `receipts/`: what the phone runner wrote for each run, with the SHA-256 of the library and of what came back
- `../New-LowBitProbe.ps1`: builds the library, runs it and prints the table

## Run it again

It needs PowerShell 7.4 or later, PSC's main beside this checkout, the phone app installed and an SM8550 phone on USB. In `yue2/phone-test`:

```powershell
./New-LowBitProbe.ps1 -Out ../../build/low-bit -PowerML ../.. -Load c -Test Values
./New-LowBitProbe.ps1 -Out ../../build/low-bit -PowerML ../.. -Load c -Test Order -Base 0 -Other 1
./New-LowBitProbe.ps1 -Out ../../build/low-bit -PowerML ../.. -Load c -Test Time
```

`-Load` is `n`, `c`, `sc` or `sm`; give `-End 384` with `n` and `-End 896` with `sm` for `Order` and `Time`. `-BuildOnly` needs no phone. The runs here used PSC 967da68.
