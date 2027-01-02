#requires -Version 7.4
# Runs on the phone, inside PowerML's runner (-HostScript): Bonsai on the processor, as qwen/Qwen.ps1 runs it on a computer.
# Text in, words out, one token at a time. The layers are qwen/Layers.ps1 compiled on the PC; nothing is compiled here.
# Arguments: Prompt (base64 of UTF-8), Most (tokens), Threads, Room (positions kept), Seconds (stop writing after this long).
param([hashtable]$Phone)
$ErrorActionPreference = 'Stop'; $culture = [Globalization.CultureInfo]::InvariantCulture
$want = @{}; foreach ($pair in $Phone.Arguments.Split(';', [StringSplitOptions]::RemoveEmptyEntries)) { $two = $pair.Split(':', 2); $want[$two[0]] = $two[1] }
$progress = [IO.Path]::Combine($Phone.Directory, 'ring-stream-progress.txt'); [IO.File]::WriteAllText($progress, '')
$lines = [Collections.Generic.List[string]]::new(); $clock = [Diagnostics.Stopwatch]::StartNew()
function Say([string]$text) { $line = [string]::Format($culture, '{0,7:0.0} s  {1}', $clock.Elapsed.TotalSeconds, $text); $lines.Add($line); [IO.File]::AppendAllText($progress, "$line`n") }
function Show-Memory([string]$when) {
    if (![IO.File]::Exists('/proc/self/status')) { return }   # a computer that is not Linux
    $of = @{}; foreach ($line in [IO.File]::ReadAllLines('/proc/self/status')) { if ($line -match '^(VmRSS|VmHWM|VmSwap):\s+(\d+)') { $of[$Matches[1]] = [long]$Matches[2] / 1024 } }
    $free = [regex]::Match([IO.File]::ReadAllText('/proc/meminfo'), 'MemAvailable:\s+(\d+)').Groups[1].Value
    Say ([string]::Format($culture, 'memory {0}: resident {1:0} MiB, most {2:0} MiB, swapped {3:0} MiB, phone has {4:0} MiB free', $when, $of.VmRSS, $of.VmHWM, $of.VmSwap, ([long]$free / 1024)))
}
try {
    Say "started, .NET $([Environment]::Version), $([Environment]::ProcessorCount) processors"; Show-Memory 'at the start'
    foreach ($name in 'HandleTable', 'ScriptType', 'Sha256', 'ByteSource', 'Tensor', 'Json', 'Safetensors', 'QwenLayers') { $null = [Reflection.Assembly]::LoadFrom([IO.Path]::Combine($Phone.Directory, "$name.dll")) }
    . ([IO.Path]::Combine($Phone.Directory, 'Qwen.ps1'))
    $folder = [IO.Path]::GetFullPath([IO.Path]::Combine($Phone.Directory, '..', '..', 'bonsai'))
    $prompt = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($want.Prompt)); [int]$most = $want.Most; [double]$limit = $want.Seconds
    Say 'loading the weights'
    $qwen = Open-Qwen $folder -Threads ([int]$want.Threads) -Room ([int]$want.Room)
    Say "loaded: $($qwen.Name)"; Show-Memory 'with the model'
    $m = $qwen.Model; $m.Fresh(); $stops = [int[]](248044, 248046)
    [int[]]$tokens = $qwen.Words.Tokens("<|im_start|>user`n$prompt<|im_end|>`n<|im_start|>assistant`n<think>`n`n</think>`n`n")
    Say "reading $($tokens.Length) tokens"
    $said = [Collections.Generic.List[int]]::new(); [int[]]$next = $tokens; $first = $clock.Elapsed.TotalSeconds; $read = 0.0
    while ($said.Count -lt $most -and $clock.Elapsed.TotalSeconds -lt $limit) {
        [int[]]$one = $m.Write($qwen.Words, $next, 1, $stops, $false, $null)
        if (!$one.Length) { Say 'stop token'; break }
        $said.Add($one[0]); $next = $one
        if ($said.Count -eq 1) { $read = $clock.Elapsed.TotalSeconds - $first; Say ([string]::Format($culture, 'prompt read in {0:0.0} s', $read)) }
        Say "token $($said.Count): $($qwen.Words.Text([int[]]@($one[0])))"
    }
    if ($said.Count -gt 1) {
        $each = ($clock.Elapsed.TotalSeconds - $first - $read) / ($said.Count - 1)
        Say ([string]::Format($culture, '{0} tokens written, {1:0.00} s a token ({2:0.00} tokens a second)', $said.Count, $each, 1 / $each))
    }
    Say "text: $($qwen.Words.Text($said.ToArray()))"; Show-Memory 'at the end'
    Say 'finished=words'
}
catch { Say "error=$(($_.Exception.Message + ' ' + $_.ScriptStackTrace).Replace("`r", ' ').Replace("`n", ' '))" }
, [Text.Encoding]::UTF8.GetBytes(($lines -join "`n") + "`n")
