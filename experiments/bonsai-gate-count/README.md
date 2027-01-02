# Does the gate have to be stored? A count

A recurrent layer of Bonsai 2.5 27B makes a gate for every number that its recurrence reads. Today a hand finishes the gate, stores it, and multiplies it in later. This folder counts what happens if it is multiplied in as it is made, and what
shorter queues cost. **It is a simulation. No form but today's has run on a phone.**

[GateLine.ps1](GateLine.ps1) has the matrix unit, the copies and four hands as events, in the order in which `Tables.Program.ps1` and `Recurrence.Steps.ps1` of `experiments/bonsai-recur-tables` hand out work. [results.txt](results.txt) has every form; a form's time is the middle one of 25 runs whose single times wander by a quarter.

## Does it match the phone?

| OnePlus 11, microseconds a call | Phone | Count |
|---|---:|---:|
| Matrices alone, 64 rows | 944 | 938 |
| Matrices alone, 128 rows | 1,348 | 1,341 |
| With the recurrence, 64 rows | 1,850 | 1,847 |
| With the recurrence, 128 rows | 3,005 | 3,102 |

Where the times come from:

- **Measured on the phone** (`docs/results/bonsai-phone-runs-20270102`, requests 257, 405 and 411): a tile made, finished and multiplied, the first copies, what stands before and behind.
- **Fitted to the two calls without the recurrence:** 92 us for 16 rows of codes, 0.23 us between two pieces of work. So those two rows are no test of the count.
- **Fitted to the 64-row call with the recurrence:** 60 us for a value head and 64 rows before the unit's job, and 0.95 us around each job of the unit. The 128-row call is the one real test: 3 % off.
- **Counted packets times 2.6 ns,** what this program's whole-number kernels take on the phone: the other steps of a head.
- **Guesses:** 1,900 packets for four gate tiles with the reads multiplied in (not run yet), 7 ns a product of the unit, 26 GB/s for the tables' copies.

## Results, microseconds a call

| Form | 64 rows | 128 rows |
|---|---:|---:|
| Today: gate stored, one hand takes a whole head | 1,847 | 3,102 |
| Gate through, one hand takes a whole head | 2,396 | 4,539 |
| Gate stored, the three value heads apart | 1,772 | 2,955 |
| **Gate through, the three value heads apart** | **1,725** | **2,901** |

1. **As the program stands, no.** The gates' sums wait for the reads and hold their places in the ring of 32, so the next head's gates can't be multiplied.
2. **With a head split, yes.** One piece of work for the keys, then one for each value head, which any hand may take. The reads are then there before the gates' sums. Most of the gain is the split's, 4 to 5 %. The gate adds 2 to 3 %, and 12 of every 32 tiles of a
   finished block are no longer stored: 393,216 bytes for 64 rows and 786,432 for 128, with four blocks of int32.
3. **Four unpacked tiles in place of eight:** under 1 % in every form.
4. **Two blocks in place of four:** 30 to 40 % slower with a whole head a hand, about 1 % with the split.
5. **The 60 us are the larger thing.** By its packets that piece would take 14, and the 64-row call would come to about 1,240 us. The cause isn't measured. A guess is its roughly 1,470 single loads from fast memory, 1,024 of them in `Solve`.

## Run it

```powershell
./experiments/bonsai-gate-count/Measure-GateLine.ps1 -Psc ../PSC/PSC.ps1 -FacultyDirectory <folder with PSC's built faculties>
```

PSC compiles it first, by `New-TypedAssembly.ps1` (PSC pull request 149). `experiments/ring-stream/Use-BuiltFaculties.ps1` builds the faculties.
