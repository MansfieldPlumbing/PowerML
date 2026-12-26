<#
.SYNOPSIS
Kokoroku: text to speech as separate stages that can be inspected, swapped and checked. Kokoroku.psd1 says what each part is.
.EXAMPLE
$kokoroku = & ./Kokoroku.ps1 -Mode Api
$kokoroku.Voices['Heart'].Speak('Major Read read the report.').Words
.EXAMPLE
./Kokoroku.ps1 -Mode Speak -Text 'Hello there.' -Out hello.wav
.EXAMPLE
./Kokoroku.ps1 -Mode Qualify
#>
# These names are long so that dot-sourcing this file as a library leaves the caller's $Mode and $Text alone.
param(
    [Alias('Mode')][ValidateSet('Library', 'Api', 'Speak', 'Qualify')][string] $KokorokuMode = 'Library',
    [Alias('Text')][string] $KokorokuText,
    [Alias('Out')][string] $KokorokuOut,
    [Alias('Composition')][string] $KokorokuComposition = 'Shipping',
    # The folder that holds the resources Kokoroku.psd1 names.
    [Alias('Assets')][string] $KokorokuAssets
)
function New-HeartGeneratorInput {
    # SM8550 resident ABI. Neutral biased halfwords, zero Q16 pitch padding,
    # then the noise seed and scale. PackHeart overwrites the valid ticks.
    $buffer = [byte[]]::new(1552128)
    $blank = [uint16[]]::new(491520)
    [Array]::Fill[uint16]($blank,32768)
    [Buffer]::BlockCopy($blank,0,$buffer,0,983040)
    [Buffer]::BlockCopy([int[]]@(1,5417),0,$buffer,986880,8)
    return ,$buffer
}

function Read-StudentVector([byte[]] $Bytes, [type] $Element = [float]) {
    if ($Bytes.Length % 4) { throw 'Partial element' }
    $values = [Array]::CreateInstance($Element, [int]($Bytes.Length / 4))
    [Buffer]::BlockCopy($Bytes, 0, $values, 0, $Bytes.Length)
    return ,$values
}

function Read-KokoroVoicePack([string] $Path) {
    $ErrorActionPreference = 'Stop'
    [int] $rows = 510
    [int] $width = 256
    [int] $half = 128
    [int] $storageBytes = $rows * $width * 4
    # Match the original v1.0 tensor descriptor as data. These are the only
    # accepted pickle bytes. No pickle instructions or globals are evaluated.
    [byte[]] $descriptor = [Convert]::FromHexString((
        '800263746F7263682E5F7574696C730A5F72656275696C645F74656E736F725F76320A71002828' + # Protocol 2, tensor rebuild
        '580700000073746F72616765710163746F7263680A466C6F617453746F726167650A7102' + # FloatStorage
        '5801000000307103580300000063707571044A00FE010074710551' + # CPU storage 0, 130560 elements
        '4B004DFE014B014D00018771064D00014D00014B01877107' + # Offset 0, shape (510,1,256), strides (256,256,1)
        '8963636F6C6C656374696F6E730A4F726465726564446963740A71082952710974710A52710B2E')) # No gradients or hooks
    $file = [IO.File]::OpenRead($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path))
    try {
        if (![BitConverter]::IsLittleEndian -or $file.Length -gt 1MB) { throw 'Unsupported Kokoro v1.0 voice archive size or host byte order.' }
        $zip = [IO.Compression.ZipArchive]::new($file, [IO.Compression.ZipArchiveMode]::Read, $true)
        try {
            $metadata = $null
            foreach ($entry in $zip.Entries) {
                if ($entry.Name -cne 'data.pkl') { continue }
                if ($null -ne $metadata -or !$entry.FullName.EndsWith('/data.pkl', [StringComparison]::Ordinal)) {
                    throw 'Expected one Kokoro voice tensor descriptor.'
                }
                $metadata = $entry
            }
            if ($null -eq $metadata) { throw 'Missing Kokoro voice tensor descriptor.' }
            $prefix = $metadata.FullName.Substring(0, $metadata.FullName.Length - 'data.pkl'.Length)
            $entries = [Collections.Generic.Dictionary[string,IO.Compression.ZipArchiveEntry]]::new([StringComparer]::Ordinal)
            foreach ($entry in $zip.Entries) {
                if (!$entries.TryAdd($entry.FullName, $entry)) { throw 'Duplicate entry in Kokoro voice archive.' }
            }
            foreach ($name in 'data.pkl', 'byteorder', 'data/0') {
                [int] $length = switch ($name) {
                    'data.pkl' { $descriptor.Length }
                    'byteorder' { 6 }
                    'data/0' { $storageBytes }
                }
                $entry = $entries[$prefix + $name]
                if ($null -eq $entry -or $entry.Length -ne $length) { throw "Invalid Kokoro voice entry $name (expected $length bytes)." }
                [byte[]] $bytes = [byte[]]::new($length)
                $stream = $entry.Open()
                try {
                    $stream.ReadExactly($bytes, 0, $length)
                    if ($stream.ReadByte() -ne -1) { throw "Trailing bytes in Kokoro voice entry $name." }
                } finally { $stream.Dispose() }
                if ($name -ceq 'data.pkl' -and ![Linq.Enumerable]::SequenceEqual[byte]($bytes, $descriptor)) {
                    throw 'Expected the original Kokoro v1.0 contiguous CPU FP32 tensor with shape [510,1,256].'
                }
                if ($name -ceq 'byteorder' -and [Text.Encoding]::ASCII.GetString($bytes) -cne 'little') {
                    throw 'Expected little-endian Kokoro voice storage.'
                }
            }
        } finally { $zip.Dispose() }
    } finally { $file.Dispose() }
    [float[]] $values = Read-StudentVector $bytes
    $finite = [float].GetMethod('IsFinite').CreateDelegate([Func[float,bool]])
    if (![Linq.Enumerable]::All[float]($values, $finite)) {
        throw 'Nonfinite coefficient in Kokoro voice storage.'
    }
    [float[]] $acoustic = [float[]]::new($rows * $half)
    for ($row = 0; $row -lt $rows; $row++) {
        [Array]::Copy($values, $row * $width, $acoustic, $row * $half, $half)
    }
    return ,$acoustic
}

function Read-StudentProsodyTable([IO.Stream] $Stream, [int] $Width) {
    $reader = [IO.BinaryReader]::new($Stream)
    try {
        if ([Text.Encoding]::ASCII.GetString($reader.ReadBytes(4)) -cne 'FPR1') { throw 'Invalid FPR signature' }
        $count = $reader.ReadInt32()
        if ($count -lt 1 -or $count -gt 200000 -or $reader.ReadInt32() -ne $Width) { throw 'Invalid FPR dimensions' }
        $lookup = [Collections.Generic.Dictionary[string,int]]::new([StringComparer]::Ordinal)
        $weights = [float[]]::new(($count + 1) * $Width)
        $support = [int[]]::new($count + 1)
        for ($row = 0; $row -le $count; $row++) {
            if ($row) {
                $length = $reader.ReadInt32()
                if ($length -lt 1 -or $length -gt 512) { throw 'Invalid FPR key' }
                $lookup.Add([Text.Encoding]::UTF8.GetString($reader.ReadBytes($length)), $row)
            }
            for ($c = 0; $c -lt $Width; $c++) {
                $value = $reader.ReadSingle()
                if (![float]::IsFinite($value)) { throw 'Invalid FPR value' }
                $weights[$row * $Width + $c] = $value
            }
            if ($row) { $support[$row] = $reader.ReadInt32() }
        }
        if ($reader.BaseStream.Position -ne $reader.BaseStream.Length) { throw 'Trailing FPR bytes' }
        [pscustomobject]@{ Lookup = $lookup; Weights = $weights; Support = $support }
    } finally { $reader.Dispose() }
}

# Decode resource labels once. Group zero is the all-missing fallback.
function New-StudentIndex($Context, $Duration, $Motion) {
    $labels = [Collections.Generic.HashSet[string]]::new($Context.Keys, [StringComparer]::Ordinal)
    $labels.UnionWith($Duration.Lookup.Keys)
    foreach ($name in $Motion.Lookup.Keys) {
        $slash = $name.IndexOf('/')
        if ($slash -ge 0) { $null = $labels.Add($name.Substring($slash + 1)) }
    }
    $slots = @{bias=1; position=2; end=3; start=4; logextent=5}
    $offsets = @{-4=6; -3=8; -2=10; -1=12; 1=14; 2=16; 3=18; 4=20}
    $byId = [Collections.Generic.Dictionary[int,string]]::new()
    foreach ($name in $labels) {
        $parts = $name.Split(':')
        $a = $b = 0
        switch -CaseSensitive ($parts[0]) {
            'center' { $slot = 0; $b = 1 + [int]$parts[1] }
            'offset' { $slot = $offsets[[int]$parts[1]]; $b = 1 + [int]$parts[2] }
            'pair' {
                $slot = $offsets[[int]$parts[1]]
                if ($null -ne $slot) { $slot++ }
                $a = 1 + [int]$parts[2]
                $b = 1 + [int]$parts[3]
            }
            'triple' {
                $slot = 23 + [int]$parts[1]
                $a = 1 + [int]$parts[2]
                $b = 1 + [int]$parts[3]
            }
            default { $slot = $slots[$name] }
        }
        if ($null -eq $slot -or $slot -lt 0 -or $slot -gt 278 -or
            $a -lt 0 -or $a -gt 256 -or $b -lt 0 -or $b -gt 256) { throw "Invalid coordinate $name" }
        $byId.Add($slot * 66049 + $a * 257 + $b, $name)
    }
    [int[]] $keys = $byId.Keys
    [Array]::Sort($keys)
    $bindings = [int[]]::new(5 * ($keys.Length + 1))
    [Array]::Fill[int]($bindings, -1)
    $motionRows = $Motion.Lookup
    $durationRows = $Duration.Lookup
    $i = 5
    foreach ($id in $keys) {
        $name = $byId[$id]
        if ($Context.ContainsKey($name)) { $bindings[$i] = $Context[$name] }
        if ($durationRows.ContainsKey($name)) { $bindings[$i+1] = $durationRows[$name] }
        if ($motionRows.ContainsKey("token/$name")) { $bindings[$i+2] = $motionRows["token/$name"] }
        if ($name -cmatch '^(center:|pair:-?1:|triple:)') {
            if ($motionRows.ContainsKey("phase/$name")) { $bindings[$i+3] = $motionRows["phase/$name"] }
            if ($motionRows.ContainsKey("phase2/$name")) { $bindings[$i+4] = $motionRows["phase2/$name"] }
        }
        $i += 5
    }
    $fixed = [int[]]::new(8 + 256 * 16)
    [Array]::Fill[int]($fixed, -1)
    $i = 0
    foreach ($name in 'bias','phase','phase2','logdur','position','starttick','endtick','parity') {
        if ($motionRows.ContainsKey($name)) { $fixed[$i] = $motionRows[$name] }
        $i++
    }
    $prefixes = 'lag:-16','lag:-8','lag:-4','lag:-2','lag:-1','lag:0','lag:1','lag:2','lag:4','lag:8','lag:16',
        'dur:-1','dur:0','dur:1','elapsed','remaining'
    for ($center = 0; $center -lt 256; $center++) {
        foreach ($prefix in $prefixes) {
            $name = "${prefix}:$center"
            if ($motionRows.ContainsKey($name)) { $fixed[$i] = $motionRows[$name] }
            $i++
        }
    }
    [pscustomobject]@{ Keys = $keys; Bindings = $bindings; Fixed = $fixed }
}

function Open-HeartStream([Reflection.Assembly] $Package, [string] $Name) {
    $stream = $Package.GetManifestResourceStream($Name)
    if ($stream) { return $stream }
    $stream = $Package.GetManifestResourceStream("$Name.br")
    if (!$stream) { throw "Missing resource $Name" }
    $decoder = [IO.Compression.BrotliStream]::new($stream, [IO.Compression.CompressionMode]::Decompress)
    $plain = [IO.MemoryStream]::new()
    try { $decoder.CopyTo($plain) } finally { $decoder.Dispose() }
    $plain.Position = 0
    return $plain
}

function Open-StudentHeart([Reflection.Assembly] $Package) {
    $reader = [IO.BinaryReader]::new((Open-HeartStream $Package 'Context'))
    try {
        $reader.BaseStream.Position = 12
        $lookup = [Collections.Generic.Dictionary[string,int]]::new([StringComparer]::Ordinal)
        $coefficients = [float[]]::new(7605 * 1024)
        for ($row = 0; $row -le 7604; $row++) {
            if ($row) {
                $key = [Text.Encoding]::UTF8.GetString($reader.ReadBytes($reader.ReadInt32()))
                $lookup.Add($key, $row)
            }
            [Buffer]::BlockCopy($reader.ReadBytes(4096), 0, $coefficients, $row * 4096, 4096)
        }
    } finally { $reader.Dispose() }

    $reader = [IO.BinaryReader]::new((Open-HeartStream $Package 'Field'))
    try {
        $reader.BaseStream.Position = 16
        $mean = Read-StudentVector $reader.ReadBytes(10304)
        $scale = Read-StudentVector $reader.ReadBytes(10304)
        $bias = Read-StudentVector $reader.ReadBytes(2048)
        $indices = Read-StudentVector $reader.ReadBytes(262144) ([int])
        $weights = Read-StudentVector $reader.ReadBytes(262144)
    } finally { $reader.Dispose() }
    $duration = Read-StudentProsodyTable (Open-HeartStream $Package 'Duration') 1
    $motion = Read-StudentProsodyTable (Open-HeartStream $Package 'Motion') 2
    $calibration = $null
    if ($Package.GetManifestResourceNames() -ccontains 'HeartCalibration.f32') {
        $calibration = Read-StudentVector (Read-HeartResource $Package 'HeartCalibration.f32')
    }
    [pscustomobject]@{
        Calibration = $calibration
        Context = $lookup
        Coefficients = $coefficients
        Mean = $mean
        Scale = $scale
        Bias = $bias
        Indices = $indices
        Weights = $weights
        Duration = $duration
        Motion = $motion
        Index = New-StudentIndex $lookup $duration $motion
    }
}

function Read-HeartResource([Reflection.Assembly] $Package, [string] $Name) {
    $stream = Open-HeartStream $Package $Name
    try {
        $bytes = [byte[]]::new($stream.Length)
        $stream.ReadExactly($bytes, 0, $bytes.Length)
        return ,$bytes
    } finally { $stream.Dispose() }
}

# Load an assembly PSC compiled, with its long methods marked for full optimization. PSC cannot ask for that yet. Without it .NET
# runs each new method in a slow first form and puts off the fast one while anything else is still being compiled, so several busy
# workers stay in the slow form for whole chapters. Only the mark in the copy in memory changes: no instruction does.
# .NET treats every load from bytes as another assembly and compiles it again, so all runspaces of a process share one load, found by
# its content. A kernel shared this way may not keep changing state in static fields.
function Import-StudentKernel([byte[]] $Bytes, [bool] $Full = $true) {
    $process = [AppDomain]::CurrentDomain; $key = "Kokoroku.Kernel.$Full.$([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes)))"
    [Threading.Monitor]::Enter($process)
    try {
        $assembly = $process.GetData($key)
        if ($null -eq $assembly) { $assembly = [Reflection.Assembly]::Load(($Full ? (Set-StudentKernelMarks $Bytes) : $Bytes)); $process.SetData($key, $assembly) }
    } finally { [Threading.Monitor]::Exit($process) }
    $assembly
}
function Set-StudentKernelMarks([byte[]] $Bytes) {
    if (!('Reflection.Metadata.PEReaderExtensions' -as [type])) { return , $Bytes }
    $image = [byte[]]$Bytes.Clone(); $file = [Reflection.PortableExecutable.PEReader]::new([IO.MemoryStream]::new($Bytes, $false))
    try {
        $reader = [Reflection.Metadata.PEReaderExtensions]::GetMetadataReader($file); $methods = [Reflection.Metadata.Ecma335.TableIndex]::MethodDef
        $first = $file.PEHeaders.MetadataStartOffset + [Reflection.Metadata.Ecma335.MetadataReaderExtensions]::GetTableMetadataOffset($reader, $methods)
        $size = [Reflection.Metadata.Ecma335.MetadataReaderExtensions]::GetTableRowSize($reader, $methods)
        for ($i = 0; $i -lt $reader.MethodDefinitions.Count; $i++) {
            # A row starts with the body's address and then the implementation flags, where 512 is AggressiveOptimization.
            $row = $first + $size * $i; $body = [BitConverter]::ToInt32($image, $row)
            if ($body -and [Reflection.Metadata.PEReaderExtensions]::GetMethodBody($file, $body).Size -ge 256) { $image[$row + 5] = $image[$row + 5] -bor 2 }
        }
    } finally { $file.Dispose() }
    , $image
}

function Open-StudentPronunciation([Reflection.Assembly] $Package) {
    # Most of its long methods run a few times at the start, where compiling them in full costs more than it saves.
    $assembly = Import-StudentKernel (Read-HeartResource $Package 'Phonemizer.dll') $false
    $phonics = $assembly.GetType('CorePhonics', $true)
    $flags = [Reflection.BindingFlags]'Public,NonPublic,Static'
    # The statistics and the small tables are static: fill them once, before any runspace speaks. After that they are only read.
    [Threading.Monitor]::Enter($assembly)
    try { if (!$phonics.GetField('Loaded', $flags).GetValue($null)) {
        foreach ($name in 'Weak', 'Strong', 'Letters', 'Units', 'Abbreviations') { $null = $assembly.GetType('CorePolish', $true).GetMethod($name, $flags).Invoke($null, $null) }
        $null = $assembly.GetType('CoreDriver', $true).GetMethod('Corrections', $flags).Invoke($null, $null)
        $statistics = [Text.Encoding]::UTF8.GetString((Read-HeartResource $Package 'PhonicsStatistics.txt')).TrimStart([char]0xFEFF)
        $null = $phonics.GetMethod('LoadStatistics').Invoke($null, [object[]]@($statistics))
        if (!$phonics.GetField('Loaded', $flags).GetValue($null)) { throw 'Phonics statistics unavailable' }
    } } finally { [Threading.Monitor]::Exit($assembly) }
    [pscustomobject]@{
        Pronounce = $assembly.GetType('CoreDriver', $true).GetMethod('Run').CreateDelegate([Func[string,object]])
        Vocab = ([Text.Encoding]::UTF8.GetString((Read-HeartResource $Package 'config.json')) | ConvertFrom-Json -AsHashtable).vocab
        Styles = Read-StudentVector (Read-HeartResource $Package 'HeartStyle.bin')
    }
}

function ConvertTo-StudentHeartInput([type] $Kernel, $Model, $Frontend, [string] $Sentence, [long[]] $Timing, [float[]] $VoiceStyle) {
    if ($null -ne $Timing) { $stamp = [Diagnostics.Stopwatch]::GetTimestamp() }
    $pronunciation = $Frontend.Pronounce.Invoke($Sentence)
    if ($null -ne $Timing) { $Timing[0] += [Diagnostics.Stopwatch]::GetTimestamp() - $stamp }
    $phones = [string]$pronunciation.KokoroPhones
    if (!$pronunciation.Complete -or !$phones -or $phones.Length -gt 510) { throw 'FAIL_PHONEMIZER' }
    $tokens = [int[]]::new($phones.Length + 2)
    for ($i = 0; $i -lt $phones.Length; $i++) {
        $symbol = [string]$phones[$i]
        if (!$Frontend.Vocab.Contains($symbol)) { throw "FAIL_UNKNOWN_TOKEN $symbol" }
        $tokens[$i + 1] = $Frontend.Vocab[$symbol]
    }
    $result = Invoke-StudentHeart $Kernel $Model $tokens $Timing
    $style = [float[]]::new(128)
    if ($null -eq $VoiceStyle) { $VoiceStyle = $Frontend.Styles }
    [Array]::Copy($VoiceStyle, 128 * ($phones.Length - 1), $style, 0, 128)
    $result | Add-Member -NotePropertyName Style -NotePropertyValue $style
    return $result
}

function Invoke-StudentHeart([type] $Kernel, $Model, [int[]] $Tokens, [long[]] $Timing) {
    if ($Tokens.Length -lt 2 -or $Tokens.Length -gt 512 -or $Tokens[0] -ne 0 -or $Tokens[-1] -ne 0) {
        throw 'Invalid padded tokens'
    }
    $count = $Tokens.Length
    $rows = [int[]]::new(23 * $count)
    $durationRows = [int[]]::new(23 * $count)
    $motionRows = [int[]]::new(8 + 85 * $count)
    $values = [double[]]::new(23 * $count)
    $factors = [float[]]::new(23 * $count)
    $unsupported = [int[]]::new($count)
    $index = $Model.Index
    if ($null -ne $Timing) { $stamp = [Diagnostics.Stopwatch]::GetTimestamp() }
    $weak = $Kernel::Resolve($Tokens, $index.Keys, $index.Bindings, $index.Fixed, $Model.Duration.Support,
        $rows, $durationRows, $motionRows, $values, $factors, $unsupported)
    if ($null -ne $Timing) { $Timing[1] += [Diagnostics.Stopwatch]::GetTimestamp() - $stamp }
    if ($weak -lt 0) {
        $i = -1 - $weak
        throw "FAIL_INSUFFICIENT_DATA at token $i (center $($Tokens[$i]))"
    }
    [Array]::Resize[int]([ref]$unsupported, $weak)
    if ($null -ne $Timing) { $stamp = [Diagnostics.Stopwatch]::GetTimestamp() }
    $durations = $Kernel::Duration($durationRows, $values, $Model.Duration.Weights)
    $curves = $Kernel::Motion($durations, $values, $motionRows, $Model.Motion.Weights)
    if ($null -ne $Timing) { $Timing[2] += [Diagnostics.Stopwatch]::GetTimestamp() - $stamp }
    if ($null -ne $Model.Calibration) { $Kernel::Calibrate($curves, $Model.Calibration) }

    $ticks = [int]($curves.Length / 2)
    $pitch = [float[]]::new($ticks)
    $noise = [float[]]::new($ticks)
    [Array]::Copy($curves, 0, $pitch, 0, $ticks)
    [Array]::Copy($curves, $ticks, $noise, 0, $ticks)
    if ($null -ne $Timing) { $stamp = [Diagnostics.Stopwatch]::GetTimestamp() }
    $context = $Kernel::Encode($rows, $factors, $Model.Coefficients)
    if ($null -ne $Timing) {
        $Timing[3] += [Diagnostics.Stopwatch]::GetTimestamp() - $stamp
        $stamp = [Diagnostics.Stopwatch]::GetTimestamp()
    }
    $field = $Kernel::Predict($Tokens, $durations, $context, $pitch, $noise, $Model.Mean, $Model.Scale,
        $Model.Bias, $Model.Indices, $Model.Weights)
    if ($null -ne $Timing) { $Timing[4] += [Diagnostics.Stopwatch]::GetTimestamp() - $stamp }
    [pscustomobject]@{
        Durations = $durations
        F0 = $pitch
        N = $noise
        Field = $field
        Status = $unsupported.Count ? 'PROVISIONAL_CONTEXT_BACKOFF' : 'PROVISIONAL_SUPPORTED'
        Unsupported = $unsupported
    }
}
# FP32 Heart field, FSP1. Context is token-major with 512 text and 512 duration channels.
class StudentAcousticField {
    # SM8550 lighthouse ABI, 942 frames. Write disjoint frame ranges into
    # one reusable buffer. Halfword tiles and Q16 pitch are little endian.
    static [void] PackHeart([float[]] $field, [float[]] $pitch, [double[]] $scales, [byte[]] $target, [int] $start) {
        [int] $n = $pitch.Length
        if ($n -lt 1 -or $n -gt 942 -or $start -lt 0 -or $start -gt 942 - $n -or
            $field.Length -ne 512 * $n -or $scales.Length -ne 512 -or $target.Length -ne 1552128) {
            throw [ArgumentException]::new('Invalid Heart generator frame range.')
        }
        for ($c = 0; $c -lt 512; $c++) {
            [double] $scale = $scales[$c]
            if ($scale -le 0.0) { throw [ArgumentException]::new('Invalid channel scale.') }
            [int] $column = ($c -shr 5) * 2048 + 4 * ($c -band 31)
            for ($i = 0; $i -lt $n; $i++) {
                [int] $t = $start + $i
                [int] $at = ($t -shr 5) * 32768 + $column + 64 * ($t -band 30) + 2 * ($t -band 1)
                [int] $q = 32768 + [Math]::Clamp([int][Math]::Round([double]$field[$c * $n + $i] / $scale), -32767, 32767)
                $target[$at] = [byte]($q -band 255)
                $target[$at + 1] = [byte]($q -shr 8)
            }
        }
        for ($i = 0; $i -lt $n; $i++) {
            [int] $hz = [int][Math]::Round([double]$pitch[$i] * 65536.0)
            [int] $offset = 983040 + 4 * ($start + $i)
            for ($k = 0; $k -lt 4; $k++) {
                $target[$offset + $k] = [byte](($hz -shr (8 * $k)) -band 255)
            }
        }
    }

    # Optional Heart residual curves, 128 FP32 knots per channel. Modify only
    # the native-clock motion output, before field prediction. N stays signed.
    static [void] Calibrate([float[]] $curves, [float[]] $knots) {
        if ($knots.Length -ne 256 -or $curves.Length % 2 -ne 0) {
            throw [ArgumentException]::new('Invalid calibration extent.')
        }
        [int] $ticks = [int]($curves.Length / 2)
        for ($channel = 0; $channel -lt 2; $channel++) {
            [double] $step = 20.0
            if ($channel -eq 1) { $step = 0.5 }
            for ($t = 0; $t -lt $ticks; $t++) {
                [int] $i = $channel * $ticks + $t
                [double] $v = $curves[$i]
                [double] $u = [Math]::Clamp(48.0 + $v / $step, 0.0, 126.0)
                [int] $bin = [int][Math]::Floor($u)
                [double] $f = $u - $bin
                $bin += 128 * $channel
                $curves[$i] = [float]($v + (1.0 - $f) * $knots[$bin] + $f * $knots[$bin + 1])
            }
        }
    }

    # Packed key = slot * 257^2 + (a+1)*257 + b+1. Triple slots start
    # at 22 + (left+1). Zero in either digit represents a boundary.
    # Each sorted key binds context, duration, token, phase and phase2.
    # Outputs must be distinct. Return weak triple count or -(bad center index+1).
    static [int] Resolve([int[]] $tokens, [int[]] $keys, [int[]] $bindings,
        [int[]] $fixedRows, [int[]] $support, [int[]] $rows, [int[]] $durationRows,
        [int[]] $motionRows, [double[]] $values, [float[]] $factors, [int[]] $weak) {
        [int] $count = $tokens.Length
        for ($i = 0; $i -lt $count; $i++) {
            if ($tokens[$i] -lt 0 -or $tokens[$i] -gt 255) { return -1 - $i }
        }
        for ($j = 0; $j -lt 8; $j++) { $motionRows[$j] = $fixedRows[$j] }
        [int[]] $ids = [int[]]::new(23)
        for ($j = 1; $j -le 5; $j++) { $ids[$j] = $j * 66049 }
        [int[]] $offsets = @(-4,-3,-2,-1,1,2,3,4)
        [double] $extent = [Math]::Log(1.0 + $count) / 5.0
        [int] $missing = 0
        for ($i = 0; $i -lt $count; $i++) {
            [int] $center = $tokens[$i]
            [int] $base = $i * 23
            [int] $block = 8 + $i * 85
            $ids[0] = $center + 1
            $values[$base] = 2.0
            $values[$base + 1] = 1.0
            $values[$base + 2] = [double]$i / ($count - 1)
            $values[$base + 3] = 1.0 / ($count - $i)
            $values[$base + 4] = 1.0 / ($i + 1)
            $values[$base + 5] = $extent
            for ($j = 0; $j -lt 8; $j++) {
                [int] $slot = 6 + 2 * $j
                [int] $pos = $i + $offsets[$j]
                [int] $digit = 0
                if ($pos -ge 0 -and $pos -lt $count) { $digit = $tokens[$pos] + 1 }
                $ids[$slot] = $slot * 66049 + $digit
                $ids[$slot + 1] = $ids[$slot] + 66049 + ($center + 1) * 257
                $values[$base + $slot] = 1.0 / [Math]::Sqrt([double][Math]::Abs($offsets[$j]))
                $values[$base + $slot + 1] = $values[$base + $slot]
            }
            [int] $left = 0
            [int] $right = 0
            if ($i -gt 0) { $left = $tokens[$i - 1] + 1 }
            if ($i + 1 -lt $count) { $right = $tokens[$i + 1] + 1 }
            $ids[22] = (22 + $left) * 66049 + ($center + 1) * 257 + $right
            $values[$base + 22] = 1.0
            for ($j = 0; $j -lt 23; $j++) {
                [int] $lo = 0
                [int] $hi = $keys.Length
                while ($lo -lt $hi) {
                    [int] $mid = ($lo + $hi) -shr 1
                    if ($keys[$mid] -lt $ids[$j]) { $lo = $mid + 1 } else { $hi = $mid }
                }
                [int] $src = 0
                if ($lo -lt $keys.Length -and $keys[$lo] -eq $ids[$j]) { $src = 5 * ($lo + 1) }
                $rows[$base + $j] = $bindings[$src]
                $durationRows[$base + $j] = $bindings[$src + 1]
                $factors[$base + $j] = [float]$values[$base + $j]
                for ($k = 0; $k -lt 3; $k++) {
                    $motionRows[$block + 3 * $j + $k] = $bindings[$src + 2 + $k]
                }
            }
            [int] $row = $durationRows[$base]
            if ($row -lt 0 -or $support[$row] -lt 3) { return -1 - $i }
            $row = $durationRows[$base + 22]
            if ($row -lt 0 -or $support[$row] -lt 3) {
                $weak[$missing] = $i
                $missing++
            }
            for ($j = 0; $j -lt 16; $j++) {
                $motionRows[$block + 69 + $j] = $fixedRows[8 + 16 * $center + $j]
            }
        }
        return $missing
    }

    # FPR1 row zero holds the intercept. Missing coordinates resolve to -1.
    static [int[]] Duration([int[]] $rows, [double[]] $factors, [float[]] $weights) {
        if ($rows.Length -ne $factors.Length -or $rows.Length % 23 -ne 0 -or
            $rows.Length -lt 46 -or $rows.Length -gt 512 * 23) {
            throw [ArgumentException]::new('Invalid duration coordinates.')
        }
        [int[]] $result = [int[]]::new([int]($rows.Length / 23))
        for ($i = 0; $i -lt $result.Length; $i++) {
            [double] $sum = $weights[0]
            for ($j = 23 * $i; $j -lt 23 * ($i + 1); $j++) {
                if ($rows[$j] -ge 0) { $sum += [double]$weights[$rows[$j]] * $factors[$j] }
            }
            $result[$i] = [int][Math]::Clamp([Math]::Round([Math]::Exp($sum)), 1.0, 50.0)
        }
        return $result
    }

    # Each motion coordinate addresses an interleaved FP32 (pitch, signed N) pair.
    # Keep binary64 accumulation in acquisition order, then emit channel-major FP32.
    static [float[]] Motion([int[]] $durations, [double[]] $factors, [int[]] $rows, [float[]] $weights) {
        [int] $count = $durations.Length
        if ($count -lt 2 -or $count -gt 512 -or $factors.Length -ne 23 * $count -or
            $rows.Length -ne 8 + 85 * $count -or $weights.Length -lt 2 -or $weights.Length % 2 -ne 0) {
            throw [ArgumentException]::new('Invalid motion coordinates.')
        }
        [int[]] $starts = [int[]]::new($count + 1)
        for ($i = 0; $i -lt $count; $i++) {
            if ($durations[$i] -lt 1 -or $durations[$i] -gt 50) { throw [ArgumentException]::new('Invalid duration.') }
            $starts[$i + 1] = $starts[$i] + 2 * $durations[$i]
        }
        [int] $ticks = $starts[$count]
        [int[]] $owner = [int[]]::new($ticks)
        for ($i = 0; $i -lt $count; $i++) {
            for ($t = $starts[$i]; $t -lt $starts[$i + 1]; $t++) { $owner[$t] = $i }
        }
        [int[]] $lags = @(-16,-8,-4,-2,-1,0,1,2,4,8,16)
        [float[]] $result = [float[]]::new(2 * $ticks)
        [double[]] $values = [double[]]::new(8)
        $values[0] = 1
        for ($t = 0; $t -lt $ticks; $t++) {
            $i = $owner[$t]
            [int] $block = 8 + 85 * $i
            [double] $phase = 2.0 * (($t - $starts[$i] + 0.5) / (2 * $durations[$i])) - 1.0
            $values[1] = $phase
            $values[2] = $phase * $phase
            $values[3] = [Math]::Log(1.0 + $durations[$i])
            $values[4] = [double]$t / ($ticks - 1)
            $values[5] = 1.0 / ($t + 1)
            $values[6] = 1.0 / ($ticks - $t)
            $values[7] = $t % 2
            for ($channel = 0; $channel -lt 2; $channel++) {
                [double] $sum = $weights[$channel]
                for ($j = 0; $j -lt 8; $j++) {
                    if ($rows[$j] -ge 0) { $sum += [double]$weights[2 * $rows[$j] + $channel] * $values[$j] }
                }
                for ($j = 0; $j -lt 23; $j++) {
                    [double] $factor = $factors[23 * $i + $j]
                    [int] $key = $block + 3 * $j
                    if ($rows[$key] -ge 0) { $sum += [double]$weights[2 * $rows[$key] + $channel] * $factor }
                    if ($rows[$key + 1] -ge 0) {
                        $sum += [double]$weights[2 * $rows[$key + 1] + $channel] * ($factor * $phase)
                    }
                    if ($rows[$key + 2] -ge 0) {
                        $sum += [double]$weights[2 * $rows[$key + 2] + $channel] * ($factor * (1.5 * $phase * $phase - 0.5))
                    }
                }
                for ($j = 0; $j -lt 11; $j++) {
                    [int] $neighbor = $owner[[Math]::Clamp($t + $lags[$j], 0, $ticks - 1)]
                    [int] $row = $rows[8 + 85 * $neighbor + 69 + $j]
                    if ($row -ge 0) { $sum += $weights[2 * $row + $channel] }
                }
                for ($j = -1; $j -le 1; $j++) {
                    $neighbor = $i + $j
                    if ($neighbor -lt 0 -or $neighbor -ge $count) { continue }
                    $row = $rows[8 + 85 * $neighbor + 81 + $j]
                    if ($row -ge 0) { $sum += [double]$weights[2 * $row + $channel] * [Math]::Log(1.0 + $durations[$neighbor]) }
                }
                $row = $rows[$block + 83]
                if ($row -ge 0) { $sum += [double]$weights[2 * $row + $channel] * [Math]::Log(1.0 + $t - $starts[$i]) }
                $row = $rows[$block + 84]
                if ($row -ge 0) { $sum += [double]$weights[2 * $row + $channel] * [Math]::Log([double]($starts[$i + 1] - $t)) }
                $result[$channel * $ticks + $t] = [float]$sum
            }
        }
        return $result
    }

    # Each token has six general features, eight offset/pair pairs and one triple.
    # The loader resolves missing keys to -1 and stores the bias in row zero.
    static [float[]] Encode([int[]] $rows, [float[]] $factors, [float[]] $coefficients) {
        if ($rows.Length -ne $factors.Length -or $rows.Length % 23 -ne 0 -or
            $rows.Length -lt 23 -or $rows.Length -gt 512 * 23 -or $coefficients.Length % 1024 -ne 0) {
            throw [ArgumentException]::new('Invalid context coordinates.')
        }
        [int] $count = [int]($rows.Length / 23)
        [float[]] $context = [float[]]::new($count * 1024)
        [double[]] $sum = [double[]]::new(1024)
        for ($i = 0; $i -lt $count; $i++) {
            for ($c = 0; $c -lt 1024; $c++) { $sum[$c] = $coefficients[$c] }
            for ($j = $i * 23; $j -lt ($i + 1) * 23; $j++) {
                if ($rows[$j] -eq -1) { continue }
                if ($rows[$j] -lt 1 -or $rows[$j] -ge $coefficients.Length / 1024) {
                    throw [ArgumentException]::new('Invalid context row.')
                }
                [int] $offset = $rows[$j] * 1024
                for ($c = 0; $c -lt 1024; $c++) {
                    $sum[$c] += [double]$factors[$j] * $coefficients[$offset + $c]
                }
            }
            for ($c = 0; $c -lt 1024; $c++) { $context[$i * 1024 + $c] = [float]$sum[$c] }
        }
        return $context
    }

    static [float[]] Predict([int[]] $tokens, [int[]] $durations, [float[]] $context,
        [float[]] $pitch, [float[]] $noise, [float[]] $mean, [float[]] $scale,
        [float[]] $bias, [int[]] $indices, [float[]] $weights) {
        [int] $count = $tokens.Length
        [int] $ticks = $pitch.Length
        if ($count -lt 1 -or $count -gt 512 -or $durations.Length -ne $count -or
            $context.Length -ne 1024 * $count -or $noise.Length -ne $ticks -or
            $mean.Length -ne 2576 -or $scale.Length -ne 2576 -or $bias.Length -ne 512 -or
            $indices.Length -ne 65536 -or $weights.Length -ne 65536) {
            throw [ArgumentException]::new('Invalid Heart field dimensions.')
        }
        [int] $extent = 0
        for ($i = 0; $i -lt $count; $i++) {
            if ($tokens[$i] -lt 0 -or $tokens[$i] -ge 256 -or $durations[$i] -lt 1 -or $durations[$i] -gt 50) {
                throw [ArgumentException]::new('Invalid token or duration.')
            }
            $extent += 2 * $durations[$i]
        }
        if ($extent -ne $ticks) { throw [ArgumentException]::new('Heart field clock mismatch.') }

        [int[]] $owner = [int[]]::new($ticks)
        [int] $start = 0
        for ($i = 0; $i -lt $count; $i++) {
            [int] $end = $start + 2 * $durations[$i]
            for ($t = $start; $t -lt $end; $t++) { $owner[$t] = $i }
            $start = $end
        }

        # Reuse a single tick. Normalize separately to preserve both FP32 roundings.
        [float[]] $row = [float[]]::new(2576)
        [float[]] $normalized = [float[]]::new(2576)
        [float[]] $field = [float[]]::new(512 * $ticks)
        $start = 0
        for ($t = 0; $t -lt $ticks; $t++) {
            $i = $owner[$t]
            if ($t -gt 0 -and $owner[$t - 1] -ne $i) { $start = $t }
            [double] $phase = ($t - $start + 0.5) / (2 * $durations[$i])
            [int] $left = [Math]::Max(0, $t - 4)
            [int] $right = [Math]::Min($ticks - 1, $t + 4)
            [int] $previous = [Math]::Max(0, $t - 1)
            [int] $next = [Math]::Min($ticks - 1, $t + 1)
            $row[$tokens[$i]] = 1
            $row[256 + $tokens[$i]] = [float]($phase - 0.5)
            $row[512] = [float]$phase
            $row[513] = [float]($phase * $phase)
            $row[514] = [float]($phase * $phase * $phase)
            $row[515] = [float][Math]::Log(1.0 + $durations[$i])
            $row[516] = $pitch[$t]
            $row[517] = $noise[$t]
            $row[518] = $pitch[$previous] - $pitch[$t]
            $row[519] = $noise[$previous] - $noise[$t]
            $row[520] = $pitch[$next] - $pitch[$t]
            $row[521] = $noise[$next] - $noise[$t]
            $row[522] = $pitch[$left] - $pitch[$t]
            $row[523] = $noise[$left] - $noise[$t]
            $row[524] = $pitch[$right] - $pitch[$t]
            $row[525] = $noise[$right] - $noise[$t]
            $row[526] = [float]([double]$t / ($ticks - 1))
            $row[527] = $t % 2
            for ($c = 0; $c -lt 512; $c++) {
                [float] $current = $context[$i * 1024 + $c]
                $row[528 + $c] = $current
                $row[1040 + $c] = $context[$i * 1024 + 512 + $c]
                $row[1552 + $c] = $context[$owner[$left] * 1024 + $c] - $current
                $row[2064 + $c] = $context[$owner[$right] * 1024 + $c] - $current
            }
            # Vector<float> uses 128-bit lanes on ARM64 with hardware SIMD.
            # Preserve FP32 subtract then divide, and the ordered FP64 reduction below.
            [int] $width = [System.Numerics.Vector[float]]::Count
            for ($j = 0; $j -le 2576 - $width; $j += $width) {
                [System.Numerics.Vector[float]] $v = [System.Numerics.Vector[float]]::new($row,$j)
                [System.Numerics.Vector[float]] $m = [System.Numerics.Vector[float]]::new($mean,$j)
                [System.Numerics.Vector[float]] $s = [System.Numerics.Vector[float]]::new($scale,$j)
                [System.Numerics.Vector[float]] $d = [System.Numerics.Vector[float]]::op_Subtraction($v,$m)
                [System.Numerics.Vector[float]] $result = [System.Numerics.Vector[float]]::op_Division($d,$s)
                $result.CopyTo($normalized,$j)
            }
            for (; $j -lt 2576; $j++) {
                $normalized[$j] = [float]($row[$j] - $mean[$j]) / $scale[$j]
            }
            for ($c = 0; $c -lt 512; $c++) {
                [double] $sum = $bias[$c]
                for ($j = 128 * $c; $j -lt 128 * ($c + 1); $j++) {
                    $sum += [double]$weights[$j] * $normalized[$indices[$j]]
                }
                $field[$c * $ticks + $t] = [float]$sum
            }
            $row[$tokens[$i]] = 0
            $row[256 + $tokens[$i]] = 0
        }
        return $field
    }
}

# BEGIN TIMING CANDIDATE
# Articulation and silence acquired from text relationships, in place of the shipping duration table.
# The shipping operations above do not call it. Pins and applicability are in student/percepts/HeartTiming.psd1.

# StudentTiming/1, as ProceduralLearning froze it. Keys of each relationship are sorted.
function Read-StudentTimingTable([byte[]] $Bytes) {
    $reader = [IO.BinaryReader]::new([IO.MemoryStream]::new($Bytes, $false))
    try {
        if ($reader.ReadString() -cne 'StudentTiming/1') { throw 'Invalid timing signature' }
        $evidence = $reader.ReadString(); $alphabet = $reader.ReadString()
        $quietBelow = $reader.ReadDouble(); $limit = $reader.ReadDouble()
        $size = $alphabet.Length + 1
        $extents = [int[]](@($size) * 9 + @(8, 8, 4, 5, 5, 3, 3, 9, 7, 7, 13) + @($size) * 3 + @(8, 13, 8, 8, 3, 4, $size))
        $bias = [float[]]::new(2)
        $program = [Collections.Generic.List[int]]::new(); $keys = [Collections.Generic.List[int]]::new(); $effects = [Collections.Generic.List[float]]::new()
        foreach ($quantity in 0, 1) {
            $bias[$quantity] = [float]$reader.ReadDouble()
            for ($left = $reader.ReadInt32(); $left -gt 0; $left--) {
                $places = [int[]]$reader.ReadString().Split(',')
                if ($places.Length -gt 4) { throw 'Invalid timing relationship' }
                $count = $reader.ReadInt32(); $last = -1
                $program.AddRange([int[]]@($quantity, $keys.Count, ($keys.Count + $count), $places.Length))
                for ($j = 0; $j -lt 4; $j++) { $program.Add($j -lt $places.Length ? $places[$j] : -1) }
                for ($k = 0; $k -lt $count; $k++) {
                    $key = $reader.ReadInt32(); $effect = $reader.ReadSingle(); $null = $reader.ReadSingle()
                    if ($key -le $last -or ![float]::IsFinite($effect)) { throw 'Invalid timing entry' }
                    $last = $key; $keys.Add($key); $effects.Add($effect)
                }
            }
        }
        if ($reader.BaseStream.Position -ne $reader.BaseStream.Length) { throw 'Trailing timing bytes' }
    } finally { $reader.Dispose() }
    $symbols = [Collections.Generic.Dictionary[char, int]]::new(); $kinds = [int[]]::new($size)
    foreach ($symbol in $alphabet.ToCharArray()) {
        $symbols[$symbol] = $symbols.Count + 1
        $kinds[$symbols.Count] = if ($symbol -ceq [char]' ') { 1 } elseif ($symbol -ceq [char]'"') { 8 } elseif (',.;:!?—…"()“”'.Contains($symbol)) { 2 }
            elseif ('AIOWYɑɔəæɛɜɪiʊuʌɐᵻaeoɚ'.Contains($symbol)) { 3 } elseif ($symbol -ceq [char]'ˈ') { 4 }
            elseif ($symbol -ceq [char]'ˌ') { 5 } elseif ('^$'.Contains($symbol)) { 7 } else { 6 }
    }
    [pscustomobject]@{
        Evidence = $evidence; QuietBelow = $quietBelow; Limit = $limit; Symbols = $symbols; Kinds = $kinds; Extents = $extents
        Bias = $bias; Program = $program.ToArray(); Keys = $keys.ToArray(); Effects = $effects.ToArray()
    }
}

# Durations of a padded phone string, and the silence of each symbol. A symbol that the evidence never held is refused.
function Get-StudentTiming([type] $Kernel, $Table, [string] $Phones) {
    $text = "^$Phones`$"; $count = $text.Length
    $symbols = [int[]]::new($count); $found = 0
    for ($i = 0; $i -lt $count; $i++) {
        if (!$Table.Symbols.TryGetValue($text[$i], [ref]$found)) {
            throw "FAIL_INSUFFICIENT_DATA at token $i (symbol $($text[$i])): no acquired timing"
        }
        $symbols[$i] = $found
    }
    $places = [int[]]::new(30 * $count); $frames = [float[]]::new(2 * $count)
    $durations = [int[]]::new($count); $silent = [int[]]::new($count); $from = [int[]]::new($count)
    $Kernel::Locate($symbols, 0, $count, $Table.Kinds, $places)
    $Kernel::Sum($places, 30, $Table.Extents, $Table.Program, $Table.Keys, $Table.Effects, $Table.Bias, $frames)
    $Kernel::Clock($places, $frames, $durations, $silent, $from)
    [pscustomobject]@{ Frames = $frames; Durations = $durations; SilentTicks = $silent; SilentFrom = $from }
}

# The field's weights made ready once for a model: the constant, whole columns, and every context row multiplied.
function Open-StudentFieldSplit([type] $Kernel, $Model) {
    $steady = [float[]]::new(512); $gains = $Kernel::Scale($Model.Mean, $Model.Scale, $Model.Bias, $Model.Indices, $Model.Weights, $steady)
    $starts = [int[]]::new(1537); $places = [int[]]::new(65536); $values = [float[]]::new(65536)
    $null = $Kernel::Sort($Model.Indices, $gains, $starts, $places, $values)
    [pscustomobject]@{
        Kernel = $Kernel; Steady = $steady; Columns = $Kernel::Columns($Model.Indices, $gains)
        Rows = $Kernel::Gather($Model.Coefficients, [int]($Model.Coefficients.Length / 1024), $starts, $places, $values)
    }
}

# The shipping path with another clock. Pitch, signed N and field are computed on that clock by the shipping kernel.
# Silence also writes the stated silence into N before the field, where its place in the symbol is settled.
# MinimumTexts is the shipping support floor for a symbol. Pitch, N and field keep it, because they still rest on
# the shipping tables. A value under 3 admits symbols with less evidence and reports them in Weak.
# Split (Open-StudentFieldSplit) is the baseline voice: pitch without its jitter, and the field from rows already multiplied.
# Decoder (Open-StudentSmallDecoder) makes the field with a narrow copy of the original decoder instead. Timing, pitch and N stay as they were.
# Curly quotes are read as straight ones and reported in ReadAsStraight. Stock Heart times and voices them alike.
function Invoke-StudentTimingCandidate([type] $Kernel, [type] $TimingKernel, $Model, $Table, $Frontend, [string] $Sentence,
    [switch] $Silence, [ValidateRange(1, 3)][int] $MinimumTexts = 3, $Split, $Decoder, [float[]] $VoiceStyle) {
    $pronunciation = $Frontend.Pronounce.Invoke($Sentence)
    $phones = [string]$pronunciation.KokoroPhones
    if (!$pronunciation.Complete -or !$phones -or $phones.Length -gt 510) { throw 'FAIL_PHONEMIZER' }
    $straight = [int[]]@(for ($i = 0; $i -lt $phones.Length; $i++) { if ('“”'.Contains($phones[$i])) { $i + 1 } })
    $phones = $phones.Replace([char]0x201C, [char]0x22).Replace([char]0x201D, [char]0x22)
    $count = $phones.Length + 2
    $tokens = [int[]]::new($count)
    for ($i = 0; $i -lt $phones.Length; $i++) {
        $symbol = [string]$phones[$i]
        if (!$Frontend.Vocab.Contains($symbol)) { throw "FAIL_UNKNOWN_TOKEN $symbol" }
        $tokens[$i + 1] = $Frontend.Vocab[$symbol]
    }
    $timing = Get-StudentTiming $TimingKernel $Table $phones

    $support = $Model.Duration.Support; $thin = [Collections.Generic.List[int]]::new()
    if ($MinimumTexts -lt 3) {
        $support = [int[]]$support.Clone()
        for ($i = 0; $i -lt $count; $i++) {
            $name = "center:$($tokens[$i])"; $row = 0
            if ($Model.Context.ContainsKey($name) -and $Model.Duration.Lookup.TryGetValue($name, [ref]$row) -and
                $Model.Duration.Support[$row] -ge $MinimumTexts -and $Model.Duration.Support[$row] -lt 3) {
                $support[$row] = 3; $thin.Add($i)
            }
        }
    }
    $rows = [int[]]::new(23 * $count); $durationRows = [int[]]::new(23 * $count); $motionRows = [int[]]::new(8 + 85 * $count)
    $values = [double[]]::new(23 * $count); $factors = [float[]]::new(23 * $count); $unsupported = [int[]]::new($count)
    $index = $Model.Index
    $weak = $Kernel::Resolve($tokens, $index.Keys, $index.Bindings, $index.Fixed, $support,
        $rows, $durationRows, $motionRows, $values, $factors, $unsupported)
    if ($weak -lt 0) {
        $i = -1 - $weak
        throw "FAIL_INSUFFICIENT_DATA at token $i (symbol $($phones[$i - 1])): pitch, energy and field"
    }
    [Array]::Resize[int]([ref]$unsupported, $weak)
    $curves = $Kernel::Motion($timing.Durations, $values, $motionRows, $Model.Motion.Weights)
    if ($null -ne $Model.Calibration) { $Kernel::Calibrate($curves, $Model.Calibration) }
    $ticks = [int]($curves.Length / 2)
    $pitch = [float[]]::new($ticks); $noise = [float[]]::new($ticks)
    [Array]::Copy($curves, 0, $pitch, 0, $ticks); [Array]::Copy($curves, $ticks, $noise, 0, $ticks)
    if ($Silence) { $TimingKernel::Silence($noise, $timing.Durations, $timing.SilentTicks, $timing.SilentFrom, $Table.QuietBelow, -4) }
    if ($Split) { $pitch = $Split.Kernel::Smooth($pitch) }
    if ($Decoder) {
        $field = Invoke-StudentSmallDecoder $Decoder $tokens $timing.Durations $pitch $noise
    } elseif ($Split) {
        $field = $Split.Kernel::Play($tokens, $timing.Durations, $Split.Kernel::Add($rows, $factors, $Split.Rows), $pitch, $noise, $Split.Steady, $Split.Columns)
    } else {
        $context = $Kernel::Encode($rows, $factors, $Model.Coefficients)
        $field = $Kernel::Predict($tokens, $timing.Durations, $context, $pitch, $noise, $Model.Mean, $Model.Scale, $Model.Bias, $Model.Indices, $Model.Weights)
    }
    if ($null -eq $VoiceStyle) { $VoiceStyle = $Frontend.Styles }; $style = [float[]]::new(128); [Array]::Copy($VoiceStyle, 128 * ($phones.Length - 1), $style, 0, 128)
    [pscustomobject]@{
        Durations = $timing.Durations; F0 = $pitch; N = $noise; Field = $field
        Status = $thin.Count ? 'PROVISIONAL_THIN_SYMBOL' : $unsupported.Count ? 'PROVISIONAL_CONTEXT_BACKOFF' : 'PROVISIONAL_SUPPORTED'
        Unsupported = $unsupported; Weak = $thin.ToArray(); ReadAsStraight = $straight; Style = $style; Timing = $timing
    }
}

# Timing kernel. Locate is the one that acquired the tables (ProceduralLearning, StudentTimingOperation
# 8f3b6c1e-41d7-4b0a-9c55-7d20c5e1a101, revision 4c9e2b70-6a1d-4f7e-8b1b-9e0a6d2f0003). Sum knows nothing about speech.
class StudentTiming {
    # Kinds: 0 other, 1 gap between words, 2 mark, 3 vowel, 4 primary stress, 5 secondary stress, 6 consonant, 7 edge, 8 a mark that quotes.
    # Width places for each symbol i, from places[i * 30]:
    #  0 symbol           1-4 symbols 1 to 4 before    5-8 symbols 1 to 4 after
    #  9 symbols left in the word, at most 6, and 7 in a gap     10 symbols since the word began, likewise
    # 11 vowels left in the word, at most 3       12 vowels in the word, at most 4
    # 13 part: 0 gap, 1 vowel, 2 before the first vowel, 3 after the last vowel, 4 between vowels
    # 14 stress of the syllable so far, 0 to 2    15 strongest stress of the word
    # 16 vowels left before the next mark, at most 8    17 words left, at most 6    18 words since the last mark, at most 6
    # 19 words between the marks, at most 12      20 the next mark     21 the last mark
    # 22 the mark that follows this word at once, or 0  23 kind
    # 24 words in the phrase after the next mark, at most 12. For a mark, the phrase that it opens.
    # 25 length of the whole string: 0 under 20 symbols, then under 40, 80, 120, 200, 300, 400, and 7 for the rest
    # 26 words in this phrase, at most 7. A mark, and the gap after it, take the phrase that it closes.
    # 27 whether that phrase is the first, 1 or 2     28 quotation: 0 outside, 1 inside, 2 the mark that opens, 3 the mark that closes
    # 29 the second mark after this word, when two stand together. For a mark, the mark that follows it at once.
    static [void] Locate([int[]] $symbols, [int] $first, [int] $stop, [int[]] $kinds, [int[]] $places) {
        [int] $count = $stop - $first
        [int[]] $word = [int[]]::new($count)
        [int[]] $begins = [int[]]::new($count + 1)
        [int[]] $ends = [int[]]::new($count + 1)
        [int] $words = 0
        [bool] $inside = $false
        for ($i = 0; $i -lt $count; $i++) {
            [int] $kind = $kinds[$symbols[$first + $i]]
            if ($kind -eq 1 -or $kind -eq 7) { $inside = $false }
            else {
                if (-not $inside) { $begins[$words] = $i; $words = $words + 1; $inside = $true }
                $ends[$words - 1] = $i
            }
            $word[$i] = $words - 1
        }
        [int[]] $mark = [int[]]::new($words + 1)
        [int[]] $vowels = [int[]]::new($words + 1)
        [int[]] $stress = [int[]]::new($words + 1)
        for ($k = 0; $k -lt $words; $k++) {
            [int] $symbol = $symbols[$first + $begins[$k]]
            if ($kinds[$symbol] -eq 2 -or $kinds[$symbol] -eq 8) { $mark[$k] = $symbol }
            for ($i = $begins[$k]; $i -le $ends[$k]; $i++) {
                [int] $kind = $kinds[$symbols[$first + $i]]
                if ($kind -eq 3) { $vowels[$k] = $vowels[$k] + 1 }
                if ($kind -eq 4) { $stress[$k] = 2 }
                if ($kind -eq 5 -and $stress[$k] -eq 0) { $stress[$k] = 1 }
            }
        }
        [int[]] $left = [int[]]::new($words + 1)
        [int[]] $sounds = [int[]]::new($words + 1)
        [int[]] $next = [int[]]::new($words + 1)
        [int[]] $since = [int[]]::new($words + 1)
        [int[]] $last = [int[]]::new($words + 1)
        [int] $a = 0; [int] $b = 0; [int] $seen = 0
        for ($k = $words - 1; $k -ge 0; $k--) {
            if ($mark[$k] -gt 0) { $a = 0; $b = 0; $seen = $mark[$k] }
            else { $a = $a + 1; $left[$k] = $a; $sounds[$k] = $b; $b = $b + $vowels[$k] }
            $next[$k] = $seen
        }
        # The phrase on the far side: what stands between the next mark and the one after it.
        [int[]] $beyond = [int[]]::new($words + 1)
        $a = 0; $b = 0
        for ($k = $words - 1; $k -ge 0; $k--) {
            if ($mark[$k] -gt 0) { if ($a -gt 0) { $b = $a }; $a = 0; $beyond[$k] = $b }
            else { $a = $a + 1; $beyond[$k] = $b }
        }
        $a = 0; $seen = 0
        for ($k = 0; $k -lt $words; $k++) {
            $last[$k] = $seen
            if ($mark[$k] -gt 0) { $a = 0; $seen = $mark[$k] } else { $a = $a + 1; $since[$k] = $a }
        }
        # The phrase that a word is in or a mark closes, whether it is the first, and the state of quotation.
        [int[]] $closed = [int[]]::new($words + 1)
        [int[]] $order = [int[]]::new($words + 1)
        [int[]] $quoted = [int[]]::new($words + 1)
        $a = 0; $b = 0; $seen = 0
        for ($k = 0; $k -lt $words; $k++) {
            if ($mark[$k] -gt 0) {
                $a = 0; $closed[$k] = $b
                if ($kinds[$mark[$k]] -eq 8) { $quoted[$k] = 2 + $seen; $seen = 1 - $seen }
                else { $quoted[$k] = $seen }
            }
            else {
                if ($a -eq 0) { $order[$words] = $order[$words] + 1 }
                $a = $a + 1; $b = $left[$k] + $since[$k] - 1; $closed[$k] = $b; $quoted[$k] = $seen
            }
            $order[$k] = [Math]::Min(2, $order[$words])
        }
        [int] $size = 0
        if ($count -ge 20) { $size = 1 }
        if ($count -ge 40) { $size = 2 }
        if ($count -ge 80) { $size = 3 }
        if ($count -ge 120) { $size = 4 }
        if ($count -ge 200) { $size = 5 }
        if ($count -ge 300) { $size = 6 }
        if ($count -ge 400) { $size = 7 }
        for ($i = 0; $i -lt $count; $i++) {
            [int] $at = ($first + $i) * 30
            for ($j = 0; $j -lt 30; $j++) { $places[$at + $j] = 0 }
            [int] $center = $symbols[$first + $i]
            [int] $kind = $kinds[$center]
            $places[$at] = $center
            for ($j = 1; $j -le 4; $j++) {
                if ($i - $j -ge 0) { $places[$at + $j] = $symbols[$first + $i - $j] }
                if ($i + $j -lt $count) { $places[$at + 4 + $j] = $symbols[$first + $i + $j] }
            }
            $places[$at + 23] = $kind
            if ($kind -eq 8) { $places[$at + 23] = 2 }
            $places[$at + 25] = $size
            [int] $k = $word[$i]
            if ($k -ge 0) {
                [int] $after = 0; [int] $before = 0; [int] $level = 0
                if ($kind -eq 1 -or $kind -eq 7) { $places[$at + 9] = 7; $places[$at + 10] = 7 }
                else {
                    $places[$at + 9] = [Math]::Min(6, $ends[$k] - $i)
                    $places[$at + 10] = [Math]::Min(6, $i - $begins[$k])
                    for ($j = $begins[$k]; $j -le $ends[$k]; $j++) {
                        [int] $other = $kinds[$symbols[$first + $j]]
                        if ($other -eq 3 -and $j -gt $i) { $after = $after + 1 }
                        if ($other -eq 3 -and $j -lt $i) {
                            $before = $before + 1
                            # A vowel opens a new syllable for a later vowel.
                            if ($kind -eq 3) { $level = 0 }
                        }
                        if ($j -le $i -and $other -eq 4) { $level = 2 }
                        if ($j -le $i -and $other -eq 5) { $level = 1 }
                    }
                    if ($kind -eq 3) { $places[$at + 13] = 1 }
                    elseif ($before -eq 0) { $places[$at + 13] = 2 }
                    elseif ($after -eq 0) { $places[$at + 13] = 3 }
                    else { $places[$at + 13] = 4 }
                }
                $places[$at + 11] = [Math]::Min(3, $after)
                $places[$at + 12] = [Math]::Min(4, $vowels[$k])
                $places[$at + 14] = $level
                $places[$at + 15] = $stress[$k]
                $places[$at + 16] = [Math]::Min(8, $sounds[$k] + $after)
                $places[$at + 17] = [Math]::Min(6, $left[$k])
                $places[$at + 18] = [Math]::Min(6, $since[$k])
                if ($mark[$k] -eq 0) { $places[$at + 19] = [Math]::Min(12, $left[$k] + $since[$k] - 1) }
                $places[$at + 20] = $next[$k]
                $places[$at + 21] = $last[$k]
                $places[$at + 24] = [Math]::Min(12, $beyond[$k])
                if ($k + 1 -lt $words) { $places[$at + 22] = $mark[$k + 1] }
                $places[$at + 26] = [Math]::Min(7, $closed[$k])
                $places[$at + 27] = $order[$k]
                $places[$at + 28] = $quoted[$k]
                if ($mark[$k] -gt 0) { $places[$at + 29] = $places[$at + 22] }
                elseif ($k + 2 -lt $words -and $mark[$k + 1] -gt 0) { $places[$at + 29] = $mark[$k + 2] }
            }
        }
    }

    # Add up sparse tables over the places of each item. An item has `width` places. A relationship is 8 numbers in
    # program: output quantity (0 or 1), first and last + 1 key, how many places it reads, and those places. Its key is
    # its places as digits of one number, and its keys are sorted. A key without an entry adds nothing.
    # Accumulates in FP32 in program order, as acquisition does. Frames under zero become zero.
    static [void] Sum([int[]] $places, [int] $width, [int[]] $extents, [int[]] $program, [int[]] $keys,
        [float[]] $effects, [float[]] $bias, [float[]] $frames) {
        [int] $count = $places.Length / $width
        if ($frames.Length -ne 2 * $count -or $program.Length % 8 -ne 0 -or $keys.Length -ne $effects.Length) {
            throw [ArgumentException]::new('Invalid timing dimensions.')
        }
        for ($i = 0; $i -lt $count; $i++) { $frames[2 * $i] = $bias[0]; $frames[2 * $i + 1] = $bias[1] }
        for ($r = 0; $r -lt $program.Length; $r += 8) {
            for ($i = 0; $i -lt $count; $i++) {
                [int] $key = 0
                for ($j = 0; $j -lt $program[$r + 3]; $j++) {
                    [int] $place = $program[$r + 4 + $j]
                    $key = $key * $extents[$place] + $places[$i * $width + $place]
                }
                [int] $lo = $program[$r + 1]
                [int] $hi = $program[$r + 2]
                while ($lo -lt $hi) {
                    [int] $mid = ($lo + $hi) -shr 1
                    if ($keys[$mid] -lt $key) { $lo = $mid + 1 } else { $hi = $mid }
                }
                if ($lo -lt $program[$r + 2] -and $keys[$lo] -eq $key) {
                    [int] $at = 2 * $i + $program[$r]
                    $frames[$at] = [float]($frames[$at] + $effects[$lo])
                }
            }
        }
        for ($i = 0; $i -lt $frames.Length; $i++) { if ($frames[$i] -lt 0) { $frames[$i] = [float]0 } }
    }

    # Integer 40 Hz durations, silent 80 Hz ticks, and where the silence starts, or -1 where that is not settled.
    # It ends the last symbol before a mark, and begins a gap, mark or edge.
    static [void] Clock([int[]] $places, [float[]] $frames, [int[]] $durations, [int[]] $silent, [int[]] $from) {
        for ($i = 0; $i -lt $durations.Length; $i++) {
            $durations[$i] = [int][Math]::Clamp([Math]::Round([double]$frames[2 * $i] + [double]$frames[2 * $i + 1]), 1.0, 50.0)
            $silent[$i] = [int][Math]::Clamp([Math]::Round(2.0 * [double]$frames[2 * $i + 1]), 0.0, 2.0 * $durations[$i])
            [int] $kind = $places[30 * $i + 23]
            $from[$i] = -1
            if ($kind -eq 1 -or $kind -eq 2 -or $kind -eq 7) { $from[$i] = 0 }
            elseif ($places[30 * $i + 22] -gt 0 -and $places[30 * $i + 9] -eq 0) { $from[$i] = 2 * $durations[$i] - $silent[$i] }
        }
    }

    # Give N exactly the stated silence where its place is settled. Every other tick keeps its value.
    static [void] Silence([float[]] $noise, [int[]] $durations, [int[]] $silent, [int[]] $from, [double] $quietBelow, [float] $quiet) {
        [float] $audible = [float]$quietBelow
        if ([double]$audible -lt $quietBelow) { $audible = [MathF]::BitIncrement($audible) }
        [int] $at = 0
        for ($i = 0; $i -lt $durations.Length; $i++) {
            [int] $width = 2 * $durations[$i]
            if ($from[$i] -ge 0) {
                for ($j = 0; $j -lt $width; $j++) {
                    [bool] $still = $j -ge $from[$i] -and $j -lt $from[$i] + $silent[$i]
                    [bool] $low = [double]$noise[$at + $j] -lt $quietBelow
                    if ($still -and -not $low) { $noise[$at + $j] = $quiet }
                    if (-not $still -and $low) { $noise[$at + $j] = $audible }
                }
            }
            $at += $width
        }
    }
}

# The baseline's field (ProceduralLearning StudentFieldOperation 9f30c6be-71d4-4c0a-a5e8-2b6d81f47701, revision
# 3ad8e915-c2b7-4f46-8d03-95e1b07c7701). The same sum as StudentAcousticField.Predict with each product done as often as
# its inputs change. FP32 sums, so the last bits differ. Gather gives 1,536 sums for a phone: its own, then what it adds as
# the left and the right neighbour. Add gives them from context rows already multiplied.
class StudentFieldSplit {
    # weights over scale, and the constant that the means leave.
    static [double[]] Scale([float[]] $mean, [float[]] $scale, [float[]] $bias, [int[]] $indices, [float[]] $weights, [float[]] $steady) {
        [double[]] $gains = [double[]]::new(65536)
        for ([int] $c = 0; $c -lt 512; $c++) {
            [double] $sum = $bias[$c]
            for ([int] $j = 128 * $c; $j -lt 128 * ($c + 1); $j++) {
                [double] $g = [double]$weights[$j] / [double]$scale[$indices[$j]]
                $gains[$j] = $g
                $sum = $sum - $g * [double]$mean[$indices[$j]]
            }
            $steady[$c] = [float]$sum
        }
        return $gains
    }

    # The first 528 inputs as whole columns of 512: 256 symbols, 256 symbols by phase, 16 controls.
    static [float[]] Columns([int[]] $indices, [double[]] $gains) {
        [float[]] $columns = [float[]]::new(512 * 528)
        for ([int] $c = 0; $c -lt 512; $c++) {
            for ([int] $j = 128 * $c; $j -lt 128 * ($c + 1); $j++) {
                if ($indices[$j] -lt 528) { [int] $at = 512 * $indices[$j] + $c; $columns[$at] = [float]($columns[$at] + $gains[$j]) }
            }
        }
        return $columns
    }

    # The weights that read a context, brought together by channel and share: own, left, right. starts has 1,537 places.
    static [int] Sort([int[]] $indices, [double[]] $gains, [int[]] $starts, [int[]] $places, [float[]] $values) {
        [int] $n = 0
        for ([int] $c = 0; $c -lt 512; $c++) {
            for ([int] $share = 0; $share -lt 3; $share++) {
                $starts[3 * $c + $share] = $n
                for ([int] $j = 128 * $c; $j -lt 128 * ($c + 1); $j++) {
                    [int] $k = $indices[$j]
                    if ($k -lt 528) { continue }
                    [int] $kind = 0
                    [int] $place = $k - 528
                    if ($k -ge 2064) { $kind = 2; $place = $k - 2064 } elseif ($k -ge 1552) { $kind = 1; $place = $k - 1552 }
                    if ($kind -eq $share) { $places[$n] = $place; $values[$n] = [float]$gains[$j]; $n++ }
                }
            }
        }
        $starts[1536] = $n
        return $n
    }

    # Contexts are 1,024 numbers each, taken four lanes of phones at a time. A difference from a neighbour is the
    # neighbour's share less the same product of this phone.
    static [float[]] Gather([float[]] $contexts, [int] $count, [int[]] $starts, [int[]] $places, [float[]] $values) {
        [int] $lane = [System.Numerics.Vector[float]]::Count
        [int] $block = 4 * $lane
        [float[]] $turned = [float[]]::new(1024 * $block)
        [float[]] $three = [float[]]::new(3 * $block)
        [float[]] $sums = [float[]]::new(1536 * $count)
        for ([int] $first = 0; $first -lt $count; $first += $block) {
            [int] $have = [Math]::Min($block, $count - $first)
            for ([int] $i = 0; $i -lt $have; $i++) { for ([int] $k = 0; $k -lt 1024; $k++) { $turned[$k * $block + $i] = $contexts[1024 * ($first + $i) + $k] } }
            for ([int] $c = 0; $c -lt 512; $c++) {
                for ([int] $share = 0; $share -lt 3; $share++) {
                    [System.Numerics.Vector[float]] $a = [System.Numerics.Vector[float]]::Zero
                    [System.Numerics.Vector[float]] $b = $a
                    [System.Numerics.Vector[float]] $d = $a
                    [System.Numerics.Vector[float]] $e = $a
                    [int] $end = $starts[3 * $c + $share + 1]
                    for ([int] $j = $starts[3 * $c + $share]; $j -lt $end; $j++) {
                        [System.Numerics.Vector[float]] $g = [System.Numerics.Vector[float]]::new($values[$j])
                        [int] $at = $places[$j] * $block
                        $a = [System.Numerics.Vector[float]]::op_Addition($a, [System.Numerics.Vector[float]]::op_Multiply($g, [System.Numerics.Vector[float]]::new($turned, $at)))
                        $b = [System.Numerics.Vector[float]]::op_Addition($b, [System.Numerics.Vector[float]]::op_Multiply($g, [System.Numerics.Vector[float]]::new($turned, $at + $lane)))
                        $d = [System.Numerics.Vector[float]]::op_Addition($d, [System.Numerics.Vector[float]]::op_Multiply($g, [System.Numerics.Vector[float]]::new($turned, $at + 2 * $lane)))
                        $e = [System.Numerics.Vector[float]]::op_Addition($e, [System.Numerics.Vector[float]]::op_Multiply($g, [System.Numerics.Vector[float]]::new($turned, $at + 3 * $lane)))
                    }
                    [int] $to = $share * $block
                    $a.CopyTo($three, $to)
                    $b.CopyTo($three, $to + $lane)
                    $d.CopyTo($three, $to + 2 * $lane)
                    $e.CopyTo($three, $to + 3 * $lane)
                }
                for ([int] $q = 0; $q -lt $have; $q++) {
                    [int] $o = 1536 * ($first + $q) + $c
                    $sums[$o] = $three[$q] - $three[$block + $q] - $three[2 * $block + $q]
                    $sums[$o + 512] = $three[$block + $q]
                    $sums[$o + 1024] = $three[2 * $block + $q]
                }
            }
        }
        return $sums
    }

    # The same sums from kept rows. Row zero is the context's constant; -1 marks a missing row.
    static [float[]] Add([int[]] $rows, [float[]] $factors, [float[]] $table) {
        [int] $count = [int]($rows.Length / 23)
        [int] $lane = [System.Numerics.Vector[float]]::Count
        [float[]] $sums = [float[]]::new(1536 * $count)
        for ([int] $i = 0; $i -lt $count; $i++) {
            [int] $to = 1536 * $i
            [Array]::Copy($table, 0, $sums, $to, 1536)
            for ([int] $j = 23 * $i; $j -lt 23 * ($i + 1); $j++) {
                if ($rows[$j] -lt 0) { continue }
                [int] $from = 1536 * $rows[$j]
                [System.Numerics.Vector[float]] $f = [System.Numerics.Vector[float]]::new($factors[$j])
                for ([int] $c = 0; $c -lt 1536; $c += $lane) {
                    [System.Numerics.Vector[float]] $v = [System.Numerics.Vector[float]]::op_Addition([System.Numerics.Vector[float]]::new($sums, $to + $c), [System.Numerics.Vector[float]]::op_Multiply($f, [System.Numerics.Vector[float]]::new($table, $from + $c)))
                    $v.CopyTo($sums, $to + $c)
                }
            }
        }
        return $sums
    }

    # 512 channels by ticks, as the shipping step returns it.
    static [float[]] Play([int[]] $tokens, [int[]] $durations, [float[]] $sums, [float[]] $pitch, [float[]] $noise, [float[]] $steady, [float[]] $columns) {
        [int] $count = $tokens.Length
        [int] $ticks = $pitch.Length
        [int] $extent = 0
        for ([int] $q = 0; $q -lt $count; $q++) {
            if ($tokens[$q] -lt 0 -or $tokens[$q] -ge 256 -or $durations[$q] -lt 1 -or $durations[$q] -gt 50) { throw [ArgumentException]::new('Invalid token or duration.') }
            $extent += 2 * $durations[$q]
        }
        if ($extent -ne $ticks -or $noise.Length -ne $ticks -or $sums.Length -ne 1536 * $count) { throw [ArgumentException]::new('Heart field clock mismatch.') }
        [int] $lane = [System.Numerics.Vector[float]]::Count
        [int[]] $owner = [int[]]::new($ticks)
        [int] $t = 0
        for ([int] $i = 0; $i -lt $count; $i++) { for ([int] $k = 0; $k -lt 2 * $durations[$i]; $k++) { $owner[$t] = $i; $t++ } }
        [float[]] $base = [float[]]::new(512)
        [float[]] $g = [float[]]::new(17)
        [float[]] $wide = [float[]]::new(512 * $ticks)
        [int] $last = $ticks - 1
        [int] $first = 0
        [int] $was = -1
        for ($t = 0; $t -lt $ticks; $t++) {
            [int] $p = $owner[$t]
            [int] $left = [Math]::Max(0, $t - 4)
            [int] $right = [Math]::Min($last, $t + 4)
            if ($p -ne $was) {
                $first = $t
                $was = $p
                [int] $name = 512 * $tokens[$p]
                [int] $own = 1536 * $p
                $g[4] = [float][Math]::Log(1.0 + $durations[$p])
                [System.Numerics.Vector[float]] $long = [System.Numerics.Vector[float]]::new($g[4])
                for ([int] $c = 0; $c -lt 512; $c += $lane) {
                    [System.Numerics.Vector[float]] $b = [System.Numerics.Vector[float]]::op_Addition([System.Numerics.Vector[float]]::new($steady, $c), [System.Numerics.Vector[float]]::new($columns, $name + $c))
                    $b = [System.Numerics.Vector[float]]::op_Addition($b, [System.Numerics.Vector[float]]::new($sums, $own + $c))
                    $b = [System.Numerics.Vector[float]]::op_Addition($b, [System.Numerics.Vector[float]]::op_Multiply($long, [System.Numerics.Vector[float]]::new($columns, 264192 - 512 + $c)))
                    $b.CopyTo($base, $c)
                }
            }
            [double] $phase = ($t - $first + 0.5) / (2 * $durations[$p])
            [int] $before = [Math]::Max(0, $t - 1)
            [int] $after = [Math]::Min($last, $t + 1)
            [int] $turn = 512 * (256 + $tokens[$p])
            [int] $l = 1536 * $owner[$left] + 512
            [int] $r = 1536 * $owner[$right] + 1024
            [int] $to = 512 * $t
            [System.Numerics.Vector[float]] $g0 = [System.Numerics.Vector[float]]::new([float]($phase - 0.5))
            [System.Numerics.Vector[float]] $g1 = [System.Numerics.Vector[float]]::new([float]$phase)
            [System.Numerics.Vector[float]] $g2 = [System.Numerics.Vector[float]]::new([float]($phase * $phase))
            [System.Numerics.Vector[float]] $g3 = [System.Numerics.Vector[float]]::new([float]($phase * $phase * $phase))
            [System.Numerics.Vector[float]] $g5 = [System.Numerics.Vector[float]]::new($pitch[$t])
            [System.Numerics.Vector[float]] $g6 = [System.Numerics.Vector[float]]::new($noise[$t])
            for ([int] $d = 0; $d -lt 512; $d += $lane) {
                [System.Numerics.Vector[float]] $v = [System.Numerics.Vector[float]]::op_Addition([System.Numerics.Vector[float]]::new($base, $d), [System.Numerics.Vector[float]]::new($sums, $l + $d))
                $v = [System.Numerics.Vector[float]]::op_Addition($v, [System.Numerics.Vector[float]]::new($sums, $r + $d))
                $v = [System.Numerics.Vector[float]]::op_Addition($v, [System.Numerics.Vector[float]]::op_Multiply($g0, [System.Numerics.Vector[float]]::new($columns, $turn + $d)))
                $v = [System.Numerics.Vector[float]]::op_Addition($v, [System.Numerics.Vector[float]]::op_Multiply($g1, [System.Numerics.Vector[float]]::new($columns, 262144 + $d)))
                $v = [System.Numerics.Vector[float]]::op_Addition($v, [System.Numerics.Vector[float]]::op_Multiply($g2, [System.Numerics.Vector[float]]::new($columns, 262656 + $d)))
                $v = [System.Numerics.Vector[float]]::op_Addition($v, [System.Numerics.Vector[float]]::op_Multiply($g3, [System.Numerics.Vector[float]]::new($columns, 263168 + $d)))
                $v = [System.Numerics.Vector[float]]::op_Addition($v, [System.Numerics.Vector[float]]::op_Multiply($g5, [System.Numerics.Vector[float]]::new($columns, 264192 + $d)))
                $v = [System.Numerics.Vector[float]]::op_Addition($v, [System.Numerics.Vector[float]]::op_Multiply($g6, [System.Numerics.Vector[float]]::new($columns, 264704 + $d)))
                $v.CopyTo($wide, $to + $d)
            }
            $g0 = [System.Numerics.Vector[float]]::new([float]($pitch[$before] - $pitch[$t]))
            $g1 = [System.Numerics.Vector[float]]::new([float]($noise[$before] - $noise[$t]))
            $g2 = [System.Numerics.Vector[float]]::new([float]($pitch[$after] - $pitch[$t]))
            $g3 = [System.Numerics.Vector[float]]::new([float]($noise[$after] - $noise[$t]))
            $g5 = [System.Numerics.Vector[float]]::new([float]($pitch[$left] - $pitch[$t]))
            $g6 = [System.Numerics.Vector[float]]::new([float]($noise[$left] - $noise[$t]))
            [System.Numerics.Vector[float]] $g7 = [System.Numerics.Vector[float]]::new([float]($pitch[$right] - $pitch[$t]))
            [System.Numerics.Vector[float]] $g8 = [System.Numerics.Vector[float]]::new([float]($noise[$right] - $noise[$t]))
            [System.Numerics.Vector[float]] $g9 = [System.Numerics.Vector[float]]::new([float]([double]$t / $last))
            [System.Numerics.Vector[float]] $g10 = [System.Numerics.Vector[float]]::new([float]($t % 2))
            for ([int] $e = 0; $e -lt 512; $e += $lane) {
                [System.Numerics.Vector[float]] $z = [System.Numerics.Vector[float]]::op_Addition([System.Numerics.Vector[float]]::new($wide, $to + $e), [System.Numerics.Vector[float]]::op_Multiply($g0, [System.Numerics.Vector[float]]::new($columns, 265216 + $e)))
                $z = [System.Numerics.Vector[float]]::op_Addition($z, [System.Numerics.Vector[float]]::op_Multiply($g1, [System.Numerics.Vector[float]]::new($columns, 265728 + $e)))
                $z = [System.Numerics.Vector[float]]::op_Addition($z, [System.Numerics.Vector[float]]::op_Multiply($g2, [System.Numerics.Vector[float]]::new($columns, 266240 + $e)))
                $z = [System.Numerics.Vector[float]]::op_Addition($z, [System.Numerics.Vector[float]]::op_Multiply($g3, [System.Numerics.Vector[float]]::new($columns, 266752 + $e)))
                $z = [System.Numerics.Vector[float]]::op_Addition($z, [System.Numerics.Vector[float]]::op_Multiply($g5, [System.Numerics.Vector[float]]::new($columns, 267264 + $e)))
                $z = [System.Numerics.Vector[float]]::op_Addition($z, [System.Numerics.Vector[float]]::op_Multiply($g6, [System.Numerics.Vector[float]]::new($columns, 267776 + $e)))
                $z = [System.Numerics.Vector[float]]::op_Addition($z, [System.Numerics.Vector[float]]::op_Multiply($g7, [System.Numerics.Vector[float]]::new($columns, 268288 + $e)))
                $z = [System.Numerics.Vector[float]]::op_Addition($z, [System.Numerics.Vector[float]]::op_Multiply($g8, [System.Numerics.Vector[float]]::new($columns, 268800 + $e)))
                $z = [System.Numerics.Vector[float]]::op_Addition($z, [System.Numerics.Vector[float]]::op_Multiply($g9, [System.Numerics.Vector[float]]::new($columns, 269312 + $e)))
                $z = [System.Numerics.Vector[float]]::op_Addition($z, [System.Numerics.Vector[float]]::op_Multiply($g10, [System.Numerics.Vector[float]]::new($columns, 269824 + $e)))
                $z.CopyTo($wide, $to + $e)
            }
        }
        # Turned in strips of 16 channels, so that each line of the source is read whole.
        [float[]] $field = [float[]]::new(512 * $ticks)
        for ([int] $strip = 0; $strip -lt 512; $strip += 16) {
            for ($t = 0; $t -lt $ticks; $t++) {
                [int] $at = 512 * $t + $strip
                for ([int] $s = 0; $s -lt 16; $s++) { $field[($strip + $s) * $ticks + $t] = $wide[$at + $s] }
            }
        }
        return $field
    }

    # Pitch without its tick-to-tick jitter: a Gaussian of 2.5 ticks inside each voiced run. Values under 40 Hz stay.
    static [float[]] Smooth([float[]] $pitch) {
        [float[]] $result = [float[]]::new($pitch.Length)
        for ([int] $i = 0; $i -lt $pitch.Length; $i++) {
            $result[$i] = $pitch[$i]
            if ($pitch[$i] -lt 40) { continue }
            [double] $sum = $pitch[$i]
            [double] $share = 1
            for ([int] $way = -1; $way -le 1; $way += 2) {
                for ([int] $k = 1; $k -le 12; $k++) {
                    [int] $j = $i + $way * $k
                    if ($j -lt 0 -or $j -ge $pitch.Length -or $pitch[$j] -lt 40) { break }
                    [double] $g = [Math]::Exp(-$k * $k / 12.5)
                    $sum += $g * $pitch[$j]
                    $share += $g
                }
            }
            $result[$i] = [float]($sum / $share)
        }
        return $result
    }
}
# END TIMING CANDIDATE

# SMALL DECODER
# Kokoro's decoder (encode, four residual blocks, 512 channels at two ticks a frame) with each convolution in up to three
# narrow steps: gather the input onto a few directions, mix those over time, write them out. A step left out is done whole.
# The upsampling is merged into the convolution after it, so that convolution reads at 40 frames a second.
# Buffers are channels by frames with sixteen empty frames at each end. It holds no coefficients.
# Project, Bend and Recur are rewritten here for 512-bit arithmetic, so their last bits differ from that revision.
# Run takes every file. Play takes the narrowed ones and is the one in use.
class StudentSmallDecoder {
    static [int] Stride([int] $frames) { return 32 + 16 * [int][Math]::Floor(($frames + 15) / 16.0) }

    # Rows in groups of eight, each input's eight weights together.
    static [float[]] Pack([float[]] $w, [int] $rows, [int] $columns) {
        [int] $groups = [int][Math]::Floor(($rows + 7) / 8.0)
        [float[]] $p = [float[]]::new(8 * $groups * $columns)
        for ([int] $i = 0; $i -lt $rows; $i++) {
            [int] $g = ($i -shr 3) * 8 * $columns + ($i -band 7)
            for ([int] $k = 0; $k -lt $columns; $k++) { $p[$g + 8 * $k] = $w[$i * $columns + $k] }
        }
        return $p
    }

    static [void] Three([float[]] $w, [int] $from, [int] $columns, [float[]] $x, [float[]] $y, [int] $to, [int] $stride) {
        [System.Runtime.Intrinsics.Vector512[float]] $a0 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $b0 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $c0 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $a1 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $b1 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $c1 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $a2 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $b2 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $c2 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $a3 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $b3 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $c3 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $a4 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $b4 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $c4 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $a5 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $b5 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $c5 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $a6 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $b6 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $c6 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $a7 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $b7 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $c7 = $a0
        for ([int] $k = 0; $k -lt $columns; $k++) {
            [int] $q = 48 * $k
            [System.Runtime.Intrinsics.Vector512[float]] $u = [System.Runtime.Intrinsics.Vector512]::Create($x, $q)
            [System.Runtime.Intrinsics.Vector512[float]] $v = [System.Runtime.Intrinsics.Vector512]::Create($x, $q + 16)
            [System.Runtime.Intrinsics.Vector512[float]] $z = [System.Runtime.Intrinsics.Vector512]::Create($x, $q + 32)
            [int] $j = $from + 8 * $k
            [System.Runtime.Intrinsics.Vector512[float]] $w0 = [System.Runtime.Intrinsics.Vector512]::Create($w[$j + 0])
            $a0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w0, $u, $a0)
            $b0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w0, $v, $b0)
            $c0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w0, $z, $c0)
            [System.Runtime.Intrinsics.Vector512[float]] $w1 = [System.Runtime.Intrinsics.Vector512]::Create($w[$j + 1])
            $a1 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w1, $u, $a1)
            $b1 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w1, $v, $b1)
            $c1 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w1, $z, $c1)
            [System.Runtime.Intrinsics.Vector512[float]] $w2 = [System.Runtime.Intrinsics.Vector512]::Create($w[$j + 2])
            $a2 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w2, $u, $a2)
            $b2 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w2, $v, $b2)
            $c2 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w2, $z, $c2)
            [System.Runtime.Intrinsics.Vector512[float]] $w3 = [System.Runtime.Intrinsics.Vector512]::Create($w[$j + 3])
            $a3 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w3, $u, $a3)
            $b3 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w3, $v, $b3)
            $c3 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w3, $z, $c3)
            [System.Runtime.Intrinsics.Vector512[float]] $w4 = [System.Runtime.Intrinsics.Vector512]::Create($w[$j + 4])
            $a4 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w4, $u, $a4)
            $b4 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w4, $v, $b4)
            $c4 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w4, $z, $c4)
            [System.Runtime.Intrinsics.Vector512[float]] $w5 = [System.Runtime.Intrinsics.Vector512]::Create($w[$j + 5])
            $a5 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w5, $u, $a5)
            $b5 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w5, $v, $b5)
            $c5 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w5, $z, $c5)
            [System.Runtime.Intrinsics.Vector512[float]] $w6 = [System.Runtime.Intrinsics.Vector512]::Create($w[$j + 6])
            $a6 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w6, $u, $a6)
            $b6 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w6, $v, $b6)
            $c6 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w6, $z, $c6)
            [System.Runtime.Intrinsics.Vector512[float]] $w7 = [System.Runtime.Intrinsics.Vector512]::Create($w[$j + 7])
            $a7 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w7, $u, $a7)
            $b7 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w7, $v, $b7)
            $c7 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w7, $z, $c7)
        }
        [System.Runtime.Intrinsics.Vector512]::CopyTo($a0, $y, $to + 0 * $stride + 0)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($b0, $y, $to + 0 * $stride + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($c0, $y, $to + 0 * $stride + 32)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($a1, $y, $to + 1 * $stride + 0)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($b1, $y, $to + 1 * $stride + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($c1, $y, $to + 1 * $stride + 32)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($a2, $y, $to + 2 * $stride + 0)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($b2, $y, $to + 2 * $stride + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($c2, $y, $to + 2 * $stride + 32)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($a3, $y, $to + 3 * $stride + 0)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($b3, $y, $to + 3 * $stride + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($c3, $y, $to + 3 * $stride + 32)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($a4, $y, $to + 4 * $stride + 0)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($b4, $y, $to + 4 * $stride + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($c4, $y, $to + 4 * $stride + 32)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($a5, $y, $to + 5 * $stride + 0)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($b5, $y, $to + 5 * $stride + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($c5, $y, $to + 5 * $stride + 32)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($a6, $y, $to + 6 * $stride + 0)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($b6, $y, $to + 6 * $stride + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($c6, $y, $to + 6 * $stride + 32)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($a7, $y, $to + 7 * $stride + 0)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($b7, $y, $to + 7 * $stride + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($c7, $y, $to + 7 * $stride + 32)
    }

    static [void] One([float[]] $w, [int] $from, [int] $columns, [float[]] $x, [float[]] $y, [int] $to, [int] $stride) {
        [System.Runtime.Intrinsics.Vector512[float]] $a0 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a1 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $a2 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $a3 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $a4 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $a5 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $a6 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $a7 = $a0
        for ([int] $k = 0; $k -lt $columns; $k++) {
            [System.Runtime.Intrinsics.Vector512[float]] $u = [System.Runtime.Intrinsics.Vector512]::Create($x, 16 * $k)
            [int] $j = $from + 8 * $k
            $a0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Create($w[$j + 0]), $u, $a0)
            $a1 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Create($w[$j + 1]), $u, $a1)
            $a2 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Create($w[$j + 2]), $u, $a2)
            $a3 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Create($w[$j + 3]), $u, $a3)
            $a4 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Create($w[$j + 4]), $u, $a4)
            $a5 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Create($w[$j + 5]), $u, $a5)
            $a6 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Create($w[$j + 6]), $u, $a6)
            $a7 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Create($w[$j + 7]), $u, $a7)
        }
        [System.Runtime.Intrinsics.Vector512]::CopyTo($a0, $y, $to + 0 * $stride)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($a1, $y, $to + 1 * $stride)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($a2, $y, $to + 2 * $stride)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($a3, $y, $to + 3 * $stride)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($a4, $y, $to + 4 * $stride)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($a5, $y, $to + 5 * $stride)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($a6, $y, $to + 6 * $stride)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($a7, $y, $to + 7 * $stride)
    }

    # y = w x for channels at one to three places in time around each frame. y has room for whole groups of eight rows.
    static [void] Multiply([float[]] $w, [int] $rows, [int] $channels, [int] $taps, [float[]] $x, [float[]] $y, [int] $frames, [float[]] $room) {
        [int] $stride = [StudentSmallDecoder]::Stride($frames)
        [int] $columns = $channels * $taps
        [int] $groups = [int][Math]::Floor(($rows + 7) / 8.0)
        [int] $t = 0
        while ($t -lt $frames) {
            [int] $wide = 16
            if ($frames - $t -gt 32) { $wide = 48 }
            [int] $q = 0
            for ([int] $c = 0; $c -lt $channels; $c++) {
                [int] $at = $c * $stride + 16 + $t
                if ($taps -eq 3) { $at = $at - 1 }
                for ([int] $s = 0; $s -lt $taps; $s++) {
                    for ([int] $i = 0; $i -lt $wide; $i += 16) {
                        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Create($x, $at + $s + $i), $room, $q)
                        $q += 16
                    }
                }
            }
            for ([int] $g = 0; $g -lt $groups; $g++) {
                if ($wide -eq 48) { [StudentSmallDecoder]::Three($w, 8 * $g * $columns, $columns, $room, $y, 8 * $g * $stride + 16 + $t, $stride) }
                else { [StudentSmallDecoder]::One($w, 8 * $g * $columns, $columns, $room, $y, 8 * $g * $stride + 16 + $t, $stride) }
            }
            $t += $wide
        }
    }

    # Level each channel over the sentence, restyle it, then the leaky step. The constant belongs to the convolution before.
    static [void] Level([float[]] $x, [float[]] $y, [int] $channels, [int] $frames, [float[]] $gain, [float[]] $shift) {
        [int] $stride = [StudentSmallDecoder]::Stride($frames)
        [System.Runtime.Intrinsics.Vector512[float]] $slope = [System.Runtime.Intrinsics.Vector512]::Create([float]0.2)
        [int] $whole = $frames - ($frames -band 15)
        for ([int] $c = 0; $c -lt $channels; $c++) {
            [int] $at = $c * $stride + 16
            [System.Runtime.Intrinsics.Vector512[float]] $s = [System.Runtime.Intrinsics.Vector512[float]]::Zero
            for ([int] $t = 0; $t -lt $whole; $t += 16) { $s = [System.Runtime.Intrinsics.Vector512]::Add($s, [System.Runtime.Intrinsics.Vector512]::Create($x, $at + $t)) }
            [float] $sum = [System.Runtime.Intrinsics.Vector512]::Sum($s)
            for ([int] $t = $whole; $t -lt $frames; $t++) { $sum = $sum + $x[$at + $t] }
            [float] $mean = $sum / $frames
            [System.Runtime.Intrinsics.Vector512[float]] $m = [System.Runtime.Intrinsics.Vector512]::Create($mean)
            $s = [System.Runtime.Intrinsics.Vector512[float]]::Zero
            for ([int] $t = 0; $t -lt $whole; $t += 16) {
                [System.Runtime.Intrinsics.Vector512[float]] $d = [System.Runtime.Intrinsics.Vector512]::Subtract([System.Runtime.Intrinsics.Vector512]::Create($x, $at + $t), $m)
                $s = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($d, $d, $s)
            }
            $sum = [System.Runtime.Intrinsics.Vector512]::Sum($s)
            for ([int] $t = $whole; $t -lt $frames; $t++) { [float] $e = $x[$at + $t] - $mean; $sum = $sum + $e * $e }
            [float] $f = $gain[$c] / [MathF]::Sqrt($sum / $frames + [float]0.00001)
            [float] $o = $shift[$c] - $f * $mean
            [System.Runtime.Intrinsics.Vector512[float]] $fv = [System.Runtime.Intrinsics.Vector512]::Create($f)
            [System.Runtime.Intrinsics.Vector512[float]] $ov = [System.Runtime.Intrinsics.Vector512]::Create($o)
            for ([int] $t = 0; $t -lt $frames; $t += 16) {
                [System.Runtime.Intrinsics.Vector512[float]] $r = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Create($x, $at + $t), $fv, $ov)
                [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Max($r, [System.Runtime.Intrinsics.Vector512]::Multiply($r, $slope)), $y, $at + $t)
            }
            for ([int] $t = $frames; $t -lt $stride - 16; $t++) { $y[$at + $t] = [float]0 }
        }
    }

    # The upsampling filter folded into the convolution after it: rows for the first tick of a frame, then for the second.
    static [void] Merge([float[]] $w, [float[]] $pool, [float[]] $y) {
        [int] $channels = [int]($pool.Length / 3)
        [int] $rows = [int]($w.Length / $pool.Length)
        for ([int] $r = 0; $r -lt $rows; $r++) {
            for ([int] $c = 0; $c -lt $channels; $c++) {
                [int] $i = 3 * ($r * $channels + $c)
                [int] $k = 3 * (($r + $rows) * $channels + $c)
                [float] $a = $pool[3 * $c]
                [float] $b = $pool[3 * $c + 1]
                [float] $d = $pool[3 * $c + 2]
                $y[$i] = $w[$i] * $d
                $y[$i + 1] = $w[$i] * $a + $w[$i + 1] * $b + $w[$i + 2] * $d
                $y[$i + 2] = $w[$i + 2] * $a
                $y[$k + 1] = $w[$i] * $b + $w[$i + 1] * $d
                $y[$k + 2] = $w[$i + 1] * $a + $w[$i + 2] * $b
            }
        }
    }

    # What a voice's 128 numbers do to each channel: gain and shift. The projection holds gains, then shifts.
    static [void] Restyle([float[]] $w, [float[]] $steady, [float[]] $scale, [float[]] $offset, [float[]] $style, [int] $from, [float[]] $gain, [float[]] $shift) {
        [int] $n = $scale.Length
        for ([int] $c = 0; $c -lt $n; $c++) {
            [System.Runtime.Intrinsics.Vector512[float]] $g = [System.Runtime.Intrinsics.Vector512[float]]::Zero
            [System.Runtime.Intrinsics.Vector512[float]] $h = $g
            for ([int] $j = 0; $j -lt 128; $j += 16) {
                [System.Runtime.Intrinsics.Vector512[float]] $v = [System.Runtime.Intrinsics.Vector512]::Create($style, $from + $j)
                $g = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Create($w, 128 * $c + $j), $v, $g)
                $h = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Create($w, 128 * ($c + $n) + $j), $v, $h)
            }
            [float] $k = [float]1 + [System.Runtime.Intrinsics.Vector512]::Sum($g) + $steady[$c]
            $gain[$c] = $scale[$c] * $k
            $shift[$c] = $offset[$c] * $k + [System.Runtime.Intrinsics.Vector512]::Sum($h) + $steady[$c + $n]
        }
    }

    # One convolution, whole or in narrow steps. shape: channels in, rows out, taps, gathered, mixed. parts: gather, mix, write.
    static [void] Convolve([float[][]] $parts, [int] $at, [int[]] $shape, [int] $s, [float[]] $x, [float[]] $y, [int] $frames, [float[]] $one, [float[]] $two, [float[]] $room) {
        [int] $channels = $shape[$s]
        [int] $rows = $shape[$s + 1]
        [int] $taps = $shape[$s + 2]
        [int] $few = $shape[$s + 3]
        [int] $mixed = $shape[$s + 4]
        [float[]] $from = $x
        if ($few -gt 0) { [StudentSmallDecoder]::Multiply($parts[$at], $few, $channels, 1, $x, $one, $frames, $room); $from = $one; $channels = $few }
        if ($mixed -gt 0) { [StudentSmallDecoder]::Multiply($parts[$at + 1], $mixed, $channels, $taps, $from, $two, $frames, $room); [StudentSmallDecoder]::Multiply($parts[$at + 2], $rows, $mixed, 1, $two, $y, $frames, $room) }
        else { [StudentSmallDecoder]::Multiply($parts[$at + 1], $rows, $channels, $taps, $from, $y, $frames, $room) }
    }

    # The two phases of a frame, held as rows then rows again, become two frames.
    static [void] Weave([float[]] $x, [float[]] $y, [int] $rows, [int] $frames) {
        [int] $a = [StudentSmallDecoder]::Stride($frames)
        [int] $b = [StudentSmallDecoder]::Stride(2 * $frames)
        for ([int] $c = 0; $c -lt $rows; $c++) {
            [int] $p = $c * $a + 16
            [int] $q = ($c + $rows) * $a + 16
            [int] $o = $c * $b + 16
            for ([int] $t = 0; $t -lt $frames; $t++) { $y[$o + 2 * $t] = $x[$p + $t]; $y[$o + 2 * $t + 1] = $x[$q + $t] }
        }
    }

    # (a + b + constant) over root two, and the empty frames stay empty.
    static [void] Join([float[]] $a, [float[]] $b, [float[]] $steady, [float[]] $y, [int] $rows, [int] $frames) {
        [int] $stride = [StudentSmallDecoder]::Stride($frames)
        [System.Runtime.Intrinsics.Vector512[float]] $h = [System.Runtime.Intrinsics.Vector512]::Create([float]0.70710677)
        for ([int] $c = 0; $c -lt $rows; $c++) {
            [int] $at = $c * $stride + 16
            [System.Runtime.Intrinsics.Vector512[float]] $s = [System.Runtime.Intrinsics.Vector512]::Create([float]($steady[$c] * [float]0.70710677))
            for ([int] $t = 0; $t -lt $frames; $t += 16) {
                [System.Runtime.Intrinsics.Vector512[float]] $v = [System.Runtime.Intrinsics.Vector512]::Add([System.Runtime.Intrinsics.Vector512]::Create($a, $at + $t), [System.Runtime.Intrinsics.Vector512]::Create($b, $at + $t))
                [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($v, $h, $s), $y, $at + $t)
            }
            for ([int] $t = $frames; $t -lt $stride - 16; $t++) { $y[$at + $t] = [float]0 }
        }
    }

    # A cleared work buffer, kept in hold between sentences when the caller gives one. Only its first size numbers are cleared.
    static [float[]] Take([float[][]] $hold, [int] $at, [int] $size) {
        if ($hold.Length -le $at) { return [float[]]::new($size) }
        [float[]] $kept = $hold[$at]
        if ([object]::ReferenceEquals($null, $kept) -or $kept.Length -lt $size) { $kept = [float[]]::new($size); $hold[$at] = $kept; return $kept }
        [Array]::Clear($kept, 0, $size)
        return $kept
    }

    # parts: three for each of sixteen convolutions (asr, then each block's first, second, shortcut), then five joint constants and the
    # asr constant, then two for each of ten levels (gain, shift), then the two control filters (three weights, constant).
    # tap receives a copy of every convolution's input when it has sixteen places.
    static [float[]] Run([float[][]] $parts, [int[]] $shape, [float[]] $text, [int[]] $durations, [float[]] $pitch, [float[]] $noise, [float[][]] $tap, [float[][]] $hold) {
        [int] $frames = 0
        for ([int] $i = 0; $i -lt $durations.Length; $i++) { $frames += $durations[$i] }
        if ($pitch.Length -ne 2 * $frames -or $noise.Length -ne 2 * $frames -or $text.Length -ne 512 * $durations.Length) { throw [ArgumentException]::new('Decoder clock mismatch.') }
        [int] $stride = [StudentSmallDecoder]::Stride($frames)
        [int] $long = [StudentSmallDecoder]::Stride(2 * $frames)
        [float[]] $room = [StudentSmallDecoder]::Take($hold, 0, 48 * 3 * 1096)
        [float[]] $x = [StudentSmallDecoder]::Take($hold, 1, 1096 * $stride)
        [float[]] $level = [StudentSmallDecoder]::Take($hold, 2, 1096 * $stride)
        [float[]] $main = [StudentSmallDecoder]::Take($hold, 3, 1032 * $stride)
        [float[]] $side = [StudentSmallDecoder]::Take($hold, 4, 1032 * $stride)
        [float[]] $one = [StudentSmallDecoder]::Take($hold, 5, 1096 * $stride)
        [float[]] $two = [StudentSmallDecoder]::Take($hold, 6, 1096 * $stride)
        [float[]] $asr = [StudentSmallDecoder]::Take($hold, 7, 512 * $stride)
        [float[]] $half = [StudentSmallDecoder]::Take($hold, 8, 64 * $stride)
        [float[]] $ends = [StudentSmallDecoder]::Take($hold, 9, 2 * $stride)
        for ([int] $t = 0; $t -lt $frames; $t++) {
            for ([int] $q = 0; $q -lt 2; $q++) {
                [float[]] $curve = $pitch
                if ($q -eq 1) { $curve = $noise }
                [float[]] $f = $parts[74 + $q]
                [float] $v = $f[3] + $f[1] * $curve[2 * $t] + $f[2] * $curve[2 * $t + 1]
                if ($t -gt 0) { $v = $v + $f[0] * $curve[2 * $t - 1] }
                $ends[$q * $stride + 16 + $t] = $v
            }
        }
        for ([int] $c = 0; $c -lt 512; $c++) {
            [int] $o = $c * $stride + 16
            for ([int] $i = 0; $i -lt $durations.Length; $i++) {
                [float] $v = $text[512 * $i + $c]
                for ([int] $k = 0; $k -lt $durations[$i]; $k++) { $asr[$o] = $v; $o++ }
            }
        }
        if ($tap.Length -eq 16) { $tap[0] = [float[]]$asr.Clone() }
        [StudentSmallDecoder]::Convolve($parts, 0, $shape, 0, $asr, $half, $frames, $one, $two, $room)
        [float[]] $c0 = $parts[53]
        for ([int] $c = 0; $c -lt 64; $c++) { [int] $o = $c * $stride + 16; for ([int] $t = 0; $t -lt $frames; $t++) { $half[$o + $t] = $half[$o + $t] + $c0[$c] } }
        [Array]::Copy($asr, 0, $x, 0, 512 * $stride)
        [Array]::Copy($ends, 0, $x, 512 * $stride, 2 * $stride)
        for ([int] $b = 0; $b -lt 5; $b++) {
            [int] $in = 1090
            if ($b -eq 0) { $in = 514 } else { [Array]::Copy($half, 0, $x, 1024 * $stride, 64 * $stride); [Array]::Copy($ends, 0, $x, 1088 * $stride, 2 * $stride) }
            [int] $p = 3 * (1 + 3 * $b)
            [int] $s = 5 * (1 + 3 * $b)
            [StudentSmallDecoder]::Level($x, $level, $in, $frames, $parts[54 + 4 * $b], $parts[55 + 4 * $b])
            if ($tap.Length -eq 16) { $tap[1 + 3 * $b] = [float[]]$level.Clone(); $tap[3 + 3 * $b] = [float[]]$x.Clone() }
            if ($b -lt 4) {
                [StudentSmallDecoder]::Convolve($parts, $p, $shape, $s, $level, $main, $frames, $one, $two, $room)
                [StudentSmallDecoder]::Level($main, $level, 1024, $frames, $parts[56 + 4 * $b], $parts[57 + 4 * $b])
                if ($tap.Length -eq 16) { $tap[2 + 3 * $b] = [float[]]$level.Clone() }
                [StudentSmallDecoder]::Convolve($parts, $p + 3, $shape, $s + 5, $level, $main, $frames, $one, $two, $room)
                [StudentSmallDecoder]::Convolve($parts, $p + 6, $shape, $s + 10, $x, $side, $frames, $one, $two, $room)
                [StudentSmallDecoder]::Join($main, $side, $parts[48 + $b], $x, 1024, $frames)
                continue
            }
            # The last block: its first convolution gives both phases of every frame.
            [float[]] $fast = [StudentSmallDecoder]::Take($hold, 10, 512 * $long)
            [float[]] $done = [StudentSmallDecoder]::Take($hold, 11, 512 * $long)
            [float[]] $slow = [StudentSmallDecoder]::Take($hold, 12, 512 * $long)
            [float[]] $l1 = [StudentSmallDecoder]::Take($hold, 13, 512 * $long)
            [float[]] $l2 = [StudentSmallDecoder]::Take($hold, 14, 512 * $long)
            [int] $few = $shape[$s + 3]
            [int] $mixed = $shape[$s + 4]
            [float[]] $from = $level
            [int] $have = $in
            # The frame before the first is whatever silences the tick before the first.
            [float[]] $edge = $parts[76]
            for ([int] $c = 0; $c -lt $in; $c++) { $level[$c * $stride + 15] = $edge[$c] * $level[$c * $stride + 16] + $edge[$in + $c] }
            if ($few -gt 0) {
                [float[]] $alone = [StudentSmallDecoder]::Take($hold, 15, 1096 * 48)
                for ([int] $c = 0; $c -lt $in; $c++) { $alone[$c * 48 + 16] = $level[$c * $stride + 15] }
                [StudentSmallDecoder]::Multiply($parts[$p], $few, $in, 1, $alone, $l1, 1, $room)
                [StudentSmallDecoder]::Multiply($parts[$p], $few, $in, 1, $level, $one, $frames, $room)
                for ([int] $c = 0; $c -lt $few; $c++) { $one[$c * $stride + 15] = $l1[$c * 48 + 16] }
                $from = $one
                $have = $few
            }
            [int] $out = 512
            if ($mixed -gt 0) { $out = $mixed }
            [StudentSmallDecoder]::Multiply($parts[$p + 1], 2 * $out, $have, 3, $from, $two, $frames, $room)
            if ($mixed -gt 0) { [StudentSmallDecoder]::Weave($two, $l1, $mixed, $frames); [StudentSmallDecoder]::Multiply($parts[$p + 2], 512, $mixed, 1, $l1, $fast, 2 * $frames, $room) }
            else { [StudentSmallDecoder]::Weave($two, $fast, 512, $frames) }
            # After the last tick there is nothing, not the upsampling's constant.
            [float[]] $close = $parts[77]
            for ([int] $c = 0; $c -lt 512; $c++) { [int] $o = $c * $long + 15 + 2 * $frames; $fast[$o] = $fast[$o] - $close[$c] }
            [StudentSmallDecoder]::Level($fast, $slow, 512, 2 * $frames, $parts[72], $parts[73])
            if ($tap.Length -eq 16) { $tap[14] = [float[]]$slow.Clone() }
            [StudentSmallDecoder]::Convolve($parts, $p + 3, $shape, $s + 5, $slow, $done, 2 * $frames, $l1, $l2, $room)
            [StudentSmallDecoder]::Convolve($parts, $p + 6, $shape, $s + 10, $x, $side, $frames, $one, $two, $room)
            [float[]] $field = [float[]]::new(1024 * $frames)
            [float[]] $c1 = $parts[52]
            for ([int] $c = 0; $c -lt 512; $c++) {
                [int] $m = $c * $long + 16
                [int] $n = $c * $stride + 16
                [int] $o = 2 * $c * $frames
                for ([int] $t = 0; $t -lt 2 * $frames; $t++) { $field[$o + $t] = ($done[$m + $t] + $side[$n + ($t -shr 1)] + $c1[$c]) * [float]0.70710677 }
            }
            return $field
        }
        return $null
    }

    # --- The same decoder in tiles of 48 frames, for files whose blocks are all narrowed. Every product and sum is done in the
    # order Run does it, so the field is the same to the last bit. A tile is channels by 48, and stays in cache from level to gather
    # and from mix to write. Twelve holds 8 rows by 12 frames in 24 of ARM64's 32 registers, where Three's 24 wide sums become 96
    # and go through memory at each step. Whole is the same group in 512-bit registers.
    static [void] Twelve([float[]] $w, [int] $from, [int] $columns, [float[]] $x, [int] $at, [float[]] $y, [int] $to, [int] $step, [bool] $more) {
        [System.Runtime.Intrinsics.Vector128[float]] $a0 = [System.Runtime.Intrinsics.Vector128[float]]::Zero
        [System.Runtime.Intrinsics.Vector128[float]] $b0 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $c0 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $a1 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $b1 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $c1 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $a2 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $b2 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $c2 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $a3 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $b3 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $c3 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $a4 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $b4 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $c4 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $a5 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $b5 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $c5 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $a6 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $b6 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $c6 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $a7 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $b7 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $c7 = $a0
        if ($more) {
            $a0 = [System.Runtime.Intrinsics.Vector128]::Create($y, $to + 0 * $step + 0)
            $b0 = [System.Runtime.Intrinsics.Vector128]::Create($y, $to + 0 * $step + 4)
            $c0 = [System.Runtime.Intrinsics.Vector128]::Create($y, $to + 0 * $step + 8)
            $a1 = [System.Runtime.Intrinsics.Vector128]::Create($y, $to + 1 * $step + 0)
            $b1 = [System.Runtime.Intrinsics.Vector128]::Create($y, $to + 1 * $step + 4)
            $c1 = [System.Runtime.Intrinsics.Vector128]::Create($y, $to + 1 * $step + 8)
            $a2 = [System.Runtime.Intrinsics.Vector128]::Create($y, $to + 2 * $step + 0)
            $b2 = [System.Runtime.Intrinsics.Vector128]::Create($y, $to + 2 * $step + 4)
            $c2 = [System.Runtime.Intrinsics.Vector128]::Create($y, $to + 2 * $step + 8)
            $a3 = [System.Runtime.Intrinsics.Vector128]::Create($y, $to + 3 * $step + 0)
            $b3 = [System.Runtime.Intrinsics.Vector128]::Create($y, $to + 3 * $step + 4)
            $c3 = [System.Runtime.Intrinsics.Vector128]::Create($y, $to + 3 * $step + 8)
            $a4 = [System.Runtime.Intrinsics.Vector128]::Create($y, $to + 4 * $step + 0)
            $b4 = [System.Runtime.Intrinsics.Vector128]::Create($y, $to + 4 * $step + 4)
            $c4 = [System.Runtime.Intrinsics.Vector128]::Create($y, $to + 4 * $step + 8)
            $a5 = [System.Runtime.Intrinsics.Vector128]::Create($y, $to + 5 * $step + 0)
            $b5 = [System.Runtime.Intrinsics.Vector128]::Create($y, $to + 5 * $step + 4)
            $c5 = [System.Runtime.Intrinsics.Vector128]::Create($y, $to + 5 * $step + 8)
            $a6 = [System.Runtime.Intrinsics.Vector128]::Create($y, $to + 6 * $step + 0)
            $b6 = [System.Runtime.Intrinsics.Vector128]::Create($y, $to + 6 * $step + 4)
            $c6 = [System.Runtime.Intrinsics.Vector128]::Create($y, $to + 6 * $step + 8)
            $a7 = [System.Runtime.Intrinsics.Vector128]::Create($y, $to + 7 * $step + 0)
            $b7 = [System.Runtime.Intrinsics.Vector128]::Create($y, $to + 7 * $step + 4)
            $c7 = [System.Runtime.Intrinsics.Vector128]::Create($y, $to + 7 * $step + 8)
        }
        for ([int] $k = 0; $k -lt $columns; $k++) {
            [System.Runtime.Intrinsics.Vector128[float]] $u = [System.Runtime.Intrinsics.Vector128]::Create($x, $at)
            [System.Runtime.Intrinsics.Vector128[float]] $v = [System.Runtime.Intrinsics.Vector128]::Create($x, $at + 4)
            [System.Runtime.Intrinsics.Vector128[float]] $z = [System.Runtime.Intrinsics.Vector128]::Create($x, $at + 8)
            [System.Runtime.Intrinsics.Vector128[float]] $g = [System.Runtime.Intrinsics.Vector128]::Create($w, $from)
            [System.Runtime.Intrinsics.Vector128[float]] $h = [System.Runtime.Intrinsics.Vector128]::Create($w, $from + 4)
            $a0 = [System.Runtime.Intrinsics.Arm.AdvSimd+Arm64]::FusedMultiplyAddBySelectedScalar($a0, $u, $g, 0)
            $b0 = [System.Runtime.Intrinsics.Arm.AdvSimd+Arm64]::FusedMultiplyAddBySelectedScalar($b0, $v, $g, 0)
            $c0 = [System.Runtime.Intrinsics.Arm.AdvSimd+Arm64]::FusedMultiplyAddBySelectedScalar($c0, $z, $g, 0)
            $a1 = [System.Runtime.Intrinsics.Arm.AdvSimd+Arm64]::FusedMultiplyAddBySelectedScalar($a1, $u, $g, 1)
            $b1 = [System.Runtime.Intrinsics.Arm.AdvSimd+Arm64]::FusedMultiplyAddBySelectedScalar($b1, $v, $g, 1)
            $c1 = [System.Runtime.Intrinsics.Arm.AdvSimd+Arm64]::FusedMultiplyAddBySelectedScalar($c1, $z, $g, 1)
            $a2 = [System.Runtime.Intrinsics.Arm.AdvSimd+Arm64]::FusedMultiplyAddBySelectedScalar($a2, $u, $g, 2)
            $b2 = [System.Runtime.Intrinsics.Arm.AdvSimd+Arm64]::FusedMultiplyAddBySelectedScalar($b2, $v, $g, 2)
            $c2 = [System.Runtime.Intrinsics.Arm.AdvSimd+Arm64]::FusedMultiplyAddBySelectedScalar($c2, $z, $g, 2)
            $a3 = [System.Runtime.Intrinsics.Arm.AdvSimd+Arm64]::FusedMultiplyAddBySelectedScalar($a3, $u, $g, 3)
            $b3 = [System.Runtime.Intrinsics.Arm.AdvSimd+Arm64]::FusedMultiplyAddBySelectedScalar($b3, $v, $g, 3)
            $c3 = [System.Runtime.Intrinsics.Arm.AdvSimd+Arm64]::FusedMultiplyAddBySelectedScalar($c3, $z, $g, 3)
            $a4 = [System.Runtime.Intrinsics.Arm.AdvSimd+Arm64]::FusedMultiplyAddBySelectedScalar($a4, $u, $h, 0)
            $b4 = [System.Runtime.Intrinsics.Arm.AdvSimd+Arm64]::FusedMultiplyAddBySelectedScalar($b4, $v, $h, 0)
            $c4 = [System.Runtime.Intrinsics.Arm.AdvSimd+Arm64]::FusedMultiplyAddBySelectedScalar($c4, $z, $h, 0)
            $a5 = [System.Runtime.Intrinsics.Arm.AdvSimd+Arm64]::FusedMultiplyAddBySelectedScalar($a5, $u, $h, 1)
            $b5 = [System.Runtime.Intrinsics.Arm.AdvSimd+Arm64]::FusedMultiplyAddBySelectedScalar($b5, $v, $h, 1)
            $c5 = [System.Runtime.Intrinsics.Arm.AdvSimd+Arm64]::FusedMultiplyAddBySelectedScalar($c5, $z, $h, 1)
            $a6 = [System.Runtime.Intrinsics.Arm.AdvSimd+Arm64]::FusedMultiplyAddBySelectedScalar($a6, $u, $h, 2)
            $b6 = [System.Runtime.Intrinsics.Arm.AdvSimd+Arm64]::FusedMultiplyAddBySelectedScalar($b6, $v, $h, 2)
            $c6 = [System.Runtime.Intrinsics.Arm.AdvSimd+Arm64]::FusedMultiplyAddBySelectedScalar($c6, $z, $h, 2)
            $a7 = [System.Runtime.Intrinsics.Arm.AdvSimd+Arm64]::FusedMultiplyAddBySelectedScalar($a7, $u, $h, 3)
            $b7 = [System.Runtime.Intrinsics.Arm.AdvSimd+Arm64]::FusedMultiplyAddBySelectedScalar($b7, $v, $h, 3)
            $c7 = [System.Runtime.Intrinsics.Arm.AdvSimd+Arm64]::FusedMultiplyAddBySelectedScalar($c7, $z, $h, 3)
            $at += 48
            $from += 8
        }
        [System.Runtime.Intrinsics.Vector128]::CopyTo($a0, $y, $to + 0 * $step + 0)
        [System.Runtime.Intrinsics.Vector128]::CopyTo($b0, $y, $to + 0 * $step + 4)
        [System.Runtime.Intrinsics.Vector128]::CopyTo($c0, $y, $to + 0 * $step + 8)
        [System.Runtime.Intrinsics.Vector128]::CopyTo($a1, $y, $to + 1 * $step + 0)
        [System.Runtime.Intrinsics.Vector128]::CopyTo($b1, $y, $to + 1 * $step + 4)
        [System.Runtime.Intrinsics.Vector128]::CopyTo($c1, $y, $to + 1 * $step + 8)
        [System.Runtime.Intrinsics.Vector128]::CopyTo($a2, $y, $to + 2 * $step + 0)
        [System.Runtime.Intrinsics.Vector128]::CopyTo($b2, $y, $to + 2 * $step + 4)
        [System.Runtime.Intrinsics.Vector128]::CopyTo($c2, $y, $to + 2 * $step + 8)
        [System.Runtime.Intrinsics.Vector128]::CopyTo($a3, $y, $to + 3 * $step + 0)
        [System.Runtime.Intrinsics.Vector128]::CopyTo($b3, $y, $to + 3 * $step + 4)
        [System.Runtime.Intrinsics.Vector128]::CopyTo($c3, $y, $to + 3 * $step + 8)
        [System.Runtime.Intrinsics.Vector128]::CopyTo($a4, $y, $to + 4 * $step + 0)
        [System.Runtime.Intrinsics.Vector128]::CopyTo($b4, $y, $to + 4 * $step + 4)
        [System.Runtime.Intrinsics.Vector128]::CopyTo($c4, $y, $to + 4 * $step + 8)
        [System.Runtime.Intrinsics.Vector128]::CopyTo($a5, $y, $to + 5 * $step + 0)
        [System.Runtime.Intrinsics.Vector128]::CopyTo($b5, $y, $to + 5 * $step + 4)
        [System.Runtime.Intrinsics.Vector128]::CopyTo($c5, $y, $to + 5 * $step + 8)
        [System.Runtime.Intrinsics.Vector128]::CopyTo($a6, $y, $to + 6 * $step + 0)
        [System.Runtime.Intrinsics.Vector128]::CopyTo($b6, $y, $to + 6 * $step + 4)
        [System.Runtime.Intrinsics.Vector128]::CopyTo($c6, $y, $to + 6 * $step + 8)
        [System.Runtime.Intrinsics.Vector128]::CopyTo($a7, $y, $to + 7 * $step + 0)
        [System.Runtime.Intrinsics.Vector128]::CopyTo($b7, $y, $to + 7 * $step + 4)
        [System.Runtime.Intrinsics.Vector128]::CopyTo($c7, $y, $to + 7 * $step + 8)
    }

    static [void] Whole([float[]] $w, [int] $from, [int] $columns, [float[]] $x, [int] $at, [float[]] $y, [int] $to, [int] $step, [bool] $more) {
        [System.Runtime.Intrinsics.Vector512[float]] $a0 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $b0 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $c0 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $a1 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $b1 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $c1 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $a2 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $b2 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $c2 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $a3 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $b3 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $c3 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $a4 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $b4 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $c4 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $a5 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $b5 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $c5 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $a6 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $b6 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $c6 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $a7 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $b7 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $c7 = $a0
        if ($more) {
            $a0 = [System.Runtime.Intrinsics.Vector512]::Create($y, $to + 0 * $step + 0)
            $b0 = [System.Runtime.Intrinsics.Vector512]::Create($y, $to + 0 * $step + 16)
            $c0 = [System.Runtime.Intrinsics.Vector512]::Create($y, $to + 0 * $step + 32)
            $a1 = [System.Runtime.Intrinsics.Vector512]::Create($y, $to + 1 * $step + 0)
            $b1 = [System.Runtime.Intrinsics.Vector512]::Create($y, $to + 1 * $step + 16)
            $c1 = [System.Runtime.Intrinsics.Vector512]::Create($y, $to + 1 * $step + 32)
            $a2 = [System.Runtime.Intrinsics.Vector512]::Create($y, $to + 2 * $step + 0)
            $b2 = [System.Runtime.Intrinsics.Vector512]::Create($y, $to + 2 * $step + 16)
            $c2 = [System.Runtime.Intrinsics.Vector512]::Create($y, $to + 2 * $step + 32)
            $a3 = [System.Runtime.Intrinsics.Vector512]::Create($y, $to + 3 * $step + 0)
            $b3 = [System.Runtime.Intrinsics.Vector512]::Create($y, $to + 3 * $step + 16)
            $c3 = [System.Runtime.Intrinsics.Vector512]::Create($y, $to + 3 * $step + 32)
            $a4 = [System.Runtime.Intrinsics.Vector512]::Create($y, $to + 4 * $step + 0)
            $b4 = [System.Runtime.Intrinsics.Vector512]::Create($y, $to + 4 * $step + 16)
            $c4 = [System.Runtime.Intrinsics.Vector512]::Create($y, $to + 4 * $step + 32)
            $a5 = [System.Runtime.Intrinsics.Vector512]::Create($y, $to + 5 * $step + 0)
            $b5 = [System.Runtime.Intrinsics.Vector512]::Create($y, $to + 5 * $step + 16)
            $c5 = [System.Runtime.Intrinsics.Vector512]::Create($y, $to + 5 * $step + 32)
            $a6 = [System.Runtime.Intrinsics.Vector512]::Create($y, $to + 6 * $step + 0)
            $b6 = [System.Runtime.Intrinsics.Vector512]::Create($y, $to + 6 * $step + 16)
            $c6 = [System.Runtime.Intrinsics.Vector512]::Create($y, $to + 6 * $step + 32)
            $a7 = [System.Runtime.Intrinsics.Vector512]::Create($y, $to + 7 * $step + 0)
            $b7 = [System.Runtime.Intrinsics.Vector512]::Create($y, $to + 7 * $step + 16)
            $c7 = [System.Runtime.Intrinsics.Vector512]::Create($y, $to + 7 * $step + 32)
        }
        for ([int] $k = 0; $k -lt $columns; $k++) {
            [System.Runtime.Intrinsics.Vector512[float]] $u = [System.Runtime.Intrinsics.Vector512]::Create($x, $at)
            [System.Runtime.Intrinsics.Vector512[float]] $v = [System.Runtime.Intrinsics.Vector512]::Create($x, $at + 16)
            [System.Runtime.Intrinsics.Vector512[float]] $z = [System.Runtime.Intrinsics.Vector512]::Create($x, $at + 32)
            [System.Runtime.Intrinsics.Vector512[float]] $w0 = [System.Runtime.Intrinsics.Vector512]::Create($w[$from + 0])
            [System.Runtime.Intrinsics.Vector512[float]] $w1 = [System.Runtime.Intrinsics.Vector512]::Create($w[$from + 1])
            [System.Runtime.Intrinsics.Vector512[float]] $w2 = [System.Runtime.Intrinsics.Vector512]::Create($w[$from + 2])
            [System.Runtime.Intrinsics.Vector512[float]] $w3 = [System.Runtime.Intrinsics.Vector512]::Create($w[$from + 3])
            [System.Runtime.Intrinsics.Vector512[float]] $w4 = [System.Runtime.Intrinsics.Vector512]::Create($w[$from + 4])
            [System.Runtime.Intrinsics.Vector512[float]] $w5 = [System.Runtime.Intrinsics.Vector512]::Create($w[$from + 5])
            [System.Runtime.Intrinsics.Vector512[float]] $w6 = [System.Runtime.Intrinsics.Vector512]::Create($w[$from + 6])
            [System.Runtime.Intrinsics.Vector512[float]] $w7 = [System.Runtime.Intrinsics.Vector512]::Create($w[$from + 7])
            $a0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w0, $u, $a0)
            $b0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w0, $v, $b0)
            $c0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w0, $z, $c0)
            $a1 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w1, $u, $a1)
            $b1 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w1, $v, $b1)
            $c1 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w1, $z, $c1)
            $a2 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w2, $u, $a2)
            $b2 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w2, $v, $b2)
            $c2 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w2, $z, $c2)
            $a3 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w3, $u, $a3)
            $b3 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w3, $v, $b3)
            $c3 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w3, $z, $c3)
            $a4 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w4, $u, $a4)
            $b4 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w4, $v, $b4)
            $c4 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w4, $z, $c4)
            $a5 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w5, $u, $a5)
            $b5 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w5, $v, $b5)
            $c5 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w5, $z, $c5)
            $a6 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w6, $u, $a6)
            $b6 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w6, $v, $b6)
            $c6 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w6, $z, $c6)
            $a7 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w7, $u, $a7)
            $b7 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w7, $v, $b7)
            $c7 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($w7, $z, $c7)
            $at += 48
            $from += 8
        }
        [System.Runtime.Intrinsics.Vector512]::CopyTo($a0, $y, $to + 0 * $step + 0)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($b0, $y, $to + 0 * $step + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($c0, $y, $to + 0 * $step + 32)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($a1, $y, $to + 1 * $step + 0)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($b1, $y, $to + 1 * $step + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($c1, $y, $to + 1 * $step + 32)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($a2, $y, $to + 2 * $step + 0)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($b2, $y, $to + 2 * $step + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($c2, $y, $to + 2 * $step + 32)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($a3, $y, $to + 3 * $step + 0)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($b3, $y, $to + 3 * $step + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($c3, $y, $to + 3 * $step + 32)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($a4, $y, $to + 4 * $step + 0)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($b4, $y, $to + 4 * $step + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($c4, $y, $to + 4 * $step + 32)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($a5, $y, $to + 5 * $step + 0)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($b5, $y, $to + 5 * $step + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($c5, $y, $to + 5 * $step + 32)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($a6, $y, $to + 6 * $step + 0)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($b6, $y, $to + 6 * $step + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($c6, $y, $to + 6 * $step + 32)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($a7, $y, $to + 7 * $step + 0)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($b7, $y, $to + 7 * $step + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($c7, $y, $to + 7 * $step + 32)
    }

    # rows of y += w x over n columns of w that begin at column first, eight rows at a time. x is columns by 48.
    static [void] Rows([float[]] $w, [int] $rows, [int] $columns, [int] $first, [int] $n, [float[]] $x, [int] $at, [float[]] $y, [int] $to, [int] $step, [int] $have) {
        [int] $groups = ($rows + 7) -shr 3
        [bool] $more = $first -gt 0
        for ([int] $g = 0; $g -lt $groups; $g++) {
            [int] $from = 8 * ($g * $columns + $first)
            [int] $row = $to + 8 * $g * $step
            if ([System.Runtime.Intrinsics.Arm.AdvSimd+Arm64]::IsSupported) {
                for ([int] $t = 0; $t -lt $have; $t += 12) { [StudentSmallDecoder]::Twelve($w, $from, $n, $x, $at + $t, $y, $row + $t, $step, $more) }
            } else { [StudentSmallDecoder]::Whole($w, $from, $n, $x, $at, $y, $row, $step, $more) }
        }
    }

    # A work buffer that keeps what was in it.
    static [float[]] Keep([float[][]] $work, [int] $at, [int] $size) {
        [float[]] $kept = $work[$at]
        if ([object]::ReferenceEquals($null, $kept) -or $kept.Length -lt $size) { $kept = [float[]]::new($size); $work[$at] = $kept }
        return $kept
    }

    # Adds a tile to sixteen running sums per channel: the numbers, or with means the squares of what is left of them.
    static [void] Tally([float[]] $x, [int] $at, [int] $channels, [int] $have, [float[]] $sums, [float[]] $means) {
        [int] $lane = [System.Numerics.Vector[float]]::Count
        [int] $end = $have - ($have -band 15)
        [bool] $square = $means.Length -gt 0
        for ([int] $c = 0; $c -lt $channels; $c++) {
            [int] $from = $at + 48 * $c
            if ($square) {
                [System.Numerics.Vector[float]] $m = [System.Numerics.Vector[float]]::new($means[$c])
                for ([int] $q = 0; $q -lt 16; $q += $lane) {
                    [System.Numerics.Vector[float]] $s = [System.Numerics.Vector[float]]::new($sums, 16 * $c + $q)
                    for ([int] $t = $q; $t -lt $end; $t += 16) {
                        [System.Numerics.Vector[float]] $d = [System.Numerics.Vector[float]]::op_Subtraction([System.Numerics.Vector[float]]::new($x, $from + $t), $m)
                        $s = [System.Numerics.Vector]::FusedMultiplyAdd($d, $d, $s)
                    }
                    $s.CopyTo($sums, 16 * $c + $q)
                }
            } else {
                for ([int] $q = 0; $q -lt 16; $q += $lane) {
                    [System.Numerics.Vector[float]] $s = [System.Numerics.Vector[float]]::new($sums, 16 * $c + $q)
                    for ([int] $t = $q; $t -lt $end; $t += 16) { $s = [System.Numerics.Vector[float]]::op_Addition($s, [System.Numerics.Vector[float]]::new($x, $from + $t)) }
                    $s.CopyTo($sums, 16 * $c + $q)
                }
            }
        }
    }

    # What Level multiplies each channel by and adds to it. sums holds the channels' running sums and is used up.
    static [void] Weigh([float[]] $x, [int] $wide, [int] $channels, [int] $frames, [float[]] $gain, [float[]] $shift, [float[]] $sums, [float[]] $means, [float[]] $by, [float[]] $plus) {
        [int] $rest = $frames -band 15
        [int] $last = [int][Math]::Floor(($frames - 1) / 48.0)
        [int] $tail = $wide * $last + $frames - $rest - 48 * $last
        for ([int] $c = 0; $c -lt $channels; $c++) {
            [float] $sum = [System.Runtime.Intrinsics.Vector512]::Sum([System.Runtime.Intrinsics.Vector512]::Create($sums, 16 * $c))
            for ([int] $t = 0; $t -lt $rest; $t++) { $sum = $sum + $x[$tail + 48 * $c + $t] }
            $means[$c] = $sum / $frames
        }
        [Array]::Clear($sums, 0, 16 * $channels)
        for ([int] $k = 0; $k -le $last; $k++) { [StudentSmallDecoder]::Tally($x, $wide * $k, $channels, [Math]::Min(48, $frames - 48 * $k), $sums, $means) }
        for ([int] $c = 0; $c -lt $channels; $c++) {
            [float] $mean = $means[$c]
            [float] $sum = [System.Runtime.Intrinsics.Vector512]::Sum([System.Runtime.Intrinsics.Vector512]::Create($sums, 16 * $c))
            for ([int] $t = 0; $t -lt $rest; $t++) { [float] $e = $x[$tail + 48 * $c + $t] - $mean; $sum = $sum + $e * $e }
            [float] $f = $gain[$c] / [MathF]::Sqrt($sum / $frames + [float]0.00001)
            $by[$c] = $f
            $plus[$c] = $shift[$c] - $f * $mean
            $sums[$c] = $sum / $frames
        }
    }

    # The same from a voice's typical average and spread at one place, so nothing about the passage is asked. steady holds the two for
    # each of the ten places. A place that is still empty is weighed over the passage, and what was found is put there.
    static [void] Hold([float[][]] $steady, [int] $place, [float[]] $x, [int] $wide, [int] $channels, [int] $frames, [float[]] $gain, [float[]] $shift, [float[]] $sums, [float[]] $means, [float[]] $by, [float[]] $plus) {
        if ($steady.Length -eq 0) { [StudentSmallDecoder]::Weigh($x, $wide, $channels, $frames, $gain, $shift, $sums, $means, $by, $plus); return }
        [float[]] $level = $steady[2 * $place]
        [float[]] $spread = $steady[2 * $place + 1]
        if ([object]::ReferenceEquals($null, $level)) {
            [StudentSmallDecoder]::Weigh($x, $wide, $channels, $frames, $gain, $shift, $sums, $means, $by, $plus)
            $level = [float[]]::new($channels)
            $spread = [float[]]::new($channels)
            [Array]::Copy($means, $level, $channels)
            [Array]::Copy($sums, $spread, $channels)
            $steady[2 * $place] = $level
            $steady[2 * $place + 1] = $spread
            return
        }
        if ($level.Length -ne $channels -or $spread.Length -ne $channels) { throw [ArgumentException]::new('Steady levels are for another decoder.') }
        for ([int] $c = 0; $c -lt $channels; $c++) {
            [float] $f = $gain[$c] / [MathF]::Sqrt($spread[$c] + [float]0.00001)
            $by[$c] = $f
            $plus[$c] = $shift[$c] - $f * $level[$c]
        }
    }

    # Level's last step on n channels of a tile, from channel first. Frames past the end become empty.
    static [void] Restore([float[]] $x, [int] $at, [int] $first, [int] $n, [int] $have, [float[]] $by, [float[]] $plus, [float[]] $y, [int] $to, [int] $step) {
        [int] $lane = [System.Numerics.Vector[float]]::Count
        [System.Numerics.Vector[float]] $slope = [System.Numerics.Vector[float]]::new([float]0.2)
        for ([int] $c = 0; $c -lt $n; $c++) {
            [int] $from = $at + 48 * ($first + $c)
            [int] $o = $to + $step * $c
            [System.Numerics.Vector[float]] $f = [System.Numerics.Vector[float]]::new($by[$first + $c])
            [System.Numerics.Vector[float]] $p = [System.Numerics.Vector[float]]::new($plus[$first + $c])
            for ([int] $t = 0; $t -lt $have; $t += $lane) {
                [System.Numerics.Vector[float]] $r = [System.Numerics.Vector]::FusedMultiplyAdd([System.Numerics.Vector[float]]::new($x, $from + $t), $f, $p)
                [System.Numerics.Vector]::Max($r, [System.Numerics.Vector[float]]::op_Multiply($r, $slope)).CopyTo($y, $o + $t)
            }
            if ($have -lt 48) { [Array]::Clear($y, $o + $have, 48 - $have) }
        }
    }

    # Restyled channels gathered onto a few rows that run through the whole sentence, with an empty frame at each end.
    static [void] Gather([float[]] $w, [int] $rows, [int] $channels, [float[]] $x, [int] $wide, [int] $frames, [float[]] $by, [float[]] $plus, [float[]] $y, [int] $step, [float[]] $panel) {
        [int] $k = 0
        for ([int] $t = 0; $t -lt $frames; $t += 48) {
            [int] $have = [Math]::Min(48, $frames - $t)
            for ([int] $c = 0; $c -lt $channels; $c += 128) {
                [int] $n = [Math]::Min(128, $channels - $c)
                [StudentSmallDecoder]::Restore($x, $wide * $k, $c, $n, $have, $by, $plus, $panel, 0, 48)
                [StudentSmallDecoder]::Rows($w, $rows, $channels, $c, $n, $panel, 0, $y, 16 + $t, $step, $have)
            }
            $k++
        }
        for ([int] $r = 0; $r -lt $rows; $r++) { $y[$r * $step + 15] = [float]0; $y[$r * $step + 16 + $frames] = [float]0 }
    }

    # Those rows around each frame of a tile, mixed onto a few more: y is rows by 48.
    static [void] Mix([float[]] $w, [int] $rows, [int] $channels, [float[]] $x, [int] $step, [int] $t, [int] $have, [float[]] $y, [float[]] $panel) {
        [int] $lane = [System.Numerics.Vector[float]]::Count
        [int] $q = 0
        for ([int] $c = 0; $c -lt $channels; $c++) {
            for ([int] $s = 15; $s -lt 18; $s++) {
                [int] $from = $c * $step + $t + $s
                for ([int] $i = 0; $i -lt 48; $i += $lane) { [System.Numerics.Vector[float]]::new($x, $from + $i).CopyTo($panel, $q + $i) }
                $q += 48
            }
        }
        [StudentSmallDecoder]::Rows($w, $rows, 3 * $channels, 0, 3 * $channels, $panel, 0, $y, 0, 48, $have)
    }

    # Whether Play can take this file.
    static [bool] Plays([int[]] $shape) {
        if ($shape[3] -ne 0 -or $shape[4] -lt 1) { return $false }
        for ([int] $b = 0; $b -lt 5; $b++) {
            [int] $s = 5 * (1 + 3 * $b)
            if (($shape[$s + 3] -gt 0) -eq ($b -eq 4) -or $shape[$s + 4] -lt 1 -or $shape[$s + 3] -gt 128 -or $shape[$s + 14] -gt 128 -or $shape[$s + 8] -gt 128 -or $shape[$s + 8] -lt 1 -or $shape[$s + 9] -lt 1 -or $shape[$s + 13] -ne 0 -or $shape[$s + 14] -lt 1) { return $false }
        }
        return $true
    }

    # Run, in tiles. work keeps the buffers between sentences and has fourteen places.
    static [float[]] Play([float[][]] $parts, [int[]] $shape, [float[]] $text, [int[]] $durations, [float[]] $pitch, [float[]] $noise, [float[][]] $work, [float[][]] $steady) {
        [int] $frames = 0
        for ([int] $i = 0; $i -lt $durations.Length; $i++) { $frames += $durations[$i] }
        if ($pitch.Length -ne 2 * $frames -or $noise.Length -ne 2 * $frames -or $text.Length -ne 512 * $durations.Length) { throw [ArgumentException]::new('Decoder clock mismatch.') }
        [int] $lane = [System.Numerics.Vector[float]]::Count
        [int] $tiles = [int][Math]::Floor(($frames + 47) / 48.0)
        [int] $wide = 48 * 1090
        [int] $step = 48 * $tiles + 32
        [int] $long = 96 * $tiles + 32
        [float[]] $x = [StudentSmallDecoder]::Keep($work, 0, $wide * $tiles + 16)
        [float[]] $main = [StudentSmallDecoder]::Keep($work, 1, 48 * 1024 * $tiles)
        [float[]] $one = [StudentSmallDecoder]::Keep($work, 2, 136 * $long)
        [float[]] $low = [StudentSmallDecoder]::Keep($work, 3, 48 * 128 * $tiles)
        [float[]] $two = [StudentSmallDecoder]::Keep($work, 4, 48 * 1024)
        [float[]] $side = [StudentSmallDecoder]::Keep($work, 5, 48 * 1024)
        [float[]] $panel = [StudentSmallDecoder]::Keep($work, 6, 48 * 3 * 1024)
        [float[]] $sums = [StudentSmallDecoder]::Keep($work, 7, 16 * 1096)
        [float[]] $means = [StudentSmallDecoder]::Keep($work, 8, 1096)
        [float[]] $by = [StudentSmallDecoder]::Keep($work, 9, 1096)
        [float[]] $plus = [StudentSmallDecoder]::Keep($work, 10, 1096)
        [float[]] $half = [StudentSmallDecoder]::Keep($work, 11, 48 * 64 * $tiles)
        [float[]] $ends = [StudentSmallDecoder]::Keep($work, 12, 96 * $tiles)
        [float[]] $strip = [StudentSmallDecoder]::Keep($work, 13, 96 + 1096)
        [float[]] $none = [float[]]::new(0)
        # Whether anything has to be weighed over the whole passage.
        [bool] $whole = $steady.Length -eq 0 -or [object]::ReferenceEquals($null, $steady[0])

        # The two control filters, then each phone's 512 numbers held for its frames, and 64 more made from them.
        for ([int] $q = 0; $q -lt 2; $q++) {
            [float[]] $curve = $pitch
            if ($q -eq 1) { $curve = $noise }
            [float[]] $f = $parts[74 + $q]
            for ([int] $t = 0; $t -lt $frames; $t++) {
                [float] $now = $f[3] + $f[1] * $curve[2 * $t] + $f[2] * $curve[2 * $t + 1]
                if ($t -gt 0) { $now = $now + $f[0] * $curve[2 * $t - 1] }
                $ends[48 * $tiles * $q + $t] = $now
            }
        }
        [int] $phone = 0
        [int] $used = 0
        [float[]] $c0 = $parts[53]
        for ([int] $k = 0; $k -lt $tiles; $k++) {
            [int] $have = [Math]::Min(48, $frames - 48 * $k)
            [int] $at = $wide * $k
            [int] $p0 = $phone
            [int] $u0 = $used
            for ([int] $c = 0; $c -lt 512; $c++) {
                [int] $o = $at + 48 * $c
                [int] $rest = $have
                $phone = $p0
                $used = $u0
                # Each hold may write past its end. What follows is written after it.
                while ($rest -gt 0) {
                    [int] $run = [Math]::Min($durations[$phone] - $used, $rest)
                    [System.Numerics.Vector[float]] $v = [System.Numerics.Vector[float]]::new($text[512 * $phone + $c])
                    for ([int] $i = 0; $i -lt $run; $i += $lane) { $v.CopyTo($x, $o + $i) }
                    $o += $run
                    $rest -= $run
                    $used += $run
                    if ($used -eq $durations[$phone]) { $phone++; $used = 0 }
                }
            }
            for ([int] $q = 0; $q -lt 2; $q++) { [Array]::Copy($ends, 48 * ($tiles * $q + $k), $x, $at + 48 * (512 + $q), 48) }
            for ([int] $c = 0; $c -lt 512; $c += 128) { [StudentSmallDecoder]::Rows($parts[1], $shape[4], 512, $c, 128, $x, $at + 48 * $c, $two, 0, 48, $have) }
            [StudentSmallDecoder]::Rows($parts[2], 64, $shape[4], 0, $shape[4], $two, 0, $half, 3072 * $k, 48, $have)
            for ([int] $c = 0; $c -lt 64; $c++) {
                [int] $o = 48 * (64 * $k + $c)
                [System.Numerics.Vector[float]] $v = [System.Numerics.Vector[float]]::new($c0[$c])
                for ([int] $t = 0; $t -lt 48; $t += $lane) { [System.Numerics.Vector[float]]::op_Addition([System.Numerics.Vector[float]]::new($half, $o + $t), $v).CopyTo($half, $o + $t) }
            }
        }

        for ([int] $b = 0; $b -lt 5; $b++) {
            [int] $in = 1090
            if ($b -eq 0) { $in = 514 }
            [int] $p = 3 * (1 + 3 * $b)
            [int] $s = 5 * (1 + 3 * $b)
            [int] $thin = $shape[$s + 14]
            [Array]::Clear($sums, 0, 16 * $in)
            for ([int] $k = 0; $k -lt $tiles; $k++) {
                [int] $have = [Math]::Min(48, $frames - 48 * $k)
                if ($whole) { [StudentSmallDecoder]::Tally($x, $wide * $k, $in, $have, $sums, $none) }
                for ([int] $c = 0; $c -lt $in; $c += 128) { [StudentSmallDecoder]::Rows($parts[$p + 7], $thin, $in, $c, [Math]::Min(128, $in - $c), $x, $wide * $k + 48 * $c, $low, 6144 * $k, 48, $have) }
            }
            [StudentSmallDecoder]::Hold($steady, 2 * $b, $x, $wide, $in, $frames, $parts[54 + 4 * $b], $parts[55 + 4 * $b], $sums, $means, $by, $plus)
            if ($b -eq 4) { break }
            [int] $few = $shape[$s + 3]
            [int] $mixed = $shape[$s + 4]
            [StudentSmallDecoder]::Gather($parts[$p], $few, $in, $x, $wide, $frames, $by, $plus, $one, $step, $panel)
            [Array]::Clear($sums, 0, 16 * 1024)
            for ([int] $k = 0; $k -lt $tiles; $k++) {
                [int] $have = [Math]::Min(48, $frames - 48 * $k)
                [StudentSmallDecoder]::Mix($parts[$p + 1], $mixed, $few, $one, $step, 48 * $k, $have, $two, $panel)
                [StudentSmallDecoder]::Rows($parts[$p + 2], 1024, $mixed, 0, $mixed, $two, 0, $main, 49152 * $k, 48, $have)
                if ($whole) { [StudentSmallDecoder]::Tally($main, 49152 * $k, 1024, $have, $sums, $none) }
            }
            [StudentSmallDecoder]::Hold($steady, 2 * $b + 1, $main, 49152, 1024, $frames, $parts[56 + 4 * $b], $parts[57 + 4 * $b], $sums, $means, $by, $plus)
            $few = $shape[$s + 8]
            $mixed = $shape[$s + 9]
            [StudentSmallDecoder]::Gather($parts[$p + 3], $few, 1024, $main, 49152, $frames, $by, $plus, $one, $step, $panel)
            [float[]] $offset = $parts[48 + $b]
            [System.Numerics.Vector[float]] $h = [System.Numerics.Vector[float]]::new([float]0.70710677)
            for ([int] $k = 0; $k -lt $tiles; $k++) {
                [int] $have = [Math]::Min(48, $frames - 48 * $k)
                [int] $at = $wide * $k
                [StudentSmallDecoder]::Mix($parts[$p + 4], $mixed, $few, $one, $step, 48 * $k, $have, $two, $panel)
                # Eight rows at a time, both branches are written and joined while they are at hand.
                [StudentSmallDecoder]::Rows($parts[$p + 5], 1024, $mixed, 0, $mixed, $two, 0, $x, $at, 48, $have)
                [StudentSmallDecoder]::Rows($parts[$p + 8], 1024, $thin, 0, $thin, $low, 6144 * $k, $side, 0, 48, $have)
                for ([int] $c = 0; $c -lt 1024; $c++) {
                    [System.Numerics.Vector[float]] $v = [System.Numerics.Vector[float]]::new([float]($offset[$c] * [float]0.70710677))
                    [int] $o = $at + 48 * $c
                    [int] $n = 48 * $c
                    for ([int] $t = 0; $t -lt 48; $t += $lane) {
                        [System.Numerics.Vector[float]] $a = [System.Numerics.Vector[float]]::op_Addition([System.Numerics.Vector[float]]::new($x, $o + $t), [System.Numerics.Vector[float]]::new($side, $n + $t))
                        [System.Numerics.Vector]::FusedMultiplyAdd($a, $h, $v).CopyTo($x, $o + $t)
                    }
                }
                if ($b -eq 0) {
                    [Array]::Copy($half, 3072 * $k, $x, $at + 49152, 3072)
                    for ([int] $q = 0; $q -lt 2; $q++) { [Array]::Copy($ends, 48 * ($tiles * $q + $k), $x, $at + 48 * (1088 + $q), 48) }
                }
            }
        }

        # The last block: its first convolution gives both ticks of every frame, from the restyled channels around it. The frame before
        # the first is whatever silences the tick before the first.
        [int] $p4 = 39
        [int] $out = $shape[69]
        [float[]] $edge = $parts[76]
        for ([int] $k = 0; $k -lt $tiles; $k++) {
            [int] $have = [Math]::Min(48, $frames - 48 * $k)
            [int] $after = [Math]::Min(48, $frames - 48 * $k - 48)
            for ([int] $c = 0; $c -lt 1090; $c += 40) {
                [int] $n = [Math]::Min(40, 1090 - $c)
                for ([int] $i = 0; $i -lt $n; $i++) {
                    [int] $j = $c + $i
                    [StudentSmallDecoder]::Restore($x, $wide * $k, $j, 1, $have, $by, $plus, $strip, 16, 48)
                    if ($k -eq 0) { $strip[15] = $edge[$j] * $strip[16] + $edge[1090 + $j] } else { $strip[15] = $strip[96 + $j] }
                    $strip[96 + $j] = $strip[63]
                    $strip[64] = [float]0
                    if ($after -gt 0) {
                        [System.Numerics.Vector[float]] $r = [System.Numerics.Vector]::FusedMultiplyAdd([System.Numerics.Vector[float]]::new($x, $wide * ($k + 1) + 48 * $j), [System.Numerics.Vector[float]]::new($by[$j]), [System.Numerics.Vector[float]]::new($plus[$j]))
                        [System.Numerics.Vector]::Max($r, [System.Numerics.Vector[float]]::op_Multiply($r, [System.Numerics.Vector[float]]::new([float]0.2))).CopyTo($strip, 64)
                    }
                    for ([int] $q = 0; $q -lt 3; $q++) {
                        [int] $o = 48 * (3 * $i + $q)
                        for ([int] $t = 0; $t -lt 48; $t += $lane) { [System.Numerics.Vector[float]]::new($strip, 15 + $q + $t).CopyTo($panel, $o + $t) }
                    }
                }
                [StudentSmallDecoder]::Rows($parts[$p4 + 1], 2 * $out, 3270, 3 * $c, 3 * $n, $panel, 0, $main, 48 * $k, 48 * $tiles, $have)
            }
        }
        [int] $ticks = 2 * $frames
        [System.Runtime.Intrinsics.Vector128[int]] $lower = [System.Runtime.Intrinsics.Vector128]::Create(0, 0, 1, 1)
        [System.Runtime.Intrinsics.Vector128[int]] $upper = [System.Runtime.Intrinsics.Vector128]::Create(2, 2, 3, 3)
        [System.Runtime.Intrinsics.Vector128[float]] $even = [System.Runtime.Intrinsics.Vector128]::AsSingle([System.Runtime.Intrinsics.Vector128]::Create(-1, 0, -1, 0))
        [int] $strips = [int][Math]::Floor(($ticks + 47) / 48.0)
        [float[]] $close = $parts[77]
        [Array]::Clear($sums, 0, 16 * 512)
        for ([int] $k = 0; $k -lt $strips; $k++) {
            [int] $have = [Math]::Min(48, $ticks - 48 * $k)
            for ([int] $c = 0; $c -lt $out; $c++) {
                [int] $o = 48 * $c
                [int] $from = 48 * $tiles * $c + 24 * $k
                [int] $next = $from + 48 * $tiles * $out
                for ([int] $t = 0; $t -lt 24; $t += 4) {
                    [System.Runtime.Intrinsics.Vector128[float]] $first = [System.Runtime.Intrinsics.Vector128]::Create($main, $from + $t)
                    [System.Runtime.Intrinsics.Vector128[float]] $second = [System.Runtime.Intrinsics.Vector128]::Create($main, $next + $t)
                    [System.Runtime.Intrinsics.Vector128]::CopyTo([System.Runtime.Intrinsics.Vector128]::ConditionalSelect($even, [System.Runtime.Intrinsics.Vector128]::Shuffle($first, $lower), [System.Runtime.Intrinsics.Vector128]::Shuffle($second, $lower)), $panel, $o + 2 * $t)
                    [System.Runtime.Intrinsics.Vector128]::CopyTo([System.Runtime.Intrinsics.Vector128]::ConditionalSelect($even, [System.Runtime.Intrinsics.Vector128]::Shuffle($first, $upper), [System.Runtime.Intrinsics.Vector128]::Shuffle($second, $upper)), $panel, $o + 2 * $t + 4)
                }
            }
            [StudentSmallDecoder]::Rows($parts[$p4 + 2], 512, $out, 0, $out, $panel, 0, $x, 24576 * $k, 48, $have)
            # After the last tick there is nothing, not the upsampling's constant.
            if ($k + 1 -eq $strips) { for ([int] $c = 0; $c -lt 512; $c++) { [int] $o = 24576 * $k + 48 * $c + $have - 1; $x[$o] = $x[$o] - $close[$c] } }
            if ($whole) { [StudentSmallDecoder]::Tally($x, 24576 * $k, 512, $have, $sums, $none) }
        }
        [StudentSmallDecoder]::Hold($steady, 9, $x, 24576, 512, $ticks, $parts[72], $parts[73], $sums, $means, $by, $plus)
        [int] $few4 = $shape[73]
        [int] $mixed4 = $shape[74]
        [int] $thin4 = $shape[79]
        [StudentSmallDecoder]::Gather($parts[$p4 + 3], $few4, 512, $x, 24576, $ticks, $by, $plus, $one, $long, $panel)
        [float[]] $field = [float[]]::new(512 * $ticks)
        [float[]] $c1 = $parts[52]
        [System.Runtime.Intrinsics.Vector128[double]] $root = [System.Runtime.Intrinsics.Vector128]::Create([double][float]0.70710677)
        for ([int] $k = 0; $k -lt $strips; $k++) {
            [int] $have = [Math]::Min(48, $ticks - 48 * $k)
            [int] $full = $have - ($have -band 7)
            [StudentSmallDecoder]::Mix($parts[$p4 + 4], $mixed4, $few4, $one, $long, 48 * $k, $have, $two, $panel)
            [StudentSmallDecoder]::Rows($parts[$p4 + 5], 512, $mixed4, 0, $mixed4, $two, 0, $main, 0, 48, $have)
            [int] $odd = 24 * ($k -band 1)
            [int] $k2 = $k -shr 1
            if ($odd -eq 0) { [StudentSmallDecoder]::Rows($parts[$p4 + 8], 512, $thin4, 0, $thin4, $low, 6144 * $k2, $side, 0, 48, [Math]::Min(48, $frames - 48 * $k2)) }
            for ([int] $c = 0; $c -lt 512; $c++) {
                [int] $m = 48 * $c
                [int] $n = $m + $odd
                [int] $o = $c * $ticks + 48 * $k
                [System.Runtime.Intrinsics.Vector128[double]] $own = [System.Runtime.Intrinsics.Vector128]::Create([double]$c1[$c])
                for ([int] $t = 0; $t -lt $full; $t += 8) {
                    [System.Runtime.Intrinsics.Vector128[float]] $held = [System.Runtime.Intrinsics.Vector128]::Create($side, $n + ($t -shr 1))
                    # In double precision until the end, as the sum of three was always taken.
                    [System.Runtime.Intrinsics.Vector128[float]] $made = [System.Runtime.Intrinsics.Vector128]::Create($main, $m + $t)
                    [System.Runtime.Intrinsics.Vector128[float]] $twice = [System.Runtime.Intrinsics.Vector128]::Shuffle($held, $lower)
                    [System.Runtime.Intrinsics.Vector128[double]] $early = [System.Runtime.Intrinsics.Vector128]::Multiply([System.Runtime.Intrinsics.Vector128]::Add([System.Runtime.Intrinsics.Vector128]::Add([System.Runtime.Intrinsics.Vector128]::WidenLower($made), [System.Runtime.Intrinsics.Vector128]::WidenLower($twice)), $own), $root)
                    [System.Runtime.Intrinsics.Vector128[double]] $late = [System.Runtime.Intrinsics.Vector128]::Multiply([System.Runtime.Intrinsics.Vector128]::Add([System.Runtime.Intrinsics.Vector128]::Add([System.Runtime.Intrinsics.Vector128]::WidenUpper($made), [System.Runtime.Intrinsics.Vector128]::WidenUpper($twice)), $own), $root)
                    [System.Runtime.Intrinsics.Vector128]::CopyTo([System.Runtime.Intrinsics.Vector128]::Narrow($early, $late), $field, $o + $t)
                    $made = [System.Runtime.Intrinsics.Vector128]::Create($main, $m + $t + 4)
                    $twice = [System.Runtime.Intrinsics.Vector128]::Shuffle($held, $upper)
                    $early = [System.Runtime.Intrinsics.Vector128]::Multiply([System.Runtime.Intrinsics.Vector128]::Add([System.Runtime.Intrinsics.Vector128]::Add([System.Runtime.Intrinsics.Vector128]::WidenLower($made), [System.Runtime.Intrinsics.Vector128]::WidenLower($twice)), $own), $root)
                    $late = [System.Runtime.Intrinsics.Vector128]::Multiply([System.Runtime.Intrinsics.Vector128]::Add([System.Runtime.Intrinsics.Vector128]::Add([System.Runtime.Intrinsics.Vector128]::WidenUpper($made), [System.Runtime.Intrinsics.Vector128]::WidenUpper($twice)), $own), $root)
                    [System.Runtime.Intrinsics.Vector128]::CopyTo([System.Runtime.Intrinsics.Vector128]::Narrow($early, $late), $field, $o + $t + 4)
                }
                for ([int] $t = $full; $t -lt $have; $t++) { $field[$o + $t] = ($main[$m + $t] + $side[$n + ($t -shr 1)] + $c1[$c]) * [float]0.70710677 }
            }
        }
        return $field
    }

    # A voice's level for one layer: its average, and a few directions taken as far as this sentence's length asks.
    static [float[]] Settle([float[][]] $levels, [int] $at, [int] $directions, [float[]] $shares, [int] $from) {
        [float[]] $sum = [float[]]$levels[$at].Clone()
        for ([int] $k = 0; $k -lt $directions; $k++) {
            [float[]] $step = $levels[20 * ($k + 1) + $at]
            [float] $share = $shares[$from + $k]
            for ([int] $c = 0; $c -lt $sum.Length; $c++) { $sum[$c] = $sum[$c] + $share * $step[$c] }
        }
        return $sum
    }
}

# The 512 numbers per phone that Kokoro's text encoder makes, as a composition whose parts can be exchanged.
# From ProceduralLearning, StudentTextOperation 2b7d90e4-5a3c-4c1f-8e62-91f0b6ad7701, revision 6f1c3a58-0d9e-4b27-a7f4-3ce85d1b0001. It holds no coefficients.
# Everything is token major. Width 512 in and out: three five-token windows, each normalized over its
# channels and bent at zero, then one recurrence in each direction of 256 cells.
class StudentTextOperation {
    # Project for ARM64, two rows at a time: their 32 running sums each fill 16 of its 32 registers, where four rows of 512-bit sums
    # go through memory. The sums and the order they are added up in are the same. columns is a multiple of 32.
    static [void] Pair([float[]] $weights, [int] $w0, [int] $w1, [int] $columns, [float[]] $source, [int] $from, [float[]] $target, [int] $at) {
        [System.Runtime.Intrinsics.Vector128[float]] $a0 = [System.Runtime.Intrinsics.Vector128[float]]::Zero
        [System.Runtime.Intrinsics.Vector128[float]] $a1 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $a2 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $a3 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $a4 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $a5 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $a6 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $a7 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $b0 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $b1 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $b2 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $b3 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $b4 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $b5 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $b6 = $a0
        [System.Runtime.Intrinsics.Vector128[float]] $b7 = $a0
        [int] $end = $from + $columns
        while ($from -lt $end) {
            [System.Runtime.Intrinsics.Vector128[float]] $x0 = [System.Runtime.Intrinsics.Vector128]::Create($source, $from)
            [System.Runtime.Intrinsics.Vector128[float]] $x1 = [System.Runtime.Intrinsics.Vector128]::Create($source, $from + 4)
            [System.Runtime.Intrinsics.Vector128[float]] $x2 = [System.Runtime.Intrinsics.Vector128]::Create($source, $from + 8)
            [System.Runtime.Intrinsics.Vector128[float]] $x3 = [System.Runtime.Intrinsics.Vector128]::Create($source, $from + 12)
            $a0 = [System.Runtime.Intrinsics.Vector128]::FusedMultiplyAdd($x0, [System.Runtime.Intrinsics.Vector128]::Create($weights, $w0), $a0)
            $a1 = [System.Runtime.Intrinsics.Vector128]::FusedMultiplyAdd($x1, [System.Runtime.Intrinsics.Vector128]::Create($weights, $w0 + 4), $a1)
            $a2 = [System.Runtime.Intrinsics.Vector128]::FusedMultiplyAdd($x2, [System.Runtime.Intrinsics.Vector128]::Create($weights, $w0 + 8), $a2)
            $a3 = [System.Runtime.Intrinsics.Vector128]::FusedMultiplyAdd($x3, [System.Runtime.Intrinsics.Vector128]::Create($weights, $w0 + 12), $a3)
            $b0 = [System.Runtime.Intrinsics.Vector128]::FusedMultiplyAdd($x0, [System.Runtime.Intrinsics.Vector128]::Create($weights, $w1), $b0)
            $b1 = [System.Runtime.Intrinsics.Vector128]::FusedMultiplyAdd($x1, [System.Runtime.Intrinsics.Vector128]::Create($weights, $w1 + 4), $b1)
            $b2 = [System.Runtime.Intrinsics.Vector128]::FusedMultiplyAdd($x2, [System.Runtime.Intrinsics.Vector128]::Create($weights, $w1 + 8), $b2)
            $b3 = [System.Runtime.Intrinsics.Vector128]::FusedMultiplyAdd($x3, [System.Runtime.Intrinsics.Vector128]::Create($weights, $w1 + 12), $b3)
            $from += 16; $w0 += 16; $w1 += 16
            $x0 = [System.Runtime.Intrinsics.Vector128]::Create($source, $from)
            $x1 = [System.Runtime.Intrinsics.Vector128]::Create($source, $from + 4)
            $x2 = [System.Runtime.Intrinsics.Vector128]::Create($source, $from + 8)
            $x3 = [System.Runtime.Intrinsics.Vector128]::Create($source, $from + 12)
            $a4 = [System.Runtime.Intrinsics.Vector128]::FusedMultiplyAdd($x0, [System.Runtime.Intrinsics.Vector128]::Create($weights, $w0), $a4)
            $a5 = [System.Runtime.Intrinsics.Vector128]::FusedMultiplyAdd($x1, [System.Runtime.Intrinsics.Vector128]::Create($weights, $w0 + 4), $a5)
            $a6 = [System.Runtime.Intrinsics.Vector128]::FusedMultiplyAdd($x2, [System.Runtime.Intrinsics.Vector128]::Create($weights, $w0 + 8), $a6)
            $a7 = [System.Runtime.Intrinsics.Vector128]::FusedMultiplyAdd($x3, [System.Runtime.Intrinsics.Vector128]::Create($weights, $w0 + 12), $a7)
            $b4 = [System.Runtime.Intrinsics.Vector128]::FusedMultiplyAdd($x0, [System.Runtime.Intrinsics.Vector128]::Create($weights, $w1), $b4)
            $b5 = [System.Runtime.Intrinsics.Vector128]::FusedMultiplyAdd($x1, [System.Runtime.Intrinsics.Vector128]::Create($weights, $w1 + 4), $b5)
            $b6 = [System.Runtime.Intrinsics.Vector128]::FusedMultiplyAdd($x2, [System.Runtime.Intrinsics.Vector128]::Create($weights, $w1 + 8), $b6)
            $b7 = [System.Runtime.Intrinsics.Vector128]::FusedMultiplyAdd($x3, [System.Runtime.Intrinsics.Vector128]::Create($weights, $w1 + 12), $b7)
            $from += 16; $w0 += 16; $w1 += 16
        }
        [float] $l0 = [System.Runtime.Intrinsics.Vector128]::Sum([System.Runtime.Intrinsics.Vector128]::Add($a0, $a4))
        $l0 = $l0 + [System.Runtime.Intrinsics.Vector128]::Sum([System.Runtime.Intrinsics.Vector128]::Add($a1, $a5))
        [float] $u0 = [System.Runtime.Intrinsics.Vector128]::Sum([System.Runtime.Intrinsics.Vector128]::Add($a2, $a6))
        $u0 = $u0 + [System.Runtime.Intrinsics.Vector128]::Sum([System.Runtime.Intrinsics.Vector128]::Add($a3, $a7))
        [float] $s0 = $l0 + $u0
        [float] $l1 = [System.Runtime.Intrinsics.Vector128]::Sum([System.Runtime.Intrinsics.Vector128]::Add($b0, $b4))
        $l1 = $l1 + [System.Runtime.Intrinsics.Vector128]::Sum([System.Runtime.Intrinsics.Vector128]::Add($b1, $b5))
        [float] $u1 = [System.Runtime.Intrinsics.Vector128]::Sum([System.Runtime.Intrinsics.Vector128]::Add($b2, $b6))
        $u1 = $u1 + [System.Runtime.Intrinsics.Vector128]::Sum([System.Runtime.Intrinsics.Vector128]::Add($b3, $b7))
        [float] $s1 = $l1 + $u1
        $target[$at] = $target[$at] + $s0
        $target[$at + 1] = $target[$at + 1] + $s1
    }

    # target[at + r] += weights[r, *] . source[from ..]
    static [void] Project([float[]] $weights, [int] $first, [int] $rows, [int] $columns, [float[]] $source, [int] $from, [float[]] $target, [int] $at) {
        [int] $end = $columns - $columns % 32
        [int] $r = 0
        if ([System.Runtime.Intrinsics.Arm.AdvSimd]::IsSupported -and $end -eq $columns) {
            for (; $r -lt $rows - 1; $r += 2) { [StudentTextOperation]::Pair($weights, $first + $r * $columns, $first + ($r + 1) * $columns, $columns, $source, $from, $target, $at + $r) }
        }
        for (; $r -lt $rows - 3; $r += 4) {
            [int] $w0 = $first + $r * $columns
            [int] $w1 = $w0 + $columns
            [int] $w2 = $w1 + $columns
            [int] $w3 = $w2 + $columns
            [System.Runtime.Intrinsics.Vector512[float]] $a0 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
            [System.Runtime.Intrinsics.Vector512[float]] $a1 = $a0
            [System.Runtime.Intrinsics.Vector512[float]] $a2 = $a0
            [System.Runtime.Intrinsics.Vector512[float]] $a3 = $a0
            [System.Runtime.Intrinsics.Vector512[float]] $b0 = $a0
            [System.Runtime.Intrinsics.Vector512[float]] $b1 = $a0
            [System.Runtime.Intrinsics.Vector512[float]] $b2 = $a0
            [System.Runtime.Intrinsics.Vector512[float]] $b3 = $a0
            for ([int] $i = 0; $i -lt $end; $i += 32) {
                [System.Runtime.Intrinsics.Vector512[float]] $x = [System.Runtime.Intrinsics.Vector512]::Create($source, $from + $i)
                [System.Runtime.Intrinsics.Vector512[float]] $y = [System.Runtime.Intrinsics.Vector512]::Create($source, $from + $i + 16)
                $a0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x, [System.Runtime.Intrinsics.Vector512]::Create($weights, $w0 + $i), $a0)
                $b0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($y, [System.Runtime.Intrinsics.Vector512]::Create($weights, $w0 + $i + 16), $b0)
                $a1 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x, [System.Runtime.Intrinsics.Vector512]::Create($weights, $w1 + $i), $a1)
                $b1 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($y, [System.Runtime.Intrinsics.Vector512]::Create($weights, $w1 + $i + 16), $b1)
                $a2 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x, [System.Runtime.Intrinsics.Vector512]::Create($weights, $w2 + $i), $a2)
                $b2 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($y, [System.Runtime.Intrinsics.Vector512]::Create($weights, $w2 + $i + 16), $b2)
                $a3 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x, [System.Runtime.Intrinsics.Vector512]::Create($weights, $w3 + $i), $a3)
                $b3 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($y, [System.Runtime.Intrinsics.Vector512]::Create($weights, $w3 + $i + 16), $b3)
            }
            [float] $s0 = [System.Runtime.Intrinsics.Vector512]::Sum([System.Runtime.Intrinsics.Vector512]::Add($a0, $b0))
            [float] $s1 = [System.Runtime.Intrinsics.Vector512]::Sum([System.Runtime.Intrinsics.Vector512]::Add($a1, $b1))
            [float] $s2 = [System.Runtime.Intrinsics.Vector512]::Sum([System.Runtime.Intrinsics.Vector512]::Add($a2, $b2))
            [float] $s3 = [System.Runtime.Intrinsics.Vector512]::Sum([System.Runtime.Intrinsics.Vector512]::Add($a3, $b3))
            for ([int] $j = $end; $j -lt $columns; $j++) { [float] $v = $source[$from + $j]; $s0 += $weights[$w0 + $j] * $v; $s1 += $weights[$w1 + $j] * $v; $s2 += $weights[$w2 + $j] * $v; $s3 += $weights[$w3 + $j] * $v }
            $target[$at + $r] = $target[$at + $r] + $s0
            $target[$at + $r + 1] = $target[$at + $r + 1] + $s1
            $target[$at + $r + 2] = $target[$at + $r + 2] + $s2
            $target[$at + $r + 3] = $target[$at + $r + 3] + $s3
        }
        for (; $r -lt $rows; $r++) { [float] $sum = 0; for ([int] $j = 0; $j -lt $columns; $j++) { $sum += $weights[$first + $r * $columns + $j] * $source[$from + $j] }; $target[$at + $r] = $target[$at + $r] + $sum }
    }

    # Direct when rank is 0. Otherwise the source is first reduced to rank numbers: weights holds the reducer, then the expander.
    static [void] Pass([float[]] $weights, [int] $rank, [int] $rows, [int] $columns, [float[]] $source, [int] $from, [float[]] $target, [int] $at, [float[]] $middle) {
        if ($rank -eq 0) { [StudentTextOperation]::Project($weights, 0, $rows, $columns, $source, $from, $target, $at); return }
        for ([int] $k = 0; $k -lt $rank; $k++) { $middle[$k] = 0 }
        [StudentTextOperation]::Project($weights, 0, $rank, $columns, $source, $from, $middle, 0)
        [StudentTextOperation]::Project($weights, $rank * $columns, $rows, $rank, $middle, 0, $target, $at)
    }

    static [void] Bend([float[]] $values, [int] $at, [int] $width, [float[]] $gain, [float[]] $shift, [int] $from) {
        [System.Runtime.Intrinsics.Vector512[float]] $total = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        for ([int] $c = 0; $c -lt $width; $c += 16) { $total = [System.Runtime.Intrinsics.Vector512]::Add($total, [System.Runtime.Intrinsics.Vector512]::Create($values, $at + $c)) }
        [System.Runtime.Intrinsics.Vector512[float]] $mean = [System.Runtime.Intrinsics.Vector512]::Create([float]([System.Runtime.Intrinsics.Vector512]::Sum($total) / $width))
        $total = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        for ([int] $c = 0; $c -lt $width; $c += 16) { [System.Runtime.Intrinsics.Vector512[float]] $e = [System.Runtime.Intrinsics.Vector512]::Subtract([System.Runtime.Intrinsics.Vector512]::Create($values, $at + $c), $mean); $total = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($e, $e, $total) }
        [System.Runtime.Intrinsics.Vector512[float]] $scale = [System.Runtime.Intrinsics.Vector512]::Create([float](1.0 / [MathF]::Sqrt([System.Runtime.Intrinsics.Vector512]::Sum($total) / $width + 0.00001)))
        [System.Runtime.Intrinsics.Vector512[float]] $fifth = [System.Runtime.Intrinsics.Vector512]::Create([float]0.2)
        for ([int] $c = 0; $c -lt $width; $c += 16) {
            [System.Runtime.Intrinsics.Vector512[float]] $v = [System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::Subtract([System.Runtime.Intrinsics.Vector512]::Create($values, $at + $c), $mean), $scale)
            $v = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($v, [System.Runtime.Intrinsics.Vector512]::Create($gain, $from + $c), [System.Runtime.Intrinsics.Vector512]::Create($shift, $from + $c))
            [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Max($v, [System.Runtime.Intrinsics.Vector512]::Multiply($v, $fifth)), $values, $at + $c)
        }
    }

    # 1 / (1 + e^-v)
    static [System.Runtime.Intrinsics.Vector512[float]] Gate([System.Runtime.Intrinsics.Vector512[float]] $v) {
        [System.Runtime.Intrinsics.Vector512[float]] $one = [System.Runtime.Intrinsics.Vector512]::Create([float]1)
        return [System.Runtime.Intrinsics.Vector512]::Divide($one, [System.Runtime.Intrinsics.Vector512]::Add($one, [System.Runtime.Intrinsics.Vector512]::Exp([System.Runtime.Intrinsics.Vector512]::Negate($v))))
    }

    # One window layer over a padded source: two empty tokens on each side.
    static [float[]] Window([float[]] $source, [int] $count, [float[]] $weights, [int] $rank, [float[]] $bias, [int] $layer) {
        [float[]] $target = [float[]]::new(512 * ($count + 4))
        [float[]] $middle = [float[]]::new([Math]::Max(1, $rank))
        for ([int] $t = 0; $t -lt $count; $t++) {
            [Array]::Copy($bias, 512 * $layer, $target, 512 * ($t + 2), 512)
            [StudentTextOperation]::Pass($weights, $rank, 512, 2560, $source, 512 * $t, $target, 512 * ($t + 2), $middle)
        }
        return $target
    }

    static [void] Normalize([float[]] $values, [int] $count, [float[]] $gain, [float[]] $shift, [int] $layer) {
        for ([int] $t = 0; $t -lt $count; $t++) { [StudentTextOperation]::Bend($values, 512 * ($t + 2), 512, $gain, $shift, 512 * $layer) }
    }

    # The first window reads only which symbol stands where, so its products are five rows of a table, added.
    static [float[]] Look([int[]] $rows, [float[]] $table, [int] $symbols) {
        [int] $count = $rows.Length
        [int] $width = [System.Numerics.Vector[float]]::Count
        [float[]] $target = [float[]]::new(512 * ($count + 4))
        for ([int] $t = 0; $t -lt $count; $t++) {
            for ([int] $tap = 0; $tap -lt 5; $tap++) {
                [int] $at = $t + $tap - 2
                if ($at -lt 0 -or $at -ge $count) { continue }
                [int] $from = 512 * ($tap * $symbols + $rows[$at])
                [int] $to = 512 * ($t + 2)
                for ([int] $c = 0; $c -lt 512; $c += $width) {
                    [System.Numerics.Vector[float]] $v = [System.Numerics.Vector[float]]::op_Addition([System.Numerics.Vector[float]]::new($target, $to + $c), [System.Numerics.Vector[float]]::new($table, $from + $c))
                    $v.CopyTo($target, $to + $c)
                }
            }
        }
        return $target
    }

    # One direction. The gates read the token's 512 numbers and the 256 cells' last outputs side by side. trace, when it
    # has room, keeps the 1,024 gate sums of each token and the outputs each step began with. carry, when it has room, holds
    # the 256 last outputs and the 256 cells: the pass goes on from them and leaves its own there for the next piece.
    static [void] Recur([float[]] $source, [int] $count, [float[]] $weights, [int] $rank, [float[]] $bias, [int] $direction, [float[]] $output, [float[]] $trace, [float[]] $before, [float[]] $carry) {
        [float[]] $gates = [float[]]::new(1024)
        [float[]] $inputs = [float[]]::new(768)
        [float[]] $cell = [float[]]::new(256)
        if ($carry.Length -gt 0) { [Array]::Copy($carry, 0, $inputs, 512, 256); [Array]::Copy($carry, 256, $cell, 0, 256) }
        [System.Runtime.Intrinsics.Vector512[float]] $one = [System.Runtime.Intrinsics.Vector512]::Create([float]1)
        [System.Runtime.Intrinsics.Vector512[float]] $two = [System.Runtime.Intrinsics.Vector512]::Create([float]2)
        [float[]] $middle = [float[]]::new([Math]::Max(1, $rank))
        for ([int] $step = 0; $step -lt $count; $step++) {
            [int] $t = $step
            if ($direction -eq 1) { $t = $count - 1 - $step }
            [Array]::Copy($source, 512 * ($t + 2), $inputs, 0, 512)
            [Array]::Copy($bias, 1024 * $direction, $gates, 0, 1024)
            [StudentTextOperation]::Pass($weights, $rank, 1024, 768, $inputs, 0, $gates, 0, $middle)
            if ($trace.Length -gt 0) { [Array]::Copy($gates, 0, $trace, 1024 * $t, 1024); [Array]::Copy($inputs, 512, $before, 256 * $t, 256) }
            # tanh is taken as twice a gate of twice the number, less one.
            for ([int] $c = 0; $c -lt 256; $c += 16) {
                [System.Runtime.Intrinsics.Vector512[float]] $in = [StudentTextOperation]::Gate([System.Runtime.Intrinsics.Vector512]::Create($gates, $c))
                [System.Runtime.Intrinsics.Vector512[float]] $keep = [StudentTextOperation]::Gate([System.Runtime.Intrinsics.Vector512]::Create($gates, 256 + $c))
                [System.Runtime.Intrinsics.Vector512[float]] $out = [StudentTextOperation]::Gate([System.Runtime.Intrinsics.Vector512]::Create($gates, 768 + $c))
                [System.Runtime.Intrinsics.Vector512[float]] $new = [System.Runtime.Intrinsics.Vector512]::Create($gates, 512 + $c)
                $new = [System.Runtime.Intrinsics.Vector512]::Subtract([System.Runtime.Intrinsics.Vector512]::Multiply([StudentTextOperation]::Gate([System.Runtime.Intrinsics.Vector512]::Add($new, $new)), $two), $one)
                [System.Runtime.Intrinsics.Vector512[float]] $held = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($keep, [System.Runtime.Intrinsics.Vector512]::Create($cell, $c), [System.Runtime.Intrinsics.Vector512]::Multiply($in, $new))
                [System.Runtime.Intrinsics.Vector512]::CopyTo($held, $cell, $c)
                $held = [System.Runtime.Intrinsics.Vector512]::Multiply($out, [System.Runtime.Intrinsics.Vector512]::Subtract([System.Runtime.Intrinsics.Vector512]::Multiply([StudentTextOperation]::Gate([System.Runtime.Intrinsics.Vector512]::Add($held, $held)), $two), $one))
                [System.Runtime.Intrinsics.Vector512]::CopyTo($held, $inputs, 512 + $c)
                [System.Runtime.Intrinsics.Vector512]::CopyTo($held, $output, 512 * $t + 256 * $direction + $c)
            }
        }
        if ($carry.Length -gt 0) { [Array]::Copy($inputs, 512, $carry, 0, 256); [Array]::Copy($cell, 0, $carry, 256, 256) }
    }

    # Half precision as stored, in little-endian pairs. Finite values only. PSC does not yet convert System.Half.
    static [float[]] Widen([byte[]] $bytes, [int] $first, [int] $count) {
        [float[]] $values = [float[]]::new($count)
        for ([int] $i = 0; $i -lt $count; $i++) {
            [int] $low = $bytes[$first + 2 * $i]
            [int] $high = $bytes[$first + 2 * $i + 1]
            [int] $rest = ($high -band 127) * 256 + $low
            [float] $v = 0
            if ($rest -ge 1024) { $v = [System.BitConverter]::Int32BitsToSingle(($rest + 114688) * 8192) } else { $v = $rest * 5.9604644775390625E-08 }
            if ($high -ge 128) { $v = -$v }
            $values[$i] = $v
        }
        return $values
    }
}

# The original decoder kept only where its activity goes, with the voice's levels reduced to a few directions, and the small
# text encoder it reads (ProceduralLearning, docs/results/text-encoder-procedure-20261219.md). One file holds all three.
function Open-StudentSmallDecoder([type] $Kernel, [type] $TextKernel, [byte[]] $Bytes) {
    $reader = [IO.BinaryReader]::new([IO.MemoryStream]::new($Bytes))
    if ($reader.ReadString() -cne 'StudentSmallDecoder/1') { throw 'Not a small decoder.' }
    function Read-Numbers { $n = $reader.ReadInt32(); $v = [float[]]::new($n); [Buffer]::BlockCopy($reader.ReadBytes(4 * $n), 0, $v, 0, 4 * $n); , $v }
    $shape = [int[]]::new(80); for ($i = 0; $i -lt 80; $i++) { $shape[$i] = $reader.ReadInt32() }
    $parts = [float[][]]::new(78); for ($i = 0; $i -lt 78; $i++) { $parts[$i] = Read-Numbers }
    $directions = $reader.ReadInt32(); $levels = [float[][]]::new(20 * (1 + $directions)); for ($i = 0; $i -lt $levels.Length; $i++) { $levels[$i] = Read-Numbers }
    $shares = Read-Numbers; $text = $reader.ReadBytes($reader.ReadInt32())
    if ($reader.BaseStream.Position -ne $Bytes.Length) { throw 'The small decoder has another length than its header says.' }
    [pscustomobject]@{ Kernel = $Kernel; Parts = $parts; Shape = $shape; Directions = $directions; Levels = $levels; Shares = $shares; Hold = [float[][]]::new(16); Work = [float[][]]::new(14); Tiled = $Kernel::Plays($shape); Steady = [float[][]]::new(0); Sounds = 0; Text = Read-StudentText $TextKernel $text }
}

# The text encoder's numbers, stored in half precision: a table for the first window, then two windows and two gates.
function Read-StudentText([type] $Kernel, [byte[]] $Bytes) {
    $reader = [IO.BinaryReader]::new([IO.MemoryStream]::new($Bytes)); if ($reader.ReadString() -cne 'StudentText/1') { throw 'Not a text procedure.' }
    $null = $reader.ReadString(); $symbols = [int[]]::new($reader.ReadInt32()); for ($i = 0; $i -lt $symbols.Length; $i++) { $symbols[$i] = $reader.ReadInt32() }
    $ranks = foreach ($i in 0..3) { $reader.ReadInt32() }; $at = [int]$reader.BaseStream.Position; $sizes = @((2560 * $symbols.Length), 1536, 1536)
    foreach ($i in 0..3) { $rows, $columns = $i -lt 2 ? (512, 2560) : (1024, 768); $sizes += ($ranks[$i] ? $ranks[$i] * ($rows + $columns) : $rows * $columns), $rows }
    $blocks = foreach ($size in $sizes) { , $Kernel::Widen($Bytes, $at, $size); $at += 2 * $size }; if ($at -ne $Bytes.Length) { throw 'The text procedure has another length than its header says.' }
    [pscustomobject]@{ Kernel = $Kernel; Ahead = 0; Block = 32; Symbols = $symbols; Ranks = $ranks; Table = $blocks[0]; Gain = $blocks[1]; Shift = $blocks[2]; Weights = $blocks[3, 5, 7, 9]; Bias = $blocks[4, 6, 8, 10] }
}

# What the three windows make of each token. A window reads two tokens on each side, so the three read six.
function Get-StudentTextWindows($Text, [int[]] $Tokens, [int] $First = 0) {
    $count = $Tokens.Length; $rows = [int[]]::new($count); $make = $Text.Kernel
    for ($i = 0; $i -lt $count; $i++) { $rows[$i] = [Array]::IndexOf($Text.Symbols, $Tokens[$i]); if ($rows[$i] -lt 0) { throw "FAIL_INSUFFICIENT_DATA at token $($First + $i) (id $($Tokens[$i])): the small text encoder has no row for it" } }
    $x = $make::Look($rows, $Text.Table, $Text.Symbols.Length); $make::Normalize($x, $count, $Text.Gain, $Text.Shift, 0)
    foreach ($i in 0, 1) { $x = $make::Window($x, $count, $Text.Weights[$i], $Text.Ranks[$i], $Text.Bias[$i], 0); $make::Normalize($x, $count, $Text.Gain, $Text.Shift, $i + 1) }
    , $x
}

# 512 numbers for each token. Half of them come from a pass that reads backward from the end of the text. With Ahead above 0 no end
# is needed, and the text is one stream (Step-StudentTextStream). 16 ahead moves the field by about 0.3 % on Alice
# (docs/results/front-end-stream-20261221.md). 0 is the whole pass.
function Get-StudentTextNumbers($Text, [int[]] $Tokens) {
    if ($Text.Ahead -gt 0) { return , (Step-StudentTextStream (New-StudentTextStream $Text) $Tokens -End) }
    $count = $Tokens.Length; $none = [float[]]::new(0); $make = $Text.Kernel; $x = Get-StudentTextWindows $Text $Tokens
    $numbers = [float[]]::new(512 * $count); $back = [float[]]::new(2048); [Array]::Copy($Text.Bias[3], 0, $back, 1024, 1024)
    $make::Recur($x, $count, $Text.Weights[2], $Text.Ranks[2], $Text.Bias[2], 0, $numbers, $none, $none, $none)
    $make::Recur($x, $count, $Text.Weights[3], $Text.Ranks[3], $back, 1, $numbers, $none, $none, $none)
    , $numbers
}

# Text that arrives in pieces of any size, as one text. Tokens are finished in blocks counted from the start: the forward pass goes on
# from where it was, and each block has a backward pass of its own that begins Ahead tokens past it. So a finished token never
# changes, and where the pieces are cut changes nothing. What is kept does not grow with the text.
function New-StudentTextStream($Text) {
    $back = [float[]]::new(2048); [Array]::Copy($Text.Bias[3], 0, $back, 1024, 1024); $ahead = $Text.Ahead -gt 0 ? $Text.Ahead : 16
    # Made is how many tokens are finished. Held begins at token From, six before the first whose windows are still to come.
    [pscustomobject]@{ Text = $Text; Ahead = $ahead; Block = $Text.Block; Back = $back; Carry = [float[]]::new(512); Made = 0
        Held = [Collections.Generic.List[int]]::new(); From = 0; Seen = 0; Windows = [Collections.Generic.List[float[]]]::new(); Ended = $false }
}

# Takes the next tokens and gives 512 numbers for each token that is now finished, which may be none. End says no more will come.
function Step-StudentTextStream($Stream, [int[]] $Tokens, [switch] $End) {
    if ($Stream.Ended) { throw 'The text has ended.' }
    $text = $Stream.Text; $make = $text.Kernel; $none = [float[]]::new(0); foreach ($token in $Tokens) { $Stream.Held.Add($token) }
    # Windows, for every token whose six to the right are here. Seen counts them, and Windows keeps those not finished yet.
    $here = $Stream.From + $Stream.Held.Count; $sure = $End ? $here : $here - 6
    if ($sure -gt $Stream.Seen -and ($End -or $sure - $Stream.Made -ge $Stream.Block + $Stream.Ahead)) {
        $x = Get-StudentTextWindows $text $Stream.Held.ToArray() $Stream.From
        for ($t = $Stream.Seen; $t -lt $sure; $t++) { $one = [float[]]::new(512); [Array]::Copy($x, 512 * ($t - $Stream.From + 2), $one, 0, 512); $Stream.Windows.Add($one) }
        $Stream.Seen = $sure; $keep = [Math]::Max($Stream.From, $sure - 6); $Stream.Held.RemoveRange(0, $keep - $Stream.From); $Stream.From = $keep
    }
    $ready = $Stream.Windows.Count; $blocks = $End ? [int][Math]::Ceiling($ready / $Stream.Block) : [int][Math]::Max(0, [Math]::Floor(($ready - $Stream.Ahead) / $Stream.Block))
    $done = [Math]::Min($ready, $blocks * $Stream.Block); $numbers = [float[]]::new(512 * $done)
    for ($from = 0; $from -lt $done; $from += $Stream.Block) {
        $own = [Math]::Min($Stream.Block, $ready - $from); $n = [Math]::Min($ready - $from, $own + $Stream.Ahead)
        $part = [float[]]::new(512 * ($n + 4)); for ($t = 0; $t -lt $n; $t++) { [Array]::Copy($Stream.Windows[$from + $t], 0, $part, 512 * ($t + 2), 512) }; $made = [float[]]::new(512 * $n)
        $make::Recur($part, $n, $text.Weights[3], $text.Ranks[3], $Stream.Back, 1, $made, $none, $none, $none)
        $make::Recur($part, $own, $text.Weights[2], $text.Ranks[2], $text.Bias[2], 0, $made, $none, $none, $Stream.Carry)
        [Array]::Copy($made, 0, $numbers, 512 * $from, 512 * $own)
    }
    $Stream.Windows.RemoveRange(0, $done); $Stream.Made += $done; $Stream.Ended = [bool]$End
    , $numbers
}

# Levels that never move: a voice's typical ones (student/Measure-DecoderLevels.ps1) in place of the passage's own, a voice row chosen
# for one length instead of the passage's, and a text encoder that looks 16 sounds ahead. No part of the field then waits for an end.
function Set-StudentSteadyLevels($Decoder, [byte[]] $Bytes) {
    $reader = [IO.BinaryReader]::new([IO.MemoryStream]::new($Bytes)); if ($reader.ReadString() -cne 'StudentDecoderLevels/1') { throw 'Not decoder levels.' }
    $sounds = $reader.ReadInt32(); $steady = [float[][]]::new(20)
    for ($i = 0; $i -lt 20; $i++) { $n = $reader.ReadInt32(); $v = [float[]]::new($n); [Buffer]::BlockCopy($reader.ReadBytes(4 * $n), 0, $v, 0, 4 * $n); $steady[$i] = $v }
    if ($reader.BaseStream.Position -ne $Bytes.Length) { throw 'The decoder levels have another length than they say.' }
    $Decoder.Steady = $steady; $Decoder.Sounds = $sounds; $Decoder.Text.Ahead = 16
}

function Invoke-StudentSmallDecoder($Decoder, [int[]] $Tokens, [int[]] $Durations, [float[]] $Pitch, [float[]] $Noise) {
    $numbers = Get-StudentTextNumbers $Decoder.Text $Tokens; $parts = $Decoder.Parts
    $sounds = $Decoder.Sounds -gt 0 ? $Decoder.Sounds : $Tokens.Length
    for ($i = 0; $i -lt 20; $i++) { $parts[54 + $i] = $Decoder.Kernel::Settle($Decoder.Levels, $i, $Decoder.Directions, $Decoder.Shares, ($sounds - 3) * $Decoder.Directions) }
    if ($Decoder.Steady.Length -and !$Decoder.Tiled) { throw 'Steady levels need a decoder that plays in tiles.' }
    # Both give the same field. Tiled is the fast one, and a file with a whole convolution in its blocks needs the other.
    if ($Decoder.Tiled) { return , $Decoder.Kernel::Play($parts, $Decoder.Shape, $numbers, $Durations, $Pitch, $Noise, $Decoder.Work, $Decoder.Steady) }
    , $Decoder.Kernel::Run($parts, $Decoder.Shape, $numbers, $Durations, $Pitch, $Noise, [float[][]]::new(0), $Decoder.Hold)
}
# END SMALL DECODER

# BEGIN PRONUNCIATION CANDIDATE
# Rows of text in ordinal order, found by halving, so nothing is read before it is asked for. The first field is the name.
class StudentRows {
    hidden [string] $Text
    hidden [Collections.Generic.Dictionary[string, string[]]] $Met = [Collections.Generic.Dictionary[string, string[]]]::new([StringComparer]::Ordinal)
    StudentRows([string] $Text) { $this.Text = $Text }
    [string[]] Row([string] $Name) {
        $row = [string[]]$null; if ($this.Met.TryGetValue($Name, [ref]$row)) { return $row }
        $low = 0; $high = $this.Text.Length
        while ($low -lt $high) {
            $middle = ($low + $high) -shr 1; $start = $middle -gt 0 ? $this.Text.LastIndexOf([char]10, $middle - 1) + 1 : 0; $end = $this.Text.IndexOf([char]10, $middle); if ($end -lt 0) { $end = $this.Text.Length }
            $tab = $this.Text.IndexOf([char]9, $start); $order = [string]::CompareOrdinal($this.Text.Substring($start, $tab - $start), $Name)
            if ($order -eq 0) { $row = $this.Text.Substring($start, $end - $start).Split([char]9); break }
            if ($order -lt 0) { $low = $end + 1 } else { $high = $start }
        }
        if ($this.Met.Count -ge 20000) { $this.Met.Clear() }; $this.Met[$Name] = $row; return $row
    }
}
# One word as dictionaries give it: how it sounds, who says so and what kinds of word it can be (n noun, v verb, a or s adjective, r adverb).
# k is the voice's own dictionary and m Moby. A word's sound is the one both give, or the voice's own where they differ,
# so no list of repairs is laid over a wrong one. Others are the readings the rest give: when the phonemizer already chose one of those from
# the sentence, it stands.
class StudentEntry {
    [string] $Word; [string] $Phones; [string] $Witnesses; [string] $Kinds; [string[]] $Others = @()
    [string] ToString() { return "$($this.Word) $($this.Phones) ($($this.Witnesses))" }
}
class StudentLexicon : StudentRows {
    StudentLexicon([string] $Text) : base($Text) { }
    [StudentEntry] Find([string] $Word) {
        $f = $this.Row($Word); if (!$f) { return $null }
        return [StudentEntry]@{ Word = $f[0]; Phones = $f[1]; Witnesses = $f[2]; Kinds = $f.Length -gt 3 ? $f[3] : ''; Others = $f.Length -gt 4 ? $f[4..($f.Length - 1)] : @() }
    }
    # A word as it stands, or the owner in it: the man's hat has the man's sound and an ending.
    [StudentEntry] Say([string] $Word) {
        $entry = $this.Find($Word); if ($entry -or !$Word.EndsWith("'s")) { return ($entry -and $entry.Phones) ? $entry : $null }
        $owner = $this.Find($Word.Substring(0, $Word.Length - 2)); if (!$owner -or !$owner.Phones) { return $null }
        return [StudentEntry]@{ Word = $Word; Phones = $owner.Phones + ($owner.Phones -cmatch '[szʃʒʧʤ]$' ? 'ɪz' : $owner.Phones -cmatch '[ptkfθ]$' ? 's' : 'z'); Witnesses = $owner.Witnesses }
    }
    # A capital inside a sentence asks for the name first: Reno, Polish. Any other word asks for the plain spelling first.
    [StudentEntry] Say([string] $Text, [bool] $Name) {
        $lower = $Text.ToLowerInvariant().Replace([char]0x2019, [char]39); if ($lower -ceq $Text) { return $this.Say($Text) }
        $entry = $Name ? $this.Say($Text) : $this.Say($lower); if ($entry) { return $entry }
        return $Name ? $this.Say($lower) : $this.Say($Text)
    }
    # What kinds of word this can be, asked of its stem when it is not listed itself.
    [string] KindsOf([string] $Word) {
        $entry = $this.Find($Word); if ($entry -and $entry.Kinds) { return $entry.Kinds }
        foreach ($e in 's|', 'es|', 'ies|y', 'ed|', 'ed|e', 'ing|', 'ing|e', 'ly|', 'ied|y') {
            $a, $b = $e.Split('|'); if (!$Word.EndsWith($a) -or $Word.Length - $a.Length -lt 3) { continue }
            $entry = $this.Find($Word.Substring(0, $Word.Length - $a.Length) + $b); if ($entry -and $entry.Kinds) { return $entry.Kinds }
        }
        return ''
    }
}

# How English sounds behave next to each other, and how this voice writes them (student/sound-rules.tsv). Every sound passes here once, whichever
# source it came from: the dictionary when it is built, and a word made from parts or letters when it is said.
class StudentSoundRule {
    [string] $Relation; [regex] $Words; [regex] $Sound; [string] $Becomes; [string] $Source
    [string] ToString() { return $this.Relation }
}
class StudentSoundRules {
    [StudentSoundRule[]] $Rules; [Func[string, bool]] $IsWord
    StudentSoundRules([string] $Text, [Func[string, bool]] $IsWord) {
        $this.IsWord = $IsWord
        $this.Rules = foreach ($line in $Text.Split([char]10)) {
            if (!$line -or $line[0] -ceq '#') { continue }; $f = $line.TrimEnd([char]13).Split([char]9)
            [StudentSoundRule]@{ Relation = $f[0]; Words = $f[1] ? [regex]::new($f[1]) : $null; Sound = [regex]::new($f[2]); Becomes = $f[3]; Source = $f[4] }
        }
    }
    [string] Write([string] $Word, [string] $Phones, [Collections.Generic.List[string]] $Because) {
        foreach ($rule in $this.Rules) {
            if (!$rule.Sound.IsMatch($Phones)) { continue }
            if ($rule.Words) { $m = $rule.Words.Match($Word); if (!$m.Success -or ($m.Groups['word'].Success -and !$this.IsWord.Invoke($m.Groups['word'].Value))) { continue } }
            $next = $rule.Sound.Replace($Phones, $rule.Becomes); if ($next -cne $Phones) { $Phones = $next; if ($null -ne $Because) { $Because.Add($rule.Relation) } }
        }
        return $Phones
    }
}

# Which of a word's readings a sentence means. One learner weighs all the evidence at once, and every clue is a row with a weight, learned from
# sentences whose reading is known (student/reader.tsv). Three things speak:
#   u  what stands around the word favours a kind of word: noun, verb, adjective, adverb. Shared by all words, so it reads words never studied.
#   p  what kind of word fits the place, learned from words that are only ever one kind.
#   w  what this word's own sentences taught.
# Evidence keeps the clues that decided, strongest first.
class StudentReader : StudentRows {
    [StudentLexicon] $Book; [double[]] $Weights; [double[]] $Usual; [Collections.Generic.HashSet[string]] $Small
    hidden static [regex] $Tokens = [regex]::new("[A-Za-z][A-Za-z'’]*|[0-9]+|[^\sA-Za-z0-9]", 'CultureInvariant')
    StudentReader([string] $Text, [StudentLexicon] $Book) : base($Text) {
        $this.Book = $Book; $this.Weights = [double[]]$this.Row('*weights')[1].Split(' '); $this.Usual = [double[]]$this.Row('*kinds')[1].Split(' ')
        $this.Small = [Collections.Generic.HashSet[string]]::new([string[]]$this.Row('*small')[1].Split(' '), [StringComparer]::Ordinal)
    }
    # Every word with more than one reading, each reading with its sound, its kinds and how many senses it has.
    [Collections.Generic.Dictionary[string, object]] Readings() {
        $all = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal); $at = $this.Text.IndexOf("`nr ") + 1
        while ($at -gt 0 -and $at + 2 -lt $this.Text.Length -and $this.Text[$at] -ceq [char]'r' -and $this.Text[$at + 1] -ceq [char]' ') {
            $end = $this.Text.IndexOf([char]10, $at); $f = $this.Text.Substring($at + 2, $end - $at - 2).Split([char]9); $list = [Collections.Generic.List[object]]::new()
            for ($i = 1; $i -lt $f.Length; $i++) { $x = $f[$i].Split('|'); $list.Add([pscustomobject]@{ Phones = $x[0]; Roles = [string[]]$x[1].Split(','); Senses = [int]$x[2]; Source = 'reader' }) }
            $all[$f[0]] = $list; $at = $end + 1
        }
        return $all
    }
    # Whether this word was studied, and not only its kinds.
    [bool] Studied([string] $Word) { return $null -ne $this.Row("w $Word b") }
    static [double] Sum([double[]] $Logs) { $top = [Linq.Enumerable]::Max($Logs); $t = 0.0; foreach ($x in $Logs) { $t += [Math]::Exp($x - $top) }; return $top + [Math]::Log($t) }
    # A word in a place: itself when it is one of the small ones, else the kinds it can be.
    hidden [string] Part([string] $Word) {
        if ($this.Small.Contains($Word) -or !$Word -or ![char]::IsLetter($Word[0])) { return $Word }
        $entry = $this.Book.Find($Word); if ($entry -and $entry.Kinds) { return '#' + $entry.Kinds.Replace('s', 'a') }
        foreach ($e in 'ies|y', 'es|', 's|') { $a, $b = $e.Split('|'); if ($Word.EndsWith($a) -and $Word.Length -gt 4) { $entry = $this.Book.Find($Word.Substring(0, $Word.Length - $a.Length) + $b); if ($entry -and $entry.Kinds) { return '#' + ($entry.Kinds -creplace '[^nv]', '').ToUpperInvariant() } } }
        if ($Word.EndsWith('ed')) { return '#D' }; if ($Word.EndsWith('ing')) { return '#G' }; return '#?'
    }
    # Readings have Phones, Roles and Senses. Returns a score for each, natural log odds.
    [double[]] Weigh([string] $Sentence, [int] $At, $Readings, [Collections.Generic.List[object]] $Evidence) {
        $words = @([StudentReader]::Tokens.Matches($Sentence)); $n = $words.Count; $i = 0; for ($j = 0; $j -lt $n; $j++) { if ($words[$j].Index -le $At -and $At -lt $words[$j].Index + $words[$j].Length) { $i = $j; break } }
        $text = [string[]]::new($n); for ($j = 0; $j -lt $n; $j++) { $text[$j] = $words[$j].Value }; $low = [string[]]::new($n); for ($j = 0; $j -lt $n; $j++) { $low[$j] = $text[$j].ToLowerInvariant() }
        $g = @{}; for ($d = -4; $d -le 3; $d++) { $j = $i + $d; $g[$d] = $j -ge 0 -and $j -lt $n ? $low[$j] : '<e>' }; $me = $low[$i]
        $clues = [Collections.Generic.List[string]]::new(); $clues.Add('b')
        foreach ($d in -3, -2, -1, 1, 2) {
            $w = $g[$d]; $clues.Add("$d=$w")
            if ($w -cmatch '^[a-z]+$') { $k = $this.Book.KindsOf($w); $clues.Add("$($d):$($k ? $k : '?')"); $clues.Add("$d~$($w.Substring([Math]::Max(0, $w.Length - 3)))") }
            if ($d -eq -1 -or $d -eq 1) { $j = $i + $d; $clues.Add("$d^$($j -ge 0 -and $j -lt $n -and [char]::IsUpper($text[$j][0]) ? 'A' : 'a')") }
        }
        $clues.Add("-2-1=$($g[-2])_$($g[-1])"); $clues.Add("-1+1=$($g[-1])_$($g[1])"); $clues.Add("cap$([char]::IsUpper($text[$i][0]) -and $i -gt 0)"); $clues.Add($me.EndsWith('s') ? "sfx$($me.Substring([Math]::Max(0, $me.Length - 3)))" : 'sfx-')
        # What the surroundings say of the kind, and what this word was taught.
        $kinds = [double[]]::new(5); $count = $Readings.Count; $own = [double[]]::new($count)
        foreach ($clue in $clues) {
            $row = $this.Row("u $clue"); if ($row) { $v = [double[]]$row[1].Split(' '); for ($k = 0; $k -lt 5; $k++) { $kinds[$k] += $v[$k] }; if ($null -ne $Evidence) { $Evidence.Add(@($clue, 'kind', $row[1])) } }
            $row = $this.Row("w $me $clue"); if ($row) { for ($f = 1; $f -lt $row.Length; $f++) { $p, $v = $row[$f].Split(' '); for ($k = 0; $k -lt $count; $k++) { if ($Readings[$k].Phones -ceq $p) { $own[$k] += [double]$v } } }; if ($null -ne $Evidence) { $Evidence.Add(@($clue, 'word', ($row[1..($row.Length - 1)] -join ', '))) } }
        }
        # What fits the place.
        $c = @{}; for ($d = -4; $d -le 3; $d++) { if ($d) { $c[$d] = $this.Part($g[$d]) } }
        $place = [Collections.Generic.List[string]]::new(); $place.Add('b'); foreach ($d in -4, -3, -2, -1, 1, 2, 3) { $place.Add("$d$($c[$d])") }; foreach ($d in -2, -1, 1) { $place.Add("$($d)w$($g[$d])") }
        foreach ($x in @(-2, -1), @(-1, 1), @(-3, -2), @(1, 2), @(-3, -1), @(-2, 1)) { $place.Add("$($x[0]),$($x[1])=$($c[$x[0]]),$($c[$x[1]])") }
        $place.Add("L3=$($c[-3]),$($c[-2]),$($c[-1])"); $place.Add("M=$($c[-2]),$($c[-1]),$($c[1])"); $place.Add("L4=$($c[-4]),$($c[-3]),$($c[-2]),$($c[-1])"); $place.Add("M4=$($c[-3]),$($c[-2]),$($c[-1]),$($c[1])")
        $fits = [double[]]::new(4); foreach ($clue in $place) { $row = $this.Row("p $clue"); if ($row) { $v = [double[]]$row[1].Split(' '); for ($k = 0; $k -lt 4; $k++) { $fits[$k] += $v[$k] } } }
        $whole = [StudentReader]::Sum($fits); for ($k = 0; $k -lt 4; $k++) { $fits[$k] -= $whole + $this.Usual[$k] }
        $scores = [double[]]::new($count)
        for ($r = 0; $r -lt $count; $r++) {
            $a = [Collections.Generic.List[double]]::new(); $b = [Collections.Generic.List[double]]::new()
            foreach ($role in $Readings[$r].Roles) { $k = 'nvard'.IndexOf([string]$role); if ($k -eq 4) { $k = 1 }; if ($role.Length -eq 1 -and $k -ge 0) { $a.Add($kinds[$k]); $b.Add($fits[$k]) } }; if (!$a.Count) { $a.Add($kinds[4]) }
            $scores[$r] = [StudentReader]::Sum($a.ToArray()) + $this.Weights[0] * [Math]::Log(1 + $Readings[$r].Senses) + ($Readings[$r].Senses ? 0 : $this.Weights[1]) + ($b.Count ? $this.Weights[2] * [StudentReader]::Sum($b.ToArray()) : 0)
        }
        $whole = [StudentReader]::Sum($scores); for ($r = 0; $r -lt $count; $r++) { $scores[$r] = [Math]::Max($scores[$r] - $whole, -20.7) + $own[$r] }
        return $scores
    }
}

# Readings the shipping phonemizer lost or chose by the previous word alone, chosen again from retained relations.
# R word phones roles senses source: one reading. C word phones source: a listed pronunciation two sources contradict.
# V place effect: verb against not-verb. K word reading term weight: company in labelled sentences. S: company in WordNet.
function Read-StudentReadings([string] $Text) {
    $result = [pscustomobject]@{ Words = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal); Corrections = [Collections.Generic.Dictionary[string, string[]]]::new([StringComparer]::Ordinal)
        Verb = [Collections.Generic.Dictionary[string, double]]::new([StringComparer]::Ordinal); Company = [Collections.Generic.Dictionary[string, double]]::new([StringComparer]::Ordinal)
        Meaning = [Collections.Generic.Dictionary[string, double]]::new([StringComparer]::Ordinal); Prior = [Collections.Generic.Dictionary[string, double[]]]::new([StringComparer]::Ordinal) }
    foreach ($line in $Text.Split("`n")) {
        $c = $line.TrimEnd("`r").Split("`t")
        switch -CaseSensitive ($c[0]) {
            'R' { if (!$result.Words.ContainsKey($c[1])) { $result.Words[$c[1]] = [Collections.Generic.List[object]]::new() }; $result.Words[$c[1]].Add([pscustomobject]@{ Phones = $c[2]; Roles = $c[3].Split(','); Senses = [int]$c[4]; Source = $c[5] }) }
            'C' { $result.Corrections[$c[1]] = [string[]]($c[2], $c[3]) }
            'V' { $result.Verb[$c[1]] = [double]$c[2] }
            'P' { $result.Prior[$c[1]] = [double[]]$c[2].Split(' ') }
            'K' { $result.Company["$($c[1])`t$($c[2])`t$($c[3])"] = [double]$c[4] }
            'S' { $result.Meaning["$($c[1])`t$($c[2])`t$($c[3])"] = [double]$c[4] }
        }
    }
    $result
}

function Split-StudentWords([string] $Text) {
    $words = [Collections.Generic.List[object]]::new()
    # A word is letters and digits, with an apostrophe where a letter follows it. Anything else is one mark at a time.
    foreach ($m in [regex]::Matches($Text, "[\p{L}\p{Nd}](?:[\p{L}\p{Nd}]|['\u2019](?=\p{L}))*|[^\p{L}\p{Nd} \-]", 'CultureInvariant, Singleline')) {
        $s = $m.Value
        if ([char]::IsLetterOrDigit($s[0])) { $s = $s.Replace([char]0x2019, [char]39); $words.Add([pscustomobject]@{ Text = $s; Lower = $s.ToLowerInvariant(); At = $m.Index; Mark = $false }) }
        # Words with the marks between them: a mark or an edge stands where a word would.
        elseif (!$words.Count -or !$words[-1].Mark) { $words.Add([pscustomobject]@{ Text = $s; Lower = $s; At = $m.Index; Mark = $true }) }
    }
    , $words
}

# What a word can be, with its ending; a mark, number or edge is itself.
function Get-StudentWordKind([type] $Lexicon, $Words, [int] $At) {
    if ($At -lt 0) { return '^' }; if ($At -ge $Words.Count) { return '$' }; $word = $Words[$At].Lower
    if ($Words[$At].Mark) { return $word }; if ([char]::IsDigit($word[0])) { return '#' }
    $id = $Lexicon::Find($word); $bits = $id -lt 0 ? 0 : ($Lexicon::Capabilities($id) -band 15)
    $end = $word.Length -le 4 ? '' : $word.EndsWith('ing') ? 'g' : $word.EndsWith('ed') ? 'd' : $word.EndsWith('ly') ? 'y' : $word.EndsWith('s') ? 's' : ''
    "$bits$end"
}

# The word beside a place. A contraction before it stands for the auxiliary it ends in: don't is not, he'll is will.
function Get-StudentNeighbour($Words, [int] $At, [switch] $Before) {
    if ($At -lt 0) { return '^' }; if ($At -ge $Words.Count) { return '$' }; $word = $Words[$At].Lower
    if ($Before) { $mark = $word.LastIndexOf([char]39); if ($mark -gt 0) { switch ($word.Substring($mark)) { "'t" { return 'not' }; "'ll" { return 'will' }; "'d" { return 'would' }; "'ve" { return 'have' }; "'re" { return 'are' }; "'m" { return 'am' } } } }
    $word
}

function Get-StudentRolePlaces([type] $Lexicon, $Words, [int] $At) {
    $p = Get-StudentNeighbour $Words ($At - 1) -Before; $n = Get-StudentNeighbour $Words ($At + 1); $pp = Get-StudentNeighbour $Words ($At - 2) -Before
    $pk, $nk, $ppk, $nnk = foreach ($d in -1, 1, -2, 2) { Get-StudentWordKind $Lexicon $Words ($At + $d) }
    $end = $Words[$At].Lower.EndsWith('s') ? 's' : ''
    , [string[]]("p $p", "n $n", "pn $pk $nk", "pp $ppk $pk", "nn $nk $nnk", "pw $p $nk", "qw $pp $pk", "kw $pk $n", "ww $pp $p", "e $end $p")
}

function Get-StudentStem([string] $Word) {
    if ($Word.Length -gt 4 -and $Word.EndsWith('ies')) { return $Word.Substring(0, $Word.Length - 3) + 'y' }
    if ($Word.Length -gt 3 -and $Word.EndsWith('s') -and !$Word.EndsWith('ss')) { return $Word.Substring(0, $Word.Length - 1) }
    $Word
}

function Get-StudentCompany([type] $Lexicon, $Words, [int] $At) {
    $set = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    for ($i = 0; $i -lt $Words.Count; $i++) { if ($i -ne $At -and !$Words[$i].Mark -and $Words[$i].Lower.Length -gt 2) { $null = $set.Add((Get-StudentStem $Words[$i].Lower)) } }
    $null = $set.Add('<' + (Get-StudentNeighbour $Words ($At - 1) -Before)); $null = $set.Add('>' + (Get-StudentNeighbour $Words ($At + 1)))
    $null = $set.Add('<<' + (Get-StudentWordKind $Lexicon $Words ($At - 1))); $null = $set.Add('>>' + (Get-StudentWordKind $Lexicon $Words ($At + 1)))
    if (Test-StudentName $Words $At) { $null = $set.Add('^Name') }
    , $set
}

# A capital where the sentence does not ask for one, beside words that have none.
function Test-StudentName($Words, [int] $At) {
    if (![char]::IsUpper($Words[$At].Text[0]) -or !$At -or ($Words[$At - 1].Mark -and $Words[$At - 1].Text -cmatch '[.!?:"“]')) { return $false }
    foreach ($w in $Words) { if (!$w.Mark -and $w.Text.Length -gt 3 -and [char]::IsLower($w.Text[0])) { return $true } }
    $false
}

# Frames: the first pattern that fits the sentence around a word settles its sound. The sentence is in small letters, a space
# between words and marks, hyphens gone, and the word itself is _.
function Read-StudentFrames([string[]] $Lines) {
    $frames = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    foreach ($line in $Lines) { if (!$line -or $line[0] -ceq [char]'#') { continue }; $f = $line.Split(' | ', 4); if ($f.Length -ne 4) { throw "FAIL_FRAMES $line" }; if (!$frames.ContainsKey($f[0])) { $frames[$f[0]] = [Collections.Generic.List[object]]::new() }
        $frames[$f[0]].Add([pscustomobject]@{ Phones = $f[1]; Why = $f[2]; Fits = [regex]::new($f[3], 'CultureInvariant') }) }
    , $frames
}
function Find-StudentFrame($Frames, $Words, [int] $At) {
    $list = $null; if (!$Frames.TryGetValue($Words[$At].Lower, [ref]$list)) { return }
    $text = [Text.StringBuilder]::new(); for ($i = 0; $i -lt $Words.Count; $i++) { if ($i) { $null = $text.Append(' ') }; $null = $text.Append($i -eq $At ? '_' : $Words[$i].Lower) }; $text = $text.ToString()
    foreach ($frame in $list) { if ($frame.Fits.IsMatch($text)) { return $frame } }
}

# One score for every reading; the log odds are natural. The decision keeps every alternative and its score.
function Select-StudentReading($Table, [type] $Lexicon, $Words, [int] $At, [string] $Sentence = '', [double] $Least = 0.7, [double] $PriorShare = 0.5, [double] $CompanyShare = 0.5, [double] $RoleShare = 2.5, [double] $SenseShare = 1, [double] $MeaningShare = 1) {
    $word = $Words[$At].Lower; $readings = $Table.Words[$word]; $name = Test-StudentName $Words $At
    $scores = [double[]]::new($readings.Count); $basis = [Collections.Generic.List[string]]::new(); $value = 0.0
    $reader = $Table.PSObject.Properties['Reader'] ? $Table.Reader : $null; if ($reader) { $scores = $reader.Weigh($Sentence, $Words[$At].At, $readings, $null); $basis.Add('evidence') }
    $verb = $reader ? 0 : @($readings.Where({ $_.Roles -ccontains 'v' })).Count; $other = @($readings.Where({ $_.Roles -ccontains 'n' -or $_.Roles -ccontains 'a' -or $_.Roles -ccontains 'r' })).Count
    $role = 0.0
    if ($verb -and $other) { $role = $Table.Verb['bias']; $places = Get-StudentRolePlaces $Lexicon $Words $At; foreach ($place in $places) { if ($Table.Verb.TryGetValue($place, [ref]$value)) { $role += $value } }; $basis.Add('role') }
    $prior = [double[]]$null; $measured = !$reader -and $Table.Prior.TryGetValue($word, [ref]$prior)
    $company = $reader ? $null : (Get-StudentCompany $Lexicon $Words $At); if ($measured) { $basis.Add('company') }
    $names = @($readings.Where({ $_.Roles -ccontains 'name' })).Count; if ($names -and $names -lt $readings.Count) { $basis.Add('name') }
    for ($k = 0; $k -lt $scores.Length; $k++) {
        $roles = $readings[$k].Roles; $isVerb = $roles -ccontains 'v'; $isOther = $roles -ccontains 'n' -or $roles -ccontains 'a' -or $roles -ccontains 'r'
        if ($isVerb -and !$isOther) { $scores[$k] += $RoleShare * $role } elseif ($isOther -and !$isVerb) { $scores[$k] -= $RoleShare * $role }
        if ($measured) { $scores[$k] += $PriorShare * $prior[$k]; foreach ($term in $company) { if ($Table.Company.TryGetValue("$word`t$k`t$term", [ref]$value)) { $scores[$k] += $CompanyShare * $value } } }
        elseif (!$reader) {
            $scores[$k] += $readings[$k].Source.Contains('no such sense') ? -3 : $SenseShare * [Math]::Log(1 + $readings[$k].Senses); 
        }
        $about = 0.0
            foreach ($term in $company) { if ($Table.Meaning.TryGetValue("$word`t$k`t$term", [ref]$value)) { $about += $value } }
            if ($about) { $scores[$k] += $MeaningShare * $about; if (!$basis.Contains('meaning')) { $basis.Add('meaning') } }
        # A name row speaks only for a capital, and a capital speaks for a name row where one is kept apart.
        if ($names -and $names -lt $readings.Count) { if ($roles.Count -eq 1 -and $roles[0] -ceq 'name') { $scores[$k] += $name ? 3 : -6 } elseif ($roles -ccontains 'name' -and $name) { $scores[$k] += 2 } }
    }
    # What the passage said earlier, when someone is keeping it. It stands in for evidence this sentence lacks, so it counts
    # for less the more the sentence itself says, how common each reading is left out.
    $recalled = $null; if ($Table.PSObject.Properties['Recall'] -and $Table.Recall.TryGetValue($word, [ref]$recalled)) {
        $here = [double[]]$scores.Clone(); if ($measured) { for ($k = 0; $k -lt $here.Length; $k++) { $here[$k] -= $PriorShare * $prior[$k] } }; [Array]::Sort($here)
        $room = [Math]::Max(0.0, 1 - ($here[-1] - $here[-2]) / $recalled.Hold); if ($room) { $scores[$recalled.Reading] += $recalled.Hold * $room; $basis.Add('recall') }
    }
    $frame = $Table.PSObject.Properties['Frames'] ? (Find-StudentFrame $Table.Frames $Words $At) : $null
    if ($frame) { $top = [Linq.Enumerable]::Max($scores); for ($k = 0; $k -lt $scores.Length; $k++) { if ($readings[$k].Phones -ceq $frame.Phones) { $scores[$k] = $top + 3; $basis.Add("frame $($frame.Why)") } } }
    $best = 0; for ($k = 1; $k -lt $scores.Length; $k++) { if ($scores[$k] -gt $scores[$best]) { $best = $k } }
    $margin = [double]::PositiveInfinity; for ($k = 0; $k -lt $scores.Length; $k++) { if ($k -ne $best) { $margin = [Math]::Min($margin, $scores[$best] - $scores[$k]) } }
    [pscustomobject]@{ Word = $Words[$At].Text; At = $Words[$At].At; Phones = $readings[$best].Phones; Source = $readings[$best].Source; Basis = $basis -join '+'; Margin = $margin
        Status = $margin -ge ($reader -and $reader.Studied($word) ? 0 : $Least) ? 'Resolved' : 'InsufficientEvidence'; Alternatives = @(for ($k = 0; $k -lt $scores.Length; $k++) { [pscustomobject]@{ Phones = $readings[$k].Phones; Roles = $readings[$k].Roles -join ','; Source = $readings[$k].Source; Score = $scores[$k] } }) }
}
# The same sounds but for stress, flaps and which weak vowel: nothing to change.
function Test-StudentSameReading([string] $Left, [string] $Right) {
    $plain = foreach ($p in $Left, $Right) { $stress = $p.IndexOf([char]'ˈ'); $vowels = ($p -creplace '[^AIOWYɑɔəæɛɜɪiʊuʌᵻ]', '').Length; $s = $p.Replace('ˌ', '').Replace('ɔɹ', 'Oɹ').Replace('ʌ', 'ə').Replace('ɜ', 'ə'); if ($vowels -gt 1) { $s = $s -creplace '(?<!ˈ)[ɪɛiᵻ]', 'ə' }; $s = $s -creplace '[dɾ](?=[əO])', 't'; , @($s.Replace('ˈ', ''), $(if ($vowels -gt 1 -and $stress -ge 0) { ($p.Substring(0, $stress) -creplace '[^AIOWYɑɔəæɛɜɪiʊuʌᵻ]', '').Length } else { 0 })) }
    $plain[0][0] -ceq $plain[1][0] -and $plain[0][1] -eq $plain[1][1]
}

# A reading as the phonemizer would have polished it: a lone vowel takes the stress it had, and t or d is flapped.
function ConvertTo-StudentSpoken([string] $Phones, [string] $Was) {
    $spoken = $Phones.Replace('ᵻ', 'ɪ'); $vowels = 'AIOWYɑɔəæɛɜɪiʊuʌ'
    if ($spoken.IndexOf([char]'ˈ') -lt 0 -and $Was.IndexOf([char]'ˈ') -ge 0) { $spoken = [regex]::new("[$vowels]").Replace($spoken, { param($m) 'ˈ' + ($m.Value -ceq 'ə' ? 'ʌ' : $m.Value) }, 1) }
    $spoken
}

# A contraction keeps its first word's reading. The phonemizer holds these in its table of weak forms but reads the
# letters before the apostrophe as a listed word, so does in doesn't becomes more than one doe.
function Get-StudentContraction($Weak, [string] $Word, [string] $Was) {
    $host_ = ''; $phones = ''
    if ($Word.IndexOf([char]39) -gt 0 -and $Weak.TryGetValue($Word, [ref]$phones)) { return $phones }
    if ($Word.EndsWith("n't") -and $Weak.TryGetValue($Word.Substring(0, $Word.Length - 3), [ref]$host_) -and !'AIOWYɑɔəæɛɜɪiʊuʌ'.Contains($host_[-1])) {
        $phones = $host_ + 'ənt'; if (($phones -creplace '[ˈˌAIOWYɑɔəæɛɜɪiʊuʌ]', '') -ceq ($Was -creplace '[ˈˌAIOWYɑɔəæɛɜɪiʊuʌ]', '')) { return $phones }
    }
}

# Puts new readings into a pronounced sentence. An edit is where, how much goes, and what comes.
function Edit-StudentPhones($Result, $Edits) {
    $phones = [string]$Result.KokoroPhones
    # Every later token, marks included, moves by what the changes before it added. Edits come in order, so each token takes
    # the running total of the edits before its place.
    $count = $Edits.Count; $at = [int[]]::new($count); $sum = [int[]]::new($count + 1)
    for ($i = 0; $i -lt $count; $i++) { $at[$i] = $Edits[$i][0]; $sum[$i + 1] = $sum[$i] + $Edits[$i][2].Length - $Edits[$i][1] }
    $p = 0; $last = -1
    foreach ($token in $Result.Tokens) {
        if ($null -eq $token.EmissionStart) { continue }
        $start = [int]$token.EmissionStart; $end = [int]$token.EmissionEnd; if ($start -lt $last) { $p = 0 }; $last = $start
        while ($p -lt $count -and $at[$p] -lt $start) { $p++ }; $q = $p; while ($q -lt $count -and ($at[$q] -le $start -or $at[$q] -lt $end)) { $q++ }
        if ($sum[$p]) { $token.EmissionStart = $start + $sum[$p] }; if ($sum[$q]) { $token.EmissionEnd = $end + $sum[$q] }
    }
    for ($i = $Edits.Count - 1; $i -ge 0; $i--) { $phones = $phones.Remove($Edits[$i][0], $Edits[$i][1]).Insert($Edits[$i][0], $Edits[$i][2]) }
    $Result.KokoroPhones = $phones
}

# The frontend with the candidate's readings, for every operation that takes one. Nothing else in it changes.
# Decisions names each word with a retained reading, what it was, what it became and why. An undecided word, or one whose
# reading holds a symbol in Unvoiced, keeps the shipping pronunciation.
function Open-StudentReadings($Frontend, $Table, [string] $Unvoiced = 'ʒ', [double] $Least = 0.7, $Book = $null) {
    $shipping = $Frontend.Pronounce; $lexicon = $shipping.Method.DeclaringType.Assembly.GetType('Lexicon', $true)
    $weak = $shipping.Method.DeclaringType.Assembly.GetType('CorePolish', $true)::Weak()
    # Words whose readings differ in nothing the table can weigh, as the before a vowel: no sentence decides them, so none is asked.
    $weighed = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal); foreach ($key in $Table.Meaning.Keys) { $null = $weighed.Add($key.Substring(0, $key.IndexOf([char]9))) }
    $idle = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($key in $Table.Words.Keys) { $r = $Table.Words[$key]; if ($r.Count -gt 1 -and !$weighed.Contains($key) -and !$Table.Prior.ContainsKey($key) -and !@($r.Where({ "$($_.Roles)" -or $_.Senses -ne $r[0].Senses -or $_.Source.Contains('no such sense') })).Count) { $null = $idle.Add($key) } }
    $pronounce = {
        param([string] $Sentence)
        $result = $shipping.Invoke($Sentence); $decisions = [Collections.Generic.List[object]]::new()
        $result | Add-Member -NotePropertyName Decisions -NotePropertyValue $decisions -Force
        if (!$result.Complete -or !$result.KokoroPhones) { return $result }
        $words = Split-StudentWords $Sentence; $phones = [string]$result.KokoroPhones; $edits = [Collections.Generic.List[object]]::new(); $tokens = @{}
        foreach ($token in $result.Tokens) { $tokens[[int]$token.SourceStart] = $token }
        for ($i = 0; $i -lt $words.Count; $i++) {
            $word = $words[$i].Lower; if ($words[$i].Mark) { continue }
            $correction = [string[]]$null; $decision = $null; if ($idle.Contains($word) -and ($Book ? $weak.ContainsKey($word) : !$Table.Corrections.ContainsKey($word))) { continue }
            # The dictionary's word, but for the small ones the phonemizer already weakens by their place.
            $entry = $null; if ($Book) { if (!$weak.ContainsKey($word)) { $entry = $Book.Say($words[$i].Text, (Test-StudentName $words $i)) } } else { $null = $Table.Corrections.TryGetValue($word, [ref]$correction) }
            if ($entry) { $correction = [string[]]($entry.Phones, "Lexicon $($entry.Witnesses)"); $stands = $Table.Words.ContainsKey($word) ? $null : $tokens[$words[$i].At]; if ($stands -and $stands.Pron) { foreach ($other in $entry.Others) { if (Test-StudentSameReading $stands.Pron $other) { $correction = [string[]]($stands.Pron, "Lexicon $($entry.Witnesses), another reading"); break } } } }
            if ($Table.Words.ContainsKey($word)) { $decision = Select-StudentReading $Table $lexicon $words $i $Sentence $Least
                # Where nothing beside the word decides, a corrected reading stands in for the released default.
                if ($decision.Status -cne 'Resolved' -and $correction) { $decision.Phones = $correction[0]; $decision.Source = $correction[1]; $decision.Basis = 'correction'; $decision.Status = 'Resolved' } }
            elseif ($correction) { $decision = [pscustomobject]@{ Word = $words[$i].Text; At = $words[$i].At; Phones = $correction[0]; Source = $correction[1]; Basis = 'correction'; Margin = [double]::PositiveInfinity; Status = 'Resolved'; Alternatives = @() } }
            $token = $tokens[$words[$i].At]
            if (!$decision -and $token -and $word.IndexOf([char]39) -gt 0 -and ($held = Get-StudentContraction $weak $word $token.Pron)) { $decision = [pscustomobject]@{ Word = $words[$i].Text; At = $words[$i].At; Phones = $held; Source = 'phonemizer weak forms'; Basis = 'contraction'; Margin = [double]::PositiveInfinity; Status = 'Resolved'; Alternatives = @() } }
            if (!$decision) { continue }
            $was = $token ? [string]$token.Pron : ''
            $decision | Add-Member -NotePropertyMembers @{ Was = $was; Spoken = $was }; $decisions.Add($decision)
            if (!$was -or $null -eq $token.EmissionStart -or $token.SourceEnd - $token.SourceStart -ne $words[$i].Text.Length) { $decision.Status = 'NotAligned'; continue }
            if ($decision.Status -cne 'Resolved') { continue }; if ((Test-StudentSameReading $was $decision.Phones) -and !@($decision.Alternatives.Where({ $_.Phones -cne $decision.Phones -and $_.Phones.Replace('ˈ', '').Replace('ˌ', '') -ceq $was.Replace('ˈ', '').Replace('ˌ', '').Replace('ɾ', 't') })).Count) { if ($Book) { $token.PronunciationSource = "Readings $($decision.Basis)" }; continue }
            if ($decision.Phones.IndexOfAny($Unvoiced.ToCharArray()) -ge 0 -and $was.IndexOfAny($Unvoiced.ToCharArray()) -lt 0) { $decision.Status = 'Unvoiced'; continue }
            if ($phones.Substring($token.EmissionStart, $was.Length) -cne $was) { $decision.Status = 'NotAligned'; continue }
            $spoken = ConvertTo-StudentSpoken $decision.Phones $was; if (!$Book) { $spoken = $spoken -creplace '(?<=[AIOWYɑɔəæɛɜɪiʊuʌ])[td](?=(?:[əɪi]|O$))', 'ɾ' }   # the older composition, kept as it was
            $edits.Add(@([int]$token.EmissionStart, $was.Length, $spoken)); $token.Resolve($spoken)
            $token.PronunciationSource = "Readings $($decision.Basis)"; $token.Alternatives = [string[]]@($decision.Alternatives.Phones); $decision.Spoken = $spoken
        }
        Edit-StudentPhones $result $edits
        $result
    }.GetNewClosure()
    # It carries its own functions, so it works from any scope, and an error stops instead of leaving the shipping reading.
    $held = @{}; foreach ($name in 'Edit-StudentPhones', 'Split-StudentWords', 'Get-StudentWordKind', 'Get-StudentNeighbour', 'Get-StudentRolePlaces', 'Get-StudentStem', 'Get-StudentCompany', 'Find-StudentFrame', 'Test-StudentName', 'Select-StudentReading', 'Test-StudentSameReading', 'ConvertTo-StudentSpoken', 'Get-StudentContraction') { $held[$name] = (Get-Command $name -CommandType Function).Definition }
    & $pronounce.Module { param($Held) $script:ErrorActionPreference = 'Stop'; foreach ($name in $Held.Keys) { Set-Item "function:script:$name" $Held[$name] } } $held
    $pronounce = [Func[string, object]] $pronounce
    [pscustomobject]@{ Pronounce = $pronounce; Vocab = $Frontend.Vocab; Styles = $Frontend.Styles }
}

# Reads a passage a sentence at a time and remembers what may decide a later word: which earlier sentence pointed most
# strongly to one meaning of it, or the last place the word itself was clear. A clue is a row of word, reading, term, weight;
# the weight is the log of how much more often the term stands with that meaning than in ordinary sentences. Clues are added
# within one sentence only, because over a long passage weak ones pile up by chance. Evidence beside the word still counts,
# so a later sentence can overrule what is remembered. Because and Sentence say what decided and where it was said.
function Open-StudentPassage($Readings, $Table, [string] $Clues, [double] $Least = 5, [double] $Hold = 3) {
    $terms = [Collections.Generic.Dictionary[string, Collections.Generic.List[object]]]::new([StringComparer]::Ordinal); $count = @{}
    foreach ($line in $Clues.Split("`n", [StringSplitOptions]::RemoveEmptyEntries)) {
        $f = $line.TrimEnd("`r").Split("`t"); $at = -1; $known = $Table.Words[$f[0]]
        for ($i = 0; $i -lt $known.Count; $i++) { if ($known[$i].Phones -ceq $f[1]) { $at = $i } }; if ($at -lt 0) { throw "No reading $($f[1]) of $($f[0])." }
        $count[$f[0]] = $known.Count; $list = $null; if (!$terms.TryGetValue($f[2], [ref]$list)) { $list = [Collections.Generic.List[object]]::new(); $terms[$f[2]] = $list }
        $list.Add([pscustomobject]@{ Word = $f[0]; Reading = $at; Weight = [double]::Parse($f[3], [cultureinfo]::InvariantCulture) })
    }
    $Table | Add-Member -NotePropertyName Recall -NotePropertyValue ([Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)) -Force
    $read = {
        param([string[]] $Sentences)
        $Table.Recall.Clear(); if ($Readings.PSObject.Properties['Forget']) { & $Readings.Forget }
        $keep = { param($word, $reading, $strength, $because, $n) $Table.Recall[$word] = [pscustomobject]@{ Reading = $reading; Hold = $Hold; Strength = $strength; Because = $because; Sentence = $n } }
        try {
            for ($n = 0; $n -lt $Sentences.Count; $n++) {
                $result = $Readings.Pronounce.Invoke($Sentences[$n]); $old = $null; $list = $null
                foreach ($d in $result.Decisions) {
                    $word = $d.Word.ToLowerInvariant(); if (!$count.ContainsKey($word)) { continue }
                    if ($d.Basis.Contains('recall') -and $Table.Recall.TryGetValue($word, [ref]$old)) { $d | Add-Member -NotePropertyMembers @{ Because = $old.Because; Sentence = $old.Sentence } }
                }
                $sums = @{}; $why = @{}; $seen = [Collections.Generic.HashSet[string]]::new(); $said = Split-StudentWords $Sentences[$n]
                foreach ($w in $said) {
                    $term = Get-StudentStem $w.Lower; if ($w.Mark -or !$seen.Add($term) -or !$terms.TryGetValue($term, [ref]$list)) { continue }
                    foreach ($x in $list) { if (!$sums[$x.Word]) { $sums[$x.Word] = [double[]]::new($count[$x.Word]); $why[$x.Word] = @{} }; $sums[$x.Word][$x.Reading] += $x.Weight; $why[$x.Word][$x.Reading] = @($why[$x.Word][$x.Reading]) + $w.Text }
                }
                foreach ($word in $sums.Keys) {
                    $s = $sums[$word]; $best = [Array]::IndexOf($s, [Linq.Enumerable]::Max($s)); $next = 0.0; for ($i = 0; $i -lt $s.Length; $i++) { if ($i -ne $best) { $next = [Math]::Max($next, $s[$i]) } }
                    $strength = $s[$best] - $next; if ($strength -lt $Least) { continue }
                    # A sentence that also holds the word settles it, whatever was remembered.
                    if ($said.Lower -ccontains $word -or !$Table.Recall.TryGetValue($word, [ref]$old) -or $strength -gt $old.Strength) { & $keep $word $best $strength ((@($why[$word][$best]) -ne $null) -join ', ') $n }
                }
                $result
            }
        } finally { $Table.Recall.Clear(); if ($Readings.PSObject.Properties['Forget']) { & $Readings.Forget } }
    }.GetNewClosure()
    [pscustomobject]@{ Read = $read; Pronounce = $Readings.Pronounce; Vocab = $Readings.Vocab; Styles = $Readings.Styles }
}

# The Hexagon generator's host coefficients for one passage, made where the passage is read. Each AdaIN channel's Ka and Mb
# come from the voice row, its levels from the passage's length, voicing and pitch, and then K, M and S with the integer
# arithmetic of src/kernels/Kokoro.AdaInTurnsCoefficients.ps1. The same steps as Set-OfflineGeneratorStyle,
# Set-OfflineGeneratorLevels and ConvertTo-KokoroGeneratorStageCoefficients, without writing the generator's tables.
class StudentGeneratorStyle {
    # A site's weights with four channels side by side: for each four, the four gains' weights for one style number, then the four
    # offsets', then the next style number.
    static [float[]] Turn([float[]] $w, [int] $width) {
        [int] $c = [int]($w.Length / (2 * $width))
        if ($c % 4 -or $w.Length -ne 2 * $width * $c) { throw [ArgumentException]::new('Invalid generator sites.') }
        [float[]] $turned = [float[]]::new($w.Length)
        for ([int] $ch = 0; $ch -lt $c; $ch++) {
            [int] $to = 2 * $width * ($ch - ($ch -band 3)) + ($ch -band 3)
            for ([int] $j = 0; $j -lt $width; $j++) { $turned[$to + 8 * $j] = $w[$ch * $width + $j]; $turned[$to + 8 * $j + 4] = $w[($c + $ch) * $width + $j] }
        }
        return $turned
    }

    # What only the voice decides, for every channel in site order: Ka, then Mb. fc is turned. Each sum runs in double precision
    # through the style numbers in order.
    static [long[]] Voice([float[][]] $fc, [float[][]] $bias, [float[][]] $alpha, [float[][]] $normWeight, [float[][]] $normBias, [int[]] $sites, [float[]] $style) {
        [int] $count = $fc.Length; [int] $width = $style.Length; [int] $channels = 0
        if ($count -lt 1 -or $sites.Length -ne 3 * $count) { throw [ArgumentException]::new('Invalid generator sites.') }
        for ([int] $s = 0; $s -lt $count; $s++) { if ($sites[3 * $s] % 4) { throw [ArgumentException]::new('Invalid generator sites.') }; $channels += $sites[3 * $s] }
        [long[]] $made = [long[]]::new(2 * $channels); [double[]] $gains = [double[]]::new(4); [double[]] $offsets = [double[]]::new(4)
        [double] $up = [Math]::Pow(2, 37); [double] $down = [Math]::Pow(2, 22); [int] $at = 0
        for ([int] $s = 0; $s -lt $count; $s++) {
            [int] $c = $sites[3 * $s]
            [float[]] $w = $fc[$s]; [float[]] $b = $bias[$s]; [float[]] $a = $alpha[$s]; [float[]] $nw = $normWeight[$s]; [float[]] $nb = $normBias[$s]
            [int] $next = 0
            for ([int] $ch = 0; $ch -lt $c; $ch += 4) {
                [System.Runtime.Intrinsics.Vector128[float]] $start = [System.Runtime.Intrinsics.Vector128]::Create($b, $ch)
                [System.Runtime.Intrinsics.Vector128[double]] $one = [System.Runtime.Intrinsics.Vector128]::Create([double]1)
                [System.Runtime.Intrinsics.Vector128[double]] $g = [System.Runtime.Intrinsics.Vector128]::Add($one, [System.Runtime.Intrinsics.Vector128]::WidenLower($start))
                [System.Runtime.Intrinsics.Vector128[double]] $h = [System.Runtime.Intrinsics.Vector128]::Add($one, [System.Runtime.Intrinsics.Vector128]::WidenUpper($start))
                $start = [System.Runtime.Intrinsics.Vector128]::Create($b, $c + $ch)
                [System.Runtime.Intrinsics.Vector128[double]] $o = [System.Runtime.Intrinsics.Vector128]::WidenLower($start)
                [System.Runtime.Intrinsics.Vector128[double]] $p = [System.Runtime.Intrinsics.Vector128]::WidenUpper($start)
                for ([int] $j = 0; $j -lt $width; $j++) {
                    [System.Runtime.Intrinsics.Vector128[double]] $v = [System.Runtime.Intrinsics.Vector128]::Create([double]$style[$j])
                    [System.Runtime.Intrinsics.Vector128[float]] $x = [System.Runtime.Intrinsics.Vector128]::Create($w, $next)
                    [System.Runtime.Intrinsics.Vector128[float]] $y = [System.Runtime.Intrinsics.Vector128]::Create($w, $next + 4)
                    $g = [System.Runtime.Intrinsics.Vector128]::Add($g, [System.Runtime.Intrinsics.Vector128]::Multiply([System.Runtime.Intrinsics.Vector128]::WidenLower($x), $v))
                    $h = [System.Runtime.Intrinsics.Vector128]::Add($h, [System.Runtime.Intrinsics.Vector128]::Multiply([System.Runtime.Intrinsics.Vector128]::WidenUpper($x), $v))
                    $o = [System.Runtime.Intrinsics.Vector128]::Add($o, [System.Runtime.Intrinsics.Vector128]::Multiply([System.Runtime.Intrinsics.Vector128]::WidenLower($y), $v))
                    $p = [System.Runtime.Intrinsics.Vector128]::Add($p, [System.Runtime.Intrinsics.Vector128]::Multiply([System.Runtime.Intrinsics.Vector128]::WidenUpper($y), $v))
                    $next += 8
                }
                [System.Runtime.Intrinsics.Vector128]::CopyTo($g, $gains, 0); [System.Runtime.Intrinsics.Vector128]::CopyTo($h, $gains, 2); [System.Runtime.Intrinsics.Vector128]::CopyTo($o, $offsets, 0); [System.Runtime.Intrinsics.Vector128]::CopyTo($p, $offsets, 2)
                for ([int] $k = 0; $k -lt 4; $k++) {
                    [double] $gain = $gains[$k]; [double] $offset = $offsets[$k]
                    if ($nb.Length -gt 0) { $offset += $gain * $nb[$ch + $k] }
                    if ($nw.Length -gt 0) { $gain *= $nw[$ch + $k] }
                    $made[$at] = [long][Math]::Round($gain * $a[$ch + $k] * $up / [Math]::PI)
                    $made[$channels + $at] = [int][Math]::Round($offset * $a[$ch + $k] * $down / [Math]::PI)
                    $at++
                }
            }
        }
        return $made
    }

    # The voice's numbers with the levels that this pitch asks for: K, M and S of every site.
    static [byte[]] Levels([long[]] $voice, [int[]] $sites, [int[]] $steps, [float[]] $levels, [float[]] $pitch) {
        [int] $count = [int]($sites.Length / 3); [int] $n = $pitch.Length
        if ($count -lt 1 -or $sites.Length -ne 3 * $count -or $n -lt 1) { throw [ArgumentException]::new('Invalid generator sites.') }
        [int] $voiced = 0; [double] $sum = 0.0; [double] $squares = 0.0
        for ([int] $i = 0; $i -lt $n; $i++) { [double] $hertz = $pitch[$i]; if ($hertz -gt 10) { $voiced++; $sum += $hertz; $squares += $hertz * $hertz } }
        [double] $mean = 200.0; [double] $spread = 0.0
        # The variance is rounded to whole Hz squared, as [Math]::Max(0, x) does in PowerShell, where the levels were learned.
        if ($voiced -gt 0) { $mean = $sum / $voiced; $spread = [Math]::Sqrt([double][Math]::Max(0, [int][Math]::Round($squares / $voiced - $mean * $mean))) }
        [double] $t1 = [Math]::Log([double]$n); [double] $t2 = 100.0 / $n; [double] $t3 = [double]$voiced / $n; [double] $t4 = $mean / 200; [double] $t5 = $spread / 50
        [int] $channels = [int]($levels.Length / 12)
        [int] $total = 0
        for ([int] $s = 0; $s -lt $count; $s++) { $total += $sites[3 * $s] }
        if ($total -ne $channels -or $steps.Length -ne $channels -or $voice.Length -ne 2 * $channels) { throw [ArgumentException]::new('Invalid generator levels.') }
        [int[]] $out = [int[]]::new(3 * $channels)
        [int] $at = 0
        for ([int] $s = 0; $s -lt $count; $s++) {
            [int] $c = $sites[3 * $s]; [int] $km = $sites[3 * $s + 2]
            if ($km % 4) { throw [ArgumentException]::new('Invalid generator sites.') }
            $km = $km -shr 2
            for ([int] $ch = 0; $ch -lt $c; $ch++) {
                [long] $ka = $voice[$at]
                [double] $variance = 0.0 + $levels[$at]; $variance += $t1 * $levels[2 * $channels + $at]; $variance += $t2 * $levels[4 * $channels + $at]
                $variance += $t3 * $levels[6 * $channels + $at]; $variance += $t4 * $levels[8 * $channels + $at]; $variance += $t5 * $levels[10 * $channels + $at]
                [double] $shift = 0.0 + $levels[$channels + $at]; $shift += $t1 * $levels[3 * $channels + $at]; $shift += $t2 * $levels[5 * $channels + $at]
                $shift += $t3 * $levels[7 * $channels + $at]; $shift += $t4 * $levels[9 * $channels + $at]; $shift += $t5 * $levels[11 * $channels + $at]
                [double] $deviation = [Math]::Exp($variance / 2); [double] $average = [Math]::Round($shift * $deviation * 65535)
                [double] $size = [Math]::Abs([double]$ka); [double] $unit = 1073741824.0; [int] $power = 30
                while ($unit / $deviation -gt 2147483647 -or $size * $unit / $deviation -gt 1.8e19) { $unit /= 2; $power-- }
                if ($unit / $deviation -lt 1000 -or [Math]::Abs($average) -gt 2147483647) { throw [ArgumentException]::new("Level out of range at channel $at.") }
                if ($power -lt 1) { throw [ArgumentException]::new("Unexpected level unit at channel $at.") }
                # K = sign(Ka) min((|Ka| a + b/2) / b, 2^31 - 1), where b is 2 to the power, in 64-bit halves.
                [long] $ratio = [long][Math]::Round($unit / $deviation)
                [long] $magnitude = [Math]::Abs($ka); [long] $high = $magnitude -shr 32; [long] $low = $magnitude -band 4294967295
                [long] $upper = $high * $ratio; [long] $k = 2147483647
                if ($upper -le (2147483647 -shr (32 - $power))) { $k = [Math]::Min([long]2147483647, ($upper -shl (32 - $power)) + (($low * $ratio + ([long]1 -shl ($power - 1))) -shr $power)) }
                if ($ka -lt 0) { $k = -$k }
                # M = Mb - sign(K c) min((|K c| + e/2) / e, 2^31 - 1), e = 65535 * 2^15. Floor, corrected in whole numbers.
                [long] $product = $k * [long]$average; [long] $near = [Math]::Abs($product) + 1073725440
                [long] $taken = [long][Math]::Floor([double]$near / 2147450880.0)
                while ($taken * 2147450880 -gt $near) { $taken-- }
                while (($taken + 1) * 2147450880 -le $near) { $taken++ }
                $taken = [Math]::Min($taken, [long]2147483647)
                if ($product -lt 0) { $taken = -$taken }
                [long] $m = ($voice[$channels + $at] - $taken) -band 4294967295
                if ($m -gt 2147483647) { $m -= 4294967296 }
                $out[$km + $ch] = [int]$k
                $out[$km + $c + $ch] = [int]$m
                $out[$km + 2 * $c + $ch] = $steps[$at]
                $at++
            }
        }
        [byte[]] $bytes = [byte[]]::new(12 * $channels)
        [Buffer]::BlockCopy($out, 0, $bytes, 0, $bytes.Length)
        return $bytes
    }
}

# A person in a passage, and what the passage said about how their name sounds. A later statement about the same person
# replaces the earlier one, which is kept. Nothing here outlives the passage.
class StudentPerson {
    StudentPerson() {}
    [string[]] $Names = @()             # what else they are called: Major, Anna
    [string] $Surname
    [StudentStatement[]] $Statements = @()
}
class StudentStatement {
    StudentStatement() {}
    [string] $Spelling
    [string] $Sound
    [string] $Like                      # the word it was said to sound like
    [string] $Text                      # the sentence that said so
    [int] $Sentence
    [bool] $Replaced
    [StudentPerson] $Person
}

# The frontend with names said as the passage said they are: "Read, pronounced like the color red". The sound stays with the
# person, so a title or first name picks between two people who share a spelling, and where nothing does the name keeps its
# usual reading as InsufficientEvidence. People holds what was established; Forget ends the passage.
function Open-StudentNames($Frontend) {
    $people = [Collections.Generic.List[StudentPerson]]::new(); $state = @{ Sentence = -1; Last = $null; Named = @() }
    $like = [regex]"(?:(?<!\p{L})(?!(?:It|This|That|He|She|They|Which|In|Actually|No)\b)(?<name>\p{Lu}\p{Ll}+)[^.;!?\p{Lu}]{0,30}?)?\b(?:pronounced|spoken|said)\s+(?:(?:exactly|just)\s+)?(?:like|as|the same as|to sound like)\s+(?:the\s+|a\s+|an\s+)?(?:(?:colou?r|word|name|plant|metal)\s+)?[""'\u201C\u2018]?(?<like>\p{L}+)"
    $called = [regex]'\b(?:call(?:ed|s)?|named?|nicknamed)\s+(?:him|her|them)\s+(?<name>\p{Lu}\p{Ll}+)'
    $surname = [regex]'\b(?:[Hh]is|[Hh]er|[Tt]heir|whose)\s+(?:sur|last |family )name\s+(?:was|is)\s+(?<name>\p{Lu}\p{Ll}+)'
    $sound = { param($word) $t = @($Frontend.Pronounce.Invoke("$word.").Tokens.Where({ $_.Word -and $_.Pron }))[0]; if ($t) { [string]$t.Pron } }.GetNewClosure()
    # The capitalised words standing directly before a word: a title, a first name, or both.
    $before = { param($words, $at) $names = @(); for ($i = $at - 1; $i -ge 0 -and !$words[$i].Mark -and [char]::IsUpper($words[$i].Text[0]); $i--) { $names = @($words[$i].Text) + $names }; , [string[]]$names }
    $pronounce = {
        param([string] $Sentence)
        $result = $Frontend.Pronounce.Invoke($Sentence); $state.Sentence++; if (!$result.Complete -or !$result.KokoroPhones) { return $result }
        $words = Split-StudentWords $Sentence
        foreach ($m in $called.Matches($Sentence)) { $state.Last = [StudentPerson]@{ Names = @($m.Groups['name'].Value) }; $people.Add($state.Last) }
        $m = $surname.Match($Sentence); if ($m.Success -and $state.Last -and !$state.Last.Surname) { $state.Last.Surname = $m.Groups['name'].Value }
        $m = $like.Match($Sentence)
        if ($m.Success) {
            $name = $m.Groups['name'].Value; $person = $null; $names = [string[]]@()
            if ($name) {
                $at = -1; for ($i = 0; $i -lt $words.Count; $i++) { if ($words[$i].At -eq $m.Groups['name'].Index) { $at = $i } }
                # The name is the last of a run: Anna Read, pronounced.
                while ($at -ge 0 -and $at + 1 -lt $words.Count -and !$words[$at + 1].Mark -and [char]::IsUpper($words[$at + 1].Text[0])) { $at++ }
                $name = $words[$at].Text; $names = & $before $words $at
                if ($state.Last -and $state.Last.Surname -ceq $name -and (!$names.Count -or @($names.Where({ $state.Last.Names -ccontains $_ })).Count)) { $person = $state.Last }
                if (!$person) { $person = $people.Find([Predicate[StudentPerson]] { param($p) $p.Surname -ceq $name -and @($names.Where({ $p.Names -ccontains $_ })).Count }) }
                if (!$person) { $person = [StudentPerson]@{ Names = $names; Surname = $name }; $people.Add($person) }
            } else { $person = $state.Last }      # "It was pronounced like reed": the person being spoken of
            if ($person -and $person.Surname -and ($phones = & $sound $m.Groups['like'].Value)) {
                foreach ($old in $person.Statements) { $old.Replaced = $true }; $state.Last = $person
                $person.Statements += [StudentStatement]@{ Spelling = $person.Surname; Sound = $phones; Like = $m.Groups['like'].Value; Text = $Sentence; Sentence = $state.Sentence; Person = $person }
            }
        }
        $edits = [Collections.Generic.List[object]]::new(); $decisions = [Collections.Generic.List[object]]::new(); $phones = [string]$result.KokoroPhones; $tokens = @{}; foreach ($t in $result.Tokens) { $tokens[[int]$t.SourceStart] = $t }
        for ($i = 0; $i -lt $words.Count; $i++) {
            $text = $words[$i].Text; $bare = $text -creplace "'s$", ''; if ($words[$i].Mark -or ![char]::IsUpper($text[0])) { continue }
            $known = @($people.Where({ $_.Surname -ceq $bare -and $_.Statements.Count })); if (!$known.Count) { continue }
            # Read the letter is not a person. A first word is a name only with what a person does after it, or a possessive.
            $start = !$i -or ($words[$i - 1].Mark -and $words[$i - 1].Text -cmatch '[.!?:"\u201C]'); $next = $i + 1 -lt $words.Count ? $words[$i + 1].Lower : ''
            if ($start -and $bare -ceq $text -and $next -cnotmatch '^(was|had|is|has|did|would|could|said|and)$|.ed$') { continue }
            $names = & $before $words $i; $held = @($known.Where({ $p = $_; @($names.Where({ $p.Names -ccontains $_ })).Count })); if (!$held.Count) { $held = $known }
            $says = @($held.ForEach({ $_.Statements[-1] })); $token = $tokens[$words[$i].At]; $was = $token ? [string]$token.Pron : ''
            $choice = [pscustomobject]@{ Word = $text; At = $words[$i].At; Was = $was; Spoken = $was; Basis = 'statement'; Status = 'InsufficientEvidence'; Because = $says.ForEach({ $_.Text }); Sentence = $says.ForEach({ $_.Sentence }); Alternatives = $says }; $decisions.Add($choice)
            if (@($says.Sound | Sort-Object -Unique -CaseSensitive).Count -gt 1) { if ($state.Last -and $held.Contains($state.Last) -and $state.Near -eq $state.Sentence - 1) { $says = @($state.Last.Statements[-1]) } else { continue } }
            $state.Last = $says[0].Person; $state.Near = $state.Sentence; $spoken = $says[0].Sound
            if ($bare -cne $text) { $spoken += $spoken -cmatch '[szʃʒʧʤ]$' ? 'ᵻz' : $spoken -cmatch '[ptkfθ]$' ? 's' : 'z' }
            $choice.Status = 'Resolved'; if (!$was -or $null -eq $token.EmissionStart -or $phones.Substring($token.EmissionStart, $was.Length) -cne $was) { $choice.Status = 'NotAligned'; continue }
            $choice.Spoken = $spoken; if ($spoken -ceq $was) { continue }
            $edits.Add(@([int]$token.EmissionStart, $was.Length, $spoken)); $token.Resolve($spoken); $token.PronunciationSource = 'Statement'
        }
        Edit-StudentPhones $result $edits
        $result | Add-Member -NotePropertyName Names -NotePropertyValue $decisions -Force; $result
    }.GetNewClosure()
    $forget = { $people.Clear(); $state.Sentence = -1; $state.Last = $null; $state.Near = -2 }.GetNewClosure(); & $forget
    [pscustomobject]@{ Pronounce = [Func[string, object]]$pronounce; People = $people; Forget = $forget; Vocab = $Frontend.Vocab; Styles = $Frontend.Styles }
}

# A story's people as text, so a later process can go on without the passage. Every statement is kept, replaced ones too.
# The first line is the digest of the rest: a file that was cut short or altered is refused, not partly believed.
# One line for each person (P, surname, names) with a line for each of their statements (S) under it, tab separated.
function Save-StudentStory($Names, [string] $Path) {
    $cell = { param($v) ([string]$v).Replace('\', '\\').Replace("`t", '\t').Replace("`r", '\r').Replace("`n", '\n') }
    $body = @(foreach ($p in $Names.People) {
        (@('P', $p.Surname) + @($p.Names)).ForEach({ & $cell $_ }) -join "`t"
        foreach ($s in $p.Statements) { @('S', $s.Sound, $s.Like, $s.Text, $s.Sentence, $s.Replaced).ForEach({ & $cell $_ }) -join "`t" }
    }) -join "`n"
    [IO.File]::WriteAllText("$Path.new", [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($body))) + "`n" + $body); [IO.File]::Move("$Path.new", $Path, $true)
}
function Read-StudentStory($Names, [string] $Path) {
    $digest, $body = [IO.File]::ReadAllText($Path).Split("`n", 2)
    if (!$body -or $digest -cne [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($body)))) { throw "FAIL_STORY_ALTERED $Path" }
    $read = [Collections.Generic.List[object]]::new()
    foreach ($line in $body.Split("`n")) {
        $f = @($line.Split("`t").ForEach({ [regex]::Unescape($_) }))
        if ($f[0] -ceq 'P') { $person = [StudentPerson]@{ Surname = $f[1]; Names = [string[]]@($f | Select-Object -Skip 2) }; $read.Add($person) }
        else { $person.Statements += [StudentStatement]@{ Spelling = $person.Surname; Sound = $f[1]; Like = $f[2]; Text = $f[3]; Sentence = [int]$f[4]; Replaced = $f[5] -ceq 'True'; Person = $person } }
    }
    & $Names.Forget; foreach ($person in $read) { $Names.People.Add($person) }
}

# A word where it stands in a sentence: every type it has there, who it refers to, how it can be said, and why. That a word is
# a name, which person it is, and how that person says it are three answers, and any of them can be missing.
class StudentOccurrence {
    StudentOccurrence() {}
    [string] $Text
    [int] $At
    [string[]] $Types = @()
    [StudentPerson] $Referent
    [string[]] $Pronunciations = @()    # the one spoken first
    [string[]] $Evidence = @()
    [string] $Status = 'InsufficientEvidence'
    [bool] IsProperName() { return $this.Types -ccontains 'Name' }
}

# The frontend with Words: each word of the sentence as an object. $Names is an Open-StudentNames frontend, whose people are
# shared. NameBook is names.txt. A title makes the name after it a person, known from then on until Forget.
function Open-StudentOccurrences($Names, [type] $Lexicon, [string[]] $NameBook, $Readings = $null) {
    $book = [Collections.Generic.Dictionary[string, bool]]::new([StringComparer]::Ordinal); foreach ($row in $NameBook) { if ($row) { $book[$row.TrimEnd('*')] = $row.EndsWith('*') } }
    $set = { param($text) , [Collections.Generic.HashSet[string]]::new([string[]]$text.Split(' '), [StringComparer]::Ordinal) }
    $titles = & $set 'mr mrs ms miss dr doctor major captain colonel general lieutenant sergeant professor sir lady lord king queen prince princess judge president senator father sister brother reverend uncle aunt saint'
    $have = & $set "have has had having 've"; $be = & $set 'am is are was were be been being'; $helper = & $set 'to will would can could may might must shall should do does did let cannot'
    # After these a subject is followed by the plain verb: he suggests Merton read it.
    $asks = & $set 'suggest suggests suggested recommend recommends recommended insist insists insisted demand demands demanded ask asks asked that let lets make makes made help helps helped have has had see sees saw watch watched hear hears heard having'
    $small = & $set 'i you he she it we they who what which this that these those there here the a an and or but if so as at by for from in of on to with is was are were be am do did has had have will may can not no yes when where why how my your his her its our their all any some one each both'
    $between = & $set 'not never always also often then now still once only just already ever even actually'
    $pronounce = {
        param([string] $Sentence)
        $result = $Names.Pronounce.Invoke($Sentence); $all = [Collections.Generic.List[StudentOccurrence]]::new(); $result | Add-Member -NotePropertyName Words -NotePropertyValue $all -Force
        if (!$result.Complete -or !$result.KokoroPhones) { return $result }
        $words = Split-StudentWords $Sentence; $tokens = @{}; foreach ($t in $result.Tokens) { $tokens[[int]$t.SourceStart] = $t }; $decided = @{}; foreach ($d in $result.Names) { $decided[[int]$d.At] = $d }
        # In a heading every word has a capital, so there it shows nothing.
        $long = @($words.Where({ !$_.Mark -and $_.Text.Length -gt 3 })); $heading = $long.Count -gt 2 -and @($long.Where({ [char]::IsUpper($_.Text[0]) })).Count -gt 0.7 * $long.Count
        $by = [StudentOccurrence[]]::new($words.Count); $edits = [Collections.Generic.List[object]]::new()
        for ($i = 0; $i -lt $words.Count; $i++) {
            if ($words[$i].Mark) { continue }; $text = $words[$i].Text; $bare = $text -creplace "'s$", ''; $low = $bare.ToLowerInvariant(); $token = $tokens[$words[$i].At]
            $o = [StudentOccurrence]@{ Text = $text; At = $words[$i].At }; $by[$i] = $o; $all.Add($o); $types = [Collections.Generic.List[string]]::new(); $why = [Collections.Generic.List[string]]::new()
            if ($token) { $o.Pronunciations = [string[]]@(@([string]$token.Pron) + @($token.Alternatives) | Where-Object { $_ } | Select-Object -Unique) }
            $before = $i ? $by[$i - 1] : $null; $next = $i + 1 -lt $words.Count -and !$words[$i + 1].Mark ? $words[$i + 1] : $null
            if ($bare -cnotmatch '^\p{Lu}\p{L}*\p{Ll}') { $name = $false; if ([char]::IsUpper($bare[0]) -and $bare -cne 'I') { $name = $null; $why.Add('all capitals') } }
            else {
                $start = !$i -or ($words[$i - 1].Mark -and $words[$i - 1].Text -cmatch '[.!?:"\u201C]'); $name = $null; $twin = $false; $listed = $book.TryGetValue($bare, [ref]$twin)
                $follows = $next -and [char]::IsUpper($next.Text[0])
                if ($start -and $small.Contains($low)) { $name = $false; $why.Add('an ordinary word that starts the sentence') }
                elseif ($titles.Contains($low) -and $follows) { $types.Add('Title'); $why.Add("stands before $($next.Text)"); $name = $false }
                elseif ($before -and $before.Types -ccontains 'Title') { $name = $true; $why.Add("follows the title $($before.Text)") }
                elseif (!$start -and !$heading) { $name = $true; $why.Add('has a capital inside a sentence') }
                elseif ($decided[$words[$i].At]) { $name = $true; $why.Add('the passage has named this person') }
                elseif ($listed -and !$twin) { $name = $true; $why.Add('only ever a name in the book of names') }
                elseif (!$listed -and $Lexicon::Find($low) -lt 0) { $name = $true; $why.Add('not a word she knows, with a capital') }
                elseif (!$listed) { $name = $false; $why.Add('an ordinary word that starts the sentence') }
                else { $why.Add('a name and an ordinary word, and nothing here says which') }
                if ($name -and $listed) { $why.Add('is in the book of names') }
            }
            if ($name) { $types.Insert(0, 'Name') }
            if (!$name) { $id = $Lexicon::Find($low); if ($id -ge 0) { $bits = [int]$Lexicon::Capabilities($id); foreach ($k in @(1, 'Noun'), @(2, 'Verb'), @(4, 'Adjective'), @(8, 'PastForm'), @(16, 'Adverb')) { if ($bits -band $k[0]) { $types.Add($k[1]) } } } }
            if ($null -ne $name) { $o.Status = 'Resolved' }
            if ($name) {
                # Which person. Being a name does not need this, and it does not need a pronunciation.
                $given = [Collections.Generic.List[string]]::new(); for ($j = $i - 1; $j -ge 0 -and $by[$j] -and ($by[$j].IsProperName() -or $by[$j].Types -ccontains 'Title'); $j--) { $given.Insert(0, $words[$j].Text) }
                $fits = @($Names.People.Where({ $_.Surname -ceq $bare })); $near = @($fits.Where({ $p = $_; @($given.Where({ $p.Names -ccontains $_ })).Count })); if ($near.Count) { $fits = $near }
                $titled = $given.Count -and $titles.Contains($given[0].ToLowerInvariant()) -and !($next -and [char]::IsUpper($next.Text[0]))
                if (!$near.Count -and $titled) { $new = [StudentPerson]@{ Names = $given.ToArray(); Surname = $bare }; $Names.People.Add($new); $fits = @($new); $why.Add('first met here') }
                if ($fits.Count -eq 1) { $o.Referent = $fits[0]; $types.Add('Person') } elseif ($fits.Count) { $types.Add('Person'); $why.Add("could be $(($fits.ForEach({ (@($_.Names) + $_.Surname) -join ' ' })) -join ' or ')") }
                if ($said = $decided[$words[$i].At]) { if ($said.Status -ceq 'Resolved') { $why.Add("said as in: $(@($said.Because)[-1])") } }
            }
            # Some words are said one way as a verb's past and another way as anything else: read, wound, learned. Agreement says which: the past
            # follows have, the plain verb follows to, will or did, and a lone subject with no s on the verb is the past.
            $forms = $null; if ($Readings) { $null = $Readings.TryGetValue($low, [ref]$forms) } elseif ($low -ceq 'read') { $forms = @([pscustomobject]@{ Phones = 'ɹid'; Roles = @('v') }, [pscustomobject]@{ Phones = 'ɹɛd'; Roles = @('d') }) }
            if ($forms -and !$name -and $token -and @($forms.Where({ $_.Roles -ccontains 'd' })).Count) {
                $j = $i - 1; while ($j -ge 0 -and $by[$j] -and ($between.Contains($words[$j].Lower) -or $words[$j].Lower -cmatch '..ly$')) { $j-- }
                $w = $j -ge 0 -and $by[$j] ? (Get-StudentNeighbour $words $j -Before) : ''; $tense = ''
                if ($helper.Contains($w) -or ($w -ceq 'not' -and $words[$j].Lower -cmatch "^(do|does|did|ca|wo|would|could|should)n't$")) { $tense = 'Base'; $why.Add("after $($words[$j].Text)") }
                elseif ($have.Contains($w) -or $words[$j].Lower -cmatch "^(have|has|had)n't$") { $tense = 'Past'; $why.Add("after $($words[$j].Text)") }
                elseif ($w -and ($words[$j].Lower -cin 'he', 'she', 'it' -or $by[$j].IsProperName() -or ($by[$j].Status -cne 'Resolved' -and $by[$j].Evidence -cnotcontains 'all capitals'))) {
                    $h = $j; while ($h -gt 0 -and $by[$h - 1] -and $by[$j].IsProperName() -and ($by[$h - 1].IsProperName() -or $by[$h - 1].Types -ccontains 'Title')) { $h-- }
                    $lead = $h -gt 0 -and $by[$h - 1] ? $words[$h - 1].Lower : ''
                    if ($helper.Contains($lead) -or ($asks.Contains($lead) -and $lead -cne 'that')) { $tense = 'Base'; $why.Add("$lead $($words[$j].Text) takes the plain verb") }
                    elseif ($lead -cnotin 'and', 'or', 'that', 'if') { $tense = 'Past'; $why.Add("$($words[$j].Text) is one person and the verb has no s") }
                }
                $form = $tense ? @($forms.Where({ $_.Roles -ccontains ($tense -ceq 'Past' ? 'd' : 'v') }))[0] : $null
                if ($form) {
                    $types.Add($tense); $was = [string]$token.Pron; $spoken = ConvertTo-StudentSpoken $form.Phones $was; $o.Pronunciations = [string[]]@(@($spoken) + $o.Pronunciations.Where({ $_ -cne $spoken }))
                    if ($spoken -cne $was -and $null -ne $token.EmissionStart -and ([string]$result.KokoroPhones).Substring($token.EmissionStart, $was.Length) -ceq $was) { $edits.Add(@([int]$token.EmissionStart, $was.Length, $spoken)); $token.Resolve($spoken); $token.PronunciationSource = 'Agreement' }
                }
            }
            $o.Types = $types.ToArray(); $o.Evidence = $why.ToArray()
        }
        if ($edits.Count) { Edit-StudentPhones $result $edits }
        $result
    }.GetNewClosure()
    [pscustomobject]@{ Pronounce = [Func[string, object]]$pronounce; People = $Names.People; Forget = $Names.Forget; Vocab = $Names.Vocab; Styles = $Names.Styles }
}

# A number where it stands: what was written, what it is worth, and what it is doing there. 1984 counts sheep, names a year and
# ends a telephone number, and each is said its own way. Parts are the steps of a version, which 3.10 and 3.9 are ordered by.
class StudentNumber {
    StudentNumber() {}
    [string] $Written
    [int] $At
    [double] $Value
    [int[]] $Parts = @()
    [string] $Role = ''             # Amount, Year, Order, Label, Digits, Version, Date, Span; empty when nothing says
    [string] $Said = ''             # in words; empty where the shipping reading stands
    [string[]] $Evidence = @()
    [int] CompareTo([StudentNumber] $other) {
        if ($this.Role -cne 'Version' -or $other.Role -cne 'Version') { return $this.Value.CompareTo($other.Value) }
        for ($i = 0; $i -lt [Math]::Max($this.Parts.Count, $other.Parts.Count); $i++) { $a = $i -lt $this.Parts.Count ? $this.Parts[$i] : 0; $b = $i -lt $other.Parts.Count ? $other.Parts[$i] : 0; if ($a -ne $b) { return $a.CompareTo($b) } }
        return 0
    }
}
function ConvertTo-StudentNumberWords([int] $Value) {
    $ones = 'zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen'.Split(' '); $tens = '  twenty thirty forty fifty sixty seventy eighty ninety'.Split(' ')
    if ($Value -lt 20) { return $ones[$Value] }; if ($Value -lt 100) { return $tens[[Math]::Floor($Value / 10)] + ($Value % 10 ? " $($ones[$Value % 10])" : '') }
    $size, $name = $Value -lt 1000 ? @(100, 'hundred') : $Value -lt 1000000 ? @(1000, 'thousand') : @(1000000, 'million')
    "$(ConvertTo-StudentNumberWords ([Math]::Floor($Value / $size))) $name$($Value % $size ? " $(ConvertTo-StudentNumberWords ($Value % $size))" : '')"
}
function ConvertTo-StudentOrderWords([int] $Value) {
    $words = (ConvertTo-StudentNumberWords $Value).Split(' '); $last = $words[-1]; $odd = @{ one = 'first'; two = 'second'; three = 'third'; five = 'fifth'; eight = 'eighth'; nine = 'ninth'; twelve = 'twelfth' }
    $words[-1] = $odd.ContainsKey($last) ? $odd[$last] : $last.EndsWith('y') ? $last.Substring(0, $last.Length - 1) + 'ieth' : $last + 'th'; $words -join ' '
}
# The way a room, a route or an aircraft is read: 101 is one oh one, 747 is seven forty seven.
function ConvertTo-StudentLabelWords([string] $Digits) {
    if ($Digits.Length -ne 3 -or $Digits[0] -eq '0' -or $Digits.EndsWith('00')) { return '' }
    $rest = [int]$Digits.Substring(1); "$(ConvertTo-StudentNumberWords ([int][string]$Digits[0])) $($rest -lt 10 ? 'oh ' : '')$(ConvertTo-StudentNumberWords $rest)"
}

# The frontend with Numbers: each number in the sentence as an object, said by what it is doing. With no evidence the shipping
# reading stays.
# Sound laws of American English that the released dictionary breaks, applied to each word after every other layer. Each
# rule is a fact about the language, not about one word, and says why in the token's source:
#   one word is said as one piece; "adding" came out as "add" and "ing".
#   /oʊ/ does not come before /ɹ/ in a syllable: the dictionary has door and four with ɔɹ but floor, more and roar with Oɹ.
#   /ʌ/ does not come before /ɹ/ and a consonant: that is /ɜɹ/, as in perfectly; "perfect" alone came out as "parfect".
#   no word holds a doubled l: "unnaturally" came out with two.
#   t before a syllabic -en is not flapped (button, written, straighten), so neither is it in straightened or straightening.
#   the prefix un- before a word keeps its vowel (unspoken, unhappy, unnatural), except the function words unless and until.
#   oy is one sound, not oh and then y: "toy" came out in two pieces. Before a vowel, as in boyar, the pieces stay.
#   a word that begins with the word air says it: "airlock" came out as "erlock", though airline and airport did not.
#   a vowel carries one stress mark, and the main one wins: "houses" came out with both.
#   a last syllable spelled -ock or -ok keeps its full vowel and a lighter stress, as in hemlock: 85 listed words against 42.
#   t between vowels is flapped, d is not: "freedom", "media" and "ladies" came out with the t of "writer". The stock dictionary
#   has 47,687 words without a t and none of them has a flap.
#   the stress stays on the word before -ing, -ed and -es: "tugging" and "grunted" came out with it on the ending.
#   ch and j are one sound each and have one sign: "touching" and "wretched" were written with two. In courtship they are two.
#   the vowel before ng is short: 68 of the 16,000 commonest words, such as talking and waiting, came out with "eeng".
#   -ate has a full vowel only in a verb: to graduate, but a graduate.
#   ar before a vowel is air: Carroll and carry had the vowel of cat. The stock list has air in 92 of the 94 common words it touches.
#   em- and en- before the stress are weak: the list has it so in 59 common words and not in 16, most of them in -ing, which are left.
#   a glide before a last l opens into a small vowel: miles. The list does not write it. A listener asked for "my-elz".
#   an accented letter is read as its letter: "Sandríne" was spelled out letter by letter, as if it were initials.
function Open-StudentSoundLaws($Frontend, $Rules) {
    $seen = [Collections.Generic.Dictionary[string, object[]]]::new([StringComparer]::Ordinal)
    $pronounce = {
        param([string] $Sentence)
        $result = $Frontend.Pronounce.Invoke($Sentence)
        if (!$result.Complete -or !$result.KokoroPhones) { return $result }
        $edits = [Collections.Generic.List[object]]::new()
        foreach ($t in @($result.Tokens)) {
            $word = [string]$t.Word; $was = [string]$t.Pron
            if (!$was -or $null -eq $t.EmissionStart -or $t.PronunciationSource -ceq 'NumberRole' -or $word -cnotmatch '[A-Za-z]') { continue }
            # The laws look only at the word and its sound, so a pair seen before keeps its answer.
            $pair = "$word`t$was"; $kept = [object[]]$null
            if (!$seen.TryGetValue($pair, [ref]$kept)) {
            $now = $was; $used = [Collections.Generic.List[string]]::new()
            if ($word -cmatch '[^\x00-\x7F]') {
                $plain = [regex]::Replace($word.Normalize([Text.NormalizationForm]::FormD), '\p{Mn}', '')
                if ($plain -cne $word -and $plain -cmatch '^[A-Za-z]+$') { $said = [string]$Frontend.Pronounce.Invoke($plain).KokoroPhones; if ($said) { $said = $said.Trim(); if ($said -cmatch '^[^ ]+$' -and $said -cne $now) { $now = $said; $used.Add('accents read as their letters') } } }
            }
            $before = $now; $because = [Collections.Generic.List[string]]::new(); $now = $Rules.Write($word, $now, $because); if ($now -cne $before) { $used.AddRange($because) }
            if ($seen.Count -ge 20000) { $seen.Clear() }; $kept = [object[]]@($now, ($used.Count ? "SoundLaw $($used -join ', ')" : '')); $seen[$pair] = $kept
            }
            $now = [string]$kept[0]
            if ($kept[1] -and ([string]$result.KokoroPhones).Substring($t.EmissionStart, $was.Length) -ceq $was) {
                $edits.Add(@([int]$t.EmissionStart, $was.Length, $now)); $t.Resolve($now); $t.PronunciationSource = [string]$kept[1]
            }
        }
        if ($edits.Count) { Edit-StudentPhones $result $edits; $edits = [Collections.Generic.List[object]]::new() }
        # Supposed to, and he used to: the end takes the breath of the t after it. A thing used to cut keeps its voice.
        $all = @($result.Tokens); for ($i = 0; $i + 1 -lt $all.Count; $i++) {
            $t = $all[$i]; $word = ([string]$t.Word).ToLowerInvariant(); if ($word -cnotin 'supposed', 'used' -or !([string]$t.Pron).EndsWith('zd') -or ([string]$all[$i + 1].Word).ToLowerInvariant() -cne 'to') { continue }
            if ($word -ceq 'used' -and !($i -and ([string]$all[$i - 1].Word).ToLowerInvariant() -cin 'i', 'he', 'she', 'we', 'they', 'you', 'it', 'there', 'who')) { continue }
            $was = [string]$t.Pron; $now = $was.Substring(0, $was.Length - 2) + 'st'; $edits.Add(@([int]$t.EmissionStart, $was.Length, $now)); $t.Resolve($now); $t.PronunciationSource = 'SoundLaw the end takes the breath of the t after it'
        }
        if ($edits.Count) { Edit-StudentPhones $result $edits }
        $result
    }.GetNewClosure()
    $open = [ordered]@{ Pronounce = [Func[string, object]]$pronounce }; foreach ($p in 'People', 'Forget', 'Vocab', 'Styles') { if ($Frontend.$p) { $open[$p] = $Frontend.$p } }; [pscustomobject]$open
}

function Open-StudentNumbers($Frontend) {
    $set = { param($text) , [Collections.Generic.HashSet[string]]::new([string[]]$text.Split(' '), [StringComparer]::Ordinal) }
    $rulers = & $set 'Henry George Edward Louis Charles James William Richard Elizabeth Mary John Paul Pius Benedict Leo Philip Gregory Clement Innocent Alexander Nicholas Frederick Peter Catherine Napoleon Ramses Rameses Ptolemy Robert David Malcolm Christian Gustav Albert Ferdinand Alfonso Francis Joseph Urban Boniface Henri Juan Carlos Wilhelm Otto Leopold Baldwin Darius Xerxes Cleopatra Margaret Isabella'
    $places = & $set 'room rooms flight route highway interstate apartment suite unit extension bus channel boeing airbus locker gate area'
    $sections = & $set 'chapter part volume book act scene section appendix war phase type class title article level stage episode season figure table grade'
    $phone = & $set 'call dial phone ring text telephone fax'; $versions = & $set 'version versions release python powershell android ios linux kernel java ruby node perl'
    $when = & $set 'in since until during by before after from around circa of the late early mid spring summer autumn fall winter january february march april may june july august september october november december'
    $dated = & $set 'on since until by before after from dated due'; $things = & $set 'people men women children sheep fish deer police percent feet troops meters metres miles yards kilometers kilometres years days hours minutes dollars pounds tons acres'
    $crowns = & $set 'king queen pope emperor empress tsar czar sultan pharaoh'; $owners = & $set 'his her its their my our your to the'; $streets = & $set 'street avenue road lane drive boulevard court place way'
    $spokenAs = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
    $months = 'January February March April May June July August September October November December'.Split(' ')
    $pronounce = {
        param([string] $Sentence)
        $result = $Frontend.Pronounce.Invoke($Sentence); $all = [Collections.Generic.List[StudentNumber]]::new(); $result | Add-Member -NotePropertyName Numbers -NotePropertyValue $all -Force
        if (!$result.Complete -or !$result.KokoroPhones) { return $result }
        $tokens = @($result.Tokens); $edits = [Collections.Generic.List[object]]::new(); $versioned = $false
        for ($i = 0; $i -lt $tokens.Count; $i++) {
            $t = $tokens[$i]; $text = [string]$t.Word; $before = $i ? [string]$tokens[$i - 1].Word : ''; $low = $before.ToLowerInvariant(); $after = $i + 1 -lt $tokens.Count ? [string]$tokens[$i + 1].Word : ''; $next = $after.ToLowerInvariant()
            if ($versions.Contains($text.ToLowerInvariant())) { $versioned = $true }
            $n = [StudentNumber]@{ Written = $text; At = [int]$t.SourceStart }; $role = ''; $said = ''; $why = ''
            if ($text -cmatch '^(?=[IVXLC])(XC|XL|L?X{0,3})(IX|IV|V?I{0,3})$' -and $before) {
                $worth = @{ I = 1; V = 5; X = 10; L = 50; C = 100 }; $v = 0; for ($j = 0; $j -lt $text.Length; $j++) { $x = $worth["$($text[$j])"]; $v += $j + 1 -lt $text.Length -and $worth["$($text[$j + 1])"] -gt $x ? -$x : $x }; $n.Value = $v
                if ($sections.Contains($low)) { $role = 'Label'; $said = ConvertTo-StudentNumberWords $v; $why = "after $before" }
                elseif ($text.Length -lt 2) { continue }    # Malcolm X, Henry I think
                elseif ($rulers.Contains($before) -or ($i -gt 1 -and $crowns.Contains(([string]$tokens[$i - 2].Word).ToLowerInvariant()))) { $role = 'Order'; $said = "the $(ConvertTo-StudentOrderWords $v)"; $why = "after a ruler's name, $before" }
                elseif ([char]::IsUpper($before[0])) { $role = 'Label'; $said = ConvertTo-StudentNumberWords $v; $why = "after the name $before" } else { continue }
            }
            elseif ($text -cmatch '^\d{1,9}$') {
                $n.Value = [int]$text; $k = $i + 1; while ($k -lt $tokens.Count -and $k -lt $i + 4 -and [string]$tokens[$k].Word -cmatch '^\p{Lu}\p{Ll}+$' -and !$streets.Contains(([string]$tokens[$k].Word).ToLowerInvariant())) { $k++ }
                $address = $k -gt $i + 1 -and $k -lt $tokens.Count -and $streets.Contains(([string]$tokens[$k].Word).ToLowerInvariant())
                $counts = $things.Contains($next) -or $next -cmatch '^[a-z]{3,}[^siu]s$'
                if (($text.Length -eq 3 -and $after -cmatch '^\d{4}$' -and $phone.Contains($low)) -or ($text.Length -eq 4 -and $all.Count -and $all[-1].Role -ceq 'Digits' -and $all[-1].Written -ceq $before)) { $role = 'Digits'; $said = ($text.ToCharArray().ForEach({ $_ -ceq [char]'0' ? 'oh' : (ConvertTo-StudentNumberWords ([int][string]$_)) })) -join ' '; $why = 'a telephone number' }
                elseif ($places.Contains($low)) { $role = 'Label'; $said = ConvertTo-StudentLabelWords $text; $why = "after $before" }
                elseif ($address) { $role = 'Label'; $said = ConvertTo-StudentLabelWords $text; $why = "before $([string]$tokens[$k].Word)" }
                elseif ($text.Length -le 2 -and $rulers.Contains($before) -and $next -cin 'was', 'of', 'reigned', 'ruled', 'died') { $role = 'Order'; $said = "the $(ConvertTo-StudentOrderWords $n.Value)"; $why = "after a ruler's name, $before" }
                elseif ($text.Length -eq 3 -and $low -ceq 'a' -and $after -cmatch '^[.,;!?]?$') { $role = 'Label'; $said = ConvertTo-StudentLabelWords $text; $why = 'a thing called by its number' }
                elseif ($text -cmatch '^(1[1-9]|20)\d\d$') { if ($when.Contains($low)) { $role = 'Year'; $why = "after $before" } elseif ($things.Contains($next) -or ($counts -and !$owners.Contains($low) -and $low -cnotmatch "'s$")) { $role = 'Amount'; $said = ConvertTo-StudentNumberWords $n.Value; $why = "before $after" } }
                elseif ($counts) { $role = 'Amount'; $why = "before $after" }
            }
            elseif ($text -cmatch '^\d{1,4}(\.\d{1,4})+$' -and ($versioned -or $text -cmatch '\..*\.')) { $n.Parts = [int[]]$text.Split('.'); $n.Value = [double]($text.Split('.')[0..1] -join '.'); $role = 'Version'; $said = ($text.Split('.').ForEach({ $_.Length -gt 1 -and $_[0] -eq '0' ? "zero $(ConvertTo-StudentNumberWords ([int]$_))" : (ConvertTo-StudentNumberWords ([int]$_)) })) -join ' point '; $why = 'the steps of a version' }
            elseif ($text -cmatch '^(\d{1,2})/(\d{1,2})$') { $m = [int]$Matches[1]; $d = [int]$Matches[2]; $n.Value = $d ? $m / $d : 0; if ($dated.Contains($low) -and $m -ge 1 -and $m -le 12 -and $d -ge 1 -and $d -le 31 -and $next -cnotin 'of', 'cup', 'cups', 'inch', 'inches', 'mile', 'miles') { $role = 'Date'; $said = "$($months[$m - 1]) $(ConvertTo-StudentOrderWords $d)"; $why = "after $before, month first" } }
            elseif ($text -cmatch '^(\d{1,3})[-\u2013](\d{1,3})$') { $a = [int]$Matches[1]; $b = [int]$Matches[2]; $n.Value = $a; $back = @($tokens[[Math]::Max(0, $i - 4)..$i].ForEach({ ([string]$_.Word).ToLowerInvariant() })); if (($back -match '^(scores?|won|lost|beat|win|lead|led|pages?|ages?|aged|verses?|lines?|chapters?|from)$').Count) { $role = 'Span'; $said = "$(ConvertTo-StudentNumberWords $a) to $(ConvertTo-StudentNumberWords $b)"; $why = "near $(@($back -match '^(scores?|won|lost|beat|win|lead|led|pages?|ages?|aged|verses?|lines?|chapters?|from)$')[0])" } }
            else { continue }
            $n.Role = $role; $n.Said = $said; $n.Evidence = [string[]]@($why ? $why : @()); $all.Add($n)
            if ($said) {
                $was = [string]$t.Pron; $spoken = ''; if (!$spokenAs.TryGetValue($said, [ref]$spoken)) { $spoken = $spokenAs[$said] = [string]$Frontend.Pronounce.Invoke($said).KokoroPhones }
                if ($spoken -and $spoken -cne $was -and $null -ne $t.EmissionStart -and ([string]$result.KokoroPhones).Substring($t.EmissionStart, $was.Length) -ceq $was) { $edits.Add(@([int]$t.EmissionStart, $was.Length, $spoken)); $t.Resolve($spoken); $t.PronunciationSource = 'NumberRole' }
            }
        }
        if ($edits.Count) { Edit-StudentPhones $result $edits }
        $result
    }.GetNewClosure()
    $open = [ordered]@{ Pronounce = [Func[string, object]]$pronounce }; foreach ($p in 'People', 'Forget', 'Vocab', 'Styles') { if ($Frontend.$p) { $open[$p] = $Frontend.$p } }; [pscustomobject]$open
}
# END PRONUNCIATION CANDIDATE

# A sound a person makes between words. Resolved means the sentence shows it is made, not talked about: "lol" at the edge of a
# clause is a laugh, "what does lol mean" is the word. Anything else keeps the word and stays InsufficientEvidence.
class StudentGesture {
    StudentGesture() {}
    [string] $Kind
    [string] $Written
    [int] $At
    [string] $Status = 'InsufficientEvidence'
    [string[]] $Evidence = @()
}

function Find-StudentGestures([string] $Sentence) {
    foreach ($m in [regex]::Matches($Sentence, '(?i)(?<![\p{L}\p{N}''\u2019-])(?:lol|lmao|rofl|(?:ba|mwa)?(?:ha){2,}h?|(?:he){2,})(?![\p{L}\p{N}''\u2019-])')) {
        $g = [StudentGesture]@{ Kind = 'Laugh'; Written = $m.Value; At = $m.Index }
        $before = $Sentence.Substring(0, $m.Index); $after = $Sentence.Substring($m.Index + $m.Length)
        $quoted = $before -match '["\u201C\u2018'']\s*$' -or $after -match '^\s*["\u201D\u2019'']'
        $last = [regex]::Match($before, "([\p{L}']+)\s*$").Groups[1].Value.ToLowerInvariant(); $next = [regex]::Match($after, "^\s*([\p{L}']+)").Groups[1].Value.ToLowerInvariant()
        $named = $last -cin 'a an the my your his her their our this that word words say says said saying type typed types typing write wrote written text texted called does did do is was mean means to i we you they not never always just and or of with'.Split(' ')
        $defined = $next -cin 'means mean meant stands stood is was isn''t as and or'.Split(' ')
        $opens = $before -match '(^|[.!?,;:\u2014(])\s*$'; $closes = $after -match '^\s*($|[.!?,;:\u2014)])'
        if ($quoted) { $g.Evidence = @('in quotation marks, so it is the word') }
        elseif ($named -and !$opens) { $g.Evidence = @("after '$last', so it is the word") }
        elseif ($defined) { $g.Evidence = @("before '$next', so it is the word") }
        elseif ($opens -or $closes) { $g.Status = 'Resolved'; $g.Evidence = @($opens -and $closes ? 'stands alone' : $opens ? 'opens a clause' : 'closes a clause') }
        else { $g.Evidence = @('inside a clause with nothing to set it apart') }
        $g
    }
}

# A gesture as generator input: pitch, then 512 channels, 80 ticks a second. Gain is how much louder to make its sound afterwards.
function Read-StudentGestureInput([byte[]] $Bytes, [float] $Gain = 2.1) {
    $values = Read-StudentVector $Bytes; $ticks = $values.Length / 513; if ($ticks -ne [int]$ticks) { throw 'Not a gesture' }
    [pscustomobject]@{ F0 = [float[]]$values[0..($ticks - 1)]; Field = [float[]][ArraySegment[float]]::new($values, $ticks, 512 * $ticks).ToArray(); Style = $null; Gain = $Gain }
}

# Generator inputs end to end, as one input. Each seam is eased over four ticks so neither side starts cold.
function Join-StudentHeartInputs([object[]] $Parts) {
    $ticks = 0; foreach ($p in $Parts) { $ticks += $p.F0.Length }
    $f0 = [float[]]::new($ticks); $field = [float[]]::new(512 * $ticks); $gain = [float[]]::new($ticks); $at = 0; $seams = [Collections.Generic.List[int]]::new(); $style = $null
    foreach ($p in $Parts) {
        $n = $p.F0.Length; [Array]::Copy($p.F0, 0, $f0, $at, $n); [Array]::Fill[float]($gain, $p.PSObject.Properties['Gain'] ? $p.Gain : 1, $at, $n); $style ??= $p.Style
        for ($c = 0; $c -lt 512; $c++) { [Array]::Copy($p.Field, $c * $n, $field, $c * $ticks + $at, $n) }
        if ($at) { $seams.Add($at) }; $at += $n
    }
    foreach ($s in $seams) { if ($s -lt 3 -or $s + 2 -ge $ticks) { continue }
        for ($c = 0; $c -lt 512; $c++) { $o = $c * $ticks + $s; $l = $field[$o - 3]; $r = $field[$o + 2]; for ($j = -2; $j -lt 2; $j++) { $w = ($j + 2.5) / 5; $field[$o + $j] = 0.5 * $field[$o + $j] + 0.5 * ($l * (1 - $w) + $r * $w) } } }
    [pscustomobject]@{ F0 = $f0; Field = $field; Style = $style; Gain = $gain }
}

# One input for a sentence that may hold gestures. Speak turns words into generator input; Laughs are Short and Long. A sentence
# with no resolved gesture is returned exactly as Speak gives it.
function ConvertTo-StudentGesturedInput([string] $Sentence, [scriptblock] $Speak, $Laughs) {
    $found = @(Find-StudentGestures $Sentence); $made = @($found.Where{ $_.Status -ceq 'Resolved' })
    if (!$made.Count) { $only = & $Speak $Sentence; $only | Add-Member -NotePropertyName Gestures -NotePropertyValue $found -Force; return $only }
    $parts = [Collections.Generic.List[object]]::new(); $from = 0
    $say = { param($text) $text = $text -replace '^[\s,;:.!?)]+', ''; if ($text -match '[\p{L}\p{N}]') { $parts.Add((& $Speak $text.Trim())) } }
    foreach ($g in $made) {
        . $say $Sentence.Substring($from, $g.At - $from); $from = $g.At + $g.Written.Length
        $parts.Add($Sentence.Substring($from) -match '[\p{L}\p{N}]' ? $Laughs.Short : $Laughs.Long)
    }
    . $say $Sentence.Substring($from)
    $joined = Join-StudentHeartInputs $parts.ToArray(); $joined.Style ??= $Laughs['Style']
    $joined | Add-Member -NotePropertyName Gestures -NotePropertyValue $found; $joined
}

# Applies Gain to the finished sound, moving between levels over 20 ms.
function Set-StudentGain([float[]] $Audio, [float[]] $Gain) {
    $level = $Gain[0]; $step = 1.0 / 480
    for ($i = 0; $i -lt $Audio.Length; $i++) { $goal = $Gain[[Math]::Min($Gain.Length - 1, [int][Math]::Floor($i / 300))]; if ($level -lt $goal) { $level = [Math]::Min($goal, $level + $step) } elseif ($level -gt $goal) { $level = [Math]::Max($goal, $level - $step) }; if ($level -ne 1) { $Audio[$i] *= $level } }
}

# A start that is held on purpose. Between two words stands a space, and there the voice is already on its way into the next word:
# its throat and mouth are set for the first sound and its pitch and level are climbing. Time added to that space holds the climb,
# and what is heard is the start of the word drawn out or caught. Level and Pitch are the climb itself, 80 values a second, and
# they are what tells the kinds apart: high and even is a drawn-out start, lower is a stammer, lowest and rising late is a
# hesitation. The next word gives the sound. Ticks is how much time was added, 25 ms each; Amount turns it up or down from there.
# The kinds are takes that were heard and kept, in student/gestures/hesitations.psd1.
class StudentHesitation {
    StudentHesitation() {}
    [string] $Kind = 'Hesitation'   # Hesitation, Stammer or Drawn
    [string] $Word                  # the word that is held, as it is written
    [int] $Nth = 1                  # which one, when the text has the word more than once
    [double] $Amount = 1            # 0 leaves the word alone, 1 is the take that was kept, 2 adds twice the time
    [int] $At = -1                  # filled in when it is said: the space that was held, counted in phones
    [int] $Ticks                    # filled in when it is said: the time added
    [float[]] $Level
    [float[]] $Pitch
}

# The takes by kind, from the text of hesitations.psd1.
function Read-StudentHesitations([string] $Text) {
    $kept = [Management.Automation.Language.Parser]::ParseInput($Text, [ref]$null, [ref]$null).EndBlock.Statements[0].PipelineElements[0].Expression.SafeGetValue(); $kinds = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    foreach ($h in $kept.Heard) { if ($h.Kind -cne 'Unnamed') { $kinds[$h.Kind] = [pscustomobject]@{ Added = $h.Ticks - $h.Learned; Level = [float[]]$h.Energy; Pitch = [float[]]$h.Pitch } } }
    , $kinds
}

# Finds the word in what was read and adds the time to the space before it. Seen counts words over the pieces of one text.
function Set-StudentHesitations([object[]] $Asked, $Kinds, $Read, [int[]] $Durations, $Seen) {
    $phones = [string]$Read.KokoroPhones; $from = 0
    foreach ($token in $Read.Tokens) {
        $said = [string]$token.Pron; if (!$said -or [string]$token.Word -cnotmatch '[\p{L}\p{N}]') { continue }; $at = $phones.IndexOf($said, $from, [StringComparison]::Ordinal); if ($at -lt 0) { continue }; $from = $at + $said.Length
        $word = ([string]$token.Word).Replace([char]0x2019, [char]39); $n = 0; $null = $Seen.TryGetValue($word, [ref]$n); $Seen[$word] = $n + 1
        foreach ($h in $Asked) {
            if ($h.Word.Replace([char]0x2019, [char]39) -cne $word -or $h.Nth -ne $Seen[$word]) { continue }
            # The opening edge stands before the first word. It is silent, and time there would only be silence.
            if ($at -eq 0 -or $phones[$at - 1] -cne ' ') { throw "A hesitation needs a space before '$($h.Word)', and there is none." }
            $kind = $Kinds[$h.Kind]; $h.At = $at - 1; $h.Ticks = [int][Math]::Round($h.Amount * $kind.Added); $h.Level = $kind.Level; $h.Pitch = $kind.Pitch; $Durations[$at] += $h.Ticks
        }
    }
}

# Gives each held space its climb, stretched over the time it has. The last quarter runs into where the word itself begins.
function Set-StudentClimbs([object[]] $Asked, [int[]] $Durations, [float[]] $Pitch, [float[]] $Energy) {
    foreach ($h in $Asked) {
        if ($h.At -lt 0 -or !$h.Ticks) { continue }; $start = 0; for ($i = 0; $i -le $h.At; $i++) { $start += 2 * $Durations[$i] }; $count = 2 * $Durations[$h.At + 1]; $last = $start + $count - 1
        foreach ($which in 0, 1) {
            $climb = $which ? $h.Pitch : $h.Level; $curve = $which ? $Pitch : $Energy; $off = $curve[$last] - $climb[-1]
            for ($i = 0; $i -lt $count; $i++) { $x = $i * ($climb.Length - 1) / ($count - 1); $a = [int][Math]::Floor($x); $b = [Math]::Min($a + 1, $climb.Length - 1); $curve[$start + $i] = $climb[$a] + ($x - $a) * ($climb[$b] - $climb[$a]) + $off * [Math]::Max(0.0, 4.0 * $i / ($count - 1) - 3) }
        }
    }
}

# Words from their parts: a known word, pieces put before or after it, and words joined to words.
# A piece says how it is spelled, what spelling it replaced, what sound it removes, what it adds, and what it does to stress.
# Every result keeps its parts as objects, so a longer word is built on the shorter one's result rather than on its letters.
# The class holds no dictionary. It asks the phonemizer's: where a word is, what kinds it is, and its reading as one of them.
class StudentWordPiece {
    StudentWordPiece() {}
    [string] $Name
    [string] $Spelling
    [bool] $Before
    [string] $Was        # spelling this piece took the place of, put back to find the shorter word
    [string] $Cut        # sound the shorter word must end with, which goes
    [string] $Sound      # S and D stand for the plural and past endings, which follow the last sound
    [string] $Stress     # Keep the shorter word's, Take it, or Pull it to the vowel just before the piece
    [string] $Of         # kinds of word it goes on: 0 noun, 1 verb, 2 adjective, 3 past, 4 adverb
    [string] $Gives      # kinds of word it makes
}
class StudentWord {
    StudentWord() {}
    [string] $Text
    [string] $Sound
    [StudentWordPiece] $Piece   # the piece put on last; none for a known word or a joined one
    [StudentWord] $Inner        # the shorter word, or the first of two joined
    [StudentWord] $Second
    [int] $Pieces
    [int] $Known                # letters of the word that known words account for
    [int] $Rivals               # other readings that were as good
}
class StudentWordParts {
    [StudentWordPiece[]] $List
    [System.Func[string, int]] $Place
    [System.Func[int, int]] $Kinds
    [System.Func[int, int, string]] $Reading
    [System.Collections.Generic.Dictionary[string, StudentWord]] $Held

    StudentWordParts([string] $rows, [System.Func[string, int]] $place, [System.Func[int, int]] $kinds, [System.Func[int, int, string]] $reading) {
        $this.Place = $place
        $this.Kinds = $kinds
        $this.Reading = $reading
        $this.Held = [System.Collections.Generic.Dictionary[string, StudentWord]]::new([System.StringComparer]::Ordinal)
        [System.Collections.Generic.List[StudentWordPiece]] $made = [System.Collections.Generic.List[StudentWordPiece]]::new()
        foreach ($row in $rows.Split(';')) {
            [string[]] $f = $row.Split(',')
            if ($f.Length -ne 9) { throw [System.ArgumentException]::new('A piece needs nine fields.') }
            [StudentWordPiece] $p = [StudentWordPiece]::new()
            $p.Name = $f[0]; $p.Spelling = $f[1]; $p.Before = $f[2] -ceq 'Before'; $p.Was = $f[3]; $p.Cut = $f[4]; $p.Sound = $f[5]; $p.Stress = $f[6]; $p.Of = $f[7]; $p.Gives = $f[8]
            $made.Add($p)
        }
        $this.List = $made.ToArray()
    }

    static [bool] IsVowel([char] $c) { return 'AIOWYaeiouæɑɐɒɔəɚɛɜɪʊʌᵻ'.IndexOf($c) -ge 0 }

    # A reading with one vowel and no stress is stressed on it; a stressed schwa is the full vowel.
    static [string] Lone([string] $s) {
        if ($s.IndexOf([char]712) -ge 0) { return $s }
        [int] $at = -1
        [int] $n = 0
        for ([int] $i = 0; $i -lt $s.Length; $i++) { if ([StudentWordParts]::IsVowel($s[$i])) { if ($at -lt 0) { $at = $i }; $n++ } }
        if ($n -ne 1) { return $s }
        [string] $v = $s.Substring($at, 1)
        if ($v -ceq 'ə') { $v = 'ʌ'; if ($at + 1 -lt $s.Length -and $s[$at + 1] -ceq [char]633) { $v = 'ɜ' } }
        return $s.Substring(0, $at).Replace('ˌ', '') + 'ˈ' + $v + $s.Substring($at + 1)
    }

    static [string] Ending([string] $s, [string] $kind) {
        [string] $last = ''
        if ($s.Length -gt 0) { $last = $s.Substring($s.Length - 1) }
        if ($kind -ceq 'S') {
            if ('szʃʒʧʤ'.Contains($last)) { return $s + 'ɪz' }
            if ('ptkfθ'.Contains($last)) { return $s + 's' }
            return $s + 'z'
        }
        if ('td'.Contains($last)) { return $s + 'ɪd' }
        if ('pkfθsʃʧ'.Contains($last)) { return $s + 't' }
        return $s + 'd'
    }

    static [bool] Shares([string] $a, [string] $b) {
        for ([int] $i = 0; $i -lt $a.Length; $i++) { if ($b.IndexOf($a[$i]) -ge 0) { return $true } }
        return $false
    }

    # One vowel letter and one consonant at the end of a short word: it would have doubled before a vowel.
    static [bool] WouldDouble([string] $stem) {
        [int] $n = $stem.Length
        if ($n -lt 3 -or 'bdfgklmnprstvz'.IndexOf($stem[$n - 1]) -lt 0 -or 'aeiou'.IndexOf($stem[$n - 2]) -lt 0) { return $false }
        for ([int] $i = 0; $i -lt $n - 2; $i++) { if ('aeiouy'.IndexOf($stem[$i]) -ge 0) { return $false } }
        return $true
    }

    # -ic, -ity, -graphy and their like put the stress on the vowel just before them: atom, atomic. That vowel may have
    # been worn down to a schwa, and only its letter still says which it was. The vowel that loses the stress keeps a
    # lighter one, or wears down itself when it stands right beside the new one.
    # Before -ian and -ial the vowel is long unless it is an i: Canadian, editorial, but Brazilian.
    static [string] Pull([string] $s, [string] $letters, [bool] $long) {
        # A last m with a beat of its own loses it: algorithm, algorithmic.
        if ($letters.EndsWith('thm', [System.StringComparison]::Ordinal) -and $s.EndsWith('əm', [System.StringComparison]::Ordinal)) { $s = $s.Substring(0, $s.Length - 2) + 'm' }
        [int] $old = -1
        [int] $new = -1
        [int] $between = 0
        for ([int] $i = 0; $i -lt $s.Length; $i++) {
            if (![StudentWordParts]::IsVowel($s[$i])) { continue }
            if ($i -gt 0 -and $s[$i - 1] -ceq [char]712) { $old = $i; $between = 0 } else { $between++ }
            $new = $i
        }
        if ($new -lt 0) { return $s }
        [string] $v = $s.Substring($new, 1)
        [string] $tail = $s.Substring($new + 1)
        if ('əɪᵻʌ'.Contains($v)) {
            [int] $at = $letters.Length - 1
            while ($at -ge 0 -and 'aeiouy'.IndexOf($letters[$at]) -lt 0) { $at-- }
            if ($at -ge 0) {
                [char] $c = $letters[$at]
                [bool] $r = $tail.StartsWith('ɹ', [System.StringComparison]::Ordinal)
                if ($c -ceq [char]97) { $v = 'æ'; if ($long) { $v = 'A'; if ($r) { $v = 'ɛ' } } }
                elseif ($c -ceq [char]101) { $v = 'ɛ'; if ($long) { $v = 'i'; if ($r) { $v = 'ɪ' } } }
                elseif ($c -ceq [char]111) { $v = 'ɑ'; if ($r) { $v = 'ɔ' }; if ($long) { $v = 'O' } }
                elseif ($c -ceq [char]117) { $v = 'ʌ'; if ($long) { $v = 'u' } }
                else { $v = 'ɪ' }
            }
        }
        elseif ($tail.Length -gt 0 -and !$long) {
            # A long vowel goes short: divine, divinity; cone, conic.
            if ($v -ceq 'I') { $v = 'ɪ' } elseif ($v -ceq 'A') { $v = 'æ' } elseif ($v -ceq 'O') { $v = 'ɑ' } elseif ($v -ceq 'i') { $v = 'ɛ' }
        }
        [string] $head = $s.Substring(0, $new)
        if ($head.EndsWith('ˌ', [System.StringComparison]::Ordinal) -or $head.EndsWith('ˈ', [System.StringComparison]::Ordinal)) { $head = $head.Substring(0, $head.Length - 1) }
        if ($old -ge 0 -and $old -lt $new) {
            if ($between -gt 1) { $head = $head.Replace('ˈ', 'ˌ') }
            else {
                [string] $was = $s.Substring($old, 1)
                if ('æɑʌɛ'.Contains($was)) { $was = 'ə' }
                $head = $s.Substring(0, $old - 1) + $was + $head.Substring($old + 1)
            }
        }
        return $head + 'ˈ' + $v + $tail
    }

    static [StudentWord] Put([StudentWordPiece] $p, [string] $text, [StudentWord] $inner) {
        [string] $s = $inner.Sound
        # A little l between consonants loses its own beat before a vowel: wrestle, wrestling.
        if (!$p.Before -and $p.Was.Length -eq 0 -and $p.Sound.Length -gt 0 -and $inner.Text.EndsWith('le', [System.StringComparison]::Ordinal) -and $s.Length -gt 3 -and $s.EndsWith('əl', [System.StringComparison]::Ordinal) -and [StudentWordParts]::IsVowel($p.Sound[0])) { $s = $s.Substring(0, $s.Length - 2) + 'l' }
        if ($p.Cut.Length -gt 0) {
            if (!$s.EndsWith($p.Cut, [System.StringComparison]::Ordinal)) { return $null }
            $s = $s.Substring(0, $s.Length - $p.Cut.Length)
        }
        if ($p.Stress -ceq 'Take') { $s = $s.Replace('ˈ', 'ˌ') }
        if ($p.Stress -ceq 'Pull') { $s = [StudentWordParts]::Pull($s, $text.Substring(0, $text.Length - $p.Spelling.Length), $p.Sound.StartsWith('iə', [System.StringComparison]::Ordinal)) }
        if ($p.Sound -ceq 'S' -or $p.Sound -ceq 'D') { $s = [StudentWordParts]::Ending($s, $p.Sound) }
        elseif ($p.Before) { $s = $p.Sound + $s }
        else { $s = $s + $p.Sound }
        [StudentWord] $w = [StudentWord]::new()
        $w.Text = $text; $w.Sound = $s; $w.Piece = $p; $w.Inner = $inner; $w.Pieces = $inner.Pieces + 1; $w.Known = [Math]::Min($inner.Known, $text.Length - $p.Spelling.Length)
        return $w
    }

    # The best of two: fewer pieces, then more letters from known words. An equal one with another sound is a rival.
    static [StudentWord] Better([StudentWord] $a, [StudentWord] $b) {
        if ([object]::ReferenceEquals($null, $a)) { return $b }
        if ([object]::ReferenceEquals($null, $b)) { return $a }
        if ($a.Pieces -ne $b.Pieces) { if ($a.Pieces -lt $b.Pieces) { return $a }; return $b }
        # Two endings on the same word: the longer one is meant. Create, creation is -ation, not -ion.
        if (![object]::ReferenceEquals($null, $a.Piece) -and ![object]::ReferenceEquals($null, $b.Piece) -and !$a.Piece.Before -and !$b.Piece.Before -and $a.Inner.Text -ceq $b.Inner.Text -and $a.Piece.Spelling.Length -ne $b.Piece.Spelling.Length) {
            if ($a.Piece.Spelling.Length -gt $b.Piece.Spelling.Length) { return $a }
            return $b
        }
        if ($a.Known -ne $b.Known) { if ($a.Known -gt $b.Known) { return $a }; return $b }
        if ($a.Sound -cne $b.Sound) { $a.Rivals++ }
        return $a
    }

    # A known word's reading as the first of the kinds wanted that it has. A word of no known kind answers from five letters.
    [string] Find([string] $text, [string] $wanted) {
        if ($text.Length -lt 3) { return '' }
        [int] $id = $this.Place.Invoke($text)
        if ($id -lt 0) { return '' }
        [int] $flags = $this.Kinds.Invoke($id) -band 31
        for ([int] $i = 0; $i -lt $wanted.Length; $i++) {
            [int] $kind = [int]$wanted[$i] - 48
            if (($flags -band (1 -shl $kind)) -eq 0) { continue }
            [string] $found = $this.Reading.Invoke($id, $kind)
            if ($found.Length -gt 0) { return $found.Split('|')[0] }
        }
        if ($flags -eq 0 -and $text.Length -ge 5) { return $this.Reading.Invoke($id, 0).Split('|')[0] }
        return ''
    }

    # A known word as it is, otherwise the best way to build it. Nothing when there is none.
    [StudentWord] Build([string] $text, [string] $kinds, [int] $depth) {
        [StudentWord] $best = $null
        if ($this.Held.TryGetValue($text + $kinds, [ref] $best)) { return $best }
        [string] $sound = $this.Find($text, $kinds)
        if ($sound.Length -gt 0) {
            $best = [StudentWord]::new()
            $best.Text = $text; $best.Sound = [StudentWordParts]::Lone($sound); $best.Known = $text.Length
            $this.Held.set_Item($text + $kinds, $best)
            return $best
        }
        if ($depth -ge 5) { return $null }
        return $this.Compose($text, $kinds, $depth)
    }

    # The best way to build a word without looking the whole word up.
    [StudentWord] Compose([string] $text, [string] $kinds, [int] $depth) {
        [StudentWord] $best = $null
        for ([int] $i = 0; $i -lt $this.List.Length; $i++) {
            [StudentWordPiece] $p = $this.List[$i]
            [int] $n = $text.Length - $p.Spelling.Length
            if ($n -lt 2 -or ![StudentWordParts]::Shares($kinds, $p.Gives)) { continue }
            if ($p.Before) {
                if ($n -ge 3 -and $text.StartsWith($p.Spelling, [System.StringComparison]::Ordinal)) { $best = [StudentWordParts]::Better($best, $this.With($p, $text, $text.Substring($p.Spelling.Length), $depth)) }
                continue
            }
            if (!$text.EndsWith($p.Spelling, [System.StringComparison]::Ordinal)) { continue }
            [string] $stem = $text.Substring(0, $n)
            if ($p.Was.Length -gt 0) { $best = [StudentWordParts]::Better($best, $this.With($p, $text, $stem + $p.Was, $depth)); continue }
            [char] $last = $stem[$n - 1]
            [bool] $open = 'aeiouy'.IndexOf($p.Spelling[0]) -ge 0
            [StudentWord] $silent = $null
            if ($open -and $last -cne [char]101 -and ($n -lt 3 -or $last -cne $stem[$n - 2])) { $silent = $this.With($p, $text, $stem + 'e', $depth) }
            # Hoping is hope; hop would have been hopping. Otherwise the word as it stands comes first.
            if ([object]::ReferenceEquals($null, $silent) -or ![StudentWordParts]::WouldDouble($stem)) { $best = [StudentWordParts]::Better($best, $this.With($p, $text, $stem, $depth)) }
            $best = [StudentWordParts]::Better($best, $silent)
            if ($open) {
                if ($n -ge 3 -and $last -ceq $stem[$n - 2] -and 'bdfgklmnprstvz'.IndexOf($last) -ge 0) { $best = [StudentWordParts]::Better($best, $this.With($p, $text, $stem.Substring(0, $n - 1), $depth)) }
            }
            if ($n -ge 3 -and $last -ceq [char]105 -and $p.Spelling -cne 'ing') { $best = [StudentWordParts]::Better($best, $this.With($p, $text, $stem.Substring(0, $n - 1) + 'y', $depth)) }
        }
        # Two known words joined. The first keeps the main stress.
        if ($depth -lt 3) {
            for ([int] $at = 3; $at -le $text.Length - 3; $at++) {
                if ($this.IsPiece($text.Substring(0, $at), $true) -or $this.IsPiece($text.Substring($at), $false)) { continue }
                if ($this.Find($text.Substring(0, $at), '012').Length -eq 0 -or $this.Find($text.Substring($at), '01').Length -eq 0) { continue }
                [StudentWord] $w = [StudentWord]::new()
                $w.Text = $text
                $w.Inner = $this.Build($text.Substring(0, $at), '012', $depth + 1)
                $w.Second = $this.Build($text.Substring($at), '01', $depth + 1)
                $w.Sound = $w.Inner.Sound + $w.Second.Sound.Replace('ˌ', '').Replace('ˈ', 'ˌ')
                $w.Pieces = 2
                $w.Known = $text.Length
                $best = [StudentWordParts]::Better($best, $w)
            }
        }
        return $best
    }

    # -ability and -less are also words, but not ones to join.
    [bool] IsPiece([string] $text, [bool] $before) {
        for ([int] $i = 0; $i -lt $this.List.Length; $i++) { if ($this.List[$i].Before -eq $before -and $this.List[$i].Spelling -ceq $text) { return $true } }
        return $false
    }

    [StudentWord] With([StudentWordPiece] $p, [string] $text, [string] $stem, [int] $depth) {
        if ($stem.Length -lt 2) { return $null }
        [StudentWord] $inner = $this.Build($stem, $p.Of, $depth + 1)
        if ([object]::ReferenceEquals($null, $inner)) { return $null }
        if (![object]::ReferenceEquals($null, $inner.Piece) -and $inner.Piece.Spelling -ceq $p.Spelling) { return $null }
        return [StudentWordParts]::Put($p, $text, $inner)
    }
}

# The frontend with words it would have guessed from their spelling built from known parts instead. Nothing else in it changes.
# A sentence's WordParts names each word built this way, with the parts kept as objects and the guess it replaced.
# Book is the dictionary: what a part sounds like is asked there first.
function Open-StudentWordParts($Frontend, [type] $Lexicon, [type] $Kernel, [string[]] $Pieces, [string[]] $ShortForms, $Learned, $Book = $null) {
    $short = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
    foreach ($row in $ShortForms) { if ($row -and $row[0] -cne '#') { $f = $row.Split(','); $short.Add($f[0], $f[1]) } }
    $spell = $Lexicon.Assembly.GetType('CorePolish', $true).GetMethod('Spell').CreateDelegate([Func[string, string]])
    $inner = $Frontend.Pronounce; $same = { param($x) ([string]$x).Replace('ˈ', '').Replace('ˌ', '') }
    $phonesOf = $Lexicon.GetMethod('Phones').CreateDelegate([Func[int, int, string]]); if ($Book) { $phonesOf = [Func[int, int, string]] { param($id, $role) $was = [string]$Lexicon::Phones($id, $role); if (!$was) { return $was }; $entry = $Book.Find($Lexicon::Form($id)); if (!$entry -or @($entry.Others.Where({ $_ -ceq $was })).Count) { return $was }; $entry.Phones }.GetNewClosure() }
    $made = $Kernel::new((@($Pieces | Where-Object { $_ -and $_[0] -cne '#' }) -join ';'), $Lexicon.GetMethod('Find').CreateDelegate([Func[string, int]]), $Lexicon.GetMethod('Capabilities').CreateDelegate([Func[int, int]]), $phonesOf)
    $pronounce = {
        param([string] $Sentence)
        $result = $inner.Invoke($Sentence); $built = [Collections.Generic.List[object]]::new(); $edits = [Collections.Generic.List[object]]::new()
        $result | Add-Member -NotePropertyName WordParts -NotePropertyValue $built -Force
        if (!$result.Complete -or !$result.KokoroPhones) { return $result }
        foreach ($token in $result.Tokens) {
            if ($null -eq $token.EmissionStart) { continue }
            $was = [string]$token.Pron; $way = ''; $word = $null; $lower = $token.Word.ToLowerInvariant()
            $guessed = $token.PronunciationSource -ceq 'Phonics'; $rule = $false
            # A word with an apostrophe that came out letter by letter: o'clock is a weak o and the rest, O'Brien a full one, and any
            # other, such as B'Elanna, is read as if the mark were not there. A possessive keeps its ending.
            if ($Learned -and $token.PronunciationSource -ceq 'Spelled' -and $lower.IndexOfAny([char[]](39, 0x2019)) -gt 0) {
                $stem = $lower.Replace([char]0x2019, [char]39); $owned = $stem.EndsWith("'s"); if ($owned) { $stem = $stem.Substring(0, $stem.Length - 2) }
                $lead = ''; if ($stem.StartsWith("o'")) { $lead = $token.Word[0] -ceq [char]79 ? 'O' : 'ə'; $stem = $stem.Substring(2) }
                $stem = $stem.Replace("'", ''); $plain = $stem.Length -gt 1; foreach ($c in $stem.ToCharArray()) { if ($c -lt [char]97 -or $c -gt [char]122) { $plain = $false } }
                if ($plain) {
                    $alone = @($inner.Invoke("$stem.").Tokens.Where({ $_.Word -ceq $stem }))[0]; $cut = $lead ? -1 : $lower.IndexOfAny([char[]](39, 0x2019)); $sound = $alone -and $alone.PronunciationSource -cnotin 'Phonics', 'Spelled', 'Acronym' ? [string]$alone.Pron : $Learned.Read($stem)
                    # One consonant before the mark, as in B'Elanna: what follows the mark begins the word, so the first part is quick and weak and the open a after it is the one in father: buh-LAHN-uh.
                    if ($cut -eq 1 -and $stem.Length -gt 3 -and 'aeiou'.IndexOf($stem[1]) -ge 0 -and $sound.Length -gt 2 -and 'əɪᵻ'.IndexOf($sound[1]) -ge 0) { $sound = $sound.Substring(0, 1) + 'ə' + $sound.Substring(2).Replace('ˈæ', 'ˈɑ') }
                    $spoken = $lead + $sound; if ($owned) { $spoken = $Kernel::Ending($spoken, 'S') }
                    if (([string]$result.KokoroPhones).Substring($token.EmissionStart, $was.Length) -cne $was) { continue }
                    $built.Add([pscustomobject]@{ Word = $token.Word; Was = $was; Spoken = $spoken; Parts = $null; Why = $Learned.Why($stem) }); $edits.Add(@([int]$token.EmissionStart, $was.Length, $spoken)); $token.Resolve($spoken); $token.PronunciationSource = 'Apostrophe'; continue
                }
            }
            # Chat's short forms: the few in the table, and by rule any guessed word with no vowel letter, such as btw.
            $listed = ($short.TryGetValue($token.Word, [ref]$way) -or $short.TryGetValue($lower, [ref]$way)) -and $way -cne 'Keep'
            # A word with an ending that came out as a row of letters, its s among them: Sony's, dm's, DVDs. It is what the word
            # is said as alone, and then the ending. An apostrophe, or a small s after capitals, shows the s is an ending; IRS and
            # gps have neither.
            $ended = ''
            if ($token.Word -cmatch "^(?<bare>[A-Za-z]{2,})['\u2019][sS]$|^(?<bare>[B-DF-HJ-NP-TV-Z]{2,5})s$") {
                $bare = $Matches['bare']; $dumb = $bare -match '^[b-df-hj-np-tv-z]{2,5}$'
                if ((& $same $was) -ceq (& $same $spell.Invoke($bare.ToUpperInvariant() + 'S')) -or ($guessed -and $dumb)) {
                    $said = ''; $null = $short.TryGetValue($bare.ToLowerInvariant(), [ref]$said); $alone = @($inner.Invoke("$bare.").Tokens.Where({ $_.Word -ceq $bare }))[0]
                    if ($said -ceq 'Letters' -or (!$said -and $dumb -and (!$alone -or $alone.PronunciationSource -ceq 'Phonics'))) { $said = $spell.Invoke($bare.ToUpperInvariant()) } elseif (!$said -or $said -cin 'Plural', 'Keep') { $said = $alone ? [string]$alone.Pron : '' }
                    if ($said) { $ended = $Kernel::Ending($said, 'S') }
                }
            }
            # A plural is never spelled with es after rr, so Torres and Barres are Spanish names, and the ending is a syllable.
            $spanish = $guessed -and $Learned -and $token.Word -cmatch '^[A-Z][a-z]+rres$'
            if ($spanish) { $spoken = $Learned.Read($lower.Substring(0, $lower.Length - 2)) + 'əs'; $rule = $true }
            elseif ($ended) { $spoken = $ended; if ($spoken -ceq $was) { continue } }
            elseif ($listed -or ($guessed -and !$way -and ($token.Identity ? $token.Word : $lower) -cmatch '^[b-df-hj-np-tv-xz]{2,6}$')) {
                $spoken = switch ($listed ? $way : 'Letters') { 'Letters' { $spell.Invoke($lower.ToUpperInvariant()) } 'Plural' { $Kernel::Ending($spell.Invoke($lower.Substring(0, $lower.Length - 1).ToUpperInvariant()), 'S') } default { $way } }
            } else {
                if (!$guessed) { continue }
                $word = $made.Compose($lower, '01234', 0);
                # With no parts to go by, the learned rules speak in place of the phonemizer's guess, their own stress included. A reading
                # without a vowel, as of hm, is no reading, and the guess stays.
                $plain = !$word -and $Learned -and $lower.Length -gt 1; if ($plain) { foreach ($c in $lower.ToCharArray()) { if ($c -lt [char]97 -or $c -gt [char]122) { $plain = $false } } }
                if ($plain) { $rule = $true }
                if (!$word -and !$rule) { continue }
                if ($rule) { $sound = $Learned.Read($lower); if ($sound.IndexOfAny('AIOWYaeiouæɑɐɒɔəɚɛɜɪʊʌᵻ'.ToCharArray()) -lt 0) { continue } } else { $sound = $word ? $word.Sound : $was }
                $spoken = ConvertTo-StudentSpoken $sound $was; if (!$word -and $spoken -ceq $was) { continue }
            }
            if (([string]$result.KokoroPhones).Substring($token.EmissionStart, $was.Length) -cne $was) { continue }
            $built.Add([pscustomobject]@{ Word = $token.Word; Was = $was; Spoken = $spoken; Parts = $word; Why = $rule ? $Learned.Why($lower) : $null })
            $edits.Add(@([int]$token.EmissionStart, $was.Length, $spoken)); $token.Resolve($spoken); $token.PronunciationSource = $word ? 'Parts' : $rule ? 'Rules' : 'ShortForm'
        }
        if ($edits.Count) { Edit-StudentPhones $result $edits }
        $result
    }.GetNewClosure()
    $held = @{}; foreach ($name in 'Edit-StudentPhones', 'ConvertTo-StudentSpoken') { $held[$name] = (Get-Item "function:$name").ScriptBlock }
    & $pronounce.Module { param($Held) $script:ErrorActionPreference = 'Stop'; foreach ($name in $Held.Keys) { Set-Item "function:script:$name" $Held[$name] } } $held
    $copy = $Frontend.PSObject.Copy(); $copy.Pronounce = [Func[string, object]]$pronounce; $copy | Add-Member -NotePropertyName Words -NotePropertyValue $made -Force; $copy
}

# Rules with exceptions, found from examples. A rule is one fact and what follows from it, and it owns the narrower rules that
# correct it, so a new rule can only change the cases its owner covers and nothing learned elsewhere is disturbed.
# A step is one letter in a word, and what is found is the sound it makes there. PSC compiles these declarations.
class StudentRule {
    StudentRule() {}
    [int] $Kind         # which question about the step
    [int] $Value        # the answer that makes the rule apply
    [int] $Gives        # the sound that follows
    [int] $Covered      # cases it reached where it was proposed, how many were right, what it mended and broke
    [int] $Right
    [int] $Mends
    [int] $Breaks
    [int] $TestedMends  # the same where it was only tested
    [int] $TestedBreaks
    [string] $Witness   # a word that asked for it
    [StudentRule] $Of
    [StudentRule] $And     # a further fact that must hold too, in a rule a person wrote
    [string] $Written   # the line a person wrote
    [int] $Shift        # how far before the letter its facts are about
    [System.Collections.Generic.List[StudentRule]] $Except
    [int] $Reached      # every case it decides, and the sounds those cases really have
    [System.Collections.Generic.Dictionary[string, int]] $Heard
}

class StudentLearner {
    [string[]] $Sounds
    [int] $SoundCount
    [System.Collections.Generic.Dictionary[string, int]] $SoundOf
    [StudentRule[]] $Roots
    # the steps of every word, end to end
    [string[]] $Words
    [int[]] $Start
    [int[]] $Part       # 0 proposes, 1 tests, 2 is only for judging
    [int[]] $Said       # the sound at each step
    [int] $Admitted
    [System.Collections.Generic.List[string]] $Admissions   # the written rules in force
    [int] $Rejected

    StudentLearner() {
        $this.Sounds = [string[]]::new(4096)
        $this.SoundOf = [System.Collections.Generic.Dictionary[string, int]]::new([System.StringComparer]::Ordinal)
        $this.Roots = [StudentRule[]]::new(27)
        $this.Admissions = [System.Collections.Generic.List[string]]::new()
        [int] $silent = $this.Name('')
    }

    static [int] Kinds() { return 36 }
    static [bool] IsVowel([char] $c) { return 'AIOWYaeiouæɑɐɒɔəɚɛɜɪʊʌᵻ'.IndexOf($c) -ge 0 }

    [int] Name([string] $sound) {
        [int] $id = 0
        if ($this.SoundOf.TryGetValue($sound, [ref] $id)) { return $id }
        $id = $this.SoundCount
        $this.Sounds[$id] = $sound
        $this.SoundOf.set_Item($sound, $id)
        $this.SoundCount = $id + 1
        return $id
    }

    # A pronunciation as units: each vowel with its stress mark, each consonant alone.
    static [string[]] Units([string] $sound) {
        [System.Collections.Generic.List[string]] $u = [System.Collections.Generic.List[string]]::new()
        [string] $mark = ''
        for ([int] $i = 0; $i -lt $sound.Length; $i++) {
            [char] $c = $sound[$i]
            if ($c -ceq [char]712 -or $c -ceq [char]716) { $mark = $sound.Substring($i, 1); continue }
            if ([StudentLearner]::IsVowel($c)) { $u.Add($mark + $sound.Substring($i, 1)); $mark = '' } else { $u.Add($sound.Substring($i, 1)) }
        }
        return $u.ToArray()
    }

    static [int] Code([string] $w, [int] $i) { if ($i -lt 0 -or $i -ge $w.Length) { return 27 }; return [int]$w[$i] - 96 }
    static [bool] Open([int] $c) { return $c -eq 1 -or $c -eq 5 -or $c -eq 9 -or $c -eq 15 -or $c -eq 21 -or $c -eq 25 }
    static [int] Shape([int] $c) { if ($c -eq 27) { return 3 }; if ([StudentLearner]::Open($c)) { return 1 }; return 2 }

    static [int] Run([string] $w, [int] $from, [int] $step, [int] $n) {
        [int] $v = 0
        for ([int] $i = 0; $i -lt $n; $i++) { $v = $v * 32 + [StudentLearner]::Code($w, $from + $i * $step) }
        return $v
    }
    static [int] Shapes([string] $w, [int] $from, [int] $step, [int] $n) {
        [int] $v = 0
        for ([int] $i = 0; $i -lt $n; $i++) { $v = $v * 4 + [StudentLearner]::Shape([StudentLearner]::Code($w, $from + $i * $step)) }
        return $v
    }
    static [int] Groups([string] $w, [int] $from, [int] $to) {
        [int] $n = 0
        [bool] $in = $false
        for ([int] $i = $from; $i -lt $to; $i++) {
            [bool] $open = [StudentLearner]::Open([StudentLearner]::Code($w, $i))
            if ($open -and !$in) { $n++ }
            $in = $open
        }
        return $n
    }

    # The answer to one question about the letter at a place. Said holds the sounds already settled to its right.
    [int] Ask([int] $kind, [string] $w, [int] $at, [int[]] $said, [int] $base) {
        [int] $n = $w.Length
        if ($kind -lt 4) { return [StudentLearner]::Run($w, $at + 1, 1, $kind + 1) }
        if ($kind -lt 8) { return [StudentLearner]::Run($w, $at - 1, -1, $kind - 3) }
        if ($kind -eq 8) { return [StudentLearner]::Code($w, $at - 1) * 32 + [StudentLearner]::Code($w, $at + 1) }
        if ($kind -eq 9) { return [StudentLearner]::Code($w, $at - 1) * 1024 + [StudentLearner]::Run($w, $at + 1, 1, 2) }
        if ($kind -eq 10) { return [StudentLearner]::Run($w, $at - 1, -1, 2) * 32 + [StudentLearner]::Code($w, $at + 1) }
        if ($kind -eq 11) { return [StudentLearner]::Run($w, $at - 1, -1, 2) * 1024 + [StudentLearner]::Run($w, $at + 1, 1, 2) }
        if ($kind -lt 15) { return [StudentLearner]::Code($w, $at + $kind - 10) }
        if ($kind -lt 17) { return [StudentLearner]::Code($w, $at - $kind + 13) }
        if ($kind -lt 21) { return [StudentLearner]::Shapes($w, $at + 1, 1, $kind - 16) }
        if ($kind -lt 24) { return [StudentLearner]::Shapes($w, $at - 1, -1, $kind - 20) }
        if ($kind -eq 24) { return [StudentLearner]::Groups($w, $at + 1, $n) }
        if ($kind -eq 25) { return [StudentLearner]::Groups($w, 0, $at) }
        if ($kind -lt 29) { return [StudentLearner]::Run($w, $n - 1, -1, $kind - 24) }
        if ($kind -lt 32) { return [StudentLearner]::Run($w, 0, 1, $kind - 28) }
        if ($kind -eq 32) { if ($at -gt 0 -and $w[$at - 1] -ceq $w[$at]) { return 1 }; return 0 }
        if ($kind -eq 33) {
            for ([int] $i = $at + 1; $i -lt $n; $i++) { if ($this.Sounds[$said[$base + $i]].IndexOf([char]712) -ge 0) { return 1 } }
            return 0
        }
        if ($kind -eq 34) {
            for ([int] $i = $at + 1; $i -lt $n; $i++) { if ($said[$base + $i] -ne 0) { return $said[$base + $i] } }
            return 0
        }
        # how many vowels have been said to the right
        [int] $v = 0
        for ([int] $i = $at + 1; $i -lt $n; $i++) {
            [string] $s = $this.Sounds[$said[$base + $i]]
            for ([int] $j = 0; $j -lt $s.Length; $j++) { if ([StudentLearner]::IsVowel($s[$j])) { $v++ } }
        }
        return $v
    }

    # Which letters made which sounds: each letter gives none, one or two units. Settled by what letters usually give.
    [int] Align([string[]] $words, [string[]] $sounds, [int[]] $part, [int] $rounds) {
        [int] $n = $words.Length
        [string[][]] $units = [string[][]]::new($n)
        for ([int] $i = 0; $i -lt $n; $i++) { $units[$i] = [StudentLearner]::Units($sounds[$i]) }
        [System.Collections.Generic.Dictionary[string, double]] $cost = $null
        [int[][]] $made = [int[][]]::new($n)
        for ([int] $round = 0; $round -lt $rounds; $round++) {
            [System.Collections.Generic.Dictionary[string, double]] $count = [System.Collections.Generic.Dictionary[string, double]]::new([System.StringComparer]::Ordinal)
            [double[]] $total = [double[]]::new(27)
            for ([int] $i = 0; $i -lt $n; $i++) {
                $made[$i] = $this.Fit($words[$i], $units[$i], $cost)
                if ($made[$i].Length -eq 0) { continue }
                [int] $u = 0
                for ([int] $j = 0; $j -lt $words[$i].Length; $j++) {
                    [string] $key = $words[$i].Substring($j, 1) + [StudentLearner]::Bare($units[$i], $u, $made[$i][$j])
                    [double] $c = 0
                    [bool] $had = $count.TryGetValue($key, [ref] $c)
                    $count.set_Item($key, $c + 1)
                    $total[[int]$words[$i][$j] - 96] += 1
                    $u += $made[$i][$j]
                }
            }
            $cost = [System.Collections.Generic.Dictionary[string, double]]::new([System.StringComparer]::Ordinal)
            foreach ($key in $count.Keys) { $cost.set_Item($key, [Math]::Log($total[[int]$key[0] - 96] / $count.get_Item($key))) }
        }
        [int] $kept = 0
        [int] $steps = 0
        for ([int] $i = 0; $i -lt $n; $i++) { if ($made[$i].Length -gt 0) { $kept++; $steps += $words[$i].Length } }
        $this.Words = [string[]]::new($kept)
        $this.Start = [int[]]::new($kept + 1)
        $this.Part = [int[]]::new($kept)
        $this.Said = [int[]]::new($steps)
        [int] $k = 0
        [int] $at = 0
        for ([int] $i = 0; $i -lt $n; $i++) {
            if ($made[$i].Length -eq 0) { continue }
            $this.Words[$k] = $words[$i]
            $this.Start[$k] = $at
            $this.Part[$k] = $part[$i]
            [int] $u = 0
            for ([int] $j = 0; $j -lt $words[$i].Length; $j++) {
                [string] $s = ''
                for ([int] $m = 0; $m -lt $made[$i][$j]; $m++) { $s = $s + $units[$i][$u + $m] }
                $this.Said[$at] = $this.Name($s)
                $u += $made[$i][$j]
                $at++
            }
            $k++
        }
        $this.Start[$kept] = $at
        return $kept
    }

    static [string] Bare([string[]] $units, [int] $at, [int] $n) {
        [string] $s = ''
        for ([int] $m = 0; $m -lt $n; $m++) { $s = $s + $units[$at + $m] }
        return $s.Replace('ˈ', '').Replace('ˌ', '')
    }

    # The cheapest way to share the units out. Before anything is known, vowels go with vowels and consonants with consonants.
    [int[]] Fit([string] $w, [string[]] $u, [System.Collections.Generic.Dictionary[string, double]] $cost) {
        [int] $n = $w.Length
        [int] $m = $u.Length
        [int] $wide = $m + 1
        [double[]] $best = [double[]]::new(($n + 1) * $wide)
        [int[]] $took = [int[]]::new(($n + 1) * $wide)
        for ([int] $i = 0; $i -lt $best.Length; $i++) { $best[$i] = 1000000000 }
        $best[0] = 0
        for ([int] $i = 0; $i -lt $n; $i++) {
            [bool] $open = [StudentLearner]::Open([int]$w[$i] - 96)
            for ([int] $j = 0; $j -le $m; $j++) {
                [double] $here = $best[$i * $wide + $j]
                if ($here -ge 1000000000) { continue }
                for ([int] $t = 0; $t -le 2 -and $j + $t -le $m; $t++) {
                    [double] $c = 0
                    if ([object]::ReferenceEquals($null, $cost)) {
                        if ($t -eq 0) { $c = 2 } elseif ($t -eq 2) { $c = 4 }
                        for ([int] $x = 0; $x -lt $t; $x++) { [string] $s = $u[$j + $x]; if ([StudentLearner]::IsVowel($s[$s.Length - 1]) -ne $open) { $c += 3 } elseif (!$open -and $s[0] -ceq $w[$i]) { $c -= 1 } }
                    }
                    elseif (!$cost.TryGetValue($w.Substring($i, 1) + [StudentLearner]::Bare($u, $j, $t), [ref] $c)) { $c = 14 }
                    [int] $to = ($i + 1) * $wide + $j + $t
                    if ($here + $c -lt $best[$to]) { $best[$to] = $here + $c; $took[$to] = $t }
                }
            }
        }
        if ($best[$n * $wide + $m] -ge 1000000000) { return [int[]]::new(0) }
        [int[]] $out = [int[]]::new($n)
        [int] $j2 = $m
        for ([int] $i = $n; $i -gt 0; $i--) { $out[$i - 1] = $took[$i * $wide + $j2]; $j2 -= $out[$i - 1] }
        return $out
    }

    # Every rule for one letter. Price is how many more cases a rule must mend than break where it is proposed.
    [int] Learn([int] $letter, [int] $price, [int] $testPrice) {
        [int] $k = [StudentLearner]::Kinds()
        [int] $n = 0
        for ([int] $i = 0; $i -lt $this.Words.Length; $i++) { if ($this.Part[$i] -lt 2) { [string] $w = $this.Words[$i]; for ([int] $j = 0; $j -lt $w.Length; $j++) { if ([int]$w[$j] - 96 -eq $letter) { $n++ } } } }
        if ($n -eq 0) { return 0 }
        [int[]] $facts = [int[]]::new($n * $k)
        [int[]] $want = [int[]]::new($n)
        [int[]] $word = [int[]]::new($n)
        [System.Collections.Generic.Dictionary[long, int]] $known = [System.Collections.Generic.Dictionary[long, int]]::new()
        [System.Collections.Generic.List[long]] $keys = [System.Collections.Generic.List[long]]::new()
        [System.Collections.Generic.Dictionary[int, int]] $local = [System.Collections.Generic.Dictionary[int, int]]::new()
        [System.Collections.Generic.List[int]] $names = [System.Collections.Generic.List[int]]::new()
        [System.Collections.Generic.List[int]] $propose = [System.Collections.Generic.List[int]]::new()
        [System.Collections.Generic.List[int]] $test = [System.Collections.Generic.List[int]]::new()
        [int] $r = 0
        for ([int] $i = 0; $i -lt $this.Words.Length; $i++) {
            if ($this.Part[$i] -ge 2) { continue }
            [string] $w = $this.Words[$i]
            for ([int] $j = 0; $j -lt $w.Length; $j++) {
                if ([int]$w[$j] - 96 -ne $letter) { continue }
                for ([int] $q = 0; $q -lt $k; $q++) {
                    [long] $key = [long]$q * 4194304 + $this.Ask($q, $w, $j, $this.Said, $this.Start[$i])
                    [int] $id = 0
                    if (!$known.TryGetValue($key, [ref] $id)) { $id = $keys.Count; $known.set_Item($key, $id); $keys.Add($key) }
                    $facts[$r * $k + $q] = $id
                }
                [int] $s = $this.Said[$this.Start[$i] + $j]
                [int] $ls = 0
                if (!$local.TryGetValue($s, [ref] $ls)) { $ls = $names.Count; $local.set_Item($s, $ls); $names.Add($s) }
                $want[$r] = $ls
                $word[$r] = $i
                if ($this.Part[$i] -eq 0) { $propose.Add($r) } else { $test.Add($r) }
                $r++
            }
        }
        [int] $m = $names.Count
        [int[]] $count = [int[]]::new($keys.Count * $m)
        [int[]] $all = [int[]]::new($m)
        for ([int] $i = 0; $i -lt $propose.Count; $i++) { $all[$want[$propose[$i]]] += 1 }
        [int] $top = 0
        for ([int] $s = 1; $s -lt $m; $s++) { if ($all[$s] -gt $all[$top]) { $top = $s } }
        [StudentRule] $root = [StudentRule]::new()
        $root.Kind = -1; $root.Gives = $names[$top]; $root.Covered = $propose.Count; $root.Right = $all[$top]
        $root.Except = [System.Collections.Generic.List[StudentRule]]::new()
        $this.Roots[$letter] = $root
        [int[]] $best = [int[]]::new($keys.Count)      # the most a fact could mend, and the sound that would
        [int[]] $gives = [int[]]::new($keys.Count)
        return $this.Grow($root, $top, $propose.ToArray(), $test.ToArray(), $facts, $want, $word, $keys, $names, $count, $best, $gives, $price, $testPrice)
    }

    [int] Grow([StudentRule] $rule, [int] $now, [int[]] $rows, [int[]] $test, [int[]] $facts, [int[]] $want, [int[]] $word, [System.Collections.Generic.List[long]] $keys, [System.Collections.Generic.List[int]] $names, [int[]] $count, [int[]] $best, [int[]] $gives, [int] $price, [int] $testPrice) {
        [int] $k = [StudentLearner]::Kinds()
        [int] $m = $names.Count
        [int] $wrong = 0
        for ([int] $i = 0; $i -lt $rows.Length; $i++) { if ($want[$rows[$i]] -ne $now) { $wrong++ } }
        if ($wrong -lt $price) { return 0 }
        [int] $made = 0
        [System.Collections.Generic.List[int]] $touched = [System.Collections.Generic.List[int]]::new()
        for ([int] $i = 0; $i -lt $rows.Length; $i++) {
            [int] $r = $rows[$i]
            for ([int] $q = 0; $q -lt $k; $q++) {
                [int] $f = $facts[$r * $k + $q]
                if ($best[$f] -eq 0) { $best[$f] = -1; $touched.Add($f) }
                $count[$f * $m + $want[$r]] += 1
            }
        }
        for ([int] $i = 0; $i -lt $touched.Count; $i++) { $this.Weigh($touched[$i], $m, $now, $count, $best, $gives) }
        [System.Collections.Generic.List[StudentRule]] $kids = [System.Collections.Generic.List[StudentRule]]::new()
        [System.Collections.Generic.List[int[]]] $kidRows = [System.Collections.Generic.List[int[]]]::new()
        [System.Collections.Generic.List[int[]]] $kidTest = [System.Collections.Generic.List[int[]]]::new()
        [System.Collections.Generic.List[int]] $kidNow = [System.Collections.Generic.List[int]]::new()
        [System.Collections.Generic.HashSet[int]] $closed = [System.Collections.Generic.HashSet[int]]::new()
        while ($true) {
            [int] $pick = -1
            for ([int] $i = 0; $i -lt $touched.Count; $i++) {
                [int] $f = $touched[$i]
                if ($best[$f] -lt $price -or $closed.Contains($f)) { continue }
                if ($pick -lt 0 -or $best[$f] -gt $best[$pick] -or ($best[$f] -eq $best[$pick] -and $keys[$f] -lt $keys[$pick])) { $pick = $f }
            }
            if ($pick -lt 0) { break }
            [int] $q = [int][Math]::Floor($keys[$pick] / 4194304)
            [int] $to = $gives[$pick]
            [StudentRule] $x = [StudentRule]::new()
            [System.Collections.Generic.List[int]] $in = [System.Collections.Generic.List[int]]::new()
            [System.Collections.Generic.List[int]] $out = [System.Collections.Generic.List[int]]::new()
            [System.Collections.Generic.List[int]] $tin = [System.Collections.Generic.List[int]]::new()
            [System.Collections.Generic.List[int]] $tout = [System.Collections.Generic.List[int]]::new()
            for ([int] $i = 0; $i -lt $test.Length; $i++) {
                [int] $r = $test[$i]
                if ($facts[$r * $k + $q] -ne $pick) { $tout.Add($r); continue }
                $tin.Add($r)
                if ($want[$r] -eq $to) { $x.TestedMends += 1 } elseif ($want[$r] -eq $now) { $x.TestedBreaks += 1 }
            }
            if ($x.TestedMends - $x.TestedBreaks -lt $testPrice) { $x = $null; $this.Rejected += 1; $ignored = $closed.Add($pick); continue }
            for ([int] $i = 0; $i -lt $rows.Length; $i++) {
                [int] $r = $rows[$i]
                if ($facts[$r * $k + $q] -ne $pick) { $out.Add($r); continue }
                $in.Add($r)
                if ($want[$r] -eq $to) { $x.Mends += 1; if ($x.Mends -eq 1) { $x.Witness = $this.Words[$word[$r]] } } elseif ($want[$r] -eq $now) { $x.Breaks += 1 }
                for ([int] $p = 0; $p -lt $k; $p++) { $count[$facts[$r * $k + $p] * $m + $want[$r]] -= 1 }
            }
            # weigh again only what lost cases
            [System.Collections.Generic.HashSet[int]] $again = [System.Collections.Generic.HashSet[int]]::new()
            for ([int] $i = 0; $i -lt $in.Count; $i++) { for ([int] $p = 0; $p -lt $k; $p++) { [int] $f = $facts[$in[$i] * $k + $p]; if ($again.Add($f)) { $this.Weigh($f, $m, $now, $count, $best, $gives) } } }
            $x.Kind = $q; $x.Value = [int]($keys[$pick] - [long]$q * 4194304); $x.Gives = $names[$to]; $x.Covered = $in.Count; $x.Right = $x.Mends; $x.Of = $rule
            $x.Except = [System.Collections.Generic.List[StudentRule]]::new()
            $rule.Except.Add($x)
            $kids.Add($x); $kidRows.Add($in.ToArray()); $kidTest.Add($tin.ToArray()); $kidNow.Add($to)
            $rows = $out.ToArray()
            $test = $tout.ToArray()
            $made++
            $this.Admitted += 1
        }
        # leave the shared counts clean for the next rule
        for ([int] $i = 0; $i -lt $touched.Count; $i++) { [int] $f = $touched[$i]; $best[$f] = 0; for ([int] $s = 0; $s -lt $m; $s++) { $count[$f * $m + $s] = 0 } }
        for ([int] $i = 0; $i -lt $kids.Count; $i++) { $made += $this.Grow($kids[$i], $kidNow[$i], $kidRows[$i], $kidTest[$i], $facts, $want, $word, $keys, $names, $count, $best, $gives, $price, $testPrice) }
        return $made
    }

    [void] Weigh([int] $f, [int] $m, [int] $now, [int[]] $count, [int[]] $best, [int[]] $gives) {
        [int] $b = 0
        [int] $g = 0
        for ([int] $s = 0; $s -lt $m; $s++) { if ($s -ne $now -and $count[$f * $m + $s] -gt $b) { $b = $count[$f * $m + $s]; $g = $s } }
        $b -= $count[$f * $m + $now]
        if ($b -le 0) { $b = -1 }
        $best[$f] = $b
        $gives[$f] = $g
    }

    # The rule that decides a step: the narrowest one that applies.
    [StudentRule] Decide([string] $w, [int] $at, [int[]] $said, [int] $base) {
        [StudentRule] $rule = $this.Roots[[int]$w[$at] - 96]
        [bool] $more = ![object]::ReferenceEquals($null, $rule)
        while ($more) {
            $more = $false
            for ([int] $i = 0; $i -lt $rule.Except.Count; $i++) {
                [StudentRule] $x = $rule.Except[$i]
                if ($this.Holds($x, $w, $at, $said, $base)) { $rule = $x; $more = $true; break }
            }
        }
        return $rule
    }

    # What the cases a rule decides really sound like, so that a reading can be weighed against the company it keeps.
    [void] Tally() {
        for ([int] $i = 0; $i -lt $this.Words.Length; $i++) {
            if ($this.Part[$i] -ge 2) { continue }
            for ([int] $at = 0; $at -lt $this.Words[$i].Length; $at++) {
                [StudentRule] $rule = $this.Decide($this.Words[$i], $at, $this.Said, $this.Start[$i])
                if ([object]::ReferenceEquals($null, $rule)) { continue }
                if ([object]::ReferenceEquals($null, $rule.Heard)) { $rule.Heard = [System.Collections.Generic.Dictionary[string, int]]::new([System.StringComparer]::Ordinal) }
                [string] $s = $this.Sounds[$this.Said[$this.Start[$i] + $at]].Replace('ˌ', '')
                [int] $c = 0
                [bool] $had = $rule.Heard.TryGetValue($s, [ref] $c)
                $rule.Heard.set_Item($s, $c + 1)
                $rule.Reached += 1
            }
        }
    }

    # The strangest step of a listed word: the letter whose sound is rarest among the cases of the rule that decides it.
    # Zero means no other word in that company has it. The place is left in Strange.
    [int] $Strange
    [double] Usual([int] $i) {
        [double] $least = 1
        $this.Strange = -1
        for ([int] $at = 0; $at -lt $this.Words[$i].Length; $at++) {
            [StudentRule] $rule = $this.Decide($this.Words[$i], $at, $this.Said, $this.Start[$i])
            if ([object]::ReferenceEquals($null, $rule) -or [object]::ReferenceEquals($null, $rule.Heard)) { continue }
            [int] $c = 0
            [bool] $had = $rule.Heard.TryGetValue($this.Sounds[$this.Said[$this.Start[$i] + $at]].Replace('ˌ', ''), [ref] $c)
            [double] $share = $c / [double]($rule.Reached + 1)
            if ($share -lt $least) { $least = $share; $this.Strange = $at }
        }
        return $least
    }

    [bool] Holds([StudentRule] $x, [string] $w, [int] $at, [int[]] $said, [int] $base) {
        $at -= $x.Shift
        if ($at -lt 0) { return $false }
        while (![object]::ReferenceEquals($null, $x)) {
            if ($this.Ask($x.Kind, $w, $at, $said, $base) -ne $x.Value) { return $false }
            $x = $x.And
        }
        return $true
    }

    # Three sigma: the mends outnumber the breaks by more than three times what an even chance would give.
    static [bool] Established([int] $mends, [int] $breaks) {
        [int] $more = $mends - $breaks
        return $more -gt 0 -and $more * $more -ge 9 * ($mends + $breaks)
    }

    # Rules as text, one a line. A line under another and two spaces further in is its exception. The numbers after the first
    # bar are the cases it mended and broke where it was found, then where it was tested. The word after the second asked for it.
    static [string[]] Questions() {
        return 'next next next next previous previous previous previous around around2 2around 2around2 second third fourth second-back third-back shape shape shape shape shape-back shape-back shape-back vowels-after vowels-before ends ends ends begins begins begins doubled stressed-after then sounds-after'.Split(' ')
    }
    static [string] Letters([int] $v, [bool] $back) {
        [string] $o = ''
        while ($v -gt 0) {
            [int] $c = $v % 32
            [string] $l = '.'
            if ($c -ne 27) { $l = [string][char]($c + 96) }
            if ($back) { $o = $o + $l } else { $o = $l + $o }
            $v = ($v - $c) / 32
        }
        return $o
    }
    [string] Fact([int] $kind, [int] $v) {
        [string] $a = ''
        if ($kind -lt 4 -or ($kind -ge 12 -and $kind -lt 17) -or ($kind -ge 29 -and $kind -lt 32)) { $a = [StudentLearner]::Letters($v, $false) }
        elseif ($kind -lt 8 -or ($kind -ge 26 -and $kind -lt 29)) { $a = [StudentLearner]::Letters($v, $true) }
        elseif ($kind -lt 12) {
            [int] $right = 32
            if ($kind -eq 9 -or $kind -eq 11) { $right = 1024 }
            [int] $r = $v % $right
            $a = [StudentLearner]::Letters(($v - $r) / $right, $true) + '_' + [StudentLearner]::Letters($r, $false)
        }
        elseif ($kind -lt 24) {
            while ($v -gt 0) {
                [string] $l = '.'
                if ($v % 4 -eq 1) { $l = 'V' } elseif ($v % 4 -eq 2) { $l = 'C' }
                if ($kind -lt 21) { $a = $l + $a } else { $a = $a + $l }
                $v = ($v - $v % 4) / 4
            }
        }
        elseif ($kind -eq 34) { $a = $this.Sounds[$v] }
        else { $a = $v.ToString([System.Globalization.CultureInfo]::InvariantCulture) }
        return [StudentLearner]::Questions()[$kind] + '=' + $a
    }
    static [int] Packed([string] $a, [bool] $back) {
        [int] $v = 0
        for ([int] $i = 0; $i -lt $a.Length; $i++) {
            [char] $c = $a[$i]
            if ($back) { $c = $a[$a.Length - 1 - $i] }
            [int] $n = 27
            if ($c -cne [char]46) { $n = [int]$c - 96 }
            if ($n -lt 1 -or $n -gt 27) { throw [System.FormatException]::new('Only a to z and a dot for the edge of the word: ' + $a) }
            $v = $v * 32 + $n
        }
        return $v
    }
    # A fact from its text. Throws when it is not a question this learner can ask.
    [StudentRule] Question([string] $text) {
        [int] $eq = $text.IndexOf([char]61)
        if ($eq -lt 1) { throw [System.FormatException]::new('A fact is a question, an equals sign and an answer: ' + $text) }
        [string] $name = $text.Substring(0, $eq)
        [string] $a = $text.Substring($eq + 1)
        [string[]] $all = [StudentLearner]::Questions()
        [int] $kind = -1
        for ([int] $i = 0; $i -lt $all.Length; $i++) { if ($all[$i] -ceq $name) { $kind = $i; break } }
        if ($kind -lt 0) { throw [System.FormatException]::new('No question is called ' + $name) }
        [StudentRule] $x = [StudentRule]::new()
        if ($kind -eq 0 -or $kind -eq 4 -or $kind -eq 26 -or $kind -eq 29) {
            [int] $most = 3
            if ($kind -lt 8) { $most = 4 }
            [int] $least = 1
            if ($kind -eq 26) { $least = 2; $most = 4 }
            if ($a.Length -lt $least -or $a.Length -gt $most) { throw [System.FormatException]::new('Too many or too few letters: ' + $text) }
            $kind = $kind + $a.Length - $least
            if ($name -ceq 'ends') { $x.Value = [StudentLearner]::Packed($a, $true) } else { $x.Value = [StudentLearner]::Packed($a, $name -ceq 'previous') }
        }
        elseif ($kind -ge 8 -and $kind -lt 12) {
            [int] $bar = $a.IndexOf([char]95)
            [int] $right = 32
            if ($kind -eq 9 -or $kind -eq 11) { $right = 1024 }
            $x.Value = [StudentLearner]::Packed($a.Substring(0, $bar), $true) * $right + [StudentLearner]::Packed($a.Substring($bar + 1), $false)
        }
        elseif ($kind -lt 17) { $x.Value = [StudentLearner]::Packed($a, $false) }
        elseif ($kind -lt 24) {
            if ($kind -lt 21) { $kind = 15 + $a.Length + 1 } else { $kind = 20 + $a.Length }
            for ([int] $i = 0; $i -lt $a.Length; $i++) {
                [char] $c = $a[$i]
                if ($name -ceq 'shape-back') { $c = $a[$a.Length - 1 - $i] }
                [int] $n = 3
                if ($c -ceq [char]86) { $n = 1 } elseif ($c -ceq [char]67) { $n = 2 }
                $x.Value = $x.Value * 4 + $n
            }
        }
        elseif ($kind -eq 34) { $x.Value = $this.Name($a) }
        else { $x.Value = [int]::Parse($a, [System.Globalization.CultureInfo]::InvariantCulture) }
        $x.Kind = $kind
        return $x
    }
    static [string] Named([string] $sound) { if ($sound.Length -eq 0) { return 'silent' }; return $sound }

    [void] Put([StudentRule] $x, [string] $lead, [string] $what, [System.Collections.Generic.List[string]] $lines) {
        [string] $t = $lead + $what + ' => ' + [StudentLearner]::Named($this.Sounds[$x.Gives]) + ' | ' + $x.Mends.ToString() + ' ' + $x.Breaks.ToString() + ' ' + $x.TestedMends.ToString() + ' ' + $x.TestedBreaks.ToString() + ' | ' + $x.Witness
        $lines.Add($t)
        for ([int] $i = 0; $i -lt $x.Except.Count; $i++) {
            [StudentRule] $e = $x.Except[$i]
            if (![string]::IsNullOrEmpty($e.Written)) { continue }
            [string] $f = $this.Fact($e.Kind, $e.Value)
            [StudentRule] $a = $e.And
            while (![object]::ReferenceEquals($null, $a)) { $f = $f + ' & ' + $this.Fact($a.Kind, $a.Value); $a = $a.And }
            $this.Put($e, $lead + '  ', $f, $lines)
        }
    }
    [string[]] Write() {
        [System.Collections.Generic.List[string]] $lines = [System.Collections.Generic.List[string]]::new()
        for ([int] $i = 0; $i -lt $this.Admissions.Count; $i++) { $lines.Add('! ' + $this.Admissions[$i]) }
        for ([int] $l = 1; $l -lt 27; $l++) { if (![object]::ReferenceEquals($null, $this.Roots[$l])) { $this.Put($this.Roots[$l], '', [string][char]($l + 96), $lines) } }
        return $lines.ToArray()
    }

    # Reads what Write wrote.
    [int] Load([string[]] $lines) {
        [StudentRule[]] $above = [StudentRule[]]::new(64)
        [int] $n = 0
        [System.Collections.Generic.List[string]] $written = [System.Collections.Generic.List[string]]::new()
        for ([int] $i = 0; $i -lt $lines.Length; $i++) {
            [string] $t = $lines[$i].TrimEnd()
            if ($t.Length -eq 0 -or $t[0] -ceq [char]35) { continue }
            if ($t[0] -ceq [char]33) { $written.Add($t.Substring(2)); continue }
            [int] $deep = 0
            while ($t[$deep] -ceq [char]32) { $deep++ }
            [string[]] $f = $t.Substring($deep).Split('|')
            $deep = $deep / 2
            [int] $to = $f[0].IndexOf(' => ', [System.StringComparison]::Ordinal)
            [string] $what = $f[0].Substring(0, $to)
            [string] $gives = $f[0].Substring($to + 4).Trim()
            if ($gives -ceq 'silent') { $gives = '' }
            [StudentRule] $x = $null
            if ($deep -eq 0) { $x = [StudentRule]::new(); $x.Kind = -1; $this.Roots[[int]$what[0] - 96] = $x }
            else { $x = $this.Joined($what); $x.Of = $above[$deep - 1]; $above[$deep - 1].Except.Add($x) }
            $x.Gives = $this.Name($gives)
            $x.Except = [System.Collections.Generic.List[StudentRule]]::new()
            if ($f.Length -gt 1) {
                [string[]] $c = $f[1].Trim().Split(' ')
                if ($c.Length -eq 4) { $x.Mends = [int]::Parse($c[0]); $x.Breaks = [int]::Parse($c[1]); $x.TestedMends = [int]::Parse($c[2]); $x.TestedBreaks = [int]::Parse($c[3]) }
            }
            if ($f.Length -gt 2) { $x.Witness = $f[2].Trim() }
            $above[$deep] = $x
            $n++
        }
        for ([int] $i = 0; $i -lt $written.Count; $i++) { $this.Place($written[$i], $this.Understand($written[$i])); $n++ }
        return $n
    }
    [StudentRule] Joined([string] $what) {
        [string[]] $facts = $what.Split('&')
        [StudentRule] $first = $null
        [StudentRule] $last = $null
        for ([int] $i = 0; $i -lt $facts.Length; $i++) {
            [StudentRule] $q = $this.Question($facts[$i].Trim())
            if ([object]::ReferenceEquals($null, $first)) { $first = $q } else { $last.And = $q }
            $last = $q
        }
        return $first
    }

    # A line a person wrote: letters | facts => sound. The facts are about the first of the letters.
    [StudentRule] Understand([string] $line) {
        [int] $bar = $line.IndexOf([char]124)
        [int] $to = $line.IndexOf('=>', [System.StringComparison]::Ordinal)
        if ($bar -lt 1 -or $to -lt $bar) { throw [System.FormatException]::new('A rule is letters | facts => sound') }
        [string] $letters = $line.Substring(0, $bar).Trim()
        [string] $facts = $line.Substring($bar + 1, $to - $bar - 1).Replace(' and ', ' & ').Trim()
        if ($letters.Length -lt 1 -or $letters.Length -gt 5) { throw [System.FormatException]::new('One to five letters: ' + $letters) }
        [StudentRule] $x = $null
        if ($facts.Length -gt 0) { $x = $this.Joined($facts) }
        if ($letters.Length -gt 1) { [StudentRule] $n = $this.Question('next=' + $letters.Substring(1)); $n.And = $x; $x = $n }
        if ([object]::ReferenceEquals($null, $x)) { throw [System.FormatException]::new('One letter alone needs a fact') }
        return $x
    }
    static [string] Sounding([string] $line) {
        [string] $g = $line.Substring($line.IndexOf('=>', [System.StringComparison]::Ordinal) + 2).Split('|')[0].Trim()
        if ($g -ceq 'silent') { return '' }
        return $g
    }
    # Puts a written rule ahead of what was learned, sharing its sound out over its letters.
    [void] Place([string] $line, [StudentRule] $x) {
        [string] $letters = $line.Substring(0, $line.IndexOf([char]124)).Trim()
        [string[]] $u = [StudentLearner]::Units([StudentLearner]::Sounding($line))
        [int[]] $took = $this.Fit($letters, $u, $null)
        [int] $at = 0
        for ([int] $i = 0; $i -lt $letters.Length; $i++) {
            [string] $s = ''
            for ([int] $j = 0; $j -lt $took[$i]; $j++) { $s = $s + $u[$at + $j] }
            $at += $took[$i]
            [StudentRule] $r = [StudentRule]::new()
            $r.Kind = $x.Kind; $r.Value = $x.Value; $r.And = $x.And; $r.Shift = $i; $r.Written = $line; $r.Gives = $this.Name($s)
            $r.Mends = $x.Mends; $r.Breaks = $x.Breaks; $r.Witness = $x.Witness
            $r.Except = [System.Collections.Generic.List[StudentRule]]::new()
            $r.Of = $this.Roots[[int]$letters[$i] - 96]
            $r.Of.Except.Insert(0, $r)
        }
        $this.Admissions.Add($line)
    }

    # Weighs a written rule on every word at hand before it counts, and says what happened and why. Stress marks are left to the
    # learned rules, so they are not compared. An established rule goes in. Otherwise nothing changes.
    [string] Propose([string] $line) {
        [StudentRule] $x = $null
        [string] $wrong = ''
        try { $x = $this.Understand($line) } catch { $wrong = $_.Exception.Message }
        if ([object]::ReferenceEquals($null, $x)) { return 'NotUnderstood: ' + $wrong }
        [string] $letters = $line.Substring(0, $line.IndexOf([char]124)).Trim()
        [string] $gives = [StudentLearner]::Sounding($line)
        [int] $covered = 0
        [int] $right = 0
        [System.Text.StringBuilder] $against = [System.Text.StringBuilder]::new()
        [int] $shown = 0
        for ([int] $i = 0; $i -lt $this.Words.Length; $i++) {
            if ($this.Part[$i] -eq 2) { continue }
            [string] $w = $this.Words[$i]
            for ([int] $at = 0; $at -le $w.Length - $letters.Length; $at++) {
                if ($w[$at] -cne $letters[0] -or !$this.Holds($x, $w, $at, $this.Said, $this.Start[$i])) { continue }
                $covered++
                [string] $real = ''
                [string] $now = ''
                for ([int] $j = $at; $j -lt $at + $letters.Length; $j++) {
                    $real = $real + $this.Sounds[$this.Said[$this.Start[$i] + $j]]
                    $now = $now + $this.Sounds[$this.Decide($w, $j, $this.Said, $this.Start[$i]).Gives]
                }
                $real = $real.Replace('ˈ', '').Replace('ˌ', '')
                $now = $now.Replace('ˈ', '').Replace('ˌ', '')
                if ($real -ceq $gives) { $right++; if ($now -cne $real) { $x.Mends += 1; if ($x.Mends -eq 1) { $x.Witness = $w } } }
                else {
                    if ($now -ceq $real) { $x.Breaks += 1 }
                    if ($shown -lt 6) { [object] $ignored = $against.Append(' ').Append($w); $shown++ }
                }
            }
        }
        [string] $count = $right.ToString() + ' of ' + $covered.ToString() + ', mends ' + $x.Mends.ToString() + ', breaks ' + $x.Breaks.ToString()
        if ($against.Length -gt 0) { $count = $count + ', against it:' + $against.ToString() }
        if ($covered -eq 0) { return 'InsufficientEvidence: no word at hand is covered' }
        if ($x.Mends -eq 0 -and $x.Breaks -eq 0) { return 'AlreadyKnown: ' + $count }
        if (![StudentLearner]::Established($x.Mends, $x.Breaks)) { if ($x.Mends -gt $x.Breaks) { return 'InsufficientEvidence: ' + $count }; return 'Contradicted: ' + $count }
        $this.Place($line, $x)
        return 'Admitted: ' + $count
    }

    # Why a word is read as it is: for each letter the rules from the widest to the one that decided.
    [string[]] Why([string] $w) {
        [System.Collections.Generic.List[string]] $o = [System.Collections.Generic.List[string]]::new()
        [int[]] $heard = [int[]]::new($w.Length)
        for ([int] $at = $w.Length - 1; $at -ge 0; $at--) {
            [StudentRule] $rule = $this.Decide($w, $at, $heard, 0)
            if ([object]::ReferenceEquals($null, $rule)) { continue }
            $heard[$at] = $rule.Gives
            [string] $t = ''
            [StudentRule] $r = $rule
            while (![object]::ReferenceEquals($null, $r)) {
                [string] $step = 'usually ' + [StudentLearner]::Named($this.Sounds[$r.Gives])
                if ($r.Kind -ge 0) { $step = 'but ' + $this.Fact($r.Kind, $r.Value) + ' gives ' + [StudentLearner]::Named($this.Sounds[$r.Gives]) + ' (' + ($r.Mends + $r.TestedMends).ToString() + ' for, ' + ($r.Breaks + $r.TestedBreaks).ToString() + ' against, as in ' + $r.Witness + ')' }
                if ($t.Length -gt 0) { $t = $step + '; ' + $t } else { $t = $step }
                $r = $r.Of
            }
            $o.Insert(0, $w.Substring($at, 1) + ': ' + $t)
        }
        return $o.ToArray()
    }

    # A word from the end to the start, so an ending settles the stress before the letters that depend on it are read.
    # One vowel carries the main stress. A second one takes the lighter mark, and when there is none the strongest vowel gets it.
    [string] Read([string] $w) {
        [int[]] $heard = [int[]]::new($w.Length)
        [string] $s = ''
        [bool] $main = $false
        for ([int] $at = $w.Length - 1; $at -ge 0; $at--) {
            [StudentRule] $rule = $this.Decide($w, $at, $heard, 0)
            if ([object]::ReferenceEquals($null, $rule)) { continue }
            [int] $g = $rule.Gives
            [string] $sound = $this.Sounds[$g]
            if ($sound.IndexOf([char]712) -ge 0) {
                if ($main) { $sound = $sound.Replace('ˈ', 'ˌ'); [int] $lighter = 0; if ($this.SoundOf.TryGetValue($sound, [ref] $lighter)) { $g = $lighter } }
                $main = $true
            }
            $heard[$at] = $g
            $s = $sound + $s
        }
        if (!$main) {
            [int] $light = $s.IndexOf([char]716)
            if ($light -ge 0) { return $s.Substring(0, $light) + 'ˈ' + $s.Substring($light + 1) }
            [int] $first = -1
            for ([int] $i = 0; $i -lt $s.Length; $i++) {
                if (![StudentLearner]::IsVowel($s[$i])) { continue }
                if ($first -lt 0) { $first = $i }
                if ('əɪᵻ'.IndexOf($s[$i]) -lt 0) { $first = $i; break }
            }
            if ($first -ge 0) { return $s.Substring(0, $first) + 'ˈ' + $s.Substring($first) }
        }
        return $s
    }
    [string[]] ReadAll([string[]] $w) { [string[]] $o = [string[]]::new($w.Length); for ([int] $i = 0; $i -lt $w.Length; $i++) { $o[$i] = $this.Read($w[$i]) }; return $o }
}

# A number that counts the word after it leaves the main stress to that word: five o'clock, twenty minutes, one day. A number that
# stands alone, ends a phrase, or names the word before it keeps its own: chapter five, at five, five of them.
function Open-StudentPhrases($Frontend, [type] $Lexicon) {
    $inner = $Frontend.Pronounce; $count = [Collections.Generic.HashSet[string]]::new([string[]]('one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen twenty thirty forty fifty sixty seventy eighty ninety hundred thousand million billion half'.Split(' ')), [StringComparer]::Ordinal)
    $titles = [Collections.Generic.HashSet[string]]::new([string[]]('Mr Mrs Ms Dr Prof Rev Hon Capt Cmdr Cdr Lt Col Gen Maj Sgt Cpl Adm Ens St Gov Sen Rep Messrs Mme Mlle vs'.Split(' ')), [StringComparer]::Ordinal)
    # Words that are never the thing counted. After them a number stands for a thing itself: the one who, one about, two when.
    $aside = [Collections.Generic.HashSet[string]]::new([string[]]('who whom whose which that when where why how what if as than then and or but nor so of to in on at by for from with about into onto over under up down out off is are was were be been am do does did has have had will would can could may might must shall should not no left more less apart i you he she it we they me him her us them this these those there here'.Split(' ')), [StringComparer]::Ordinal)
    $pronounce = {
        param([string] $Sentence)
        $result = $inner.Invoke($Sentence); if (!$result.Complete -or !$result.KokoroPhones) { return $result }
        $tokens = @($result.Tokens.Where({ $_.Word -and $_.Pron -and $null -ne $_.EmissionStart })); $edits = [Collections.Generic.List[object]]::new()
        # The point after Mr or inside p.m. ends no sentence, so it is not a rest.
        $all = @($result.Tokens); $points = [Collections.Generic.List[object]]::new(); $text = [string]$result.KokoroPhones
        for ($i = 1; $i -lt $all.Count - 1; $i++) {
            $t = $all[$i]; if ([string]$t.Word -cne '.' -or [string]$t.Pron -cne '.' -or $null -eq $t.EmissionStart -or $t.EmissionStart -lt 1) { continue }
            $w = [string]$all[$i - 1].Word; $next = [string]$all[$i + 1].Word; if (!$next -or ![char]::IsLetterOrDigit($next[0]) -or $all[$i - 1].SourceEnd -ne $t.SourceStart) { continue }
            $letter = $w -cmatch '^[A-Za-z]$' -and (($w -cmatch '^[A-HJ-Z]$' -and [char]::IsUpper($next[0]) -and $next.Length -gt 1 -and !$aside.Contains($next.ToLowerInvariant())) -or $all[$i + 1].SourceStart -eq $t.SourceEnd -or [char]::IsLower($next[0]))
            if (($titles.Contains($w) -or $letter) -and $text[$t.EmissionStart] -ceq [char]'.' -and $text[$t.EmissionStart - 1] -ceq [char]' ') { $points.Add(@(([int]$t.EmissionStart - 1), 2, '')); $t.PronunciationSource = 'Phrase abbreviation' }
        }
        if ($points.Count) { Edit-StudentPhones $result $points }
        $number = { param($t) $w = ([string]$t.Word).ToLowerInvariant(); $w -cmatch '^[1-9][0-9,]*$' -or $count.Contains($w) }
        $beside = { param($a, $b) $gap = $Sentence.Substring($a.SourceEnd, [Math]::Max(0, $b.SourceStart - $a.SourceEnd)); $gap -ceq ' ' -or $gap -ceq '-' }
        for ($i = 0; $i -lt $tokens.Count; $i++) {
            if (!(& $number $tokens[$i])) { continue }; $j = $i
            while ($j + 1 -lt $tokens.Count -and (& $number $tokens[$j + 1]) -and (& $beside $tokens[$j] $tokens[$j + 1])) { $j++ }
            if ($j + 1 -lt $tokens.Count -and (& $beside $tokens[$j] $tokens[$j + 1]) -and ([string]$tokens[$j + 1].Pron).IndexOf([char]0x2C8) -ge 0) {
                # Noun is the lexicon's first capability. A word it does not list, such as o'clock, is taken for one.
                $counted = ([string]$tokens[$j + 1].Word).ToLowerInvariant().Replace([char]0x2019, [char]39); $id = $Lexicon::Find($counted)
                if ($counted.Length -gt 1 -and !$aside.Contains($counted) -and ($counted -ceq "o'clock" -or $counted.IndexOf([char]39) -lt 0 -or $counted.EndsWith("'s") -and !$aside.Contains($counted.Substring(0, $counted.Length - 2))) -and ($id -lt 0 -or $counted -ceq "o'clock" -or ($Lexicon::Capabilities($id) -band 5))) {
                    for ($k = $i; $k -le $j; $k++) {
                        $was = [string]$tokens[$k].Pron; $now = $was.Replace('ˈ', 'ˌ')
                        if ($now -cne $was -and ([string]$result.KokoroPhones).Substring($tokens[$k].EmissionStart, $was.Length) -ceq $was) { $edits.Add(@([int]$tokens[$k].EmissionStart, $was.Length, $now)); $tokens[$k].Resolve($now); $tokens[$k].PronunciationSource = "Phrase counts $($tokens[$j + 1].Word)" }
                    }
                }
            }
            $i = $j
        }
        # "That" is weak when it leads into something (I know that he left) and has its weight when it is the thing itself: with nothing
        # after it, or only the particle of its verb (sort that out). In LibriTTS-R readers stress it 42 % of the time before a mark, 4 % before a subject.
        for ($i = 0; $i -lt $tokens.Count; $i++) {
            $t = $tokens[$i]; if ([string]$t.Word -cne 'that' -or [string]$t.Pron -cne 'ðæt') { continue }
            $j = $i + 1; if ($j -lt $tokens.Count -and (& $beside $t $tokens[$j]) -and ([string]$tokens[$j].Word) -cin 'out', 'up', 'down', 'off', 'away', 'back', 'over', 'aside', 'together') { $j++ }
            if ($j -lt $tokens.Count -and (& $beside $tokens[$j - 1] $tokens[$j])) { continue }
            if (([string]$result.KokoroPhones).Substring($t.EmissionStart, 3) -ceq 'ðæt') { $edits.Add(@([int]$t.EmissionStart, 3, 'ðˈæt')); $t.Resolve('ðˈæt'); $t.PronunciationSource = 'Phrase that stands for a thing' }
        }
        if ($edits.Count) { Edit-StudentPhones $result $edits }
        $result
    }.GetNewClosure()
    $edit = (Get-Item function:Edit-StudentPhones).ScriptBlock; & $pronounce.Module { param($Edit) $script:ErrorActionPreference = 'Stop'; Set-Item function:script:Edit-StudentPhones $Edit } $edit
    $copy = $Frontend.PSObject.Copy(); $copy.Pronounce = [Func[string, object]]$pronounce; $copy
}

# What stands around a word, and what that makes of it. The same word is said another way when it ends a phrase, reports who spoke,
# or was said a moment ago. A word carries any number of these, one bit each, so a text is a column of numbers that can be counted,
# compared and turned. How each is said is not here: it was learned, and is in student/ContextTypes.md with its evidence.
[Flags()] enum StudentContext {
    None = 0
    Opens = 1             # first word of a sentence
    Resumes = 2           # first word after a mark inside one
    BeforeComma = 4
    BeforeBreak = 8       # a dash, colon or semicolon follows
    BeforeStop = 16
    BeforeCry = 32
    BeforeAsk = 64
    LeadsOut = 128        # ends a quotation that runs on into who said it
    Reports = 256         # said, asked: the word that says someone spoke
    Speaker = 512         # the rest of that phrase: Lt. Paris, he, softly
    Small = 1024          # a word readers pass over when another follows: the, of, can
    Given = 2048          # said already a moment ago
    Alone = 4096          # the only word of its sentence
    Quoted = 8192
    Raised = 16384        # written to stand out: GET OUT
    BeforeLast = 32768    # one word before a mark
}
class StudentContexts {
    [System.Collections.Generic.HashSet[string]] $Small
    [System.Collections.Generic.HashSet[string]] $Verbs
    StudentContexts([string[]] $small, [string[]] $verbs) {
        $this.Small = [System.Collections.Generic.HashSet[string]]::new($small, [System.StringComparer]::Ordinal)
        $this.Verbs = [System.Collections.Generic.HashSet[string]]::new($verbs, [System.StringComparer]::Ordinal)
    }
    static [string] Plain([string] $word) {
        [string] $w = $word.Replace([char]0x2019, [char]39).ToLowerInvariant()
        if ($w.Length -gt 3 -and $w.EndsWith("'s", [System.StringComparison]::Ordinal)) { $w = $w.Substring(0, $w.Length - 2) }
        elseif ($w.Length -gt 3 -and $w.EndsWith('s', [System.StringComparison]::Ordinal) -and !$w.EndsWith('ss', [System.StringComparison]::Ordinal)) { $w = $w.Substring(0, $w.Length - 1) }
        return $w
    }
    # Gaps[i] is what is written between word i - 1 and word i, with the marks before the first and after the last. A word is final once
    # the marks after the next one, or the end of the phrase that may name a speaker, have been read: six words at most.
    [int[]] Find([string[]] $words, [string[]] $gaps) {
        [int] $count = $words.Length
        [int[]] $found = [int[]]::new($count)
        [bool] $inside = $false
        [bool] $closed = $false
        [System.Collections.Generic.Dictionary[string, int]] $said = [System.Collections.Generic.Dictionary[string, int]]::new([System.StringComparer]::Ordinal)
        for ([int] $i = 0; $i -le $count; $i++) {
            [string] $gap = $gaps[$i]
            [bool] $was = $inside
            [int] $mark = 0
            for ([int] $c = 0; $c -lt $gap.Length; $c++) {
                [int] $x = [int]$gap[$c]
                if ($x -eq 0x201C -or ($x -eq 34 -and !$inside)) { $inside = $true }
                elseif ($x -eq 0x201D -or $x -eq 34) { $inside = $false }
                elseif ($x -eq 44) { if ($mark -eq 0) { $mark = 4 } }
                elseif ($x -eq 58 -or $x -eq 59 -or $x -eq 0x2014 -or ($x -eq 45 -and $gap.Length -gt 1)) { if ($mark -lt 8) { $mark = 8 } }
                elseif ($x -eq 46 -or $x -eq 0x2026) { if ($mark -lt 16) { $mark = 16 } }
                elseif ($x -eq 33) { if ($mark -lt 32) { $mark = 32 } }
                elseif ($x -eq 63) { $mark = 64 }
            }
            if ($i -eq $count -and $mark -lt 16) { $mark = 16 }
            [bool] $tag = $false
            # A quotation that closes on anything but a full stop may run on into who said it.
            if ($i -gt 0 -and $i -lt $count -and $was -and $gap.IndexOfAny([char[]]@([char]34, [char]0x201D)) -ge 0 -and ($mark -eq 4 -or $mark -eq 32 -or $mark -eq 64)) {
                [int] $end = $i
                while ($end + 1 -lt $count -and $gaps[$end + 1].Trim().Length -eq 0) { $end++ }
                [int] $verb = -1
                for ([int] $k = $i; $k -le $end -and $k -lt $i + 6; $k++) { if ($this.Verbs.Contains($words[$k].ToLowerInvariant())) { $verb = $k; break } }
                [bool] $low = [char]::IsLower($words[$i][0])
                if ($verb -ge 0 -and ($mark -eq 4 -or $low -or ($verb -gt $i -and $verb -eq $end))) {
                    $tag = $true
                    $found[$i - 1] = $found[$i - 1] -bor 128
                    $found[$verb] = $found[$verb] -bor 256
                    for ([int] $k = $i; $k -le $end -and $k -le $verb + 4; $k++) { if ($k -ne $verb) { $found[$k] = $found[$k] -bor 512 } }
                }
            }
            if ($i -gt 0 -and $mark -gt 0) {
                $found[$i - 1] = $found[$i - 1] -bor $mark
                if ($i -gt 1 -and ($found[$i - 1] -band 3) -eq 0) { $found[$i - 2] = $found[$i - 2] -bor 32768 }
                if ($mark -ge 16 -and ($found[$i - 1] -band 1) -ne 0) { $found[$i - 1] = $found[$i - 1] -bor 4096 }
            }
            if ($i -eq $count) { break }
            if ($i -eq 0 -or ($mark -ge 16 -and !$tag)) { $found[$i] = $found[$i] -bor 1 }
            elseif ($mark -gt 0 -or $was -ne $inside) { $found[$i] = $found[$i] -bor 2 }
            if ($inside) { $found[$i] = $found[$i] -bor 8192 }
            [string] $word = $words[$i]
            [string] $lower = $word.Replace([char]0x2019, [char]39).ToLowerInvariant()
            if ($this.Small.Contains($lower)) { $found[$i] = $found[$i] -bor 1024 }
            else {
                [string] $plain = [StudentContexts]::Plain($word)
                [int] $last = 0
                if ($said.TryGetValue($plain, [ref]$last) -and $i - $last -le 40) { $found[$i] = $found[$i] -bor 2048 }
                $said[$plain] = $i
            }
            if ($word.Length -gt 1 -and [string]::Equals($word, $word.ToUpperInvariant(), [System.StringComparison]::Ordinal) -and ![string]::Equals($word, $lower, [System.StringComparison]::Ordinal)) { $found[$i] = $found[$i] -bor 16384 }
        }
        return $found
    }
}

# The words that need a list: small ones and those that name a speaker. Each line is a kind and its words.
function Open-StudentContexts([string] $Text) {
    $lists = @{}; foreach ($line in $Text.Split("`n")) { $line = $line.Trim(); if ($line -and !$line.StartsWith('#')) { $at = $line.IndexOf(':'); $lists[$line.Substring(0, $at)] = $line.Substring($at + 1).Trim().Split(' ') } }
    [StudentContexts]::new($lists.Small, $lists.Reports)
}
# The contexts of what the front end read: its words as they were written, where each one's sounds are, and its types.
function Find-StudentContexts([StudentContexts] $Contexts, $Read) {
    $spoken = Get-StudentWords $Read
    [pscustomobject]@{ Words = $spoken.Words; From = $spoken.From; To = $spoken.To; Types = $Contexts.Find($spoken.Words, $spoken.Gaps) }
}
function Get-StudentWords($Read) {
    $phones = [string]$Read.KokoroPhones; $text = [string]$Read.Written; $words = [Collections.Generic.List[string]]::new(); $gaps = [Collections.Generic.List[string]]::new(); $from = [Collections.Generic.List[int]]::new(); $to = [Collections.Generic.List[int]]::new(); $at = 0
    foreach ($t in $Read.Tokens) {
        if (!$t.Pron -or [string]$t.Word -cnotmatch '[\p{L}\p{N}]') { continue }
        $a = [Math]::Max($at, $t.EmissionStart); $gaps.Add($phones.Substring($at, $a - $at)); $at = [Math]::Max($a, $t.EmissionEnd); $from.Add($a); $to.Add($at - 1)
        $words.Add($t.SourceStart -ge 0 -and $t.SourceEnd -gt $t.SourceStart -and $t.SourceEnd -le $text.Length ? $text.Substring($t.SourceStart, $t.SourceEnd - $t.SourceStart) : [string]$t.Word)
    }
    $gaps.Add($phones.Substring([Math]::Min($at, $phones.Length)))
    [pscustomobject]@{ Words = $words.ToArray(); Gaps = $gaps.ToArray(); From = $from.ToArray(); To = $to.ToArray() }
}

# A comma is a hint about the phrasing and not an order to stop. What a reader does at one depends on how much is said on each side
# of it, how far into the sentence it stands, and what the words after it do. The rules are lines of student/comma-rules.txt, learned
# from real readers, and the first that fits decides, so there is always a choice. What a word means can be asked about later:
# another fact is another word in a rule and another line in Facts.
class StudentCommaRule {
    [string] $Id
    [string] $When
    [int[]] $Least        # before, after, so far
    [int[]] $Most
    [string] $Next        # joins: and, or, but and their kind; or empty
    [bool] $Not
    [bool] $How
    [bool] $Tail          # a short addition that ends the sentence and says where, when or how much; not an aside
    [int] $Rest           # ms
    [bool] $Join          # not even a lean: the words on both sides are one phrase
    [int[]] $Shares       # of readers, in %: skip it, touch it, breathe
    [int] $Seen
}
# What was decided at one comma, kept as it was decided. Rules is the digest of the rules in force, so that a later change of them does
# not change what this says.
class StudentCommaChoice {
    [int] $Word           # it follows this word
    [int] $At             # its place in the phones, before any were taken out
    [string] $Choice      # Ignore, Lean, Touch or Breathe
    [string] $Second
    [int] $Margin         # % of readers between the two; below 0 when more of them did the second
    [int] $Rest
    [string] $Rule
    [string] $Rules
    [int] $Hold           # the word before, in % of its length at a comma; 0 as the choice has it
    [string] ToString() { return "$($this.Choice) after word $($this.Word): $($this.Rule), over $($this.Second) by $($this.Margin)%" }
}
class StudentCommas {
    [StudentCommaRule[]] $Rules
    [string] $Digest
    [StudentContexts] $Words
    static [System.Collections.Generic.HashSet[string]] Set([string] $words) { return [System.Collections.Generic.HashSet[string]]::new([string[]]$words.Split(' '), [System.StringComparer]::Ordinal) }
    [System.Collections.Generic.HashSet[string]] $Joins = [StudentCommas]::Set('and or nor but yet so')
    [System.Collections.Generic.HashSet[string]] $Persons = [StudentCommas]::Set('he she i they we you it')
    [System.Collections.Generic.HashSet[string]] $Degrees = [StudentCommas]::Set('more most very rather quite so too somewhat almost half')
    StudentCommas([string] $text, [string] $digest, [StudentContexts] $words) {
        $this.Digest = $digest; $this.Words = $words; $found = [System.Collections.Generic.List[StudentCommaRule]]::new()
        foreach ($line in $text.Split([char]10)) {
            $part = $line.Trim().Split(' | '); if ($part.Length -lt 7 -or $line.StartsWith('#')) { continue }
            $rule = [StudentCommaRule]::new(); $rule.Id = $part[0]; $rule.When = $part[1]; $rule.Join = $part[2] -ceq 'join'; $rule.Rest = $rule.Join ? 0 : [int]$part[2]; $rule.Shares = [int[]]$part[3].Split(' '); $rule.Seen = [int]$part[4]; $rule.Least = [int[]]::new(3); $rule.Most = [int[]](99, 99, 99)
            foreach ($fact in $part[1].Split('; ')) {
                if ($fact -ceq 'how') { $rule.How = $true; continue }; if ($fact -ceq 'tail') { $rule.Tail = $true; continue }
                if ($fact.StartsWith('next ')) { $rule.Not = $fact.StartsWith('next not '); $rule.Next = $fact.Substring($rule.Not ? 9 : 5); if ($rule.Next -cne 'and/or/but') { throw "FAIL_COMMA_RULE $line" }; continue }
                $cut = $fact.LastIndexOf(' '); $which = [Array]::IndexOf([string[]]('before', 'after', 'so far'), $fact.Substring(0, $cut)); if ($which -lt 0) { throw "FAIL_COMMA_RULE $line" }; $ends = $fact.Substring($cut + 1).Split('-'); $rule.Least[$which] = [int]$ends[0]; $rule.Most[$which] = [int]$ends[1]
            }
            $found.Add($rule)
        }
        $this.Rules = $found.ToArray()
    }
    static [string[]] $Tails = 'where when one two three four five six seven eight nine ten eleven twelve fifteen twenty thirty forty fifty hundred'.Split(' ')
    static [bool] Marked([string] $gap) { return $gap.IndexOfAny([char[]]',.;:!?') -ge 0 -or $gap.IndexOf([char]0x2014) -ge 0 -or $gap.IndexOf([char]0x2026) -ge 0 }
    # Whether the words from here up to the next mark say how something was said: irritably; more composedly.
    [bool] SaysHow([string[]] $words, [int] $from, [int] $comma, [int] $to) {
        if ($comma - $from -gt 5) { return $false }; $said = $false; $opens = $false
        for ($k = $from; $k -lt $comma; $k++) { $w = $words[$k].ToLowerInvariant(); $verb = $this.Words.Verbs.Contains($w); if ($verb) { $said = $true }; if ($k -lt $from + 2 -and ($verb -or $this.Persons.Contains($w))) { $opens = $true } }
        if (!$said -or !$opens) { return $false }
        $first = $words[$comma].ToLowerInvariant(); if ($first.Length -gt 4 -and $first.EndsWith('ly')) { return $true }
        return $this.Degrees.Contains($first) -and $comma + 1 -lt $to -and $words[$comma + 1].Length -gt 4 -and $words[$comma + 1].ToLowerInvariant().EndsWith('ly')
    }
    # Gaps[i] is what stands between word i - 1 and word i. Only a comma alone is asked about: one beside a quotation mark is not.
    [StudentCommaChoice[]] Decide([string[]] $words, [string[]] $gaps) {
        $made = [System.Collections.Generic.List[StudentCommaChoice]]::new(); $phrase = 0; $sentence = 0
        for ($i = 1; $i -lt $words.Length; $i++) {
            if (![StudentCommas]::Marked($gaps[$i])) { continue }
            if ($gaps[$i].Trim() -ceq ',') {
                $to = $i + 1; while ($to -lt $words.Length -and ![StudentCommas]::Marked($gaps[$to])) { $to++ }
                $facts = [int[]](($i - $phrase), ($to - $i), ($i - $sentence)); $links = $this.Joins.Contains($words[$i].ToLowerInvariant()); $how = $this.SaysHow($words, $phrase, $i, $to); $tail = ($to -eq $words.Length -or $gaps[$to].IndexOfAny([char[]]'.?!') -ge 0) -and [Array]::IndexOf([StudentCommas]::Tails, $words[$i].ToLowerInvariant()) -ge 0
                foreach ($rule in $this.Rules) {
                    $fits = (!$rule.How -or $how) -and (!$rule.Tail -or $tail) -and (!$rule.Next -or $links -ne $rule.Not)
                    for ($f = 0; $f -lt 3 -and $fits; $f++) { $fits = $facts[$f] -ge $rule.Least[$f] -and $facts[$f] -le $rule.Most[$f] }
                    if (!$fits) { continue }
                    $c = [StudentCommaChoice]::new(); $c.Word = $i - 1; $c.Rest = $rule.Rest; $c.Rule = $rule.Id; $c.Rules = $this.Digest; $names = [string[]](($rule.Join ? 'Ignore' : 'Lean'), 'Touch', 'Breathe'); $took = $rule.Rest -le 40 ? 0 : $rule.Rest -lt 150 ? 1 : 2
                    $c.Choice = $names[$took]; $other = -1; for ($n = 0; $n -lt 3; $n++) { if ($n -ne $took -and ($other -lt 0 -or $rule.Shares[$n] -gt $rule.Shares[$other])) { $other = $n } }
                    $c.Second = $names[$other]; $c.Margin = $rule.Shares[$took] - $rule.Shares[$other]; $made.Add($c); break
                }
            }
            $phrase = $i; if ($gaps[$i].IndexOfAny([char[]]'.!?') -ge 0) { $sentence = $i }
        }
        return $made.ToArray()
    }
}
# WHO IT IS NOW
# "So you've talked to her about me." "But you haven't talked about her to me." The place after to had her in it, and now it has me: a
# person who takes another's place a moment later is what is new in the line, and is leaned on. In LibriTTS-R readers do it by 1.00 at
# the end of a sentence where the same verb came before (67 cases, 62 readers), against 0.43 for any him, her or me there (9,576).
class StudentTurn {
    [int] $At
    [string] $Slot            # the word that governs it: to, about, saw
    [string] $Verb
    [string] $Who
    [string] ToString() { return "$($this.Verb) $($this.Slot) $($this.Who)" }
}
# A verb, who does it and to whom, as last said.
class StudentFrame {
    [int] $At
    [string] $Verb
    [string] $Who
    [string] $Whom
    [string] $Before          # who did it the time before
}
class StudentTurns {
    static [string[]] $Joining = 'or but so when about after again against although around because before behind beside between during into like near over since than then though through too toward towards under until upon while without'.Split(' ')
    static [string[]] $People = @('me', 'him', 'her', 'you', 'us', 'them')
    [System.Collections.Generic.HashSet[string]] $Small
    [System.Collections.Generic.List[StudentTurn]] $Said = [System.Collections.Generic.List[StudentTurn]]::new()
    [int] $Count
    # Forms of one verb: gave and given are give.
    static [string[]] $Forms = 'be is am are was were been being|give gives gave given|say says said|tell tells told|go goes went gone|take takes took taken|see sees saw seen|know knows knew known|think thinks thought|come comes came|make makes made|get gets got gotten|find finds found|leave leaves left|bring brings brought|buy buys bought|write writes wrote written|speak speaks spoke spoken|hear hears heard|hold holds held|keep keeps kept|lose loses lost|meet meets met|pay pays paid|send sends sent|sell sells sold|show shows showed shown|teach teaches taught|win wins won|break breaks broke broken|choose chooses chose chosen|drive drives drove driven|eat eats ate eaten|fall falls fell fallen|feel feels felt|fight fights fought|forget forgets forgot forgotten|forgive forgives forgave forgiven|grow grows grew grown|hide hides hid hidden|lead leads led|lend lends lent|mean means meant|ride rides rode ridden|run runs ran|sing sings sang sung|sit sits sat|sleep sleeps slept|spend spends spent|stand stands stood|steal steals stole stolen|strike strikes struck|swear swears swore sworn|throw throws threw thrown|understand understands understood|wear wears wore worn|catch catches caught|draw draws drew drawn|build builds built|begin begins began begun|drink drinks drank drunk'.Split('|')
    static [string[]] $Doers = 'i me|he him|she her|we us|they them|you you'.Split('|')
    static [string[]] $Helping = "is was were are be been being am had has have having do does did will would shall should can could may might must not never always just really don't didn't won't can't couldn't wouldn't haven't hadn't doesn't isn't wasn't".Split(' ')
    [System.Collections.Generic.Dictionary[string, string]] $Base = [System.Collections.Generic.Dictionary[string, string]]::new([System.StringComparer]::Ordinal)
    [System.Collections.Generic.Dictionary[string, string]] $Person = [System.Collections.Generic.Dictionary[string, string]]::new([System.StringComparer]::Ordinal)
    [System.Collections.Generic.Dictionary[string, int]] $Heard = [System.Collections.Generic.Dictionary[string, int]]::new([System.StringComparer]::Ordinal)
    [System.Collections.Generic.List[StudentFrame]] $Frames = [System.Collections.Generic.List[StudentFrame]]::new()
    [System.Collections.Generic.List[StudentTurn]] $Things = [System.Collections.Generic.List[StudentTurn]]::new()
    [int] $Place
    [System.Func[string, int]] $Kind    # what a word can be: 1 a thing, 2 a doing. Without it only persons are seen.
    [object] $Reading                   # draws which of the fair choices is taken. Without it the most usual one.
    StudentTurns([StudentContexts] $words) {
        $this.Small = $words.Small; foreach ($line in [StudentTurns]::Forms) { $all = $line.Split(' '); foreach ($w in $all) { $this.Base[$w] = $all[0] } }
        foreach ($line in [StudentTurns]::Doers) { $two = $line.Split(' '); $this.Person[$two[0]] = $two[0]; $this.Person[$two[1]] = $two[0] }
    }
    [string] Root([string] $w) { [string] $root = $null; if ($this.Base.TryGetValue($w, [ref]$root)) { return $root }; return [StudentTurns]::Stem($w) }
    [bool] CanBe([string] $w) { if ($this.Small.Contains($w) -or $this.Person.ContainsKey($w) -or $w.Length -lt 2) { return $false }; $can = $this.Kind.Invoke($w); return ($can -band 1) -ne 0 -or $can -eq 0 }
    # What else is leaned on: a name, a thing, a number or a day that is new where the same verb just had another, and two persons who
    # changed places. By word: how far over the sentence the pitch goes, or 0. Why says what it was.
    [double[]] Contrast([string[]] $words, [string[]] $gaps, [string[]] $why) {
        $over = [double[]]::new($words.Length); if (!$this.Kind) { return $over }
        $first = 0; $plain = [string[]]::new($words.Length); for ($i = 0; $i -lt $words.Length; $i++) { $plain[$i] = $words[$i].Replace([char]0x2019, [char]39).ToLowerInvariant() }
        for ($i = 0; $i -lt $words.Length; $i++) {
            $now = $this.Place + $i; if ($gaps[$i].IndexOfAny([char[]]'.?!') -ge 0) { $first = $i }; $w = $plain[$i]
            # Who does it to whom.
            $doer = $w.Contains([char]39) ? $w.Substring(0, $w.IndexOf([char]39)) : $w; $who = [StudentTurns]::People -ccontains $doer -and $doer -cne 'you' ? '' : $this.Person.ContainsKey($doer) ? $this.Person[$doer] : [char]::IsUpper($words[$i][0]) -and $i -gt $first -and $this.CanBe($w) ? $w : ''
            if ($who) {
                $j = $i + 1; while ($j -lt $words.Length -and $j -lt $i + 4 -and !$gaps[$j].Trim() -and [Array]::IndexOf([StudentTurns]::Helping, $plain[$j]) -ge 0) { $j++ }
                if ($j -lt $words.Length -and !$gaps[$j].Trim() -and !$this.Small.Contains($plain[$j]) -and $plain[$j].Length -gt 2 -and (($this.Kind.Invoke($plain[$j]) -bor $this.Kind.Invoke($this.Root($plain[$j]))) -band 2 -or $this.Base.ContainsKey($plain[$j]))) {
                    $frame = [StudentFrame]::new(); $frame.At = $now; $frame.Verb = $this.Root($plain[$j]); $frame.Who = $who; $to = $j + 1
                    if ($to -lt $words.Length -and !$gaps[$to].Trim()) { if ([StudentTurns]::People -ccontains $plain[$to] -and ($plain[$to] -cne 'her' -or $to + 1 -eq $words.Length -or $gaps[$to + 1].Trim() -or $this.Small.Contains($plain[$to + 1]))) { $frame.Whom = $this.Person[$plain[$to]] } elseif ([char]::IsUpper($words[$to][0]) -and $this.CanBe($plain[$to])) { $frame.Whom = $plain[$to] } }
                    [StudentFrame] $last = $null; foreach ($old in $this.Frames) { if ($now - $old.At -le 30 -and $old.Verb -ceq $frame.Verb) { $last = $old } }
                    if ($last) {
                        $frame.Before = $last.Who
                        if ($frame.Whom -and $last.Who -ceq $frame.Whom -and $last.Whom -ceq $frame.Who) {
                            # Readers who lean: on who 20, on whom 18, on both 14.
                            $draw = $this.Reading ? $this.Reading.Draw($i, 11) : 0.0; if ($draw -lt 0.38 -or $draw -ge 0.73) { $over[$i] = 1.3; $why[$i] = "changed places with $($frame.Whom)" }; if ($draw -ge 0.38) { $over[$to] = 1.3; $why[$to] = "changed places with $($frame.Who)" }
                        }
                    }
                    $this.Frames.Add($frame); if ($this.Frames.Count -gt 40) { $this.Frames.RemoveAt(0) }
                }
            }
            # A question after its condition: if it is late, HOW do I get home?
            if ($i -gt $first + 2 -and $gaps[$i].Trim() -and $plain[$first] -cin 'if', 'when', 'unless', 'since' -and $i + 1 -lt $words.Length -and $plain[$i] -cin 'how', 'what', 'why', 'where', 'who' -and [Array]::IndexOf([StudentTurns]::Helping, $plain[$i + 1]) -ge 0) {
                $z = $i + 1; while ($z -lt $words.Length -and $gaps[$z].IndexOfAny([char[]]'.?!') -lt 0) { $z++ }; if ($gaps[$z].Contains('?')) { $over[$i] = 1.3; $why[$i] = 'asked under a condition' }
            }
            # What it is done to, at the end of a phrase.
            if (($i + 1 -eq $words.Length -or $gaps[$i + 1].Trim()) -and $i -gt $first -and $this.CanBe($w)) {
                $j = $i - 1; $which = [StudentBreaths]::Which; $stop = { param($x) [Array]::IndexOf($which, $x) -ge 0 -or $this.Small.Contains($x) -or [Array]::IndexOf([StudentTurns]::Joining, $x) -ge 0 -or $this.Base.ContainsKey($x) -or $this.Kind.Invoke($x) -eq 2 }
                while ($j -ge $first -and $j -gt $i - 4 -and !$gaps[$j + 1].Trim() -and !(& $stop $plain[$j])) { $j-- }
                if ($j -ge $first -and !$gaps[$j + 1].Trim() -and [Array]::IndexOf([StudentBreaths]::Which, $plain[$j]) -ge 0) { $j-- }
                if ($j -ge $first -and $j -gt $i - 5 -and !$gaps[$j + 1].Trim() -and $plain[$j] -cnotin 'and', 'or', 'but') {
                    $new = [StudentTurn]::new(); $new.At = $now; $new.Who = $w; $new.Slot = $this.Root($plain[$j]); $new.Verb = $new.Slot
                    if ($this.Small.Contains($plain[$j])) { $new.Verb = ''; for ($k = $j - 1; $k -ge $first; $k--) { if ($plain[$k].Length -gt 3 -and !$this.Small.Contains($plain[$k]) -and [Array]::IndexOf([StudentTurns]::Joining, $plain[$k]) -lt 0) { $new.Verb = $this.Root($plain[$k]); break } } }
                    [StudentTurn] $was = $null; foreach ($old in $this.Things) { if ($now - $old.At -le 30 -and $old.Slot -ceq $new.Slot) { $was = $old } }
                    $lately = $this.Heard.ContainsKey($w) -and $now - $this.Heard[$w] -le 30
                    if ($was -and $was.Who -cne $w -and $new.Verb -and $was.Verb -ceq $new.Verb -and !$lately) {
                        # When who does it changed too, readers who lean do so on the last word 47, on who 7, on both 8.
                        $doing = $this.Frames.Count ? $this.Frames[$this.Frames.Count - 1] : $null; $also = $doing -and $doing.At -ge $this.Place + $first -and $doing.Verb -ceq $new.Verb -and $doing.Before -and $doing.Before -cne $doing.Who
                        $draw = $also -and $this.Reading ? $this.Reading.Draw($i, 12) : 0.0; $at = $also ? $doing.At - $this.Place : -1
                        if ($draw -lt 0.76 -or $draw -ge 0.87) { $over[$i] = 1.25; $why[$i] = $was.ToString() }; if ($draw -ge 0.76 -and $at -ge 0) { $over[$at] = 1.3; $why[$at] = "$($doing.Before) $($doing.Verb)" }
                    }
                    $this.Things.Add($new); if ($this.Things.Count -gt 60) { $this.Things.RemoveAt(0) }
                }
            }
            $this.Heard[$w] = $now
        }
        $this.Place += $words.Length
        # How hard is free to vary: a tenth of the way either side.
        if ($this.Reading) { for ($i = 0; $i -lt $over.Length; $i++) { if ($over[$i]) { $over[$i] = $this.Reading.Between($over[$i] - 0.08, $over[$i] + 0.08, $i, 13, 'leaned on') } } }
        return $over
    }
    static [string] Stem([string] $w) {
        if ($w.Length -gt 5 -and $w.EndsWith('ing')) { return $w.Substring(0, $w.Length - 3) }; if ($w.Length -gt 4 -and $w.EndsWith('ed')) { return $w.Substring(0, $w.Length - 2) }
        if ($w.Length -gt 3 -and $w.EndsWith('s')) { return $w.Substring(0, $w.Length - 1) }; return $w
    }
    # The words that name someone new where another was. Null for the others, or what the place held before. It remembers 30 words.
    [StudentTurn[]] Find([string[]] $words, [string[]] $gaps) {
        $found = [StudentTurn[]]::new($words.Length); $first = 0
        $plain = [string[]]::new($words.Length); for ($i = 0; $i -lt $words.Length; $i++) { $plain[$i] = $words[$i].Replace([char]0x2019, [char]39).ToLowerInvariant() }
        for ($i = 0; $i -lt $words.Length; $i++) {
            $this.Count++; if ($gaps[$i].IndexOfAny([char[]]'.?!') -ge 0) { $first = $i }
            if ($i -eq $first -or $gaps[$i].Trim() -or [Array]::IndexOf([StudentTurns]::People, $plain[$i]) -lt 0) { continue }
            $marked = $gaps[$i + 1].Trim().Length -gt 0 -or $i + 1 -eq $words.Length
            # Her with a word it owns after it is not a person in that place.
            if ($plain[$i] -ceq 'her' -and !$marked -and !$this.Small.Contains($plain[$i + 1]) -and [Array]::IndexOf([StudentTurns]::Joining, $plain[$i + 1]) -lt 0) { continue }
            $now = [StudentTurn]::new(); $now.At = $this.Count; $now.Who = $plain[$i]; $now.Slot = [StudentTurns]::Stem($plain[$i - 1]); $now.Verb = $now.Slot
            if ($now.Slot.Length -lt 5 -or $this.Small.Contains($now.Slot)) { $now.Verb = ''; for ($k = $i - 2; $k -ge $first; $k--) { if ($plain[$k].Length -gt 3 -and !$this.Small.Contains($plain[$k]) -and [Array]::IndexOf([StudentTurns]::Joining, $plain[$k]) -lt 0) { $now.Verb = [StudentTurns]::Stem($plain[$k]); break } } }
            [StudentTurn] $last = $null; $elsewhere = $false
            foreach ($old in $this.Said) { if ($now.At - $old.At -gt 30) { continue }; if ($old.Slot -ceq $now.Slot) { $last = $old } elseif ($old.Who -ceq $now.Who) { $elsewhere = $true } }
            if ($marked -and $last -and $last.Who -cne $now.Who -and ($elsewhere -or ($now.Verb -and $last.Verb -ceq $now.Verb))) { $found[$i] = $last }
            $this.Said.Add($now); if ($this.Said.Count -gt 60) { $this.Said.RemoveAt(0) }
        }
        return $found
    }
}
# The person leaned on gets the stress of a full word. Returns the words it was given to.
function Read-StudentTurns([StudentTurns] $Turns, $Read) {
    $spoken = Get-StudentWords $Read; if (!$spoken.Words.Length) { return }; $found = $Turns.Find($spoken.Words, $spoken.Gaps); $edits = [Collections.Generic.List[object]]::new(); $phones = [string]$Read.KokoroPhones
    $why = [string[]]::new($spoken.Words.Length); $over = $Turns.Contrast($spoken.Words, $spoken.Gaps, $why)
    for ($i = 0; $i -lt $found.Length; $i++) {
        if (!$found[$i] -and !$over[$i]) { continue }; [pscustomobject]@{ Word = $i; Over = $found[$i] ? 1.32 : $over[$i]; Least = $why[$i] -ceq 'asked under a condition' ? 10 : 7 }; $was = $phones.Substring($spoken.From[$i], $spoken.To[$i] - $spoken.From[$i] + 1)
        $full = $was.Contains([char]0x2C8) ? $was : @{ them = 'ðˈɛm'; us = 'ˈʌs' }[$spoken.Words[$i].ToLowerInvariant()] ?? ([regex]::new('[AIOWYaeiouæɑɔəɛɜɪʊʌ]').Replace($was.Replace([string][char]0x2CC, ''), { param($m) 'ˈ' + $m.Value }, 1))
        # The word before a person gives way: to ME, not TO me.
        $slot = $i -and $found[$i] ? $phones.Substring($spoken.From[$i - 1], $spoken.To[$i - 1] - $spoken.From[$i - 1] + 1) : ''; $weak = $slot.Length -le 4 -and $slot.Contains([char]0x2C8) -and $Turns.Small.Contains($spoken.Words[$i - 1].ToLowerInvariant()) ? ($slot -ceq 'tˈu' ? 'tə' : $slot.Replace('ˈ', '')) : ''
        if ($weak) { $edits.Add(@($spoken.From[$i - 1], $slot.Length, $weak)); foreach ($t in $Read.Tokens) { if ($t.Pron -and $t.EmissionStart -eq $spoken.From[$i - 1]) { $t.Resolve($weak); $t.PronunciationSource = 'Gives way to the word after it' } } }
        if ($full -cne $was) { $edits.Add(@($spoken.From[$i], $was.Length, $full)) }
        foreach ($t in $Read.Tokens) { if ($t.Pron -and $t.EmissionStart -eq $spoken.From[$i]) { if ($full -cne $was) { $t.Resolve($full) }; $t.PronunciationSource = "Leaned on, was $($found[$i] ? $found[$i] : $why[$i])" } }
    }
    if ($edits.Count) { Edit-StudentPhones $Read $edits }
}
# Leaning on it is heard in the pitch: up on the vowel's first third to a third over the sentence's own level, then down to where the
# line would have ended. That shape is written by hand; how high is a guess to be judged by ear.
function Set-StudentLeaned($Turned, $Contexts, [string] $Phones, [int[]] $Durations, [float[]] $Pitch, [float[]] $Energy) {
    foreach ($lean in $Turned) {
        $w = $lean.Word; $Over = $lean.Over; $mark = $Phones.IndexOf([char]0x2C8, $Contexts.From[$w], $Contexts.To[$w] - $Contexts.From[$w] + 1); if ($mark -lt 0) { $mark = $Contexts.From[$w] }
        $at = 2 * $Durations[0]; for ($i = 0; $i -lt $mark; $i++) { $at += 2 * $Durations[$i + 1] }; $long = 0; for ($i = $mark; $i -le $Contexts.To[$w]; $i++) { $long += 2 * $Durations[$i + 1] }
        # The level is what came before it, or the whole line where hardly anything did.
        $sum = 0.0; $n = 0; for ($t = 0; $t -lt $Pitch.Length; $t++) { if ($t -ge $at -and $n -ge 20) { break }; if ($Pitch[$t] -gt 120) { $sum += $Pitch[$t]; $n++ } }; if (!$n) { continue }; $top = $Over * $sum / $n
        # A sound is heard 5 steps before its place, and the climb begins in the word before.
        $from = [Math]::Max(0, $at - 9); $to = [Math]::Min($Pitch.Length, $at + $long - 5); $peak = $at - 5 + [int][Math]::Min(10.0, 0.4 * $long); $begin = $Pitch[$from]
        for ($t = $from; $t -lt $to; $t++) {
            if ($Pitch[$t] -lt 40) { continue }
            if ($t -le $peak) { $x = ($t - $from) / [double]($peak - $from); $Pitch[$t] = [Math]::Max($Pitch[$t], [float]($begin + ($top - $begin) * (0.5 - 0.5 * [Math]::Cos([Math]::PI * $x)))); $Energy[$t] = [Math]::Max($Energy[$t], [float](6.5 * $x)) }
            else { $x = [Math]::Min(1.0, ($t - $peak) / [Math]::Max(1.0, 0.45 * ($to - $peak))); $fall = [float]($Pitch[$t] + ($top - $Pitch[$t]) * (0.5 + 0.5 * [Math]::Cos([Math]::PI * $x))); $Pitch[$t] = $fall }
        }
    }
}
# READING STATE
# What the voice remembers from one sentence to the next, so that the same kind of place is not said the same way every time. All of it
# is what readers do, and stays inside the middle half of what one reader does in the same kind of place:
# - how likely a breath is grows with the words since the last rest: 0.78 times as likely just after one, 1.15 after 17 words;
# - how fast a sentence goes drifts slowly from one to the next, by some 3%;
# - how long a rest is, 0.79 to 1.32 times, does not depend on the one before, and neither does how high or how wide a sentence is said.
# Where nothing decides, a draw does. A draw depends on the seed, the sentence and the word, never on what was computed when, so a
# reading can be made again exactly. It never touches how a word is said or what a line means. Notes keeps every draw that was used.
class StudentReading {
    [long] $Seed
    [int] $Sentence
    [int] $Since = 6          # words since the last rest
    [object] $Turns           # who was named where, a StudentTurns
    [double] $Drift
    [System.Collections.Generic.List[string]] $Notes = [System.Collections.Generic.List[string]]::new()
    StudentReading([long] $seed) { $this.Seed = $seed }
    # 0 to 1, by what is asked: the first 53 bits of a hash of the seed, the sentence, the word and the kind of draw.
    [double] Draw([int] $word, [int] $kind) {
        $hash = [System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::ASCII.GetBytes("$($this.Seed).$($this.Sentence).$word.$kind"))
        return [double]([System.BitConverter]::ToUInt64($hash, 0) -shr 11) / 9007199254740992.0
    }
    # Between two amounts, even in how many times larger.
    [double] Between([double] $low, [double] $high, [int] $word, [int] $kind, [string] $note) {
        $value = $low * [Math]::Pow($high / $low, $this.Draw($word, $kind)); $this.Notes.Add(('{0}.{1} {2} x{3:n2}' -f $this.Sentence, $word, $note, $value)); return $value
    }
    static [double] Air([int] $since) {
        if ($since -le 2) { return 0.78 }; if ($since -le 4) { return 0.9 }; if ($since -le 6) { return 1.02 }; if ($since -le 9) { return 1.08 }; if ($since -le 16) { return 1.11 }; return 1.15
    }
    [double] Pace() {
        $this.Drift = 0.85 * $this.Drift + 0.028 * ($this.Draw(0, 1) * 2 - 1); $pace = [Math]::Exp([Math]::Max(-0.06, [Math]::Min(0.06, $this.Drift + 0.02 * ($this.Draw(0, 2) * 2 - 1))))
        $this.Notes.Add(('{0}.0 pace x{1:n3}' -f $this.Sentence, $pace)); return $pace
    }
}
# Readers also breathe where nothing is written: "the gas | you need", "a theory | that". Which place it is depends on the word that
# follows and on how much is said on each side, and a long run needs more than one. The numbers are in student/breath-rules.txt. A run
# that needs a breath always gets it at its best place, and the choice keeps how many readers would do the same.
class StudentBreaths {
    [string] $Digest
    [StudentContexts] $Words
    [double] $Start
    [double] $Little
    [double] $Enough
    [int] $Hold
    [double[]] $Before
    [double[]] $After
    [int[]] $Rests
    [System.Collections.Generic.Dictionary[string, double]] $Next = [System.Collections.Generic.Dictionary[string, double]]::new([System.StringComparer]::Ordinal)
    [System.Collections.Generic.Dictionary[string, double]] $Last = [System.Collections.Generic.Dictionary[string, double]]::new([System.StringComparer]::Ordinal)
    # Distinctions StudentDiscovery found by itself, each as it wrote it: facts and what they have to be. They add points as the others do.
    [string[]] $Found = @()
    [double[]] $Adds = @()
    [string] $Mark            # what is written after the run being asked about
    [double] $Least           # odds a place needs, unless the run is Long words or more
    [int] $Long = 99
    [double] $Pair            # points before the and of two things: Carroll and her parents
    [double] $Bound           # points before a that which says which one: a way that seemed
    [System.Func[string, int]] $Kind    # what a word can be: 1 a thing, 2 a doing, 4 how it is. Without it no pair is seen.
    StudentBreaths([string] $text, [string] $digest, [StudentContexts] $words) {
        $this.Digest = $digest; $this.Words = $words; $point = [cultureinfo]::InvariantCulture
        foreach ($line in $text.Split([char]10)) {
            if (!$line -or $line.StartsWith('#')) { continue }; $part = $line.Trim().Split(' | '); $numbers = [double[]]@(foreach ($n in $part[1].Split(' ')) { [double]::Parse($n, $point) })
            switch -CaseSensitive ($part[0]) {
                'start' { $this.Start = $numbers[0] }
                'small' { $this.Little = $numbers[0] }
                'enough' { $this.Enough = $numbers[0] }
                'hold' { $this.Hold = [int]$numbers[0] }
                'before' { $this.Before = $numbers }
                'after' { $this.After = $numbers }
                'rest' { $this.Rests = [int[]]$numbers }
                'next' { foreach ($word in $part[2].Split(' ')) { $this.Next[$word] = $numbers[0] } }
                'last' { foreach ($word in $part[2].Split(' ')) { $this.Last[$word] = $numbers[0] } }
                'least' { $this.Least = $numbers[0]; $this.Long = [int]$numbers[1] }
                'pair' { $this.Pair = $numbers[0] }
                'bound' { $this.Bound = $numbers[0] }
                'found' { $this.Found += $part[2]; $this.Adds += $numbers[0] }
                default { throw "FAIL_BREATH_RULE $line" }
            }
        }
    }
    static [string[]] $Being = 'is was were are be been am had has have having do does did will would shall should can could may might must'.Split(' ')
    static [string[]] $Which = 'the a an this these those every each some any no my your his its our their her'.Split(' ')
    [int] Can([string] $w) { if ($w.EndsWith("'s")) { $w = $w.Substring(0, $w.Length - 2) }; return $this.Kind.Invoke($w) }
    [bool] Does([string] $w) { return [Array]::IndexOf([StudentBreaths]::Being, $w) -ge 0 -or $this.Can($w) -eq 2 -or ($w.Length -gt 4 -and $w.EndsWith('ed')) }
    [bool] IsThing([string] $w) { if ($this.Words.Small.Contains($w) -or [Array]::IndexOf([StudentBreaths]::Which, $w) -ge 0 -or $this.Does($w)) { return $false }; $can = $this.Can($w); return ($can -band 1) -ne 0 -or $can -eq 0 }
    # Whether the and before word i joins one thing to one other, and not two things that are said: then it is one phrase.
    [bool] Pairs([string[]] $plain, [int] $from, [int] $i, [int] $to) {
        if (!$this.Kind -or ($plain[$i] -cne 'and' -and $plain[$i] -cne 'or') -or $i - 1 -lt $from -or !$this.IsThing($plain[$i - 1])) { return $false }; $j = $i + 1
        if ($j -lt $to -and [Array]::IndexOf([StudentBreaths]::Which, $plain[$j]) -ge 0) { $j++ }
        if ($j -lt $to -and !$this.IsThing($plain[$j]) -and !$this.Words.Small.Contains($plain[$j]) -and ($this.Can($plain[$j]) -band 4)) { $j++ }
        if ($j -ge $to -or !$this.IsThing($plain[$j])) { return $false }
        if ($j + 1 -lt $to -and $this.IsThing($plain[$j + 1]) -and !($this.Can($plain[$j + 1]) -band 6)) { $j++ }
        return !($j + 1 -lt $to -and ($this.Does($plain[$j + 1]) -or (($this.Can($plain[$j + 1]) -band 2) -and !$this.Words.Small.Contains($plain[$j + 1]))))
    }
    # Whether a distinction it found holds before word i of a run.
    [bool] Holds([string] $found, [string[]] $plain, [int] $from, [int] $i) {
        foreach ($test in $found.Split('; ')) {
            $cut = $test.IndexOf(' at most '); $most = $cut -ge 0; if (!$most) { $cut = $test.LastIndexOf(' is ') }; $name = $test.Substring(0, $cut); $value = $test.Substring($cut + ($most ? 9 : 4))
            $ok = switch -CaseSensitive ($name) {
                'the next word' { $plain[$i] -ceq $value }
                'the word two before' { $i - 2 -ge $from -and $plain[$i - 2] -ceq $value }
                'the ending of the word before' { $plain[$i - 1].Length -gt $value.Length + 1 -and $plain[$i - 1].EndsWith($value, [StringComparison]::Ordinal) }
                'the mark after the run' { $this.Mark -ceq $value }
                'words since the same next word' { $near = $false; for ($k = 1; $k -le [int]$value -and $k -le $i; $k++) { if ($plain[$i - $k] -ceq $plain[$i]) { $near = $true } }; $near }
                default { throw "FAIL_BREATH_FACT $name" }
            }
            if (!$ok) { return $false }
        }
        return $true
    }
    # The odds, 0 to 1, that a reader breathes before word i of a run.
    [double] Odds([string[]] $plain, [int] $from, [int] $i, [int] $to) {
        $points = $this.Start + $this.Before[[Math]::Min($i - $from, $this.Before.Length) - 1] + $this.After[[Math]::Min($to - $i, $this.After.Length) - 1]; $more = 0.0
        if ($this.Next.TryGetValue($plain[$i], [ref]$more)) { $points += $more }; if ($this.Words.Small.Contains($plain[$i - 1])) { $points += $this.Little }; if ($this.Last.TryGetValue($plain[$i - 1], [ref]$more)) { $points += $more }
        for ($d = 0; $d -lt $this.Found.Length; $d++) { if ($this.Holds($this.Found[$d], $plain, $from, $i)) { $points += $this.Adds[$d] } }
        if ($plain[$i] -ceq 'or' -and $i + 2 -eq $to -and $plain[$i + 1] -cin 'something', 'anything', 'whatever', 'so') { $points -= 3 }
        if ($this.Pair -and $this.Pairs($plain, $from, $i, $to)) { $points += $this.Pair }
        if ($this.Bound -and $this.Kind -and $plain[$i] -ceq 'that' -and $i + 1 -lt $to -and $this.IsThing($plain[$i - 1]) -and $this.Does($plain[$i + 1])) { $points += $this.Bound }
        return 1 / (1 + [Math]::Exp(-$points))
    }
    [void] Run([string[]] $plain, [int] $from, [int] $to, [System.Collections.Generic.List[StudentCommaChoice]] $made, [StudentReading] $reading, [int] $since) {
        if ($to - $from -lt 4) { return }; $sum = 0.0; $best = -1.0; $place = 0
        for ($i = $from + 1; $i -lt $to; $i++) { $odds = $this.Odds($plain, $from, $i, $to); if ($reading) { $odds *= [StudentReading]::Air($since + $i - $from) }; $sum += $odds; if ($odds -gt $best) { $best = $odds; $place = $i } }
        $need = $this.Enough
        # A reader does not always breathe at the same length, nor at the best of two good places. Only places nearly as good are drawn from.
        if ($reading) {
            $need *= $reading.Between(0.75, 1.3, $from, 6, 'breath needs'); $good = [System.Collections.Generic.List[int]]::new(); $all = 0.0
            for ($i = $from + 1; $i -lt $to; $i++) { $odds = $this.Odds($plain, $from, $i, $to) * [StudentReading]::Air($since + $i - $from); if ($odds -ge 0.7 * $best) { $good.Add($i); $all += $odds } }
            if ($sum -ge $need -and $good.Count -gt 1) {
                $left = $all * $reading.Draw($from, 7); foreach ($i in $good) { $place = $i; $best = $this.Odds($plain, $from, $i, $to) * [StudentReading]::Air($since + $i - $from); $left -= $best; if ($left -lt 0) { break } }
                $reading.Notes.Add("$($reading.Sentence).$from breath at $place of $($good -join ' ')")
            }
        }
        if ($sum -lt $need -or $best -lt $this.Least / ($to - $from -lt $this.Long ? 1 : 2)) { return }
        $this.Run($plain, $from, $place, $made, $reading, $since)
        $c = [StudentCommaChoice]::new(); $c.Word = $place - 1; $c.Choice = 'Breathe'; $c.Second = 'Run on'; $c.Margin = [int][Math]::Round(200 * $best - 100); $c.Rules = $this.Digest
        $c.Rest = $this.Rests[[Math]::Min([Math]::Min($place - $from, $to - $place), $this.Rests.Length) - 1]; $c.Hold = $this.Hold; $c.Rule = $this.Next.ContainsKey($plain[$place]) ? "before $($plain[$place])" : 'length'
        for ($d = 0; $d -lt $this.Found.Length; $d++) { if ($this.Adds[$d] -gt 0 -and $this.Holds($this.Found[$d], $plain, $from, $place)) { $c.Rule += ", $($this.Found[$d])" } }; $made.Add($c)
        $this.Run($plain, $place, $to, $made, $reading, 0)
    }
    [StudentCommaChoice[]] Decide([string[]] $words, [string[]] $gaps) { return $this.Decide($words, $gaps, $null, @()) }
    # With a reading, how long it is since the last rest counts too. Flows are the words after which a mark asks for no real rest.
    [StudentCommaChoice[]] Decide([string[]] $words, [string[]] $gaps, [StudentReading] $reading, [int[]] $flows) {
        $made = [System.Collections.Generic.List[StudentCommaChoice]]::new(); $plain = [string[]]@(foreach ($w in $words) { $w.Replace([char]0x2019, [char]39).ToLowerInvariant() }); $from = 0; $since = $reading ? $reading.Since : 0
        for ($i = 1; $i -le $words.Length; $i++) {
            if ($i -lt $words.Length -and !$gaps[$i].Trim()) { continue }
            $written = $gaps[$i].Replace([char]0x201C, [char]34).Replace([char]0x201D, [char]34); $at = $written.IndexOfAny([char[]]',;:.?!"-'); $this.Mark = $at -ge 0 ? [string]$written[$at] : ''
            $had = $made.Count; $this.Run($plain, $from, $i, $made, $reading, $since); $since = $made.Count -gt $had ? $i - 1 - $made[$made.Count - 1].Word : $since + $i - $from
            if ([Array]::IndexOf($flows, $i - 1) -lt 0 -and $gaps[$i].Trim()) { $since = 0 }; $from = $i
        }
        if ($reading) { $reading.Since = $since }
        return $made.ToArray()
    }
}
# A breath goes into the phones as a comma does, before anything is timed. What was written stays as it was.
function Read-StudentBreaths([StudentBreaths] $Breaths, $Read, $Reading, [int[]] $Flows) {
    $spoken = Get-StudentWords $Read; if ($spoken.Words.Length -lt 4) { if ($Reading) { $Reading.Since = 0 }; return }; $edits = [Collections.Generic.List[object]]::new()
    foreach ($c in $Breaths.Decide($spoken.Words, $spoken.Gaps, $Reading, $Flows)) { $c.At = $spoken.To[$c.Word] + 1; if (([string]$Read.KokoroPhones)[$c.At] -ceq [char]32) { $edits.Add(@($c.At, 0, ' ,')); $c } }
    if ($edits.Count) { Edit-StudentPhones $Read $edits }
}
# Decides the commas of what was read. An ignored one is taken out of the phones before anything is timed, so the word before it does
# not end a phrase either. The others keep their places, and Set-StudentCommaRests gives them their rest.
function Read-StudentCommas([StudentCommas] $Commas, $Read) {
    if (([string]$Read.KokoroPhones).IndexOf([char]44) -lt 0) { return }
    $spoken = Get-StudentWords $Read; $choices = $Commas.Decide($spoken.Words, $spoken.Gaps); $edits = [Collections.Generic.List[object]]::new(); $phones = [string]$Read.KokoroPhones
    foreach ($c in $choices) { $c.At = $phones.IndexOf([char]44, $spoken.To[$c.Word] + 1); if ($c.Choice -ceq 'Ignore' -and $phones[$c.At - 1] -ceq [char]32 -and $phones[$c.At + 1] -ceq [char]32) { $edits.Add(@($c.At, 2, '')) } }
    if ($edits.Count) { Edit-StudentPhones $Read $edits }; $choices
}
# Readers who do not stop at a comma still hold the word before it, by 17%. The tables hold it by 80%, as if a phrase ended there. What
# is too much comes off the longest sounds, the last one first.
function Set-StudentLean([int[]] $Durations, [int] $From, [int] $To, [double] $Share = 0.65) {
    $have = 0; for ($i = $From; $i -le $To; $i++) { $have += $Durations[$i] }; $want = [Math]::Max($To - $From + 1, [int][Math]::Round($have * $Share))
    while ($have -gt $want) { $big = $To; for ($i = $To; $i -ge $From; $i--) { if ($Durations[$i] -gt $Durations[$big]) { $big = $i } }; if ($Durations[$big] -le 1) { break }; $Durations[$big]--; $have-- }
}
function Set-StudentCommaRests([object[]] $Choices, [string] $Phones, [int[]] $Durations, $Contexts) {
    foreach ($c in $Choices) {
        if ($c.Choice -ceq 'Ignore') { continue }; if ($c.Hold -or $c.Choice -ceq 'Lean') { Set-StudentLean $Durations ($Contexts.From[$c.Word] + 1) ($Contexts.To[$c.Word] + 1) ($c.Hold ? $c.Hold / 100.0 : 0.65) }; $at = $Phones.IndexOf([char]44, $Contexts.To[$c.Word] + 1)
        # At a rest the spaces beside the mark are quiet too, so what is heard is all three together, and that is what readers were measured by.
        if ($at -ge 0) { $quiet = [int][Math]::Round($c.Rest / 25.0); foreach ($side in ($at - 1), ($at + 1)) { if ($side -ge 0 -and $side -lt $Phones.Length -and $Phones[$side] -ceq [char]32) { $quiet -= $Durations[$side + 1] } }; $Durations[$at + 1] = [Math]::Max(1, $quiet) }
    }
}

# VOICE OFF
# In t, s, k, th and their like the voice can go off, and then they are clean breath; left on, it hums under them and they blur. When it
# goes off in the original Heart was found by StudentDiscovery from 73,414 of these sounds in 6,005 lines, and voice-rules.txt is what it wrote:
# facts about the sound and its neighbours, and points that add up. Above even odds the voice goes off.
class StudentVoicing {
    static [string] $Vowels = 'AIOWYaeiouæɑɔəɛɜɪʊʌ'
    static [string] $Breath = 'θsfʃptkʧh'
    static [string[]] $Facts = @('the sound', 'the sound before', 'the sound after', 'the sound after next', 'ticks', 'ticks of the next', 'ticks of the one before', 'its place in the word', 'what comes next', 'what came before')
    [double] $Start
    [double[]] $Adds
    [int[][]] $Fact            # three numbers a test: which fact, 1 for at most, and the amount or the place of the word in Words
    [System.Collections.Generic.List[string]] $Words = [System.Collections.Generic.List[string]]::new()
    StudentVoicing([string] $text) {
        $point = [cultureinfo]::InvariantCulture; $made = [System.Collections.Generic.List[int[]]]::new(); $points = [System.Collections.Generic.List[double]]::new()
        foreach ($line in $text.Split([char]10)) {
            if (!$line -or $line.StartsWith('#')) { continue }; $part = $line.TrimEnd().Split(' | '); $value = [double]::Parse($part[1], $point)
            if ($part[0] -ceq 'start') { $this.Start = $value; continue }; if ($part[0] -cne 'found') { throw "FAIL_VOICE_RULE $line" }
            $tests = [System.Collections.Generic.List[int]]::new()
            foreach ($test in $part[2].Split('; ')) {
                $cut = $test.IndexOf(' at most '); $most = $cut -ge 0; if (!$most) { $cut = $test.LastIndexOf(' is ') }; $which = [Array]::IndexOf([StudentVoicing]::Facts, $test.Substring(0, $cut)); if ($which -lt 0) { throw "FAIL_VOICE_FACT $test" }
                $tests.Add($which); $tests.Add([int]$most); if ($most) { $tests.Add([int]$test.Substring($cut + 9)) } else { $tests.Add($this.Word($test.Substring($cut + 4))) }
            }
            $made.Add($tests.ToArray()); $points.Add($value)
        }
        $this.Fact = $made.ToArray(); $this.Adds = $points.ToArray()
    }
    [int] Word([string] $word) { $at = $this.Words.IndexOf($word); if ($at -lt 0) { $at = $this.Words.Count; $this.Words.Add($word) }; return $at }
    static [string] Name([char] $c) { if ($c -eq [char]' ') { return '(space)' }; if ([char]::IsLetter($c) -or $c -eq [char]0x2C8 -or $c -eq [char]0x2CC) { return [string]$c }; return '(mark)' }
    # What stands around sound i. Durations begins with the quiet before the first sound.
    [int[]] About([string] $phones, [int[]] $durations, [int] $i) {
        $n = $phones.Length; $vowel = [StudentVoicing]::Vowels; $airy = [StudentVoicing]::Breath
        $next = $i + 1; while ($next -lt $n -and $phones[$next] -eq [char]' ') { $next++ }; $stress = $next -lt $n -and ($phones[$next] -eq [char]0x2C8 -or $phones[$next] -eq [char]0x2CC); while ($next -lt $n -and ($phones[$next] -eq [char]0x2C8 -or $phones[$next] -eq [char]0x2CC)) { $next++ }
        $back = $i - 1; while ($back -ge 0 -and $phones[$back] -eq [char]' ') { $back-- }; while ($back -ge 0 -and ($phones[$back] -eq [char]0x2C8 -or $phones[$back] -eq [char]0x2CC)) { $back-- }
        $marked = $i -gt 0 -and ($phones[$i - 1] -eq [char]0x2C8 -or $phones[$i - 1] -eq [char]0x2CC)
        $begins = $i -eq 0 -or $phones[$i - 1] -eq [char]' ' -or ($marked -and ($i -lt 2 -or $phones[$i - 2] -eq [char]' ')); $ends = $i + 1 -ge $n -or $phones[$i + 1] -eq [char]' '
        $ahead = 'a mark'; if ($next -lt $n) { if ($vowel.IndexOf($phones[$next]) -ge 0) { $ahead = $stress ? 'a stressed vowel' : 'a vowel' } elseif ($airy.IndexOf($phones[$next]) -ge 0) { $ahead = 'a voiceless consonant' } elseif ([char]::IsLetter($phones[$next])) { $ahead = 'a voiced consonant' } }
        $behind = 'nothing'; if ($back -ge 0) { $behind = 'a mark'; if ($vowel.IndexOf($phones[$back]) -ge 0) { $behind = 'a vowel' } elseif ($airy.IndexOf($phones[$back]) -ge 0) { $behind = 'a voiceless consonant' } elseif ([char]::IsLetter($phones[$back])) { $behind = 'a voiced consonant' } }
        $none = $this.Word('(none)'); $out = [int[]]::new(10); $out[0] = $this.Word([StudentVoicing]::Name($phones[$i])); $out[1] = $none; $out[2] = $none; $out[3] = $none
        if ($i -gt 0) { $out[1] = $this.Word([StudentVoicing]::Name($phones[$i - 1])) }; if ($i + 1 -lt $n) { $out[2] = $this.Word([StudentVoicing]::Name($phones[$i + 1])) }; if ($i + 2 -lt $n) { $out[3] = $this.Word([StudentVoicing]::Name($phones[$i + 2])) }
        $out[4] = $durations[$i + 1]; $out[5] = $durations[$i + 2]; $out[6] = $durations[$i]; $out[7] = $this.Word($(if ($begins -and $ends) { 'whole word' } elseif ($ends) { 'last' } elseif ($begins) { 'first' } else { 'inside' })); $out[8] = $this.Word($ahead); $out[9] = $this.Word($behind); return $out
    }
    # The points that the voice goes off in sound i. Above 0 it does.
    [double] Points([string] $phones, [int[]] $durations, [int] $i) {
        $about = $this.About($phones, $durations, $i); $sum = $this.Start
        for ($d = 0; $d -lt $this.Adds.Length; $d++) {
            $tests = $this.Fact[$d]; $all = $true
            for ($t = 0; $t -lt $tests.Length; $t += 3) { $have = $about[$tests[$t]]; if ($tests[$t + 1]) { if ($have -gt $tests[$t + 2]) { $all = $false; break } } elseif ($have -ne $tests[$t + 2]) { $all = $false; break } }
            if ($all) { $sum += $this.Adds[$d] }
        }
        return $sum
    }
}
# The original was heard without a space before a mark, so the rules are asked about the line without those.
function Set-StudentVoicing([StudentVoicing] $Voicing, [string] $Phones, [int[]] $Durations, [float[]] $Pitch) {
    $said = [Text.StringBuilder]::new(); $long = [Collections.Generic.List[int]]::new(); $from = [Collections.Generic.List[int]]::new(); $long.Add($Durations[0]); $at = 2 * $Durations[0]
    for ($i = 0; $i -lt $Phones.Length; $i++) {
        if (!($Phones[$i] -ceq [char]' ' -and $i + 1 -lt $Phones.Length -and [StudentVoicing]::Name($Phones[$i + 1]) -ceq '(mark)')) { $null = $said.Append($Phones[$i]); $long.Add($Durations[$i + 1]); $from.Add($at) }
        $at += 2 * $Durations[$i + 1]
    }
    $long.Add($Durations[-1]); $line = $said.ToString(); $ticks = $long.ToArray()
    for ($i = 0; $i -lt $line.Length; $i++) {
        if ($ticks[$i + 1] -and [StudentVoicing]::Breath.IndexOf($line[$i]) -ge 0 -and $Voicing.Points($line, $ticks, $i) -gt 0) { for ($t = $from[$i]; $t -lt $from[$i] + 2 * $ticks[$i + 1] -and $t -lt $Pitch.Length; $t++) { $Pitch[$t] = 0 } }
    }
}
# END VOICE OFF

# DISCOVERY
# Finds distinctions that make something easier to foretell, and keeps those that others bear out. It knows nothing about speech: a row
# is one thing that happened or did not, with facts about it as small numbers, and the one it was seen in (a reader, a program).
# It goes round one loop. Where is what it believes most wrong? Which one fact, alone or together with a distinction it already
# keeps, would explain most of that? Do people who had no part in proposing it bear it out, by three sigma from one to the next?
# If so it is kept and becomes a fact that later ones can build on. If not it sleeps, with what spoke for it, and is asked about
# again once what was found since makes it look better by a quarter. What a distinction adds up to is points, 0 being even odds.
class StudentDiscovery {
    [int] $Rows
    [int] $Facts
    [byte[]] $Fact            # Rows by Facts
    [byte[]] $Happened
    [int[]] $Source           # who the row was seen in
    [byte[]] $Part            # by source: 0 proposes, 1 tests, 2 is sealed, 3 is unseen
    [bool[]] $Ordered         # a fact that is an amount is asked as at most; any other as is
    [float[]] $Points         # what is believed of each row
    [float[]] $Wrong
    [float[]] $Weight
    [double] $Start
    [int] $Kept
    [int[]] $First            # the kept distinction this one narrows, or -1
    [int[]] $Which            # its own fact
    [int[]] $Value
    [double[]] $Adds
    [double[]] $Sigma
    [double[]] $Gain          # bits saved for those who tested it, over a thousand rows
    [int[]] $Seen
    [System.Collections.Generic.Dictionary[long, double]] $Asleep
    [double[]] $Held          # what was last proposed under each, four numbers, while nothing it rests on has changed
    [bool[]] $Holds

    StudentDiscovery([int] $facts, [byte[]] $fact, [byte[]] $happened, [int[]] $source, [byte[]] $part, [bool[]] $ordered) {
        $this.Facts = $facts
        $this.Fact = $fact
        $this.Happened = $happened
        $this.Source = $source
        $this.Part = $part
        $this.Ordered = $ordered
        $this.Rows = $happened.Length
        $this.Points = [float[]]::new($this.Rows)
        $this.Wrong = [float[]]::new($this.Rows)
        $this.Weight = [float[]]::new($this.Rows)
        $this.First = [int[]]::new(1024)
        $this.Which = [int[]]::new(1024)
        $this.Value = [int[]]::new(1024)
        $this.Adds = [double[]]::new(1024)
        $this.Sigma = [double[]]::new(1024)
        $this.Gain = [double[]]::new(1024)
        $this.Seen = [int[]]::new(1024)
        $this.Held = [double[]]::new(4100)
        $this.Holds = [bool[]]::new(1025)
        $this.Asleep = [System.Collections.Generic.Dictionary[long, double]]::new()
        [double] $did = 0
        [double] $all = 0
        for ([int] $i = 0; $i -lt $this.Rows; $i++) { if ($part[$source[$i]] -eq 0) { $all += 1; $did += $happened[$i] } }
        $this.Start = [Math]::Log($did / ($all - $did))
        for ([int] $i = 0; $i -lt $this.Rows; $i++) { $this.Points[$i] = [float]$this.Start }
        $this.Look()
    }
    # Begins from what is already believed, so that only what that misses is looked for.
    [void] Begin([float[]] $points) {
        [Array]::Copy($points, 0, $this.Points, 0, $this.Rows)
        $this.Look()
    }
    [void] Look() {
        for ([int] $i = 0; $i -lt $this.Rows; $i++) {
            [float] $p = 1.0 / (1.0 + [Math]::Exp(-$this.Points[$i]))
            $this.Wrong[$i] = $this.Happened[$i] - $p
            $this.Weight[$i] = $p * (1 - $p)
        }
        [Array]::Clear($this.Holds, 0, $this.Holds.Length)
    }
    # Whether a row has a kept distinction, with all those it narrows.
    [bool] Has([int] $row, [int] $d) {
        [int] $o = $row * $this.Facts
        while ($d -ge 0) {
            [int] $v = $this.Fact[$o + $this.Which[$d]]
            if ($this.Ordered[$this.Which[$d]]) { if ($v -gt $this.Value[$d]) { return $false } } elseif ($v -ne $this.Value[$d]) { return $false }
            $d = $this.First[$d]
        }
        return $true
    }
    # The best new distinction under one already kept, or under none: its worth, and which fact and value. Only those who propose are asked.
    [double[]] Propose([int] $under, [int] $least) {
        [int] $k = $this.Facts
        [double[]] $g = [double[]]::new(256 * $k)
        [double[]] $h = [double[]]::new(256 * $k)
        [int[]] $n = [int[]]::new(256 * $k)
        [int] $total = 0
        for ([int] $i = 0; $i -lt $this.Rows; $i++) {
            if ($this.Part[$this.Source[$i]] -ne 0) { continue }
            if ($under -ge 0 -and !$this.Has($i, $under)) { continue }
            $total++
            [int] $o = $i * $k
            [double] $w = $this.Wrong[$i]
            [double] $u = $this.Weight[$i]
            for ([int] $f = 0; $f -lt $k; $f++) { [int] $c = 256 * $f + $this.Fact[$o + $f]; $g[$c] += $w; $h[$c] += $u; $n[$c]++ }
        }
        [double[]] $best = [double[]]::new(4)
        for ([int] $f = 0; $f -lt $k; $f++) {
            [double] $a = 0
            [double] $b = 0
            [int] $m = 0
            for ([int] $v = 0; $v -lt 256; $v++) {
                [int] $c = 256 * $f + $v
                if ($n[$c] -eq 0) { continue }
                if ($this.Ordered[$f]) { $a += $g[$c]; $b += $h[$c]; $m += $n[$c] } else { $a = $g[$c]; $b = $h[$c]; $m = $n[$c] }
                if ($m -lt $least -or $total - $m -lt $least) { continue }
                [double] $worth = $a * $a / ($b + 1.0) / 2.0
                if ($worth -le $best[0]) { continue }
                [long] $key = (([long]$under + 1) * 256 + $f) * 256 + $v
                [double] $before = 0
                if ($this.Asleep.TryGetValue($key, [ref]$before)) { if ($worth -lt 1.25 * $before) { continue } }
                $best[0] = $worth
                $best[1] = $f
                $best[2] = $v
                $best[3] = $a / ($b + 1.0)
            }
        }
        return $best
    }
    # What it saves each source in one part, and how many sigma that is from nothing, from one source to the next.
    [double[]] Weigh([int] $d, [double] $adds, [int] $part) {
        [double[]] $saves = [double[]]::new($this.Part.Length)
        [bool[]] $met = [bool[]]::new($this.Part.Length)
        [int] $count = 0
        for ([int] $i = 0; $i -lt $this.Rows; $i++) {
            [int] $s = $this.Source[$i]
            if ($this.Part[$s] -ne $part) { continue }
            $count++
            if (!$this.Has($i, $d)) { continue }
            $met[$s] = $true
            [double] $z = $this.Points[$i]
            [double] $was = [Math]::Log(1 + [Math]::Exp($z))
            [double] $is = [Math]::Log(1 + [Math]::Exp($z + $adds))
            $saves[$s] += $was - $is + $this.Happened[$i] * $adds
        }
        [double] $sum = 0
        [double] $square = 0
        [int] $many = 0
        for ([int] $s = 0; $s -lt $saves.Length; $s++) { if ($met[$s]) { $many++; $sum += $saves[$s]; $square += $saves[$s] * $saves[$s] } }
        [double[]] $out = [double[]]::new(3)
        if ($many -lt 10) { return $out }
        [double] $spread = [Math]::Sqrt([Math]::Max(1e-12, $square - $sum * $sum / $many))
        $out[0] = $sum / $spread
        $out[1] = 1000 * $sum / $count / 0.6931471805599453
        $out[2] = $many
        return $out
    }
    [void] Believe([int] $d, [double] $adds) {
        for ([int] $i = 0; $i -lt $this.Rows; $i++) { if ($this.Has($i, $d)) { $this.Points[$i] = [float]($this.Points[$i] + $adds) } }
        $this.Adds[$d] += $adds
    }
    # Weighs everything kept again, now that there is more of it.
    [void] Settle([int] $rounds) {
        for ([int] $r = 0; $r -lt $rounds; $r++) {
            for ([int] $d = 0; $d -lt $this.Kept; $d++) {
                [double] $g = 0
                [double] $h = 1
                for ([int] $i = 0; $i -lt $this.Rows; $i++) {
                    if ($this.Part[$this.Source[$i]] -ne 0 -or !$this.Has($i, $d)) { continue }
                    [double] $p = 1.0 / (1.0 + [Math]::Exp(-$this.Points[$i]))
                    $g += $this.Happened[$i] - $p
                    $h += $p * (1 - $p)
                }
                $this.Believe($d, [Math]::Max(-1.0, [Math]::Min(1.0, $g / $h)))
            }
        }
        $this.Look()
    }
    # One time round. 1 when something was kept, 0 when what was proposed did not hold, -1 when nothing is left to propose.
    [int] Step([int] $least, [double] $price, [double] $three) {
        [double[]] $top = [double[]]::new(4)
        [int] $under = -1
        [double] $one0 = 0
        for ([int] $d = -1; $d -lt $this.Kept; $d++) {
            [int] $deep = 0
            [int] $e = $d
            while ($e -ge 0) { $deep++; $e = $this.First[$e] }
            if ($deep -gt 2) { continue }
            [int] $c = 4 * ($d + 1)
            if (!$this.Holds[$d + 1]) { [Array]::Copy($this.Propose($d, $least), 0, $this.Held, $c, 4); $this.Holds[$d + 1] = $true }
            [double[]] $one = [double[]]::new(4)
            [Array]::Copy($this.Held, $c, $one, 0, 4)
            # A narrower one has to be worth more, because there are so many of them.
            if ($one[0] - $deep * $price -gt $top[0]) { $top = $one; $one0 = $one[0]; $top[0] = $one0 - $deep * $price; $under = $d }
        }
        if ($top[0] -lt $price) { return -1 }
        [int] $new = $this.Kept
        $this.First[$new] = $under
        $this.Which[$new] = [int]$top[1]
        $this.Value[$new] = [int]$top[2]
        $this.Adds[$new] = 0
        [double] $push = [Math]::Max(-2.0, [Math]::Min(2.0, $top[3]))
        [double[]] $heard = $this.Weigh($new, $push, 1)
        $this.Sigma[$new] = $heard[0]
        $this.Gain[$new] = $heard[1]
        $this.Seen[$new] = [int]$heard[2]
        if ($heard[0] -lt $three) {
            [long] $key = (([long]$under + 1) * 256 + $this.Which[$new]) * 256 + $this.Value[$new]
            $this.Asleep[$key] = $one0
            $this.Holds[$under + 1] = $false
            return 0
        }
        $this.Believe($new, $push)
        $this.Kept++
        $this.Look()
        return 1
    }
    # How well one part is foretold: mean log loss, and the same when only how often it happens is known.
    [double[]] Judge([int] $part) {
        [double] $loss = 0
        [double] $did = 0
        [double] $count = 0
        for ([int] $i = 0; $i -lt $this.Rows; $i++) {
            if ($this.Part[$this.Source[$i]] -ne $part) { continue }
            [double] $z = $this.Points[$i]
            $loss += [Math]::Log(1 + [Math]::Exp($z)) - $this.Happened[$i] * $z
            $did += $this.Happened[$i]
            $count += 1
        }
        [double] $p = $did / $count
        [double[]] $out = [double[]]::new(3)
        $out[0] = $loss / $count
        $out[1] = -($p * [Math]::Log($p) + (1 - $p) * [Math]::Log(1 - $p))
        $out[2] = $count
        return $out
    }
}
# END DISCOVERY

# Rests and pace as this reading has them. Rests under 100 ms are part of the flow and stay, and so does the one before who said it.
# Pace comes off or goes on the longest sounds, a tick at a time, since a tick is too long to share out.
function Set-StudentReadingTime([StudentReading] $Reading, [string] $Phones, [int[]] $Durations, $Contexts) {
    $first = 0; $ends = [Collections.Generic.List[int]]::new(); foreach ($at in 0..($Contexts.Words.Count - 1)) { if ($at -eq $Contexts.Words.Count - 1 -or (!([StudentContext]$Contexts.Types[$at]).HasFlag([StudentContext]::LeadsOut) -and $Phones.Substring($Contexts.To[$at] + 1, $Contexts.From[$at + 1] - $Contexts.To[$at] - 1).IndexOfAny([char[]]'.?!') -ge 0)) { $ends.Add($at) } }
    $spans = foreach ($end in $ends) {
        $Reading.Sentence++; $pace = $Reading.Pace(); $sounds = [Collections.Generic.List[int]]::new(); $total = 0
        for ($w = $first; $w -le $end; $w++) {
            for ($i = $Contexts.From[$w]; $i -le $Contexts.To[$w]; $i++) { $total += $Durations[$i + 1]; if ($Durations[$i + 1] -ge 2 -and [char]::IsLetter($Phones[$i])) { $sounds.Add($i + 1) } }
            $stop = $w + 1 -lt $Contexts.Words.Count ? $Contexts.From[$w + 1] : $Phones.Length
            for ($i = $Contexts.To[$w] + 1; $i -lt $stop; $i++) { if (',;:.?!'.IndexOf($Phones[$i]) -ge 0 -and $Durations[$i + 1] -ge 4 -and !([StudentContext]$Contexts.Types[$w]).HasFlag([StudentContext]::LeadsOut)) { $Durations[$i + 1] = [Math]::Max(2, [int][Math]::Round($Durations[$i + 1] * $Reading.Between(0.79, 1.32, $w - $first + 1, 3, 'rest'))) } }
        }
        $change = [int][Math]::Round($total * (1 / $pace - 1)); $step = [Math]::Sign($change); $order = @($sounds | Sort-Object { -$Durations[$_] }, { $_ })
        for ($n = 0; $n -lt [Math]::Min([Math]::Abs($change), $order.Count); $n++) { $Durations[$order[$n]] += $step }
        [pscustomobject]@{ From = $Contexts.From[$first]; To = $Contexts.To[$end]; Number = $Reading.Sentence; High = $Reading.Between(0.93, 1.075, 0, 4, 'height') * (($Contexts.Types[$first] -band 8192) ? 1.05 : 0.99); Wide = $Reading.Between(0.88, 1.12, 0, 5, 'range') }
        $first = $end + 1
    }
    , @($spans)
}
# How strongly readers lean on each word, foretold from the word and its place. The numbers are in student/word-leans.txt.
class StudentLeans {
    [double] $Middle
    [System.Collections.Generic.Dictionary[string, double]] $Words = [System.Collections.Generic.Dictionary[string, double]]::new([System.StringComparer]::Ordinal)
    [System.Collections.Generic.List[int]] $Places = [System.Collections.Generic.List[int]]::new()
    [System.Collections.Generic.List[double]] $Adds = [System.Collections.Generic.List[double]]::new()
    StudentLeans([string] $text) {
        $en = [System.Globalization.CultureInfo]::InvariantCulture
        foreach ($line in $text.Split([char]10)) {
            if ($line.Length -eq 0 -or $line[0] -eq [char]'#') { continue }; $part = $line.Split([char]' ')
            if ($part.Length -eq 3) { $this.Places.Add([int]$part[1]); $this.Adds.Add([double]::Parse($part[2], $en)) } elseif ($part[0] -ceq 'middle') { $this.Middle = [double]::Parse($part[1], $en) } else { $this.Words[$part[0]] = [double]::Parse($part[1], $en) }
        }
    }
    [double] Of([string] $word, [int] $types) {
        [double] $sum = $this.Middle; [double] $own = 0
        if ($this.Words.TryGetValue($word.ToLowerInvariant().Replace([char]0x2019, [char]39), [ref]$own)) { $sum += $own }
        for ([int] $i = 0; $i -lt $this.Places.Count; $i++) { if (($types -band $this.Places[$i]) -eq $this.Places[$i]) { $sum += $this.Adds[$i] } }
        return [Math]::Max(0.0, $sum)
    }
}
# The melody is a mean over many places, and Heart herself is flatter than people: from word to word her peaks spread 2.5 semitones and those of 77
# readers 4.5. In them a word goes up 2.2 semitones for each unit it is leaned on, against 1.1 in ours. This adds what is missing, as a hill over the
# stressed vowel that is gone at the edges of the word. Half of the leaning cannot be foretold, because a reader chooses. That half is drawn, wider on
# words that carry sense than on small ones, and two words side by side are not both lifted.
function Set-StudentAccents([StudentLeans] $Leans, $Contexts, [string] $Phones, [int[]] $Durations, [float[]] $Pitch, [float[]] $Energy, $Reading, [double] $Share) {
    $starts = [int[]]::new($Phones.Length + 1); $sum = 2 * $Durations[0]; for ($i = 0; $i -lt $Phones.Length; $i++) { $starts[$i] = $sum; $sum += 2 * $Durations[$i + 1] }; $starts[$Phones.Length] = $sum; $before = 0.0
    for ($w = 0; $w -lt $Contexts.Words.Count; $w++) {
        $from = $Contexts.From[$w]; $to = $Contexts.To[$w]; $lean = $Leans.Of($Contexts.Words[$w], [int]$Contexts.Types[$w]); $extra = 0.0
        if ($Reading) {
            $wide = $lean -lt 0.2 ? 0.12 : $lean -lt 0.6 ? 0.3 : $lean -lt 1.0 ? 0.55 : 0.7
            $extra = $wide * [Math]::Sqrt(-2.0 * [Math]::Log([Math]::Max(0.000001, $Reading.Draw($from, 31)))) * [Math]::Cos(2.0 * [Math]::PI * $Reading.Draw($from, 32)); $extra = [Math]::Max(-1.0, [Math]::Min(1.4, $extra)); if ($before -gt 0.5 -and $extra -gt 0) { $extra *= 0.3 }; $before = $extra
        }
        $size = $Share * (1.08 * ($lean - $Leans.Middle) + 2.2 * $extra); $size = [Math]::Max(-3.0, [Math]::Min(6.0, $size)); if ([Math]::Abs($size) -lt 0.1) { continue }
        $mark = $Phones.IndexOf([char]0x2C8, $from, $to - $from + 1); if ($mark -lt 0) { $mark = $Phones.IndexOf([char]0x2CC, $from, $to - $from + 1) }; $at = $Phones.IndexOfAny([char[]]'AIOWYaeiouæɑɐɒɔəɚɛɜɪʊʌᵻ', [Math]::Max($from, $mark), $to - [Math]::Max($from, $mark) + 1); if ($at -lt 0) { continue }
        $top = 0.5 * ($starts[$at] + $starts[$at + 1]) - 5; $left = [Math]::Max(0, $starts[$from] - 8); $right = [Math]::Min($Pitch.Length - 1, $starts[$to + 1] - 2)
        for ($t = $left; $t -le $right; $t++) {
            $x = $t -lt $top ? ($top - $t) / [Math]::Max(1.0, $top - $left) : ($t - $top) / [Math]::Max(1.0, $right - $top); $hill = 0.5 + 0.5 * [Math]::Cos([Math]::PI * [Math]::Min(1.0, $x))
            if ($Pitch[$t] -ge 40) { $Pitch[$t] *= [Math]::Pow(2, $size * $hill / 12.0) }; if ($Energy[$t] -gt 3) { $Energy[$t] += 0.15 * $size * $hill }
        }
    }
}
# How high and how wide each sentence is said, around the voice's own middle. Between sentences readers differ by 1.8 semitones and she by 0.8, and
# they say a quotation about 1 higher than what is told.
function Set-StudentReadingPitch([object[]] $Spans, [int[]] $Durations, [float[]] $Pitch, [double] $Middle) {
    $starts = [int[]]::new($Durations.Length + 1); for ($i = 0; $i -lt $Durations.Length; $i++) { $starts[$i + 1] = $starts[$i] + 2 * $Durations[$i] }
    foreach ($s in $Spans) { for ($t = $starts[$s.From + 1]; $t -lt $starts[$s.To + 2]; $t++) { if ($Pitch[$t] -ge 40) { $Pitch[$t] = $Middle * $s.High * [Math]::Pow($Pitch[$t] / $Middle, $s.Wide) } } }
}

# LEARNED MELODY
# How the voice moves, from what stands around each sound. Small decision trees, learned from how Heart herself says thousands of
# lines of novels, ask about the contexts of the word (StudentContext), where the sound is in its phrase and sentence, and which
# sounds are next to it. The answers add up to pitch in semitones from her own middle, and to energy. Nothing is averaged
# over a passage, so what is asked about is known as soon as the sentence is.
class StudentMelody {
    [int] $Trees
    [int] $Nodes
    [byte[]] $Feature      # 255 where a tree ends
    [byte[]] $Most         # go left up to this value, right above it
    [int] $Answers         # values a leaf holds: one for each quarter of a sound
    [float[]] $Value
    [float[]] $Middle

    # Each sound's class by symbol: its number, its kind, and whether it is a vowel or has no voice.
    static [string] Symbols() { return 'AIOWYaeiouæɑɐɒɔəɚɛɜɪʊʌᵻbdfhjklmnpstvwzðɡŋɹɾʃʒʤʧθ' }
    static [int] Vowels() { return 23 }
    static [int] Kind([int] $c) {
        if ('AIOWYaeiouæɑɐɒɔəɚɛɜɪʊʌᵻ'.IndexOf([char]$c) -ge 0) { return 1 }
        if ('mnŋ'.IndexOf([char]$c) -ge 0) { return 2 }
        if ('lɹwj'.IndexOf([char]$c) -ge 0) { return 3 }
        if ('bdɡɾ'.IndexOf([char]$c) -ge 0) { return 4 }
        if ('vzðʒʤ'.IndexOf([char]$c) -ge 0) { return 5 }
        if ('ptk'.IndexOf([char]$c) -ge 0) { return 6 }
        if ('fθsʃʧh'.IndexOf([char]$c) -ge 0) { return 7 }
        return 0
    }
    static [bool] IsStress([int] $c) { return $c -eq 0x2C8 -or $c -eq 0x2CC }
    static [int] Role([int] $types) {
        if (($types -band 1024) -ne 0) { return 1 }
        if (($types -band 256) -ne 0) { return 2 }
        if (($types -band 512) -ne 0) { return 3 }
        return 4
    }
    static [int] Width() { return 30 }
    # A row for each sound: 29 answers, then room for the sound's length. Where a sound is not one of the voice's, -1.
    static [int[]] Ask([string] $phones, [int[]] $from, [int[]] $to, [int[]] $types) {
        [int] $n = $phones.Length
        [int] $words = $from.Length
        [int] $width = [StudentMelody]::Width()
        [int[]] $rows = [int[]]::new($n * $width)
        [Array]::Fill[int]($rows, -1)
        [int[]] $syllables = [int[]]::new($n + 1)
        [int[]] $beats = [int[]]::new($n + 1)
        [int[]] $stress = [int[]]::new($n)
        [string] $symbols = [StudentMelody]::Symbols()
        for ([int] $i = 0; $i -lt $n; $i++) {
            if ($i -gt 0) { if ([int]$phones[$i - 1] -eq 0x2C8) { $stress[$i] = 2 } elseif ([int]$phones[$i - 1] -eq 0x2CC) { $stress[$i] = 1 } }
            [int] $number = $symbols.IndexOf($phones[$i])
            $syllables[$i + 1] = $syllables[$i]
            if ($number -ge 0 -and $number -lt [StudentMelody]::Vowels()) { $syllables[$i + 1]++ }
            $beats[$i + 1] = $beats[$i]
            if ($stress[$i] -eq 2) { $beats[$i + 1]++ }
        }
        [int[]] $marks = [int[]]::new($words + 1)
        for ([int] $w = 0; $w -le $words; $w++) {
            [int] $a = 0
            if ($w -gt 0) { $a = $to[$w - 1] + 1 }
            [int] $b = $n
            if ($w -lt $words) { $b = $from[$w] }
            for ([int] $i = $a; $i -lt $b; $i++) {
                [int] $c = [int]$phones[$i]
                [int] $m = 0
                if ($c -eq 44) { $m = 1 } elseif ($c -eq 59 -or $c -eq 58) { $m = 2 } elseif ($c -eq 46) { $m = 3 } elseif ($c -eq 33) { $m = 4 } elseif ($c -eq 63) { $m = 5 }
                if ($m -gt $marks[$w]) { $marks[$w] = $m }
            }
        }
        $marks[0] = 6
        if ($marks[$words] -eq 0) { $marks[$words] = 3 }
        [int[]] $phraseFrom = [int[]]::new($words)
        [int[]] $phraseTo = [int[]]::new($words)
        [int[]] $sentenceFrom = [int[]]::new($words)
        [int[]] $sentenceTo = [int[]]::new($words)
        [int[]] $sentence = [int[]]::new($words)
        for ([int] $w = 0; $w -lt $words; $w++) {
            if ($w -eq 0) { $sentence[0] = 1; continue }
            [bool] $new = $marks[$w] -ge 3 -and ($types[$w - 1] -band 128) -eq 0
            $sentenceFrom[$w] = $sentenceFrom[$w - 1]
            $sentence[$w] = $sentence[$w - 1]
            if ($new) { $sentenceFrom[$w] = $w; $sentence[$w]++ }
            $phraseFrom[$w] = $phraseFrom[$w - 1]
            if ($marks[$w] -ne 0 -or (($types[$w] -bxor $types[$w - 1]) -band 8192) -ne 0) { $phraseFrom[$w] = $w }
        }
        for ([int] $w = $words - 1; $w -ge 0; $w--) {
            $phraseTo[$w] = $w
            $sentenceTo[$w] = $w
            if ($w + 1 -lt $words) {
                if ($phraseFrom[$w + 1] -ne $w + 1) { $phraseTo[$w] = $phraseTo[$w + 1] }
                if ($sentenceFrom[$w + 1] -ne $w + 1) { $sentenceTo[$w] = $sentenceTo[$w + 1] }
            }
        }
        for ([int] $w = 0; $w -lt $words; $w++) {
            [int] $a = $from[$w]
            [int] $b = $to[$w] + 1
            [int] $type = $types[$w]
            [int] $pa = $from[$phraseFrom[$w]]
            [int] $pb = $to[$phraseTo[$w]] + 1
            [int] $leads = 0
            for ([int] $z = $w; $z -le $phraseTo[$w]; $z++) { if (($types[$z] -band 128) -ne 0) { $leads = 1 } }
            for ([int] $i = $a; $i -lt $b; $i++) {
                [int] $number = $symbols.IndexOf($phones[$i])
                if ($number -lt 0) { continue }
                [int] $o = $i * $width
                $rows[$o] = $number + 1
                [int] $before = 32
                if ($i -gt 0 -and ![StudentMelody]::IsStress([int]$phones[$i - 1])) { $before = [int]$phones[$i - 1] } elseif ($i -gt 1) { $before = [int]$phones[$i - 2] }
                [int] $after = 32
                for ([int] $z = $i + 1; $z -lt $n -and $z -lt $i + 4; $z++) { if (![StudentMelody]::IsStress([int]$phones[$z])) { $after = [int]$phones[$z]; break } }
                $rows[$o + 1] = [StudentMelody]::Kind($before)
                $rows[$o + 2] = [StudentMelody]::Kind($after)
                $rows[$o + 3] = $stress[$i]
                $rows[$o + 4] = [StudentMelody]::Role($type)
                $rows[$o + 5] = 0
                if ($phraseTo[$w] -ne $w) { $rows[$o + 5] = [StudentMelody]::Role($types[$w + 1]) }
                $rows[$o + 6] = 0
                if ($phraseFrom[$w] -ne $w) { $rows[$o + 6] = [StudentMelody]::Role($types[$w - 1]) }
                $rows[$o + 7] = [Math]::Min(15, $syllables[$i + 1] - $syllables[$pa])
                $rows[$o + 8] = [Math]::Min(15, $syllables[$pb] - $syllables[$i])
                $rows[$o + 9] = $marks[$phraseTo[$w] + 1]
                $rows[$o + 10] = $marks[$phraseFrom[$w]]
                $rows[$o + 11] = [Math]::Min(5, $syllables[$i + 1] - $syllables[$a])
                $rows[$o + 12] = [Math]::Min(5, $syllables[$b] - $syllables[$i])
                $rows[$o + 13] = [Math]::Min(6, $syllables[$b] - $syllables[$a])
                $rows[$o + 14] = [Math]::Min(15, ($syllables[$pb] - $syllables[$pa]) -shr 1)
                $rows[$o + 15] = [Math]::Min(15, ($syllables[$to[$sentenceTo[$w]] + 1] - $syllables[$i]) -shr 1)
                $rows[$o + 16] = [Math]::Min(7, $beats[$pb] - $beats[$i + 1])
                $rows[$o + 17] = ($type -shr 13) -band 1
                $rows[$o + 18] = 0
                if (($type -band 256) -ne 0) { $rows[$o + 18] = 1 } elseif (($type -band 512) -ne 0) { $rows[$o + 18] = 2 }
                $rows[$o + 19] = ($type -shr 11) -band 1
                $rows[$o + 20] = [Math]::Min(4, $sentence[$w])
                $rows[$o + 21] = ($type -shr 14) -band 1
                $rows[$o + 22] = ($type -shr 12) -band 1
                $rows[$o + 23] = $leads
                $rows[$o + 24] = ($type -shr 10) -band 1
                $rows[$o + 25] = 0
                if ($w + 1 -lt $words) { $rows[$o + 25] = ($types[$w + 1] -shr 10) -band 1 }
                $rows[$o + 26] = 0
                if ($i -eq $a) { $rows[$o + 26]++ }
                if ($i -eq $b - 1) { $rows[$o + 26] += 2 }
                $rows[$o + 27] = [Math]::Min(15, ($syllables[$i + 1] - $syllables[$from[$sentenceFrom[$w]]]) -shr 1)
                $rows[$o + 28] = [Math]::Min(7, $beats[$i + 1] - $beats[$pa])
                $rows[$o + 29] = 0
            }
        }
        return $rows
    }
    [int] Read([byte[]] $bytes, [int] $at) {
        $this.Trees = [BitConverter]::ToInt32($bytes, $at)
        $this.Nodes = [BitConverter]::ToInt32($bytes, $at + 4)
        $this.Answers = [BitConverter]::ToInt32($bytes, $at + 8)
        [float] $step = [BitConverter]::ToSingle($bytes, $at + 12)
        [int] $count = $this.Trees * $this.Nodes
        [int] $from = $at + 16
        $this.Middle = [float[]]::new($this.Answers)
        for ([int] $i = 0; $i -lt $this.Answers; $i++) { $this.Middle[$i] = [BitConverter]::ToSingle($bytes, $from + 4 * $i) }
        $from += 4 * $this.Answers
        $this.Feature = [byte[]]::new($count)
        $this.Most = [byte[]]::new($count)
        $this.Value = [float[]]::new($count * $this.Answers)
        [Array]::Copy($bytes, $from, $this.Feature, 0, $count)
        [Array]::Copy($bytes, $from + $count, $this.Most, 0, $count)
        $from += 2 * $count
        for ([int] $i = 0; $i -lt $this.Value.Length; $i++) { $this.Value[$i] = $step * [BitConverter]::ToInt16($bytes, $from + 2 * $i) }
        return $from + 2 * $this.Value.Length
    }
    [void] Say([int[]] $rows, [int] $row, [float[]] $out, [int] $to) {
        [int] $many = $this.Answers
        for ([int] $k = 0; $k -lt $many; $k++) { $out[$to + $k] = $this.Middle[$k] }
        [int] $base = 0
        for ([int] $t = 0; $t -lt $this.Trees; $t++) {
            [int] $p = 0
            [int] $f = $this.Feature[$base]
            while ($f -ne 255) {
                if ($rows[$row + $f] -gt $this.Most[$base + $p]) { $p = 2 * $p + 2 } else { $p = 2 * $p + 1 }
                $f = $this.Feature[$base + $p]
            }
            [int] $leaf = ($base + $p) * $many
            for ([int] $k = 0; $k -lt $many; $k++) { $out[$to + $k] += $this.Value[$leaf + $k] }
            $base += $this.Nodes
        }
    }
    # Four values to a sound, one for each quarter. Voiced sounds only when voiced is true; the rest are NaN.
    [float[]] Quarters([int[]] $rows, [int[]] $durations, [bool] $voiced) {
        [int] $width = [StudentMelody]::Width()
        [int] $n = [int]($rows.Length / $width)
        [float[]] $out = [float[]]::new(4 * $n)
        for ([int] $i = 0; $i -lt $n; $i++) {
            [int] $o = $i * $width
            [int] $kind = 0
            if ($rows[$o] -gt 0) { $kind = [StudentMelody]::Kind([int][StudentMelody]::Symbols()[$rows[$o] - 1]) }
            if ($rows[$o] -lt 0 -or ($voiced -and $kind -ge 6)) { for ([int] $q = 0; $q -lt 4; $q++) { $out[4 * $i + $q] = [float]::NaN }; continue }
            $rows[$o + 29] = [Math]::Min(15, $durations[$i + 1])
            $this.Say($rows, $o, $out, 4 * $i)
        }
        return $out
    }
    # A curve through the quarters, a value a tick of 1/80 s. Between them it is straight, before the first and after the last level.
    static [float[]] Curve([float[]] $quarters, [int[]] $durations, [int] $ticks) {
        [float[]] $out = [float[]]::new($ticks)
        [Array]::Fill[float]($out, [float]::NaN)
        [double] $lastAt = -1
        [double] $last = 0
        [int] $at = 2 * $durations[0]
        [int] $n = [int]($quarters.Length / 4)
        for ([int] $i = 0; $i -lt $n; $i++) {
            [int] $long = 2 * $durations[$i + 1]
            for ([int] $q = 0; $q -lt 4; $q++) {
                [float] $v = $quarters[4 * $i + $q]
                if ([float]::IsNaN($v)) { continue }
                [double] $here = $at + ($q + 0.5) * $long / 4.0 - 0.5
                [int] $a = [Math]::Max(0, [int][Math]::Ceiling($lastAt))
                for ([int] $t = $a; $t -le $here -and $t -lt $ticks; $t++) {
                    if ($lastAt -lt 0) { $out[$t] = $v } else { $out[$t] = [float]($last + ($v - $last) * ($t - $lastAt) / ($here - $lastAt)) }
                }
                $lastAt = $here
                $last = $v
            }
            $at += $long
        }
        if ($lastAt -ge 0) { for ([int] $t = [Math]::Max(0, [int][Math]::Ceiling($lastAt)); $t -lt $ticks; $t++) { $out[$t] = [float]$last } }
        return $out
    }
}
# END LEARNED MELODY

function Open-StudentMelody($System) {
    $type = Open-KokorokuKernel $System 'MelodyKernel' 'StudentMelody'; $bytes = Read-KokorokuResource $System 'Melody'
    if ([Text.Encoding]::ASCII.GetString($bytes, 0, 4) -cne 'MEL1') { throw 'FAIL_MELODY' }
    $pitch = $type::new(); $at = $pitch.Read($bytes, 8); $energy = $type::new(); $null = $energy.Read($bytes, $at)
    [pscustomobject]@{ Kernel = $type; Middle = [BitConverter]::ToSingle($bytes, 4); Pitch = $pitch; Energy = $energy }
}
# Puts the learned melody where the voice is on, and its energy on the sounds. Which ticks are voiced, and the marks between
# words, stay as they were. What was learned is what she does on average, so it moves less than she does; Range widens it.
function Set-StudentMelody($Melody, $Contexts, [string] $Phones, [int[]] $Durations, [float[]] $Pitch, [float[]] $Energy, [double] $Range = 1) {
    if (!$Contexts.From.Count) { return }
    $rows = $Melody.Kernel::Ask($Phones, $Contexts.From, $Contexts.To, $Contexts.Types)
    $semitones = $Melody.Kernel::Curve($Melody.Pitch.Quarters($rows, $Durations, $true), $Durations, $Pitch.Length)
    $level = $Melody.Kernel::Curve($Melody.Energy.Quarters($rows, $Durations, $false), $Durations, $Pitch.Length)
    for ($t = 0; $t -lt $Pitch.Length; $t++) { if ($Pitch[$t] -ge 40 -and ![float]::IsNaN($semitones[$t])) { $Pitch[$t] = $Melody.Middle * [Math]::Pow(2, $Range * $semitones[$t] / 12) } }
    $width = $Melody.Kernel::Width(); $at = 2 * $Durations[0]
    for ($i = 0; $i -lt $Phones.Length; $i++) { $end = $at + 2 * $Durations[$i + 1]; if ($rows[$i * $width] -gt 0) { for ($t = $at; $t -lt $end; $t++) { $Energy[$t] = $level[$t] } }; $at = $end }
}

# The learned melody draws energy as lines between averages, which loses the quick drop into a th or a k: hers goes to 0 there and the
# lines stopped near 4, so a hum ran under the sound. The dips put it back, by the sound and how far into it the voice is.
function Read-StudentDips([string] $Text) {
    $dips = [Collections.Generic.Dictionary[char, float[]]]::new()
    foreach ($line in $Text.Split("`n")) { if (!$line -or $line[0] -ceq [char]'#') { continue }; $c = $line[0] -ceq [char]'_' ? [char]' ' : $line[0]; $v = [float[]]@($line.Substring(4).Replace(' | ', ' ').TrimEnd().Split(' ').ForEach({ [float]::Parse($_, [cultureinfo]::InvariantCulture) })); if ($v.Length -ne 24) { throw "FAIL_DIPS $line" }; $dips[$c] = $v }
    , $dips
}
function Set-StudentDips($Dips, [string] $Phones, [int[]] $Durations, [float[]] $Energy) {
    $at = 2 * $Durations[0] - 5; [float[]] $table = $null
    for ($i = 0; $i -lt $Phones.Length; $i++) {
        $long = 2 * $Durations[$i + 1]; $c = $Phones[$i]; if ($c -ceq [char]0x2C8 -or $c -ceq [char]0x2CC) { $c = [char]'^' }
        $quiet = $c -ceq [char]' ' -and ($i + 1 -ge $Phones.Length -or !([char]::IsLetter($Phones[$i + 1]) -or $Phones[$i + 1] -ceq [char]0x2C8 -or $Phones[$i + 1] -ceq [char]0x2CC))
        if (!$quiet -and $Dips.TryGetValue($c, [ref]$table)) { for ($q = [Math]::Max(0, -$at); $q -lt $long -and $at + $q -lt $Energy.Length; $q++) { $Energy[$at + $q] += $table[4 * [Math]::Min($q, 5) + [Math]::Min($long - 1 - $q, 3)] } }
        $at += $long
    }
    # Added to the lines between averages, a dip leaves a corner at every step, and she fluttered: 11.6% of steps bent sharply against 3.2%
    # in the original. Each step gives a quarter of itself to either side, which leaves 0.5% and most of the dip.
    $was = $Energy.Length ? $Energy[0] : 0.0; for ($t = 1; $t -lt $Energy.Length - 1; $t++) { $here = $Energy[$t]; $Energy[$t] = ($was + 2 * $here + $Energy[$t + 1]) / 4; $was = $here }
    # Inside a vowel the original hardly moves at all from step to step, and ours still did three times as much: a tremble, most of all in a
    # long one. Four more passes there, and only there, so a dip keeps its depth.
    $steady = [bool[]]::new($Energy.Length); $at = 2 * $Durations[0] - 5
    for ($i = 0; $i -lt $Phones.Length; $i++) { $long = 2 * $Durations[$i + 1]; if ('AIOWYaeiouæɑɐɒɔəɚɛɜɪʊʌᵻɹ'.IndexOf($Phones[$i]) -ge 0) { for ($t = [Math]::Max(1, $at); $t -lt [Math]::Min($Energy.Length - 1, $at + $long); $t++) { $steady[$t] = $true } }; $at += $long }
    for ($k = 0; $k -lt 4; $k++) { $was = $Energy.Length ? $Energy[0] : 0.0; for ($t = 1; $t -lt $Energy.Length - 1; $t++) { $here = $Energy[$t]; if ($steady[$t]) { $Energy[$t] = ($was + 2 * $here + $Energy[$t + 1]) / 4 }; $was = $here } }
}

# A small word that opens after a rest and is only a vowel, I above all, was hardly there: 25 to 75 ms, and since a sound is heard 5 steps before its
# place, most of that fell into the rest, where nothing is voiced. The original does the same. Readers give I about 100 ms (572 times after
# a rest, half of them 70 to 130; 799 times inside, much the same). So it gets that long, and the voice is on from where it is heard.
function Find-StudentOpenings($Contexts, [string] $Phones) {
    for ($w = 0; $w -lt $Contexts.Words.Count; $w++) {
        $a = $Contexts.From[$w]; $said = $Phones.Substring($a, $Contexts.To[$w] - $a + 1).TrimStart([char]0x2C8, [char]0x2CC); if ($said.Length -gt 3 -or 'AIOWYaeiouæɑɐɒɔəɚɛɜɪʊʌᵻ'.IndexOf($said[0]) -lt 0) { continue }
        $gap = $w ? $Phones.Substring($Contexts.To[$w - 1] + 1, $a - $Contexts.To[$w - 1] - 1) : '.'; [pscustomobject]@{ Word = $w; At = $Contexts.To[$w] - $said.Length + 1; Said = $said; Rests = $gap.Trim().Length -gt 0 }
    }
}
function Set-StudentOpeningTime($Openings, [int[]] $Durations) {
    foreach ($o in $Openings) { if ($o.Said[0] -cne [char]'I') { continue }; $least = $o.Rests ? 5 : 3; if ($Durations[$o.At + 1] -lt $least) { $Durations[$o.At + 1] = $least } }
}
function Set-StudentOpeningVoice($Openings, [int[]] $Durations, [float[]] $Pitch, [float[]] $Energy) {
    $at = 2 * $Durations[0]; $i = 0
    foreach ($o in $Openings) {
        while ($i -lt $o.At) { $at += 2 * $Durations[$i + 1]; $i++ }; if (!$o.Rests) { continue }
        $from = [Math]::Max(0, $at - 5); $to = [Math]::Min($Pitch.Length, $at + 2 * $Durations[$o.At + 1] - 4); $k = $at; while ($k -lt $Pitch.Length - 1 -and $k -lt $at + 40 -and $Pitch[$k] -lt 120) { $k++ }; if ($Pitch[$k] -lt 120) { continue }
        for ($t = $from; $t -lt $to; $t++) { if ($Pitch[$t] -lt 120) { $Pitch[$t] = $Pitch[$k] * (0.97 + 0.03 * ($t - $from) / [double][Math]::Max(1, $k - $from)) }; $Energy[$t] = [Math]::Max($Energy[$t], [Math]::Min(7.5, 3.0 + 2.2 * ($t - $from))) }
    }
}
# A word that is a whole answer comes down at its end: "Okay." The melody is a mean over many places and left it level, 234 to 217 Hz where the
# original goes from 252 to 122. Only where nothing is said after it by the same voice, and never in a question.
function Set-StudentLoneFalls($Contexts, [string] $Phones, [int[]] $Durations, [float[]] $Pitch, [double] $To = 0.58) {
    for ($w = 0; $w -lt $Contexts.Words.Count; $w++) {
        if (!($Contexts.Types[$w] -band 4096)) { continue }; $i = $Contexts.To[$w]; $rest = $Phones.Substring($i + 1); if ($rest -cnotmatch '^ ?[.!] ?("|\u201D|$)') { continue }
        $v = $Phones.LastIndexOfAny([char[]]'AIOWYaeiouæɑɐɒɔəɚɛɜɪʊʌᵻ', $i); if ($v -lt $Contexts.From[$w]) { continue }
        $at = 2 * $Durations[0]; for ($k = 0; $k -lt $v; $k++) { $at += 2 * $Durations[$k + 1] }; $end = $at; for ($k = $v; $k -le $i; $k++) { $end += 2 * $Durations[$k + 1] }
        $from = [Math]::Max(0, $at - 5) + [int](0.25 * ($end - $at)); $end -= 5; if ($end - $from -lt 4) { continue }
        # It stays down through the silence after it, up to where the next sound is heard.
        $stop = $end; for ($k = $i + 1; $k -lt $Phones.Length -and ' .!"'.IndexOf($Phones[$k]) + [int]($Phones[$k] -eq [char]0x201D) -ge 0; $k++) { $stop += 2 * $Durations[$k + 1] }; if ($k -ge $Phones.Length) { $stop = $Pitch.Length }
        for ($t = $from; $t -lt [Math]::Min($Pitch.Length, $stop); $t++) { if ($Pitch[$t] -ge 40) { $x = [Math]::Min(1.0, ($t - $from) / [double]($end - $from)); $Pitch[$t] = $Pitch[$t] * [Math]::Pow($To, $x * $x * (3 - 2 * $x)) } }
    }
}
# The shapes and odds of student/lone-replies.txt.
class StudentLoneReplies {
    [System.Collections.Generic.List[string]] $Names = [System.Collections.Generic.List[string]]::new()
    [System.Collections.Generic.List[double[]]] $Shapes = [System.Collections.Generic.List[double[]]]::new()
    [System.Collections.Generic.Dictionary[string, double[]]] $Kinds = [System.Collections.Generic.Dictionary[string, double[]]]::new([System.StringComparer]::Ordinal)
    [System.Collections.Generic.Dictionary[string, string]] $Words = [System.Collections.Generic.Dictionary[string, string]]::new([System.StringComparer]::Ordinal)
    StudentLoneReplies([string] $text) {
        foreach ($line in $text.Split([char]10)) {
            if ($line.Length -eq 0 -or $line[0] -eq [char]'#') { continue }; $sides = $line.Split(' : '); $part = $sides[0].Split([char]' ')
            $numbers = [double[]]@(foreach ($x in $part[2..($part.Length - 1)]) { [double] $v = 0; if ([double]::TryParse($x, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$v)) { $v } })
            if ($part[0] -ceq 'shape') { $this.Names.Add($part[1]); $this.Shapes.Add($numbers) } else { $this.Kinds[$part[1]] = $numbers; if ($sides.Length -gt 1) { foreach ($w in $sides[1].Split([char]' ')) { $this.Words[$w] = $part[1] } } }
        }
    }
    [string] KindOf([string] $word) { $found = 'other'; $null = $this.Words.TryGetValue($word.ToLowerInvariant(), [ref]$found); if (!$found) { $found = 'other' }; return $found }
}
# "Okay." used to drop 9 semitones every time. In 1,890 replies of one word from recorded conversations the usual one moves 2, a third of them stay
# level, and one person says the same word in three or more ways. So the shape, the length and the height are drawn, with odds by the kind of reply:
# agreeing, refusing, surprised, doubting, giving in. A word nobody listed gets everybody's odds.
function Set-StudentLoneTime([StudentLoneReplies] $Table, $Contexts, [string] $Phones, [int[]] $Durations, $Reading) {
    for ($w = 0; $w -lt $Contexts.Words.Count; $w++) {
        if (!($Contexts.Types[$w] -band 4096)) { continue }; $i = $Contexts.To[$w]; if ($Phones.Substring($i + 1) -cnotmatch '^ ?[.!] ?("|\u201D|$)') { continue }
        $v = $Phones.LastIndexOfAny([char[]]'AIOWYaeiouæɑɐɒɔəɚɛɜɪʊʌᵻ', $i); if ($v -lt $Contexts.From[$w]) { continue }
        $kind = $Table.Kinds[$Table.KindOf($Contexts.Words[$w])]; $all = 0; for ($k = $Contexts.From[$w]; $k -le $v; $k++) { $all += $Durations[$k + 1] }; $ratio = 0.15 + 0.85 * ($kind[6] + ($kind[7] - $kind[6]) * $Reading.Draw($Contexts.From[$w], 42))
        $Durations[$v + 1] = [Math]::Max(3, $Durations[$v + 1] + [int][Math]::Round(($ratio - 1) * $all))
    }
}
function Set-StudentLoneReplies([StudentLoneReplies] $Table, $Contexts, [string] $Phones, [int[]] $Durations, [float[]] $Pitch, $Reading) {
    $vowels = [char[]]'AIOWYaeiouæɑɐɒɔəɚɛɜɪʊʌᵻ'
    for ($w = 0; $w -lt $Contexts.Words.Count; $w++) {
        if (!($Contexts.Types[$w] -band 4096)) { continue }; $i = $Contexts.To[$w]; $rest = $Phones.Substring($i + 1); if ($rest -cnotmatch '^ ?[.!] ?("|\u201D|$)') { continue }; $cry = $rest.TrimStart()[0] -eq [char]'!'
        $from = $Contexts.From[$w]; $many = 0; $v = -1; for ($k = $from; $k -le $i; $k++) { if ($vowels -ccontains $Phones[$k]) { $many++; $v = $k } }; if ($v -lt 0) { continue }
        # A long word carries the shape from its stress on, a short one as a whole.
        $open = $from; if ($many -gt 2) { $open = [Math]::Max($from, $Phones.IndexOf([char]0x2C8, $from, $i - $from + 1)) }
        $at = [Math]::Max(0, 2 * $Durations[0] - 5); $begin = 0; $end = 0; for ($k = 0; $k -lt $Phones.Length; $k++) { if ($k -eq $open) { $begin = $at }; $at += 2 * $Durations[$k + 1]; if ($k -eq $i) { $end = $at; break } }; $stop = $end; for ($k = $i + 1; $k -lt $Phones.Length -and ' .!"'.IndexOf($Phones[$k]) + [int]($Phones[$k] -eq [char]0x201D) -ge 0; $k++) { $stop += 2 * $Durations[$k + 1] }; if ($k -ge $Phones.Length) { $stop = $Pitch.Length }
        $name = $Table.KindOf($Contexts.Words[$w]); $kind = $Table.Kinds[$name]; $draw = $Reading.Draw($from, 41); $pick = 0; while ($pick -lt 5 -and $draw -gt $kind[$pick]) { $draw -= $kind[$pick]; $pick++ }; $shape = $Table.Shapes[$pick]
        $size = ($cry ? 1.8 : 1.0) + 1.2 * $Reading.Draw($from, 43); $height = ($cry ? 3.0 : 0.8) + 0.5 * $kind[8] * (2.0 * $Reading.Draw($from, 44) - 1.0); $Reading.Notes.Add(('{0}.{1} {2} {3} {4}, {5:n1} times, {6:n1} semitones up' -f $Reading.Sentence, $from, $name, $Contexts.Words[$w], $Table.Names[$pick], $size, $height))
        for ($t = $begin; $t -lt [Math]::Min($Pitch.Length, $stop); $t++) {
            if ($Pitch[$t] -lt 40) { continue }; $x = 8.0 * [Math]::Min(1.0, ($t - $begin) / [double][Math]::Max(1, $end - $begin - 1)); $k = [Math]::Min(7, [int][Math]::Floor($x)); $Pitch[$t] = 196.7 * [Math]::Pow(2, ($height + $size * ($shape[$k] + ($shape[$k + 1] - $shape[$k]) * ($x - $k))) / 12.0)
        }
    }
}
# The er of earth is one sound in people, colored by the r from its start, and two signs here, ɜ and ɹ. Heart gives them about the same time. Time added
# to the vowel alone, for a turn or for leaning on it, made "er-yrth" of it: 175 and 75 ms. So the two share it.
function Set-StudentErTime([string] $Phones, [int[]] $Durations) {
    for ($i = 0; $i + 1 -lt $Phones.Length; $i++) { if ($Phones[$i] -ceq [char]'ɜ' -and $Phones[$i + 1] -ceq [char]'ɹ' -and $Durations[$i + 1] -gt $Durations[$i + 2] + 1) { $all = $Durations[$i + 1] + $Durations[$i + 2]; $Durations[$i + 1] = [int][Math]::Floor($all / 2.0); $Durations[$i + 2] = $all - $Durations[$i + 1] } }
}
# A question that does not rise is still heard as one. Readers say it 2 to 3 semitones over what they tell, and its last word does not come down all the way.
function Set-StudentAskingHeight([object[]] $Questions, [string] $Phones, [int[]] $Durations, [float[]] $Pitch, $Reading) {
    foreach ($q in $Questions) {
        if ($q.Ends -cne 'Falls') { continue }; $open = [Math]::Min($q.From, $q.To); while ($open -gt 0 -and '.!?'.IndexOf($Phones[$open - 1]) -lt 0) { $open-- }
        $up = $Reading ? 0.8 + 1.4 * $Reading.Draw($q.From, 28) : 1.5; $at = [Math]::Max(0, 2 * $Durations[0] - 5); $from = 0; $last = 0; $end = 0; for ($i = 0; $i -le $q.To; $i++) { if ($i -eq $open) { $from = $at }; if ($i -eq $q.From) { $last = $at }; $at += 2 * $Durations[$i + 1] }; $end = [Math]::Min($Pitch.Length, $at)
        for ($t = $from; $t -lt $end; $t++) { if ($Pitch[$t] -lt 60) { continue }; $under = 12.0 * [Math]::Log2(196.7 / $Pitch[$t]); $add = $up * [Math]::Min(1.0, ($t - $from + 1) / 6.0); if ($t -ge $last -and $under -gt 0) { $add += 0.25 * $under }; $Pitch[$t] *= [Math]::Pow(2, $add / 12.0) }
    }
}
# A tag that only rounds a phrase off belongs to it: a bird or something. The stop before it is let go at once.
function Set-StudentTagTime($Contexts, [string] $Phones, [int[]] $Durations) {
    for ($w = 1; $w + 1 -lt $Contexts.Words.Count; $w++) {
        if ($Contexts.Words[$w].ToLowerInvariant() -cne 'or' -or $Contexts.Words[$w + 1].ToLowerInvariant() -cnotin 'something', 'anything', 'whatever', 'so', 'other' -or $Phones.Substring($Contexts.To[$w - 1] + 1, $Contexts.From[$w] - $Contexts.To[$w - 1] - 1).Trim()) { continue }
        for ($i = $Contexts.To[$w - 1] + 1; $i -lt $Contexts.From[$w]; $i++) { $Durations[$i + 1] = [Math]::Min(1, $Durations[$i + 1]) }; for ($i = $Contexts.To[$w - 1]; $i -gt $Contexts.From[$w - 1] -and 'ptkbdg'.IndexOf($Phones[$i]) -ge 0; $i--) { $Durations[$i + 1] = 1 }
    }
}

# How long the voice rests between words, in ticks of 25 ms, where its timing tables are too short. They were learned from single
# sentences, so they pass over the end of one inside a passage. A turn between speakers rests longest. Phones is what the front
# end asked for, one symbol for each spoken one, so a dash still counts as a dash here. The rest goes on the mark that asks for
# it, which is quiet. The space before a word is not: the voice is already on its way into that word, and time put there holds
# the start of it. StudentHesitation does that on purpose.
# A quotation that runs on into who said it is one phrase with it, so there the voice only takes a breath. Among 2,700 such places in
# LibriTTS-R readers pause 30 to 90 ms after a comma and 130 to 180 ms after ! or ? (the middle one), against 190 to 330 ms elsewhere.
function Set-StudentRests([string] $Phones, [int[]] $Durations, $Contexts) {
    $marks = " .,!?;:$([char]34)$([char]0x201C)$([char]0x201D)$([char]0x2014)$([char]0x2026)()"; $i = 0
    while ($i -lt $Phones.Length) {
        if ($marks.IndexOf($Phones[$i]) -lt 0) { $i++; continue }
        $j = $i; $end = $false; $quote = $false; $break = $false; $rest = 0; $at = -1; $rank = 0
        while ($j -lt $Phones.Length -and $marks.IndexOf($Phones[$j]) -ge 0) {
            $c = [int]$Phones[$j]; $asks = 1; if ($c -in 33, 46, 63) { $end = $true; $asks = 4 } elseif ($c -in 34, 0x201C, 0x201D) { $quote = $true } elseif ($c -in 0x2014, 0x2026, 58, 59) { $break = $true; $asks = 3 } elseif ($c -eq 44) { $asks = 2 } elseif ($c -eq 32) { $asks = 0 }
            $rest += $Durations[$j + 1]; if ($asks -gt $rank) { $at = $j; $rank = $asks }; $j++
        }
        if ($Contexts) { $w = [Array]::IndexOf($Contexts.To, $i - 1); if ($w -ge 0 -and ($Contexts.Types[$w] -band 128)) {
            $most = $end ? 6 : 4; while ($rest -gt $most) { $big = $i; for ($k = $i; $k -lt $j; $k++) { if ($Durations[$k + 1] -gt $Durations[$big + 1]) { $big = $k } }; if ($Durations[$big + 1] -le 1) { break }; $Durations[$big + 1]--; $rest-- }; $i = $j; continue
        } }
        $least = $end ? ($quote ? 26 : 18) : $break ? 12 : $quote ? 10 : 0
        if ($i -gt 0 -and $j -lt $Phones.Length -and $rest -lt $least) { $Durations[$at + 1] += $least - $rest }
        $i = $j
    }
}

# How a question ends. One that asks for yes or no turns up at the end: "Is it safe?", "You left it there?", "No?". One that asks
# for something else, or offers a choice, falls like a statement: "Where is it?", "Is it red or blue?". The voice's own tables
# hardly tell a question from a statement, so this is a rule and not a reading of them. It needs the sentence and no more.
class StudentQuestion {
    StudentQuestion() {}
    [string] $Text            # its words
    [string] $Ends            # Rises or Falls
    [string] $Because
    [int] $From = -1          # the last stressed sound, where the turn begins, and the sound it ends on, counted in phones
    [int] $To = -1
    [int] $Lead = -1          # the word that carries the sense, counted in words, and the first word of the question
    [int] $Open = -1
    [double[]] $Shape         # how it is said, chosen by StudentQuestionEndings
}
function Find-StudentQuestions($Read) {
    $phones = [string]$Read.KokoroPhones; $from = 0; $inside = $false; $since = 0; $clause = 0
    $asks = 'what where when why who whom whose which how'.Split(' '); $yes = 'is are am was were do does did can could will would shall should may might must have has had isn''t aren''t wasn''t weren''t don''t doesn''t didn''t can''t couldn''t won''t wouldn''t shan''t shouldn''t mightn''t mustn''t haven''t hasn''t hadn''t ain''t'.Split(' '); $lead = 'and but so then well oh now or for yet because tell me please no yes'.Split(' '); $small = 'to in at from by with of on about'.Split(' ')
    # What is said and what is told are two sentences, even in one: "Do you know," said Alice, "the way out?" asks what Alice asks.
    $told = [Collections.Generic.List[object]]::new(); $quoted = [Collections.Generic.List[object]]::new()
    $tokens = @($Read.Tokens.Where({ $_.Pron -and [string]$_.Word -cmatch '[\p{L}\p{N}]' }))
    for ($k = 0; $k -le $tokens.Count; $k++) {
        $at = $k -lt $tokens.Count ? $phones.IndexOf([string]$tokens[$k].Pron, $from, [StringComparison]::Ordinal) : $phones.Length; if ($at -lt 0) { continue }; $new = $false; $end = $false; $ended = $inside
        for ($i = $from; $i -lt $at; $i++) {
            $c = [int]$phones[$i]; if ($c -in 44, 59, 58, 0x2014) { $new = $true }; if ($c -in 33, 46, 0x2026) { $end = $true; $ended = $inside }
            if ($c -eq 63) {
                $end = $true; $ended = $inside; $said = $inside -and $quoted.Count ? $quoted : $told; if (!$said.Count) { continue }
                $word = { param($n) if ($n -lt $said.Count) { $said[$n].Word } }; $ask = { param($n) $w = & $word $n; if ($w) { $w = $w -creplace "'(s|re|d|ll|ve)$", ''; if ($w -cin $asks) { $w } } }
                $q = [StudentQuestion]@{ Text = $said.Word -join ' ' }; $n = 0; while ($n -lt $said.Count - 1 -and $said[$n].Word -cin $lead) { $n++ }; $starts = @($n) + @(for ($m = $n + 1; $m -lt $said.Count; $m++) { if ($said[$m].Opens) { $m } }); $tag = $starts[-1]
                $or = $false; for ($m = $n + 1; $m -lt $said.Count - 1; $m++) { if ($said[$m].Word -ceq 'or') { $or = $true } }
                $what = $null; foreach ($m in $starts) { while ($m -lt $said.Count - 1 -and $said[$m].Word -cin $lead) { $m++ }; $what = (& $ask $m) ?? ($said[$m].Word -cin $small ? (& $ask ($m + 1)) : (& $word $m) -ceq 'i' -and (& $word ($m + 1)) -ceq 'wonder' ? (& $ask ($m + 2)) : $null); if ($what) { break } }
                if ($tag -gt $n -and $said[$tag].Word -cin $yes) { $q.Ends = 'Rises'; $q.Because = "ends on '$($said[$tag].Word)'" }
                elseif ($or) { $q.Ends = 'Falls'; $q.Because = 'offers a choice' }
                elseif ($said[$n].Word -cin $yes) { $q.Ends = 'Rises'; $q.Because = "opens with '$($said[$n].Word)'" }
                elseif ($what) { $q.Ends = 'Falls'; $q.Because = "asks '$what'" }
                else { $q.Ends = 'Rises'; $q.Because = 'a statement with a question mark' }
                $least = [Math]::Max($since, $clause); $q.To = $from - 1; $q.From = [Math]::Max($least, $phones.LastIndexOf([char]0x2C8, $from - 1, $from - $since)); $q
            }
            if ($c -in 0x201C, 0x201D, 34) { $inside = $c -eq 0x201C -or ($c -eq 34 -and !$inside) }
        }
        if ($end) { $quoted.Clear(); if (!$ended) { $told.Clear() }; $since = $at; $clause = $at }
        if ($k -eq $tokens.Count) { break }; if ($new) { $clause = $at }
        $list = $inside ? $quoted : $told; $list.Add([pscustomobject]@{ Word = ([string]$tokens[$k].Word).Replace([char]0x2019, [char]39).ToLowerInvariant(); Opens = $new -and $list.Count -gt 0 }); $from = $at + ([string]$tokens[$k].Pron).Length
    }
}
# What a question asks for makes an end likely and not certain. Readers rise on 76 of 100 questions for a yes or no and on 37 of 100 that ask who or
# what (214 and 217 questions, both halves of the readers alike). Without a reading she does what is likelier. A statement with a question mark
# always rises here, since nothing else in it asks.
# How questions are said is learned and not ruled: student/question-endings.txt holds 299 real ones by readers and those a listener called good. A new
# question goes with the ones it is near to, in kind, length and in how much follows the word that carries the sense, and one of them is drawn. So
# rising or falling, how far, from where and how high it lies are one choice, and they cannot undo each other. On readers it never heard it came
# nearer than the rules it replaced, by 3 sigma: 8.3 against 9.2 on 176 questions. What a listener says of a line goes in student/heard.tsv, and the learner weighs it there.
class StudentQuestionEndings {
    [double[]] $Near
    [System.Collections.Generic.List[string]] $Kind = [System.Collections.Generic.List[string]]::new()
    [System.Collections.Generic.List[double[]]] $Row = [System.Collections.Generic.List[double[]]]::new()      # words, words after, how well it is liked, six places
    StudentQuestionEndings([string] $text) {
        $en = [System.Globalization.CultureInfo]::InvariantCulture
        foreach ($line in $text.Split([char]10)) {
            if ($line.Length -eq 0 -or $line[0] -eq [char]'#') { continue }; $part = $line.Split([char]' '); $v = [double[]]::new($part.Length - 1); for ([int] $i = 1; $i -lt $part.Length; $i++) { $v[$i - 1] = [double]::Parse($part[$i], $en) }
            if ($part[0] -ceq 'near') { $this.Near = $v } else { $this.Kind.Add($part[0]); $this.Row.Add($v) }
        }
    }
    [double[]] Weigh([string] $kind, [int] $words, [int] $after) {
        [double[]] $weight = [double[]]::new($this.Row.Count); [double] $all = 0; [double] $long = [Math]::Log([Math]::Max(1, $words)); [int] $few = [Math]::Min(3, $after)
        for ([int] $i = 0; $i -lt $weight.Length; $i++) {
            [double[]] $r = $this.Row[$i]; [double] $a = [Math]::Log($r[0]) - $long; [double] $b = $r[1] - $few; [double] $far = $this.Near[1] * $a * $a + $this.Near[2] * $b * $b; if ($this.Kind[$i] -cne $kind) { $far += $this.Near[0] }
            $weight[$i] = $r[2] * [Math]::Exp(-$far); $all += $weight[$i]
        }
        for ([int] $i = 0; $i -lt $weight.Length; $i++) { $weight[$i] /= $all }
        return $weight
    }
    [int] Choose([string] $kind, [int] $words, [int] $after, [double] $draw) {
        [double[]] $weight = $this.Weigh($kind, $words, $after); [double] $left = $draw; for ([int] $i = 0; $i -lt $weight.Length; $i++) { $left -= $weight[$i]; if ($left -le 0) { return $i } }
        return $weight.Length - 1
    }
    # What they do on the whole, for a line said without a reading, where nothing is drawn.
    [double[]] Middle([string] $kind, [int] $words, [int] $after) {
        [double[]] $weight = $this.Weigh($kind, $words, $after); [double[]] $sum = [double[]]::new(6)
        for ([int] $i = 0; $i -lt $weight.Length; $i++) { for ([int] $k = 0; $k -lt 6; $k++) { $sum[$k] += $weight[$i] * $this.Row[$i][$k + 3] } }
        return $sum
    }
}
function Set-StudentQuestionShapes([object[]] $Questions, [StudentQuestionEndings] $Table, $Contexts, [string] $Phones, $Reading) {
    $weak = [string[]]'it him her them me you us he she they we i to of for at in on with is are was were do does did be been have has had and or that this there here then a an the by from my his your our its as so but if than up out off sir now one'.Split(' ')
    foreach ($q in $Questions) {
        if ($q.Because -ceq 'offers a choice') { continue }; $open = $q.From; while ($open -gt 0 -and '.!?'.IndexOf($Phones[$open - 1]) -lt 0) { $open-- }
        $z = $Contexts.Words.Count - 1; while ($z -ge 0 -and $Contexts.To[$z] -gt $q.To) { $z-- }; $first = $z; while ($first -gt 0 -and $Contexts.From[$first - 1] -ge $open) { $first-- }; if ($z -lt 0) { continue }
        $w = $z; while ($w -gt $first -and $Contexts.Words[$w].ToLowerInvariant() -cin $weak) { $w-- }; if ($Contexts.Words[$w].ToLowerInvariant() -cin $weak) { $w = $z }
        $n = $z - $first + 1; $kind = $q.Because -clike 'ends on*' ? 'tag' : $q.Because -clike 'opens with*' ? 'yesno' : $q.Because -clike 'asks *' ? 'wh' : $n -le 2 ? 'short' : 'statement'
        $pick = $Reading ? $Table.Choose($kind, $n, $z - $w, $Reading.Draw($q.From, 20)) : -1; $q.Lead = $w; $q.Open = $first; $q.Shape = $Reading ? [double[]]$Table.Row[$pick][3..8] : $Table.Middle($kind, $n, $z - $w); $s = $q.Shape
        $q.Ends = $s[5] -gt 0 -and $s[5] - [Math]::Min($s[2], [Math]::Min($s[3], $s[4])) -gt 2.5 ? 'Rises' : 'Falls'; $q.Because += ($Reading ? ", and is said like number $pick" : ", and is said as they mostly are")
        if ($Reading) { $Reading.Notes.Add(('{0}.{1} {2} question of {3}, {4} after {5}: like number {6}, {7}' -f $Reading.Sentence, $q.From, $kind, $n, ($z - $w), $Contexts.Words[$w], $pick, ($q.Shape.ForEach({ $_.ToString('0.0') }) -join ' '))) }
    }
}
# Where the voice in the last sound is over. The last sound is given the time in which the voice dies away, 300 ms and more. Held up through all of it,
# "calculator" ended in a second er and "thirds" in a buzz. So a rise is over 50 ms after the voice would have faded by itself, and sooner after the last
# vowel: an r gets 125 ms of it, a hum 75, a z or a d 25.
function Get-StudentQuestionStop([string] $Phones, [int[]] $Starts, [float[]] $Energy, [int] $Last, [int] $To) {
    $stop = $Starts[$To + 1]; for ($t = $Starts[$Last] + 6; $t -lt $stop; $t++) { if ($Energy[$t] -lt 3.5) { $stop = $t + 4; break } }
    if ($Last -lt $To) { $next = $Phones[$Last + 1]; $stop = [Math]::Min($stop, $Starts[$Last + 1] + ($next -ceq [char]'ɹ' ? ($Last + 1 -eq $To ? 10 : 24) : 'mnŋl'.IndexOf($next) -ge 0 ? 6 : 'zvdðbɡʒʤ'.IndexOf($next) -ge 0 ? 2 : 0)) }
    [Math]::Min($Starts[$To + 1], [Math]::Max($stop, $Starts[$Last] + 6))
}
# Says a question as its shape has it. What comes before the word that carries the sense keeps its own melody and is moved to the height of the shape.
function Set-StudentQuestionVoice([object[]] $Questions, $Contexts, [string] $Phones, [int[]] $Durations, [float[]] $Pitch, [float[]] $Energy) {
    $vowels = [char[]]'AIOWYaeiouæɑɐɒɔəɚɛɜɪʊʌᵻ'; $starts = [int[]]::new($Phones.Length + 1); $sum = [Math]::Max(0, 2 * $Durations[0] - 5); for ($i = 0; $i -lt $Phones.Length; $i++) { $starts[$i] = $sum; $sum += 2 * $Durations[$i + 1] }; $starts[$Phones.Length] = $sum
    foreach ($q in $Questions) {
        if (!$q.Shape) { continue }; $s = $q.Shape; $begin = $starts[$Contexts.From[$q.Open]]; $lead = $starts[$Contexts.From[$q.Lead]]
        $mark = $Phones.IndexOf([char]0x2C8, $Contexts.From[$q.Lead], $Contexts.To[$q.Lead] - $Contexts.From[$q.Lead] + 1); $v = $Phones.IndexOfAny($vowels, [Math]::Max($mark, $Contexts.From[$q.Lead])); if ($v -lt 0 -or $v -gt $q.To) { continue }
        $last = [Math]::Max($v, $Phones.LastIndexOfAny($vowels, $q.To)); $stop = [Math]::Min($Pitch.Length, (Get-StudentQuestionStop $Phones $starts $Energy $last $q.To)); $rises = $q.Ends -ceq 'Rises'
        $total = 0.0; $n = 0; for ($t = $begin; $t -lt $lead; $t++) { if ($Pitch[$t] -ge 60) { $total += [Math]::Log2($Pitch[$t]); $n++ } }; $middle = $n ? $total / $n : 0.0
        $on = 0.5 * ($starts[$v] + $starts[$v + 1]); $rest = [Math]::Max(3.0, $stop - 3 - $on); $at = [double[]]@([Math]::Max($begin, $lead - 7), $on, ($on + 0.25 * $rest), ($on + 0.55 * $rest), ($on + $rest)); if ($at[0] -ge $on - 2) { $at[0] = $on - 2 }
        $loud = [Math]::Min(7.0, [Math]::Max(5.5, $Energy[[int]$on])); $final = $starts[$last]
        for ($t = $begin; $t -lt [Math]::Min($Pitch.Length, $starts[$q.To + 1]); $t++) {
            if ($t -ge $stop) { if ($Pitch[$t] -ge 40) { $Pitch[$t] = 196.7 * [Math]::Pow(2, $s[5] / 12.0) }; if ($rises) { $Energy[$t] = [Math]::Min($Energy[$t], [Math]::Max(-9.0, 3 - 1.2 * ($t - $stop + 1))) }; continue }
            if ($rises -and $t -ge $final -and $Pitch[$t] -ge 40) { $Energy[$t] = [Math]::Max($Energy[$t], $t -ge $stop - 2 ? 3 : $loud - 1.5 * ($t - $final) / [double][Math]::Max(1, $stop - $final)) }
            if ($Pitch[$t] -lt 60) { continue }
            $own = $n ? 12.0 * ([Math]::Log2($Pitch[$t]) - $middle) + $s[0] : $s[1]; if ($t -lt $at[0]) { $want = $own } else {
                $k = 0; while ($k -lt 3 -and $t -gt $at[$k + 1]) { $k++ }; $x = [Math]::Max(0.0, [Math]::Min(1.0, ($t - $at[$k]) / [Math]::Max(0.5, $at[$k + 1] - $at[$k]))); $want = $s[$k + 1] + ($s[$k + 2] - $s[$k + 1]) * (0.5 * $x + 0.5 * $x * $x * (3.0 - 2.0 * $x))
                if ($t -lt $at[0] + 6 -and $t -lt $lead) { $in = ($t - $at[0] + 1) / 7.0; $want = (1 - $in) * $own + $in * $want }
            }
            $Pitch[$t] = 196.7 * [Math]::Pow(2, $want / 12.0)
        }
    }
}
function Set-StudentQuestionEnds([object[]] $Questions, $Reading) {
    if (!$Reading) { return }
    foreach ($q in $Questions) {
        $draw = $Reading.Draw($q.From, 20)
        if ($q.Because -clike 'opens with*' -and $draw -lt 0.24) { $q.Ends = 'Falls'; $q.Because += ', and falls as 24 in 100 do' } elseif ($q.Because -clike 'asks *' -and $draw -lt 0.37) { $q.Ends = 'Rises'; $q.Because += ', and rises as 37 in 100 do' }
    }
}
# [Math]::Min(1, 0.4) is 0 here: a whole number beside a fraction makes both whole. The rise was one jump until 1 was written 1.0.
# A short last vowel gets the time a turn needs: 300 ms.
function Set-StudentTurnTime([object[]] $Questions, [string] $Phones, [int[]] $Durations, [int] $Least = 12) {
    foreach ($q in $Questions) {
        if ($q.Ends -cne 'Rises') { continue }; $have = 0; $vowel = -1
        for ($i = $q.From; $i -le $q.To; $i++) { if ('ptkfθsʃʧh '.IndexOf($Phones[$i]) -lt 0) { $have += $Durations[$i + 1] }; if ('AIOWYaeiouæɑɐɒɔəɚɛɜɪʊʌᵻ'.IndexOf($Phones[$i]) -ge 0) { $vowel = $i } }
        if ($vowel -ge 0 -and $have -lt $Least) { $Durations[$vowel + 1] += $Least - $have }
    }
}

# Turns the pitch up in a rising question. The turn hangs on the last word that carries the sense, not on the last word: "Was there ANYthing in
# there?" Its stressed sound is low, and what follows it is up as a whole and about level, with a little more at the very end. 180 rises in
# readers: the stressed vowel lies at -1.1 semitones when one word follows, that word at 3.4, both halves of the readers alike.
# With nothing after it the climb has to fit in that one word, or begin before it. By ear it often begins before: a slow ramp from one or two words
# back. Of the readers' rises some climb evenly, faster and faster, and some go up early and stay. So the contour is drawn: Ramps, Climbs, Settles,
# and Dips for a question that asks who or what. Readers end 7 over their sentence. By ear 9 was too much and 5 to 7 good, so these end 3.5 to 6.5
# over it. The voice normally fades here, and a turn in a faded voice is not heard, so the level is held to the end as well.
# Set-StudentTurnTime gives a short last vowel the time a turn needs. Uptalk is another speaker's manner, heard in her by accident as a Californian
# one and kept: the ramp begins two words back, or all that follows the stress stays up, and the last sound is held up loud and drawn out. Without a reading there is no drawing: Level with words after, else Climbs.
function Set-StudentRises([object[]] $Questions, [string] $Phones, [int[]] $Durations, [float[]] $Pitch, [float[]] $Energy, $Contexts = $null, $Reading = $null, [bool] $Uptalk = $false) {
    $vowels = [char[]]'AIOWYaeiouæɑɐɒɔəɚɛɜɪʊʌᵻ'; $weak = 'in', 'on', 'at', 'to', 'for', 'of', 'with', 'by', 'from', 'here', 'there', 'now', 'then', 'one', 'it', 'you', 'me', 'him', 'her', 'them', 'us', 'this', 'that', 'so', 'up', 'out', 'though', 'again', 'too', 'yet'
    $starts = [int[]]::new($Phones.Length + 1); $sum = [Math]::Max(0, 2 * $Durations[0] - 5); for ($i = 0; $i -lt $Phones.Length; $i++) { $starts[$i] = $sum; $sum += 2 * $Durations[$i + 1] }; $starts[$Phones.Length] = $sum
    foreach ($q in $Questions) {
        if ($q.Ends -cne 'Rises') { continue }
        $open = $q.From; while ($open -gt 0 -and '.!?'.IndexOf($Phones[$open - 1]) -lt 0) { $open-- }; $total = 0.0; $n = 0; for ($t = $starts[$open]; $t -lt $starts[$q.To + 1]; $t++) { if ($Pitch[$t] -gt 120) { $total += $Pitch[$t]; $n++ } }; if (!$n) { continue }; $level = $total / $n
        # Where the turn hangs: the last stressed word that is not one of the small ones, and how many words come after it and before it.
        $from = $q.From; $after = 0; $back = 0; $w = -1
        if ($Contexts) {
            $z = $Contexts.Words.Count - 1; while ($z -ge 0 -and $Contexts.To[$z] -gt $q.To) { $z-- }; $w = $z
            while ($w -ge 0 -and $Contexts.From[$w] -ge $open -and ($Contexts.Words[$w].ToLowerInvariant() -cin $weak -or ($Contexts.Types[$w] -band [int][StudentContext]::Small) -or $Phones.IndexOf([char]0x2C8, $Contexts.From[$w], $Contexts.To[$w] - $Contexts.From[$w] + 1) -lt 0)) { $w-- }
            if ($w -ge 0 -and $Contexts.From[$w] -ge $open -and $z - $w -le 4 -and $Phones.Substring($Contexts.To[$w], $q.To - $Contexts.To[$w]).IndexOfAny([char[]]',;:') -lt 0) {
                $from = $Phones.IndexOf([char]0x2C8, $Contexts.From[$w]); $after = $z - $w; for ($k = $w - 1; $k -ge 0 -and $Contexts.From[$k] -ge $open -and $Phones.Substring($Contexts.To[$k], $Contexts.From[$k + 1] - $Contexts.To[$k]).IndexOfAny([char[]]',;:') -lt 0; $k--) { $back++ }
            } else { $w = -1 }
        }
        $last = [Math]::Max($from, $Phones.LastIndexOfAny($vowels, $q.To)); $stop = Get-StudentQuestionStop $Phones $starts $Energy $last $q.To; if ($Uptalk) { $stop = $starts[$q.To + 1] }
        $draw = { param($kind, [double] $low, [double] $high) $low + ($high - $low) * ($Reading ? $Reading.Draw($q.From, $kind) : 0.5) }; $asks = $q.Because -clike 'asks *'; $pick = $Reading ? $Reading.Draw($q.From, 25) : 0.6
        $many = $Phones.LastIndexOfAny($vowels, $q.To) -gt $Phones.IndexOfAny($vowels, $from); $name = $after ? 'Level' : $Uptalk -and $back ? 'Ramps' : $many -and $asks -and $pick -lt 0.3 ? 'Dips' : $back -and (!$many -or $pick -lt 0.55) ? 'Ramps' : $pick -lt 0.8 ? 'Climbs' : 'Settles'
        $high = $Uptalk ? (& $draw 22 3.7 5.8) : $back -or $after ? (& $draw 22 3.5 6.5) : (& $draw 22 2.5 5.0); $low = & $draw 21 -2.5 -0.5; $begin = $from
        # The contour, as places from 0 to 1 and semitones against the sentence.
        $line = switch ($name) {
            'Climbs' { , @(@(0.0, ($low + 0.6)), @(0.25, $low), @(0.5, ($low + 0.17 * ($high - $low))), @(0.75, ($low + 0.55 * ($high - $low))), @(1.0, $high)) }
            'Settles' { , @(@(0.0, $low), @(0.15, $low), @(0.5, ($low + 0.62 * ($high - $low))), @(0.75, $high), @(1.0, $high)) }
            'Dips' { , @(@(0.0, ($low + 5.0)), @(0.2, ($low + 5.0)), @(0.55, ($low - 1.5)), @(0.7, ($low - 1.0)), @(1.0, ($high - 1.5))) }
            'Ramps' { $begin = $Contexts.From[$w - ($back -ge 2 -and ($Uptalk -or ($Reading -and $Reading.Draw($q.From, 26) -lt 0.5)) ? 2 : 1)]; , @(@(0.0, ($low + 0.5)), @(1.0, $high)) }
            'Level' {
                # Up by the first word after, level from there, and a little more in the last vowel.
                $span = [double][Math]::Max(1, $stop - $starts[$from]); $one = ($starts[$Contexts.From[$w + 1]] - $starts[$from]) / $span; $end = [Math]::Max($one + 0.05, ($starts[[Math]::Max($last, $from)] - $starts[$from]) / $span); $flat = $high - (& $draw 27 0.8 2.0)
                , @(@(0.0, $low), @((0.4 * $one), $low), @([Math]::Min(0.95, $one + 0.04), $flat), @([Math]::Min(0.97, $end + 0.02), $flat), @(1.0, $high))
            }
        }
        if ($Reading) { $Reading.Notes.Add(('{0}.{1} question {2} from {3:n1} to {4:n1} semitones' -f $Reading.Sentence, $q.From, $name.ToLowerInvariant(), $low, $high)) }
        $voiced = [Collections.Generic.List[int]]::new(); for ($i = $begin; $i -le $q.To; $i++) { if ('ptkfθsʃʧh .,'.IndexOf($Phones[$i]) -lt 0) { for ($t = $starts[$i]; $t -lt $starts[$i + 1] -and $t -lt $stop; $t++) { if ($t -lt $Pitch.Length) { $voiced.Add($t) } } } }
        if ($voiced.Count -lt 2) { continue }; $long = [double][Math]::Max(1, $voiced[-1] - $voiced[0]); $most = $low + 0.2 * $long; if (!$Uptalk -and $high -gt $most) { foreach ($at in $line) { if ($at[1] -gt $low) { $at[1] = $low + ($at[1] - $low) * [Math]::Max(3.0, $most - $low) / ($high - $low) } } }; $soft = $name -ceq 'Ramps' ? 0.35 * $long : 5.0; $loud = [Math]::Min(7.0, [Math]::Max(5.5, $Energy[$voiced[0]])); $final = $starts[[Math]::Max($last, $from)]
        foreach ($t in $voiced) {
            $x = ($t - $voiced[0]) / $long; $k = 0; while ($k -lt $line.Count - 2 -and $x -gt $line[$k + 1][0]) { $k++ }; $part = [Math]::Max(0.0, [Math]::Min(1.0, ($x - $line[$k][0]) / [Math]::Max(0.0001, $line[$k + 1][0] - $line[$k][0])))
            if ($name -cne 'Ramps') { $part = $part * $part * (3.0 - 2.0 * $part) * 0.5 + 0.5 * $part }
            $want = $level * [Math]::Pow(2, ($line[$k][1] + ($line[$k + 1][1] - $line[$k][1]) * $part) / 12.0); $in = [Math]::Min(1.0, ($t - $voiced[0] + 1) / $soft); $Pitch[$t] = (1 - $in) * $Pitch[$t] + $in * $want
            if ($t -ge $final) { $Energy[$t] = [Math]::Max($Energy[$t], $t -ge $voiced[-1] - 1 ? 3 : $loud - 1.5 * ($t - $final) / [double][Math]::Max(1, $voiced[-1] - $final)) }
        }
        for ($t = $voiced[-1] + 1; $t -lt $starts[$q.To + 1]; $t++) { if ($Pitch[$t] -ge 40) { $Pitch[$t] = $Pitch[$voiced[-1]] }; $Energy[$t] = [Math]::Min($Energy[$t], [Math]::Max(-9.0, 3 - 1.2 * ($t - $voiced[-1]))) }
        # Between two voiced places the pitch goes on, or what was left under an h would drop out of the climb and jump back.
        for ($k = 1; $k -lt $voiced.Count; $k++) { $a = $voiced[$k - 1]; $b = $voiced[$k]; for ($t = $a + 1; $t -lt $b; $t++) { if ($Pitch[$t] -ge 40) { $Pitch[$t] = $Pitch[$a] + ($Pitch[$b] - $Pitch[$a]) * ($t - $a) / ($b - $a) } } }
    }
}

# Marks that say how words belong together or are said, read before the words are. Each keeps what was written and where, so
# nothing is lost when a generator cannot use it: Used is false for a mark whose meaning no later stage takes up yet.
class StudentMark {
    [string] $Kind      # Quote, Elision, Possessive, Aside, Dash, TrailingOff, Layout, Accent, Emphasis
    [int] $At
    [int] $Length
    [string] $Written
    [string] $Given     # the text the words are read from instead, always as long as what was written
    [bool] $Used
    StudentMark([string] $kind, [int] $at, [string] $written, [string] $given, [bool] $used) {
        $this.Kind = $kind; $this.At = $at; $this.Length = $written.Length; $this.Written = $written; $this.Given = $given; $this.Used = $used
    }
}

# Finds the marks in a sentence. Known says whether the lexicon has a word. A single quotation mark is an apostrophe between
# letters, opens before a word, and closes after one while a quotation is open. Otherwise it stands for letters left out.
function Read-StudentMarks([string] $Text, [Func[string, bool]] $Known) {
    $marks = [Collections.Generic.List[StudentMark]]::new(); $open = 0; $elided = 'tis', 'twas', 'twere', 'twill', 'twould', 'em', 'til', 'cause', 'bout', 'round'
    for ($i = 0; $i -lt $Text.Length; $i++) {
        $c = [int]$Text[$i]
        if ($c -eq 91 -or $c -eq 93) { $marks.Add([StudentMark]::new('Aside', $i, [string]$Text[$i], ($c -eq 91 ? '(' : ')'), $true)); continue }
        # A dash or a trailing off stays as it is. How long a break it makes is the generator's concern, and today's makes none of its own.
        # Two hyphens are how a typewriter writes a dash. They were dropped, and two sentences ran into one.
        if ($c -eq 45 -and $i + 1 -lt $Text.Length -and [int]$Text[$i + 1] -eq 45) { $j = $i; while ($j -lt $Text.Length -and [int]$Text[$j] -eq 45) { $j++ }; $marks.Add([StudentMark]::new('Dash', $i, $Text.Substring($i, $j - $i), ([string][char]0x2014).PadRight($j - $i), $false)); $i = $j - 1; continue }
        if ($c -in 0x2013, 0x2014, 0x2015, 0x2026) { $marks.Add([StudentMark]::new(($c -eq 0x2026 ? 'TrailingOff' : 'Dash'), $i, [string]$Text[$i], ($c -eq 0x2026 ? [string]$Text[$i] : [string][char]0x2014), $false)); continue }
        if ($c -in 92, 42, 95, 0xA0, 0xFEFF) { $marks.Add([StudentMark]::new('Layout', $i, [string]$Text[$i], ' ', $true)); continue }
        if ($c -gt 127 -and [char]::IsLetter($Text[$i])) { $base = ([string]$Text[$i]).Normalize([Text.NormalizationForm]::FormD)[0]; if ([int]$base -lt 128) { $marks.Add([StudentMark]::new('Accent', $i, [string]$Text[$i], [string]$base, $true)) }; continue }
        if ($c -ne 39 -and $c -ne 0x2018 -and $c -ne 0x2019) { continue }
        $before = $i -gt 0 -and [char]::IsLetterOrDigit($Text[$i - 1]); $after = $i + 1 -lt $Text.Length -and [char]::IsLetterOrDigit($Text[$i + 1])
        if ($before -and $after) { continue }
        if ($after) {
            $j = $i + 1; while ($j -lt $Text.Length -and [char]::IsLetterOrDigit($Text[$j])) { $j++ }
            $word = $Text.Substring($i + 1, $j - $i - 1).ToLowerInvariant()
            if (($c -ne 0x2018 -and $elided -ccontains $word) -or [char]::IsDigit($Text[$i + 1])) { $marks.Add([StudentMark]::new('Elision', $i, [string]$Text[$i], ' ', $true)); continue }
            # A straight or closing mark opens a quotation only when something closes it.
            if ($c -ne 0x2018) { $closes = $false; for ($k = $j; $k -lt $Text.Length; $k++) { if (([int]$Text[$k] -eq 39 -or [int]$Text[$k] -eq 0x2019) -and ($k + 1 -eq $Text.Length -or ![char]::IsLetterOrDigit($Text[$k + 1]))) { $closes = $true; break } }; if (!$closes) { $marks.Add([StudentMark]::new('Elision', $i, [string]$Text[$i], ' ', $true)); continue } }
            $open++; $marks.Add([StudentMark]::new('Quote', $i, [string]$Text[$i], [string][char]0x201C, $true)); continue
        }
        # After an s, with a word next and another mark still to close the quotation, it is a possessive.
        $possessive = $before -and ($Text[$i - 1] -ceq [char]115 -or $Text[$i - 1] -ceq [char]83)
        if ($open -and $possessive -and $i + 2 -lt $Text.Length -and $Text[$i + 1] -ceq [char]32 -and [char]::IsLetter($Text[$i + 2])) {
            $later = $false; for ($k = $i + 2; $k -lt $Text.Length; $k++) { if (([int]$Text[$k] -eq 39 -or [int]$Text[$k] -eq 0x2019) -and ($k + 1 -eq $Text.Length -or ![char]::IsLetterOrDigit($Text[$k + 1]))) { $later = $true; break } }
        } else { $later = !$open }
        if ($open -and !$later) { $open--; $marks.Add([StudentMark]::new('Quote', $i, [string]$Text[$i], [string][char]0x201D, $true)); continue }
        # A closing mark with nothing open and no word before it ends a quotation an earlier sentence began.
        if ($before) { $marks.Add([StudentMark]::new(($possessive ? 'Possessive' : 'Elision'), $i, [string]$Text[$i], ' ', $true)) }
        else { $marks.Add([StudentMark]::new('Quote', $i, [string]$Text[$i], [string][char]0x201D, $true)) }
    }
    # Words in capitals for force. Two or more together are, when the lexicon knows one of them. One alone is when it ends in an
    # exclamation mark. Capitals that stay are initials: US after the, or first of its run, and short words nobody knows.
    $runs = [Collections.Generic.List[int[]]]::new(); $i = 0
    while ($i -lt $Text.Length) {
        if (![char]::IsLetter($Text[$i])) { if (' ,-'.IndexOf($Text[$i]) -lt 0) { $runs.Add([int[]]@()) }; $i++; continue }
        $j = $i; $capital = $true; while ($j -lt $Text.Length -and ([char]::IsLetterOrDigit($Text[$j]) -or ([int]$Text[$j] -in 39, 0x2019 -and $j + 1 -lt $Text.Length -and [char]::IsLetter($Text[$j + 1])))) { if ([char]::IsLetter($Text[$j]) -and ![char]::IsUpper($Text[$j])) { $capital = $false }; $j++ }
        $runs.Add($capital ? [int[]]@($i, $j) : [int[]]@()); $i = $j
    }
    $runs.Add([int[]]@()); $run = [Collections.Generic.List[int[]]]::new()
    foreach ($r in $runs) {
        if ($r.Length) { $run.Add($r); continue }
        $sure = 0; foreach ($x in $run) { $w = $Text.Substring($x[0], $x[1] - $x[0]); if ($w.Length -gt 1 -and $w -cnotin 'US', 'IT', 'TV', 'OK' -and $Known.Invoke($w.ToLowerInvariant())) { $sure++ } }
        $loud = $run.Count -gt 1 -or ($run.Count -and $run[0][1] -lt $Text.Length -and $Text[$run[0][1]] -ceq [char]33)
        if ($sure -and $loud) {
            for ($n = 0; $n -lt $run.Count; $n++) {
                $w = $Text.Substring($run[$n][0], $run[$n][1] - $run[$n][0]); if ($w.Length -lt 2) { continue }
                $lower = $w.ToLowerInvariant(); $prior = $n ? $Text.Substring($run[$n - 1][0], $run[$n - 1][1] - $run[$n - 1][0]) : ''
                if (($w -ceq 'US' -and $prior -cin '', 'THE') -or $w -cin 'TV', 'OK') { continue }
                $listed = $Known.Invoke($lower) -or $lower.IndexOf([char]39) -gt 0 -or $lower.IndexOf([char]0x2019) -gt 0; if (!$listed -and $w.Length -lt 4) { continue }
                $first = $run[$n][0] -eq 0; $marks.Add([StudentMark]::new('Emphasis', $run[$n][0], $w, (($first -or !$listed) ? $w.Substring(0, 1) + $lower.Substring(1) : $lower), $false))
            }
        }
        $run.Clear()
    }
    $given = [Text.StringBuilder]::new($Text); foreach ($m in $marks) { $null = $given.Remove($m.At, $m.Length).Insert($m.At, $m.Given) }
    [pscustomobject]@{ Text = $given.ToString(); Marks = $marks.ToArray() }
}

# The frontend with a sentence's marks read first. Positions do not move, so every token still points into what was written.
function Open-StudentMarks($Frontend, [type] $Lexicon) {
    $inner = $Frontend.Pronounce; $find = $Lexicon.GetMethod('Find').CreateDelegate([Func[string, int]]); $known = [Func[string, bool]] { param($w) $find.Invoke($w) -ge 0 }.GetNewClosure()
    $read = (Get-Item function:Read-StudentMarks).ScriptBlock
    $pronounce = {
        param([string] $Sentence)
        $seen = & $read $Sentence $known; $result = $inner.Invoke($seen.Text)
        $result | Add-Member -NotePropertyMembers @{ Marks = $seen.Marks; Written = $Sentence } -Force; $result
    }.GetNewClosure()
    $copy = $Frontend.PSObject.Copy(); $copy.Pronounce = [Func[string, object]]$pronounce; $copy
}

# Desktop renderer declarations

class OfflineLevelRecord {
    [string] $Name
    [int] $Channels
    [int] $Frames
    [int[]] $TokenFrames
    # Means, variances, token-major sums, token-major squared sums.
    [double[]] $Statistics
    # Supplied mode: the same measurements of the site's actual input, which the supplied levels normalized.
    [double[]] $Observed
    # Measured mode: the moments the policy gave at each of its probe points (probe-major; means, then variances).
    [double[]] $Probed
}

class OfflineLevelContext {
    [string] $Part
    [string] $Mode
    [int[]] $Durations
    [System.Collections.Generic.Dictionary[string,object]] $Supplied
    [System.Collections.Generic.List[OfflineLevelRecord]] $Exported
    # Measured mode: the compiled OfflineMomentPolicy (New-OfflineMomentPolicy).
    [object] $Policy
}

class OfflineDecoderResult {
    [float[]] $Features
    [OfflineLevelRecord[]] $Levels
}

class OfflineDonor {
    [int] $Sentence
    [string] $Text
    [int[]] $Durations
    [int[]] $Offsets
    [float[]] $TextEncoder
    [float[]] $F0
    [float[]] $N
    [OfflineDecoderResult] $Decoded
    [double] $DecoderMs
}

function Test-OfflineNode([string] $NodeName, [float[]] $InputValues) {
    if ($Mode -cne 'Nodes') { return }
    if (-not $nodeReferences.ContainsKey($NodeName) -or $nodeResults.ContainsKey($NodeName)) { throw "Missing/duplicate node: $NodeName" }
    $referenceNode = $nodeReferences[$NodeName]
    $metrics = $compare.Invoke($InputValues, $referenceNode.Values)
    $peak = [Math]::Max([Math]::Abs([double][Linq.Enumerable]::Min($referenceNode.Values)), [Math]::Abs([double][Linq.Enumerable]::Max($referenceNode.Values)))
    $result = [pscustomobject]@{ Name = $NodeName; MaxAbsError = $metrics[1]; SnrDb = $metrics[0]; ReferencePeak = $peak;
        BeyondFloatNoise = ($metrics[0] -lt 80 -or $metrics[1] -gt 0.0001 * [Math]::Max(1, $peak));
        AssemblySHA256 = $admission.SHA256; SourceSHA256 = $sourceHash; ReferenceSHA256 = $referenceNode.Descriptor.SHA256 }
    $nodeResults.Add($NodeName, $result)
    $raw = [byte[]]::new(4 * $InputValues.Length); [Buffer]::BlockCopy($InputValues, 0, $raw, 0, $raw.Length)
    [IO.File]::WriteAllBytes((Join-Path $output ($NodeName + '.candidate.f32')), $raw)
    $orderedResults = @($nodeManifest.Nodes | Where-Object { $nodeResults.ContainsKey($_.Name) } | ForEach-Object { $nodeResults[$_.Name] })
    $orderedResults | Export-Clixml -LiteralPath (Join-Path $output 'nodes.clixml')
    Write-Host ('node {0}: max={1:G9}; SNR={2:F6} dB; beyond_float_noise={3}' -f $NodeName, $metrics[1], $metrics[0], $result.BeyondFloatNoise)
}

function Get-OfflineConvolution([string] $Name, [int] $Groups, [bool] $Transpose, [string] $Module = 'decoder.module.') {
    $prefix = $Module + $Name
    if ($convolutionCache.ContainsKey($prefix)) { return $convolutionCache[$prefix] }
    $weightName = $prefix + '.weight'; $weight = $null
    if ($checkpoint.Tensors.Contains($weightName)) { $weight = Read-OfflineWeight $weightName }
    else {
        $weightName = $prefix + '.weight_v'
        $weight = $foldWeights.Invoke((Read-OfflineWeight $weightName), (Read-OfflineWeight ($prefix + '.weight_g')))
    }
    $shape = $checkpoint.Tensors[$weightName].Shape
    $cin = $shape[1] * $Groups; $cout = $shape[0]
    if ($Transpose) { $cin = $shape[0]; $cout = $shape[1] * $Groups }
    $bias = [float[]]::new($cout)
    if ($checkpoint.Tensors.Contains($prefix + '.bias')) { $bias = Read-OfflineWeight ($prefix + '.bias') }
    $result = [pscustomobject]@{ Weights = $weight; Bias = $bias; InputChannels = $cin; OutputChannels = $cout; Kernel = $shape[2]; Packed = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal) }
    $convolutionCache.Add($prefix, $result); $result
}

function Invoke-OfflineConv {
    param([float[]] $InputValues, [int] $Frames, [string] $Name, [int] $Stride = 1, [int] $Padding = 0, [int] $Dilation = 1, [int] $Groups = 1, [switch] $Transpose, [int] $OutputPadding = 0,
        [string] $Module = 'decoder.module.')
    $conv = Get-OfflineConvolution $Name $Groups $Transpose.IsPresent $Module
    if ($InputValues.Length -ne $conv.InputChannels * $Frames) { throw "Convolution input shape: $Name" }
    if ($null -ne $script:OfflineTensorSink) {
        $script:OfflineTensorSink.Invoke("$Module$Name.geometry", 'inputFrames,inputChannels,outputChannels,kernel,stride,padding,dilation,groups,transpose,outputPadding', 1,
            [int[]]@($Frames,$conv.InputChannels,$conv.OutputChannels,$conv.Kernel,$Stride,$Padding,$Dilation,$Groups,[int]$Transpose.IsPresent,$OutputPadding))
    }
    $outFrames = [int][Math]::Floor(($Frames + 2 * $Padding - $Dilation * ($conv.Kernel - 1) - 1) / [double]$Stride) + 1
    if ($Transpose) { $outFrames = ($Frames - 1) * $Stride - 2 * $Padding + $Dilation * ($conv.Kernel - 1) + $OutputPadding + 1 }
    $result = [float[]]::new($conv.OutputChannels * $outFrames)
    if ($Convolution -eq 'Direct' -and $Groups -eq 1 -and (($Stride -eq 1 -and -not $Transpose) -or ($Transpose -and $Dilation -eq 1))) {
        # One packed kernel handles ordinary convolution and each transposed phase.
        # A phase visits ascending original taps and consecutive input frames; there are no inserted zeros.
        $phaseCount = 1; $inputPadding = $Padding
        if ($Transpose) { $phaseCount = $Stride; $inputPadding = [int][Math]::Ceiling(($conv.Kernel + $Padding) / [double]$Stride) }
        $packingKey = '{0}:{1}:{2}:{3}' -f $Transpose.IsPresent, $Stride, $Padding, $Dilation
        if (-not $conv.Packed.ContainsKey($packingKey)) {
            $conv.Packed[$packingKey] = @(for ($phase = 0; $phase -lt $phaseCount; $phase++) {
                $firstTap = 0; $tapStep = 1; $inputOffset = 0; $tapDirection = $Dilation
                if ($Transpose) {
                    $firstTap = ($phase + $Padding) % $Stride; $tapStep = $Stride
                    $inputOffset = $inputPadding + [int](($phase + $Padding - $firstTap) / $Stride); $tapDirection = -1
                }
                $packed = $directConvolution::PackWeights($conv.Weights, $conv.OutputChannels, $conv.InputChannels, $conv.Kernel, $Transpose.IsPresent, $tapStep, $firstTap)
                [pscustomobject]@{ Weights = $packed; Taps = [int]($packed.Length / ([Math]::Ceiling($conv.OutputChannels / 16.0) * $conv.InputChannels)); InputOffset = $inputOffset; Dilation = $tapDirection }
            })
        }
        $paddedFrames = $Frames + 2 * $inputPadding + 7
        $padded = $directConvolution::PadInput($InputValues, $conv.InputChannels, $Frames, $inputPadding, $paddedFrames)
        $blocks = [int][Math]::Ceiling($conv.OutputChannels / 16.0); $workerCount = [Math]::Min($Threads, [int][Math]::Max(1, [Math]::Floor($blocks / 2.0)))
        $running = [Collections.Generic.List[Threading.Tasks.Task]]::new(); $keepWorkers = [Collections.Generic.List[object]]::new()
        $directRun = $directConvolution.GetMethod('Run')
        $watch = [Diagnostics.Stopwatch]::StartNew()
        for ($phase = 0; $phase -lt $phaseCount; $phase++) {
          $phaseFrames = [int][Math]::Floor(($outFrames - 1 - $phase) / [double]$phaseCount) + 1
          if ($phaseFrames -le 0) { continue }
          $phaseWeights = $conv.Packed[$packingKey][$phase]
          # Bound the active input tile, output block and weights to 1 MiB,
          # leaving room within the target CPU's 1.25 MiB per-core L2.
          $activeWeightBytes = 32 * $conv.InputChannels * $phaseWeights.Taps
          $haloBytes = 4 * $conv.InputChannels * [Math]::Abs($phaseWeights.Dilation) * [Math]::Max(0, $phaseWeights.Taps - 1)
          $cacheFrames = [int][Math]::Floor((1048576 - $activeWeightBytes - $haloBytes) / [double](4 * $conv.InputChannels + 32))
          $timeTile = [Math]::Max(8, [Math]::Min($ConvolutionTileFrames, $cacheFrames))
          $timeTile -= $timeTile % 8
          for ($workerIndex = 0; $workerIndex -lt $workerCount; $workerIndex++) {
            $worker = [Activator]::CreateInstance($directConvolution)
            $worker.Padded = $padded; $worker.Packed = $phaseWeights.Weights; $worker.Bias = $conv.Bias; $worker.Output = $result
            $worker.InputChannels = $conv.InputChannels; $worker.OutputChannels = $conv.OutputChannels
            $worker.PaddedFrames = $paddedFrames; $worker.OutputFrames = $outFrames; $worker.Kernel = $phaseWeights.Taps; $worker.Dilation = $phaseWeights.Dilation
            $worker.WorkFrames = $phaseFrames; $worker.OutputStep = $phaseCount; $worker.OutputOffset = $phase; $worker.InputOffset = $phaseWeights.InputOffset
            $worker.TimeTile = $timeTile
            $worker.FirstBlock = [int][Math]::Floor($workerIndex * $blocks / [double]$workerCount)
            $worker.LastBlock = [int][Math]::Floor(($workerIndex + 1) * $blocks / [double]$workerCount)
            $keepWorkers.Add($worker); $running.Add([Threading.Tasks.Task]::Run($directRun.CreateDelegate([Action], $worker)))
          }
        }
        [Threading.Tasks.Task]::WaitAll($running.ToArray()); $watch.Stop()
        $profile.Add([pscustomobject]@{ Stage = $Name; Kind = 'DirectConvolution'; Milliseconds = $watch.Elapsed.TotalMilliseconds; Frames = $outFrames })
    if ($null -ne $script:OfflineTensorSink) { $script:OfflineTensorSink.Invoke("$Module$Name", 'channel,frame', $outFrames, $result) }
        if($null -ne $script:OfflineDecoderObservationSink){$script:OfflineDecoderObservationSink.Invoke($MyInvocation.MyCommand,$result,$outFrames,[object[]]@(,$InputValues))}
        return , $result
    }
    $indices = $frameIndices.Invoke($Frames, $outFrames, $conv.Kernel, $Stride, $Dilation, $Padding, $Transpose.IsPresent)
    $vectors = $packInputs.Invoke($InputValues, $indices, $conv.InputChannels, $Frames, $outFrames, $conv.Kernel)
    $active = $activeIndices.Invoke($indices, $conv.Kernel)
    $running = [Collections.Generic.List[Threading.Tasks.Task]]::new(); $keepWorkers = [Collections.Generic.List[object]]::new()
    $watch = [Diagnostics.Stopwatch]::StartNew()
    for ($workerIndex = 0; $workerIndex -lt [Math]::Min($Threads, $conv.OutputChannels); $workerIndex++) {
        $worker = [Activator]::CreateInstance($workerType)
        $worker.Input = $InputValues; $worker.Output = $result; $worker.Weights = $conv.Weights; $worker.Bias = $conv.Bias
        $worker.Indices = $indices
        $worker.VectorInput = $vectors; $worker.ActiveTaps = $active
        $worker.InputChannels = $conv.InputChannels; $worker.OutputChannels = $conv.OutputChannels
        $worker.InputFrames = $Frames; $worker.OutputFrames = $outFrames
        $worker.Kernel = $conv.Kernel; $worker.Stride = $Stride; $worker.Dilation = $Dilation; $worker.Padding = $Padding; $worker.Groups = $Groups; $worker.Transpose = $Transpose.IsPresent
        $worker.FirstChannel = [int][Math]::Floor($workerIndex * $conv.OutputChannels / [double][Math]::Min($Threads, $conv.OutputChannels))
        $worker.LastChannel = [int][Math]::Floor(($workerIndex + 1) * $conv.OutputChannels / [double][Math]::Min($Threads, $conv.OutputChannels))
        $action = $workerType.GetMethod('Run').CreateDelegate([Action], $worker)
        $keepWorkers.Add($worker); $running.Add([Threading.Tasks.Task]::Run($action))
    }
    [Threading.Tasks.Task]::WaitAll($running.ToArray()); $watch.Stop()
    $profile.Add([pscustomobject]@{ Stage = $Name; Kind = 'Convolution'; Milliseconds = $watch.Elapsed.TotalMilliseconds; Frames = $outFrames })
    if ($null -ne $script:OfflineTensorSink) { $script:OfflineTensorSink.Invoke("$Module$Name", 'channel,frame', $outFrames, $result) }
    if($null -ne $script:OfflineDecoderObservationSink){$script:OfflineDecoderObservationSink.Invoke($MyInvocation.MyCommand,$result,$outFrames,[object[]]@(,$InputValues))}
    return , $result
}

function Get-OfflineSiteTokenFrames([int[]] $TokenDurations, [int] $Frames) {
    $total = 0; foreach ($duration in $TokenDurations) { $total += $duration }
    if ($total -lt 1) { throw 'Token durations are empty.' }
    $scale = [int][Math]::Floor($Frames / [double]$total); $extra = $Frames - $scale * $total
    if ($scale -lt 1 -or $extra -gt 1) { throw "A site of $Frames rows does not divide $total decoder frames into whole tokens." }
    $tokenFrames = $scaleFrames.Invoke($TokenDurations, $scale); $tokenFrames[0] += $extra
    return , $tokenFrames
}

# Made here, beside the code that fills it, so that a script loading this one shares its class and not a second copy.
function New-OfflineLevelContext([string] $Part, [string] $LevelMode, [int[]] $Durations, $Supplied) {
    [OfflineLevelContext]@{ Part = $Part; Mode = $LevelMode; Durations = $Durations; Supplied = $Supplied; Exported = [Collections.Generic.List[OfflineLevelRecord]]::new() }
}
function New-OfflineDecoderResult([float[]] $Features, $Context) { [OfflineDecoderResult]@{ Features = $Features; Levels = $Context.Exported.ToArray() } }
function Invoke-OfflineAdaIn([float[]] $InputValues, [int] $Channels, [int] $Frames, [float[]] $AcousticStyle, [string] $Name, [string] $Module = 'decoder.module.', [int] $FrameRate = 0) {
    $prefix = $Module + $Name
    if ($adaInCache.ContainsKey($prefix)) {
        $site = $adaInCache[$prefix]
        $fc = $site.Fc; $bias = $site.Bias; $normWeight = $site.NormWeight; $normBias = $site.NormBias
    } else {
        $fc = Read-OfflineWeight ($prefix + '.fc.weight'); $bias = Read-OfflineWeight ($prefix + '.fc.bias')
        $normWeight = [float[]]::new($Channels); [Array]::Fill($normWeight, [float]1)
        $normBias = [float[]]::new($Channels)
        if ($checkpoint.Tensors.Contains($prefix + '.norm.weight')) { $normWeight = Read-OfflineWeight ($prefix + '.norm.weight') }
        if ($checkpoint.Tensors.Contains($prefix + '.norm.bias')) { $normBias = Read-OfflineWeight ($prefix + '.norm.bias') }
        $adaInCache.Add($prefix, [pscustomobject]@{ Fc = $fc; Bias = $bias; NormWeight = $normWeight; NormBias = $normBias })
    }
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $record = $null
    $kind = 'LiveAdaIN'
    $part = if ($Name.StartsWith('generator.', [StringComparison]::Ordinal)) { 'Generator' } else { 'Decoder' }
    if ($null -ne $levelContext -and $levelContext.Part -ceq $part) {
        $record = [OfflineLevelRecord]::new(); $record.Name = $Name; $record.Channels = $Channels; $record.Frames = $Frames
        $record.TokenFrames = Get-OfflineSiteTokenFrames $levelContext.Durations $Frames
        $measures = $levelContext.Mode -ceq 'Measured' -and ($null -eq $levelContext.Policy.SuppliedSites -or [Array]::IndexOf($levelContext.Policy.SuppliedSites, $Name) -lt 0)
        if ($levelContext.Mode -ceq 'Live') { $record.Statistics = $measureLevels.Invoke($InputValues, $Channels, $Frames, $record.TokenFrames) }
        elseif ($measures) {
            # One point per generator tick; each site measures its own actual input.
            $policy = $levelContext.Policy; $ticks = 0; foreach ($duration in $levelContext.Durations) { $ticks += 2 * $duration }
            $rowsPerTick = [int][Math]::Floor($Frames / [double]$ticks)
            $prior = $null
            if ($policy.PriorTicks -gt 0) {
                if ($null -eq $levelContext.Supplied -or -not $levelContext.Supplied.ContainsKey($Name) -or $levelContext.Supplied[$Name].Channels -ne $Channels) { throw "Missing/mismatched prior for site: $Name" }
                $prior = [double[]]$levelContext.Supplied[$Name].Statistics
            }
            $cumulative = $measureCumulative.Invoke($InputValues, $Channels, $Frames, $record.TokenFrames, $rowsPerTick, $policy.TokenContributes)
            $moments = $policy.Moments($cumulative, $Channels, $ticks, $rowsPerTick, $prior)
            if ($policy.NudgeSite -ceq $Name) { $at = $policy.NudgePoint * $Channels + $policy.NudgeChannel; $moments[$at] = [double][MathF]::BitIncrement([float]$moments[$at]) }
            if ($null -ne $policy.Probes) {
                $record.Probed = [double[]]::new(2 * $Channels * $policy.Probes.Length)
                for ($probe = 0; $probe -lt $policy.Probes.Length; $probe++) {
                    $point = $policy.Probes[$probe]
                    if ($point -lt 0 -or $point -ge $ticks) { [Array]::Fill($record.Probed, [double]::NaN, 2 * $Channels * $probe, 2 * $Channels); continue }
                    [Array]::Copy($moments, $point * $Channels, $record.Probed, 2 * $Channels * $probe, $Channels)
                    [Array]::Copy($moments, ($ticks + $point) * $Channels, $record.Probed, 2 * $Channels * $probe + $Channels, $Channels)
                }
            }
            $record.Statistics = $measureLevels.Invoke($InputValues, $Channels, $Frames, $record.TokenFrames)
            $kind = 'MeasuredAdaIN'
            $result = $applyPointLevels.Invoke($InputValues, $Channels, $Frames, $rowsPerTick, $AcousticStyle, $fc, $bias, $normWeight, $normBias, $moments)
        }
        else {
            if (-not $levelContext.Supplied.ContainsKey($Name) -or $levelContext.Supplied[$Name].Channels -ne $Channels) { throw "Missing/mismatched supplied site: $Name" }
            $record.Statistics = $levelContext.Supplied[$Name].Statistics; $kind = 'SuppliedAdaIN'
            $record.Observed = $measureLevels.Invoke($InputValues, $Channels, $Frames, $record.TokenFrames)
        }
        if (-not $measures) { $result = $applyLevels.Invoke($InputValues, $Channels, $Frames, $AcousticStyle, $fc, $bias, $normWeight, $normBias, $record.Statistics) }
        $levelContext.Exported.Add($record)
    } else {
        if ($null -ne $adaInWorkerType -and $Threads -gt 1) {
            $result = [float[]]::new($InputValues.Length)
            $running = [Collections.Generic.List[Threading.Tasks.Task]]::new(); $keepWorkers = [Collections.Generic.List[object]]::new()
        $adaInRun = $adaInWorkerType.GetMethod('Run')
            $workerCount = [Math]::Min($Threads, $Channels)
            for ($workerIndex = 0; $workerIndex -lt $workerCount; $workerIndex++) {
                $worker = [Activator]::CreateInstance($adaInWorkerType)
                $worker.Values = $InputValues; $worker.Channels = $Channels; $worker.Frames = $Frames
                $worker.Style = $AcousticStyle; $worker.Fc = $fc; $worker.Bias = $bias
                $worker.NormWeight = $normWeight; $worker.NormBias = $normBias; $worker.Output = $result
                $worker.FirstChannel = [int][Math]::Floor($workerIndex * $Channels / [double]$workerCount)
                $worker.LastChannel = [int][Math]::Floor(($workerIndex + 1) * $Channels / [double]$workerCount)
                $action = $adaInRun.CreateDelegate([Action], $worker)
                $keepWorkers.Add($worker); $running.Add([Threading.Tasks.Task]::Run($action))
            }
            [Threading.Tasks.Task]::WaitAll($running.ToArray())
        } else { $result = $adaIn.Invoke($InputValues, $Channels, $Frames, $AcousticStyle, $fc, $bias, $normWeight, $normBias) }
    }
    $watch.Stop()
    $profile.Add([pscustomobject]@{ Stage = $Name; Kind = $kind; Milliseconds = $watch.Elapsed.TotalMilliseconds; Frames = $Frames })
    if ($null -ne $script:OfflineTensorSink) {
        $scope = 'channel,whole-invocation'
        $stats = $null
        if ($null -ne $record) {
            $stats = $record.Statistics
            $script:OfflineTensorSink.Invoke("$prefix.accumulators", 'mean,variance,token-sums,token-squares', $Channels, $stats)
            $script:OfflineTensorSink.Invoke("$prefix.token_frames", 'token', $record.TokenFrames.Length, $record.TokenFrames)
        }
        $geometry = [int[]]@($Channels,$Frames,$FrameRate)
        $script:OfflineTensorSink.Invoke("$prefix.geometry", 'channels,frames,declaredFramesPerSecond', 1, $geometry)
        $script:OfflineTensorSink.Invoke("$prefix.input", 'channel,frame', $Frames, $InputValues)
        $script:OfflineTensorSink.Invoke("$prefix.output", 'channel,frame', $Frames, $result)
        $script:OfflineTensorSink.Invoke("$prefix.parameters", $scope, $Channels,
            $mathType::ObserveAdaIn($InputValues,$Channels,$Frames,$AcousticStyle,$fc,$bias,$normWeight,$normBias,$stats))
    }
    if($null -ne $script:OfflineObservationSink){$script:OfflineObservationSink.Invoke($MyInvocation,[psvariable[]]@(Get-Variable -Scope Local))}
    return , $result
}

function Invoke-OfflineSnake([float[]] $InputValues, [float[]] $alpha, [int] $Frames) {
    if ($null -ne $snakeWorkerType -and $Threads -gt 1) {
        $channels = $alpha.Length
        $result = [float[]]::new($InputValues.Length)
        $running = [Collections.Generic.List[Threading.Tasks.Task]]::new(); $keepWorkers = [Collections.Generic.List[object]]::new()
        $workerCount = [Math]::Min($Threads, $channels)
        for ($workerIndex = 0; $workerIndex -lt $workerCount; $workerIndex++) {
            $worker = [Activator]::CreateInstance($snakeWorkerType)
            $worker.Values = $InputValues; $worker.alpha = $alpha; $worker.Frames = $Frames; $worker.Output = $result
            $worker.FirstChannel = [int][Math]::Floor($workerIndex * $channels / [double]$workerCount)
            $worker.LastChannel = [int][Math]::Floor(($workerIndex + 1) * $channels / [double]$workerCount)
            $action = $snakeWorkerType.GetMethod('Run').CreateDelegate([Action], $worker)
            $keepWorkers.Add($worker); $running.Add([Threading.Tasks.Task]::Run($action))
        }
        [Threading.Tasks.Task]::WaitAll($running.ToArray())
        return , $result
    }
    return , $snake.Invoke($InputValues, $alpha, $Frames)
}

function Invoke-OfflineGeneratorBlock([float[]] $InputValues, [int] $Frames, [float[]] $AcousticStyle, [string] $Name) {
    $channels = [int]($InputValues.Length / $Frames); $x = $InputValues
    $stages = $null
    if ($generatorBlockCache.ContainsKey($Name)) {
        $stages = $generatorBlockCache[$Name]
    } else {
        $stages = [object[]]::new(3)
        for ($s = 0; $s -lt 3; $s++) {
            $conv1 = Get-OfflineConvolution ($Name + '.convs1.' + $s) 1 $false
            $dilation = 1 + 2 * $s; $p1 = [int](($conv1.Kernel - 1) * $dilation / 2)
            $conv2 = Get-OfflineConvolution ($Name + '.convs2.' + $s) 1 $false
            $p2 = [int](($conv2.Kernel - 1) / 2)
            $stages[$s] = [pscustomobject]@{
                AdaIn1 = ($Name + '.adain1.' + $s)
                Alpha1 = Read-OfflineWeight ('decoder.module.' + $Name + '.alpha1.' + $s)
                Conv1 = ($Name + '.convs1.' + $s)
                Dilation = $dilation
                Padding1 = $p1
                AdaIn2 = ($Name + '.adain2.' + $s)
                Alpha2 = Read-OfflineWeight ('decoder.module.' + $Name + '.alpha2.' + $s)
                Conv2 = ($Name + '.convs2.' + $s)
                Padding2 = $p2
                Pair = ($Name + '.' + $s)
            }
        }
        $generatorBlockCache.Add($Name, $stages)
    }
    for ($stage = 0; $stage -lt 3; $stage++) {
        $st = $stages[$stage]
        $next = Invoke-OfflineAdaIn $x $channels $Frames $AcousticStyle $st.AdaIn1
        $next = Invoke-OfflineSnake $next $st.Alpha1 $Frames
        if ($null -ne $script:OfflineTensorSink) { $script:OfflineTensorSink.Invoke("$($st.Pair).snake1", 'channel,frame', $Frames, $next) }
        $next = Invoke-OfflineConv $next $Frames $st.Conv1 -Dilation $st.Dilation -Padding $st.Padding1
        $next = Invoke-OfflineAdaIn $next $channels $Frames $AcousticStyle $st.AdaIn2
        $next = Invoke-OfflineSnake $next $st.Alpha2 $Frames
        if ($null -ne $script:OfflineTensorSink) { $script:OfflineTensorSink.Invoke("$($st.Pair).snake2", 'channel,frame', $Frames, $next) }
        $next = Invoke-OfflineConv $next $Frames $st.Conv2 -Padding $st.Padding2
        $pair = $st.Pair
        if ($null -ne $script:OfflineResidualTrace) { $script:OfflineResidualTrace.Add([pscustomobject]@{ Pair = $pair; StreamRms = (Get-OfflineRms $x); CorrectionRms = (Get-OfflineRms $next) }) }
        if ($null -ne $script:OfflineResidualHook) { $replacement = & $script:OfflineResidualHook $pair $x $next $channels $Frames; if ($null -ne $replacement) { $next = [float[]]$replacement } }
        if ($null -ne $script:OfflineDroppedResiduals -and $script:OfflineDroppedResiduals.Contains($pair)) { continue }
        $x = $residual.Invoke($next, $x, [float]1)
    if ($null -ne $script:OfflineTensorSink) { $script:OfflineTensorSink.Invoke("$pair.residual_sum", 'channel,frame', $Frames, $x) }
    }
    return , $x
}

function Invoke-OfflineGenerator([float[]] $Features, [float[]] $AcousticStyle, [float[]] $PitchCurve, [float[]] $UniformDraw, [float[]] $HarmonicDraw, [float[]] $ExtraDraw,
    [int[]] $TokenDurations = $null, [ValidateSet('Live','Supplied','Measured')][string] $LevelMode = 'Live',
    [Collections.Generic.Dictionary[string,object]] $SuppliedLevels = $null, [Collections.Generic.List[OfflineLevelRecord]] $LevelRecords = $null,
    [object] $MomentPolicy = $null) {
    if ($null -ne $TokenDurations) {
        $tokenTotal = 0; foreach ($duration in $TokenDurations) { $tokenTotal += $duration }
        if (2 * $tokenTotal -ne $PitchCurve.Length) { throw 'Token durations do not cover the pitch curve.' }
        if ($LevelMode -ceq 'Supplied' -and $null -eq $SuppliedLevels) { throw 'Supplied generator levels need -SuppliedLevels.' }
        if ($LevelMode -ceq 'Measured' -and ($null -eq $MomentPolicy -or -not [object]::ReferenceEquals($MomentPolicy.GetType(), $momentPolicyType))) { throw 'Measured generator levels need a compiled -MomentPolicy.' }
        if ($LevelMode -ceq 'Measured' -and ($MomentPolicy.PriorTicks -gt 0 -or $null -ne $MomentPolicy.SuppliedSites) -and $null -eq $SuppliedLevels) { throw 'A policy prior or supplied sites need -SuppliedLevels.' }
        $exported = $LevelRecords
        if ($null -eq $exported) { $exported = [Collections.Generic.List[OfflineLevelRecord]]::new() }
        $levelContext = [OfflineLevelContext]@{ Part = 'Generator'; Mode = $LevelMode; Durations = $TokenDurations; Supplied = $SuppliedLevels; Exported = $exported; Policy = $MomentPolicy }
    }
    Test-OfflineNode 'gen.input_x' $Features
    $components = $null
    if ($null -ne $script:OfflineTensorSink) {
        $components = [float[]]::new(18 * 300 * $PitchCurve.Length)
        $script:OfflineTensorSink.Invoke('generator.source.f0', 'frame@80', $PitchCurve.Length, $PitchCurve)
        $script:OfflineTensorSink.Invoke('generator.source.uniform_draw', 'harmonic', 9, $UniformDraw)
        $script:OfflineTensorSink.Invoke('generator.source.harmonic_draw', 'sample@24000,harmonic', $ExtraDraw.Length, $HarmonicDraw)
        $script:OfflineTensorSink.Invoke('generator.source.extra_draw', 'sample@24000', $ExtraDraw.Length, $ExtraDraw)
    }
    $source = $harmonic.Invoke($PitchCurve, $UniformDraw, $HarmonicDraw, $ExtraDraw, (Read-OfflineWeight 'decoder.module.generator.m_source.l_linear.weight'), (Read-OfflineWeight 'decoder.module.generator.m_source.l_linear.bias'), $components)
    if ($null -ne $script:OfflineTensorSink) { $script:OfflineTensorSink.Invoke('generator.source.components', 'harmonic-or-noise,sample@24000,harmonic', $source.Length, $components) }
    Test-OfflineNode 'gen.m_source.out0' $source
    if ($null -ne $script:OfflineTensorSink) { $script:OfflineTensorSink.Invoke('generator.source.excitation', 'sample@24000', $source.Length, $source) }
    if ($Mode -eq 'Nodes') {
        $extra = $sourceExtra.Invoke($PitchCurve, $ExtraDraw); $noiseOutput = [float[]]::new($source.Length); $voicingOutput = [float[]]::new($source.Length)
        [Array]::Copy($extra, 0, $noiseOutput, 0, $source.Length); [Array]::Copy($extra, $source.Length, $voicingOutput, 0, $source.Length)
        Test-OfflineNode 'gen.m_source.out1' $noiseOutput; Test-OfflineNode 'gen.m_source.out2' $voicingOutput
    }
    $har = $stft.Invoke($source); $harFrames = [int]($har.Length / 22)
    if ($null -ne $script:OfflineTensorSink) { $script:OfflineTensorSink.Invoke('generator.source.stft', 'channel,frame', $harFrames, $har) }
    if ($Mode -eq 'Nodes') {
        $spec = [float[]]::new(11 * $harFrames); $phase = [float[]]::new(11 * $harFrames)
        [Array]::Copy($har, 0, $spec, 0, $spec.Length); [Array]::Copy($har, $spec.Length, $phase, 0, $phase.Length)
        Test-OfflineNode 'gen.har_spec' $spec; Test-OfflineNode 'gen.har_phase' $phase
    }
    $x = $Features; $frames = $PitchCurve.Length
    if ($x.Length -ne 512 * $frames) { throw 'Generator feature shape mismatch.' }
    for ($stage = 0; $stage -lt 2; $stage++) {
        $x = $leaky.Invoke($x, [float]0.1)
        $sourceFeatures = $null
        if ($stage -eq 0) { $sourceFeatures = Invoke-OfflineConv $har $harFrames 'generator.noise_convs.0' -Stride 6 -Padding 3 }
        else { $sourceFeatures = Invoke-OfflineConv $har $harFrames 'generator.noise_convs.1' }
        Test-OfflineNode ("gen.noise_convs$stage") $sourceFeatures
        $channels = 256; $nextFrames = [int]($sourceFeatures.Length / 256)
        if ($stage -eq 1) { $channels = 128; $nextFrames = [int]($sourceFeatures.Length / 128) }
        $sourceFeatures = Invoke-OfflineGeneratorBlock $sourceFeatures $nextFrames $AcousticStyle "generator.noise_res.$stage"
        Test-OfflineNode ("gen.noise_res$stage") $sourceFeatures
        $stride = 10; $padding = 5
        if ($stage -eq 1) { $stride = 6; $padding = 3 }
        $x = Invoke-OfflineConv $x $frames "generator.ups.$stage" -Stride $stride -Padding $padding -Transpose
        Test-OfflineNode ("gen.ups$stage") $x
        $frames *= $stride
        if ($stage -eq 1) { $x = $reflectLeft.Invoke($x, $channels, $frames); $frames++ }
        if ($frames -ne $nextFrames) { throw 'Generator excitation alignment mismatch.' }
        $x = $residual.Invoke($x, $sourceFeatures, [float]1)
    if ($null -ne $script:OfflineTensorSink) { $script:OfflineTensorSink.Invoke("generator.stage.$stage.excitation_add", 'channel,frame', $frames, $x) }
        $branches = [object[]]::new(3)
        for ($branch = 0; $branch -lt 3; $branch++) {
            $branches[$branch] = Invoke-OfflineGeneratorBlock $x $frames $AcousticStyle ('generator.resblocks.' + (3 * $stage + $branch))
            Test-OfflineNode ('gen.resblocks' + (3 * $stage + $branch)) $branches[$branch]
        }
        $x = $average3.Invoke($branches[0], $branches[1], $branches[2])
    if ($null -ne $script:OfflineTensorSink) { $script:OfflineTensorSink.Invoke("generator.stage.$stage.branch_average", 'channel,frame', $frames, $x) }
    }
    $x = $leaky.Invoke($x, [float]0.01)
    $x = Invoke-OfflineConv $x $frames 'generator.conv_post' -Padding 3
    Test-OfflineNode 'gen.conv_post' $x
    $waveform = $inverseStft.Invoke($x, $frames)
    if ($null -ne $script:OfflineTensorSink) { $script:OfflineTensorSink.Invoke('generator.waveform', 'sample@24000', $waveform.Length, $waveform) }
    return , $waveform
}

function New-OfflineDraws([int] $SampleCount, [switch] $VerifyRepeat) {
    $flat = $draws.Invoke($Seed, $SampleCount)
    if ($VerifyRepeat) {
        $repeated = $draws.Invoke($Seed, $SampleCount)
        if (-not [Linq.Enumerable]::SequenceEqual[float]($flat, $repeated)) { throw 'Seeded draws are not reproducible.' }
    }
    $uniform = [float[]]::new(9); $gaussian = [float[]]::new(9 * $SampleCount); $extraNoise = [float[]]::new($SampleCount)
    [Array]::Copy($flat, 0, $uniform, 0, 9); [Array]::Copy($flat, 9, $gaussian, 0, $gaussian.Length)
    [Array]::Copy($flat, 9 + $gaussian.Length, $extraNoise, 0, $SampleCount)
    return [pscustomobject]@{ Uniform = $uniform; Harmonic = $gaussian; Extra = $extraNoise }
}

function Write-OfflineWave([string] $DestinationPath, [float[]] $PcmValues) {
    if ([IO.File]::Exists($DestinationPath)) {
        $existing = [IO.File]::ReadAllBytes($DestinationPath); $newBytes = [byte[]]::new(4 * $PcmValues.Length)
        [Buffer]::BlockCopy($PcmValues, 0, $newBytes, 0, $newBytes.Length)
        if ($existing.Length -ne 44 + $newBytes.Length -or [BitConverter]::ToUInt16($existing,20) -ne 3 -or [BitConverter]::ToUInt16($existing,22) -ne 1 -or [BitConverter]::ToInt32($existing,24) -ne 24000) { throw 'Existing WAV does not match this experiment format.' }
        $oldBytes = [byte[]]::new($newBytes.Length); [Array]::Copy($existing,44,$oldBytes,0,$oldBytes.Length)
        if (-not [Linq.Enumerable]::SequenceEqual[byte]($oldBytes,$newBytes)) { throw "Existing WAV differs; refusing overwrite: $DestinationPath" }
        Write-Host "Preserved identical existing WAV: $DestinationPath"; return
    }
    $stream = [IO.File]::Create($DestinationPath); $writer = [IO.BinaryWriter]::new($stream)
    try {
        $writer.Write([Text.Encoding]::ASCII.GetBytes('RIFF')); $writer.Write([int](36 + 4 * $PcmValues.Length))
        $writer.Write([Text.Encoding]::ASCII.GetBytes('WAVEfmt ')); $writer.Write([int]16)
        $writer.Write([short]3); $writer.Write([short]1); $writer.Write([int]24000); $writer.Write([int]96000)
        $writer.Write([short]4); $writer.Write([short]32); $writer.Write([Text.Encoding]::ASCII.GetBytes('data')); $writer.Write([int](4 * $PcmValues.Length))
        $raw = [byte[]]::new(4 * $PcmValues.Length); [Buffer]::BlockCopy($PcmValues, 0, $raw, 0, $raw.Length); $writer.Write($raw)
    } finally { $writer.Dispose(); $stream.Dispose() }
}

# Android generator style. Set-OfflineGeneratorStyle reads tensors through the caller.
function Set-OfflineGeneratorStyle([byte[]] $Tables, $Sites, [float[]] $AcousticStyle) {
    foreach ($site in $Sites) {
        $half = 1 + $site.Stage % 2
        $pair = [int][Math]::Floor($site.Stage / 2)
        $block = "decoder.module.generator.$($site.Module).$($site.Block)"
        $prefix = "$block.adain$half.$pair"
        $alpha = Read-OfflineWeight "$block.alpha$half.$pair"
        $fc = Read-OfflineWeight "$prefix.fc.weight"
        $bias = Read-OfflineWeight "$prefix.fc.bias"
        $normWeight = if ($checkpoint.Tensors.Contains("$prefix.norm.weight")) { Read-OfflineWeight "$prefix.norm.weight" }
        $normBias = if ($checkpoint.Tensors.Contains("$prefix.norm.bias")) { Read-OfflineWeight "$prefix.norm.bias" }
        for ($channel = 0; $channel -lt $site.Width; $channel++) {
            $gain = 1 + [double]$bias[$channel]
            $offset = [double]$bias[$channel + $site.Width]
            for ($j = 0; $j -lt $AcousticStyle.Length; $j++) {
                $gain += [double]$fc[$channel * $AcousticStyle.Length + $j] * $AcousticStyle[$j]
                $offset += [double]$fc[($channel + $site.Width) * $AcousticStyle.Length + $j] * $AcousticStyle[$j]
            }
            if ($normBias) { $offset += $gain * $normBias[$channel] }
            if ($normWeight) { $gain *= $normWeight[$channel] }
            $record = $site.RecordOffset + 32 * $channel
            $ka = [long][Math]::Round($gain * $alpha[$channel] * [Math]::Pow(2, 37) / [Math]::PI)
            $mb = [int][Math]::Round($offset * $alpha[$channel] * [Math]::Pow(2, 22) / [Math]::PI)
            [BitConverter]::GetBytes($ka).CopyTo($Tables, $record)
            [BitConverter]::GetBytes($mb).CopyTo($Tables, $record + 8)
        }
    }
}

# Each moment site's K, M and S (Turns layout: K[C], M[C], S[C] int32) from its supplied ratios and its Ka/Mb record, with
# the integer arithmetic of src/kernels/Kokoro.AdaInTurnsCoefficients.ps1 New-KokoroAdaInConstantCoefficientsLoopSteps:
#   K = sign(Ka) q(|Ka| a + b/2, b)      a/b: the site's N/root ratio (u32), |Ka| 64-bit, products modulo 2^64
#   M = Mb - sign(K c) q(|K c| + e/2, e)  c: S1/N numerator (signed), e = (d << 15) modulo 2^32
#   S = the record's S;  q(v, b) = the largest q < 2^31 with q b <= v (the kernel's bit loop).
# -Tables are the job's parameters (records and, at ConstantPacking.ConstantsTableOffset, the ratios); returns the sites'
# K/M/S at their KmOffset, ConstantPacking.KmBytes in all.
function ConvertTo-KokoroGeneratorStageCoefficients {
    param([Parameter(Mandatory)][byte[]] $Tables, [Parameter(Mandatory)] $Layout)
    $packing = $Layout.ConstantPacking; $out = [byte[]]::new([long]$packing.KmBytes)
    foreach ($site in @($packing.MomentSites)) {
        $c = [int]$site.Width; $ratios = [long]$packing.ConstantsTableOffset + [long]$site.Offset; $record = [long]$site.RecordOffset; $at = [long]$site.KmOffset
        for ($ch = 0; $ch -lt $c; $ch++) {
            $km = Get-KokoroConstantCoefficient -Tables $Tables -Ratio ($ratios + 16 * $ch) -Record ($record + 32 * $ch); $sv = [BitConverter]::ToInt32($Tables, $record + 32 * $ch + 12)
            [BitConverter]::GetBytes($km[0]).CopyTo($out, $at + 4 * $ch); [BitConverter]::GetBytes($km[1]).CopyTo($out, $at + 4 * ($c + $ch)); [BitConverter]::GetBytes([int]$sv).CopyTo($out, $at + 4 * (2 * $c + $ch))
        }
    }
    , $out
}

# One channel's K and M as New-KokoroAdaInConstantCoefficientsLoopSteps computes them, from its ratio (16 bytes at
# -Ratio: N/root numerator and denominator, S1/N numerator and denominator) and its record (Ka int64, Mb int32 at
# -Record). Shared by the generator's and the decoder's host coefficients.
function Get-KokoroConstantCoefficient {
    param([Parameter(Mandatory)][byte[]] $Tables, [long] $Ratio, [long] $Record)
    $two64 = [bigint]::Pow(2, 64); $top = [bigint]2147483647
    $quotient = { param([bigint] $v, [bigint] $b) if ($b.IsZero) { return $top }; [bigint]::Min([bigint]::Divide($v, $b), $top) }
    $a = [bigint][BitConverter]::ToUInt32($Tables, $Ratio); $b = [bigint][BitConverter]::ToUInt32($Tables, $Ratio + 4)
    $cn = [bigint][BitConverter]::ToInt32($Tables, $Ratio + 8); $d = [bigint][BitConverter]::ToUInt32($Tables, $Ratio + 12)
    $ka = [bigint][BitConverter]::ToInt64($Tables, $Record); $mb = [BitConverter]::ToInt32($Tables, $Record + 8)
    $q = & $quotient ((([bigint]::Abs($ka) * $a) % $two64 + [bigint]::Divide($b, 2)) % $two64) $b
    $k = [int]$(if ($ka.Sign -lt 0) { -$q } else { $q })
    $e = ($d * 32768) % [bigint]4294967296
    $product = [bigint]$k * $cn
    $r = & $quotient (([bigint]::Abs($product) + [bigint]::Divide($e, 2)) % $two64) $e
    # M wraps modulo 2^32 like the kernel's 32-bit subtraction.
    $wide = ([long]$mb - [long]$(if ($product.Sign -lt 0) { -$r } else { $r })) -band 0xFFFFFFFFL; if ($wide -gt 2147483647L) { $wide -= 4294967296L }
    , [int[]]@($k, [int]$wide)
}

# Dot-source these two bindings into the caller that owns the renderer state.

function Initialize-HeartConvolutionBindings([Reflection.Assembly] $assembly) {
    $workerType = $assembly.GetType('OfflineConvolutionWorker', $true)
    $mathType = $assembly.GetType('OfflineRenderMath', $true)
    $directConvolution = $assembly.GetType('OfflineDirectConvolutionWorker', $true)
    $adaInWorkerType = $assembly.GetType('OfflineAdaInWorker', $false)
    $snakeWorkerType = $assembly.GetType('OfflineSnakeWorker', $false)
    $frameIndices = $mathType.GetMethod('FrameIndices').CreateDelegate([Func[int,int,int,int,int,int,bool,int[]]])
    $packInputs = $mathType.GetMethod('PackInputs').CreateDelegate([Func[float[],int[],int,int,int,int,System.Runtime.Intrinsics.Vector128[float][]]])
    $activeIndices = $mathType.GetMethod('ActiveIndices').CreateDelegate([Func[int[],int,bool[]]])
}

function Initialize-HeartRenderBindings([Reflection.Assembly] $assembly) {
    $foldWeights = $mathType.GetMethod('FoldWeights').CreateDelegate([Func[float[],float[],float[]]])
    $adaIn = $mathType.GetMethod('AdaIn').CreateDelegate([Func[float[],int,int,float[],float[],float[],float[],float[],float[]]])
    $leaky = $mathType.GetMethod('Leaky').CreateDelegate([Func[float[],float,float[]]])
    $residual = $mathType.GetMethod('Residual').CreateDelegate([Func[float[],float[],float,float[]]])
    $snake = $mathType.GetMethod('Snake').CreateDelegate([Func[float[],float[],int,float[]]])
    $average3 = $mathType.GetMethod('Average3').CreateDelegate([Func[float[],float[],float[],float[]]])
    $reflectLeft = $mathType.GetMethod('ReflectLeft').CreateDelegate([Func[float[],int,int,float[]]])
    $draws = $mathType.GetMethod('Draws').CreateDelegate([Func[int,int,float[]]])
    $harmonic = $mathType.GetMethod('Harmonic').CreateDelegate([Func[float[],float[],float[],float[],float[],float[],float[],float[]]])
    $stft = $mathType.GetMethod('Stft').CreateDelegate([Func[float[],float[]]])
    $inverseStft = $mathType.GetMethod('InverseStft').CreateDelegate([Func[float[],int,float[]]])
    $compare = $mathType.GetMethod('Compare').CreateDelegate([Func[float[],float[],double[]]])
    $sourceExtra = $mathType.GetMethod('SourceExtra').CreateDelegate([Func[float[],float[],float[]]])
    $measureLevels = $mathType.GetMethod('MeasureLevels').CreateDelegate([Func[float[],int,int,int[],double[]]])
    $scaleFrames = $mathType.GetMethod('ScaleFrames').CreateDelegate([Func[int[],int,int[]]])
    $applyLevels = $mathType.GetMethod('ApplyLevels').CreateDelegate([Func[float[],int,int,float[],float[],float[],float[],float[],double[],float[]]])
    $measureCumulative = $mathType.GetMethod('MeasureCumulative').CreateDelegate([Func[float[],int,int,int[],int,bool[],double[]]])
    $applyPointLevels = $mathType.GetMethod('ApplyPointLevels').CreateDelegate([Func[float[],int,int,int,float[],float[],float[],float[],float[],double[],float[]]])
    $momentPolicyType = $assembly.GetType('OfflineMomentPolicy', $true)
}

function Invoke-HeartPreview([string] $Sentence, [float[]] $VoiceStyle) {
    $profile.Clear()
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $prediction = ConvertTo-StudentHeartInput $previewKernel $previewModel $previewFrontend $Sentence -VoiceStyle $VoiceStyle
    $frontMs = $timer.Elapsed.TotalMilliseconds
    $samples = $prediction.F0.Length * 300
    $random = New-OfflineDraws $samples
    $audio = Invoke-OfflineGenerator $prediction.Field $prediction.Style $prediction.F0 $random.Uniform $random.Harmonic $random.Extra
    $timer.Stop()
    if ($audio.Length -ne $samples) { throw 'Unexpected sample count' }
    $peak = 0.0
    foreach ($sample in $audio) {
        if (![float]::IsFinite($sample)) { throw 'Nonfinite sample' }
        $peak = [Math]::Max($peak, [double][Math]::Abs($sample))
    }
    if ($peak -lt 0.00001 -or $peak -gt 1) { throw "Invalid peak $peak" }
    $wave = Join-Path $output "$([guid]::NewGuid()).wav"
    Write-OfflineWave $wave $audio
    $seconds = $samples / 24000.0
    $elapsed = $timer.Elapsed.TotalMilliseconds
    Write-Host ('{0:N2} s audio   {1:N0} ms synthesis   {2:N2}x real time   RTF {3:N3}' -f
        $seconds, $elapsed, (1000 * $seconds / $elapsed), ($elapsed / (1000 * $seconds))) -ForegroundColor Cyan
    Write-Host ('Frontend {0:N0} ms   Generator + draws {1:N0} ms   Peak {2:N1} dBFS   {3} ticks' -f
        $frontMs, ($elapsed - $frontMs), (20 * [Math]::Log10($peak)), $prediction.F0.Length)
    Write-Host ('{0}   {1}/{2} contexts below threshold' -f $prediction.Status, $prediction.Unsupported.Count, $prediction.Durations.Length)
    Write-Host $wave -ForegroundColor DarkGray
    if ($previewSilent) { return }
    # SoundPlayer expects PCM. Preserve the float WAV for exact comparisons.
    $stream = [IO.MemoryStream]::new()
    $writer = [IO.BinaryWriter]::new($stream)
    try {
        $writer.Write([Text.Encoding]::ASCII.GetBytes('RIFF'))
        $writer.Write([int](36 + 2 * $samples))
        $writer.Write([Text.Encoding]::ASCII.GetBytes('WAVEfmt '))
        $writer.Write([int]16)
        $writer.Write([short]1)
        $writer.Write([short]1)
        $writer.Write([int]24000)
        $writer.Write([int]48000)
        $writer.Write([short]2)
        $writer.Write([short]16)
        $writer.Write([Text.Encoding]::ASCII.GetBytes('data'))
        $writer.Write([int](2 * $samples))
        foreach ($sample in $audio) { $writer.Write([short]($sample * 32767)) }
        $writer.Flush()
        $stream.Position = 0
        $player = [System.Media.SoundPlayer]::new($stream)
        try { $player.PlaySync() } finally { $player.Dispose() }
    } finally { $writer.Dispose() }
}

# BEGIN KOKOROKU
# The stages in order are Pronunciation, Timing, Pitch, Field, Voice, Generator and Gestures. Each has realizations named in
# Kokoroku.psd1, and any can be chosen without changing the others. A composition is one choice for every stage.

# A resource by name, checked against its recorded digest the first time it is opened. In a packed Kokoroku it comes from
# inside Kokoroku.dll. What was not packed, such as a voice pack, is looked for beside it.
function Read-KokorokuResource($System, [string] $Name) {
    if ($System.Cache.ContainsKey($Name)) { return , $System.Cache[$Name] }
    $about = $System.Manifest.Resources[$Name]; if (!$about) { throw "Kokoroku.psd1 names no resource $Name." }
    $inside = $System.Packed ? (Open-KokorokuPackage $System).GetManifestResourceStream($Name) : $null
    if ($inside) { $bytes = [byte[]]::new($inside.Length); $inside.ReadExactly($bytes, 0, $bytes.Length); $inside.Dispose() }
    else { $path = Get-KokorokuPath $System $about; if (![IO.File]::Exists($path)) { throw "FAIL_MISSING_RESOURCE $Name at $path" }; $bytes = [IO.File]::ReadAllBytes($path) }
    $found = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes))
    if ($found -cne $about.SHA256) { throw "FAIL_ALTERED_RESOURCE $Name is $found, not $($about.SHA256)." }
    $System.Cache[$Name] = $bytes; , $bytes
}
function Get-KokorokuPath($System, $About) { [IO.Path]::Combine($System.Root, ($System.Packed ? $About.File.Split('/')[-1] : $About.In -ceq 'Repository' ? $About.File : [IO.Path]::Combine($System.Assets, $About.File))) }
# Whether a resource can be opened: Here, Missing, or with Check also Altered.
function Test-KokorokuResource($System, [string] $Name, [bool] $Check = $false) {
    $path = Get-KokorokuPath $System $System.Manifest.Resources[$Name]; $stream = $System.Packed ? (Open-KokorokuPackage $System).GetManifestResourceStream($Name) : $null
    if (!$stream) { if (![IO.File]::Exists($path)) { return 'Missing' }; $stream = [IO.File]::OpenRead($path) }
    try { $Check -and [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($stream)) -cne $System.Manifest.Resources[$Name].SHA256 ? 'Altered' : 'Here' } finally { $stream.Dispose() }
}

# A kernel compiled by PSC, from its own file or from inside the package.
function Open-KokorokuKernel($System, [string] $Name, [string] $Type) {
    $key = "kernel:$Name"; if (!$System.Cache.ContainsKey($key)) { $System.Cache[$key] = Import-StudentKernel ($System.Manifest.Resources.ContainsKey($Name) ? (Read-KokorokuResource $System $Name) : (Read-HeartResource (Open-KokorokuPackage $System) "$Name.dll")) }
    $System.Cache[$key].GetType($Type, $true)
}
function Open-KokorokuPackage($System) {
    if (!$System.Cache.ContainsKey('package')) { if ((Test-KokorokuResource $System 'Package' $true) -cne 'Here') { throw "FAIL_PACKAGE $(Get-KokorokuPath $System $System.Manifest.Resources['Package'])" }; $System.Cache['package'] = [Reflection.Assembly]::LoadFile((Get-KokorokuPath $System $System.Manifest.Resources['Package'])) }
    $System.Cache['package']
}
function Use-KokorokuPart($System, [string] $Key, [scriptblock] $Open) { if (!$System.Cache.ContainsKey($Key)) { $System.Cache[$Key] = & $Open }; , $System.Cache[$Key] }

# Pronunciation, each layer over the one before: the released reader, retained readings, names, words as objects, words from
# their parts, and numbers.
function Open-KokorokuPronunciation($System, [string] $Name) {
    Use-KokorokuPart $System "Pronunciation:$Name" {
        $package = Open-KokorokuPackage $System; $front = Open-StudentPronunciation $package; if ($Name -ceq 'Shipping') { return $front }
        $lexicon = $front.Pronounce.Method.DeclaringType.Assembly.GetType('Lexicon', $true); $lines = { param($r) , [Text.Encoding]::UTF8.GetString((Read-KokorokuResource $System $r)).TrimStart([char]0xFEFF).Split("`n").ForEach({ $_.TrimEnd("`r") }) }
        if ($Name -ceq 'Readings') { $book = $null; $table = Read-StudentReadings ([Text.Encoding]::UTF8.GetString((Read-HeartResource $package 'HeartReadings.tsv'))) } else {
            $book = [StudentLexicon]::new([Text.Encoding]::UTF8.GetString((Read-KokorokuResource $System 'Dictionary'))); $table = Read-StudentReadings ''
            $table | Add-Member -NotePropertyName Reader -NotePropertyValue ([StudentReader]::new([Text.Encoding]::UTF8.GetString((Read-KokorokuResource $System 'Reader')), $book)); $table.Words = $table.Reader.Readings()
        }; $front = Open-StudentReadings $front $table ($Name -ceq 'Readings' ? 'ʒ' : '') 0.7 ($Name -ceq 'Readings' ? $null : $book); if ($Name -ceq 'Readings') { return $front }
        $front = Open-StudentOccurrences (Open-StudentNames $front) $lexicon (& $lines 'NameBook') $table.Words
        $front = Open-StudentWordParts $front $lexicon (Open-KokorokuKernel $System 'WordPartsKernel' 'StudentWordParts') (& $lines 'WordPieces') (& $lines 'ShortForms') (Use-KokorokuPart $System 'Learned' { $l = (Open-KokorokuKernel $System 'LearnerKernel' 'StudentLearner')::new(); $null = $l.Load([string[]](& $lines 'ReadingRules')); $l }) $book
        $front = Open-StudentNumbers $front
        $front = Open-StudentMarks (Open-StudentPhrases (Open-StudentSoundLaws $front ([StudentSoundRules]::new((& $lines 'SoundRules' | Join-String -Separator "`n"), [Func[string, bool]] { param($w) $null -ne $book.Find($w) }.GetNewClosure()))) $lexicon) $lexicon
        $front | Add-Member -NotePropertyName Passage -NotePropertyValue (Open-StudentPassage $front $table ([Text.Encoding]::UTF8.GetString((Read-KokorokuResource $System 'PassageClues')))); $front
    }
}

# The generator in its own module, because its operations keep their weights and delegates in script variables.
function Open-KokorokuGenerator($System) {
    Use-KokorokuPart $System 'Generator:Cpu' {
        New-Module -ArgumentList $System.Source, (Open-KokorokuPackage $System) -ScriptBlock {
            param($Source, $Package)
            . $Source; $ErrorActionPreference = 'Stop'; $Mode = 'Library'; $Threads = 4; $Convolution = 'Direct'; $ConvolutionTileFrames = 1024; $Seed = 17
            $assembly = [Reflection.Assembly]::Load((Read-HeartResource $Package 'Kokoro.OfflineRender.dll')); $profile = [Collections.Generic.List[object]]::new()
            $convolutionCache = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal); $adaInCache = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
            $generatorBlockCache = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal); $weightCache = [Collections.Generic.Dictionary[string, float[]]]::new([StringComparer]::Ordinal); $checkpoint = @{ Tensors = @{} }
            foreach ($key in $Package.GetManifestResourceNames()) {
                if (!$key.StartsWith('decoder.module.generator.', [StringComparison]::Ordinal)) { continue }; if ($key.EndsWith('.br')) { $key = $key.Substring(0, $key.Length - 3) }
                $reader = [IO.BinaryReader]::new((Open-HeartStream $Package $key))
                try { $shape = [int[]]::new($reader.ReadInt32()); $count = 1; for ($i = 0; $i -lt $shape.Length; $i++) { $shape[$i] = $reader.ReadInt32(); $count *= $shape[$i] }; $values = Read-StudentVector $reader.ReadBytes(4 * $count); if ($values.Length -ne $count) { throw "Invalid tensor $key" } } finally { $reader.Dispose() }
                $checkpoint.Tensors[$key] = @{ Shape = $shape }; $weightCache.Add($key, $values)
            }
            function Read-OfflineWeight([string] $Name) { if (!$weightCache.ContainsKey($Name)) { throw "Missing weight $Name" }; , $weightCache[$Name] }
            . Initialize-HeartConvolutionBindings $assembly; . Initialize-HeartRenderBindings $assembly
        }
    }
}

# The 510 rows of 128 acoustic numbers a voice gives the generator. One recovered row serves every length.
function Open-KokorokuVoice($System, [string] $Name) {
    Use-KokorokuPart $System "Voice:$Name" {
        $about = $System.Manifest.Voices[$Name]; if (!$about) { throw "Kokoroku.psd1 names no voice $Name." }
        if ($about.Form -ceq 'Package') { return , (Open-KokorokuPronunciation $System 'Shipping').Styles }
        if ($about.Form -ceq 'Pack') { $state = Test-KokorokuResource $System $about.Resource $true; if ($state -cne 'Here') { throw "FAIL_VOICE_PACK $Name is $($state.ToLowerInvariant()) at $(Get-KokorokuPath $System $System.Manifest.Resources[$about.Resource])" }; return , (Read-KokoroVoicePack (Get-KokorokuPath $System $System.Manifest.Resources[$about.Resource])) }
        $row = Read-StudentVector (Read-KokorokuResource $System $about.Resource); $rows = [float[]]::new(65280); for ($i = 0; $i -lt 510; $i++) { [Array]::Copy($row, 0, $rows, 128 * $i, 128) }; , $rows
    }
}

# The original Kokoro in its own module, from tools/Invoke-KokoroPrecomputedDecoder.ps1. Any of its stages runs on what the
# stages before it made, whoever made that: no durations gives its timing, durations give its pitch and energy, and all three
# give its field. A voice pack brings its own delivery. Any other voice has Heart's.
function Invoke-KokorokuStock($System, [string] $Phones, [float[]] $Style, [int[]] $Durations, [float[]] $Pitch, [float[]] $Energy) {
    $stock = Use-KokorokuPart $System 'Stock' {
        foreach ($name in 'StockCheckpoint', 'StockConfig', 'StockList', 'StockKernel') { $state = Test-KokorokuResource $System $name $true; if ($state -cne 'Here') { throw "FAIL_STOCK $name is $($state.ToLowerInvariant())." } }
        $packs = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal); foreach ($name in $System.Manifest.VoicePacks.SHA256.Keys) { $packs[$name] = $System.Manifest.VoicePacks.SHA256[$name] }
        New-Module -ArgumentList "$($System.Root)/tools/Invoke-KokoroPrecomputedDecoder.ps1", ([IO.Path]::GetFullPath("$(Get-KokorokuPath $System $System.Manifest.Resources.StockList)/../..")), (Get-KokorokuPath $System $System.Manifest.Resources.StockKernel), "$($System.Root)/build/stock", $packs -ScriptBlock {
            param($Script, $Files, $Kernel, $Work, $Packs)
            . $Script -Mode Library -InputRepository $Files -CompiledAssembly $Kernel -OutputDirectory $Work -VoicePins $Packs -Threads 8 -Seed 17
            Set-StrictMode -Off; $readRow = ${function:Read-OfflineVoiceRow}; $script:KokorokuAcoustic = $null
            function Read-OfflineVoiceRow([string] $Voice, [int] $PhonemeCount) { $row = & $readRow $Voice $PhonemeCount; if ($null -ne $script:KokorokuAcoustic) { $row.Acoustic = $script:KokorokuAcoustic }; $row }
        }
    }
    $named = $System.Composition.Voice; $voice = $System.Manifest.VoicePacks.SHA256.ContainsKey($named) ? $named : 'af_heart'
    & $stock { param($p, $v, $s, $d, $f, $n) $script:KokorokuAcoustic = $s; $profile.Clear(); $more = @{}; if ($null -ne $d) { $more.SuppliedDurations = $d }; if ($null -ne $f) { $more.SuppliedF0 = $f; $more.SuppliedN = $n; $more.SkipGenerator = $true } else { $more.SkipDecoder = $true }; Invoke-OfflineSpeech -Phonemes $p -Voice $v @more } $Phones $voice $Style $Durations $Pitch $Energy
}

# One stretch of text to generator input, a stage at a time. With the shipping choices it is ConvertTo-StudentHeartInput, and
# with the baseline's it is Invoke-StudentTimingCandidate, number for number. Clock receives milliseconds by stage.
# The Hexagon generator's host coefficients, prepared where the text is read. -Tables are the generator's own tables, for
# each channel's S. -Interpreted runs the kernel from this script instead of its compiled realization, to compare the two.
function Open-KokorokuGeneratorStyle($System, [byte[]] $Tables, [switch] $Interpreted) {
    Use-KokorokuPart $System 'GeneratorStyle' {
        $package = Open-KokorokuPackage $System; $names = [Collections.Generic.HashSet[string]]::new([string[]]@($package.GetManifestResourceNames().ForEach({ $_ -creplace '\.br$', '' })))
        $tensor = { param([string] $Name) $bytes = Read-HeartResource $package $Name; $from = 4 * (1 + [BitConverter]::ToInt32($bytes, 0)); $values = [float[]]::new(($bytes.Length - $from) / 4); [Buffer]::BlockCopy($bytes, $from, $values, 0, $bytes.Length - $from); , $values }
        $kernel = $Interpreted ? [StudentGeneratorStyle] : (Open-KokorokuKernel $System 'GeneratorStyleKernel' 'StudentGeneratorStyle')
        $lines = @([Text.Encoding]::UTF8.GetString((Read-KokorokuResource $System 'GeneratorSites')).Split("`n").Where({ $_ -and !$_.StartsWith('#') }))
        $fc = [float[][]]::new($lines.Count); $bias = [float[][]]::new($lines.Count); $alpha = [float[][]]::new($lines.Count); $normWeight = [float[][]]::new($lines.Count); $normBias = [float[][]]::new($lines.Count)
        $sites = [int[]]::new(3 * $lines.Count); $steps = [Collections.Generic.List[int]]::new()
        for ($i = 0; $i -lt $lines.Count; $i++) {
            $module, $block, $stage, $width, $record, $km = $lines[$i].Trim().Split(' ')
            $half = 1 + [int]$stage % 2; $pair = [int][Math]::Floor([int]$stage / 2); $at = "decoder.module.generator.$module.$block"; $prefix = "$at.adain$half.$pair"
            $alpha[$i] = & $tensor "$at.alpha$half.$pair"; $fc[$i] = $kernel::Turn((& $tensor "$prefix.fc.weight"), 128); $bias[$i] = & $tensor "$prefix.fc.bias"
            $normWeight[$i] = $names.Contains("$prefix.norm.weight") ? (& $tensor "$prefix.norm.weight") : [float[]]::new(0)
            $normBias[$i] = $names.Contains("$prefix.norm.bias") ? (& $tensor "$prefix.norm.bias") : [float[]]::new(0)
            $sites[3 * $i] = [int]$width; $sites[3 * $i + 1] = [int]$record; $sites[3 * $i + 2] = [int]$km
            for ($ch = 0; $ch -lt [int]$width; $ch++) { $steps.Add([BitConverter]::ToInt32($Tables, [int]$record + 32 * $ch + 12)) }
        }
        $raw = Read-KokorokuResource $System 'HeartLevels'; $levels = [float[]]::new($raw.Length / 4); [Buffer]::BlockCopy($raw, 0, $levels, 0, $raw.Length)
        [pscustomobject]@{ Kernel = $kernel; Fc = $fc; Bias = $bias; Alpha = $alpha; NormWeight = $normWeight; NormBias = $normBias; Sites = $sites; Steps = $steps.ToArray(); Levels = $levels; Voices = [Collections.Generic.Dictionary[string, long[]]]::new([StringComparer]::Ordinal) }
    }
}
# One passage's 110,592 bytes of K/M/S, for its voice row and pitch.
function Get-KokorokuGeneratorCoefficients($Style, [float[]] $VoiceRow, [float[]] $Pitch) {
    # A voice row's share is 2.4 million products that no passage changes, so it is worked out once and kept. The commas keep the
    # kernel's arrays whole: the pipeline would otherwise unroll 110,592 bytes into an object[] of boxed bytes.
    $row = [byte[]]::new(4 * $VoiceRow.Length); [Buffer]::BlockCopy($VoiceRow, 0, $row, 0, $row.Length); $key = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($row))
    if (!$Style.Voices.ContainsKey($key)) { if ($Style.Voices.Count -ge 64) { $Style.Voices.Clear() }; $Style.Voices[$key] = $Style.Kernel::Voice($Style.Fc, $Style.Bias, $Style.Alpha, $Style.NormWeight, $Style.NormBias, $Style.Sites, $VoiceRow) }
    return , ($Style.Kernel::Levels($Style.Voices[$key], $Style.Sites, $Style.Steps, $Style.Levels, $Pitch))
}

function Invoke-KokorokuStages($System, [string] $Text, $Clock = @{}, $Hesitations = $null, [bool] $Measure = $false, $Reading = $null) {
    $choose = $System.Composition; $watch = [Diagnostics.Stopwatch]::StartNew(); $lap = { param($n) $Clock[$n] += $watch.Elapsed.TotalMilliseconds; $watch.Restart() }
    $front = Open-KokorokuPronunciation $System $choose.Pronunciation; $package = Open-KokorokuPackage $System
    $kernel = Open-KokorokuKernel $System 'StudentProsody' 'StudentAcousticField'; $model = Use-KokorokuPart $System 'Model' { Open-StudentHeart $package }
    $split = if ($choose.Pitch -ceq 'Steady' -or $choose.Field -ceq 'Split') { Use-KokorokuPart $System 'Split' { Open-StudentFieldSplit (Open-KokorokuKernel $System 'StudentFieldSplit' 'StudentFieldSplit') $model } }
    $decoder = if ($choose.Field -cnotin 'Shipping', 'Split', 'Stock') { Use-KokorokuPart $System "Field:$($choose.Field)" { $d = Open-StudentSmallDecoder (Open-KokorokuKernel $System 'SmallDecoderKernel' 'StudentSmallDecoder') (Open-KokorokuKernel $System 'TextKernel' 'StudentTextOperation') (Read-KokorokuResource $System "Decoder$($choose.Field -ceq 'Streaming' ? 'Balanced' : $choose.Field)"); if ($choose.Field -ceq 'Streaming') { Set-StudentSteadyLevels $d (Read-KokorokuResource $System 'DecoderLevels') }; $d } }
    $styles = Open-KokorokuVoice $System $choose.Voice; & $lap 'Opening'

    $read = $front.Pronounce.Invoke($Text)
    $lists = $choose.Pronunciation -ceq 'Objects' ? (Use-KokorokuPart $System 'Contexts' { Open-StudentContexts ([Text.Encoding]::UTF8.GetString((Read-KokorokuResource $System 'ContextTypes'))) }) : $null
    $kinds = if ($lists) { Use-KokorokuPart $System 'Kinds' { $lexicon = (Open-StudentPronunciation $package).Pronounce.Method.DeclaringType.Assembly.GetType('Lexicon', $true); [Func[string, int]]{ param($w) if ($w.EndsWith("'s")) { $w = $w.Substring(0, $w.Length - 2) }; $id = $lexicon::Find($w); $id -lt 0 ? 0 : $lexicon::Capabilities($id) -band 7 }.GetNewClosure() } }
    $turned = @(if ($lists -and $choose.Timing -ceq 'Context' -and $read.Complete) { $turns = $Reading ? $Reading.Turns : $null; if (!$turns) { $turns = [StudentTurns]::new($lists); $turns.Kind = $kinds; $turns.Reading = $Reading; if ($Reading) { $Reading.Turns = $turns } }; Read-StudentTurns $turns $read })
    $commas = @(if ($lists -and $choose.Timing -ceq 'Context' -and $read.Complete) { Read-StudentCommas (Use-KokorokuPart $System 'Commas' { [StudentCommas]::new([Text.Encoding]::UTF8.GetString((Read-KokorokuResource $System 'CommaRules')), $System.Manifest.Resources.CommaRules.SHA256.Substring(0, 12), $lists) }) $read })
    if ($lists -and $choose.Timing -ceq 'Context' -and $read.Complete) {
        $commas = @(@($commas) + @(Read-StudentBreaths (Use-KokorokuPart $System 'Breaths' { $made = [StudentBreaths]::new([Text.Encoding]::UTF8.GetString((Read-KokorokuResource $System 'BreathRules')), $System.Manifest.Resources.BreathRules.SHA256.Substring(0, 12), $lists); $made.Kind = $kinds; $made }) $read $Reading ([int[]]@($commas.Where({ $_.Rest -lt 100 }).ForEach({ $_.Word })))) | Sort-Object Word)
    }
    $phones = [string]$read.KokoroPhones; if (!$read.Complete -or !$phones -or $phones.Length -gt 510) { throw 'FAIL_PHONEMIZER' }; & $lap 'Pronunciation'
    $ours = $choose.Timing -cnotin 'Shipping', 'Stock'; $asks = $choose.Timing -ceq 'Shipping' -or $choose.Pitch -cne 'Stock' -or $choose.Field -cin 'Shipping', 'Split'
    # What this voice's tables can take. Curly quotes are read as straight ones. A dash, a bracket or a trailing off is said as a
    # comma, and a trailing off at the end as a full stop. Read keeps what the front end asked for.
    if ($ours) {
        $phones = $phones.Replace([char]0x201C, [char]0x22).Replace([char]0x201D, [char]0x22)
        if ($phones.IndexOfAny([char[]](0x2014, 0x2026, 40, 41)) -ge 0) {
            $said = $phones.ToCharArray(); $last = $said.Length - 1; while ($last -ge 0 -and [int]$said[$last] -in 32, 34) { $last-- }
            for ($i = 0; $i -lt $said.Length; $i++) { if ([int]$said[$i] -in 0x2014, 0x2026, 40, 41) { $said[$i] = $i -eq $last ? [char]46 : [char]44 } }; $phones = [string]::new($said)
        }
    }
    $count = $phones.Length + 2; $tokens = [int[]]::new($count)
    for ($i = 0; $i -lt $phones.Length; $i++) { $symbol = [string]$phones[$i]; if (!$front.Vocab.Contains($symbol)) { throw "FAIL_UNKNOWN_TOKEN $symbol" }; $tokens[$i + 1] = $front.Vocab[$symbol] }
    $rows = [int[]]::new(23 * $count); $durationRows = [int[]]::new(23 * $count); $motionRows = [int[]]::new(8 + 85 * $count); $values = [double[]]::new(23 * $count); $factors = [float[]]::new(23 * $count); $unsupported = [int[]]::new($count); $index = $model.Index
    # The tables' context, unless every stage that reads it was swapped out.
    # The pitch tables hold too little evidence for the sound in vision, so pitch alone looks z up in its place. The sound is still said.
    $ask = $tokens; if ($ours -and $choose.Field -cnotin 'Shipping', 'Split' -and $phones.IndexOf([char]0x292) -ge 0) { $ask = [int[]]$tokens.Clone(); for ($i = 0; $i -lt $phones.Length; $i++) { if ([int]$phones[$i] -eq 0x292) { $ask[$i + 1] = $front.Vocab['z'] } } }
    $weak = !$asks ? 0 : $kernel::Resolve($ask, $index.Keys, $index.Bindings, $index.Fixed, $model.Duration.Support, $rows, $durationRows, $motionRows, $values, $factors, $unsupported)
    if ($weak -lt 0) { throw "FAIL_INSUFFICIENT_DATA at token $(-1 - $weak) (symbol $($phones[-2 - $weak]))" }; [Array]::Resize[int]([ref]$unsupported, $weak)

    $style = [float[]]::new(128); [Array]::Copy($styles, 128 * ($phones.Length - 1), $style, 0, 128)
    $contexts = $null
    if ($choose.Timing -ceq 'Stock') { $durations = [int[]](Invoke-KokorokuStock $System $phones $style).Durations }
    elseif ($ours) { $table = Use-KokorokuPart $System "Timing:$($choose.Timing)" { Read-StudentTimingTable (Read-HeartResource $package "Timing$($choose.Timing)") }; $durations = (Get-StudentTiming (Open-KokorokuKernel $System 'StudentTiming' 'StudentTiming') $table $phones).Durations; if ($choose.Pronunciation -ceq 'Objects') { $contexts = Find-StudentContexts $lists $read; foreach ($w in $turned.Word) { $contexts.Types[$w] = $contexts.Types[$w] -band -bnot 1024 }; Set-StudentRests ([string]$read.KokoroPhones) $durations $contexts; if ($commas) { Set-StudentCommaRests $commas $phones $durations $contexts } } } else { $durations = $kernel::Duration($durationRows, $values, $model.Duration.Weights) }
    $questions = @(if ($choose.Pronunciation -ceq 'Objects' -and $choose.Pitch -cne 'Stock' -and $phones.Contains('?')) { Find-StudentQuestions $read }); if ($questions) { $endings = if ($contexts -and $choose.Pitch -cin 'Learned', 'Lively') { Use-KokorokuPart $System 'QuestionEndings' { [StudentQuestionEndings]::new([Text.Encoding]::UTF8.GetString((Read-KokorokuResource $System 'QuestionEndings'))) } }; if ($endings) { Set-StudentQuestionShapes $questions $endings $contexts $phones $Reading } else { Set-StudentQuestionEnds $questions $Reading }; Set-StudentTurnTime $questions $phones $durations }
    # What is leaned on is also held: 175 ms at least, and a question word 250.
    foreach ($lean in $turned) { if (!$contexts) { break }; $have = 0; $vowel = -1; for ($i = $contexts.From[$lean.Word]; $i -le $contexts.To[$lean.Word]; $i++) { $have += $durations[$i + 1]; if ($vowel -lt 0 -and 'AIOWYaeiouæɑɐɒɔəɚɛɜɪʊʌᵻ'.IndexOf($phones[$i]) -ge 0) { $vowel = $i } }; if ($vowel -ge 0 -and $have -lt $lean.Least) { $durations[$vowel + 1] += $lean.Least - $have } }
    $openings = @(if ($ours -and $contexts -and $choose.Pitch -cne 'Stock') { Find-StudentOpenings $contexts $phones }); if ($openings) { Set-StudentOpeningTime $openings $durations }; if ($ours -and $contexts) { Set-StudentTagTime $contexts $phones $durations }
    $lone = if ($ours -and $contexts -and $Reading -and $choose.Pitch -cin 'Learned', 'Lively', 'Californian' -and $contexts.Types.Where({ $_ -band 4096 })) { Use-KokorokuPart $System 'LoneReplies' { [StudentLoneReplies]::new([Text.Encoding]::UTF8.GetString((Read-KokorokuResource $System 'LoneReplies'))) } }; if ($lone) { Set-StudentLoneTime $lone $contexts $phones $durations $Reading }
    $spans = if ($Reading -and $contexts -and $contexts.Words.Count) { Set-StudentReadingTime $Reading $phones $durations $contexts }; if ($ours -and $contexts) { Set-StudentErTime $phones $durations }
    if ($Hesitations) { Set-StudentHesitations $Hesitations.Asked $Hesitations.Kinds $read $durations $Hesitations.Seen }; & $lap 'Timing'
    if ($Measure) { return [pscustomobject]@{ Read = $read; Phones = $phones; Durations = $durations; Questions = $questions; Contexts = $contexts; Commas = $commas } }
    if ($choose.Pitch -ceq 'Stock') { $curves = Invoke-KokorokuStock $System $phones $style $durations; $pitch = [float[]]$curves.F0; $energy = [float[]]$curves.N }
    else {
        $curves = $kernel::Motion($durations, $values, $motionRows, $model.Motion.Weights); if ($null -ne $model.Calibration) { $kernel::Calibrate($curves, $model.Calibration) }
        $ticks = [int]($curves.Length / 2); $pitch = [float[]]::new($ticks); $energy = [float[]]::new($ticks); [Array]::Copy($curves, 0, $pitch, 0, $ticks); [Array]::Copy($curves, $ticks, $energy, 0, $ticks)
    }
    if ($choose.Pitch -ceq 'Steady') { $pitch = $split.Kernel::Smooth($pitch) }
    if ($choose.Pitch -cin 'Learned', 'Lively', 'Californian' -and $contexts) { Set-StudentMelody (Use-KokorokuPart $System 'OpenMelody' { Open-StudentMelody $System }) $contexts $phones $durations $pitch $energy $System.Manifest.Stages.Pitch[$choose.Pitch].Range; Set-StudentDips (Use-KokorokuPart $System 'Dips' { Read-StudentDips ([Text.Encoding]::UTF8.GetString((Read-KokorokuResource $System 'EnergyDips'))) }) $phones $durations $energy }
    if ($spans) { Set-StudentReadingPitch $spans $durations $pitch 196.7 }
    if ($contexts -and $System.Manifest.Stages.Pitch[$choose.Pitch].Accents) { Set-StudentAccents (Use-KokorokuPart $System 'Leans' { [StudentLeans]::new([Text.Encoding]::UTF8.GetString((Read-KokorokuResource $System 'WordLeans'))) }) $contexts $phones $durations $pitch $energy $Reading $System.Manifest.Stages.Pitch[$choose.Pitch].Accents }
    if ($turned -and $contexts -and $choose.Pitch -cne 'Stock') { Set-StudentLeaned @($turned.Where({ ($contexts.Types[$_.Word] -band 64) -eq 0 })) $contexts $phones $durations $pitch $energy }
    if ($contexts -and $choose.Pitch -cin 'Learned', 'Lively', 'Californian') { if ($lone) { Set-StudentLoneReplies $lone $contexts $phones $durations $pitch $Reading } else { Set-StudentLoneFalls $contexts $phones $durations $pitch } }
    if ($questions) { if ($endings) { Set-StudentQuestionVoice $questions $contexts $phones $durations $pitch $energy; $plain = $questions.Where({ !$_.Shape }); if ($plain) { Set-StudentAskingHeight $plain $phones $durations $pitch $Reading } } else { Set-StudentRises $questions $phones $durations $pitch $energy $contexts $Reading ($choose.Pitch -ceq 'Californian') } }
    if ($Hesitations) { Set-StudentClimbs $Hesitations.Asked.Where({ $_.At -ge 0 -and !$Hesitations.Done.Contains($_) }) $durations $pitch $energy; foreach ($h in $Hesitations.Asked) { if ($h.At -ge 0) { $null = $Hesitations.Done.Add($h) } } }; & $lap 'Pitch'
    if ($openings) { Set-StudentOpeningVoice $openings $durations $pitch $energy }
    if ($choose.Pitch -cin 'Learned', 'Lively', 'Californian' -and $contexts) { Set-StudentVoicing (Use-KokorokuPart $System 'Voicing' { [StudentVoicing]::new([Text.Encoding]::UTF8.GetString((Read-KokorokuResource $System 'VoiceRules'))) }) $phones $durations $pitch }
    # Every rule above speaks at Heart's height. Another voice says the same melody at its own, by the ratio of the two middles.
    $height = $System.Manifest.VoicePacks.Height ? $System.Manifest.VoicePacks.Height[$choose.Voice] : $null; if ($height -and $choose.Pitch -cin 'Learned', 'Lively', 'Californian') { for ($t = 0; $t -lt $pitch.Length; $t++) { if ($pitch[$t] -ge 40) { $pitch[$t] *= $height } } }
    if ($decoder) { $field = Invoke-StudentSmallDecoder $decoder $tokens $durations $pitch $energy }
        elseif ($choose.Field -ceq 'Stock') { $field = [float[]](Invoke-KokorokuStock $System $phones $style $durations $pitch $energy).Features }
        elseif ($choose.Field -ceq 'Split') { $field = $split.Kernel::Play($tokens, $durations, $split.Kernel::Add($rows, $factors, $split.Rows), $pitch, $energy, $split.Steady, $split.Columns) }
        else { $field = $kernel::Predict($tokens, $durations, $kernel::Encode($rows, $factors, $model.Coefficients), $pitch, $energy, $model.Mean, $model.Scale, $model.Bias, $model.Indices, $model.Weights) }
    & $lap 'Field'
    [pscustomobject]@{ Read = $read; Phones = $phones; Durations = $durations; F0 = $pitch; N = $energy; Field = $field; Style = $style; Unsupported = $unsupported; Questions = $questions; Contexts = $contexts; Commas = $commas }
}

# Text to speech with everything that was decided on the way. Without Sound it stops before the generator.
function Invoke-KokorokuSpeech($System, [string] $Text, [bool] $Sound = $true, $Hold = $null, $Reading = $null) {
    $hesitations = $null
    if ($Hold) {
        $kinds = Use-KokorokuPart $System 'Hesitations' { Read-StudentHesitations ([Text.Encoding]::UTF8.GetString((Read-KokorokuResource $System 'Hesitations'))) }
        $asked = [StudentHesitation[]]@(foreach ($h in @($Hold)) { $made = [StudentHesitation]@{ Kind = $h.Kind ?? 'Hesitation'; Word = $h.Word; Nth = $h.Nth ?? 1; Amount = $h.Amount ?? 1 }; if (!$kinds.ContainsKey($made.Kind)) { throw "No hesitation $($made.Kind). The kinds are $(@($kinds.Keys | Sort-Object) -join ', ')." }; if ($made.Amount -lt 0 -or $made.Amount -gt 4) { throw 'Amount goes from 0 to 4.' }; $made })
        $hesitations = @{ Asked = $asked; Kinds = $kinds; Seen = [Collections.Generic.Dictionary[string, int]]::new([StringComparer]::Ordinal); Done = [Collections.Generic.HashSet[object]]::new() }
    }
    $clock = [ordered]@{}; $pieces = [Collections.Generic.List[object]]::new(); $speak = { param($t) $p = Invoke-KokorokuStages $System $t $clock $hesitations $false $Reading; $pieces.Add($p); $p }.GetNewClosure()
    $laughs = if ($System.Composition.Gestures -ceq 'Laughs') { Use-KokorokuPart $System 'Laughs' { @{ Short = Read-StudentGestureInput (Read-KokorokuResource $System 'LaughShort'); Long = Read-StudentGestureInput (Read-KokorokuResource $System 'LaughLong'); Style = [float[]](Open-KokorokuVoice $System $System.Composition.Voice)[0..127] } } }
    $made = if ($laughs) { ConvertTo-StudentGesturedInput $Text $speak $laughs } else { & $speak $Text }
    foreach ($h in $hesitations.Asked) { if ($h -and $h.At -lt 0) { throw "'$($h.Word)' is not in the text $($h.Nth) time$($h.Nth -gt 1 ? 's' : '')." } }
    $audio = $null
    if ($Sound) {
        $generator = Open-KokorokuGenerator $System; $watch = [Diagnostics.Stopwatch]::StartNew()
        $audio = & $generator { param($f, $s, $p) $profile.Clear(); $draw = New-OfflineDraws (300 * $p.Length); [float[]] $pcm = Invoke-OfflineGenerator $f $s $p $draw.Uniform $draw.Harmonic $draw.Extra; , $pcm } $made.Field $made.Style $made.F0
        if ($made.PSObject.Properties['Gain']) { Set-StudentGain $audio $made.Gain }; $clock['Generator'] = $watch.Elapsed.TotalMilliseconds
    }
    $have = { param($p, $n) if ($p.Read.PSObject.Properties[$n]) { $p.Read.$n } }; $said = [Collections.Generic.List[object]]::new(); $timing = [Collections.Generic.List[object]]::new()
    foreach ($p in $pieces) {
        foreach ($t in $p.Read.Tokens) { if ($t.Word -and $t.Pron) { $why = @(foreach ($d in @(& $have $p 'Decisions') + @(& $have $p 'Names')) { if ($d -and $d.At -eq $t.SourceStart) { "$($d.Basis): $($d.Status)" } }); $said.Add([pscustomobject]@{ Word = [string]$t.Word; Sound = [string]$t.Pron; Source = [string]$t.PronunciationSource; Alternatives = @($t.Alternatives); Because = $why }) } }
        for ($i = 0; $i -lt $p.Durations.Length; $i++) { $timing.Add([pscustomobject]@{ Phone = $i -and $i -le $p.Phones.Length ? [string]$p.Phones[$i - 1] : ''; Ticks = $p.Durations[$i]; Milliseconds = 25 * $p.Durations[$i] }) }
    }
    $hash = { param($v) if ($null -ne $v) { $b = [byte[]]::new(4 * $v.Length); [Buffer]::BlockCopy($v, 0, $b, 0, $b.Length); [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($b)) } }
    [pscustomobject]@{
        PSTypeName = 'Kokoroku.Speech'; Text = $Text; Phones = ($pieces.Phones -join ' '); Words = @(@($pieces).ForEach({ & $have $_ 'Words' })); Pronunciations = $said.ToArray(); Numbers = @(@($pieces).ForEach({ & $have $_ 'Numbers' }))
        Gestures = @(if ($made.PSObject.Properties['Gestures']) { $made.Gestures }); Hesitations = @(if ($hesitations) { $hesitations.Asked }); Questions = @(@($pieces).ForEach({ $_.Questions })); Contexts = @(@($pieces).ForEach({ $_.Contexts })); Timing = $timing.ToArray(); Pitch = $made.F0; Energy = [float[]]@(@($pieces).ForEach({ $_.N })); Field = $made.Field; Style = $made.Style; Audio = $audio; Seconds = $made.F0.Length / 80
        Status = ($pieces | Measure-Object { $_.Unsupported.Length } -Sum).Sum ? 'PROVISIONAL_CONTEXT_BACKOFF' : 'PROVISIONAL_SUPPORTED'; Milliseconds = $clock
        Provenance = [pscustomobject]@{ Text = $Text; Hesitations = @(if ($hesitations) { $hesitations.Asked | Select-Object Kind, Word, Nth, Amount }); Composition = [ordered]@{} + $System.Composition; Source = $System.SourceSHA256; Package = $System.Manifest.Resources.Package.SHA256; Field = & $hash $made.Field; Audio = & $hash $audio }
    }
}

# Any text as passages that each fit the generator's window, with every rest counted: Limit is in its ticks, 80 a second. A passage
# ends where the text rests anyway: after a sentence when one ends in the second half of the window, else after a mark inside
# one, else between two words. Each is timed as it will be spoken, not guessed from its letters. Rest is the silence that closes a
# passage and opens the next. Only for as long as the generator has a window: the stream needs no passages.
class StudentPassage {
    StudentPassage() {}
    [string] $Text
    [int] $At                 # where it begins in the whole text
    [int] $Ticks              # how long it is, 80 a second
    [string] $Ends            # Text, Sentence, Mark or Word: what it was cut after
    [int] $Rest               # silence from its last sound to the next passage's first, 80 a second
}
function Split-KokorokuText($System, [string] $Text, [int] $Limit = 942) {
    $breaks = [Collections.Generic.List[object]]::new(); $close = '["\u201D\u2019'')\]]*'
    foreach ($m in [regex]::Matches($Text, "[.!?\u2026]+$close(?=\s)|\n\s*\n|[,;:]$close(?=\s)|\u2014$close|\s(?=\S)")) {
        $end = $m.Index + $m.Length; $c = $m.Value[0]; $rank = $c -cin ',', ';', ':', [char]0x2014 ? 2 : [char]::IsWhiteSpace($c) ? ($m.Value.Contains([char]10) -and $m.Length -gt 1 ? 3 : 1) : 3
        # The point of Mr. or of an initial ends nothing, and neither does a mark that a small letter follows, as in "No!" he said.
        if ($rank -eq 3 -and $c -ceq '.' -and [regex]::IsMatch($Text.Substring([Math]::Max(0, $m.Index - 8), $m.Index - [Math]::Max(0, $m.Index - 8)), '(?:^|[^\p{L}])(?:Mr|Mrs|Ms|Dr|Prof|Rev|Hon|Capt|Cmdr|Cdr|Lt|Col|Gen|Maj|Sgt|Cpl|Adm|Ens|St|Gov|Sen|Rep|Messrs|Mme|Mlle|vs|\p{Lu})$')) { continue }
        if ($rank -eq 3) { $n = $end; while ($n -lt $Text.Length -and !([char]::IsLetterOrDigit($Text[$n]))) { $n++ }; if ($n -lt $Text.Length -and [char]::IsLower($Text[$n])) { $rank = 2 } }
        $breaks.Add([pscustomobject]@{ End = $end; Rank = $rank })
    }
    $breaks.Add([pscustomobject]@{ End = $Text.Length; Rank = 4 })
    $measure = { param($from, $to) $said = ($Text.Substring($from, $to - $from) -replace '\s+', ' ').Trim(); if ($said -cnotmatch '[\p{L}\p{N}]') { return }
        $r = Invoke-KokorokuStages $System $said @{} $null $true; $ticks = 0; foreach ($d in $r.Durations) { $ticks += 2 * $d }
        # Silence outside the first and last sounds, and the edges with it.
        $open = 0; while (' "().,!?;:'.IndexOf($r.Phones[$open]) -ge 0) { $open++ }; $lead = 0; for ($i = 0; $i -le $open; $i++) { $lead += 2 * $r.Durations[$i] }
        $shut = $r.Phones.Length - 1; while (' "().,!?;:'.IndexOf($r.Phones[$shut]) -ge 0) { $shut-- }; $tail = 0; for ($i = $shut + 2; $i -lt $r.Durations.Length; $i++) { $tail += 2 * $r.Durations[$i] }
        [pscustomobject]@{ Text = $said; Ticks = $ticks; Lead = $lead; Tail = $tail } }
    $made = [Collections.Generic.List[StudentPassage]]::new(); $from = 0; $next = 0; $pace = 5.0; $before = 0
    while ($from -lt $Text.Length) {
        $best = $null; $most = [int]($Limit / $pace); $tries = 0; $over = [int]::MaxValue
        while ($tries++ -lt 12) {
            $pick = $null; $sentence = $null; $mark = $null; $word = $null
            for ($b = $next; $b -lt $breaks.Count; $b++) {
                $break = $breaks[$b]; $size = $break.End - $from; if ($break.End -ge $over -or ($size -gt $most -and ($word -or $mark -or $sentence))) { break }
                if ($break.Rank -ge 3) { $sentence = $b } elseif ($break.Rank -eq 2) { $mark = $b } else { $word = $b }
                if ($size -gt $most) { break }
            }
            # What is left may be shorter than half a window. Then the end is the place, and not the word before it.
            $half = $from + $most / 2; $pick = $null -ne $sentence -and ($breaks[$sentence].End -ge $half -or $breaks[$sentence].Rank -eq 4) ? $sentence : $null -ne $mark -and ($breaks[$mark].End -ge $half) ? $mark : $word ?? $mark ?? $sentence
            if ($null -eq $pick) { throw "No place to cut at character $from fits $Limit ticks." }; if ($best -and $best.Break -ge $pick) { break }
            $one = & $measure $from $breaks[$pick].End; if (!$one) { $best = [pscustomobject]@{ Break = $pick; One = $null }; break }
            if ($one.Ticks -gt $Limit) { $over = $breaks[$pick].End; if ($best) { break }; $most = [Math]::Max(1, [int](0.97 * $most * $Limit / $one.Ticks)); $most = [Math]::Min($most, $over - $from - 1); continue }
            $best = [pscustomobject]@{ Break = $pick; One = $one }; $pace = 0.7 * $pace + 0.3 * $one.Ticks / ($breaks[$pick].End - $from); $most = [int](0.99 * $Limit * ($breaks[$pick].End - $from) / $one.Ticks)
        }
        if (!$best) { throw "No place to cut at character $from fits $Limit ticks." }
        if ($best.One) {
            if ($made.Count) { $made[-1].Rest = $before + $best.One.Lead }; $before = $best.One.Tail
            $made.Add([StudentPassage]@{ Text = $best.One.Text; At = $from; Ticks = $best.One.Ticks; Ends = @{ 1 = 'Word'; 2 = 'Mark'; 3 = 'Sentence'; 4 = 'Text' }[[int]$breaks[$best.Break].Rank] })
        }
        $from = $breaks[$best.Break].End; $next = $best.Break + 1
    }
    , $made.ToArray()
}

# Two realizations of one stage on the same text, with every other stage alike.
function Compare-KokorokuStage($System, [string] $Stage, [string] $Left, [string] $Right, [string] $Text, [bool] $Sound = $false) {
    $a = Invoke-KokorokuSpeech (Select-Kokoroku $System @{ $Stage = $Left }) $Text $Sound; $b = Invoke-KokorokuSpeech (Select-Kokoroku $System @{ $Stage = $Right }) $Text $Sound
    $same = { param($x, $y) $x.Length -eq $y.Length -and [Linq.Enumerable]::SequenceEqual[float]([float[]]$x, [float[]]$y) }; $clock = ($a.Timing.Ticks -join ' ') -ceq ($b.Timing.Ticks -join ' '); $cents = $null; $off = $null
    if ($clock) {
        $sum = 0.0; $n = 0; for ($i = 0; $i -lt $a.Pitch.Length; $i++) { if ($a.Pitch[$i] -gt 40 -and $b.Pitch[$i] -gt 40) { $d = 1200 * [Math]::Log2($b.Pitch[$i] / $a.Pitch[$i]); $sum += $d * $d; $n++ } }; $cents = $n ? [Math]::Sqrt($sum / $n) : 0
        $ticks = $a.Pitch.Length; $lost = 0.0; $all = 0.0
        for ($c = 0; $c -lt 512; $c++) { $m = 0.0; for ($t = 0; $t -lt $ticks; $t++) { $m += $a.Field[$c * $ticks + $t] }; $m /= $ticks; for ($t = 0; $t -lt $ticks; $t++) { $x = [double]$a.Field[$c * $ticks + $t]; $d = $x - $b.Field[$c * $ticks + $t]; $lost += $d * $d; $all += ($x - $m) * ($x - $m) } }; $off = [Math]::Sqrt($lost / $all)
    }
    [pscustomobject]@{ Stage = $Stage; Left = $Left; Right = $Right; SamePhones = $a.Phones -ceq $b.Phones; SameTiming = $clock; SamePitch = & $same $a.Pitch $b.Pitch; PitchCents = $cents; SameField = & $same $a.Field $b.Field; FieldOff = $off; SameAudio = $Sound ? (& $same $a.Audio $b.Audio) : $null; LeftSpeech = $a; RightSpeech = $b }
}

# The same system with some stages changed. What is already open is shared.
function Select-Kokoroku($System, $Change) {
    $next = [ordered]@{}; foreach ($s in $System.Composition.Keys) { $next[$s] = $System.Composition[$s] }
    foreach ($s in $Change.Keys) { if (!$next.Contains($s)) { throw "No stage $s. The stages are $($next.Keys -join ', ')." }; $names = $s -ceq 'Voice' ? $System.Manifest.Voices.Keys : $System.Manifest.Stages[$s].Keys; if ($Change[$s] -cnotin $names) { throw "$s has no $($Change[$s]). It has $(@($names | Sort-Object) -join ', ')." }; $next[$s] = [string]$Change[$s] }
    New-KokorokuSystem $System.Manifest $System.Root $System.Assets $System.Source $System.SourceSHA256 $next $System.Cache $System.Packed
}

function New-KokorokuSystem($Manifest, [string] $Root, [string] $Assets, [string] $Source, [string] $SourceSHA256, $Composition, $Cache, [bool] $Packed) {
    $made = [pscustomobject]@{ PSTypeName = 'Kokoroku.System'; Composition = $Composition; Manifest = $Manifest; Root = $Root; Assets = $Assets; Source = $Source; SourceSHA256 = $SourceSHA256; Cache = $Cache; Packed = $Packed; Voices = [ordered]@{} }
    foreach ($name in $Manifest.Voices.Keys | Sort-Object) {
        $voice = [pscustomobject]@{ PSTypeName = 'Kokoroku.Voice'; Name = $name; Status = $Manifest.Voices[$name].Status; About = $Manifest.Voices[$name].About; System = $made }
        $voice | Add-Member ScriptMethod Speak { param([string] $Text) Invoke-KokorokuSpeech (Select-Kokoroku $this.System @{ Voice = $this.Name }) $Text $true }
        # Speech with some starts held: $voice.Hesitate('Is it safe?', @{ Kind = 'Hesitation'; Word = 'it'; Amount = 1 })
        # The next part of a longer reading. Reading remembers what was read so far; $system.Reading(seed) begins one.
        $voice | Add-Member ScriptMethod Read { param([string] $Text, $Reading, [bool] $Sound = $true) Invoke-KokorokuSpeech (Select-Kokoroku $this.System @{ Voice = $this.Name }) $Text $Sound $null $Reading }
        $voice | Add-Member ScriptMethod Hesitate { param([string] $Text, $Hold, [bool] $Sound = $true) Invoke-KokorokuSpeech (Select-Kokoroku $this.System @{ Voice = $this.Name }) $Text $Sound $Hold }
        $voice | Add-Member ScriptMethod Analyze { param([string] $Text) Invoke-KokorokuSpeech (Select-Kokoroku $this.System @{ Voice = $this.Name }) $Text $false }; $made.Voices[$name] = $voice
    }
    $made | Add-Member ScriptMethod With { param($Change) if ($Change -is [string]) { $Change = $this.Manifest.Compositions[$Change] ?? $(throw "No composition $Change.") }; Select-Kokoroku $this $Change }
    $made | Add-Member ScriptMethod Compare { param([string] $Stage, [string] $Left, [string] $Right, [string] $Text, [bool] $Sound = $false) Compare-KokorokuStage $this $Stage $Left $Right $Text $Sound }
    $made | Add-Member ScriptMethod Explain { param($Speech, [string] $Word) $Speech.Pronunciations.Where({ $_.Word -ceq $Word }); $Speech.Words.Where({ $_.Text -ceq $Word }) | Select-Object Text, Types, Pronunciations, Evidence, Status; $Speech.Numbers.Where({ $_.Written -ceq $Word }) | Select-Object Written, Role, Said, Evidence }
    $made | Add-Member ScriptMethod Read { param([string[]] $Sentences) & (Open-KokorokuPronunciation $this 'Objects').Passage.Read $Sentences }
    $made | Add-Member ScriptMethod Passages { param([string] $Text, [int] $Limit = 942) Split-KokorokuText $this $Text $Limit }
    $made | Add-Member ScriptMethod Save { param($Speech, [string] $Path) & (Open-KokorokuGenerator $this) { param($p, $a) Write-OfflineWave $p $a } $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path) $Speech.Audio }
    $made | Add-Member ScriptMethod Reading { param([long] $Seed = 1) [StudentReading]::new($Seed) }
    $made | Add-Member ScriptMethod Replay { param($Provenance) $again = Invoke-KokorokuSpeech (Select-Kokoroku $this $Provenance.Composition) $Provenance.Text ($null -ne $Provenance.Audio) $Provenance.Hesitations; [pscustomobject]@{ SameField = $again.Provenance.Field -ceq $Provenance.Field; SameAudio = $again.Provenance.Audio -ceq $Provenance.Audio; SameSource = $again.Provenance.Source -ceq $Provenance.Source; Speech = $again } }
    $made | Add-Member ScriptMethod Check { param([string] $Name) Test-KokorokuResource $this $Name $true }
    $made | Add-Member ScriptMethod Stock { param([string] $Phones, [float[]] $Style, [int[]] $Durations, [float[]] $Pitch, [float[]] $Energy) Invoke-KokorokuStock $this $Phones $Style $Durations $Pitch $Energy }
    $made | Add-Member ScriptMethod Open { param([string] $Name) , (Read-KokorokuResource $this $Name) }
    $made | Add-Member ScriptMethod Where { param([string] $Name) Get-KokorokuPath $this $this.Manifest.Resources[$Name] }
    $made | Add-Member ScriptMethod Parts { Get-KokorokuParts $this }
    $made
}

# Every realization of every stage, what is known about it, and whether its resources are here.
function Get-KokorokuParts($System) {
    $here = { param($needs) $gone = @(foreach ($n in $needs) { if ((Test-KokorokuResource $System $n) -cne 'Here') { $n } }); $gone.Count ? "missing $($gone -join ', ')" : 'here' }
    foreach ($stage in $System.Manifest.Stages.Keys | Sort-Object) { foreach ($name in $System.Manifest.Stages[$stage].Keys | Sort-Object) { $a = $System.Manifest.Stages[$stage][$name]; [pscustomobject]@{ Stage = $stage; Name = $name; Status = $a.Status; Resources = & $here $a.Needs; InUse = $System.Composition[$stage] -ceq $name; Open = $a.Open } } }
    foreach ($name in $System.Manifest.Voices.Keys | Sort-Object) { $a = $System.Manifest.Voices[$name]; [pscustomobject]@{ Stage = 'Voice'; Name = $name; Status = $a.Status; Resources = & $here @($a.Resource).Where({ $_ }); InUse = $System.Composition.Voice -ceq $name; Open = $a.Open } }
}

function Open-Kokoroku([string] $Source, [string] $Assets, [string] $Composition = 'Shipping') {
    $root = [IO.Path]::GetDirectoryName($Source); $packed = ![IO.File]::Exists("$root/Kokoroku.psd1")
    $cache = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    if ($packed) {
        # Packed: Kokoroku.ps1 beside Kokoroku.dll, which holds the manifest. Nothing outside the assembly can vouch for it, so
        # its digest is what it was found to be.
        $file = "$root/Kokoroku.dll"; if (![IO.File]::Exists($file)) { throw "FAIL_MISSING_PACKAGE Neither Kokoroku.psd1 nor Kokoroku.dll is beside $Source." }
        $cache['package'] = [Reflection.Assembly]::LoadFile($file); $text = [Text.Encoding]::UTF8.GetString((Read-HeartResource $cache['package'] 'Kokoroku.psd1')).TrimStart([char]0xFEFF)
        $manifest = [Management.Automation.Language.Parser]::ParseInput($text, [ref]$null, [ref]$null).Find({ $args[0] -is [Management.Automation.Language.HashtableAst] }, $false).SafeGetValue()
        $manifest.Resources['Package'].SHA256 = (Get-FileHash -LiteralPath $file).Hash
    } else { $manifest = Import-PowerShellDataFile "$root/Kokoroku.psd1" }
    if (!$Assets) { $Assets = $env:KOKOROKU_ASSETS ? $env:KOKOROKU_ASSETS : [IO.Path]::Combine($root, '..', $manifest.Assets) }
    if (!$manifest.Compositions.ContainsKey($Composition)) { throw "No composition $Composition. There are $(@($manifest.Compositions.Keys | Sort-Object) -join ', ')." }
    foreach ($name in $manifest.VoicePacks.SHA256.Keys) { $manifest.Resources["Pack:$name"] = @{ In = 'Assets'; File = "$($manifest.VoicePacks.Folder)/$name.pt"; SHA256 = $manifest.VoicePacks.SHA256[$name]; Kind = 'Voice' }; $manifest.Voices[$name] = @{ Form = 'Pack'; Resource = "Pack:$name"; Status = $manifest.VoicePacks.Status; About = "Kokoro $name"; Open = $manifest.VoicePacks.Open } }
    $all = [ordered]@{}; foreach ($s in 'Pronunciation', 'Timing', 'Pitch', 'Field', 'Voice', 'Generator', 'Gestures') { $all[$s] = $manifest.Compositions[$Composition][$s] }
    New-KokorokuSystem $manifest $root ([IO.Path]::GetFullPath($Assets)) $Source (Get-FileHash -LiteralPath $Source).Hash $all $cache $packed
}
# END KOKOROKU

if ($KokorokuMode -cne 'Library') {
    # A module of its own holds everything, so the objects keep working after this script returns.
    $holder = New-Module -ArgumentList $PSCommandPath -ScriptBlock { param($Source) . $Source; $ErrorActionPreference = 'Stop' }
    $kokoroku = & $holder { param($s, $a, $c) Open-Kokoroku $s $a $c } $PSCommandPath $KokorokuAssets $KokorokuComposition
    switch ($KokorokuMode) {
        'Api' { $kokoroku }
        'Speak' { if (!$KokorokuText) { throw 'Speak needs -Text.' }; $speech = $kokoroku.Voices[$kokoroku.Composition.Voice].Speak($KokorokuText); if ($KokorokuOut) { $kokoroku.Save($speech, $KokorokuOut) }; $speech }
        'Qualify' { if (![IO.File]::Exists("$PSScriptRoot/Test-Kokoroku.ps1")) { throw 'The checks are in the repository. Run Test-Kokoroku.ps1 from there with -Package naming this folder.' }; & "$PSScriptRoot/Test-Kokoroku.ps1" -System $kokoroku; exit $LASTEXITCODE }
    }
}
