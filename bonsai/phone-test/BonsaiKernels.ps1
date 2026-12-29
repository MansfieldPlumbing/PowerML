#requires -Version 7.4
# Vector kernels for a matrix of 2-bit weights with one scale for every 128 inputs of every output, on Hexagon V73. Written with StepList from PSC's
# transfer/hexagon-kernels/Kernels.ps1, which must be loaded first.
#
# The matrix unit (HMX) always multiplies 64 rows of 32 bytes by 32 x 32 weights. One word needs 2 of those rows: the low bytes of its numbers and the high ones.
# Here every group of 128 inputs gets rows of its own and zeros everywhere else, so one pass over the weights returns up to 32 groups' sums, each in its own row.
#
# A number x of 16 bits goes in as x + 32768, low byte and high byte. Row in a tile: (group mod groups a pass) 2 words + 2 word + (0 low, 1 high).
# A sum comes back as two bytes, in two tiles. A panel of 32 outputs is: its weights, 256 bytes for each 32 inputs; its scales, 16 bits, two groups
# side by side for each output (64 bytes a group); then for each output the sum over its groups of 128 x scale x (the group's weights added up), 32 bits, which takes the 32768 out again.
# What comes out is (sum over the groups of scale x (sum of weight x number)) / 256, rounded down, 32 bits that wrap around.
class BonsaiKernels {
    # Rows of numbers to the matrix unit's tiles. The tiles hold zeros before. r0 = numbers, r1 = tiles, one for each 32 inputs, r2 = groups, r3 = groups a pass, r4 = bytes from one word's numbers to the next's
    static [hashtable[]] Tiles([string]$Name,[int]$Words){
        $k=[StepList]::new($Name); $k.Enter(); foreach($n in 0..($Words-1)){ if($n){ $k.R3('add',16+$n,15+$n,4) }else{ $k.I('addi',16,0,0) } }
        $k.I('addi',20,1,0); $k.I('addi',21,2,0); $k.I('addi',22,3,0); $k.Imm(23,0)                                         # r23 the group's place in its pass
        $k.Imm(4,0x80008000L); $k.R2('vsplat',31,4); $k.R3('vxor',30,30,30); $k.Imm(4,-1); $k.R2('vsplat',29,4); $k.Imm(4,64); $k.Align(29,30,29,4)      # v29 = 64 bytes of ones, then zeros
        $k.Imm(5,-32); $k.Imm(6,-64); $k.Imm(24,8); $k.Imm(25,2048)
        $k.Label('group')
        if($Words -eq 1){ $k.Imm(4,1); $k.R3('and',4,23,4); $k.I('asl-i',4,4,6); $k.Imm(7,64); $k.R3('sub',7,7,4); $k.Align(28,29,29,4) }      # an odd group has the second half of its vector
        foreach($pair in 0..([Math]::Max(1,$Words/2)-1)){
            foreach($q in 0..([Math]::Min(2,$Words)-1)){ [int]$p=16+2*$pair+$q; [int]$v=8*$q      # v{v+4}, v{v+5}: bytes low 0..31, high 0..31, low 32..63, high 32..63; then the rest
                $k.Load('vload',$v,$p,0); $k.Load('vload',$v+1,$p,128); $k.I('addi',$p,$p,256); foreach($h in 0,1){ $k.R3('vxor',$v+$h,$v+$h,31) }
                $k.R3('vpacke-b',$v+2,$v+1,$v); foreach($h in 0,1){ $k.R3('vasr-h',$v+$h,$v+$h,24) }; $k.R3('vpacke-b',$v+3,$v+1,$v); $k.Shuffle($v+4,$v+3,$v+2,5) }
            # to: the group's vector in each of its four tiles
            if($Words -eq 1){ $k.I('lsr-i',26,23,1); $k.I('asl-i',26,26,7) }else{ $k.I('asl-i',26,23,($Words -eq 4 ? 8 : 7)); if($pair){ $k.I('addi',26,26,128) } }; $k.R3('add',26,26,20)
            foreach($h in 0,1){
                if($Words -eq 1){ $k.Align(16,4+$h,4+$h,4); $k.R3('vand',16,16,28); $k.Align(17,4+$h,4+$h,7); $k.R3('vand',17,17,28) }else{ $k.Shuffle(16,12+$h,4+$h,6) }
                foreach($t in 0,1){ $k.Store('vstore',16+$t,26,0); $k.R3('add',26,26,25) } } }
        $k.I('addi',20,20,8192); $k.I('addi',23,23,1); $k.Steps.Add(@{Op='eq';d=0;s=23;t=22}); $k.Steps.Add(@{Op='jump-p';u=0;Label="$($Name)_again"}); $k.Label('counted'); $k.Until(21,'group'); $k.Leave()
        $k.Label('again'); $k.Imm(23,0); $k.Steps.Add(@{Op='eq';d=0;s=0;t=0}); $k.Steps.Add(@{Op='jump-p';u=0;Label="$($Name)_counted"}); return $k.Steps.ToArray()
    }
    # A panel's sums times their scales, added up: 32 outputs for each word.
    # r0 = sums: for each pass a tile of low bytes, then a tile of high bytes; r1 = scales; r2 = what to take off; r3 = where to; r4 = bytes from one word's outputs to the next's
    # r5 = record: 0 passes, 4 turns a pass, 8 turns of the last pass, 12 bytes from one group to the next (with 1 word: two groups)
    # A turn is two groups. One word's two groups lie side by side in a vector; with 2 words a group has a vector of its own, with 4 words two.
    static [hashtable[]] Scale([string]$Name,[int]$Words){
        $k=[StepList]::new($Name); foreach($n in 0..3){ $k.Load('load',10+$n,5,4*$n) }; [int]$pairs=[Math]::Max(1,$Words/2); foreach($v in 16..(15+4*$pairs)){ $k.R3('vxor',$v,$v,$v) }; $k.Imm(15,8); $k.Imm(7,2048)
        $k.Label('pass'); $k.I('addi',6,11,0); $k.Imm(8,1); $k.Steps.Add(@{Op='gtu';d=0;s=10;t=8}); $k.Steps.Add(@{Op='jump-p';u=0;Label="$($Name)_full"}); $k.I('addi',6,12,0); $k.Label('full')
        $k.I('addi',8,0,0); $k.R3('add',9,0,7); $k.Loop(0,6,'turn'); $k.Load('vload',2,1,0); $k.I('addi',1,1,128)
        if($Words -eq 1){ $k.Load('vload',0,8,0); $k.Load('vload',1,9,0); $k.R3('add',8,8,13); $k.R3('add',9,9,13); $k.R3('vshuffe-b',3,1,0); $k.R3('vshuffo-b',4,1,0); $k.R3('vmpy-acc-ww-h-h',16,3,2); $k.R3('vmpy-acc-ww-h-h',18,4,2) }
        else{ $k.R3('vshuffe-h',5,2,2); $k.R3('vshuffo-h',6,2,2)
            foreach($g in 0,1){ foreach($p in 0..($pairs-1)){ $k.Load('vload',0,8,128*$p); $k.Load('vload',1,9,128*$p); $k.R3('vshuffe-b',3,1,0); $k.R3('vshuffo-b',4,1,0); $k.R3('vmpy-acc-ww-h-h',16+4*$p,3,5+$g); $k.R3('vmpy-acc-ww-h-h',18+4*$p,4,5+$g) }; $k.R3('add',8,8,13); $k.R3('add',9,9,13) } }
        $k.Op('endloop0'); $k.I('addi',0,0,4096); $k.Until(10,'pass'); $k.Load('vload',7,2,0)
        if($Words -eq 1){ $k.R3('vadd-w',16,16,17); $k.R3('vadd-w',18,18,19) }
        foreach($n in 0..($Words-1)){ [int]$v=16+4*($n -shr 1)+($n -band 1); $k.R3('vasr-w',$v,$v,15); $k.R3('vadd-w',$v,$v,$v+2); $k.R3('vsub-w',$v,$v,7); $k.Store('vstore',$v,3,0); if($n -lt $Words-1){ $k.R3('add',3,3,4) } }
        $k.Op('return'); return $k.Steps.ToArray()
    }
    # 32-bit outputs to 16-bit numbers: down by r3 places, cut to 16 bits. r0 = outputs, r1 = numbers, r2 = sets of 64
    static [hashtable[]] Narrow([string]$Name){
        $k=[StepList]::new($Name); $k.Loop(0,2,'set'); $k.Load('vload',0,0,0); $k.Load('vload',1,0,128); $k.I('addi',0,0,256); $k.R3('vasr-w',0,0,3); $k.R3('vasr-w',1,1,3); $k.R3('vsat-h-w',2,1,0); $k.R2('vdeal-h',2,2); $k.Store('vstore',2,1,0); $k.I('addi',1,1,128); $k.Op('endloop0'); $k.Op('return'); return $k.Steps.ToArray()
    }
    static [hashtable[]] Zeros([string]$Name){ $k=[StepList]::new($Name); $k.R3('vxor',0,0,0); $k.Loop(0,1,'line'); $k.Store('vstore',0,0,0); $k.I('addi',0,0,128); $k.Op('endloop0'); $k.Op('return'); return $k.Steps.ToArray() }
    # Made-up numbers: 32 lanes of xorshift32 (13, 17, 5). r0 = where, r1 = vectors, r2 = which numbers, r3 = scratch of 128 bytes. Lane i starts at (r2 x 1,664,525 + 12,345 + i x 2,654,435,761) | 1, after its first turn.
    # With Check it writes nothing, makes the numbers again and gives r0 = 0 if all that lies there is the same.
    static [hashtable[]] Numbers([string]$Name,[bool]$Check){
        $k=[StepList]::new($Name); $k.Imm(4,1664525); $k.R3('mpyi',2,2,4); $k.I('addi',2,2,12345); $k.Imm(4,2654435761L); $k.Imm(5,32); $k.Imm(6,1); $k.I('addi',7,3,0)
        $k.Loop(0,5,'lane'); $k.R3('or',8,2,6); $k.Store('store',8,7,0); $k.R3('add',2,2,4); $k.I('addi',7,7,4); $k.Op('endloop0'); $k.Op('syncht'); $k.Load('vload',0,3,0); $k.R3('vxor',4,4,4); $k.Imm(4,13); $k.Imm(5,17); $k.Imm(6,5)
        $k.Loop(0,1,'line'); foreach($s in @('vasl-w',4),@('vlsr-uw',5),@('vasl-w',6)){ $k.R3($s[0],1,0,$s[1]); $k.R3('vxor',0,0,1) }
        if($Check){ $k.Load('vload',2,0,0); $k.R3('vxor',2,2,0); $k.R3('vor',4,4,2) }else{ $k.Store('vstore',0,0,0) }; $k.I('addi',0,0,128); $k.Op('endloop0')
        if($Check){ foreach($n in 64,32,16,8){ $k.Imm(7,$n); $k.Align(1,4,4,7); $k.R3('vor',4,4,1) }; $k.Steps.Add(@{Op='valign-imm';d=1;s=4;t=4;i=4}); $k.R3('vor',4,4,1); $k.Store('vstore',4,3,0); $k.Op('syncht'); $k.Load('load',0,3,0) }else{ $k.Op('syncht') }
        $k.Op('return'); return $k.Steps.ToArray()
    }
}
