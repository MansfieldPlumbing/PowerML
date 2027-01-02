# The whole engine. [Yue2Writer] sings codes and paints them into sound latents; [Yue2Sound] turns latents into stereo.
. $PSScriptRoot/Ggml.ps1

class Yue2Net {
    static [type]$Lib = ('Ggml' -as [type])
    [IntPtr]$Weights; [string]$Prefix = ''; [int]$Threads = [Math]::Min(4, [Environment]::ProcessorCount)
    [Collections.Generic.Dictionary[string, IntPtr]]$Found = [Collections.Generic.Dictionary[string, IntPtr]]::new()
    static [IntPtr]$Pool = [IntPtr]::Zero; static [long]$PoolBytes = 9GB   # Windows sets all of it aside at once, so ask for less there when the song is short
    static [long]$PoolUsed = 0   # the most any graph has needed
    [scriptblock]$Tell   # told how far the work is: stage, done, of
    static [float]$Even = [float](1 / [MathF]::Sqrt(128))   # attention scale for heads 128 wide

    Yue2Net([string]$file, [string]$under) {
        $slot = [Runtime.InteropServices.Marshal]::AllocHGlobal(8); $how = ('GgufInit' -as [type])::new(); $how.Context = $slot
        if ([Yue2Net]::Lib::gguf_init_from_file(($text = [Runtime.InteropServices.Marshal]::StringToCoTaskMemUTF8($file)), $how) -eq [IntPtr]::Zero) { throw "Could not open $file" }
        [Runtime.InteropServices.Marshal]::FreeCoTaskMem($text); $this.Weights = [Runtime.InteropServices.Marshal]::ReadIntPtr($slot); $this.Prefix = $under; [Runtime.InteropServices.Marshal]::FreeHGlobal($slot)
        if ([Yue2Net]::Pool -eq [IntPtr]::Zero) { [Yue2Net]::Room([Yue2Net]::PoolBytes) }
    }
    static [IntPtr]$PoolStart = [IntPtr]::Zero
    static [void] Room([long]$bytes) {
        if ([Yue2Net]::PoolStart -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::FreeHGlobal([Yue2Net]::PoolStart); [Yue2Net]::PoolStart = [Yue2Net]::Pool = [IntPtr]::Zero }
        [Yue2Net]::PoolStart = [Runtime.InteropServices.Marshal]::AllocHGlobal([IntPtr]($bytes + 64)); [Yue2Net]::PoolBytes = $bytes; [Yue2Net]::Pool = [IntPtr]([Yue2Net]::PoolStart.ToInt64() + 63 -band -64L)
    }
    [IntPtr] Find([string]$name) { $text = [Runtime.InteropServices.Marshal]::StringToCoTaskMemUTF8($this.Prefix + $name); $t = [Yue2Net]::Lib::ggml_get_tensor($this.Weights, $text); [Runtime.InteropServices.Marshal]::FreeCoTaskMem($text); return $t }
    [bool] Has([string]$name) { return $this.Find($name) -ne [IntPtr]::Zero }
    [IntPtr] T([string]$name) {
        $t = [IntPtr]::Zero
        if (!$this.Found.TryGetValue($name, [ref]$t)) { $t = $this.Find($name); if ($t -eq [IntPtr]::Zero) { throw "The weights have no $name" }; $this.Found[$name] = $t }
        return $t
    }
    # Room that is reused by every graph, and room that stays until it is freed.
    [IntPtr] Begin() { $i = ('GgmlInit' -as [type])::new(); $i.Size = [Yue2Net]::PoolBytes; $i.Buffer = [Yue2Net]::Pool; return [Yue2Net]::Lib::ggml_init($i) }
    [IntPtr] Keep([long]$bytes) { $i = ('GgmlInit' -as [type])::new(); $i.Size = $bytes + 1MB; $c = [Yue2Net]::Lib::ggml_init($i); if ($c -eq [IntPtr]::Zero) { throw "No room for $bytes bytes" }; return $c }
    [void] Compute([IntPtr]$c, [IntPtr]$g) { if ([Yue2Net]::Lib::ggml_graph_compute_with_ctx($c, $g, $this.Threads) -ne 0) { throw 'ggml could not run the graph' }; [Yue2Net]::PoolUsed = [Math]::Max([Yue2Net]::PoolUsed, [Yue2Net]::Lib::ggml_used_mem($c)) }
    [float[]] End([IntPtr]$c, [IntPtr]$out) {
        $g = [Yue2Net]::Lib::ggml_new_graph_custom($c, 4096, 0); [Yue2Net]::Lib::ggml_build_forward_expand($g, $out); $this.Compute($c, $g)
        $r = $this.Read($out); [Yue2Net]::Lib::ggml_free($c); return $r
    }
    [float[]] Read([IntPtr]$t) { $r = [float[]]::new([Yue2Net]::Lib::ggml_nelements($t)); [Runtime.InteropServices.Marshal]::Copy([Yue2Net]::Lib::ggml_get_data($t), $r, 0, $r.Length); return $r }
    [IntPtr] In([IntPtr]$c, [float[]]$x, [int]$wide) { $t = [Yue2Net]::Lib::ggml_new_tensor_2d($c, 0, $wide, $x.Length / $wide); [Runtime.InteropServices.Marshal]::Copy($x, 0, [Yue2Net]::Lib::ggml_get_data($t), $x.Length); return $t }
    [IntPtr] Ints([IntPtr]$c, [int[]]$x) { $t = [Yue2Net]::Lib::ggml_new_tensor_1d($c, 26, $x.Length); [Runtime.InteropServices.Marshal]::Copy($x, 0, [Yue2Net]::Lib::ggml_get_data($t), $x.Length); return $t }
    [IntPtr] F32([IntPtr]$c, [string]$name) { return [Yue2Net]::Lib::ggml_cast($c, $this.T($name), 0) }
}

class Yue2Writer : Yue2Net {
    static [int]$Wide = 2048; static [int]$Layers = 28; static [int]$End = 151852; static [int]$Choices = 32769
    [double[]]$Pull; [double[]]$Voice; [int]$FirstRow = 151852; [int]$Rows = 32769   # the odds asked for: codes, or text while composing
    # Optional differential test input, in row-major F32 order. Only this AR matrix may be replaced.
    [float[]]$ProjectionOverride14
    [bool]$RotateProjection14
    Yue2Writer([string]$file) : base($file, 'model_weights/') { if (!$this.Has('lm_head.weight')) { $this.Prefix = '' } }

