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

## Projection and GELU device comparison

`Test-DemucsNativeFrontParity.ps1` compares the native first convolution and GELU with the original DirectML operations. It uses a single V340L adapter, leaves device settings unchanged, and requires the pinned weights and DirectML library. It writes a new output directory. Run it with paths to the authorized local inputs.

```powershell
pwsh -NoProfile -File demucs/directml/Test-DemucsNativeFrontParity.ps1 `
    -WeightsPath <weights> -DirectMLPath <directml-dll> `
    -OutputDirectory <new-directory> -Device 1
```

The two inputs are an impulse at the center of channel zero and uniform seeded noise from `System.Random(831001)` in `[-0.5,0.5)`. Both paths receive the same float32 bytes. The spectral output is `[1,48,512,336]` with 8,257,536 values. The wave output is `[1,48,1,85995]` with 4,127,760 values. Both use NCHW with zero transposes. No audio files are read.

The reference graph exposes the convolution and GELU results and runs twice. `nodes.csv` records the actual graph nodes and edges. In both branches node 0 is `Convolve` with operator type 53, node 1 is the `Gelu` erf with type 81, node 2 is `LinearScale` with type 40, and node 3 is `Mul` with type 24. Inputs 0, 1 and 2 are the branch input, projection weight and projection bias. Exposing the convolution as an output can affect graph optimization. The native shader also runs without its diagnostic preactivation write, and its GELU output is compared with the traced version.

The limits set before the run were max absolute error `max(1e-4, 10 × repeat max abs)` and relative L2 `max(1e-5, 10 × repeat relative L2)`. A reference repeat must stay within `1e-5` max absolute error and `1e-6` relative L2. `channels.csv` records maximum absolute error for every channel. The receipt is in `receipts/native-front-20261229`.

On Radeon Pro V340L 22Q4 adapter 1, all four cases passed. Both impulses matched exactly. Reference repeats and traced-versus-plain output matched exactly in all cases. The largest native convolution max absolute error was `3.5763e-7`, and its largest relative L2 was `8.9387e-8`. The largest native GELU max absolute error was `4.7684e-7`, and its largest relative L2 was `1.0709e-7`. No tested operator exceeded the limits. The residual block, subsequent encoder operations and full model remain untested. Clock frequency was not independently measured in this run.

## Projection source and receipt digests

`EncoderFront.hlsl` contains the two projection kernels and their erf/GELU from the private native prototype. The diagnostic define adds only a preactivation write. The source prototype shader SHA-256 was `5B26195B5DDCBB00B6C44A6D9BA8CFD26685359C333AAF3392D33AEE9AE345DF`. The private DirectML 1.15.4 library SHA-256 was `9C9E6D822561C6C41B90E6994B3E8857CF1D66DBFB1E0C4C799C7C89B4E92DA1`. The weight digest is listed above. Private library and weight files are not included. The script compiles the tracked HLSL locally with the Windows D3D compiler.

The following SHA-256 digests use UTF-8 text with CRLF normalized to LF.

| File | SHA-256 |
|---|---|
| `EncoderFront.hlsl` | `F6332CF9CE4C6198A27A7FACA7866CA2ECCC4044B94A9F22E145B9BC7493B75B` |
| `Test-DemucsNativeFrontParity.ps1` | `0B4538BA464A77A4A45A023FB68AF553B1440EB71AF21D9B8F5A3059BCB3C484` |
| `metrics.csv` | `7AA88713089288FB5BA78DB5EC66CAAA5B50D8FA109A03D5CF1D2BC18D8E6475` |
| `channels.csv` | `74E702F53C396EA5021F0838D1B6E0656A55573B1A67D8E59AB2B9793317AD25` |
| `nodes.csv` | `188F5827745595F728913F409B6B3E91D9C85658784ABABEB5E497D461135116` |
| `summary.txt` | `ED471F8522A28B5A6163B0027B3A80F0D343042BEBD7D9653C12524E6F318CC0` |
