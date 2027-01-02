# Bonsai kernels on the phone, January 1, 2027

The raw records of the runs, as the phone wrote them, and what each was. OnePlus 11 (SM8550, Hexagon V73, 8 MiB of fast memory). Every file has 11 calls with the same input.

**What "right" means here:** on every call the function returned (`rc=0`), every thread finished (`done=1`), and no output word differed from what the PC computed for the same input (`wrong=0`, out of the `of=` on the line). All 198 calls below were right.

**What this is not:** one layer's part, not the model; no tokens a second; and no run of Prism's kernel. Nothing here is a comparison with Prism.

## Times

Median of 11 calls; the phone's timer counts 19,200 a millisecond. "Timed" runs compare the output without first digesting every tile, and are the ones to quote.

| Run | Raw files | PowerML | PSC | Library SHA-256 starts | 64 rows | 128 rows |
|---|---|---|---|---|---|---|
| Attention layer 0, whole | `attention-call*` | `8f7fa109` | `09b326b9` | `51D18268` | 5.90 ms | not run |
| The same, with two more timer words | `attention-edge*` | `43a298ca` | `09b326b9` | `3CF1F20C` | 5.90 ms | not run |
| Feed-forward half of layer 3, the order of that morning | `feed-order*` | `f2daa83a` | `4e0d446` | `108D4C90`, `C76BE094` | 3.61 ms | 6.15 ms |
| The same half, column first | `column-first*` | `9788f133` | `2a4f7af1` | `4071BF80`, `4D0CA98E` | 4.14 ms | 7.33 ms |
| The same half as one line, scales inside 8-bit weights | `line-*` without `feeder` | `d1e8f7fa` | `7c00d7a3` | `B17344E5`, `D1B15972` | 3.85 ms | 5.75 ms |
| The line with a sixth thread that asks for the copies | `line-feeder*` | `c6f0f833` | `7c00d7a3` | `A1987C8F`, `B4E752C8` | 3.03 ms | 4.85 ms |

Weights: `bonsai-2.5-27b-ptq1_0-from-gguf.safetensors`, SHA-256 `A333D642...98029568`, made from Prism's `Ternary-Bonsai-2.5-27B-PTQ1_0.gguf` by `qwen/Convert-BonsaiGguf.ps1`. Feed-forward input SHA-256: 64 rows `F79449D0` (`A988913C` timed), 128 rows `6969E8AE` (`7F827D6B` timed).

## The lines in a raw file

`<library> <call> rc done wrong of call` then `ticks <call>` and the timer words, in the phone's ticks. The attention runs' words are: first copies, weights, free place, codes, multiplying, end, unused, between, before, after, and in the edge runs the waits for codes behind and before `o_proj`. The feed-forward words are the first ten, then `hands` with each of the four vector hands' ticks of making and of finishing. In the feeder build "multiplying" reads 0 and "between" holds everything that is not a wait.

## Not recorded

The records do not hold the phone's clock limits, temperatures or charging state. The runner refused to start above thermal status 0 or 41 C battery, and printed the state to the PC's console, which was not kept. The column-first runs and the order beside them ran back to back; other rows are hours or minutes apart, so differences of a few percent between rows are not established.

The commands, from the PowerML tree at the row's commit:

```powershell
./experiments/bonsai-feed/New-FeedFixture.ps1 -Weights <weights> -Values <layer reference> -Psc <PSC.ps1> -Layer 3 -RowGroups <1|2> [-Timed] [-Line]
./experiments/bonsai-column-first/New-ColumnFixture.ps1 ... (column first)
./experiments/ring-stream/Invoke-RingStream.ps1 <phone arguments> -Psc <PSC.ps1> -Check build/<folder>
```

The run copied `RingStream.Check.Host.ps1`'s timer words into the record by a line added for the run and removed after it.