    [IntPtr] Mul([IntPtr]$c, [string]$name, [IntPtr]$x) {
        if ($name -ceq 'model.layers.14.self_attn.o_proj' -and $null -ne $this.ProjectionOverride14) {
            if ($this.ProjectionOverride14.Length -ne 2048 * 2048) { throw 'Invalid layer 14 projection override' }
            if ($this.RotateProjection14) { $x = $this.RotateProjectionInput($c, $x) }
            return [Yue2Net]::Lib::ggml_mul_mat($c, $this.In($c, $this.ProjectionOverride14, 2048), $x)
        }
        return [Yue2Net]::Lib::ggml_mul_mat($c, $this.T("$name.weight"), $x)
    }
    # Normalized Walsh-Hadamard transform within each 128-channel block.
    [IntPtr] RotateProjectionInput([IntPtr]$c, [IntPtr]$x) {
        [long]$frameCount = [Yue2Net]::Lib::ggml_nrows($x)
        for ([int]$span=2; $span -le 128; $span*=2) {
            [int]$half = $span / 2
            $shape = [Yue2Net]::Lib::ggml_reshape_4d($c, $x, $span, (128 / $span), 16, $frameCount)
            $left = [Yue2Net]::Lib::ggml_view_4d($c, $shape, $half, (128 / $span), 16, $frameCount, (4L * $span), 512, 8192, 0)
            $right = [Yue2Net]::Lib::ggml_view_4d($c, $shape, $half, (128 / $span), 16, $frameCount, (4L * $span), 512, 8192, (4L * $half))
            $plus = [Yue2Net]::Lib::ggml_add($c, $left, $right)
            $minus = [Yue2Net]::Lib::ggml_sub($c, $left, $right)
            $x = [Yue2Net]::Lib::ggml_reshape_2d($c, [Yue2Net]::Lib::ggml_concat($c, $plus, $minus, 0), 2048, $frameCount)
        }
        return [Yue2Net]::Lib::ggml_scale($c, $x, [float](1 / [Math]::Sqrt(128)))
    }
    [IntPtr] Norm([IntPtr]$c, [IntPtr]$x, [string]$name) { return [Yue2Net]::Lib::ggml_mul($c, [Yue2Net]::Lib::ggml_rms_norm($c, $x, 1e-6), $this.F32($c, "$name.weight")) }
    [IntPtr] Turn([IntPtr]$c, [IntPtr]$x, [IntPtr]$at) { return [Yue2Net]::Lib::ggml_rope_ext($c, $x, $at, [IntPtr]::Zero, 128, 2, 0, 1e6, 1, 0, 1, 32, 1) }
    [IntPtr] Mlp([IntPtr]$c, [IntPtr]$x, [string]$p, [string]$norm) {
        $h = $this.Norm($c, $x, "$p$norm")
        $f = [Yue2Net]::Lib::ggml_mul($c, [Yue2Net]::Lib::ggml_silu($c, $this.Mul($c, "${p}mlp.gate_proj", $h)), $this.Mul($c, "${p}mlp.up_proj", $h))
        return [Yue2Net]::Lib::ggml_add($c, $x, $this.Mul($c, "${p}mlp.down_proj", $f))
    }

    # Reads tokens through every layer at once and leaves their keys and values in each cache given.
    # A cache keeps Count tokens from From on, as if the first token stood at Shift.
    [void] Listen([int[]]$ids, [object[]]$caches) {
        $n = $ids.Length; $d = [Yue2Writer]::Wide; $z = [IntPtr]::Zero
        $hold = $this.Keep([long]$n * $d * 4 + [long]$n * $n * 8)
        $state = [Yue2Net]::Lib::ggml_new_tensor_2d($hold, 0, $d, $n); $mask = [Yue2Net]::Lib::ggml_new_tensor_2d($hold, 0, $n, 2 * $n)
        $c = $this.Begin(); $g = [Yue2Net]::Lib::ggml_new_graph_custom($c, 4096, 0)
        [Yue2Net]::Lib::ggml_build_forward_expand($g, [Yue2Net]::Lib::ggml_cpy($c, [Yue2Net]::Lib::ggml_get_rows($c, $this.T('model.embed_tokens.weight'), $this.Ints($c, $ids)), $state))
        $one = [Yue2Net]::Lib::ggml_tri($c, [Yue2Net]::Lib::ggml_fill($c, [Yue2Net]::Lib::ggml_new_tensor_2d($c, 0, $n, $n), [float]::NegativeInfinity), 1)   # no looking ahead
        [Yue2Net]::Lib::ggml_build_forward_expand($g, [Yue2Net]::Lib::ggml_cpy($c, [Yue2Net]::Lib::ggml_concat($c, $one, $one, 1), $mask)); $this.Compute($c, $g); [Yue2Net]::Lib::ggml_free($c)
        for ($l = 0; $l -lt [Yue2Writer]::Layers; $l++) {
            $p = "model.layers.$l."; $a = "${p}self_attn."; $c = $this.Begin(); $g = [Yue2Net]::Lib::ggml_new_graph_custom($c, 4096, 0); $at = $this.Ints($c, [int[]](0..($n - 1)))
            $h = $this.Norm($c, $state, "${p}input_layernorm")
            $k0 = $this.Norm($c, [Yue2Net]::Lib::ggml_reshape_3d($c, $this.Mul($c, "${a}k_proj", $h), 128, 8, $n), "${a}k_norm")
            $k = [Yue2Net]::Lib::ggml_cont($c, [Yue2Net]::Lib::ggml_permute($c, $this.Turn($c, $k0, $at), 0, 2, 1, 3))
            $v = [Yue2Net]::Lib::ggml_cont($c, [Yue2Net]::Lib::ggml_permute($c, [Yue2Net]::Lib::ggml_reshape_3d($c, $this.Mul($c, "${a}v_proj", $h), 128, 8, $n), 0, 2, 1, 3))
            foreach ($q in $caches) {
                $ks = $k; if ($q.Shift) { $ks = [Yue2Net]::Lib::ggml_cont($c, [Yue2Net]::Lib::ggml_permute($c, $this.Turn($c, $k0, $this.Ints($c, [int[]]($q.Shift..($q.Shift + $n - 1)))), 0, 2, 1, 3)) }
                foreach ($pair in @(@($ks, $q.K[$l]), @($v, $q.V[$l]))) {
                    $src = [Yue2Net]::Lib::ggml_view_4d($c, $pair[0], 128, $q.Count, 8, 1, 512, 512L * $n, 4096L * $n, 512L * $q.From)
                    [Yue2Net]::Lib::ggml_build_forward_expand($g, [Yue2Net]::Lib::ggml_cpy($c, $src, [Yue2Net]::Lib::ggml_view_4d($c, $pair[1], 128, $q.Count, 8, 1, 512, 512L * $q.Room, 4096L * $q.Room, 0)))
                }
            }
            if ($l -lt [Yue2Writer]::Layers - 1) {
                $q0 = [Yue2Net]::Lib::ggml_cont($c, [Yue2Net]::Lib::ggml_permute($c, $this.Turn($c, $this.Norm($c, [Yue2Net]::Lib::ggml_reshape_3d($c, $this.Mul($c, "${a}q_proj", $h), 128, 16, $n), "${a}q_norm"), $at), 0, 2, 1, 3))
                $o = [Yue2Net]::Lib::ggml_soft_max_ext($c, [Yue2Net]::Lib::ggml_mul_mat($c, $k, [Yue2Net]::Lib::ggml_reshape_3d($c, $q0, 128, 2 * $n, 8)), $mask, [Yue2Net]::Even, 0)
                $o = [Yue2Net]::Lib::ggml_reshape_3d($c, [Yue2Net]::Lib::ggml_mul_mat($c, [Yue2Net]::Lib::ggml_cont($c, [Yue2Net]::Lib::ggml_permute($c, $v, 1, 0, 2, 3)), $o), 128, $n, 16)
                $o = [Yue2Net]::Lib::ggml_reshape_2d($c, [Yue2Net]::Lib::ggml_cont($c, [Yue2Net]::Lib::ggml_permute($c, $o, 0, 2, 1, 3)), $d, $n)
                $x = [Yue2Net]::Lib::ggml_add($c, $state, $this.Mul($c, "${a}o_proj", $o))
                [Yue2Net]::Lib::ggml_build_forward_expand($g, [Yue2Net]::Lib::ggml_cpy($c, $this.Mlp($c, $x, $p, 'post_attention_layernorm'), $state))
            }
            $this.Compute($c, $g); [Yue2Net]::Lib::ggml_free($c)
        }
        [Yue2Net]::Lib::ggml_free($hold)
    }
    [hashtable] Cache([IntPtr]$c, [int]$room, [int]$from, [int]$count, [int]$shift) {
        $k = [IntPtr[]]::new(28); $v = [IntPtr[]]::new(28)
        for ($l = 0; $l -lt 28; $l++) { $k[$l] = [Yue2Net]::Lib::ggml_new_tensor_4d($c, 0, 128, $room, 8, 1); $v[$l] = [Yue2Net]::Lib::ggml_new_tensor_4d($c, 0, 128, $room, 8, 1) }
        return @{ K = $k; V = $v; Room = $room; From = $from; Count = $count; Shift = $shift }
    }
    static [long] CacheBytes([int]$room) { return 28L * 2 * 8 * 128 * 4 * $room + 1MB }

