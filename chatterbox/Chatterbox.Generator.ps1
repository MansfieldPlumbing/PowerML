#requires -Version 7.7
<#
.SYNOPSIS
Chatterbox's vocoder on this repository's own generator: a mel spectrogram in, 24 kHz sound out, a passage at a time.
.DESCRIPTION
Chatterbox and Kokoro use the same family of generator with other sizes. Invoke-OfflineGenerator in Kokoroku.ps1 is the
generator; this file holds what is Chatterbox's own: its sizes, its weights' names, its pitch reader, and the three places
where its source and sound are made differently:
  - the pitch is summed into a phase at every sample, not drawn as a line between frames,
  - the source's transform is handed on as real and imaginary parts, not as level and angle,
  - the level at the end stops at 100 and the sound at 0.99.
The field is 80 mel bands at 50 frames a second (480 samples each). Kokoro's is 512 channels at 80 (300 samples each).
The voice is already in the mel, so there is no style and no AdaIN.
.EXAMPLE
. ./chatterbox/Chatterbox.Generator.ps1
$chatterbox = Open-ChatterboxGenerator (./Kokoroku.ps1 -Mode Api) ./s3gen_meanflow.safetensors
$sound = Invoke-ChatterboxGenerator $chatterbox $mel
#>
param()

# The names Chatterbox gives its vocoder's tensors, as the generator in Kokoroku.ps1 knows them. $null: not the vocoder's.
function ConvertTo-ChatterboxTensorName([string] $Tensor) {
    if (!$Tensor.StartsWith('mel2wav.', [StringComparison]::Ordinal)) { return $null }
    $name = $Tensor.Substring(8).Replace('.parametrizations.weight.original0', '.weight_g').Replace('.parametrizations.weight.original1', '.weight_v')
    if ($name.StartsWith('f0_predictor.', [StringComparison]::Ordinal)) { return 'pitch.' + $name.Substring(13) }
    $name = $name.Replace('source_downs.', 'noise_convs.').Replace('source_resblocks.', 'noise_res.') -creplace '\.activations([12])\.(\d)\.alpha$', '.alpha$1.$2'
    'decoder.module.generator.' + $name
}

# The vocoder's tensors from a safetensors file: eight bytes of length, that much text naming each tensor's type, shape and place, then the numbers. Only these are read,
# about 70 MB of the file's gigabyte. Float32 and float16.
# The vocoder may also come in several files that each hold some of the tensors.
function Read-ChatterboxWeights([string[]] $Path) {
    if ($Path.Count -gt 1) { $all = [ordered]@{}; foreach ($p in $Path) { $some = Read-ChatterboxWeights $p; foreach ($name in $some.Keys) { $all.Add($name, $some[$name]) } }; return $all }
    $file = [IO.File]::OpenRead($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path[0]))
    try {
        $reader = [IO.BinaryReader]::new($file); $size = $reader.ReadInt64(); if ($size -lt 2 -or $size -gt 100MB) { throw 'This is not a safetensors file.' }
        $header = [Text.Encoding]::UTF8.GetString($reader.ReadBytes([int]$size)); $tensors = [ordered]@{}
        foreach ($entry in [regex]::Matches($header, '"(?<name>[^"]+)"\s*:\s*\{(?<about>[^{}]*)\}')) {
            $name = $entry.Groups['name'].Value; $to = ConvertTo-ChatterboxTensorName $name; if (!$to) { continue }
            $about = $entry.Groups['about'].Value; $read = { param($key) if ($about -notmatch "`"$key`"\s*:\s*(?:`"(?<text>\w+)`"|\[(?<list>[\d,\s]*)\])") { throw "$name has no $key." }; $Matches['text'] ? $Matches['text'] : [long[]]@($Matches['list'].Split(',', [StringSplitOptions]'RemoveEmptyEntries, TrimEntries')) }
            $type = & $read 'dtype'; $first, $last = & $read 'data_offsets'; $file.Position = 8 + $size + $first; $bytes = $reader.ReadBytes([int]($last - $first))
            $values = switch -CaseSensitive ($type) {
                'F32' { $v = [float[]]::new($bytes.Length / 4); [Buffer]::BlockCopy($bytes, 0, $v, 0, $bytes.Length); , $v }
                'F16' { $v = [float[]]::new($bytes.Length / 2); for ($i = 0; $i -lt $v.Length; $i++) { $v[$i] = [float][BitConverter]::ToHalf($bytes, 2 * $i) }; , $v }
                default { throw "$name holds $type, which this does not read." }
            }
            $tensors[$to] = @{ Shape = [int[]]@(& $read 'shape'); Values = $values }
        }
    } finally { $file.Dispose() }
    if ($tensors.Count -eq 0) { throw "$($Path[0]) holds no mel2wav tensors. The vocoder is in Chatterbox's s3gen files." }
    $tensors
}

