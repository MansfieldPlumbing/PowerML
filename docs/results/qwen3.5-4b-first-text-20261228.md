# Qwen3.5-4B in PowerShell: the arithmetic checked, and the packed model's drift

December 28, 2026. `qwen/Qwen.ps1` and `qwen/Layers.ps1`, compiled by PSC 7cd216b. Text only, on a processor. No phone or graphics card has run it.

- **The arithmetic is right.** With the released 16-bit weights, all 32 layers give the original's chances for the next word: drift 7e-11, the same choice at 1,024 of 1,024 places. That is a check, not a way to run it.
- **Packed at 8 bits it writes clear text** from 4.2 GB of weights. Drift 0.0010, the same choice at 98.1% of places.
- **Handing on the rounding error made it worse**, about twice as far off at 8, 6 and 4 bits. So the default is plain rounding.

Drift is the KL divergence of the packed model's chances for the next token from the original's, in nats, the mean over all places.

## Inputs

| What | Where from | SHA-256 |
|---|---|---|
| Weights, two files, 9.3 GB | `Qwen/Qwen3.5-4B` on Hugging Face, commit `851bf6e8`, Apache 2.0 | in `Qwen.ps1`, which checks them |
| Reference code | `transformers` 5.27.1, `models/qwen3_5`, with torch 2.16.0 on a processor, 32-bit floating point, a layer at a time | |
| Text | the first 8,192 tokens of these files at `f9f541d`, one after another: `docs/Kokoro.md`, `phonemizer/corpora/english-held-out-sentences.txt`, `AGENTS.md`, `LICENSE`, `phonemizer/README.md`, `phonemizer/ZIRA-DISTILLATION.md` | `ff319d03...` as 32-bit whole numbers |
| Original's logits, the first 1,024 tokens | the reference code | `ce96cc46...` |
| Rows into and out of layer 0 | the reference code | `b5a25a09...`, `af32ba03...` |
| Rows into and out of layer 3 | the reference code, through layers 0 to 2 | `9c889e1f...`, `65f539e5...` |

The reference code is only a yardstick and is not in the repository. Its numbers aren't either: they are 1.3 GB.

## One layer of each kind, on 16-bit weights

Signal against error for the part that the layer adds, for each 1,024 rows of 8,192. The layer runs in tiles of 32 rows and carries its state from one to the next.

| Rows from | 0 | 1,024 | 2,048 | 3,072 | 4,096 | 5,120 | 6,144 | 7,168 |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Layer 0, linear attention, dB | 116.1 | 115.9 | 116.4 | 116.2 | 116.0 | 116.5 | 116.3 | 116.4 |
| Layer 3, full attention, dB | 112.2 | 111.9 | 111.6 | 110.5 | 109.5 | 108.3 | 107.3 | 106.3 |

The linear layer's state doesn't drift: the last thousand rows are as close as the first. The full layer loses 6 dB along the way. The likely cause is that the original works out its position angles in 32 bits and this does it in 64; that wasn't tested.

```powershell
. ./qwen/Qwen.ps1
Compare-QwenLayer $folder 0 in0.bin out0.bin      # and 3 in3.bin out3.bin
Measure-Qwen (Open-Qwen $folder @{ '' = 16 }) ids.bin logits.bin
```

## The whole model, packed

Every matrix at one size, plain rounding, one step size for each output. These are yardsticks for what follows, not proposals: pieces will differ.

| Bits | Error handed on | Places | Drift | Median | Worst place | Same choice |
|---:|---|---:|---:|---:|---:|---:|
| 8 | no | 1,024 | 0.0010 | 0.0007 | 0.015 | 98.1% |
| 8 | yes | 1,024 | 0.0018 | 0.0012 | 0.031 | 97.3% |
| 6 | no | 512 | 0.018 | 0.011 | 0.61 | 92.8% |
| 6 | yes | 512 | 0.032 | 0.020 | 1.05 | 90.2% |
| 4 | no | 512 | 0.37 | 0.23 | 4.5 | 74.4% |
| 4 | yes | 512 | 0.77 | 0.61 | 8.1 | 63.5% |

Why handing the error on hurts here: it helps where neighbouring inputs rise and fall together, as they do in sound or a picture. A layer's channels have no such order, so each weight only gets its neighbour's error on top of its own.

## What it writes

Always the likeliest token, 8 bits, with the error still handed on, 193 tokens over five prompts. The original, given the same text, would have chosen the same token at 189 of them. At the other four its first two choices were within 0.13 of each other.

> **Why is the sky blue? Answer in two sentences.** The sky appears blue because sunlight is composed of all colors of the rainbow, which are scattered by gas molecules in the Earth's atmosphere. Blue light has a shorter wavelength than other colors, causing it to scatter more effectively in all directions, which is what our eyes perceive when looking up.

> **What is 84 * 3 / 2? Answer with the number only.** 126

Text to tokens matches the published tokenizer on 1,920 odd texts, all of them, from `merges.txt` alone.

About 4.6 tokens a second on a shared cloud Xeon with four threads, one run, nothing tuned.

## Not done

- Bits for each piece from its own drift.
- The Hexagon form, and whether a phone can map this much at once.
- Pictures, and the layer that guesses ahead.
- Qwen3's kind of full layer is covered by settings in `Layers.ps1` (head width, how much turns, no gate) but hasn't been run.