    # One token through every layer, at place $t. The first $near codes of the band can be heard, weighted by $bias. Returns the odds of every code.
    [IntPtr] Token([IntPtr]$c, [IntPtr]$g, [hashtable]$own, [hashtable]$band, [int]$near, [IntPtr]$bias, [int]$t, [int]$id) {
        $x = [Yue2Net]::Lib::ggml_get_rows($c, $this.T('model.embed_tokens.weight'), $this.Ints($c, @($id))); $at = $this.Ints($c, @($t)); $none = [IntPtr]::Zero
        $r2 = 512L * $own.Room; $r3 = $r2 * 8; $here = 512L * $t; $seen = $t + 1; $tot = 4L * ($seen + $near); $s2 = 0L; $s3 = 0L; if ($near) { $s2 = 512L * $band.Room; $s3 = $s2 * 8 }
        for ($l = 0; $l -lt [Yue2Writer]::Layers; $l++) {
            $p = "model.layers.$l."; $a = "${p}self_attn."; $ck = $own.K[$l]; $cv = $own.V[$l]; $h = $this.Norm($c, $x, "${p}input_layernorm")
            $k = $this.Turn($c, $this.Norm($c, [Yue2Net]::Lib::ggml_reshape_4d($c, $this.Mul($c, "${a}k_proj", $h), 128, 8, 1, 1), "${a}k_norm"), $at)
            [Yue2Net]::Lib::ggml_build_forward_expand($g, [Yue2Net]::Lib::ggml_cpy($c, [Yue2Net]::Lib::ggml_reshape_4d($c, $k, 128, 1, 8, 1), [Yue2Net]::Lib::ggml_view_4d($c, $ck, 128, 1, 8, 1, 512, $r2, $r3, $here)))
            [Yue2Net]::Lib::ggml_build_forward_expand($g, [Yue2Net]::Lib::ggml_cpy($c, [Yue2Net]::Lib::ggml_reshape_4d($c, $this.Mul($c, "${a}v_proj", $h), 128, 1, 8, 1), [Yue2Net]::Lib::ggml_view_4d($c, $cv, 128, 1, 8, 1, 512, $r2, $r3, $here)))
            $q = [Yue2Net]::Lib::ggml_reshape_4d($c, $this.Turn($c, $this.Norm($c, [Yue2Net]::Lib::ggml_reshape_4d($c, $this.Mul($c, "${a}q_proj", $h), 128, 16, 1, 1), "${a}q_norm"), $at), 128, 2, 8, 1)
            $score = [Yue2Net]::Lib::ggml_mul_mat($c, [Yue2Net]::Lib::ggml_view_4d($c, $ck, 128, $seen, 8, 1, 512, $r2, $r3, 0), $q)
            if ($near) { $score = [Yue2Net]::Lib::ggml_concat($c, $score, [Yue2Net]::Lib::ggml_add($c, [Yue2Net]::Lib::ggml_mul_mat($c, [Yue2Net]::Lib::ggml_view_4d($c, $band.K[$l], 128, $near, 8, 1, 512, $s2, $s3, 0), $q), $bias), 0) }
            $share = [Yue2Net]::Lib::ggml_soft_max_ext($c, $score, $none, [Yue2Net]::Even, 0)
            $mine = $share; if ($near) { $mine = [Yue2Net]::Lib::ggml_cont($c, [Yue2Net]::Lib::ggml_view_4d($c, $share, $seen, 2, 8, 1, $tot, 2 * $tot, 16 * $tot, 0)) }
            $o = [Yue2Net]::Lib::ggml_mul_mat($c, [Yue2Net]::Lib::ggml_cont($c, [Yue2Net]::Lib::ggml_permute($c, [Yue2Net]::Lib::ggml_view_4d($c, $cv, 128, $seen, 8, 1, 512, $r2, $r3, 0), 1, 0, 2, 3)), $mine)
            if ($near) {
                $theirs = [Yue2Net]::Lib::ggml_cont($c, [Yue2Net]::Lib::ggml_view_4d($c, $share, $near, 2, 8, 1, $tot, 2 * $tot, 16 * $tot, 4L * $seen))
                $o = [Yue2Net]::Lib::ggml_add($c, $o, [Yue2Net]::Lib::ggml_mul_mat($c, [Yue2Net]::Lib::ggml_cont($c, [Yue2Net]::Lib::ggml_permute($c, [Yue2Net]::Lib::ggml_view_4d($c, $band.V[$l], 128, $near, 8, 1, 512, $s2, $s3, 0), 1, 0, 2, 3)), $theirs))
            }
            $x = $this.Mlp($c, [Yue2Net]::Lib::ggml_add($c, $x, $this.Mul($c, "${a}o_proj", [Yue2Net]::Lib::ggml_reshape_2d($c, $o, 2048, 1))), $p, 'post_attention_layernorm')
        }
        $w = $this.T('lm_head.weight'); $row = [Yue2Net]::Lib::ggml_nbytes($w) / [Yue2Net]::Lib::ggml_nrows($w)
        return [Yue2Net]::Lib::ggml_mul_mat($c, [Yue2Net]::Lib::ggml_view_2d($c, $w, 2048, $this.Rows, $row, $row * $this.FirstRow), $this.Norm($c, $x, 'model.norm'))
    }

