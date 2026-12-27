# The generators on newer Snapdragon chips

> Dated record, December 23, 2026. The live generator has changed since: today's library is `8DA42660...`, not `05AF9872`. The current page is [AGENTS.md](../../AGENTS.md).

Run on 2026-12-23 on Qualcomm Device Cloud phones. These are Qualcomm test phones, so a retail phone could behave
differently. Neither generator was changed. Sound is compared by SHA-256 with the same passage rendered on a OnePlus 11
(SM8550). Speed is the generator alone: audio length over median DSP time.

| Chip | Hexagon | HVX contexts, VTCM | 208x generator `29E08729` | Live generator `05AF9872` |
| --- | --- | --- | --- | --- |
| OnePlus 11 (reference) | V73 | not queried here | 194x | 209x |
| 8 Gen 2, SM8550 | V73 | 4, 8 MB | identical, 192x | not run |
| 8 Gen 3, SM8650 | V75 | 4, 8 MB | identical, 195x | identical, 205x |
| 8 Elite, SM8750 | V79 | | not run | not run |
| 8 Elite Gen 5, SM8850 | V81 | 8, 8 MB | **fails** | **fails** |
| 8 Elite Gen 6 | not known | | not run | not run |

Passages: 10.9 s (`5BFA5164...`) and 44.9 s (`4992C604...`). On the 8 Gen 2 the hash was taken on the phone; the sound
file was not fetched.

## The V81 failure

Both libraries load and the unsigned session opens. `29E08729` returns `0x53500032` after 1.004 s, just past its 1 s
wait limit: thread 3 was waiting for its neighbor at stage 0. The live run reports "The ring stalled: produced 4,
consumed 0".

Likely cause, from reading the source and not proven: handing over the matrix (HMX) lock. The wrapper takes it with
`compute_resource_hmx_lock`; the job then releases and retakes it from its threads with raw QuRT traps
(`trap0(#0x1d)`). The three places in `src/jobs/Kokoro.Generator60x16Run.ps1` are `$tryLock`, `$matrixUnlock` and the
`spin_failed` exit.

- To confirm: a small V81 probe that records the return codes of the raw calls and of the API calls from a second thread.
- Fix to try: `compute_resource_hmx_lock` and `compute_resource_hmx_unlock` in those places. Threads need the resource
  context id, the call can overwrite registers, and it probably blocks, which would bypass the 1 s limit.
- A second V81 problem could be behind this one, so test V81 before a release build is final.

## Traps

- The DSP query reports HMX as 0 on chips that have it. Ignore those lines.
- Device Cloud phones keep `/data` at mode 777, which `run-as` refuses. Set 771 just before each `run-as`.
- Before testing a new generator, replace the pinned library and reference hashes.
