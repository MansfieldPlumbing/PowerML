# Native encoder front shape investigation

The first native projection produces 48 channels before the first residual block. The original DirectML encoder takes the unprojected `f0` or `t0` and performs its own projection. The residual-first dispatch must therefore be restricted to `pre_f0` and `pre_t0`.

`DemucsNativeFront.psm1` generates the corrected source in memory from the pinned, tracked `Demucs.ps1`. It adds the two projected shapes and restricts the residual-first branch. The ordinary encoder remains the fallback. The generator does not modify the shipping script or execute a GPU graph.

Run the source and arithmetic check from the repository root with the following command.

```powershell
pwsh -NoProfile -File demucs/directml/Test-DemucsNativeFrontShape.ps1
```

The test parses the generated source, runs its `SizeOf` method body and the residual channel calculation, and checks the dispatch guards and original fallbacks. `-OutputPath <file>` writes the CSV receipt. `native-front-shape.csv` is the recorded result. It establishes source shape and dispatch checks only.

## Device evidence

On a Radeon Pro V340L 22Q4, adapter 1, a private prototype graph construction reproduced the failure. The spectral input `[1,4,2048,336]` gave `c=4, h=0`; the wave input `[1,2,1,343980]` gave `c=2, h=0`. The first convolution weight shapes were `[0,4,1,3]` and `[0,2,1,3]`. The resulting zero-channel tensors reached normalization and broadcast. The spectral broadcast had shape `[1,0,2048,336]` with strides `[0,2048,1,0]`, and the wave broadcast had shape `[1,0,1,343980]` with strides `[0,1,1,0]`. `ComputeBytes` then attempted to convert `-1` to `UInt64`.

The corrected prototype graph construction produced `f1` `[1,48,512,336]` and `t1` `[1,48,1,85995]` for both original and projected inputs. The projected inputs gave residual hidden width 6. This result did not execute the graphs or establish numerical parity. The generated dispatch guard in this repository was also compared with the guard used in that device test.

## Reproduction and dependencies

The canonical source digest after CRLF-to-LF normalization and UTF-8 encoding is `3032842D1B168183F3571941F250C1E1BDC2841D358C79A8AE4C4031B9BE0505`. The source is `Demucs.ps1` at the base revision `f9f541dd80e64ef1b960623fbc5b804ac491259b`. The module checks this digest before generating source.

The private device prototype source had SHA-256 `C89203C4D1EDE96C7243E0157A6BC6481A5B1C6975DCFACB8E4C1A1422AFAE21`. Its original hybrid source had SHA-256 `B6B53D5C2C0B585E9A514871135F6682FAFDCE30D82ECB9CAEEECD8D3D3B5E3C`. The device test used private workstation weights with SHA-256 `D2A1745F0744721F6B8CA5BF469B67C651EA5ED1B52998CAB033B2158609D411`. These private inputs and the original device receipts are not included here. A cloud checkout can reproduce the source check without them. Repeating the device test requires the pinned private inputs and a compatible DirectML device.