    # Several songs one token further with one read of the weights: the same sums as Token, one row for each song. No band.
    [IntPtr] Tokens([IntPtr]$c, [IntPtr]$g, [object[]]$own, [int[]]$t, [int[]]$ids) {
        $m = $ids.Length; $x = [Yue2Net]::Lib::ggml_get_rows($c, $this.T('model.embed_tokens.weight'), $this.Ints($c, $ids)); $at = $this.Ints($c, $t)
        for ($l = 0; $l -lt [Yue2Writer]::Layers; $l++) {
            $p = "model.layers.$l."; $a = "${p}self_attn."; $h = $this.Norm($c, $x, "${p}input_layernorm"); $all = [IntPtr]::Zero
            $k = $this.Turn($c, $this.Norm($c, [Yue2Net]::Lib::ggml_reshape_4d($c, $this.Mul($c, "${a}k_proj", $h), 128, 8, $m, 1), "${a}k_norm"), $at); $v = $this.Mul($c, "${a}v_proj", $h)
            $q = $this.Turn($c, $this.Norm($c, [Yue2Net]::Lib::ggml_reshape_4d($c, $this.Mul($c, "${a}q_proj", $h), 128, 16, $m, 1), "${a}q_norm"), $at)
            for ($i = 0; $i -lt $m; $i++) {
                $ck = $own[$i].K[$l]; $cv = $own[$i].V[$l]; $r2 = 512L * $own[$i].Room; $r3 = $r2 * 8; $here = 512L * $t[$i]; $seen = $t[$i] + 1
                foreach ($pair in @(@($k, $ck), @($v, $cv))) { [Yue2Net]::Lib::ggml_build_forward_expand($g, [Yue2Net]::Lib::ggml_cpy($c, [Yue2Net]::Lib::ggml_view_4d($c, $pair[0], 128, 1, 8, 1, 512, 512, 4096, 4096L * $i), [Yue2Net]::Lib::ggml_view_4d($c, $pair[1], 128, 1, 8, 1, 512, $r2, $r3, $here))) }
                $score = [Yue2Net]::Lib::ggml_mul_mat($c, [Yue2Net]::Lib::ggml_view_4d($c, $ck, 128, $seen, 8, 1, 512, $r2, $r3, 0), [Yue2Net]::Lib::ggml_view_4d($c, $q, 128, 2, 8, 1, 512, 1024, 8192, 8192L * $i))
                $share = [Yue2Net]::Lib::ggml_soft_max_ext($c, $score, [IntPtr]::Zero, [Yue2Net]::Even, 0)
                $o = [Yue2Net]::Lib::ggml_reshape_2d($c, [Yue2Net]::Lib::ggml_mul_mat($c, [Yue2Net]::Lib::ggml_cont($c, [Yue2Net]::Lib::ggml_permute($c, [Yue2Net]::Lib::ggml_view_4d($c, $cv, 128, $seen, 8, 1, 512, $r2, $r3, 0), 1, 0, 2, 3)), $share), 2048, 1)
                $all = $i ? [Yue2Net]::Lib::ggml_concat($c, $all, $o, 1) : $o
            }
            $x = $this.Mlp($c, [Yue2Net]::Lib::ggml_add($c, $x, $this.Mul($c, "${a}o_proj", $all)), $p, 'post_attention_layernorm')
        }
        $w = $this.T('lm_head.weight'); $row = [Yue2Net]::Lib::ggml_nbytes($w) / [Yue2Net]::Lib::ggml_nrows($w)
        return [Yue2Net]::Lib::ggml_mul_mat($c, [Yue2Net]::Lib::ggml_view_2d($c, $w, 2048, $this.Rows, $row, $row * $this.FirstRow), $this.Norm($c, $x, 'model.norm'))
    }

    # Sampling: codes from the last $Lately codes (2 seconds) cost more, then the best $TopCount, then $TopShare of the odds. $cost is minus the score; place 0 is the end mark, never drawn.
    static [int]$Lately = 50; static [double]$Dearer = 1.2; static [int]$TopCount = 100; static [double]$TopShare = 0.95; static [double]$Warmth = 1
    static [int] Draw([float[]]$cost, [int[]]$codes, [int]$step, [Random]$luck) {
        $cost[0] = [float]::PositiveInfinity; $times = [Collections.Generic.Dictionary[int, int]]::new(); $k = 0
        for ($i = [Math]::Max(0, $step - [Yue2Writer]::Lately); $i -lt $step; $i++) { $k = 0; $null = $times.TryGetValue($codes[$i] + 1, [ref]$k); $times[$codes[$i] + 1] = $k + 1 }
        foreach ($e in $times.GetEnumerator()) { $f = [float][Math]::Pow([Yue2Writer]::Dearer, $e.Value); $s = $cost[$e.Key]; $cost[$e.Key] = $s -gt 0 ? [float]($s * $f) : [float]($s / $f) }
        [int[]]$id = [Linq.Enumerable]::ToArray([Linq.Enumerable]::Range(0, $cost.Length)); [Array]::Sort($cost, $id)
        $most = [Yue2Writer]::TopCount; $p = [double[]]::new($most); $sum = 0.0
        for ($i = 0; $i -lt $most; $i++) { $p[$i] = [Math]::Exp([float]($cost[0] - $cost[$i]) / [Yue2Writer]::Warmth); $sum += $p[$i] }
        $kept = $most; $run = 0.0; $left = 0.0
        for ($i = 0; $i -lt $most; $i++) { $p[$i] /= $sum; if ($kept -eq $most) { if ($i -ge 1 -and $run -gt [Yue2Writer]::TopShare) { $kept = $i } else { $run += $p[$i]; $left += $p[$i] } } }
        $u = $luck.NextDouble(); $run = 0.0; $i = 0
        for ($i = 0; $i -lt $kept - 1; $i++) { $run += $p[$i] / $left; if ($u -lt $run) { break } }
        return $id[$i] - 1
    }

