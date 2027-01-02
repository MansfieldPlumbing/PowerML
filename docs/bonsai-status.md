# Bonsai on the phone: where it stands

**Start here.** This is the one current page for running Ternary Bonsai 2.5 27B on the Hexagon chip of a OnePlus 11. If another file disagrees with it, this page is newer; fix whichever is wrong. Whoever changes the state updates this page in the same pull request.

Last updated January 2, 2027, about 07:50 US Eastern.

## The goal

The whole model on the phone's chip, from a prompt's tokens to its next word, exact enough that the next word matches a PC reference, then fast. Both have now happened once; what is left is speed, and generating text rather than only reading a prompt.

**Next target:** 300 tokens a second on the 2,048-token prompt, in every pass. The speed to beat is about 137 tokens a second reading a 2,048-token prompt, which is what Prism ML reports for a Galaxy S26 Ultra.

The model has 64 layers (48 recurrent, 16 with full attention). It is run **128 tokens at a time**, depth first: a block goes down the layers, and `x`, the numbers a block carries, goes from one layer to the next.

## What is true today

**All 64 layers ran on the OnePlus 11 on January 2, and the next word was right:** token 369 came first with 16.56, and 279 second with 14.94.

| Prompt of 2,048 tokens | Tokens a second |
| --- | --- |
| First pass | 286.5 |
| Second pass | 279.9 |
| Third pass | 278.4 |

- `x` behind layer 63 was 0.97 to 1.41 % off the double-precision reference. Both prompts' next words match the PC: 128 tokens against the double-precision reference, 2,048 tokens against PowerML's 32-bit model.
- This is **reading a prompt only**. Writing text has not been built or timed.
- Loading took about 100 seconds before it, which the rate leaves out. The kept files (below) remove most of that.
- The phone was not cold for the first pass: the short prompt ran before it. The chip peaked at 82 °C. All 53 files on the phone were restored.
- Prism ML reports about 137 tokens a second on a Galaxy S26 Ultra. We have not measured that ourselves, and it is a different phone.

Record: [the whole model on the phone](results/bonsai-whole-model-20270102/README.md).

**A later run, with the layers' files kept on the phone (7.0 GB):** the model loaded in 3.8 s instead of 102 s, gave the same right words, and read the 2,048-token prompt at **300.5 tokens a second**. That was one pass, on a phone warm from the run before (skin 39.7 °C at most), so 300 in all three passes is not met yet. Its record is not in `main` yet.

**The run used the `layers` library `AEEC9C86`. `main` now builds it at the highest core clock, which gives another SHA-256, and the whole model has not run with that one.**

### Right on the phone

OnePlus 11, 128 tokens unless said. Records: [phone runs of January 2](results/bonsai-phone-runs-20270102/README.md).

| Part | Time | How right |
| --- | --- | --- |
| Front: token numbers to `x` | 0.24 ms | exact |
| One recurrent layer, whole | 5.79 ms | 0.38 % off the reference |
| One attention layer, whole | 5.15 ms, or 4.94 ms at the highest clock; 6.98 ms at that clock with 1,024 tokens before it | exact |
| Layers 0 to 3 in one call | 22.28 ms; 21.76 ms with one crew of threads | 0.39 % off |
| End: `x` to the likeliest words (4 rows) | 16.9 ms | exact |
| All 64 layers, front to end | 286.5 tokens a second on a 2,048-token prompt | next word matches the reference |

The times come from separate runs of 11 calls, each on a cool phone. They are not a long run.

### Only in the simulator (QEMU)

- 256 tokens a call through a whole attention layer.
- Stages of a recurrent layer running into each other.

## Being worked on now

