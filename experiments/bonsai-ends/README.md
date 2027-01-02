# What stands around Bonsai's 64 layers

Before the first layer: a token's row out of the embedding. After the last: the final norm, the output table, a penalty on what was written before, and the likeliest next tokens. The kernels are PSC's
(`transfer/hexagon-kernels/Ends.ps1`, `Heads.ps1`, `OneRow.ps1`); everything between `x` and the next word is also one program, `EndCall.Program.ps1`.

**No phone has run this, and there is no time in it.** QEMU has no matrix unit, no fast memory and no DMA; the attention layer's stand-ins do their part ([bonsai-attention](../bonsai-attention/README.md)).

## Run it

```powershell
./experiments/bonsai-layer-reference/New-LayerReference.ps1 -Weights ../bonsai-gguf -Out build/bonsai-layer-reference/values
./experiments/bonsai-ends/Test-Ends.ps1 -Weights ../bonsai-gguf -Psc ../PSC/PSC.ps1
```

Needs the PSC of branch `ends-kernels`. The first time the whole model reads 64 tokens on the PC, a few minutes; after that each of the four cases takes about a minute.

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

The library, 20,724 bytes, has SHA-256 `53219843…677AB` with the PSC of hash `A41FF567…`. LLVM 18 decodes every word of it but the matrix unit's 13, and accepts all 2,653 packets.

The first thread's ticks are in the record from byte 1,024: until the codes are there, waiting for weights, for a free place, unused, multiplying, after the last tile.
