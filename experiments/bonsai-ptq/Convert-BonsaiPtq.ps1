#requires -Version 7.7
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$SourcePath,
    [Parameter(Mandatory)][string]$DestinationPath,
    [Parameter(Mandatory)][string]$PscFacultyDirectory,
    [Parameter(Mandatory)][string]$CodecAssembly,
    [Parameter(Mandatory)][string]$ScratchDirectory
)
$ErrorActionPreference = 'Stop'
$sourceFile = [IO.Path]::GetFullPath($SourcePath)
$destination = [IO.Path]::GetFullPath($DestinationPath)
$scratch = [IO.Path]::GetFullPath($ScratchDirectory)
if (![IO.File]::Exists($sourceFile)) { throw 'The source file does not exist.' }
if ([IO.File]::Exists($destination)) { throw 'The destination already exists.' }
if (![IO.Directory]::Exists([IO.Path]::GetDirectoryName($destination))) { throw 'The destination directory does not exist.' }
if (![IO.Directory]::Exists($scratch)) { throw 'The scratch directory does not exist.' }
foreach ($name in 'HandleTable', 'ScriptType', 'Sha256', 'ByteSource', 'Tensor', 'Json', 'Safetensors', 'Gguf') {
    $null = [Reflection.Assembly]::LoadFrom([IO.Path]::Combine($PscFacultyDirectory, "$name.dll"))
}
$null = [Reflection.Assembly]::LoadFrom([IO.Path]::GetFullPath($CodecAssembly))
$stagePath = [IO.Path]::Combine($scratch, 'ptq-stage-' + [Guid]::NewGuid().ToString('N') + '.bin')
$partial = $destination + '.partial-' + [Guid]::NewGuid().ToString('N')
$stageOwned = $false
$partialOwned = $false
$model = $null; $output = $null; $stageSource = $null; $stage = $null; $stream = $null
$clock = [Diagnostics.Stopwatch]::StartNew()
try {
    $sourceHash = (Get-FileHash -LiteralPath $sourceFile -Algorithm SHA256).Hash
    $model = [Gguf]::Open($sourceFile)
    if ($model.Form -cne 'GGUF 3' -or $model.Entry('general.architecture').Text() -cne 'qwen35' -or
        $model.Entry('general.name').Text() -cne 'Ternary-Bonsai-2.5-27B' -or
        $model.Entry('general.file_type').Number() -ne 143 -or
        $model.Entry('prism.hadamard.block_size').Number() -ne 1024 -or
        $model.Entry('prism.hadamard.sign_mode').Text() -cne 'explicit' -or
        $model.Tensors.Count -ne 851) { throw 'The source is not the expected Bonsai PTQ1_0 checkpoint.' }
    if ($model.Faults.Count -ne 402 -or @($model.Faults | Where-Object { $_ -notmatch '^Tensor .+ is of type 143, which is not known here, at byte [0-9]+$' }).Count -ne 0) {
        throw 'The GGUF reader reported an unexpected fault.'
    }
    $ordered = @($model.Tensors | Sort-Object Start)
    [long]$fileBytes = (Get-Item -LiteralPath $sourceFile).Length
    [long]$alignment = 32
    $alignmentEntry = $model.Entry('general.alignment')
    if ($null -ne $alignmentEntry) { $alignment = $alignmentEntry.Number() }
    if ($alignment -ne 32) { throw 'Unexpected GGUF alignment.' }
    $plans = [Collections.Generic.List[object]]::new()
    [long]$quantCount = 0; [long]$coefficients = 0; [long]$stageBytes = 0
    for ($i = 0; $i -lt $ordered.Count; $i++) {
        $tensor = $ordered[$i]
        $end = if ($i + 1 -lt $ordered.Count) { [long]$ordered[$i + 1].Start } else { $fileBytes }
        [long]$count = $tensor.Count()
        if ($tensor.Element.Name -ceq 'type 143') {
            if ($tensor.Dimensions.Length -ne 2 -or $tensor.Dimensions[1] % 128 -ne 0 -or !$tensor.Name.EndsWith('.weight', [StringComparison]::Ordinal)) {
                throw 'A PTQ tensor has an unexpected shape or name.'
            }
            [long]$size = ($count -shr 7) * 28
            $quantCount++; $coefficients += $count; $stageBytes += ($count -shr 7) * 36
        } elseif ($tensor.Element.Name -ceq 'F32') { [long]$size = $tensor.Length }
        else { throw 'An unsupported source tensor was found.' }
        if ($end - $tensor.Start - $size -lt 0 -or $end - $tensor.Start - $size -ge $alignment) { throw 'A source tensor has an invalid byte range.' }
    }
    if ($quantCount -ne 402 -or $coefficients -ne 26869760000L) { throw 'Unexpected quantized tensor inventory.' }
    $folded = $model.Entry('prism.hadamard.weight_names').Texts()
    $inverse = $model.Entry('prism.hadamard.inverse_weight_names').Texts()
    if ($folded.Length -ne 401 -or $inverse.Length -ne 1 -or $inverse[0] -cne 'token_embd.weight') { throw 'Unexpected transform manifest.' }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($name in @($folded) + @($inverse)) {
        $t = $model.Find($name)
        if (!$seen.Add($name) -or $null -eq $t -or $t.Element.Name -cne 'type 143') { throw 'A transform references a missing or repeated tensor.' }
    }
    $widths = $model.Entry('prism.hadamard.sign_widths').Numbers()
    $signs = $model.Entry('prism.hadamard.sign_values').Numbers()
    if ($widths.Length -ne 3 -or ($widths | Measure-Object -Sum).Sum -ne $signs.Length) { throw 'Unexpected sign-vector inventory.' }
    foreach ($value in $signs) { if ($value -ne 1 -and $value -ne -1) { throw 'A Hadamard sign is not +1 or -1.' } }
    [long]$auxiliaryBytes = 0
    foreach ($tensor in $ordered) { if ($tensor.Element.Name -ceq 'F32') { $auxiliaryBytes += $tensor.Length } }
    [long]$destinationNeed = $stageBytes + $auxiliaryBytes + 4 * $signs.Length + 4194304L
    [long]$scratchNeed = $stageBytes + 4 * $signs.Length
    $destinationRoot = [IO.Path]::GetPathRoot($destination); $scratchRoot = [IO.Path]::GetPathRoot($scratch)
    if ([string]::Equals($destinationRoot, $scratchRoot, [StringComparison]::OrdinalIgnoreCase)) {
        if ([IO.DriveInfo]::new($destinationRoot).AvailableFreeSpace -lt $destinationNeed + $scratchNeed + 2147483648L) { throw 'Insufficient free space for the staged and final files plus reserve.' }
    } else {
        if ([IO.DriveInfo]::new($destinationRoot).AvailableFreeSpace -lt $destinationNeed + 2147483648L -or
            [IO.DriveInfo]::new($scratchRoot).AvailableFreeSpace -lt $scratchNeed + 2147483648L) { throw 'Insufficient free space for the conversion plus reserve.' }
    }
    $stage = [IO.FileStream]::new($stagePath, [IO.FileMode]::CreateNew, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    $stageOwned = $true
    $codec = [BonsaiPtqCodec]
    $completed = 0
    foreach ($tensor in $ordered) {
        if ($tensor.Element.Name -ceq 'F32') {
            $plans.Add(@{ Name = $tensor.Name; Type = 'F32'; Shape = [long[]]$tensor.Dimensions; Source = 'original'; Start = [long]$tensor.Start; Length = [long]$tensor.Length })
            continue
        }
        [long]$blocks = $tensor.Count() -shr 7
        [long]$weightStart = $stage.Position
        [long]$scaleStart = $weightStart + $blocks * 32
        [long]$biasStart = $scaleStart + $blocks * 2
        $shape = [long[]]$tensor.Dimensions
        $plans.Add(@{ Name = $tensor.Name; Type = 'U32'; Shape = [long[]]@($shape[0], ($shape[1] -shr 4)); Source = 'stage'; Start = $weightStart; Length = $blocks * 32 })
        $stem = $tensor.Name.Substring(0, $tensor.Name.Length - 7)
        $plans.Add(@{ Name = $stem + '.scales'; Type = 'F16'; Shape = [long[]]@($shape[0], ($shape[1] -shr 7)); Source = 'stage'; Start = $scaleStart; Length = $blocks * 2 })
        $plans.Add(@{ Name = $stem + '.biases'; Type = 'F16'; Shape = [long[]]@($shape[0], ($shape[1] -shr 7)); Source = 'stage'; Start = $biasStart; Length = $blocks * 2 })
        for ([long]$done = 0; $done -lt $blocks;) {
            [int]$n = [int][Math]::Min(65536L, $blocks - $done)
            $raw = [ByteSource]::Read($model.Source, ([long]$tensor.Start + $done * 28), (28 * $n))
            $weights = [byte[]]::new(32 * $n); $scales = [byte[]]::new(2 * $n); $biases = [byte[]]::new(2 * $n)
            [BonsaiPtqCodec]::Decode($raw, $weights, $scales, $biases)
            $stage.Position = $weightStart + $done * 32; $stage.Write($weights, 0, $weights.Length)
            $stage.Position = $scaleStart + $done * 2; $stage.Write($scales, 0, $scales.Length)
            $stage.Position = $biasStart + $done * 2; $stage.Write($biases, 0, $biases.Length)
            $done += $n
        }
        $stage.Position = $biasStart + $blocks * 2
        $completed++
        if ($completed % 50 -eq 0) { Write-Host "Converted $completed / $quantCount matrices, elapsed $($clock.Elapsed)" }
    }
    [long]$signOffset = 0
    foreach ($width in $widths) {
        if ($width -le 0 -or $width -gt [int]::MaxValue -or $signOffset + $width -gt $signs.Length) { throw 'Invalid sign-vector width.' }
        $values = [float[]]::new([int]$width)
        for ($i = 0; $i -lt $values.Length; $i++) { $values[$i] = [float]$signs[$signOffset + $i] }
        $bytes = [byte[]]::new(4 * $values.Length); [Buffer]::BlockCopy($values, 0, $bytes, 0, $bytes.Length)
        $start = $stage.Position; $stage.Write($bytes, 0, $bytes.Length)
        $plans.Add(@{ Name = "prism.hadamard.signs.$width"; Type = 'F32'; Shape = [long[]]@($width); Source = 'stage'; Start = $start; Length = [long]$bytes.Length })
        $signOffset += $width
    }
    if ($signOffset -ne $signs.Length -or $stage.Length -ne $stageBytes + 4 * $signs.Length) { throw 'Staging byte count differs.' }
    $stage.Dispose(); $stage = $null
    $stageSource = [ByteSource]::Open($stagePath)
    $tensors = [Collections.Generic.List[Tensor]]::new()
    foreach ($plan in $plans) {
        $t = [Tensor]::Create($null, $plan.Name, [TensorElement]::Of($plan.Type), [long[]]$plan.Shape, 0)
        $t.Source = if ($plan.Source -ceq 'stage') { $stageSource } else { $model.Source }
        $t.Start = $plan.Start; $t.Length = $plan.Length; $tensors.Add($t)
    }
    $metadata = [Collections.Generic.List[ModelEntry]]::new()
    $metadata.Add([ModelEntry]::Say('powerml.format', 'bonsai-ptq1_0-affine2-v1', 0))
    $metadata.Add([ModelEntry]::Say('source.sha256', $sourceHash, 0))
    $metadata.Add([ModelEntry]::Say('source.tensor_names', 'GGUF names and row order retained; quantized weights use U32 little-endian 2-bit lanes, F16 scales and biases.', 0))
    $metadata.Add([ModelEntry]::Say('source.sign_vectors', 'prism.hadamard.signs.<width> tensors preserve the explicit GGUF sign values.', 0))
    foreach ($entry in $model.Entries) {
        if ($entry.Name -notmatch '^(general\.|qwen35\.|prism\.hadamard\.)' -or $entry.Name -ceq 'prism.hadamard.sign_values') { continue }
        $kind = $entry.Each().Kind.ToString()
        if ($kind -ceq 'Text') { $value = $entry.Texts() -join "`n" }
        elseif ($kind -in 'F32', 'F64') { $value = (@($entry.Reals() | ForEach-Object { $_.ToString('R', [Globalization.CultureInfo]::InvariantCulture) }) -join ',') }
        else { $value = $entry.Numbers() -join ',' }
        $metadata.Add([ModelEntry]::Say($entry.Name, $value, 0))
    }
    $stream = [IO.FileStream]::new($partial, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    $partialOwned = $true
    [Safetensors]::Write($stream, $tensors.ToArray(), $metadata.ToArray())
    $stream.Dispose(); $stream = $null
    $output = [Safetensors]::Open($partial)
    if ($output.Faults.Count -ne 0 -or $output.Tensors.Count -ne $plans.Count -or $output.Entry('source.sha256').Text() -cne $sourceHash) {
        throw 'The output header did not roundtrip.'
    }
    foreach ($plan in $plans) {
        $headerTensor = $output.Find($plan.Name)
        if ($null -eq $headerTensor -or $headerTensor.Element.Name -cne $plan.Type -or
            ($headerTensor.Dimensions -join ',') -cne ($plan.Shape -join ',') -or $headerTensor.Length -ne $plan.Length) {
            throw 'An output tensor header differs from the plan.'
        }
    }
    [long]$checked = 0; [long]$auxBytes = 0
    $completed = 0
    foreach ($tensor in $ordered) {
        if ($tensor.Element.Name -ceq 'F32') {
            $copy = $output.Find($tensor.Name)
            if ($null -eq $copy -or $copy.Length -ne $tensor.Length -or $copy.Element.Name -cne 'F32') { throw 'An auxiliary tensor is missing or changed.' }
            for ([long]$pos = 0; $pos -lt $tensor.Length;) {
                [int]$n = [int][Math]::Min(1048576L, $tensor.Length - $pos)
                $a = [ByteSource]::Read($model.Source, ($tensor.Start + $pos), $n); $b = $copy.Bytes($pos, $n)
                if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($a)) -cne [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($b))) { throw 'An auxiliary tensor changed.' }
                $pos += $n; $auxBytes += $n
            }
            continue
        }
        $stem = $tensor.Name.Substring(0, $tensor.Name.Length - 7)
        $wt = $output.Find($tensor.Name); $st = $output.Find($stem + '.scales'); $bt = $output.Find($stem + '.biases')
        if ($null -eq $wt -or $null -eq $st -or $null -eq $bt) { throw 'An output projection is incomplete.' }
        [long]$blocks = $tensor.Count() -shr 7
        for ([long]$done = 0; $done -lt $blocks;) {
            [int]$n = [int][Math]::Min(65536L, $blocks - $done)
            $raw = [ByteSource]::Read($model.Source, ($tensor.Start + $done * 28), (28 * $n))
            $weights = $wt.Bytes(($done * 32), (32 * $n)); $scales = $st.Bytes(($done * 2), (2 * $n)); $biases = $bt.Bytes(($done * 2), (2 * $n))
            $checked += [BonsaiPtqCodec]::Verify($raw, $weights, $scales, $biases)
            $done += $n
        }
        $completed++
        if ($completed % 50 -eq 0) { Write-Host "Verified $completed / $quantCount matrices, elapsed $($clock.Elapsed)" }
    }
    [long]$signOffset = 0
    foreach ($width in $widths) {
        $t = $output.Find("prism.hadamard.signs.$width")
        if ($null -eq $t -or $t.Length -ne 4 * $width) { throw 'An output sign vector is missing.' }
        $data = $t.Bytes(0, [int]$t.Length); $values = [float[]]::new([int]$width); [Buffer]::BlockCopy($data, 0, $values, 0, $data.Length)
        for ($i = 0; $i -lt $values.Length; $i++) { if ($values[$i] -ne $signs[$signOffset + $i]) { throw 'A sign vector changed.' } }
        $signOffset += $width
    }
    if ($checked -ne $coefficients) { throw 'Not all coefficients were verified.' }
    $output.Close(); $output = $null
    $outputHash = (Get-FileHash -LiteralPath $partial -Algorithm SHA256).Hash
    if ((Get-FileHash -LiteralPath $sourceFile -Algorithm SHA256).Hash -cne $sourceHash) { throw 'The source changed during conversion.' }
    $outputBytes = (Get-Item -LiteralPath $partial).Length
    [IO.File]::Move($partial, $destination, $false); $partialOwned = $false
    $clock.Stop()
    [pscustomobject]@{ Passed = $true; SourceSHA256 = $sourceHash; OutputSHA256 = $outputHash; SourceBytes = $fileBytes; OutputBytes = $outputBytes; SourceTensors = $ordered.Count; OutputTensors = $plans.Count; QuantizedTensors = $quantCount; VerifiedCoefficients = $checked; VerifiedAuxiliaryBytes = $auxBytes; VerifiedSigns = $signOffset; ElapsedSeconds = $clock.Elapsed.TotalSeconds }
} finally {
    if ($null -ne $stream) { $stream.Dispose() }
    if ($null -ne $stage) { $stage.Dispose() }
    if ($null -ne $output) { $output.Close() }
    if ($null -ne $stageSource) { [ByteSource]::Close($stageSource) }
    if ($null -ne $model) { $model.Close() }
    if ($partialOwned) { [IO.File]::Delete($partial) }
    if ($stageOwned) { [IO.File]::Delete($stagePath) }
}
