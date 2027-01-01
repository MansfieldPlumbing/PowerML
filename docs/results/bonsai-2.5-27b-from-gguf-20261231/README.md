# Ternary Bonsai 2.5 27B: the weights straight from Prism's GGUF

December 31, 2026. `qwen/Convert-BonsaiGguf.ps1`, with PSC f289ae5. Run on a computer's processor (four cloud cores). No phone or graphics card was used.

**The weights are Prism's own released PTQ1_0 weights. Nothing was quantized again.** Prism released the model in two forms: an MLX file with 2 bits a weight, and a PTQ1_0 GGUF. The file that we run was made from the first. This one is made from the second, by copying its bytes, and the two agree.

| Against the file from the MLX release | Tensors | Bytes |
|---|---:|---:|
| Ternary matrices, with their scales: the same bytes | 402 of 402 | 5,877,760,000 |
| Other numbers (F32): the same bytes | 401 of 401 | 104,944,640 |
| Hadamard signs: the same bytes | 3 of 3 | 28,672 |
| The state's fade, `A` against `A_log`: the same to 1 unit in the last place | 48 of 48 | 9,216 |

[tensors.csv](tensors.csv) has every tensor's SHA-256.

## What is not a plain copy

- **The order of the value heads.** The GGUF groups the 48 value heads of each linear layer by key head (`prism.hadamard.gdn_v_grouped`). Here their rows are back in the released model's order, in `in_proj_qkv`, `in_proj_z`, `conv1d`, `in_proj_a`, `in_proj_b`, `A` and `dt_bias`. Rows moved; no byte inside a row changed.
- **The signs** are among the GGUF's entries, not its tensors. Here they are tensors of 1 and -1.
- **Names and directions** are the released model's. The new file holds only the language part, as the GGUF does. The tokenizer and the chat template stay behind.

`A` was not converted: the GGUF holds -exp(`A_log`), and so does the new file, under the name `A`. `Qwen.ps1` takes either. The unit in the last place comes from working out exp(`A_log`) to compare them.

## Files

| What | Bytes | SHA-256 |
|---|---:|---|
| `Ternary-Bonsai-2.5-27B-PTQ1_0.gguf`, `prism-ml/Ternary-Bonsai-2.5-27B-GGUF` on Hugging Face, commit `28a7093c` | 5,993,834,848 | `929560ec9d37cf3cadd4b00cc87b51c570082a628dd830b4692dc0b2ed18dbbe` |
| Made from it: `bonsai-2.5-27b-ptq1_0-from-gguf.safetensors`, 854 tensors | 5,982,857,216 | `a333d642a1eba08abf2fb3a611455d5b3665d8e9c642aafac4d83a0798029568` |
| Compared with: `bonsai-2.5-27b-ptq1_0.safetensors`, made again from the MLX release for this | 5,982,857,216 | `70ec54ff54d48341cfca211963d5ad0c1578e5ebca9a7b8c078ccfa92ccaaa32`, as recorded before |

The converter checks the GGUF's hash first. Before the new file gets its name, all 5,982,742,528 bytes of its tensors are read back and compared with the GGUF: none differed.

## It runs

"Why is the sky blue?", thinking off, always the likeliest token: the first 24 tokens from the two files are the same. The scores behind them are not the same to the last bit, which the unit in `A` explains.

## Again

```powershell
./qwen/Convert-BonsaiGguf.ps1 -Weights ../bonsai-gguf -Fetch
./qwen/Convert-BonsaiGguf.ps1 -Weights ../bonsai-gguf -Against ../bonsai-27b/bonsai-2.5-27b-ptq1_0.safetensors -Table tensors.csv
./qwen/Qwen.ps1 -Weights ../bonsai-gguf -Prompt 'Why is the sky blue?'
```

## What this does not show

It shows that our weights are Prism's. It says nothing about how good Prism's own quantization of the original model is, and nothing about speed.
