# The PC's next word for the phone run's two prompts: PowerML's own whole model in 32-bit floating point (qwen/Layers.ps1, compiled by PSC).
param([Parameter(Mandatory)][string]$Repo, [Parameter(Mandatory)][string]$ModelFolder, [Parameter(Mandatory)][string]$Stage, [int]$Cores = 8)
$ErrorActionPreference = 'Stop'
. "$Repo/qwen/Qwen.ps1"  # dot-sourcing declares its own Weights and Threads
$clock = [Diagnostics.Stopwatch]::StartNew()
$qwen = Open-Qwen $ModelFolder -Threads $Cores
$net = $qwen.Model
"opened in $([int]$clock.Elapsed.TotalSeconds) s"
foreach ($which in 0, 1) {
    [int[]]$ids = [IO.File]::ReadAllText("$Stage/bonsai-tokens-$which.txt").Split([char[]]" `r`n", [StringSplitOptions]::RemoveEmptyEntries)
    $net.Fresh(); $clock.Restart()
    for ($at = 0; $at -lt $ids.Length; $at += 128) {
        $net.Read([int[]]$ids[$at..([Math]::Min($at + 128, $ids.Length) - 1)])
        "prompt $which`: $([Math]::Min($at + 128, $ids.Length)) of $($ids.Length) tokens, $([int]$clock.Elapsed.TotalSeconds) s"
    }
    $logits = [float[]]$net.Logits; $count = $net.Head.Outputs
    $keys = [float[]]::new($count); [Array]::Copy($logits, $keys, $count); $index = [int[]](0..($count - 1)); [Array]::Sort($keys, $index)
    "prompt $which likeliest " + ((1..5 | ForEach-Object { "{0}={1:0.00}" -f $index[$count - $_], $keys[$count - $_] }) -join ' ')
}
