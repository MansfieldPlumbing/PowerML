# Scales inside the weights: can four hands keep the matrix unit fed?

Bonsai's ternary weights have a scale for each output and 128 inputs, so the matrix unit's sums have to be read every 128 inputs. With the scale written into each weight the unit adds up a whole row of 5,120 inputs
first. Then the hands write 163,840 bytes of 8-bit weights where 42,368 bytes of codes and scales came in. This probe measures whether they can do that at the unit's pace, 1,632 times in a row, which is as often as one
layer's feed-forward half needs it.

**No phone has run this, and there is no time in it.** In QEMU all 13 cases give the exact bytes; the matrix unit, the DMA and the threads are stand-ins there ([bonsai-attention](../bonsai-attention/README.md)).

A bite is 32 outputs by 5,120 inputs. The kernel is `UnpackKernels` of PSC's `transfer/hexagon-kernels/Unpack.ps1`. Rows, codes and scales are made up from a fixed seed; no model is needed.

| Folder | What runs |
| --- | --- |
| `one-hand`, `four-hands` | the unpacking alone, from and to fast memory |
| `four-hands-copies` | the same with the codes coming from memory by DMA, 256 different bites, 10.8 MB |
| `unit-64`, `unit-128`, `unit-192` | the matrix unit alone on eight bites that are unpacked already, for so many rows: 160 multiplies for each 64 rows, then four bytes of each sum |
| `both-64`, `both-128`, `both-192` | four hands unpacking ahead of the unit, codes in fast memory |
| `all-64`, `all-128`, `all-192` | the same with the codes coming from memory: how the layer would run |
| `all-128-counted` | `all-128` with every plane that the unit makes added up and compared, not only the last eight bites'. Not for its time |

## On the phone

```powershell
./experiments/bonsai-unpack/New-UnpackedFixture.ps1 -Psc <PSC.ps1>
foreach ($case in 'all-128-counted', 'one-hand', 'four-hands', 'four-hands-copies', 'unit-64', 'unit-128', 'unit-192', 'both-64', 'both-128', 'both-192', 'all-64', 'all-128', 'all-192') {
    ./experiments/ring-stream/Invoke-RingStream.ps1 <phone arguments> -Psc <PSC.ps1> -Check build/bonsai-unpack/$case
}
```

Right is `rc=0 done=1 wrong=0` in every call. `call=` is in ticks of 19.2 MHz, so a bite takes `call / 19.2 / 1632` µs. The line behind it gives what the unit's thread waited for weights, and each hand's ticks
unpacking + waiting. The unit's busy share is 1 less `unit_waits / call`. A hand's two numbers are sums of 408 short times, each up to a tick off either way.

Wrong bytes, from byte 4,096 of the output: 0 to 196,607 the last eight bites' planes, 24,576 a bite; then 98,304 of counted planes, 24,576 a hand; then the last eight bites' weights.

## How it runs

The first thread owns the matrix unit and the copies. Hand h of four unpacks bites h, h + 4, h + 8 ... into eight places that go round, and codes wait in 16 places. A place is free once the unit has used it. That a bite
is done is told while the next one runs, because the unit would stand still until then. `done=2` means that a thread waited too long; record word 176 says for what.
