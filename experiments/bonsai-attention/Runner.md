# The runner: several full attention layers in one call

Where it stands, 2027-01-02: layers 3 and 7 back to back in one call give, in QEMU, the same x2 and the same caches as two calls, both blocks. Qualcomm's assembler agrees
on every packet (7,255; 0 wrong). Without `-Runner` the library is byte for byte the one before (attncall 51D18268A258E8B6...). **Not run on a phone.**

- Steps: `AttentionCall.Program.ps1 -Runner` (full attention layers only, up to 8; with more than one, at most 127 positions before the block).
- Library `attnrun`: `../ring-stream/New-AttnrunLibrary.ps1`, SHA256 `887E78106216242A158C13FE08CDDFB89879ADBCD0FDD7E93DC202CA8E059530` (PSC 09b326b9, Base bonsai-phone-test).
- Fixture: `New-AttentionRunFixture.ps1`. Its expected digests are `AttentionRun.Expected.csv`, made in QEMU by `Test-AttentionCall.ps1 -Layer 3,7 -Case run -Write`.
- The tables it maps are about 200 MB (two layers), twice a single layer's. That size has not been tried on the phone.

## On the OnePlus 11

    ./experiments/bonsai-attention/New-AttentionRunFixture.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1
    ./experiments/ring-stream/Invoke-RingStream.ps1 <phone arguments> -Psc ../PSC/PSC.ps1 -Check build/bonsai-attention/run-3-7-1

Then timed (no digests): the same two commands with `-Timed` on the first, and `-Check build/bonsai-attention/run-3-7-1-timed`.

Right: `rc=0 done=1 wrong=0` in every call. The `ms` line under each gives `call`, `busy_share` (the matrix unit multiplying, of the call) and `edge` (from layer 3's last
tile given to the unit until layer 7's first). Report the call in ms, and us a bite as call / 8,832 (2 layers x 4,416 tiles).

To compare with two calls (every full layer has the same size, so twice layer 3 will do):

    ./experiments/bonsai-attention/New-AttentionCallFixture.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Layer 3 -Block 1 -Timed
    ./experiments/ring-stream/Invoke-RingStream.ps1 <phone arguments> -Psc ../PSC/PSC.ps1 -Check build/bonsai-attention/call-whole-1-timed

## Not done

Units of four layers (three recurrent slots, one attention) x 16, rows per block and x's format as settings, and the line's form (a feeder thread that asks, polls and
works out addresses; a matrix thread that only multiplies; hands that claim by counters: PowerML `experiment/bonsai-feed-line-20270101` at c6f0f833, which also has
the scales-in-8-bit-weights form that Scott chose). The feeder is where running on across layers belongs. Layer 63's last-group flag is not built either.
