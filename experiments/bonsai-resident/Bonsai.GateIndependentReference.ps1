#requires -Version 7.4
# Independent verification over source U32 words and decoded FP16 bit patterns.
class BonsaiGateIndependentReference {
    static [float] DecodeHalf([int] $bits) {
        [int] $e=($bits -shr 10) -band 31; [int] $f=$bits -band 1023
        if ($e -eq 31) { throw 'Nonfinite source coefficient.' }
        if ($e -eq 0) { $v=[float]($f*0.000000059604644775390625) }
        else { $v=[BitConverter]::Int32BitsToSingle((($e+112) -shl 23) -bor ($f -shl 13)) }
        if (($bits -band 0x8000) -ne 0) { return -$v }
        return $v
    }
    static [void] Verify([float[]] $input,[uint32[]] $words,[uint16[]] $scale,[uint16[]] $bias,
        [int[]] $raw,[int[]] $correction,[int[]] $centered,[int[]] $quartets,[int[]] $powers,
        [double[]] $quantized,[float[]] $reference) {
        [int[]] $q=[int[]]::new(5120)
        [double] $gamma=(5120.0/16777216.0)/(1.0-5120.0/16777216.0)
        for ([int] $r=0; $r -lt 64; $r++) {
            [double] $peak=0
            for ([int] $i=0; $i -lt 5120; $i++) { $peak=[Math]::Max($peak,[Math]::Abs([double]$input[$r*5120+$i])) }
            [double] $step=$peak/127.0
            for ([int] $i=0; $i -lt 5120; $i++) {
                $q[$i]=if ($step -eq 0) { 0 } else { [int][Math]::Clamp([Math]::Round([double]$input[$r*5120+$i]/$step),-127.0,127.0) }
            }
            for ([int] $o=0; $o -lt 32; $o++) {
                [double] $direct=0; [double] $fp=0; [double] $absProducts=0
                for ([int] $b=0; $b -lt 10; $b++) {
                    [double] $quartet=0
                    for ([int] $g=4*$b; $g -lt 4*$b+4; $g++) {
                        [int] $wIndex=$o*40+$g
                        [float] $s=[BonsaiGateIndependentReference]::DecodeHalf($scale[$wIndex])
                        [float] $v=[BonsaiGateIndependentReference]::DecodeHalf($bias[$wIndex])
                        [int] $sumT=0; [int] $dot=0
                        for ([int] $word=0; $word -lt 8; $word++) {
                            [uint32] $packed=$words[$o*320+$g*8+$word]
                            for ([int] $j=0; $j -lt 16; $j++) {
                                [int] $i=$g*128+$word*16+$j
                                [int] $c=($packed -shr (2*$j)) -band 3
                                if ($c -gt 2) { throw 'Invalid source ternary code.' }
                                [int] $t=$c-1; $sumT+=$t; $dot+=$q[$i]*$t
                                [float] $w=[float]($s*$c+$v)
                                $direct+=$step*$q[$i]*[double]$w
                                [double] $product=[double]$input[$r*5120+$i]*[double]$w
                                $fp+=$product; $absProducts+=[Math]::Abs($product)
                            }
                        }
                        [int] $at=($r*32+$o)*40+$g
                        if ($centered[$at] -ne $dot -or $correction[$at] -ne -128*$sumT -or $raw[$at] -ne $dot+128*$sumT) {
                            throw 'Independent group comparison failed.'
                        }
                        $quartet+=[double]$dot*[double]$s
                    }
                    [double] $fold=[double]$quartets[($r*32+$o)*10+$b]*[Math]::Pow(2.0,[double]$powers[$o*10+$b])
                    if ($fold -ne $quartet) { throw 'Independent exact quartet comparison failed.' }
                }
                [int] $out=$r*32+$o
                if ([Math]::Abs($direct-$quantized[$out]) -gt (1e-10+1e-10*[Math]::Abs($direct))) { throw 'Independent quantized output comparison failed.' }
                if ([Math]::Abs($fp-[double]$reference[$out]) -gt ($gamma*$absProducts+1e-12)) { throw 'FP32 reference exceeds the forward rounding bound.' }
            }
        }
    }

