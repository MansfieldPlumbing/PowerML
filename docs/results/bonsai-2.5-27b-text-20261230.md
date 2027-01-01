# Ternary Bonsai 2.5 27B in PowerShell: the conversion and the arithmetic checked

December 30, 2026. `qwen/Qwen.ps1` and `qwen/Layers.ps1`, compiled by PSC 5ea5576. Text only, on a computer's processor (four cloud cores). No phone or graphics card has run it.

- **The SafeTensors file holds the released weights.** Rebuilding every number from it gave 27,315,838,464 numbers, none different from the released MLX file.
- **The whole model gives the reference's numbers.** Over 404 tokens the drift from Apple's MLX is 2.5e-6, and the likeliest next token is the same at 402. At the other two, both programs have the same two tokens within 0.003 of each other.
- **It writes text at about 2 tokens a second** on those four cores, from 7.1 GB of weights in memory and about 8.3 GB in all.

Drift is the KL divergence of this program's chances for the next token from the reference's, in nats, the mean over all places.

## Inputs

| What | Where from | SHA-256 |
|---|---|---|
| Weights, 8.6 GB | `prism-ml/Ternary-Bonsai-2.5-27B-mlx-2bit` on Hugging Face, commit `aa432fd0` | `b7b1cbfa...`, which `Qwen.ps1` checks |
| Made from them: `bonsai-2.5-27b-ptq1_0.safetensors`, 5,982,857,216 bytes, 854 tensors | `Convert-Bonsai` | `70ec54ff...`, which `Qwen.ps1` checks |
| Prism's own PTQ1_0 file, for comparison only | `prism-ml/Ternary-Bonsai-2.5-27B-GGUF`, commit `28a7093c` | `929560ec...` |
| Reference code | MLX 0.33.0 and mlx-lm 0.31.3 (`models/qwen3_5`), 32-bit floating point, a layer at a time, on the released MLX file | |

The vision tower's 333 tensors stay behind. The reference code is only a yardstick and is not in the repository.

## The conversion

PTQ1_0 puts 128 weights and their one step size into 28 bytes. Against Prism's own file in that packing:

- Every ternary matrix has the same bytes, apart from the order of the rows in the linear layers' joined inputs, which llama.cpp groups by key head.
- The Hadamard signs are equal, one set for each width.
- `A_log` differs by at most 2 units in the last place, because Prism's file stores its exponential instead.

The next day the weights were also taken [straight from Prism's file](bonsai-2.5-27b-from-gguf-20261231/README.md). That check found that the rows of `in_proj_z`, `conv1d` and the small per-head tensors are grouped there too, not only those of the joined inputs.

```powershell
./qwen/Qwen.ps1 -Weights ../bonsai-27b -Model bonsai-2.5-27b -Fetch -Prompt 'Why is the sky blue?'
```

## The whole model against the reference

The question "Should I jog to the car wash?" in the model's own chat template with thinking off, 20 tokens, then the 384 tokens that this program wrote, always the likeliest. The reference read the same 404.

| | |
|---|---:|
| Places | 404 |
| Drift, mean | 2.5e-6 |
| Drift, median | 5.8e-7 |
| Drift, worst place | 3.9e-5 |
| Same likeliest token | 402 |

The two places where the likeliest token differs:

| Token of the answer | After | This program | MLX |
|---:|---|---|---|
| 119 | "You're" | " not" 0.1718, " trying" 0.1696 | " trying" 0.1708, " not" 0.1707 |
| 283 | "**Driving** if" | " it" 0.3108, " you" 0.3103 | " you" 0.3115, " it" 0.3098 |

So the two programs, each left to write alone, would part at token 119, on a tie. Part of the remaining drift likely comes from the small number added in the norm of keys and queries; that wasn't tested alone.

## Writing the way the model's makers say

The model's chat template puts a system message about reasoning effort before a question when it is to think. The tokens that `Qwen.ps1` makes equal the template's with thinking on (60 tokens for that question) and off (20).

`-Seed` draws tokens with the settings on Prism's model card: temperature 1.0, top-k 20, top-p 0.95 when thinking, and 0.7, 20, 0.80 with a presence penalty of 1.5 when not. Heat comes before top-k and top-p, as in most programs other than llama.cpp. On made-up scores, 20,000 draws came within 0.0031 of the chances they should have.

### The same question with drawn tokens

| Settings | Seed | Tokens | What it says |
|---|---:|---:|---|
| Thinking off, 0.7 / 20 / 0.80 / 1.5 | 1 | 312 | A list of when to jog and when not |
| Thinking off | 2 | 304 | No, because car washes are far and you would arrive sweaty |
| Thinking off | 3 | 303 | A list of when to jog and when not |
| Thinking on, 1.0 / 20 / 0.95 / 0 | 1 | 3,500, stopped there | Still thinking. It says early that the car has to be there, and drafts "can you jog the car there?" |

None of the finished answers says that the car has to come along.

## The 4B model still gives the same numbers

The same prompt through Qwen3.5-4B gave the same logits, state and text to the last bit before and after the layers took on the 27B sizes.