    # Sings $n codes after $past. Guidance pushes from the prompt without lyrics ($bare) and away from $avoid. $band is heard $ahead codes early at strength $feed.
    # $bar is asked at every bar line whether to stop. Pull says how much the lyrics mattered to each code, Voice how much the avoided words did.
    [int[]] SingP([int[]]$prompt, [int[]]$bare, [int[]]$past, [int]$n, [float]$push, [int]$seed, [int[]]$bandPrompt, [int[]]$band, [float]$feed, [int]$ahead, [object]$bar, [int]$barLength, [int[]]$avoid, [float]$avoidPush) {
        $sung = $past.Length; $heads = [Collections.Generic.List[int[]]]::new(); $heads.Add($prompt); $heads.Add($bare); $has = $null -ne $avoid -and $avoid.Length -gt 0; if ($has) { $heads.Add($avoid) }
        $hears = $band.Length -gt 0 -and $feed -gt 0; $size = [Yue2Writer]::Choices; $bytes = 0L; $tokens = @()
        foreach ($h in $heads) { $ids = [int[]]::new($h.Length + $sung); $h.CopyTo($ids, 0); for ($i = 0; $i -lt $sung; $i++) { $ids[$h.Length + $i] = $past[$i] + 151853 }; $tokens += , $ids; $bytes += [Yue2Writer]::CacheBytes($ids.Length + $n); if ($hears) { $bytes += [Yue2Writer]::CacheBytes($band.Length) } }
        $room = $this.Keep($bytes); $own = @(); $theirs = @()
        foreach ($ids in $tokens) { $cache = $this.Cache($room, $ids.Length + $n, 0, $ids.Length - 1, 0); $this.Listen($ids[0..($ids.Length - 2)], @($cache)); $own += $cache }
        if ($hears) { foreach ($h in $heads) { $theirs += $this.Cache($room, $band.Length, $bandPrompt.Length, $band.Length, $h.Length - $bandPrompt.Length) }; $this.Listen([int[]]($bandPrompt + @($band | ForEach-Object { $_ + 151853 })), $theirs) }
        $codes = [int[]]::new($sung + $n); $past.CopyTo($codes, 0); $luck = [Random]::new($seed); $this.Pull = [double[]]::new($n); $this.Voice = [double[]]::new($n); $spot = [float[]]::new(1); $cost = [float[]]::new($size); $stop = $sung + $n
        for ($s = $sung; $s -lt $sung + $n; $s++) {
            if ($null -ne $bar -and $s -gt $sung -and $s % $barLength -eq 0 -and $bar.Invoke($s)) { $stop = $s; break }
            $c = $this.Begin(); $g = [Yue2Net]::Lib::ggml_new_graph_custom($c, 16384, 0); $odds = @(); $near = $hears ? [Math]::Min($band.Length, $s + $ahead) : 0; $bias = [IntPtr]::Zero
            if ($near) { $bias = $this.In($c, [float[]]@([float]([MathF]::Log($feed) * [MathF]::Sqrt(128))), 1) }
            for ($b = 0; $b -lt $heads.Count; $b++) { $t = $heads[$b].Length + $s - 1; $id = $s -eq $sung ? $tokens[$b][-1] : $codes[$s - 1] + 151853; $odds += $this.Token($c, $g, $own[$b], ($hears ? $theirs[$b] : $null), $near, $bias, $t, $id) }
            $lean = [Yue2Net]::Lib::ggml_scale($c, [Yue2Net]::Lib::ggml_sub($c, $odds[0], $odds[1]), $push)
            if ($has) { $lean = [Yue2Net]::Lib::ggml_add($c, $lean, [Yue2Net]::Lib::ggml_scale($c, [Yue2Net]::Lib::ggml_sub($c, $odds[0], $odds[2]), $avoidPush)) }
            $pick = [Yue2Net]::Lib::ggml_neg($c, [Yue2Net]::Lib::ggml_add($c, $odds[0], $lean)); [Yue2Net]::Lib::ggml_build_forward_expand($g, $pick)
            $chance = foreach ($o in $odds) { $q = [Yue2Net]::Lib::ggml_soft_max($c, [Yue2Net]::Lib::ggml_view_1d($c, $o, $size - 1, 4)); [Yue2Net]::Lib::ggml_build_forward_expand($g, $q); [Yue2Net]::Lib::ggml_get_data($q).ToInt64() }
            $this.Compute($c, $g); [Runtime.InteropServices.Marshal]::Copy([Yue2Net]::Lib::ggml_get_data($pick), $cost, 0, $size)
            $code = [Yue2Writer]::Draw($cost, $codes, $s, $luck); $codes[$s] = $code
            $logOdds = foreach ($q in $chance) { [Runtime.InteropServices.Marshal]::Copy([IntPtr]($q + 4L * $code), $spot, 0, 1); [Math]::Log($spot[0]) }
            $this.Pull[$s - $sung] = $logOdds[0] - $logOdds[1]; if ($has) { $this.Voice[$s - $sung] = $logOdds[2] - $logOdds[0] }
            [Yue2Net]::Lib::ggml_free($c)
        }
        [Yue2Net]::Lib::ggml_free($room); $new = [int[]]::new($stop - $sung); [Array]::Copy($codes, $sung, $new, 0, $new.Length); return $new
    }

