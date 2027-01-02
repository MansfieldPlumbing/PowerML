# F32 attention over already projected, normalized and rotated Q/K and projected V.
# Layout is [head, frame, component]. Kept keys precede local keys.
class Yue2Attention {
    static [float] Score([float[]]$q, [float[]]$kk, [float[]]$kl,
                         [int]$qi, [int]$head, [int]$key, [int]$kept,
                         [int]$local, [int]$width, [float]$scale) {
        [float]$sum = 0
        if ($key -lt $kept) {
            [int]$ki = ($head * $kept + $key) * $width
            for ([int]$d=0; $d -lt $width; $d++) {
                $sum = [float]($sum + [float]($q[$qi+$d] * $kk[$ki+$d]))
            }
        } else {
            [int]$ki = ($head * $local + $key - $kept) * $width
            for ([int]$d=0; $d -lt $width; $d++) {
                $sum = [float]($sum + [float]($q[$qi+$d] * $kl[$ki+$d]))
            }
        }
        return [float]($sum * $scale)
    }

    # Materialize all scores, normalize them in place, then consume V.
    static [void] Materialized([float[]]$q, [float[]]$kk, [float[]]$vk,
                              [float[]]$kl, [float[]]$vl, [float[]]$out,
                              [float[]]$scores, [int]$frames, [int]$kept,
                              [int]$qh, [int]$kh, [int]$width, [float]$scale) {
        [int]$total = $kept + $frames
        [int]$group = [int]($qh / $kh)
        for ([int]$h=0; $h -lt $qh; $h++) {
            [int]$kv = [int][Math]::Floor($h / $group)
            for ([int]$i=0; $i -lt $frames; $i++) {
                [int]$qi = ($h*$frames+$i)*$width
                [int]$si = ($h*$frames+$i)*$total
                for ([int]$k=0; $k -lt $total; $k++) {
                    $scores[$si+$k] = [Yue2Attention]::Score($q,$kk,$kl,$qi,$kv,$k,$kept,$frames,$width,$scale)
                }
            }
        }
        for ([int]$row=0; $row -lt $qh*$frames; $row++) {
            [int]$si = $row*$total
            [float]$m = [float]::NegativeInfinity
            for ([int]$k=0; $k -lt $total; $k++) {
                if ($scores[$si+$k] -gt $m) { $m = $scores[$si+$k] }
            }
            [float]$l = 0
            for ([int]$k=0; $k -lt $total; $k++) {
                [float]$e = [float][Math]::Exp([double]([float]($scores[$si+$k]-$m)))
                $scores[$si+$k] = $e
                $l = [float]($l+$e)
            }
            for ([int]$k=0; $k -lt $total; $k++) {
                $scores[$si+$k] = [float]($scores[$si+$k]/$l)
            }
        }
        for ([int]$h=0; $h -lt $qh; $h++) {
            [int]$kv = [int][Math]::Floor($h / $group)
            for ([int]$i=0; $i -lt $frames; $i++) {
                [int]$qi = ($h*$frames+$i)*$width
                [int]$si = ($h*$frames+$i)*$total
                for ([int]$d=0; $d -lt $width; $d++) { $out[$qi+$d] = 0 }
                for ([int]$k=0; $k -lt $total; $k++) {
                    [float]$p = $scores[$si+$k]
                    if ($k -lt $kept) {
                        [int]$vi = ($kv*$kept+$k)*$width
                        for ([int]$d=0; $d -lt $width; $d++) {
                            $out[$qi+$d] = [float]($out[$qi+$d]+[float]($p*$vk[$vi+$d]))
                        }
                    } else {
                        [int]$vi = ($kv*$frames+$k-$kept)*$width
                        for ([int]$d=0; $d -lt $width; $d++) {
                            $out[$qi+$d] = [float]($out[$qi+$d]+[float]($p*$vl[$vi+$d]))
                        }
                    }
                }
            }
        }
    }
    # Scratch is reused for one query head and one query tile at a time.
    static [void] Tiled([float[]]$q, [float[]]$kk, [float[]]$vk,
                        [float[]]$kl, [float[]]$vl, [float[]]$out,
                        [float[]]$scores, [float[]]$m, [float[]]$l,
                        [float[]]$acc, [int]$frames, [int]$kept,
                        [int]$qh, [int]$kh, [int]$width, [float]$scale,
                        [int]$bq, [int]$bk) {
        [int]$total = $kept+$frames
        [int]$group = [int]($qh / $kh)
        for ([int]$first=0; $first -lt $frames; $first+=$bq) {
            [int]$nr = [Math]::Min($bq, [int]($frames-$first))
            for ([int]$h=0; $h -lt $qh; $h++) {
                [int]$kv = [int][Math]::Floor($h / $group)
                for ([int]$r=0; $r -lt $nr; $r++) {
                    $m[$r] = [float]::NegativeInfinity
                    $l[$r] = 0
                    for ([int]$d=0; $d -lt $width; $d++) { $acc[$r*$width+$d] = 0 }
                }
                for ([int]$start=0; $start -lt $total; $start+=$bk) {
                    [int]$nk = [Math]::Min($bk, [int]($total-$start))
                    for ([int]$r=0; $r -lt $nr; $r++) {
                        [int]$qi = ($h*$frames+$first+$r)*$width
                        [float]$next = $m[$r]
                        for ([int]$j=0; $j -lt $nk; $j++) {
                            [float]$s = [Yue2Attention]::Score($q,$kk,$kl,$qi,$kv,($start+$j),$kept,$frames,$width,$scale)
                            $scores[$r*$bk+$j] = $s
                            if ($s -gt $next) { $next = $s }
                        }
                        [float]$repair = 0
                        if ($start -ne 0) {
                            $repair = [float][Math]::Exp([double]([float]($m[$r]-$next)))
                        }
                        $l[$r] = [float]($l[$r]*$repair)
                        for ([int]$d=0; $d -lt $width; $d++) {
                            $acc[$r*$width+$d] = [float]($acc[$r*$width+$d]*$repair)
                        }
                        $m[$r] = $next
                        for ([int]$j=0; $j -lt $nk; $j++) {
                            [float]$e = [float][Math]::Exp([double]([float]($scores[$r*$bk+$j]-$next)))
                            $l[$r] = [float]($l[$r]+$e)
                            [int]$key = $start+$j
                            if ($key -lt $kept) {
                                [int]$vi = ($kv*$kept+$key)*$width
                                for ([int]$d=0; $d -lt $width; $d++) {
                                    $acc[$r*$width+$d] = [float]($acc[$r*$width+$d]+[float]($e*$vk[$vi+$d]))
                                }
                            } else {
                                [int]$vi = ($kv*$frames+$key-$kept)*$width
                                for ([int]$d=0; $d -lt $width; $d++) {
                                    $acc[$r*$width+$d] = [float]($acc[$r*$width+$d]+[float]($e*$vl[$vi+$d]))
                                }
                            }
                        }
                    }
                }
                for ([int]$r=0; $r -lt $nr; $r++) {
                    [int]$qi = ($h*$frames+$first+$r)*$width
                    for ([int]$d=0; $d -lt $width; $d++) {
                        $out[$qi+$d] = [float]($acc[$r*$width+$d]/$l[$r])
                    }
                }
            }
        }
    }
}
