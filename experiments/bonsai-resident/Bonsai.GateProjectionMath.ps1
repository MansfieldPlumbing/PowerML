#requires -Version 7.4
# PowerML's layer-zero gate contract. Inputs are already rotated. Each row is independent.
class BonsaiGateProjectionResult {
    [int[]] $Raw
    [int[]] $Correction
    [int[]] $Centered
    [int[]] $Quartets
    [int[]] $Powers
    [double[]] $Quantized
    [float[]] $Reference
}

class BonsaiGateProjectionMath {
    static [float] HalfValue([int] $bits) {
        [int] $e=($bits -shr 10) -band 31; [int] $m=$bits -band 1023
        if ($e -eq 31) { throw 'Nonfinite FP16 gate scale.' }
        [int] $p=-24
        if ($e -ne 0) { $m+=1024; $p=$e-25 }
        [double] $v=[double]$m*[Math]::Pow([double]2,[double]$p)
        if (($bits -band 0x8000) -ne 0) { $v=-$v }
        return [float]$v
    }
    static [BonsaiGateProjectionResult] Evaluate([float[]] $input, [byte[]] $weight, [uint16[]] $scale, [uint16[]] $bias,
        [int[]] $coeff, [int[]] $power, [sbyte[]] $codes, [double[]] $steps) {
        if ($input.Length -ne 64*5120 -or $weight.Length -ne 32*1280 -or $scale.Length -ne 32*40 -or $bias.Length -ne $scale.Length -or
            $coeff.Length -ne 1280 -or $power.Length -ne 320 -or $codes.Length -ne 327680 -or $steps.Length -ne 64) { throw 'Gate replay shape mismatch.' }
        $result=[BonsaiGateProjectionResult]::new()
        $result.Raw=[int[]]::new(64*32*40); $result.Correction=[int[]]::new(64*32*40)
        $result.Centered=[int[]]::new(64*32*40); $result.Quartets=[int[]]::new(64*32*10)
        $result.Powers=$power
        $result.Quantized=[double[]]::new(64*32); $result.Reference=[float[]]::new(64*32)
        for ([int] $r=0; $r -lt 64; $r++) {
            [double] $step=$steps[$r]
            for ([int] $o=0; $o -lt 32; $o++) {
                [double] $sum=0; [float] $fp=0
                for ([int] $b=0; $b -lt 10; $b++) {
                    [long] $fold=0
                    for ([int] $g=4*$b; $g -lt 4*$b+4; $g++) {
                        [int] $wi=$o*40+$g; [int] $raw=0; [int] $z=0; [int] $direct=0
                        [float] $s=[BonsaiGateProjectionMath]::HalfValue($scale[$wi])
                        [float] $v=[BonsaiGateProjectionMath]::HalfValue($bias[$wi])
                        for ([int] $j=0; $j -lt 128; $j++) {
                            [int] $i=128*$g+$j
                            [int] $c=($weight[$o*1280+($i -shr 2)] -shr (2*($i -band 3))) -band 3
                            if ($c -eq 3) { throw 'Invalid gate code.' }
                            [int] $t=$c-1; [int] $x=$codes[$r*5120+$i]
                            $raw+=($x+128)*$t; $z+=$t; $direct+=$x*$t
                            [float] $w=[float]($s*$c+$v)
                            $fp=[MathF]::FusedMultiplyAdd($input[$r*5120+$i],$w,$fp)
                        }
                        [int] $correction=-128*$z; [int] $center=$raw+$correction
                        if ($center -ne $direct -or [Math]::Abs($raw) -gt 32640) { throw 'Gate group sum mismatch.' }
                        [int] $at=($r*32+$o)*40+$g
                        $result.Raw[$at]=$raw; $result.Correction[$at]=$correction; $result.Centered[$at]=$center
                        $fold += [long]$coeff[$wi]*$center
                    }
                    if ($fold -lt [int]::MinValue -or $fold -gt [int]::MaxValue) { throw 'Gate quartet overflow.' }
                    $result.Quartets[($r*32+$o)*10+$b]=[int]$fold
                    $sum += $step*[double]$fold*[Math]::Pow([double]2,[double]$power[$o*10+$b])
                }
                $result.Quantized[$r*32+$o]=$sum; $result.Reference[$r*32+$o]=$fp
            }
        }
        return $result
    }
}

# Host preparation for the isolated native experiment. No data is sent to the
# device here. The independent scalar result remains the verification authority.