    # Sings one song for each seed, all of them together, so that the weights are read once a code. Alone, each would give the same codes with SingP.
    [int[][]] SingTakes([int[]]$prompt, [int[]]$bare, [int]$n, [float]$push, [int[]]$seeds) {
        $takes = $seeds.Length; $heads = @(, $prompt); if ($push) { $heads += , $bare }; $bytes = 0L; foreach ($h in $heads) { $bytes += $takes * [Yue2Writer]::CacheBytes($h.Length + $n) }
        $room = $this.Keep($bytes); $own = @(); $first = @()
        foreach ($h in $heads) { $mine = @(for ($i = 0; $i -lt $takes; $i++) { $this.Cache($room, $h.Length + $n, 0, $h.Length - 1, 0) }); $this.Listen($h[0..($h.Length - 2)], $mine); $own += $mine; $first += @($h.Length) * $takes }
        $codes = [int[][]]::new($takes); $luck = @(for ($i = 0; $i -lt $takes; $i++) { $codes[$i] = [int[]]::new($n); [Random]::new($seeds[$i]) }); $size = [Yue2Writer]::Choices; $cost = [float[]]::new($size); $m = $own.Count
        for ($s = 0; $s -lt $n; $s++) {
            [int[]]$t = for ($i = 0; $i -lt $m; $i++) { $first[$i] + $s - 1 }; [int[]]$ids = for ($i = 0; $i -lt $m; $i++) { $s ? $codes[$i % $takes][$s - 1] + 151853 : $heads[[Math]::Floor($i / $takes)][-1] }
            $c = $this.Begin(); $g = [Yue2Net]::Lib::ggml_new_graph_custom($c, 32768, 0); $odds = $this.Tokens($c, $g, $own, $t, $ids); $with = [Yue2Net]::Lib::ggml_view_2d($c, $odds, $size, $takes, 4L * $size, 0)
            if ($push) { $with = [Yue2Net]::Lib::ggml_add($c, $with, [Yue2Net]::Lib::ggml_scale($c, [Yue2Net]::Lib::ggml_sub($c, $with, [Yue2Net]::Lib::ggml_view_2d($c, $odds, $size, $takes, 4L * $size, 4L * $size * $takes)), $push)) }
            $pick = [Yue2Net]::Lib::ggml_neg($c, $with); [Yue2Net]::Lib::ggml_build_forward_expand($g, $pick); $this.Compute($c, $g); $data = [Yue2Net]::Lib::ggml_get_data($pick).ToInt64()
            for ($i = 0; $i -lt $takes; $i++) { [Runtime.InteropServices.Marshal]::Copy([IntPtr]($data + 4L * $size * $i), $cost, 0, $size); $codes[$i][$s] = [Yue2Writer]::Draw($cost, $codes[$i], $s, $luck[$i]) }
            [Yue2Net]::Lib::ggml_free($c); if ($this.Tell) { $null = $this.Tell.Invoke('singing', $s + 1, $n) }
        }
        [Yue2Net]::Lib::ggml_free($room); return $codes
    }

    # Lets YuE2 write its own score. $prompt ends with the score mark 151847; the score ends with 151848. Best 30, then 90% of the odds, at temperature 0.7.
    [int[]] Compose([int[]]$prompt, [int]$most, [int]$seed) {
        $room = $this.Keep([Yue2Writer]::CacheBytes($prompt.Length + $most)); $own = $this.Cache($room, $prompt.Length + $most, 0, $prompt.Length - 1, 0); $this.Listen($prompt[0..($prompt.Length - 2)], @($own))
        $this.FirstRow = 0; $this.Rows = 151849; $cost = [float[]]::new($this.Rows); $luck = [Random]::new($seed); $score = [Collections.Generic.List[int]]::new(); $last = $prompt[-1]
        while ($score.Count -lt $most) {
            $c = $this.Begin(); $g = [Yue2Net]::Lib::ggml_new_graph_custom($c, 16384, 0)
            $pick = [Yue2Net]::Lib::ggml_neg($c, $this.Token($c, $g, $own, $null, 0, [IntPtr]::Zero, $prompt.Length - 1 + $score.Count, $last)); [Yue2Net]::Lib::ggml_build_forward_expand($g, $pick)
            $this.Compute($c, $g); [Runtime.InteropServices.Marshal]::Copy([Yue2Net]::Lib::ggml_get_data($pick), $cost, 0, $cost.Length); [Yue2Net]::Lib::ggml_free($c)
            for ($i = 151643; $i -lt 151848; $i++) { $cost[$i] = [float]::PositiveInfinity }
            [int[]]$id = [Linq.Enumerable]::ToArray([Linq.Enumerable]::Range(0, $cost.Length)); [Array]::Sort($cost, $id)
            $p = [double[]]::new(30); $sum = 0.0; for ($i = 0; $i -lt 30; $i++) { $p[$i] = [Math]::Exp(($cost[0] - $cost[$i]) / 0.7); $sum += $p[$i] }
            $kept = 0; $left = 0.0; while ($kept -lt 30 -and ($kept -eq 0 -or $left / $sum -le 0.9)) { $left += $p[$kept]; $kept++ }
            $u = $luck.NextDouble() * $left; $run = 0.0; $i = 0; for (; $i -lt $kept - 1; $i++) { $run += $p[$i]; if ($u -lt $run) { break } }
            $last = $id[$i]; if ($last -eq 151848) { break }; $score.Add($last); if ($this.Tell) { $null = $this.Tell.Invoke('writing the tune', $score.Count, $most) }
        }
        [Yue2Net]::Lib::ggml_free($room); $this.FirstRow = [Yue2Writer]::End; $this.Rows = [Yue2Writer]::Choices; return $score.ToArray()
    }

    static [float[]] Noise([int]$n, [int]$seed) { $r = [Random]::new($seed); $o = [float[]]::new($n); for ($i = 0; $i -lt $n; $i++) { $o[$i] = [float]([Math]::Sqrt(-2 * [Math]::Log(1 - $r.NextDouble())) * [Math]::Cos(2 * [Math]::PI * $r.NextDouble())) }; return $o }
    [IntPtr] Line([IntPtr]$c, [IntPtr]$x, [string]$name) { return [Yue2Net]::Lib::ggml_add($c, $this.Mul($c, $name, $x), $this.F32($c, "$name.bias")) }