    # Independently invert the native crouton layout and check every operand,
    # coefficient, seed and scale before any RPC is permitted.
    static [void] VerifyPayload([float[]] $input,[uint32[]] $words,[uint16[]] $scale,[int[]] $powers,[byte[]] $data) {
        if ($data.Length -ne 1001472) { throw 'Invalid resident payload size.' }
        for ([int] $r=0; $r -lt 64; $r++) {
            [double] $peak=0
            for ([int] $i=0; $i -lt 5120; $i++) { $peak=[Math]::Max($peak,[Math]::Abs([double]$input[5120*$r+$i])) }
            [double] $step=$peak/127.0
            for ([int] $i=0; $i -lt 5120; $i++) {
                [int] $q=if ($step -eq 0) { 0 } else { [int][Math]::Clamp([Math]::Round([double]$input[5120*$r+$i]/$step),-127.0,127.0) }
                [int] $at=8192*($i -shr 7)+2048*(($i -shr 5) -band 3)+128*($r -shr 2)+4*($i -band 31)+($r -band 3)
                if ([int]$data[$at] -ne $q+128) { throw 'Resident activation layout mismatch.' }
            }
            for ([int] $b=0; $b -lt 10; $b++) {
                for ([int] $o=0; $o -lt 32; $o++) {
                    [long] $seed=0
                    for ([int] $j=0; $j -lt 4; $j++) {
                        [int] $g=4*$b+$j; [int] $z=0
                        for ([int] $i=0; $i -lt 128; $i++) {
                            [uint32] $word=$words[320*$o+8*$g+($i -shr 4)]
                            [int] $code=($word -shr (2*($i -band 15))) -band 3
                            [int] $t=$code-1
                            if ($t -lt -1 -or $t -gt 1) { throw 'Invalid source code.' }
                            $z+=$t
                        }
                        [double] $s=[BonsaiGateIndependentReference]::DecodeHalf($scale[40*$o+$g])
                        [int] $m=[int]($s/[Math]::Pow(2.0,[double]$powers[10*$o+$b]))
                        [int] $at=655360+256*$b+128*($j -shr 1)+2*(2*$o+($j -band 1))
                        if ([BitConverter]::ToInt16($data,$at) -ne $m) { throw 'Resident coefficient layout mismatch.' }
                        $seed-=128L*$m*$z
                    }
                    [int] $at=663552+8192*$b+4*(32*$r+$o)
                    if ([BitConverter]::ToInt32($data,$at) -ne $seed) { throw 'Resident correction seed mismatch.' }
                    [float] $factor=[float]($step*[Math]::Pow(2.0,[double]$powers[10*$o+$b]))
                    if ([BitConverter]::ToSingle($data,745472+8192*$b+4*(32*$r+$o)) -ne $factor) { throw 'Resident rescale mismatch.' }
                }
            }
        }
        for ([int] $plane=0; $plane -lt 2; $plane++) { for ([int] $o=0; $o -lt 32; $o++) {
            if ([BitConverter]::ToInt32($data,999424+256*$plane+4*$o) -ne ((24-8*$plane) -shl 10) -or
                [BitConverter]::ToInt32($data,999552+256*$plane+4*$o) -ne 0) { throw 'Resident HMX table mismatch.' }
        } }
        # Invert the transposed bit-plane layout from its lanes back to source words.
        for ([int] $g=0; $g -lt 40; $g++) { for ([int] $j=0; $j -lt 8; $j++) { for ([int] $lane=0; $lane -lt 128; $lane++) {
            [int] $packed=$data[327680+1024*$g+128*$j+$lane]
            for ([int] $k=0; $k -lt 4; $k++) {
                [int] $vector=4*$j+$k; [int] $block=$vector -shr 3; [int] $within=128*($vector -band 7)+$lane
                [int] $o=($within -shr 2) -band 31; [int] $i=128*$g+32*$block+4*($within -shr 7)+($within -band 3)
                [uint32] $word=$words[320*$o+($i -shr 4)]
                if ((($packed -shr (2*$k)) -band 3) -ne (($word -shr (2*($i -band 15))) -band 3)) { throw 'Packed weight transpose mismatch.' }
            }
        } } }
    }

