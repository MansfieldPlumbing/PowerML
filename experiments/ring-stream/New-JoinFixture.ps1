#requires -Version 7.7
<#
.SYNOPSIS
The files for New-JoinLibrary.ps1's -Check run, and the PC model held against the reference. No phone.
.DESCRIPTION
Experiment only. Layer 0, one block: x and what out_proj gives back (coded/x.f32, coded/joined.f32) as whole numbers in 2^-20. The tolerance was set before the first
run: x1 within 0.1 % relative RMS of coded/x1.f32 and each row's scale within 0.1 % of double precision's 1 / sqrt(mean square + 1e-6). The chip has to give the PC
model's words to the bit.
.EXAMPLE
./experiments/ring-stream/New-JoinFixture.ps1 -Values <values folder> -PscPath <PSC.ps1> -Out build/ring-stream/join
#>
param([Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$PscPath, [Parameter(Mandatory)][string]$Out, [ValidateRange(0, 1)][int]$Block = 0)
$ErrorActionPreference = 'Stop'; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path; $psc = (Resolve-Path -LiteralPath $PscPath).Path
$source = "$Out/Join.joined.ps1"; [IO.File]::WriteAllText($source, [IO.File]::ReadAllText("$PSScriptRoot/Recall.Arithmetic.ps1") + "`n" + [IO.File]::ReadAllText("$PSScriptRoot/Chain.Arithmetic.ps1"))
$dll = "$Out/ChainPlain-$((Get-FileHash $source).Hash.Substring(0, 8)).dll"
if (!(Test-Path -LiteralPath $dll)) { $null = & $psc -Mode Compile -SourcePath $source -OutputPath $dll -Deterministic -ClassName RecallPlain -ClassNames RecallPlain, ChainPlain }
$plain = [Reflection.Assembly]::LoadFrom($dll).GetType('ChainPlain', $true)
$from = (Resolve-Path -LiteralPath "$Values/layer0/block$Block/coded").Path
function Get-Floats([string]$name) { $b = [IO.File]::ReadAllBytes("$from/$name.f32"); if ($b.Length -ne 1310720) { throw "$name.f32 is not 64 rows of 5,120." }; $v = [float[]]::new(327680); [Buffer]::BlockCopy($b, 0, $v, 0, 1310720); , $v }
function Get-Whole([float[]]$v) { $made = [int[]]::new($v.Length); for ($i = 0; $i -lt $v.Length; $i++) { $made[$i] = [int][Math]::Round([double]$v[$i] * 1048576.0) }; , $made }
$x = Get-Whole (Get-Floats 'x'); $back = Get-Whole (Get-Floats 'joined'); $want = Get-Floats 'x1'
$x1 = [int[]]::new(327680); $floats = [float[]]::new(327680); $scale = [float[]]::new(64); $plain::Join($x, $back, $x1, $floats, $scale)
$signal = 0.0; $off = 0.0; $far = 0.0
for ($r = 0; $r -lt 64; $r++) {
    $sum = 0.0
    for ($i = 5120 * $r; $i -lt 5120 * ($r + 1); $i++) { $w = [double]$want[$i]; $d = $x1[$i] / 1048576.0 - $w; $signal += $w * $w; $off += $d * $d; $sum += $w * $w }
    $far = [Math]::Max($far, [Math]::Abs($scale[$r] * [Math]::Sqrt($sum / 5120 + 1e-6) - 1))
}
$relative = [Math]::Sqrt($off / $signal)
[string]::Format([Globalization.CultureInfo]::InvariantCulture, 'PC model against the reference: x1 relative RMS {0:0.000000}, scales off by at most {1:0.000000}', $relative, $far)
if ($relative -gt 0.001 -or $far -gt 0.001) { throw 'The PC model is outside the tolerance.' }
$in = [byte[]]::new(2621440); [Buffer]::BlockCopy($x, 0, $in, 0, 1310720); [Buffer]::BlockCopy($back, 0, $in, 1310720, 1310720)
$expected = [byte[]]::new(2621696); [Buffer]::BlockCopy($x1, 0, $expected, 0, 1310720); [Buffer]::BlockCopy($floats, 0, $expected, 1310720, 1310720); [Buffer]::BlockCopy($scale, 0, $expected, 2621440, 256)
[IO.File]::WriteAllBytes("$Out/check-in.bin", $in); [IO.File]::WriteAllBytes("$Out/check-tables.bin", [byte[]]::new(128)); [IO.File]::WriteAllBytes("$Out/check-expected.bin", $expected)
[IO.File]::WriteAllText("$Out/check-run.txt", 'join 2621440 128 2625792')
"expected SHA-256 $([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($expected)))"