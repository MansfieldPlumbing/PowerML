# What stands around Bonsai's 64 layers

Before the first layer: a token's row out of the embedding. After the last: the final norm, the output table, a penalty on what was written before, and the likeliest next tokens. The kernels are PSC's
(`transfer/hexagon-kernels/Ends.ps1`, `Heads.ps1`, `OneRow.ps1`); everything between `x` and the next word is also one program, `EndCall.Program.ps1` in `transfer/hexagon-kernels/bonsai`, which PSC compiles. The file of the same name here is the script that it came from; only ../bonsai-weight-pack still reads it.

**On the phone, January 2, 2027.** One OnePlus 11 (SM8550), 11 calls each, every byte as in the simulator ([record](../../docs/results/bonsai-phone-runs-20270102/README.md)):

| Part | Library | One call | One bite |
| --- | --- | ---: | ---: |
| the front, 128 tokens | `tokencall` 039C0F21 | 0.237 ms | |
| the end, 4 rows, pause 8 | `endcall` CC3E0E3C | 25.468 ms | 3.28 µs |
| the end, 4 rows, pause 255 | `endcall` 52CE3D2E | 16.846 ms | 2.17 µs |

A bite is 32 words of the table by 5,120 inputs; there are 7,760. With pause 255 the matrix unit works 9.8 of the 16.8 ms, and about 3.2 are spent waiting for weights. A quicker multiplying loop, without a stop between tiles, was exact and took 19.4 ms: the unit gained 3.3 ms and waited 5.8 ms longer for weights. So it isn't here.

The first front made every number right and then its process died: a hand kept an address in `r1` across the trap that gives its vector unit back. The simulator fills `r0` to `r15` with useless values at that trap now.

QEMU has no matrix unit, no fast memory and no DMA; the attention layer's stand-ins do their part ([bonsai-attention](../bonsai-attention/README.md)). The results below are from there.

## Run it

```powershell
./experiments/bonsai-layer-reference/New-LayerReference.ps1 -Weights ../bonsai-gguf -Out build/bonsai-layer-reference/values
./experiments/bonsai-ends/Test-EndCall.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1
./experiments/bonsai-ends/Test-Ends.ps1 -Weights ../bonsai-gguf -Psc ../PSC/PSC.ps1 -Case tokens, words
./experiments/bonsai-ends/Test-TokenCall.ps1 -Weights ../bonsai-gguf -Psc ../PSC/PSC.ps1
```

The first time the whole model reads 64 tokens on the PC, a few minutes; after that each of the four cases takes about a minute.

## Results, 2027-01-01

64 tokens of the layer reference's passage, and what PowerML's own model gives for them after layer 63. The limits were set before the first run.

| Step | Limit | Result |
| --- | --- | --- |
| a token's row, 64 rows of 5,120 in parts of 2^-20 | exact, rounded once | 0 of 327,680 numbers wrong |
| all 248,320 rows fit the packing | steps to 8,191, shifts 1 to 30 | largest step 6,908, shifts 9 to 17 |
| the final norm's codes, 64 rows | within 1 of exact arithmetic | 301 of 327,680 differ, by 1 |
| logits, 64 rows | 3 % relative RMS, 10 % of a row's largest | 0.357 %, 0.73 % |
| the likeliest word | the same where the first is more than 0.25 ahead | the same in 64 of 64 rows |
| in one call, four rows: all 993,280 sums | exact for its codes | exact |
| in one call: the 20 likeliest of each row, in order, with the penalty | exact for its sums | exact |

A sum takes at most 29 bits here; 31 are safe for the list.

**Compiled, January 2, 2027.** In QEMU the compiled program writes the committed bytes again for one row, four rows and the made-up weights, also with late copies and with one thread that sleeps, in 15 to 30 s a case. The 20 logits of each of four rows are within 0.11 % of the row's largest of exact ones, and the likeliest word is the same in all four.

## The beginning in one call

