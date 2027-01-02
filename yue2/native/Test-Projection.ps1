#requires -Version 7.4
param([string]$Gguf)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/WriterProjection.ps1"

# Two blocks per row, including a negative scale and a subnormal scale.
$weights = [byte[]]::new(72)
$bits = @(0x3C00,0xC000,0x0001,0x3800)
for ($b=0; $b -lt 4; $b++) {
    $weights[18*$b] = $bits[$b] -band 255
    $weights[18*$b+1] = $bits[$b] -shr 8
    for ($j=0; $j -lt 16; $j++) { $weights[18*$b+2+$j] = (17*$j + 31*$b) -band 255 }
}
$inputVector = [float[]]::new(64)
for ($i=0; $i -lt 64; $i++) { $inputVector[$i] = [float](($i % 11 - 5) / 8.0) }
$actual = Invoke-Yue2Q4Projection $weights $inputVector 2
for ($row=0; $row -lt 2; $row++) {
    [double]$expected = 0
    for ($col=0; $col -lt 64; $col++) {
        $block = $row*2 + [int][Math]::Floor($col/32)
        $offset = 18*$block
        $scale = [double][BitConverter]::Int16BitsToHalf([int16]([BitConverter]::ToInt16($weights,$offset)))
        $packed = $weights[$offset+2+($col % 16)]
        $nibble = ($col % 32) -lt 16 ? ($packed -band 15) : ($packed -shr 4)
        $expected += ($nibble-8)*$scale*$inputVector[$col]
    }
    if ([Math]::Abs($actual[$row]-$expected) -gt 1e-5) { throw "Row $row differs: $($actual[$row]) versus $expected" }
}
try { $null = Invoke-Yue2Q4Projection $weights $inputVector 3; throw 'Invalid shape accepted' }
catch { if ($_.Exception.Message -notlike '*byte count*') { throw } }
if ($Gguf) {
    $model = [Yue2Gguf]::new($Gguf)
    $name = 'model.layers.0.self_attn.q_proj.weight'
    $v = [float[]]::new(2048)
    for ($i=0; $i -lt $v.Length; $i++) { $v[$i] = [float](($i % 17 - 8) / 8.0) }
    $result = Invoke-Yue2WriterProjection $model $name $v 0 4
    $raw = $model.Raw($name, 0, 4)[3]
    $reference = [double[]]::new(4)
    for ($row=0; $row -lt 4; $row++) {
        for ($col=0; $col -lt 2048; $col++) {
            $offset = 18*($row*64 + [int][Math]::Floor($col/32))
            $scale = [double][BitConverter]::Int16BitsToHalf([BitConverter]::ToInt16($raw,$offset))
            $packed = $raw[$offset+2+($col % 16)]
            $nibble = ($col % 32) -lt 16 ? ($packed -band 15) : ($packed -shr 4)
            $reference[$row] += ($nibble-8)*$scale*[double]$v[$col]
        }
        if ([Math]::Abs($reference[$row]-$result[$row]) -gt 1e-5) { throw "Real row $row differs from independent reference" }
    }
    [pscustomobject]@{ Tensor=$name; Shape=$model.Tensors[$name].Dims; FirstRow=0; Values=($result -join ', '); Reference=($reference -join ', ') }
}
'PASS synthetic Q4_0 projection and shape validation'

# Exercise the same file reader and projection entry point used with a model.
$path = [IO.Path]::GetTempFileName()
try {
    $stream = [IO.File]::Create($path)
    $writer = [IO.BinaryWriter]::new($stream)
    try {
        $writer.Write([uint32]0x46554747)
        $writer.Write([uint32]3)
        $writer.Write([uint64]1)
        $writer.Write([uint64]0)
        $name = [Text.Encoding]::UTF8.GetBytes('model.layers.0.self_attn.q_proj.weight')
        $writer.Write([uint64]$name.Length)
        $writer.Write($name)
        $writer.Write([uint32]2)
        $writer.Write([uint64]64)
        $writer.Write([uint64]2)
        $writer.Write([uint32]2)
        $writer.Write([uint64]0)
        while (($stream.Position % 32) -ne 0) { $writer.Write([byte]0) }
        $writer.Write($weights)
    } finally { $writer.Dispose() }
    $model = [Yue2Gguf]::new($path)
    $throughFile = Invoke-Yue2WriterProjection $model 'model.layers.0.self_attn.q_proj.weight' $inputVector 1 1
    if ($throughFile.Length -ne 1 -or $throughFile[0] -ne $actual[1]) { throw 'GGUF row selection differs' }
} finally { [IO.File]::Delete($path) }
'PASS GGUF writer projection row selection'
