# The recurrence over a block of 64 rows in two forms, on the PC only: row by row (the reference's order) and with the table at the block's start held fixed, so that
# most of the work becomes plain products of matrices. Test-RecurBlock.ps1 holds both against the reference. With a table S, per row t and head:
#   S_t = keep_t S_(t-1) + k_t delta_t^T,  delta_t = g_t (v_t - keep_t S_(t-1)^T k_t),  read_t = S_t^T q_t
# and with P_t the product of keep to row t, R(t,j) that of rows j+1 to t, S_0 the table before the block:
#   lookup_t = P_t (S_0^T k_t) + sum over j<t of R(t,j) (k_j . k_t) delta_j
#   read_t   = P_t (S_0^T q_t) + sum over j<=t of R(t,j) (k_j . q_t) delta_j
#   S_64     = P_64 S_0 + sum over j of R(64,j) k_j delta_j^T
# Mode 0: row by row in double precision. Mode 1: the block form in double precision. Mode 2: the block form with what the matrix unit would be given as 16-bit
# numbers (keys and queries Q15, S_0 and the deltas with one scale a table), its products exact, the serial part's coefficients Q15 and delta in 2^-24.
class RecurBlockPlain {
    static [double] Whole([double]$x, [double]$unit) { return [Math]::Round($x / $unit) * $unit }
    static [double] Unit([double[]]$x, [int]$from, [int]$count, [int]$bits) {
        [double]$most = 1e-30; for ([int]$i = 0; $i -lt $count; $i++) { $most = [Math]::Max($most, [Math]::Abs($x[$from + $i])) }
        return $most / ([Math]::Pow(2.0, $bits - 1) - 1.0)
    }
    # y: 64 rows of 10,240 (q at 128 qh, k at 2,048 + 128 qh, v at 4,096 + 128 h). side, e: 64 rows of 6,144. fade, rate: 64 rows of 48. state: 48 tables, changed
    # bits: of the keys and queries in the products, of S_0 for the products, of the deltas for the table's update, of the keys (times R) in the table's update; used in
    # mode 2 alone
    static [void] Run([int]$mode, [int[]]$bits, [double[]]$y, [double[]]$side, [double[]]$fade, [double[]]$rate, [double[]]$speed, [double[]]$shift, [double[]]$gains, [double[]]$state, [double[]]$e) {
        [double[]]$k = [double[]]::new(8192); [double[]]$q = [double[]]::new(8192); [double[]]$exact = [double[]]::new(8192); [double[]]$keep = [double[]]::new(64); [double[]]$g = [double[]]::new(64)
        [double[]]$delta = [double[]]::new(8192); [double[]]$read = [double[]]::new(128); [double[]]$look = [double[]]::new(128); [double[]]$s0 = [double[]]::new(16384); [double[]]$given = [double[]]::new(16384); [double[]]$r = [double[]]::new(64)
        [double]$q15 = 1.0 / 32768.0; [double]$kunit = [Math]::Pow(2.0, 1 - $bits[0]); [double]$one24 = 1.0 / 16777216.0; [double]$root = [Math]::Sqrt(128.0)
        for ([int]$h = 0; $h -lt 48; $h++) {
            [int]$qh = [int][Math]::Floor($h / 3.0)
            for ([int]$t = 0; $t -lt 64; $t++) {
                [double]$ks = 0.0; [double]$qs = 0.0
                for ([int]$i = 0; $i -lt 128; $i++) { [double]$a = $y[10240 * $t + 2048 + 128 * $qh + $i]; $ks += $a * $a; [double]$b = $y[10240 * $t + 128 * $qh + $i]; $qs += $b * $b }
                [double]$kn = 1.0 / [Math]::Sqrt($ks + 1e-6); [double]$qn = 1.0 / [Math]::Sqrt(128.0 * ($qs + 1e-6))
                for ([int]$i = 0; $i -lt 128; $i++) {
                    [double]$kv = $y[10240 * $t + 2048 + 128 * $qh + $i] * $kn; [double]$qv = $y[10240 * $t + 128 * $qh + $i] * $qn
                    # the query is given to the matrix unit without its 1 / sqrt(128), which the read takes back
                    $exact[128 * $t + $i] = $kv
                    if ($mode -eq 2) { $kv = [RecurBlockPlain]::Whole($kv, $kunit); $qv = [RecurBlockPlain]::Whole($qv * $root, $kunit) / $root }
                    $k[128 * $t + $i] = $kv; $q[128 * $t + $i] = $qv
                }
                [double]$soft = [Math]::Log(1.0 + [Math]::Exp($fade[48 * $t + $h] + $shift[$h]))
                $keep[$t] = [Math]::Exp(0.0 - $speed[$h] * $soft)
                $g[$t] = 1.0 / (1.0 + [Math]::Exp(0.0 - $rate[48 * $t + $h]))
            }
            [int]$table = 16384 * $h
            if ($mode -eq 0) {
                for ([int]$t = 0; $t -lt 64; $t++) {
                    for ([int]$j = 0; $j -lt 128; $j++) { $look[$j] = 0.0; $read[$j] = 0.0 }
                    for ([int]$i = 0; $i -lt 128; $i++) {
                        [double]$ki = $k[128 * $t + $i]
                        for ([int]$j = 0; $j -lt 128; $j++) { [double]$s = $state[$table + 128 * $i + $j] * $keep[$t]; $state[$table + 128 * $i + $j] = $s; $look[$j] += $s * $ki }
                    }
                    for ([int]$j = 0; $j -lt 128; $j++) { $look[$j] = $g[$t] * ($y[10240 * $t + 4096 + 128 * $h + $j] - $look[$j]) }
                    for ([int]$i = 0; $i -lt 128; $i++) {
                        [double]$ki = $k[128 * $t + $i]; [double]$qi = $q[128 * $t + $i]
                        for ([int]$j = 0; $j -lt 128; $j++) { [double]$s = $state[$table + 128 * $i + $j] + $ki * $look[$j]; $state[$table + 128 * $i + $j] = $s; $read[$j] += $s * $qi }
                    }
                    [RecurBlockPlain]::Finish($read, $gains, $side, $e, 6144 * $t + 128 * $h)
                }
                continue
            }
            [double]$unit = [RecurBlockPlain]::Unit($state, $table, 16384, $bits[1])
            # the products are given S_0 in 16 bits; the table after the block is made from S_0 whole, which stays in its 32-bit place
            for ([int]$i = 0; $i -lt 16384; $i++) { [double]$s = $state[$table + $i]; $s0[$i] = $s; if ($mode -eq 2) { $s = [RecurBlockPlain]::Whole($s, $unit) }; $given[$i] = $s }
            [double]$p = 1.0
            for ([int]$t = 0; $t -lt 64; $t++) {
                $p = $p * $keep[$t]
                for ([int]$j = 0; $j -lt 128; $j++) { $look[$j] = 0.0; $read[$j] = 0.0 }
                for ([int]$i = 0; $i -lt 128; $i++) {
                    [double]$ki = $k[128 * $t + $i]; [double]$qi = $q[128 * $t + $i]
                    for ([int]$j = 0; $j -lt 128; $j++) { $look[$j] += $given[128 * $i + $j] * $ki; $read[$j] += $given[128 * $i + $j] * $qi }
                }
                for ([int]$j = 0; $j -lt 128; $j++) { $look[$j] *= $p; $read[$j] *= $p }
                # r[j] is R(t, j) for the rows before this one
                for ([int]$before = 0; $before -lt $t; $before++) {
                    $r[$before] = $r[$before] * $keep[$t]
                    [double]$kk = 0.0; [double]$qk = 0.0
                    for ([int]$i = 0; $i -lt 128; $i++) { $kk += $k[128 * $before + $i] * $k[128 * $t + $i]; $qk += $k[128 * $before + $i] * $q[128 * $t + $i] }
                    $kk *= $r[$before]; $qk *= $r[$before]
                    if ($mode -eq 2) { $kk = [Math]::Round($kk / $q15) * $q15; $qk = [Math]::Round($qk / $q15) * $q15 }
                    for ([int]$j = 0; $j -lt 128; $j++) { [double]$d = $delta[128 * $before + $j]; $look[$j] += $kk * $d; $read[$j] += $qk * $d }
                }
                $r[$t] = 1.0
                [double]$own = 0.0
                for ([int]$i = 0; $i -lt 128; $i++) { $own += $k[128 * $t + $i] * $q[128 * $t + $i] }
                for ([int]$j = 0; $j -lt 128; $j++) {
                    [double]$d = $g[$t] * ($y[10240 * $t + 4096 + 128 * $h + $j] - $look[$j])
                    if ($mode -eq 2) { $d = [Math]::Round($d / $one24) * $one24 }
                    $delta[128 * $t + $j] = $d; $read[$j] += $own * $d
                }
                [RecurBlockPlain]::Finish($read, $gains, $side, $e, 6144 * $t + 128 * $h)
            }
            # the table after the block
            [double]$of = [RecurBlockPlain]::Unit($delta, 0, 8192, $bits[2])
            for ([int]$i = 0; $i -lt 16384; $i++) { $state[$table + $i] = $s0[$i] * $p }
            for ([int]$t = 0; $t -lt 64; $t++) {
                for ([int]$i = 0; $i -lt 128; $i++) {
                    [double]$a = $(if ($mode -eq 2) { $exact[128 * $t + $i] } else { $k[128 * $t + $i] }) * $r[$t]
                    if ($mode -eq 2) { $a = [RecurBlockPlain]::Whole($a, [Math]::Pow(2.0, 1 - $bits[3])) }
                    for ([int]$j = 0; $j -lt 128; $j++) { [double]$d = $delta[128 * $t + $j]; if ($mode -eq 2) { $d = [Math]::Round($d / $of) * $of }; $state[$table + 128 * $i + $j] += $a * $d }
                }
            }
            if ($mode -eq 2) { for ([int]$i = 0; $i -lt 16384; $i++) { $state[$table + $i] = [Math]::Round($state[$table + $i] / $one24) * $one24 } }
        }
    }
    static [void] Finish([double[]]$read, [double[]]$gains, [double[]]$side, [double[]]$e, [int]$at) {
        [double]$sum = 0.0; for ([int]$j = 0; $j -lt 128; $j++) { $sum += $read[$j] * $read[$j] }
        $sum = $sum / 128.0 + 1e-6
        [double]$n = 1.0 / [Math]::Sqrt($sum)
        for ([int]$j = 0; $j -lt 128; $j++) { [double]$x = $side[$at + $j]; $e[$at + $j] = $read[$j] * $n * $gains[$j] * ($x / (1.0 + [Math]::Exp(0.0 - $x))) }
    }
}
