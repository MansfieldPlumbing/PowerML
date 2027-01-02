# Offline Bonsai PTQ1_0 conversion

This isolated experiment converts the text tensors of the specified Qwen 3.5 Bonsai GGUF into a PowerML-owned SafeTensors artifact. It leaves the source intact. The output retains GGUF tensor names and row order, so it is a data interchange artifact for PowerML and requires model-specific interpretation. It is not a drop-in Prism MLX checkpoint or a complete tokenizer package.

Each 28-byte source block contains 128 ternary coefficients and an FP16 scale. The converter decodes the trits into little-endian U32 words with 16 two-bit lanes each. Each output matrix has `.weight`, `.scales` and `.biases` tensors. The latter two hold the source FP16 scale and its sign-flipped value, giving the affine interpretation `scale * code + bias`. Original F32 tensors retain their exact bytes and order. Explicit Hadamard signs become F32 tensors named `prism.hadamard.signs.<width>`. The original transform names, inverse names and selected architecture metadata remain in the SafeTensors metadata as strings. The consumer must apply the recorded transforms and model-specific row permutations where appropriate. Original SSM A values are retained, so a consumer can perform the required log transformation at the model boundary.

The artifact does not contain tokenizer data, a tokenizer configuration, vision weights, or a reconstructed multimodal runtime. Use the original checkpoint and its associated tokenizer data for tokenization. No quantization, pruning, or retraining is performed by this conversion. Numerical equivalence of a complete inference runtime has not been established.

## Reproduce

Use PowerShell 7.7 or later and a clean PSC checkout containing the generic streaming writer at commit `2b8de3f9ea59685823f4d26970b2a7d11d77bd65`. The writer is an independent PSC change and must be available before building these faculties. Set the variables to your own paths. Use a new output name and a scratch directory with room for approximately 7.6 GB of staging data, the 7.7 GB output and a 2 GiB reserve. The converter refuses to overwrite an existing output.

```powershell
$psc = '<PSC checkout>/PSC.ps1'
$experiment = '<PowerML checkout>/experiments/bonsai-ptq'
$build = '<existing scratch directory>/bonsai-build'
$source = '<original checkpoint>.gguf'
$destination = '<new output path>.safetensors'
$null = New-Item -ItemType Directory -Path $build
foreach ($faculty in 'HandleTable','ScriptType','Sha256','ByteSource','Tensor','Json','Safetensors','Gguf') {
    $null = & $psc -Mode BuildFaculty -Faculty $faculty -RuntimeDirectory $build
}
$codec = Join-Path $build 'BonsaiPtqCodec.dll'
$null = & $psc -Mode Compile -SourcePath (Join-Path $experiment 'BonsaiPtqCodec.ps1') -ClassName BonsaiPtqCodec -DeclarationsOnly -OutputPath $codec -Deterministic
& (Join-Path $experiment 'Test-BonsaiPtqCodec.ps1') -CodecAssembly $codec
& (Join-Path $experiment 'Convert-BonsaiPtq.ps1') -SourcePath $source -DestinationPath $destination -PscFacultyDirectory $build -CodecAssembly $codec -ScratchDirectory $build
```

The conversion verifies every coefficient against the original block using a separate index-based decoder, compares all auxiliary bytes in bounded chunks, checks all sign values and output headers, and hashes the input again before publishing the result. It deletes only its own temporary files. Output is published only after verification succeeds.

The optional pinned-slice test compares 32 layer-zero tensors to the Prism reference manifest. The caller must supply the manifest and its corresponding local binary slices. It verifies each slice hash before comparing and applies the reference's row permutations and A-log transformation for comparison only.

```powershell
& (Join-Path $experiment 'Test-BonsaiPrismSlices.ps1') -ArtifactPath $destination -ManifestPath '<Prism.Tensors.psd1>' -ReferenceDirectory '<directory containing tensors/>' -PscFacultyDirectory $build
```

## Recorded conversion

The source was `Ternary-Bonsai-2.5-27B-PTQ1_0.gguf`, with SHA256 `929560EC9D37CF3CADD4B00CC87B51C570082A628DD830B4692DC0B2ED18DBBE` and 5,993,834,848 bytes. The output has 7,662,363,112 bytes and SHA256 `5AD74AF062FA29FA8ACBFA510360D0863FCF76A4F84A0EC5D62500328E38E5AE`.

The source contains 851 tensors, including 402 quantized matrices. The output contains 1,658 tensors. Readback verified 26,869,760,000 coefficients, 104,953,856 auxiliary bytes and 28,672 sign values. All 32 pinned layer-zero slices matched exactly after the documented comparison transforms. The pinned Prism revision was `aa432fd0e17612f6684e728d4d3c42b6656bcabb` and the reference manifest SHA256 was `93ED2BB9D7D32BF6FE70BD71540FC8FFBD30EF65FBD91B161CBED6800120AE6E`.

A second full conversion produced the same output SHA256. The synthetic codec test passed 128 known coefficients and three corruption controls. Local PowerML `Verify -RequireShared` passed with its existing recorded C runtime defects unchanged. The PSC writer and its model tests are tracked separately. GitHub Actions has not verified this isolated branch.

This is isolated conversion evidence. The generic writer belongs to PSC. The model-specific codec and conversion orchestration remain in PowerML's experiment directory. The GGUF reader is used only for offline conversion. No device execution or end-to-end inference was tested.
