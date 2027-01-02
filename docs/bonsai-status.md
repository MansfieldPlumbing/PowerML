# Bonsai on the phone: where it stands

**Start here.** This is the one current page for running Ternary Bonsai 2.5 27B on the Hexagon chip of a OnePlus 11. If another file disagrees with it, this page is newer; fix whichever is wrong. Whoever changes the state updates this page in the same pull request.

Last updated January 2, 2027, about 06:40 US Eastern. The whole-model run had not started.

## The goal

The whole model on the phone's chip, from a prompt's tokens to its next word, exact enough that the next word matches a PC reference, then fast. The speed to beat is about 137 tokens a second reading a 2,048-token prompt, which is what Prism ML reports for a Galaxy S26 Ultra.

The model has 64 layers (48 recurrent, 16 with full attention). It is run **128 tokens at a time**, depth first: a block goes down the layers, and `x`, the numbers a block carries, goes from one layer to the next.

## What is true today

**The whole model has not run on the phone.** There is no tokens-a-second figure for it.

### Right on the phone

OnePlus 11, 128 tokens unless said. Records: [phone runs of January 2](results/bonsai-phone-runs-20270102/README.md).

| Part | Time | How right |
| --- | --- | --- |
| Front: token numbers to `x` | 0.24 ms | exact |
| One recurrent layer, whole | 5.79 ms | 0.38 % off the reference |
| One attention layer, whole | 5.15 ms, or 4.94 ms at the highest clock; 6.98 ms at that clock with 1,024 tokens before it | exact |
| Layers 0 to 3 in one call | 22.28 ms; 21.76 ms with one crew of threads | 0.39 % off |
| End: `x` to the likeliest words (4 rows) | 16.9 ms | exact |

The times come from separate runs of 11 calls, each on a cool phone. They are not a long run.

### The first part of the whole-model run

Eight layers in two processes passed on the phone on January 2: `x` behind layer 3 was 0.32 to 0.46 % off (the limit is 1 %) and the log ended `finished=bonsai`. It is not a run of the model: its next words and speed mean nothing. The record is in [PowerML 153](https://github.com/MansfieldPlumbing/PowerML/pull/153) (`docs/results/bonsai-phone-diagnostic-20270102`).

### Only in the simulator (QEMU)

- 40 of 64 layers in a row: 1.3 and 1.6 % off behind layer 39 (the limit is 3 %).
- 256 tokens a call through a whole attention layer.
- Stages of a recurrent layer running into each other.
- The host that runs all 64 layers: run on a PC with stand-ins for the phone's driver and chip, so it shows order and memory, not a number of the model.

### Only added up

About 350 tokens a second for all 64 layers with the ends, at the start of a prompt: the four-layer time times 16, plus the ends. **Nobody has measured this.** Attention gets slower as the text gets longer.

## The one next step

**Run all 64 layers on the phone** (part 2 of the first whole-model run). The [host's README](https://github.com/MansfieldPlumbing/PowerML/blob/feat/bonsai-host-20270102/experiments/bonsai-host/README.md) has it from cold.

Use these commits, whatever has merged since. The PowerML commit holds a one-line fix that part 1 needed (`[void]` before `[BonsaiHost]::Main`), so a folder made without it stops with `Cannot convert the "BonsaiHost" value`. Other commits can build another `layers` library, which would first have to be right by itself.

| Repository | Branch | Commit |
| --- | --- | --- |
| PowerML | `feat/bonsai-host-20270102` | `af0aac885` |
| PSC | `feat/bonsai-host-base3-20270102` | `239724d` (`PSC.ps1` SHA-256 starts `91546F4B`) |

On the PC, make the folder. It prints its own digest:

```powershell
./experiments/bonsai-host/New-BonsaiStage.ps1 -Psc <PSC.ps1> -Out <folder>
```

The three libraries must be `tokencall` `039C0F21721F…`, `layers` `AEEC9C862815…` and `endcall` `52CE3D2ECED3…`.

Then run it with the phone runner from PowerML `main`:

```powershell
./experiments/ring-stream/Invoke-RingStream.ps1 <the phone's settings> -Stage <folder> -StageSha256 <digest> -Bonsai 'Passes:3;Threads:6' -Temps
```

**Right means:** prompt 0 says **token 369 first**, about 1.6 ahead of the second, and the log ends `finished=bonsai` with no `error=`. `x` may be a few percent off by the last layer. Prompt 1 is the 2,048-token prompt: pass 0 is the cold time and pass 2 the warm one.

It needs about 9.4 GB of free memory on the phone and the checkpoint in the app's `files/bonsai`. The run is limited to 600 s and making the layers' files takes most of it; if it stops, the last line of `ring-stream-progress.txt` says where.

### After that

1. The four libraries that test overlapping stages (they decide PSC 172 and PowerML 150).
2. The `layers` library at the highest clock, starting `11400744`, beside `832221B2`.
3. PSC 174's attention layer with 1,024 tokens before it, beside `main`'s.
4. 256 tokens a call in the recurrent layers (PSC 173, unfinished).

## Open pull requests, in merge order

[PSC 171](https://github.com/MansfieldPlumbing/PSC/pull/171) and [PowerML 149](https://github.com/MansfieldPlumbing/PowerML/pull/149) (several layers in one call) are merged.

| Order | Pull request | What it is | Waits for |
| --- | --- | --- | --- |
| 1 | [PSC 168](https://github.com/MansfieldPlumbing/PSC/pull/168), then [PowerML 144](https://github.com/MansfieldPlumbing/PowerML/pull/144) | The host for all 64 layers | Merging `main` in and building the folder once |
| | [PSC 176](https://github.com/MansfieldPlumbing/PSC/pull/176), then the kept-files PowerML pull request | The layers' files stay on the phone and are read at start, not made (about 100 s of the whole-model run) | Two phone starts: the first makes and keeps them, the second reads them |
| 2 | [PSC 172](https://github.com/MansfieldPlumbing/PSC/pull/172), then [PowerML 150](https://github.com/MansfieldPlumbing/PowerML/pull/150) | Overlapping stages. It changes today's library | Its phone runs |
| 3 | [PSC 174](https://github.com/MansfieldPlumbing/PSC/pull/174) | Attention with four pairs on their way | Its phone run |
| 4 | [PSC 173](https://github.com/MansfieldPlumbing/PSC/pull/173) | 256 tokens in recurrent layers, work in progress | Order 2, and a first whole run in QEMU |

## Folders on the development PC

By name only, since this repository is public. Don't move or delete any of them without Scott.

| Folder | Why it matters |
| --- | --- |
| `PowerML-attn69-20270101` | The checkout the phone runs were made from, with the built libraries |
| `PowerML-layer-reference-20261231` | The Bonsai weights and reference values; no other copy of the weights was found beside it |
| `PowerML-bonsai-phone-diagnostic-20270102` | Where the eight-layer run was made. Its fix is in PowerML 144 and its logs in PowerML 153 |
| `PSC-vtcm256-proof-20270102` | A check that a 256-token recurrent stage fits in the chip's 8 MiB (8,155,136 bytes). A packing check only. **Not pushed** |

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