`TokenCall.Program.ps1` in PSC's `transfer/hexagon-kernels/bonsai`, compiled: up to 128 tokens go in, and their rows come out as the first layer's `x`, 2,621,440 bytes. Four vector threads take the rows by turns, each in 20 KB of fast memory; there is no matrix unit in it and no DMA. The table is the chip's packing of all 248,320 rows, 286 MB. In QEMU every byte is the exact one for 128 tokens and for 3, and a number that is no token ends the call with 2 before anything outside of the table is read. The library is 12,532 bytes, SHA-256 `91DFA004…AA04CE5B` with the PSC.ps1 of hash `91546F4B…`.

## The end in one call

- **The table goes by once.** 7,760 tiles of 32 tokens by 5,120 inputs, each with its steps in one copy of 43,648 bytes, 338.7 MB in all. It is only needed when a block holds the last token.
- **Depth first to the word.** Each of the four hands owns a quarter of the tokens, and the tiles come by turns. As soon as 1,024 sums are there, they go against the hand's list of the likeliest, and their room is
  used again. At the end one hand joins the four lists. So 2,378,240 bytes of fast memory are enough, and nothing of the sums goes back to memory.
- **One power of two for the whole table.** Its largest step is then 14,992, so no token's sums need a shift of their own.
- One to four rows cost the matrix unit and the fold the same; each further row adds its own list. That is room for guessed tokens later. Drawing a token by temperature and top-p is not in it.
- **A wait that could last for ever, found in QEMU on a busy computer.** With as many DMA descriptors as places in fast memory, a descriptor can be filled in again while the copying thread, having said that it is done, has
  not yet read which one comes next. There are 16 descriptors for 8 places now. Whether the chip's DMA reads the next one early enough is not known here.
- **A copy taken as done that had not been asked for, found by reading the program again.** A descriptor serves every 16th tile and says "done" until it is filled in again. When a hand fell eight tiles behind, the first
  thread could look at the next tile's descriptor before it was asked for, and multiply the weights of eight tiles ago. Now a place has to be free first, then the copy is asked for, then looked at. The test lets one hand
  sleep; the older order fails it.

| Read in a call | Bytes |
| --- | --- |
| 2-bit weights | 317,849,600 |
| steps and seeds | 20,858,880 |
| `x` of four rows, a bit for each token written before, small tables | 125,440 |

From measured speeds of its parts, 0.66 us a tile and 49.4 GB/s, the multiply would take 5.1 ms and the reading 6.9 ms: an estimate, and the reading is the longer one.

## On the phone

```powershell
./experiments/bonsai-ends/New-EndCallFixture.ps1 -Weights <weights folder> -Values <layer reference's values> -Psc <PSC.ps1> -Rows 1
./experiments/ring-stream/Invoke-RingStream.ps1 <phone arguments> -Psc <PSC.ps1> -Check build/bonsai-ends/end-1
```

Then `-Rows 4` (`end-4`), and `-Timed` with either (`end-1-timed`): no digests, so that `call=` is the call's own ticks; the lists are still compared. A call is right with `rc=0 done=1 wrong=0 of=42112`.

| Wrong bytes, from byte 4,096 of the output | What it means |
| --- | --- |
| 0 to 127 | the norm's codes |
| 512 to 1,023, 128 for each hand | the sums of that hand's quarter: the matrix pass, a copy, or the fold |
| 40,960 on, 256 for each row | the lists alone: penalty, marks or order |
| `done=2` | a thread waited too long; record word 176 says for what |

The library, 20,724 bytes, has SHA-256 `52CE3D2E…58F9EF0`, and `CC3E0E3C…437A343` with `-Pause 8`, with the PSC.ps1 of hash `91546F4B…`. The compiled program gives January 1's library byte for byte, `53219843…677AB`, when that day's PSC.ps1 (`A41FF567…`) packs it and the two steps that take the time are that day's: since then they also count what lies between two timed waits, and the call's beginning and end have words of their own. LLVM 18 decoded every word of that one but the matrix unit's 13, and accepted all 2,653 packets.

The first thread's ticks are in the record from byte 1,024: until the codes are there, waiting for weights, for a free place, unused, multiplying, after the last tile.
