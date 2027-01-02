# What the phone's SiLU changes in Bonsai's answers

The joined block on the phone works out SiLU from a table (`GateBytes` in PSC): it cuts the number down to steps of 1/512 and takes 64 straight pieces. **Measured here: how much that changes the model's answers, against the exact SiLU and against a closer one.** On a PC with the whole model, 32-bit floating point everywhere else. Experiment; **nothing here has run on a phone.**

**The answer: in the feed forward it hardly matters, in the recurrent layers it does.** The closer SiLU can't be told from the exact one in either place.

## The whole model

Four windows of 256 tokens of English text, 127 scored in each, 508 in all, from an empty state. *Drift* is the mean Kullback-Leibler divergence of the next token's chances from the exact run's; *same choice* is how often the likeliest next token is the same one. The last column is the text's perplexity.

| Feed forward's SiLU | The recurrent layers' SiLU | Inputs of the ternary matrices | Drift | Same choice | Perplexity |
|---|---|---|---:|---:|---:|
| exact | exact | exact | 0 | 100 % | 14.496 |
| the phone's | exact | exact | 1.9e-5 | 99.8 % | 14.498 |
| closer | exact | exact | 7.1e-10 | 100 % | 14.496 |
| exact | **the phone's** | exact | **7.2e-3** | **95.3 %** | 14.690 |
| exact | the phone's without its end at 64 | exact | the same | the same | the same |
| closer | closer | exact | 1.0e-7 | 100 % | 14.496 |
| exact | exact | 8-bit codes | 2.8e-4 | 98.4 % | 14.528 |
| the phone's | exact | 8-bit codes | 2.7e-4 | 99.0 % | 14.510 |
| closer | exact | 8-bit codes | 2.4e-4 | 98.8 % | 14.510 |
| closer | closer | 8-bit codes | 3.1e-4 | 98.8 % | 14.504 |
| **the phone's** | **the phone's** | 8-bit codes | **7.6e-3** | **95.7 %** | 14.713 |

- **8-bit codes**, which the matrix unit wants, change the answers about 15 times more than the phone's SiLU in the feed forward does. With codes, the three feed forwards can't be told apart: 508 tokens are too few to rank 2.4e-4 and 2.8e-4.
- **With the phone's SiLU in the recurrent layers the drift is about 25 times what 8-bit codes cost**, and nearly one choice in 20 is another word. There are two places in each of the 48 layers: after the convolution, which makes queries, keys and values, and in the gate.
- **Why there and not in the feed forward is not known.** Two guesses fell: the numbers there are not smaller (in layer 0 they are 10 to 20 times larger than the feed forward's gate), and it is not the table's end at 64, since without that end every figure stays the same. What is left are the steps of 1/512 and the straight pieces. The steps are always cut downwards, which moves every result by about -0.0004 in layer 0, and a recurrent state could add that up. Not tested.

So: the joined MLP block can keep its table for now. **Stage 2 of the complete layer (convolution and SiLU) and stage 4 (gate) should not take it over**; PSC's `SiluTimes` has the closer one for a product, which is what the gate needs.

## The closer SiLU

`silu(g) = (g + |g| tanh(|g| / 2)) / 2`, with only the tanh rounded: Q15, from 64 parabolas over 0 to 16. g itself is never cut down to a fixed step, so small numbers come out as well as large ones. It takes three table look-ups for each half vector. In PSC it is `GateKernels.SiluTimes` in `transfer/hexagon-kernels/Folds.ps1` ([PSC 125](https://github.com/MansfieldPlumbing/PSC/pull/125)), SiLU of one row times another: 48 packets for 128 columns in QEMU against 65 for the block's own loop. QEMU counts packets, not time.

## The codes that `down_proj` gets

`Measure-Codes.ps1`, on gate and up of two real layers, two blocks of 64 rows each, 1,114,112 codes a block, against the exact SiLU:

| SiLU | Codes that change | By at most |
|---|---:|---:|
| the phone's | 21 to 26 % | 3 |
| closer | 0.04 to 0.05 % | 1 |

**It is not exact to the bit, and no SiLU in whole numbers is.** What it meets: a change in the answers that is about 400,000 times smaller than what 8-bit codes cost anyway.

## Run

```powershell
./qwen/Convert-BonsaiGguf.ps1 -Weights ../bonsai-gguf -Fetch
./experiments/bonsai-silu/Study.ps1 -Weights ../bonsai-gguf -Text text.txt -Settings '000', '100', '200', '010', '030', '220', '008', '108', '208', '228', '118'
./experiments/bonsai-silu/Measure-Codes.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values
```

About seven minutes a setting on four cloud cores. A setting's three digits: the feed forward's SiLU, the recurrent layers' (0 exact, 1 the phone's, 2 closer, 3 the phone's without its end at 64), codes (0 or 8). `Study.ps1` runs a copy of `qwen/Layers.ps1` with three hooks and stops if that file has changed around them. The text is not in the repository, so another text gives other numbers.
