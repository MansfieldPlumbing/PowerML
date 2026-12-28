#requires -Version 7.7
<#
.SYNOPSIS
The typical level of a voice at the ten places its small decoder levels itself, for the Field named Streaming.
.DESCRIPTION
Speaks each line of Passages as far as the field with the passage's own levels, and averages what each channel measured, by length.
Refused lines are left out and counted. Sounds is the one passage length the voice row is then chosen for.
.EXAMPLE
./student/Measure-DecoderLevels.ps1 -Passages lines.txt -OutputPath HeartDecoderLevels.bin
#>
param([Parameter(Mandatory)][string] $Passages, [Parameter(Mandatory)][string] $OutputPath, [int] $Sounds = 100)
$ErrorActionPreference = 'Stop'; $destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputPath); if (Test-Path -LiteralPath $destination) { throw "Output already exists at $destination" }
$source = (Resolve-Path "$PSScriptRoot/../PowerML.ps1").Path; $system = (& $source -Mode Api).With('Preferred').With(@{ Field = 'Balanced' }); . $source
$decoder = Open-StudentSmallDecoder (Open-PowerMLKernel $system 'SmallDecoderKernel' 'StudentSmallDecoder') (Open-PowerMLKernel $system 'TextKernel' 'StudentTextOperation') (Read-PowerMLResource $system 'DecoderBalanced')
$front = Open-KokoroPronunciation $system $system.Composition.Pronunciation; $decoder.Sounds = $Sounds; $total = [double[][]]::new(20); $ticks = 0L; $refused = 0
foreach ($line in [IO.File]::ReadAllLines((Resolve-Path -LiteralPath $Passages).Path)) {
    if (!$line) { continue }; try { $made = Invoke-KokoroStages $system $line @{} } catch { $refused++; continue }
    $tokens = [int[]]::new($made.Phones.Length + 2); for ($i = 0; $i -lt $made.Phones.Length; $i++) { $tokens[$i + 1] = $front.Vocab[[string]$made.Phones[$i]] }
    # Twenty empty places: the kernel fills them with what it measures.
    $decoder.Steady = [float[][]]::new(20); $null = Invoke-StudentSmallDecoder $decoder $tokens $made.Durations $made.F0 $made.N; $ticks += $made.F0.Length
    for ($q = 0; $q -lt 20; $q++) { $v = $decoder.Steady[$q]; if (!$total[$q]) { $total[$q] = [double[]]::new($v.Length) }; $t = $total[$q]; for ($c = 0; $c -lt $v.Length; $c++) { $t[$c] += [double]$v[$c] * $made.F0.Length } }
}
if (!$ticks) { throw 'No line could be spoken.' }
$file = [IO.MemoryStream]::new(); $writer = [IO.BinaryWriter]::new($file); $writer.Write('StudentDecoderLevels/1'); $writer.Write($Sounds)
foreach ($t in $total) { $writer.Write($t.Length); foreach ($v in $t) { $writer.Write([float]($v / $ticks)) } }; $writer.Flush()
[IO.File]::WriteAllBytes($destination, $file.ToArray())
[pscustomobject]@{ Seconds = $ticks / 80; Refused = $refused; Bytes = $file.Length; SHA256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($file.ToArray())) }
