# The live generator's own timing record (SM8550, 2027-01-01)

OnePlus 11, the generator alone on the 35.325 s fixture, input fed to the ring, nothing played. Taken to compare its matrix unit and waits with Bonsai's layers by the same kind of figures. Raw figures; no share of matrix-busy time is derived here.

## Without the record

The 200x library (SHA-256 `8DA42660…`), 15 runs: PCM `04AD5714…` in all, median 3,195,342 DSP ticks at 19.2 MHz = 166.4 ms = 212x (214.5x on 2026-12-24).

Ticks, runs 0 to 14: 3728761 3142749 3111075 3714620 3194471 3132913 3100952 3149254 3161200 3195342 3219123 3261900 3290169 3327551 3302341

## With the record

The same source with `-ProfileTiming` (commit acb3462 applied to the study's source; `-SkipStateCheck`; library SHA-256 starts `91451325`), 5 runs: PCM `04AD5714…` in all, ticks 3902146 3241460 3108938 3797170 3262539, median 169.9 ms (2 % over). Clock readings only, no performance counters. The tables below are the last run's record.

### By mark

Time since a thread's previous mark, added up under the mark's name. Several threads add to one name, so a name's total is not wall time, and the totals do not add up to the call. Which thread marks what, and what each mark brackets around the matrix thread, was not checked.

| Mark | ms | Marks |
| --- | --- | --- |
| Setup | 0.00 | 1 |
| Dma | 62.33 | 6883 |
| AdaInSnake | 0.44 | 20 |
| HmxConv | 38.75 | 5100 |
| Combine | 8.41 | 5098 |
| Mean | 0.01 | 2 |
| Sync | 0.48 | 4009 |
| TileFix | 0.60 | 153 |
| Decoder | 0.47 | 1970 |
| Tail | 0.05 | 4 |
| Boundary | 0.08 | 46 |
| Lockstep | 88.63 | 24 |
| Stage.Setup | 0.03 | 2 |
| Stage.Source | 51.02 | 660 |
| Stage.Front256 | 33.75 | 10462 |
| Stage.Noise256 | 11.12 | 1259 |
| Stage.Res256_0 | 6.19 | 1449 |
| Stage.Front128 | 27.59 | 8357 |
| Stage.Noise128 | 25.16 | 6779 |
| Stage.Res128_0 | 10.16 | 18 |
| Stage.Tail | 5.50 | 247 |
| Stage.Main128 | 32.71 | 48 |

### By thread in the lockstep sections (ms)

Sections 0, 1 and 2 are the three lockstep runs (the study's `rows.py` reads them as Conv 128, Noise 128 and Noise 256).

| Section | Thread | Wait for the matrix | Holding the matrix | Wait for the neighbour | Fill | Combine | Mean and out | Input |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 0 | 0 | 1.82 | 1.73 | 1.45 | 35.25 | 8.62 | 1.93 | 0.81 |
| 0 | 1 | 1.90 | 1.43 | 1.47 | 36.89 | 8.97 | 2.20 | 1.05 |
| 0 | 2 | 2.00 | 1.72 | 1.45 | 36.86 | 9.01 | 2.06 | 0.86 |
| 0 | 3 | 1.83 | 1.64 | 1.49 | 36.62 | 9.02 | 2.26 | 1.01 |
| 1 | 0 | 0.01 | 0.03 | 1.74 | 12.60 | 3.09 | 0.68 | 0.73 |
| 1 | 1 | 0.02 | 0.02 | 1.75 | 13.29 | 3.33 | 0.82 | 1.02 |
| 1 | 2 | 0.01 | 0.02 | 1.80 | 13.54 | 3.33 | 0.72 | 0.79 |
| 1 | 3 | 0.02 | 0.02 | 1.80 | 13.30 | 3.31 | 0.80 | 1.02 |
| 2 | 0 | 1.04 | 2.05 | 0.10 | 4.40 | 1.13 | 0.22 | 0.19 |
| 2 | 1 | 1.10 | 2.03 | 0.15 | 4.48 | 1.05 | 0.17 | 0.19 |
| 2 | 2 | 1.02 | 2.02 | 0.18 | 4.61 | 1.03 | 0.18 | 0.19 |
| 2 | 3 | 1.09 | 2.02 | 0.20 | 4.56 | 1.00 | 0.17 | 0.18 |
