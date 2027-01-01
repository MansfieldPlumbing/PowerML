# One recurrent and one full attention layer of Bonsai, step by step

Reference values for the phone to be held against. **Nothing here has run on a phone.** Experiment; the weights are read from Prism's own PTQ1_0 file as `qwen/Convert-BonsaiGguf.ps1` takes it over (SHA-256 `a333d642...`).

`New-LayerReference.ps1` makes them in under a minute on four cloud cores: layer 0 (recurrent) and layer 3 (full attention), two blocks of 64 tokens in a row, so that what a layer hands to its next block is checked too. The input is the first 128 tokens of `passage.txt`; layer 3 gets what layers 0 to 2 make of them. The files go to a folder that git does not track; `reference.csv` has each one's shape, range and SHA-256.

```powershell
./qwen/Convert-BonsaiGguf.ps1 -Weights ../bonsai-gguf -Fetch
./experiments/bonsai-layer-reference/New-LayerReference.ps1 -Weights ../bonsai-gguf -Out build/bonsai-layer-reference/values
```

## Two sets

- **exact**: double precision, nothing rounded, exact SiLU, exp and sigmoid.
- **coded**: the same arithmetic, but every ternary matrix takes its inputs as the matrix unit does, as whole numbers from -127 to 127 times the row's largest over 127. For each matrix there are the codes (`.i8`), the rows' steps (`.f64`) and N (`.i32`), the folded sums. **Given these codes, a chip has to give this N to the bit.** Everything else is `.f32`.

So a stage on the phone can be checked alone: feed it the coded set's codes, compare N exactly, and hold floats against the exact set.

```powershell
./experiments/bonsai-layer-reference/Compare-Values.ps1 -Values build/bonsai-layer-reference/values -Step layer0/block0/gate.i32 -Got <the phone's file>
```

`Compare-Values.ps1` does that for one step: whole numbers have to be the same to the last one, floats within 3 % relative RMS with no number off by more than 10 % of its row's largest. It stops with the first wrong row and column, or with how far off the floats are.

## How far the exact set can be trusted

What the layer adds, against `qwen/Layers.ps1`, PowerML's own layer in 32-bit floating point, which itself matches Apple's MLX over the whole model:

| | Block 0 | Block 1 |
|---|---:|---:|
| Layer 0, recurrent | 139.1 dB | 139.1 dB |
| Layer 3, full attention | 130.7 dB | 129.7 dB |

## What 8-bit codes alone cost

The coded set against the exact one, relative RMS. This is the floor for a chip that does everything else perfectly; the tolerance for the phone is 3 %.

| Step | Layer 0 | Layer 3 |
|---|---:|---:|
| queries, keys and values; layer 3: queries, keys, values | 0.13 to 0.15 % | 0.3, 1.3 to 1.4, 1.8 to 1.9 % |
| the tables after the block | 0.13 to 0.15 % | |
| the softmax | | 1.4 to 1.7 % |
| what attention adds | 0.28 to 0.31 % | 0.34 % |
| gate and up | 2.1 to 2.2 % | 0.9 to 1.0 % |
| what the feed forward adds | 1.0 to 1.1 % | 1.3 % |
| what goes out | 0.29 to 0.32 % | 0.14 to 0.16 % |

In layer 0 most of the gate's and up's error comes in through the second norm: attention's result has one channel near 10 where the others are near 0.1, and codes of that row are spread over the whole of it.

## What the fold behind the matrix unit needs

N of these two layers takes 25 to 30 bits with its sign, `down_proj` over its full 17,408 inputs included (29), so int32 holds it. `Measure-Coefficients.ps1` looks at the step sizes of all 402 ternary matrices. The fold multiplies each sum by a whole number, the step over a power of two:

| Matrix | Count | A power for each output: largest | One for the whole matrix: largest | Of those, matrices over 16 bits |
|---|---:|---:|---:|---:|
| `gate_proj` | 64 | 4,980 | 10,408 | 0 |
| `up_proj` | 64 | 5,416 | 16,960 | 0 |
| `down_proj` | 64 | 4,908 | 28,816 | 0 |
| `in_proj_qkv` | 48 | 4,592 | 614,912 | 5 |
| `in_proj_z` | 48 | 4,700 | 156,928 | 1 |
| `out_proj` | 48 | 11,072 | 76,288 | 24 |
| `q_proj` | 16 | 9,480 | 230,400 | 3 |
| `k_proj` | 16 | 4,492 | 8,936 | 0 |
| `v_proj` | 16 | 3,620 | 19,792 | 0 |
| `o_proj` | 16 | 16,072 | 116,608 | 14 |
| `lm_head` | 1 | 4,884 | 14,992 | 0 |
| `embed_tokens` | 1 | 6,908 | 442,112 | 1 |

- **With a power for each output every step in the model fits int16.** One multiply a sum is always enough; the form with two is not needed anywhere.
- **The whole feed forward fits int16 with one power a matrix**, in all 64 layers. Then no column of gate, up or down needs a shift of its own afterwards, and the row stage can leave out two loads and two shifts for every 32 columns.

Not covered: other text, blocks other than these two, and N's range in other layers. The largest possible N is above 31 bits, so a chip should still check it.