    static [void] VerifyUnpacked([uint32[]] $words,[byte[]] $page,[int] $offset) {
        if ($offset -lt 0 -or $page.Length -lt $offset+327680) { throw 'Incomplete unpacked weights.' }
        for ([int] $g=0; $g -lt 40; $g++) { for ([int] $block=0; $block -lt 4; $block++) {
            for ([int] $v=0; $v -lt 2048; $v++) {
                [int] $want=0
                if ($v -lt 1024) {
                    [int] $o=($v -shr 2) -band 31; [int] $i=128*$g+32*$block+4*($v -shr 7)+($v -band 3)
                    [uint32] $word=$words[320*$o+($i -shr 4)]; [int] $code=($word -shr (2*($i -band 15))) -band 3
                    if ($code -gt 2) { throw 'Invalid source ternary code.' }; $want=($code-1) -band 255
                }
                [int] $at=$offset+8192*$g+2048*$block+$v
                if ([int]$page[$at] -ne $want) { throw 'Native HVX weight unpack mismatch.' }
            }
        } }
    }

    # The native result contains the two HMX byte planes, each quartet's int32
    # result, and the final FP32 projection. Zero integer tolerance is required.
    static [double[]] VerifyReadback([float[]] $input,[uint16[]] $scale,[int[]] $raw,[int[]] $correction,[int[]] $quartets,
        [int[]] $powers,[double[]] $quantized,[float[]] $reference,[byte[]] $page,[int] $head) {
        if ($head -lt 0 -or $page.Length -lt $head+253952) { throw 'Incomplete native readback.' }
        [double] $gamma=(20.0/16777216.0)/(1.0-20.0/16777216.0)
        [double] $maxNative=0; [double] $maxFp=0; [double] $noise=0; [double] $signal=0
        for ([int] $r=0; $r -lt 64; $r++) {
            [double] $peak=0
            for ([int] $i=0; $i -lt 5120; $i++) { $peak=[Math]::Max($peak,[Math]::Abs([double]$input[5120*$r+$i])) }
            [double] $step=$peak/127.0
            for ([int] $o=0; $o -lt 32; $o++) {
                [double] $absolute=0
                for ([int] $g=0; $g -lt 40; $g++) {
                    [int] $pos=$head+2048*$g+128*($r -shr 2)+4*$o+($r -band 3)
                    [int] $v=[int]$page[$pos]+256*[int]$page[$pos+81920]
                    if ($v -ge 32768) { $v-=65536 }
                    [int] $at=($r*32+$o)*40+$g
                    if ($v -ne $raw[$at]) { throw 'Native HMX group mismatch.' }
                }
                for ([int] $b=0; $b -lt 10; $b++) {
                    [int] $want=$quartets[($r*32+$o)*10+$b]
                    [int] $got=[BitConverter]::ToInt32($page,$head+163840+8192*$b+4*(32*$r+$o))
                    if ($got -ne $want) { throw 'Native integer quartet mismatch.' }
                    # Recover the correction actually applied to the native fold from
                    # its independently checked raw HMX sums and source coefficients.
                    [long] $weightedRaw=0; [long] $expectedCorrection=0
                    for ([int] $j=0; $j -lt 4; $j++) {
                        [int] $g=4*$b+$j; [int] $at=($r*32+$o)*40+$g
                        [int] $m=[int]([BonsaiGateIndependentReference]::DecodeHalf($scale[40*$o+$g])/[Math]::Pow(2.0,[double]$powers[10*$o+$b]))
                        [int] $pos=$head+2048*$g+128*($r -shr 2)+4*$o+($r -band 3)
                        [int] $p=[int]$page[$pos]+256*[int]$page[$pos+81920]; if ($p -ge 32768) { $p-=65536 }
                        $weightedRaw+=[long]$m*$p; $expectedCorrection+=[long]$m*$correction[$at]
                    }
                    if ([long]$got-$weightedRaw -ne $expectedCorrection) { throw 'Native applied correction mismatch.' }
                    $absolute+=[Math]::Abs($step*[double]$want*[Math]::Pow(2.0,[double]$powers[10*$o+$b]))
                }
                [int] $out=32*$r+$o; [float] $actual=[BitConverter]::ToSingle($page,$head+245760+4*$out)
                [double] $err=[Math]::Abs([double]$actual-$quantized[$out])
                if (![float]::IsFinite($actual) -or $err -gt $gamma*$absolute+1e-12) { throw 'Native FP32 rescale exceeds pinned forward bound.' }
                $maxNative=[Math]::Max($maxNative,$err)
                [double] $ref=$reference[$out]; [double] $delta=[double]$actual-$ref
                $maxFp=[Math]::Max($maxFp,[Math]::Abs($delta)); $noise+=$delta*$delta; $signal+=$ref*$ref
            }
        }
        return [double[]]@($maxNative,[Math]::Sqrt($noise/$signal),$maxFp)
    }
}
