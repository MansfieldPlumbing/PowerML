#requires -Version 7.4
<#
.SYNOPSIS
Writes the folder that asks how the vector unit's IEEE float steps round and how fast they are (New-VectorfloatLibrary.ps1), for Invoke-RingStream.ps1 -Check. No phone.
.DESCRIPTION
Experiment only. What is expected is a guess: each step done exactly, then one rounding to the nearest number, ties to even; whole numbers are cut off behind the point. Wrong bytes are an answer and not a failure: the host script says
for each step how many numbers differ, by how much, and shows some, and the four loops' packets a tick. Every eighth vector holds very small numbers, every eighth very large ones.
.EXAMPLE
./experiments/ring-stream/New-VectorfloatFixture.ps1 -PscPath <PSC.ps1>
#>
param([Parameter(Mandatory)][string]$PscPath, [string]$Out)
$ErrorActionPreference = 'Stop'; if (!$Out) { $Out = "$PSScriptRoot/../../build/ring-stream/vectorfloat" }; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path; $psc = (Resolve-Path -LiteralPath $PscPath).Path
$dll = "$(Split-Path $Out)/HalfproductPlain-$((Get-FileHash "$PSScriptRoot/Halfproduct.Arithmetic.ps1").Hash.Substring(0, 12)).dll"
if (!(Test-Path -LiteralPath $dll)) { $null = & ([Environment]::ProcessPath) -NoProfile -File $psc -Mode Compile -SourcePath "$PSScriptRoot/Halfproduct.Arithmetic.ps1" -OutputPath $dll -Deterministic -ClassName HalfproductPlain }
$H = [Reflection.Assembly]::LoadFrom($dll).GetType('HalfproductPlain', $true); $random = [Random]::new(20270102); $in = [byte[]]::new(360448); $expected = [byte[]]::new(180224)
# kinds of what goes in: f float, h half, w int32, s int16
$kinds = 'ff-', 'ff-', 'hhf', 'hh-', 'hhf', 'ff-', 'h--', 'w--', 'f--', 's--', 'h--'
$float = { param($v, [int]$at) [BitConverter]::GetBytes([float]$v).CopyTo($expected, $at) }; $half = { param($v, [int]$at) [BitConverter]::GetBytes([uint16]$H::Bits([double]$v)).CopyTo($expected, $at) }
for ($n = 0; $n -lt 11; $n++) {
    $k = $kinds[$n]; $out_ = 16384 * $n; $a = [double[]]::new(8192); $b = [double[]]::new(8192); $c = [double[]]::new(8192)
    foreach ($q in 0..2) {
        $v = @($a, $b, $c)[$q]; $kind = $k[$q]; if ($kind -eq '-') { continue }; $wide = $kind -in 'f', 'w'; $many = $wide ? ($q -eq 2 ? 4096 : 2048) : 4096
        for ($i = 0; $i -lt $many; $i++) {
            $vector = [int][Math]::Floor($i / ($wide ? 32 : 64)); $x = 2 * $random.NextDouble() - 1; $at = 32768 * $n + 8192 * $q + ($wide ? 4 : 2) * $i
            if ($kind -in 'f', 'h') { $x *= [Math]::Pow(2, $random.Next(-4, 5)); if ($vector % 8 -eq 6) { $x *= $kind -eq 'f' ? 1e-38 : 1e-6 } elseif ($vector % 8 -eq 7) { $x *= $kind -eq 'f' ? ($n -eq 5 ? 5000 : 1e18) : 1000 } }
            # floats to halves and to whole numbers get some that can be told apart there
            if ($n -eq 5 -and $vector % 8 -eq 6) { $x *= 1e33 } elseif ($n -eq 8 -and $vector % 8 -lt 6) { $x *= 1000 } elseif ($n -eq 10 -and $vector % 8 -lt 6) { $x *= 100 }
            if ($kind -eq 'f') { $x = [double][float]$x; [BitConverter]::GetBytes([float]$x).CopyTo($in, $at) } elseif ($kind -eq 'h') { $bits = $H::Bits($x); $x = $H::Value($bits); [BitConverter]::GetBytes([uint16]$bits).CopyTo($in, $at) }
            elseif ($kind -eq 'w') { $x = [double]$random.NextInt64(-2147483648L, 2147483648L) ; if ($vector % 2) { $x = [Math]::Floor($x / 4096) }; [BitConverter]::GetBytes([int]$x).CopyTo($in, $at) } else { $x = [double]$random.Next(-32768, 32768); [BitConverter]::GetBytes([int16]$x).CopyTo($in, $at) }
            $v[$i] = $x
        }
    }
    # a pair's first vector has the even halves' results, as vmpy of int16 has it
    for ($i = 0; $i -lt 2048; $i++) { $e = 2 * $i; $at = $out_ + 4 * $i
        switch ($n) {
            0 { & $float ($a[$i] + $b[$i]) $at } 1 { & $float ($a[$i] * $b[$i]) $at } 2 { & $float ($c[$i] + $a[$e] * $b[$e] + $a[$e + 1] * $b[$e + 1]) $at } 3 { & $float ($a[$e] * $b[$e]) $at; & $float ($a[$e + 1] * $b[$e + 1]) ($at + 8192) }
            4 { & $float ($c[$i] + $a[$e] * $b[$e]) $at; & $float ($c[2048 + $i] + $a[$e + 1] * $b[$e + 1]) ($at + 8192) } 5 { & $half $b[$i] $at; & $half $a[$i] ($at + 2) } 6 { & $float $a[$e] $at; & $float $a[$e + 1] ($at + 8192) } 7 { & $float $a[$i] $at }
            8 { [BitConverter]::GetBytes([int][Math]::Clamp([Math]::Truncate($a[$i]), -2147483648.0, 2147483647.0)).CopyTo($expected, $at) } 9 { & $half $a[$e] $at; & $half $a[$e + 1] ($at + 2) }
            10 { foreach ($z in 0, 1) { [BitConverter]::GetBytes([int16][Math]::Clamp([Math]::Truncate($a[$e + $z]), -32768.0, 32767.0)).CopyTo($expected, $at + 2 * $z) } }
        } }
}
[IO.File]::WriteAllBytes("$Out/check-in.bin", $in); [IO.File]::WriteAllBytes("$Out/check-tables.bin", [byte[]]::new(128)); [IO.File]::WriteAllBytes("$Out/check-expected.bin", $expected); [IO.File]::WriteAllText("$Out/check-run.txt", "vectorfloat $($in.Length) 128 $(4096 + $expected.Length)")
"expected SHA-256 $([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($expected)))"