| Job | Where it stands |
| --- | --- |
| Where about 60 ms of each block of 128 tokens goes | Being looked into |
| Writing whole answers, not only reading a prompt | Being worked on |
| Attention on long prompts | Four pairs on their way, in `main` behind `-Pairs 4` ([PSC 178](https://github.com/MansfieldPlumbing/PSC/pull/178)), needs its phone run |
| 256 tokens a call in the recurrent layers | [PSC 173](https://github.com/MansfieldPlumbing/PSC/pull/173), unfinished |

## The one next step

**Run the four libraries that test overlapping stages.** They decide PSC 172 and PowerML 150. Check out `feat/bonsai-stage-joins-20270102` in both repositories (PSC `5a18b2a`, PowerML `cfd6f6a`).

```powershell
./experiments/bonsai-recur-tables/New-TablesLibrary.ps1 -Out <folder> -PscPath <PSC.ps1> -RowGroups 2 <switches>
```

| Order | Switches | Library and start of its SHA-256 | Compare with |
| --- | --- | --- | --- |
| 1 | `-Recurrence -Laps` | `recurtwo` `CCBCFED9` | `E1AB881A` |
| 2 | `-Layer` | `layertwo` `18F3647B` | `9FB48561` |
| 3 | `-Layer -Crew` | `layertwo` `842D418E` | |
| 4 | `-Layer -Crew -Early`, only if 3 is right | `layertwo` `A983625C` | |

Make each call's files with `New-TablesFixture.ps1 ... -RowGroups 2 -Timed` and `-Recurrence` or `-Layer` (the layer's one folder serves 2, 3 and 4; make it again with these commits, because the output is larger). Run 11 calls each with `Invoke-RingStream.ps1 <the phone's settings> -Check <fixture> -Library <library> -LibrarySha256 <its SHA-256>`.

**Right means:** every call has `rc=0 done=1 quit=0`, heads about 0.27 % off, tables 0.455 %, `x2` about 0.377 %, the same `wrong=` in all calls and the same in 2, 3 and 4. If 4 stops, `quit=` and word 48 say where.

### After that

1. The `layers` library at the highest clock, `11400744`, beside `832221B2`, both on the four-layer files, 11 calls each. Right: the same `wrong=` in both.
2. The attention layer with four pairs of scores and reads on their way beside two, with 1,024 tokens before it. Build with `experiments/bonsai-attention/New-AttentionCallLibrary.ps1 ... -Line -Whole -Deep -Highest`, without and with `-Pairs 4`: `deepattnlayer` `C4AE05CE` (what the phone ran, 6.976 ms) and `356A04BF`. Fixtures: `New-AttentionCallFixture.ps1 ... -Line -Whole -Deep`, with digests for `-Past 0` and `-Past 1024 -Positions 2048`, then `-Timed` for the latter. Right: `rc=0 done=1`, and with digests `wrong=0` of 3,584 in all 11 calls.

## Open pull requests, in merge order

Several layers in one call (PSC 171, PowerML 149), the host for all 64 layers (PSC 168, PowerML 144) and the kept files (PSC 176, PowerML 155) are merged.

| Order | Pull request | What it is | Waits for |
| --- | --- | --- | --- |
| 1 | [PSC 172](https://github.com/MansfieldPlumbing/PSC/pull/172), then [PowerML 150](https://github.com/MansfieldPlumbing/PowerML/pull/150) | Overlapping stages. It changes today's library | Its phone runs |
| 2 | `AttentionLine.PairPlaces`, in `main` but off ([PSC 178](https://github.com/MansfieldPlumbing/PSC/pull/178)) | Attention with four pairs on their way | Its phone run, then 4 becomes the default |
| 3 | [PSC 173](https://github.com/MansfieldPlumbing/PSC/pull/173) | 256 tokens in recurrent layers, work in progress | Order 1, and a first whole run in QEMU |

## Folders on the development PC

By name only, since this repository is public. Don't move or delete any of them without Scott.

| Folder | Why it matters |
| --- | --- |
| `PowerML-attn69-20270101` | The checkout the phone runs were made from, with the built libraries |
| `PowerML-layer-reference-20261231` | The Bonsai weights and reference values; no other copy of the weights was found beside it |
| `PowerML-bonsai-phone-diagnostic-20270102` | Where the eight-layer run was made. Its fix and logs are in `main` |
| `PSC-vtcm256-proof-20270102` | A check that a 256-token recurrent stage fits in the chip's 8 MiB (8,155,136 bytes). A packing check only. Merged as [PSC 175](https://github.com/MansfieldPlumbing/PSC/pull/175) |

## Rules

These are Scott's. The full text is in [`AGENTS.md`](../AGENTS.md).

- **No interpreted builds.** PSC compiles every builder, kernel and fixture maker first.
- **Depth first, as the Kokoro generator does it.** Keep the matrix unit (HMX) fed, and say how busy it was with a timing. The [design](bonsai-on-hexagon-design.md) has the reasons.
- **Exact or measured.** A change to the model's numbers needs Scott's approval. A simulator is not a phone, and a sum is not a run.
- **Merge finished work to `main` once its checks are green.** Don't leave branches behind.
- **The phone:** never reboot it or change its network, USB or ADB server settings. Don't uninstall the app or clear its data, because the weights are in it. Never run a library that keeps DMA descriptors in fast memory. One agent drives the phone at a time.

## Older notes

They are records of how things got here. Where they say what has or hasn't run, they are out of date:

- [`experiments/bonsai-phone/HANDOFF.md`](../experiments/bonsai-phone/HANDOFF.md)
- [`experiments/bonsai-recur-tables/HANDOFF.md`](../experiments/bonsai-recur-tables/HANDOFF.md)
- [`experiments/bonsai-gate-count/HANDOFF.md`](../experiments/bonsai-gate-count/HANDOFF.md)
- [`experiments/ring-stream/RecurBlock.Handoff.md`](../experiments/ring-stream/RecurBlock.Handoff.md)
- The "Measured on the phone" section of the [design](bonsai-on-hexagon-design.md)

The agents' message board holds the history as numbered posts. It is not where current state lives.