    # The sound half: midpoint steps from noise to latents, listening to everything the writer read and wrote.
    [float[]] Paint([int[]]$ids, [float[]]$noise, [int]$steps) { return $this.Paint($ids, $noise, $steps, $null, 1) }
    # The same, started from a real song's latents. Strength 1 is all noise, the ordinary take; near 0 stays the song. $steps counts a whole take, so a strength of 0.5 takes half of them.
    [float[]] Paint([int[]]$ids, [float[]]$noise, [int]$steps, [float[]]$song, [double]$strength) {
        if ($strength -le 0 -or $strength -gt 1) { throw 'Strength goes from just above 0 to 1' }
        if ($strength -lt 1 -and ($null -eq $song -or $song.Length -ne $noise.Length)) { throw "The song has to be as long as the noise, $($noise.Length / 64) frames" }
        $steps = [Math]::Max(1, [int][Math]::Round($steps * $strength))
        $heard = $ids.Length; $n = $noise.Length / 64 + 2; $room = $this.Keep([Yue2Writer]::CacheBytes($heard) + 8192L * $n); $cache = $this.Cache($room, $heard, 0, $heard, 0); $this.Listen($ids, @($cache))
        $places = [float[]]::new($n * 2048)
        for ($j = 0; $j -lt 1024; $j++) { $w = [Math]::Exp(2 * $j * (-[Math]::Log(10000) / 2048)); for ($i = 0; $i -lt $n; $i++) { $at = $i * 2048 + 2 * $j; $places[$at] = [float][Math]::Sin($i * $w); $places[$at + 1] = [float][Math]::Cos($i * $w) } }
        $place = $this.In($room, $places, 2048); $s = [float[]]$noise.Clone(); $dt = $strength / $steps; $mid = [float[]]::new($s.Length)
        if ($strength -lt 1) { for ($i = 0; $i -lt $s.Length; $i++) { $s[$i] = [float]((1 - $strength) * $song[$i] + $strength * $noise[$i]) } }
        for ($k = 0; $k -lt $steps; $k++) {
            $t = $strength - $k * $dt; $v = $this.Flow($cache, $place, $s, $t); for ($i = 0; $i -lt $s.Length; $i++) { $mid[$i] = [float]($s[$i] - $v[$i] * $dt / 2) }
            $v = $this.Flow($cache, $place, $mid, $t - $dt / 2); for ($i = 0; $i -lt $s.Length; $i++) { $s[$i] = [float]($s[$i] - $v[$i] * $dt) }
            if ($this.Tell) { $null = $this.Tell.Invoke('making the sound', $k + 1, $steps) } else { Write-Host "step $($k + 1) of $steps" }
        }
        [Yue2Net]::Lib::ggml_free($room); return $s
    }
    [float[]] Flow([hashtable]$cache, [IntPtr]$place, [float[]]$x, [double]$t) {
        $n = $x.Length / 64 + 2; $heard = $cache.Room; $in = [float[]]::new($n * 64); $x.CopyTo($in, 64); $clock = [float[]]::new(256)
        for ($i = 0; $i -lt 128; $i++) { $f = $t * [Math]::Exp(-[Math]::Log(10000) * $i / 128); $clock[$i] = [float][Math]::Cos($f); $clock[128 + $i] = [float][Math]::Sin($f) }
        $c = $this.Begin(); $when = $this.Line($c, [Yue2Net]::Lib::ggml_silu($c, $this.Line($c, $this.In($c, $clock, 256), 'time_embedder.mlp.0')), 'time_embedder.mlp.2')
        $y = $this.End($c, [Yue2Net]::Lib::ggml_add($c, [Yue2Net]::Lib::ggml_add($c, $this.Line($c, $this.In($c, $in, 64), 'vae2llm'), $when), $place))
        for ($l = 0; $l -lt [Yue2Writer]::Layers; $l++) {
            $p = "model.layers.$l.nar_"; $a = "${p}self_attn."; $c = $this.Begin(); $state = $this.In($c, $y, 2048); $h = $this.Norm($c, $state, "${p}input_layernorm"); $at = $this.Ints($c, [int[]]($heard..($heard + $n - 1)))
            $part = foreach ($w in 'k', 'v', 'q') {
                $z = [Yue2Net]::Lib::ggml_reshape_3d($c, $this.Mul($c, "$a${w}_proj", $h), 128, ($w -eq 'q' ? 16 : 8), $n); if ($w -ne 'v') { $z = $this.Turn($c, $this.Norm($c, $z, "$a${w}_norm"), $at) }
                [Yue2Net]::Lib::ggml_cont($c, [Yue2Net]::Lib::ggml_permute($c, $z, 0, 2, 1, 3))
            }
            $k = [Yue2Net]::Lib::ggml_concat($c, $cache.K[$l], $part[0], 1); $v = [Yue2Net]::Lib::ggml_concat($c, $cache.V[$l], $part[1], 1)
            $o = [Yue2Net]::Lib::ggml_soft_max_ext($c, [Yue2Net]::Lib::ggml_mul_mat($c, $k, [Yue2Net]::Lib::ggml_reshape_3d($c, $part[2], 128, 2 * $n, 8)), [IntPtr]::Zero, [Yue2Net]::Even, 0)
            $o = [Yue2Net]::Lib::ggml_reshape_3d($c, [Yue2Net]::Lib::ggml_mul_mat($c, [Yue2Net]::Lib::ggml_cont($c, [Yue2Net]::Lib::ggml_permute($c, $v, 1, 0, 2, 3)), $o), 128, $n, 16)
            $o = [Yue2Net]::Lib::ggml_reshape_2d($c, [Yue2Net]::Lib::ggml_cont($c, [Yue2Net]::Lib::ggml_permute($c, $o, 0, 2, 1, 3)), 2048, $n)
            $y = $this.End($c, $this.Mlp($c, [Yue2Net]::Lib::ggml_add($c, $state, $this.Mul($c, "${a}o_proj", $o)), $p, 'pre_mlp_layernorm'))
        }
        $c = $this.Begin(); $out = $this.End($c, $this.Line($c, $this.Norm($c, $this.In($c, $y, 2048), 'model.norm'), 'llm2vae'))
        $r = [float[]]::new($x.Length); [Array]::Copy($out, 64, $r, 0, $r.Length); return $r
    }
}