# The class in GeneratorTransform.ps1 as an assembly, compiled by today's PSC once for each version of it and of PSC.
function Import-GeneratorTransform([string] $Root) {
    if ([IO.File]::Exists("$Root/chatterbox/built/GeneratorTransform.dll")) { return Import-StudentKernel ([IO.File]::ReadAllBytes("$Root/chatterbox/built/GeneratorTransform.dll")) }
    . "$Root/src/hexagon/Kokoro.Psc.ps1"; $psc = Get-KokoroPsc $Root
    $mine = (Get-FileHash -LiteralPath "$Root/chatterbox/GeneratorTransform.ps1").Hash; $dll = "$Root/build/chatterbox/$($mine.Substring(0, 16))-$($psc.SHA256.Substring(0, 16))/GeneratorTransform.dll"
    if (![IO.File]::Exists($dll)) {
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($dll)); $pwsh = (Get-Process -Id $PID).Path
        $said = & $pwsh -NoProfile -File $psc.Path -Mode Compile -SourcePath "$Root/chatterbox/GeneratorTransform.ps1" -ClassName GeneratorTransform -OutputPath $dll -Deterministic 2>&1
        if (![IO.File]::Exists($dll)) { throw "PSC could not compile the transform: $($said | Out-String)" }
    }
    Import-StudentKernel ([IO.File]::ReadAllBytes($dll))
}

# The generator with Chatterbox's form and weights, in a module of its own like Kokoro's (Open-KokorokuGenerator).
function Open-ChatterboxGenerator($System, [string[]] $Weights, [int] $Threads = 4) {
    $tensors = Read-ChatterboxWeights $Weights
    New-Module -ArgumentList "$($System.Root)/Kokoroku.ps1", (Open-KokorokuPackage $System), $tensors, $Threads, $System.Root, ${function:Import-GeneratorTransform} -ScriptBlock {
        param($Source, $Package, $Tensors, $Threads, $Root, $ImportTransform)
        . $Source; $ErrorActionPreference = 'Stop'; $Mode = 'Library'; $Convolution = 'Direct'; $ConvolutionTileFrames = 1024; $Seed = 17
        $assembly = [Reflection.Assembly]::Load((Read-HeartResource $Package 'Kokoro.OfflineRender.dll')); $profile = [Collections.Generic.List[object]]::new()
        $convolutionCache = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal); $generatorBlockCache = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
        $adaInCache = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal); $weightCache = [Collections.Generic.Dictionary[string, float[]]]::new([StringComparer]::Ordinal); $checkpoint = @{ Tensors = @{} }
        foreach ($key in $Tensors.Keys) { $checkpoint.Tensors[$key] = @{ Shape = $Tensors[$key].Shape }; $weightCache.Add($key, $Tensors[$key].Values) }
        function Read-OfflineWeight([string] $Tensor) { if (!$weightCache.ContainsKey($Tensor)) { throw "Missing weight $Tensor" }; , $weightCache[$Tensor] }
        . Initialize-HeartConvolutionBindings $assembly; . Initialize-HeartRenderBindings $assembly
        . ([scriptblock]::Create("function Import-GeneratorTransform { $ImportTransform }"))
        $transform = (Import-GeneratorTransform $Root).GetType('GeneratorTransform', $true); $kernels = [Activator]::CreateInstance($transform)
        $kernels.Size = 16; $kernels.Hop = 4; $kernels.FrameSamples = 480; $kernels.LevelLimit = 100; $kernels.SoundLimit = 0.99; $kernels.Prepare()
        $form = [pscustomobject]@{ Name = 'Chatterbox'; Channels = 80; Steps = [int[]]@(8, 5, 3); FieldConvolution = $true; Bins = 9
            Source = $transform.GetMethod('Source').CreateDelegate([Func[float[], float[], float[], float[], float[], float[], float[], float[]]], $kernels)
            Analyze = $transform.GetMethod('Analyze').CreateDelegate([Func[float[], float[]]], $kernels)
            Synthesize = $transform.GetMethod('Synthesize').CreateDelegate([Func[float[], int, float[]]], $kernels) }
        # The pitch, in hertz, read from the mel: five convolutions of 512 channels and one line.
        function Read-ChatterboxPitch([float[]] $Mel) {
            $frames = [int]($Mel.Length / 80); $x = $Mel
            foreach ($layer in 0, 2, 4, 6, 8) { $x = Invoke-OfflineConv $x $frames "condnet.$layer" -Padding 1 -Module 'pitch.'; $kernels.Elu($x) }
            , $kernels.Read($x, $frames, (Read-OfflineWeight 'pitch.classifier.weight'), (Read-OfflineWeight 'pitch.classifier.bias'))
        }
    }
}

# A 24 kHz sound as the mel that Chatterbox's vocoder takes.
function ConvertTo-ChatterboxMel($Generator, [float[]] $Sound) { & $Generator { param($y) , $transform.GetMethod('Mel').Invoke($null, [object[]]@($y, 480, 80)) } $Sound }

# Mel in (80 bands by frames, natural logarithm), sound out. The pitch comes from the mel unless given. The same seed gives the
# same sound; -Random gives the draws themselves: Uniform (9) and Harmonic (9 a sample).
function Invoke-ChatterboxGenerator($Generator, [float[]] $Mel, [float[]] $Pitch, $Random) {
    & $Generator { param($mel, $pitch, $random)
        if ($mel.Length -lt 160 -or $mel.Length % 80) { throw 'The mel must be 80 bands by at least two frames.' }
        if (!$pitch) { $pitch = Read-ChatterboxPitch $mel }
        if (!$random) { $random = New-OfflineDraws (480 * $pitch.Length) }
        , (Invoke-OfflineGenerator $mel $null $pitch $random.Uniform $random.Harmonic $random.Extra -Form $form)
    } $Mel $Pitch $Random
}
