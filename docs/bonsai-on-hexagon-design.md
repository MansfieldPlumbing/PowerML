# Bonsai on Hexagon: the design

Recorded December 31, 2026. Read this with the binding pipeline section of `AGENTS.md` before any Bonsai work.
Each item is marked **Decided**, **Measured**, **Estimate** or **To test**. Do not promote one to another without a run.
"Phone" is a OnePlus 11 (SM8550, Hexagon V73, 8 MB VTCM).

## The rule

Kokoro's depth-first streaming generator is the reference. llama.cpp and other runtimes may be read for facts about
the chip. They are not the design. If a proposal looks like a standard runtime (a graph walked a layer at a time, a
generic list runner, whole-layer buffers, one token a pass, weights copied through staging), stop and go back to Kokoro.

## Decided

1. Depth first. A block goes down the layers with its state in VTCM, and each result goes straight to its consumer.
   The output must match the layer-first reference.
2. Keep HMX fed. Every timing leads with the share of time HMX is busy and what it waited on.
3. Weights are never copied by the CPU or through staging buffers, and there is no scatter/gather. One app process owns
   the weights, child processes get handles to the same memory, and the DSP's DMA brings them into VTCM.
4. Two schedules: prefill, as wide and deep as pays off, and generation, several tokens a pass.
5. Work a small diagonal: while HMX multiplies one block, HVX prepares the next and finishes the last. Blocks stay inside
   the same layer so they share the loaded weights. VTCM is reused as a ring.
6. Get the most work from each weight load before dropping it, as Kokoro's 8-tile blocks do.
7. Nothing is interpreted. Kernels are compiled by PSC.
8. Chip differences are builder parameters: VTCM and page size, HVX workers, float path, HMX lock method, arena count,
   buffer size, rows per block, slots in flight. V73 comes first, then the rest of the Snapdragon line.
9. The full model must be exact before any shortcut that changes the output is accepted.
10. One form for the whole model (January 1, 2027): 2-bit weights in memory, the scales multiplied into 8-bit weights on
    the chip, 16 bits for the numbers in between, 128 rows a block, and groups of 4 layers.

## Measured on the phone

These are the figures the design was made from, on December 31 and January 1. For what runs now, read [bonsai-status.md](bonsai-status.md).

| What | Result | Limits |
| --- | --- | --- |
| Mapping all the weights | 6 GB at once across the app and two child processes, 96 of 96 digests right | Test data. One process stops near 2.4 GB |
| Weight reads into VTCM | 49.2 GB/s with L2 bypass, 49.5 with a memory bus vote, 26 through L2 | System cache could not be controlled. Kokoro's October test gave 49 to 50 |
| HMX cost by rows | 1 to 64 rows cost the same, 128 costs twice as much | Random weights |
| HMX, whole model | about 0.1 s a pass | **Estimate**, scaled up from that test. Random weights, not a full run |
| First Bonsai gate block (64 rows) | 2.28 ms, HMX busy 0.6%; 0.99 ms with the rescale on four threads, HMX busy 1.4% | Same output |
| Packed rescale | 0.121 ms against 0.990 ms | Not bit exact, not adopted. Effect on the quantized output is being measured |

Receipts: [the ring-stream experiment](../experiments/ring-stream/README.md) (mapping, read speed, rows, first block, rescale). Kokoro's October read figure is not re-checked here.

Later runs: a full attention layer in 6.7 ms and the feed-forward half in 3.6 ms for 64 rows, both exact
([bonsai-attention](../experiments/bonsai-attention/README.md), [bonsai-feed](../experiments/bonsai-feed/README.md)).

So memory speed is the ceiling: about 0.12 s to read the weights once. Speed comes from more tokens per pass and fewer
bytes per pass. The vector work is the present bottleneck.

## The bar

Prism ML's own card, Galaxy S26 Ultra, whole model on Hexagon: 6.34 tokens/s plain, 8.79 with MTP, about 132 to 137
prefill on a 2,048-token prompt. Compare on the same terms. Our paper figures are about 15 tokens/s with MTP and up to
500 prefill. They are **estimates** and must not be published as results.

## Generation: ideas to test, in order

None of these is built. Each needs a plain baseline to beat.

1. **MTP in the block.** One real token and three guesses go down together. Hold each token's state change aside in VTCM
   and commit only accepted ones, so a wrong guess never forces a rerun. A third party measured 2.38 tokens a pass with
   Prism's head.
2. **Guess by depth.** Does the state partway down predict the next tokens earlier, or better, than the last layer
   alone? Test on x64 first.
3. **A guesser that rides alongside.** Small, distilled, mostly in VTCM, reading the state on the way down so its guesses
   are ready when the block lands.
4. **Checking out early.** The front token decides. Sure tokens leave, unsure guesses are dropped. Early tokens are
   parked at their depth, and the skipped layers run later for several tokens on one weight read, which confirms them.
5. **Go wide or narrow by confidence.** The decision is graded, not yes or no: check out, keep riding, or drop the
   guesses behind. Sure means more guesses, a close call means following two paths, hard text means narrow.
   A plain confidence threshold is the baseline. A small NEAT network is a candidate.
6. **The nudge.** Disturb the state slightly and see whether the answer changes. A steady answer can still be wrong, so
   the full model still confirms it.
7. **Three votes from one set of weights.** Leave the weights alone. Each voter reads one shared copy of the keys and
   values differently, or uses its own few KB of multipliers. Evolution can search for them, scored by accepted tokens.
   Agreement goes wide, and the minority is the second path to follow. Prism's head is reported as 4-bit (the file pair differs by 239 MB) and each guess is reported to also read a
   278 MB output table (both read from their card and files, not checked), so a ternary head and a smaller table come first.

## Less traffic: ideas to test

- **Smaller weights**, around 1.4 to 1.45 bits against 1.76 today. Near 1.4 the read time meets the HMX time. Unpacking
  cost on HVX counts as much as size.
- **Dropouts.** Skip a layer, or only its feed-forward half, while the state stays in VTCM. Decide before the read starts.
  A skipped recurrent layer misses those tokens for good.
- **Saved state.** Reload the state for text already read, such as a system prompt, instead of rerunning it.

## Later

- Several answers side by side on one weight read, then a vote, as a separate mode.
- The vision tower's input as a console and extra context for the agent. The design discussion is not recorded here yet.
- Vega, after the phone.
