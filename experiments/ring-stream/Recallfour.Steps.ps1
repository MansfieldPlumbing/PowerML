# The PC's runner of New-RecallfourLibrary.ps1's thread steps, for Test-Recallfour.ps1, and of New-ConvfourLibrary.ps1's, for Test-Convfour.ps1: Test-Projections.ps1's
# way (one step after another, a packet reads before it writes), compiled by PSC because a thread has tens of millions of steps. Only the operations those threads use
# are known. Memory is picked by the top 4 bits of an address. Compiled with PSC: Test-Recallfour.ps1.
class RecallfourSteps {
    [int[]]$Code; [int[]]$Into; [int[]]$First; [int[]]$Second; [int[]]$Num; [int[]]$Extra; [int[]]$Offset; [int[]]$Pack; [int[]]$Target
    [byte[]]$Vtcm; [byte[]]$In; [byte[]]$Tables; [byte[]]$Out; [byte[]]$Arguments
    [int[]]$Reg; [int[]]$Vec; [int[]]$Pred; [int]$At; [int]$Loops; [int]$Start; [long]$Ran
    hidden [int[]]$ScalarTo; hidden [int[]]$Scalar; hidden [int[]]$VectorTo; hidden [int[]]$Vector

    static [RecallfourSteps] Create([int]$steps) {
        [RecallfourSteps]$m = [RecallfourSteps]::new()
        $m.Code = [int[]]::new($steps); $m.Into = [int[]]::new($steps); $m.First = [int[]]::new($steps); $m.Second = [int[]]::new($steps); $m.Num = [int[]]::new($steps)
        $m.Extra = [int[]]::new($steps); $m.Offset = [int[]]::new($steps); $m.Pack = [int[]]::new($steps); $m.Target = [int[]]::new($steps)
        $m.Reg = [int[]]::new(32); $m.Vec = [int[]]::new(1024); $m.Pred = [int[]]::new(4)
        $m.ScalarTo = [int[]]::new(8); $m.Scalar = [int[]]::new(8); $m.VectorTo = [int[]]::new(8); $m.Vector = [int[]]::new(256)
        return $m
    }
    static [int] Wrap([long]$v) { [long]$u = $v -band 4294967295L; if ($u -ge 2147483648L) { $u = $u - 4294967296L }; return [int]$u }
    static [long] Unsigned([int]$v) { return ([long]$v) -band 4294967295L }
    static [float] Float([int]$b) { return [BitConverter]::Int32BitsToSingle($b) }
    static [int] Bits([float]$v) { return [BitConverter]::SingleToInt32Bits($v) }
    hidden [byte[]] Memory([int]$address) {
        [int]$which = [int](([RecallfourSteps]::Unsigned($address)) -shr 28)
        if ($which -eq 1) { return $this.Vtcm }
        if ($which -eq 2) { return $this.In }
        if ($which -eq 3) { return $this.Tables }
        if ($which -eq 4) { return $this.Out }
        if ($which -eq 5) { return $this.Arguments }
        throw [InvalidOperationException]::new('A step reads or writes outside the buffers.')
    }
    # 0: the end. 1: at the label hook_silu. 2: at the label hook_group_end. 3: after a pause, a thread waiting for another.
    [int] Run() {
        [int[]]$rg = $this.Reg; [int[]]$vr = $this.Vec
        while ($this.At -lt $this.Code.Length) {
            [int]$scalars = 0; [int]$vectors = 0; [int]$jump = -1; [int]$end = 0; [int]$more = 1
            [int]$storeAt = 0; [int]$storeFrom = -1; [int]$store = 0; [int]$storeValue = 0
            while ($more -eq 1) {
                [int]$k = $this.At; $this.At = $k + 1; $this.Ran = $this.Ran + 1
                [int]$op = $this.Code[$k]; [int]$d = $this.Into[$k]; [int]$a = $this.First[$k]; [int]$b = $this.Second[$k]; [int]$n = $this.Num[$k]
                $more = $this.Pack[$k]
                if ($op -eq 0) { continue }
                if ($op -eq 25) { continue }
                if ($op -eq 26) { return 0 }
                if ($op -eq 27) { return 1 }
                if ($op -eq 28) { return 2 }
                if ($op -eq 29) { return 3 }
                if ($op -ge 30) {
                    # vector operations: 32 lanes of 32 bits
                    if ($op -eq 31) {
                        $storeAt = [RecallfourSteps]::Wrap([long]$rg[$a] + $this.Offset[$k]); $storeFrom = $b; $store = 2
                        if (($storeAt -band 127) -ne 0) { throw [InvalidOperationException]::new('An unaligned vector store.') }
                        continue
                    }
                    [int]$to = 32 * $vectors; $this.VectorTo[$vectors] = $d; $vectors = $vectors + 1
                    [int]$y = 32 * $a; [int]$z = 32 * $b
                    if ($op -eq 30) {
                        [int]$from = [RecallfourSteps]::Wrap([long]$rg[$a] + $this.Offset[$k])
                        if (($from -band 127) -ne 0) { throw [InvalidOperationException]::new('An unaligned vector load.') }
                        [Buffer]::BlockCopy($this.Memory($from), ($from -band 268435455), $this.Vector, 4 * $to, 128)
                        continue
                    }
                    if ($op -eq 42 -or $op -eq 43) {
                        if ($a -ne $b) { throw [InvalidOperationException]::new('Only a turn of one vector is known.') }
                        [int]$by = $n; if ($op -eq 43) { $by = $rg[[int]$this.Extra[$k]] -band 127 }
                        if (($by -band 3) -ne 0) { throw [InvalidOperationException]::new('A turn by part of a word.') }
                        for ([int]$l = 0; $l -lt 32; $l++) { $this.Vector[$to + $l] = $vr[$y + (($l + ($by -shr 2)) -band 31)] }
                        continue
                    }
                    for ([int]$l = 0; $l -lt 32; $l++) {
                        [int]$w = 0
                        if ($op -eq 32) { $w = $rg[$a] }
                        elseif ($op -eq 33) { $w = $vr[$y + $l] -bxor $vr[$z + $l] }
                        elseif ($op -eq 34) { $w = [RecallfourSteps]::Wrap([Math]::Abs([long]$vr[$y + $l])) }
                        elseif ($op -eq 35) { $w = [Math]::Max($vr[$y + $l], $vr[$z + $l]) }
                        elseif ($op -eq 36) { $w = [RecallfourSteps]::Wrap([long]$vr[$y + $l] + $vr[$z + $l]) }
                        elseif ($op -eq 37) { $w = [RecallfourSteps]::Wrap([long]$vr[$y + $l] - $vr[$z + $l]) }
                        elseif ($op -eq 38) { $w = [RecallfourSteps]::Wrap(([long]$vr[$y + $l]) -shl ($rg[$b] -band 31)) }
                        elseif ($op -eq 39) { $w = $vr[$y + $l] -shr ($rg[$b] -band 31) }
                        elseif ($op -eq 40) { $w = [int][Math]::Min(2147483647L, ((([long]$vr[$y + $l]) * ($vr[$z + $l] -shr 16)) + 16384L) -shr 15) }
                        elseif ($op -eq 41) { $w = [int]((([long]$vr[$y + $l]) * ($vr[$z + $l] -band 65535)) -shr 16) }
                        elseif ($op -eq 44) { $w = $vr[$y + $l] -band $vr[$z + $l] }
                        elseif ($op -eq 45) { $w = $vr[$y + $l] -bor $vr[$z + $l] }
                        elseif ($op -eq 46) {
                            # a shift by a vector: only 0 to 31 is known here, anything else stops the run
                            [int]$places = $vr[$z + $l]
                            if ($places -lt 0 -or $places -gt 31) { throw [InvalidOperationException]::new('A vector shift outside 0 to 31.') }
                            $w = $vr[$y + $l] -shr $places
                        }
                        else { throw [InvalidOperationException]::new('An unknown vector step.') }
                        $this.Vector[$to + $l] = $w
                    }
                    continue
                }
                if ($op -eq 16) { if ($this.Pred[[int]$this.Extra[$k]] -ne 0) { $jump = $this.Target[$k] }; continue }
                if ($op -eq 14) { $this.Pred[$d] = 0; if ([RecallfourSteps]::Unsigned($rg[$a]) -gt [RecallfourSteps]::Unsigned($rg[$b])) { $this.Pred[$d] = 1 }; continue }
                if ($op -eq 15) { $this.Pred[$d] = 0; if ($rg[$a] -eq $rg[$b]) { $this.Pred[$d] = 1 }; continue }
                if ($op -eq 22) { $storeAt = [RecallfourSteps]::Wrap([long]$rg[$a] + $this.Offset[$k]); $storeValue = $rg[$b]; $store = 1; continue }
                if ($op -eq 23) { $this.Loops = $rg[$a]; $this.Start = $this.Target[$k]; continue }
                if ($op -eq 24) { $end = 1; continue }
                [int]$value = 0; [int]$dest = $d
                if ($op -eq 1) { $dest = [int]$this.Extra[$k]; $value = [RecallfourSteps]::Wrap((([long]$rg[$dest]) -band 4294901760L) -bor $n) }
                elseif ($op -eq 2) { $dest = [int]$this.Extra[$k]; $value = [RecallfourSteps]::Wrap((([long]$rg[$dest]) -band 65535L) -bor (([long]$n) -shl 16)) }
                elseif ($op -eq 3) { $value = $n }
                elseif ($op -eq 4) { $value = [RecallfourSteps]::Wrap([long]$rg[$a] + $rg[$b]) }
                elseif ($op -eq 5) { $value = [RecallfourSteps]::Wrap([long]$rg[$a] + $n) }
                elseif ($op -eq 6) { $value = [RecallfourSteps]::Wrap([long]$rg[$a] - $rg[$b]) }
                elseif ($op -eq 7) { $value = $rg[$a] -band $rg[$b] }
                elseif ($op -eq 8) { $value = $rg[$a] -bor $rg[$b] }
                elseif ($op -eq 9) { $value = [RecallfourSteps]::Wrap([long]$rg[$a] * $rg[$b]) }
                elseif ($op -eq 10) { $value = [RecallfourSteps]::Wrap(([long]$rg[$a]) -shl $n) }
                elseif ($op -eq 11) { $value = [RecallfourSteps]::Wrap(([RecallfourSteps]::Unsigned($rg[$a])) -shr $n) }
                elseif ($op -eq 12) { $value = [Math]::Max($rg[$a], $rg[$b]) }
                elseif ($op -eq 13) { $value = [Math]::Min($rg[$a], $rg[$b]) }
                elseif ($op -eq 17) { [float]$f = [float]([RecallfourSteps]::Float($rg[$a]) * [RecallfourSteps]::Float($rg[$b])); $value = [RecallfourSteps]::Bits($f) }
                elseif ($op -eq 18) { [float]$f = [float]([RecallfourSteps]::Float($rg[$a]) - [RecallfourSteps]::Float($rg[$b])); $value = [RecallfourSteps]::Bits($f) }
                elseif ($op -eq 19) { $value = [RecallfourSteps]::Bits([float]$rg[$a]) }
                elseif ($op -eq 20) { $value = [int][Math]::Truncate([double][RecallfourSteps]::Float($rg[$a])) }
                elseif ($op -eq 21) {
                    [int]$from = [RecallfourSteps]::Wrap([long]$rg[$a] + $this.Offset[$k])
                    if (($from -band 3) -ne 0) { throw [InvalidOperationException]::new('An unaligned load.') }
                    $value = [BitConverter]::ToInt32($this.Memory($from), ($from -band 268435455))
                }
                else { throw [InvalidOperationException]::new('An unknown step.') }
                $this.ScalarTo[$scalars] = $dest; $this.Scalar[$scalars] = $value; $scalars = $scalars + 1
            }
            # a packet reads before it writes: a store takes the register as it was when the packet began
            if ($store -eq 2) { [Buffer]::BlockCopy($vr, 128 * $storeFrom, $this.Memory($storeAt), ($storeAt -band 268435455), 128) }
            if ($store -eq 1) { [byte[]]$word = [BitConverter]::GetBytes($storeValue); [Buffer]::BlockCopy($word, 0, $this.Memory($storeAt), ($storeAt -band 268435455), 4) }
            for ([int]$i = 0; $i -lt $scalars; $i++) { $rg[$this.ScalarTo[$i]] = $this.Scalar[$i] }
            for ([int]$i = 0; $i -lt $vectors; $i++) { [Buffer]::BlockCopy($this.Vector, 128 * $i, $vr, 128 * $this.VectorTo[$i], 128) }
            if ($jump -ge 0) { $this.At = $jump }
            elseif ($end -eq 1 -and $this.Loops -gt 1) { $this.Loops = $this.Loops - 1; $this.At = $this.Start }
        }
        return 0
    }
}
