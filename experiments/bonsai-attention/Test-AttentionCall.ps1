#requires -Version 7.4
<#
.SYNOPSIS
Bonsai's full attention layers as one program: run whole in QEMU, held against exact arithmetic and against the committed digests. No phone.
.DESCRIPTION
-Layer says which of the 16 (3, 7, ... 63; layer 3 as given). The program is the same for all: what belongs to a layer is in what it is given. The program, the runner and the arithmetic are compiled by PSC (Use-BonsaiFixtures.ps1); the phone's library is made
of the same program, apart from what QEMU does not have: the matrix unit (a vector routine gives the same sums from the same weights and codes), the DMA (a thread of its own walks the same descriptors and copies), fast memory (plain memory, full of noise
before the run), and QuRT's threads and locks (Linux threads). QEMU says nothing about time.

Cases, each a whole run or more: half, whole: two blocks in a row, x to x1 or to x2, each on nothing but the keys and values that the program itself left, which start as noise. chain: five of them, 320 positions over three chunks. line: the half to x1 as
a line, 128 rows, three in a row. All are held against the exact layer on exact keys and values. feed: the feed-forward half alone. long: 320 positions before. phone: what the phone gets, with keys and values from the reference; its digests have to be the
ones in AttentionCall.Expected.csv, or go there with -Write. linephone: the same for the line, with 0, 256, 1,024 and 1,920 positions before. among: the layer lies behind another one, both with caches, and has to give the digests that it gives alone.
late, linelate: the copying thread pauses between marking a copy done and looking for the next. stall, linestall: the copies stop early, and every thread has to leave. linetouch: the phone's own steps around the unit, with loads and stores in place of its
words. layer: the whole layer as two lines in one call, 128 rows, two in a row; layerphone: what the phone gets of it, with 0 and 1,024 positions before, a minute each. -Deep, for the line's cases and the layer's: the unit takes two tiles a pass, 64 outputs; the same digests. -Pairs 4: four pairs of scores and reads on their way in the line; the same digests.
Limits, set before the first run: 3 % relative RMS, no number off by more than 10 % of its row's largest. A run takes 20 to 50 s.
.EXAMPLE
./experiments/bonsai-attention/Test-AttentionCall.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Case line, linephone
.EXAMPLE
./experiments/bonsai-attention/Test-AttentionCall.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Layer (0..15).ForEach({ 4 * $_ + 3 }) -Case chain
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$Psc, [string]$Qemu = 'qemu-hexagon', [ValidateSet('half', 'whole', 'feed', 'phone', 'long', 'chain', 'among', 'late', 'stall', 'line', 'linephone', 'linelate', 'linestall', 'linetouch', 'layer', 'layerphone')][string[]]$Case = @('half', 'whole'), [ValidateScript({ $_ -in 0..63 -and $_ % 4 -eq 3 })][int[]]$Layer = 3, [switch]$Write, [switch]$Deep, [switch]$Turn, [ValidateSet(2, 4)][int]$Pairs = 2, [int]$Threads = [Math]::Min(16, [Environment]::ProcessorCount))
$ErrorActionPreference = 'Stop'; $null = & "$PSScriptRoot/Use-BonsaiFixtures.ps1" -Psc $Psc; $model = (Resolve-Path -LiteralPath "$Weights/bonsai-2.5-27b-ptq1_0-from-gguf.safetensors").Path; $from = (Resolve-Path -LiteralPath $Values).Path; $csv = "$PSScriptRoot/$($Turn ? 'AttentionTurn' : 'AttentionCall').Expected.csv"; if ($Turn) { $Deep = $true }; [AttentionLine]::PairPlaces = $Pairs
$out = (New-Item -ItemType Directory -Force -Path "$PSScriptRoot/../../build/bonsai-attention/test-$PID").FullName; $made = @{ half = 2; whole = 2; chain = 5; line = 3; layer = 2 }
# one call on a fixture of its own: which part, block and positions before, and what else to hold it against
function Test-One([string]$Part, [int]$Block, [int]$Before, [switch]$Digests, [switch]$Near, [switch]$Late, [switch]$Stall, [switch]$Touch, [int[]]$Front = @()) {
    $null = [BonsaiFixture]::Attention($model, $from, $out, '', $now, $Front, $Block, $Before, $Part, 0, $false, 0, ($Before -gt 384 ? 2048 : 512), $Threads); $check = [BonsaiCheck]::new($Threads); $check.Qemu = $Qemu; $check.Deep = $Deep; $check.Turned = $Turn; $check.Late = $Late; $check.Stall = $Stall; $check.Touch = $Touch; $check.Call($out, [byte[]]@())
    if ($Near) { $file = [Safetensors]::Open($model); $check.Near($check.Exact($file), $Before); $file.Close() }; if ($Digests) { $check.Hold($csv, "$Part,$now,$Block,$Before,", [bool]$Write) }; $check.Said
}
try { foreach ($now in $Layer) { foreach ($one in $Case) { "---- layer $now, $one"; switch ($one) {
                { $_ -in 'half', 'whole', 'chain', 'line', 'layer' } { $check = [BonsaiCheck]::new($Threads); $check.Qemu = $Qemu; $check.Deep = $Deep; $check.Turned = $Turn; $check.Chain($model, $from, $out, $now, ($one -eq 'chain' ? 'whole' : $one), $made[$one]); $check.Said }
                'feed' { foreach ($b in 0, 1) { Test-One feed $b (64 * $b) -Near } }
                'long' { Test-One whole 0 320 -Near }
                'phone' { foreach ($call in $now -eq 3 ? (@('half', 0, 0), @('half', 1, 64), @('whole', 0, 0), @('whole', 1, 64), @('whole', 0, 320), @('feed', 0, 0), @('feed', 1, 64)) : (, @('whole', 1, 64))) { Test-One @call -Digests -Near } }
                'linephone' { foreach ($Before in 0, 256, 1024, 1920) { Test-One line 0 $Before -Digests -Near } }
                'layerphone' { foreach ($Before in 0, 1024) { Test-One layer 0 $Before -Digests -Near } }
                'among' { Test-One whole 1 64 -Front ($now -eq 7 ? 11 : 7) -Digests }
                'late' { Test-One whole 1 64 -Late -Near }
                'stall' { Test-One whole 1 64 -Stall }
                'linelate' { Test-One line 0 256 -Late -Near }
                'linestall' { Test-One line 0 0 -Stall }
                'linetouch' { Test-One line 0 0 -Touch }
            } } } } finally { Remove-Item -LiteralPath $out -Recurse }
'All checks passed. The multiply, the copies and the threads are stand-ins here; nothing ran on a phone.'