class Yue2Sound : Yue2Net {
    Yue2Sound([string]$file) : base($file, 'vae_weights/') { }
    [IntPtr] Bias([IntPtr]$c, [string]$p) { return [Yue2Net]::Lib::ggml_reshape_2d($c, $this.F32($c, "$p.bias"), 1, [Yue2Net]::Lib::ggml_nelements($this.T("$p.bias"))) }
    [IntPtr] Conv([IntPtr]$c, [IntPtr]$x, [string]$p, [int]$pad, [int]$gap) { return $this.Conv($c, $x, $p, $pad, $gap, 1) }
    [IntPtr] Conv([IntPtr]$c, [IntPtr]$x, [string]$p, [int]$pad, [int]$gap, [int]$stride) {
        $r = [Yue2Net]::Lib::ggml_conv_1d($c, $this.T("$p.weight"), $x, $stride, $pad, $gap); $ch = [Yue2Net]::Lib::ggml_nrows($r); $r = [Yue2Net]::Lib::ggml_reshape_2d($c, $r, [Yue2Net]::Lib::ggml_nelements($r) / $ch, $ch)
        return $this.Has("$p.bias") ? [Yue2Net]::Lib::ggml_add($c, $r, $this.Bias($c, $p)) : $r
    }
    [IntPtr] Snake([IntPtr]$c, [IntPtr]$x, [string]$p) {
        $ch = [Yue2Net]::Lib::ggml_nelements($this.T("$p.alpha")); $a = [Yue2Net]::Lib::ggml_exp($c, [Yue2Net]::Lib::ggml_reshape_2d($c, $this.F32($c, "$p.alpha"), 1, $ch)); $b = [Yue2Net]::Lib::ggml_exp($c, [Yue2Net]::Lib::ggml_reshape_2d($c, $this.F32($c, "$p.beta"), 1, $ch))
        return [Yue2Net]::Lib::ggml_add($c, $x, [Yue2Net]::Lib::ggml_div($c, [Yue2Net]::Lib::ggml_sqr($c, [Yue2Net]::Lib::ggml_sin($c, [Yue2Net]::Lib::ggml_mul($c, $x, $a))), $b))
    }
    # 48 kHz stereo to latents, 1920 samples a frame, 64 frames at a time with 16 beside. Keeps the 64 means and drops the 64 spreads.
    [float[]] Encode([float[]]$pcm) {
        $frames = [int][Math]::Floor($pcm.Length / 3840); $z = [float[]]::new($frames * 64); $rates = 2, 2, 4, 4, 5, 6; $e = 'encoder.layers.'
        for ($a = 0; $a -lt $frames; $a += 64) {
            $lo = [Math]::Max(0, $a - 16); $n = [Math]::Min($frames, $a + 80) - $lo; $piece = [float[]]::new($n * 3840); [Array]::Copy($pcm, $lo * 3840, $piece, 0, $piece.Length); $c = $this.Begin()
            $x = $this.Conv($c, [Yue2Net]::Lib::ggml_cont($c, [Yue2Net]::Lib::ggml_transpose($c, $this.In($c, $piece, 2))), "${e}0", 3, 1)
            for ($b = 0; $b -lt 6; $b++) {
                $p = "$e$($b + 1).layers."; $rate = $rates[$b]; $gap = 1
                foreach ($u in 0, 1, 2) { $q = "$p$u.layers."; $x = [Yue2Net]::Lib::ggml_add($c, $x, $this.Conv($c, $this.Snake($c, $this.Conv($c, $this.Snake($c, $x, "${q}0"), "${q}1", 3 * $gap, $gap), "${q}2"), "${q}3", 0, 1)); $gap *= 3 }
                $x = $this.Conv($c, $this.Snake($c, $x, "${p}3"), "${p}4", [int][Math]::Floor(($rate + 1) / 2), 1, $rate)
            }
            $o = $this.End($c, [Yue2Net]::Lib::ggml_cont($c, [Yue2Net]::Lib::ggml_transpose($c, $this.Conv($c, $this.Snake($c, $x, "${e}7"), "${e}8", 1, 1))))
            if ($o.Length -ne $n * 128) { throw "Expected $n frames of 128, got $($o.Length) numbers" }
            for ($f = $a; $f -lt [Math]::Min($a + 64, $frames); $f++) { [Array]::Copy($o, ($f - $lo) * 128, $z, $f * 64, 64) }
        }
        return $z
    }
    # Latents, 64 numbers for each of 25 frames a second, to 48 kHz stereo, 32 frames at a time with 16 beside.
    [float[]] Decode([float[]]$z) {
        $frames = $z.Length / 64; $pcm = [float[]]::new($frames * 3840); $rates = 6, 5, 4, 4, 2, 2; $d = 'decoder.layers.'
        for ($a = 0; $a -lt $frames; $a += 32) {
            $lo = [Math]::Max(0, $a - 16); $n = [Math]::Min($frames, $a + 48) - $lo; $piece = [float[]]::new($n * 64); [Array]::Copy($z, $lo * 64, $piece, 0, $piece.Length); $c = $this.Begin()
            $x = $this.Conv($c, [Yue2Net]::Lib::ggml_cont($c, [Yue2Net]::Lib::ggml_transpose($c, $this.In($c, $piece, 64))), "${d}0", 3, 1)
            for ($b = 0; $b -lt 6; $b++) {
                $p = "$d$($b + 1).layers."; $rate = $rates[$b]; $pad = [Math]::Floor(($rate + 1) / 2)
                $r = [Yue2Net]::Lib::ggml_conv_transpose_1d($c, $this.T("${p}1.weight"), $this.Snake($c, $x, "${p}0"), $rate, 0, 1); $ch = [Yue2Net]::Lib::ggml_nrows($r); $len = [Yue2Net]::Lib::ggml_nelements($r) / $ch
                $x = [Yue2Net]::Lib::ggml_add($c, [Yue2Net]::Lib::ggml_cont($c, [Yue2Net]::Lib::ggml_view_2d($c, [Yue2Net]::Lib::ggml_reshape_2d($c, $r, $len, $ch), $len - 2 * $pad, $ch, $len * 4, $pad * 4)), $this.Bias($c, "${p}1")); $gap = 1
                foreach ($u in 2, 3, 4) { $q = "$p$u.layers."; $x = [Yue2Net]::Lib::ggml_add($c, $x, $this.Conv($c, $this.Snake($c, $this.Conv($c, $this.Snake($c, $x, "${q}0"), "${q}1", 3 * $gap, $gap), "${q}2"), "${q}3", 0, 1)); $gap *= 3 }
            }
            $o = $this.End($c, [Yue2Net]::Lib::ggml_cont($c, [Yue2Net]::Lib::ggml_transpose($c, $this.Conv($c, $this.Snake($c, $x, "${d}7"), "${d}8", 3, 1)))); $skip = ($a - $lo) * 3840
            [Array]::Copy($o, $skip, $pcm, $a * 3840, [Math]::Min([Math]::Min(32, $frames - $a) * 3840, $o.Length - $skip))
            if ($this.Tell) { $null = $this.Tell.Invoke('finishing the sound', [Math]::Min($a + 32, $frames), $frames) }
        }
        return $pcm
    }
    # 48 kHz stereo, 32-bit float
    static [void] Save([string]$file, [float[]]$pcm) {
        $data = [byte[]]::new($pcm.Length * 4); [Buffer]::BlockCopy($pcm, 0, $data, 0, $data.Length); $out = [IO.BinaryWriter]::new([IO.File]::Create($file))
        try {
            $out.Write([Text.Encoding]::ASCII.GetBytes('RIFF')); $out.Write([int](36 + $data.Length)); $out.Write([Text.Encoding]::ASCII.GetBytes('WAVEfmt ')); $out.Write(16)
            $out.Write([int16]3); $out.Write([int16]2); $out.Write(48000); $out.Write(384000); $out.Write([int16]8); $out.Write([int16]32)
            $out.Write([Text.Encoding]::ASCII.GetBytes('data')); $out.Write([int]$data.Length); $out.Write($data)
        } finally { $out.Dispose() }
    }
}
