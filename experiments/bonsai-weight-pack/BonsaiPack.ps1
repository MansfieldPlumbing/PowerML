# The layout of Bonsai 2.5 27B's ternary weights for the phone: every layer's tiles in the order in which its program uses them, each once, in arenas of whole layers. README.md says it in words.
# Dot-source it after ../bonsai-attention/AttentionCall.Program.ps1 (the order of an attention layer) and ../bonsai-ends/EndCall.Program.ps1 (the output table's).
class PackTile {
    [string]$Matrix                # its name behind the layer's
    [int]$First; [int]$From; [int]$Sets      # its 32 outputs from First on, and its sets of 128 inputs from From on
    [int[]]$Rest = [int[]]::new(4)           # what the layer's program wants to know besides: where codes and sums are in fast memory, N's bytes from row to row, the stage it needs
    [int] Bytes() { return 1088 * $this.Sets + 128 }
    static [PackTile] Of([object[]]$one) { $t = [PackTile]::new(); $t.Matrix = $one[0]; $t.First = $one[1]; $t.From = $one[2]; $t.Sets = $one[3]; for ($i = 4; $i -lt $one.Length; $i++) { $t.Rest[$i - 4] = $one[$i] }; return $t }
}
class PackLayer {
    [int]$Number; [string]$Kind; [long]$At; [long]$Bytes; [int]$Tables; [int]$Lines; [int]$Stream; [PackTile[]]$Tiles
}
class PackArena { [int]$Number; [long]$Bytes; [PackLayer[]]$Layers }
class BonsaiPack {
    static [int]$Outputs = 5120; static [int]$Inner = 17408; static [int]$Slice = 1024
    # A recurrent layer's small tables: room for its program's own, then the matrices that are not ternary: a and b, 96 rows of 5,120, the four taps of 10,240 channels, and the 97 words of their powers of two
    static [int]$Own = 153600; static [hashtable] Dense() { $o = [BonsaiPack]::Own; return @{ Rates = $o; Taps = $o + 983040; Powers = $o + 1064960; End = $o + 1065472 } }
    # The feed forward, the same in every layer: gate and up of a slice of 1,024 inner channels, and then down of the slice before it
    static [object[]] Feed() {
        $made = foreach ($s in 0..17) {
            if ($s -lt 17) { foreach ($name in 'mlp.gate_proj', 'mlp.up_proj') { for ($i = 0; $i -lt 1024; $i += 32) { , @($name, (1024 * $s + $i), 0, 40) } } }
            if ($s) { for ($i = 0; $i -lt 5120; $i += 32) { , @('mlp.down_proj', $i, (8 * ($s - 1)), 8) } }
        }
        return $made
    }
    # main/code's order for a recurrent layer's first half: the queries, keys and values as one matrix, the gate, and the way back to the model's width
    static [object[]] Recurrent() { $made = foreach ($one in @('linear_attn.in_proj_qkv', 10240, 40), @('linear_attn.in_proj_z', 6144, 40), @('linear_attn.out_proj', 5120, 48)) { for ($i = 0; $i -lt $one[1]; $i += 32) { , @($one[0], $i, 0, $one[2]) } }; return $made + [BonsaiPack]::Feed() }
    # Each kind's tiles, and the bytes its program keeps for small tables before them. A kind is a list and a number here, so that it can follow the program that reads it.
    static [Collections.Specialized.OrderedDictionary] Kinds() {
        return [ordered]@{
            recurrent = @{ Tables = [BonsaiPack]::Dense().End; Tiles = { [BonsaiPack]::Recurrent() } }
            attention = @{ Tables = [AttentionCall]::Tiles; Tiles = { [AttentionCall]::Order($false) } }
            head      = @{ Tables = [EndCall]::Small().End; NoLines = $true; Tiles = { for ($k = 0; $k -lt [EndCall]::Tiles; $k++) { , @('lm_head', ([EndCall]::Quarter * ($k -band 3) + 32 * ($k -shr 2)), 0, 40) } } }
        }
    }
    static [string] Kind([int]$layer) { if ($layer -eq 64) { return 'head' }; if ($layer % 4 -eq 3) { return 'attention' }; return 'recurrent' }
    # Attention's matrices keep a power of two for each output; the others have one for the whole matrix, so that their sums need no shift of their own
    static [bool] One([string]$matrix) { return $matrix -like 'mlp.*' -or $matrix -eq 'lm_head' }
    # A layer's record: small tables, a line of 32 bytes for each tile unless the program works out where they are (Lines is 0 then), and from a multiple of 4,096 on the tiles, each a multiple of 128
    static [PackLayer] Plan([int]$number, [hashtable]$kind, [string]$name, [PackTile[]]$tiles) {
        $l = [PackLayer]::new(); $l.Number = $number; $l.Kind = $name; $l.Tiles = $tiles; $l.Tables = $kind.Tables; $l.Lines = $kind.NoLines ? 0 : $kind.Tables; $l.Stream = ($kind.Tables + ($kind.NoLines ? 0 : 32 * $tiles.Length) + 4095) -band -4096
        $l.Bytes = $l.Stream; foreach ($t in $tiles) { $l.Bytes += $t.Bytes() }; $l.Bytes = ($l.Bytes + 4095) -band -4096; return $l
    }
    # All layers in $arenas runs of whole layers, cut so that the largest is as small as it can be. An arena begins with 4,096 bytes that say what is in it.
    static [PackArena[]] Arenas([PackLayer[]]$layers, [int]$arenas) {
        [long]$low = ($layers.Bytes | Measure-Object -Maximum).Maximum; [long]$high = ($layers.Bytes | Measure-Object -Sum).Sum
        while ($low -lt $high) { [long]$middle = ($low + $high) -shr 1; if ([BonsaiPack]::Runs($layers, $middle).Count -le $arenas) { $high = $middle } else { $low = $middle + 1 } }
        $made = foreach ($run in [BonsaiPack]::Runs($layers, $low)) { $a = [PackArena]::new(); $a.Layers = $run.ToArray(); $a.Bytes = 4096; foreach ($l in $a.Layers) { $l.At = $a.Bytes; $a.Bytes += $l.Bytes }; $a }
        for ($i = 0; $i -lt @($made).Count; $i++) { @($made)[$i].Number = $i }; return $made
    }
    static [Collections.Generic.List[Collections.Generic.List[PackLayer]]] Runs([PackLayer[]]$layers, [long]$most) {
        $all = [Collections.Generic.List[Collections.Generic.List[PackLayer]]]::new(); [long]$sum = 0
        foreach ($l in $layers) { if (!$all.Count -or $sum + $l.Bytes -gt $most) { $all.Add([Collections.Generic.List[PackLayer]]::new()); $sum = 0 }; $all[$all.Count - 1].Add($l); $sum += $l.Bytes }; return $all
    }
    static [PackArena[]] All([int]$arenas) {
        $kinds = [BonsaiPack]::Kinds(); $tiles = @{}; foreach ($name in $kinds.Keys) { $tiles[$name] = [PackTile[]]@(& $kinds[$name].Tiles | ForEach-Object { [PackTile]::Of([object[]]$_) }) }
        return [BonsaiPack]::Arenas([PackLayer[]]@(0..64 | ForEach-Object { $name = [BonsaiPack]::Kind($_); [BonsaiPack]::Plan($_, $kinds[$name], $name, $tiles[$name]) }), $arenas)
    }
    # The first 4,096 bytes: 'BNSA', which arena, of how many, how many layers, its bytes; then 32 for each layer: number, kind (0, 1, 2), where it starts, its bytes, where its lines and its tiles are, how many tiles
    static [byte[]] Head([PackArena]$a, [int]$of) {
        $b = [byte[]]::new(4096); $put = { param([int]$at, [long]$v) [BitConverter]::GetBytes([uint32]$v).CopyTo($b, $at) }; $at = 0; foreach ($v in 0x41534E42, $a.Number, $of, $a.Layers.Length, $a.Bytes) { & $put $at $v; $at += 4 }; $names = @([BonsaiPack]::Kinds().Keys)
        for ($i = 0; $i -lt $a.Layers.Length; $i++) { $l = $a.Layers[$i]; $at = 128 + 32 * $i; foreach ($v in $l.Number, $names.IndexOf($l.Kind), $l.At, $l.Bytes, $l.Lines, $l.Stream, $l.Tiles.Length, $l.Tables) { & $put $at $v; $at += 4 } }; return $b
    }
}
