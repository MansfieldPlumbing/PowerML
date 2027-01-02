#requires -Version 7.4
[CmdletBinding()]
param([Parameter(Mandatory)][string]$OutputDirectory, [ValidateRange(1,16384)][int]$Blocks = 1,
      [switch]$Digest, [switch]$InvalidateWeights, [switch]$InvalidateActivations, [switch]$SecondaryEntry,
      [switch]$Overlap)
$ErrorActionPreference = 'Stop'
if ($Overlap -and ($Blocks -ne 16384 -or $Digest -or $InvalidateWeights -or $InvalidateActivations -or $SecondaryEntry)) {
    throw 'Overlap requires the fixed 256 MiB immutable-weight kernel.'
}
if (!$Overlap -and $Blocks -gt 64) { throw 'Large block counts require the overlap kernel.' }
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
. (Join-Path $root 'Invoke-HexagonDevelopment.ps1')
. (Join-Path $root 'src/jobs/Kokoro.HmxConvRun.ps1')
. (Join-Path $root 'src/jobs/PowerML.ResidentPayload.ps1')
$run = New-KokoroHmxConvRunSteps -Channels 128 -Kernel 1 -Dilation 1 -Tiles 1 -RunnerTelemetry
# The generic resident wrapper writes optional timing at bytes 64–79 when
# its threshold is met. The HMX job already uses those bytes for results.
# Suppress only the outer timing record for this fixed-size output.
if ($Digest -and $Blocks -le 1) { throw 'Digest requires a batched kernel.' }
if ($InvalidateWeights -and $Blocks -le 1) { throw 'Cache invalidation requires a batched kernel.' }
$layout = [pscustomobject]@{ OutputBytes = if ($Digest) { 8257 } else { 64 + 8192*$Blocks + 1 } }
$body = $run.Steps
if ($Blocks -gt 1) {
    # Retain the canonical acquisition, HMX kernel, and release. Repeat the
    # fixed pointwise operation over distinct DDR panels within one invocation.
    $start = [Array]::FindIndex($body, [Predicate[hashtable]]{ param($s) $s.Op -eq 'hwticks' -and $s.d -eq 26 })
    $finish = [Array]::FindIndex($body, [Predicate[hashtable]]{ param($s) $s.Op -eq 'hwticks' -and $s.d -eq 0 })
    $unlock = [Array]::FindIndex($body, [Predicate[hashtable]]{ param($s) $s.Op -eq 'got-call' -and $s.Import -eq 'qurt_hvx_unlock' })
    if ($start -lt 10 -or $finish -le $start -or $unlock -le $finish -or $body[$unlock+7].Import -ne 'memcpy') { throw 'Canonical HMX wrapper layout changed.' }
    $new = [Collections.Generic.List[hashtable]]::new()
    $outputRedirects = 0
    # Drop the one-time weight staging copy, which the loop performs instead.
    for ($i=0; $i -lt $start; $i++) {
        $new.Add($body[$i])
        if ($Overlap -and $body[$i].Op -eq 'load' -and $body[$i].d -eq 23 -and $body[$i].s -eq 3 -and $body[$i].Offset -eq 32) {
            $new.Add(@{Op='load';d=23;s=22;Offset=1280})
            $outputRedirects++
        }
    }
    if ($Overlap -and $outputRedirects -ne 1) { throw 'Canonical output pointer layout changed.' }
    # Locate the second of the three staging memcpy calls and remove its arguments.
    $copies = @(for ($i=0; $i -lt $new.Count; $i++) { if ($new[$i].Op -eq 'got-call' -and $new[$i].Import -eq 'memcpy') { $i } })
    if ($copies.Count -ne 3) { throw 'Expected three canonical staging copies.' }
    $new.RemoveRange(($copies[1]-6),7)
    $new.Add($body[$start])
    if ($Overlap) {
        $new.Add(@{Op='addi';d=5;s=22;i=1024})
        $new.Add(@{Op='dcinva';s=5}); $new.Add(@{Op='addi';d=7;s=5;i=32}); $new.Add(@{Op='dcinva';s=7})
        $new.Add(@{Op='addi';d=7;s=5;i=64}); $new.Add(@{Op='dcinva';s=7}); $new.Add(@{Op='syncht'})
        $new.Add(@{Op='hwticks';d=6}); $new.Add(@{Op='store-d';s=5;t=6;Offset=40})
        $new.Add(@{Op='lo';x=24;i=($Blocks -band 65535)}); $new.Add(@{Op='hi';x=24;i=0})
    } else { $new.Add(@{Op='imm';d=24;i=$Blocks}) }
    $new.Add(@{Op='imm';d=25;i=0})
    $new.Add(@{Op='label';Name='bank_block'})
    if ($Overlap) {
        $new.Add(@{Op='addi';d=5;s=22;i=1024})
        # The second panel publishes that the first HMX panel has completed.
        $new.Add(@{Op='lo';x=6;i=(($Blocks-1) -band 65535)}); $new.Add(@{Op='hi';x=6;i=0})
        $new.Add(@{Op='eq';d=0;s=24;t=6}); $new.Add(@{Op='jump-p';u=0;Label='bank_publish_start'})
        $new.Add(@{Op='eq';d=0;s=0;t=0}); $new.Add(@{Op='jump-p';u=0;Label='bank_no_start'})
        $new.Add(@{Op='label';Name='bank_publish_start'})
        $new.Add(@{Op='imm';d=6;i=1}); $new.Add(@{Op='store';s=5;t=6;Offset=32})
        $new.Add(@{Op='addi';d=7;s=5;i=32}); $new.Add(@{Op='dccleana';s=7}); $new.Add(@{Op='syncht'})
        $new.Add(@{Op='label';Name='bank_no_start'})
        # Record the host map return before the next HMX panel.
        $new.Add(@{Op='dcinva';s=5}); $new.Add(@{Op='syncht'})
        $new.Add(@{Op='load';d=6;s=5;Offset=0}); $new.Add(@{Op='imm';d=7;i=0})
        $new.Add(@{Op='eq';d=0;s=6;t=7}); $new.Add(@{Op='jump-p';u=0;Label='bank_no_ack'})
        $new.Add(@{Op='load';d=6;s=5;Offset=64})
        $new.Add(@{Op='gtu';d=0;s=6;t=7}); $new.Add(@{Op='jump-p';u=0;Label='bank_no_ack'})
        $new.Add(@{Op='hwticks';d=6}); $new.Add(@{Op='store-d';s=5;t=6;Offset=48})
        $new.Add(@{Op='store';s=5;t=24;Offset=64})
        $new.Add(@{Op='addi';d=7;s=5;i=32}); $new.Add(@{Op='dccleana';s=7})
        $new.Add(@{Op='addi';d=7;s=5;i=64}); $new.Add(@{Op='dccleana';s=7}); $new.Add(@{Op='syncht'})
        $new.Add(@{Op='label';Name='bank_no_ack'})
    }
    if ($InvalidateWeights) {
        # Match the canonical live shared-buffer protocol before reading a
        # host-published 16 KiB weight span. The host publishes after memcpy.
        $new.Add(@{Op='add';d=5;s=21;t=25}); $new.Add(@{Op='lo';x=6;i=16384})
        $new.Add(@{Op='hi';x=6;i=0}); $new.Add(@{Op='add';d=6;s=5;t=6})
        $new.Add(@{Op='label';Name='bank_cache_invalidate'}); $new.Add(@{Op='dcinva';s=5})
        $new.Add(@{Op='addi';d=5;s=5;i=32}); $new.Add(@{Op='gtu';d=0;s=6;t=5})
        $new.Add(@{Op='jump-p';u=0;Label='bank_cache_invalidate'}); $new.Add(@{Op='syncht'})
    }
    $new.Add(@{Op='lo';x=0;i=0}); $new.Add(@{Op='hi';x=0;i=1}); $new.Add(@{Op='add';d=0;s=18;t=0})
    $new.Add(@{Op='add';d=1;s=21;t=25}); $new.Add(@{Op='lo';x=2;i=16384}); $new.Add(@{Op='hi';x=2;i=0})
    $new.Add(@{Op='got-call';Import='memcpy';d=14})
    for ($i=$start+1; $i -lt $finish; $i++) { $new.Add($body[$i]) }
    if ($Digest) {
        # Accumulate two ordered moments of all raw output words.
        $new.Add(@{Op='lo';x=5;i=0}); $new.Add(@{Op='hi';x=5;i=3}); $new.Add(@{Op='add';d=5;s=18;t=5})
        $new.Add(@{Op='lo';x=6;i=8192}); $new.Add(@{Op='hi';x=6;i=0}); $new.Add(@{Op='add';d=6;s=5;t=6})
        $new.Add(@{Op='imm';d=7;i=0})
        $new.Add(@{Op='imm';d=10;i=0})
        $new.Add(@{Op='label';Name='bank_digest'})
        $new.Add(@{Op='load';d=11;s=5;Offset=0})
        $new.Add(@{Op='add';d=7;s=7;t=11}); $new.Add(@{Op='add';d=10;s=10;t=7})
        $new.Add(@{Op='addi';d=5;s=5;i=4})
        $new.Add(@{Op='gtu';d=0;s=6;t=5}); $new.Add(@{Op='jump-p';u=0;Label='bank_digest'})
        $new.Add(@{Op='lsr-i';d=0;s=25;i=11}); $new.Add(@{Op='add';d=0;s=23;t=0}); $new.Add(@{Op='addi';d=0;s=0;i=128})
        $new.Add(@{Op='store';s=0;t=7;Offset=0}); $new.Add(@{Op='store';s=0;t=10;Offset=4})
        # Return the complete first HMX output crouton as an independent
        # identity check. The digest alone admits deterministic collisions.
        $new.Add(@{Op='imm';d=0;i=0}); $new.Add(@{Op='gtu';d=0;s=25;t=0})
        $new.Add(@{Op='jump-p';u=0;Label='bank_identity_done'})
        $new.Add(@{Op='lo';x=0;i=1024}); $new.Add(@{Op='hi';x=0;i=0}); $new.Add(@{Op='add';d=0;s=23;t=0})
        $new.Add(@{Op='lo';x=1;i=0}); $new.Add(@{Op='hi';x=1;i=3}); $new.Add(@{Op='add';d=1;s=18;t=1})
        $new.Add(@{Op='lo';x=2;i=2048}); $new.Add(@{Op='hi';x=2;i=0}); $new.Add(@{Op='got-call';Import='memcpy';d=14})
        $new.Add(@{Op='label';Name='bank_identity_done'})
    } else {
        $new.Add(@{Op='lsr-i';d=0;s=25;i=1}); $new.Add(@{Op='add';d=0;s=23;t=0}); $new.Add(@{Op='addi';d=0;s=0;i=64})
        $new.Add(@{Op='lo';x=1;i=0}); $new.Add(@{Op='hi';x=1;i=3}); $new.Add(@{Op='add';d=1;s=18;t=1})
        $new.Add(@{Op='lo';x=2;i=8192}); $new.Add(@{Op='hi';x=2;i=0}); $new.Add(@{Op='got-call';Import='memcpy';d=14})
    }
    $new.Add(@{Op='lo';x=0;i=16384}); $new.Add(@{Op='hi';x=0;i=0}); $new.Add(@{Op='add';d=25;s=25;t=0})
    $new.Add(@{Op='addi';d=24;s=24;i=-1}); $new.Add(@{Op='imm';d=0;i=0})
    $new.Add(@{Op='gtu';d=0;s=24;t=0}); $new.Add(@{Op='jump-p';u=0;Label='bank_block'})
    if ($Overlap) {
        $new.Add(@{Op='addi';d=5;s=22;i=1024}); $new.Add(@{Op='hwticks';d=6})
        $new.Add(@{Op='store-d';s=5;t=6;Offset=56}); $new.Add(@{Op='imm';d=6;i=2})
        $new.Add(@{Op='store';s=5;t=6;Offset=32}); $new.Add(@{Op='addi';d=7;s=5;i=32})
        $new.Add(@{Op='dccleana';s=7}); $new.Add(@{Op='syncht'})
    }
    for ($i=$finish; $i -le $unlock; $i++) { $new.Add($body[$i]) }
    for ($i=$unlock+8; $i -lt $body.Length; $i++) { $new.Add($body[$i]) }
    $body = $new.ToArray()
}
if ($Overlap) {
    # Publish all mapped output cache lines after releasing HMX resources.
    $exitLabel = [Array]::FindIndex($body, [Predicate[hashtable]]{ param($s) $s.Op -eq 'label' -and $s.Name -eq 'no_context' })
    if ($exitLabel -lt 0) { throw 'Canonical exit label missing.' }
    $cleaned = [Collections.Generic.List[hashtable]]::new()
    for ($i=0; $i -lt $body.Length; $i++) {
        $cleaned.Add($body[$i])
        if ($i -eq $exitLabel) {
            $cleaned.Add(@{Op='addi';d=5;s=23;i=0}); $cleaned.Add(@{Op='lo';x=6;i=(134217792 -band 65535)})
            $cleaned.Add(@{Op='hi';x=6;i=(134217792 -shr 16)}); $cleaned.Add(@{Op='add';d=6;s=5;t=6})
            $cleaned.Add(@{Op='label';Name='bank_full_clean'}); $cleaned.Add(@{Op='dccleana';s=5})
            $cleaned.Add(@{Op='addi';d=5;s=5;i=32}); $cleaned.Add(@{Op='gtu';d=0;s=6;t=5})
            $cleaned.Add(@{Op='jump-p';u=0;Label='bank_full_clean'}); $cleaned.Add(@{Op='syncht'})
        }
    }
    $body = $cleaned.ToArray()
}
if ($Digest) {
    # Time the actual native resource calls using the DSP hardware counter.
    $calls = @('compute_resource_acquire','qurt_hvx_lock','compute_resource_hmx_lock',
        'compute_resource_hmx_unlock','qurt_hvx_unlock','compute_resource_release')
    $timed = [Collections.Generic.List[hashtable]]::new()
    foreach ($step in $body) {
        $index = if ($step.Op -eq 'got-call') { [Array]::IndexOf($calls,[string]$step.Import) } else { -1 }
        if ($index -ge 0) {
            $offset = 64 + 4*$index
            $timed.Add(@{Op='hwticks';d=6}); $timed.Add(@{Op='store';s=23;t=6;Offset=$offset})
            $timed.Add($step)
            $timed.Add(@{Op='hwticks';d=6}); $timed.Add(@{Op='load';d=8;s=23;Offset=$offset})
            $timed.Add(@{Op='sub';d=6;s=6;t=8}); $timed.Add(@{Op='store';s=23;t=6;Offset=$offset})
        } else { $timed.Add($step) }
    }
    $body = $timed.ToArray()
}
if ($InvalidateActivations) {
    # Shared mutable activation buffers use the canonical live-cache protocol.
    $firstCopy = [Array]::FindIndex($body, [Predicate[hashtable]]{ param($s) $s.Op -eq 'got-call' -and $s.Import -eq 'memcpy' })
    $exitLabel = [Array]::FindIndex($body, [Predicate[hashtable]]{ param($s) $s.Op -eq 'label' -and $s.Name -eq 'no_context' })
    if ($firstCopy -lt 0 -or $exitLabel -le $firstCopy) { throw 'Canonical activation or exit layout changed.' }
    $shared = [Collections.Generic.List[hashtable]]::new()
    for ($i=0; $i -lt $body.Length; $i++) {
        if ($i -eq $firstCopy) {
            $shared.Add(@{Op='addi';d=5;s=20;i=0}); $shared.Add(@{Op='lo';x=6;i=24576}); $shared.Add(@{Op='hi';x=6;i=0})
            $shared.Add(@{Op='add';d=6;s=5;t=6}); $shared.Add(@{Op='label';Name='bank_activation_invalidate'})
            $shared.Add(@{Op='dcinva';s=5}); $shared.Add(@{Op='addi';d=5;s=5;i=32})
            $shared.Add(@{Op='gtu';d=0;s=6;t=5}); $shared.Add(@{Op='jump-p';u=0;Label='bank_activation_invalidate'}); $shared.Add(@{Op='syncht'})
        }
        $shared.Add($body[$i])
        if ($i -eq $exitLabel) {
            $shared.Add(@{Op='addi';d=5;s=23;i=0}); $shared.Add(@{Op='lo';x=6;i=8256}); $shared.Add(@{Op='hi';x=6;i=0})
            $shared.Add(@{Op='add';d=6;s=5;t=6}); $shared.Add(@{Op='label';Name='bank_output_clean'})
            $shared.Add(@{Op='dccleana';s=5}); $shared.Add(@{Op='addi';d=5;s=5;i=32})
            $shared.Add(@{Op='gtu';d=0;s=6;t=5}); $shared.Add(@{Op='jump-p';u=0;Label='bank_output_clean'}); $shared.Add(@{Op='syncht'})
        }
    }
    $body = $shared.ToArray()
}
$steps = @(Add-PowerMLResidentPayloadEntry -Steps $body -Layout $layout)
$typed = [HexagonStep]::FromTables($script:Hexagon, [object[]]$steps)
$module = if ($SecondaryEntry) { 'bank_switch_secondary_skel' } else { 'bank_switch_probe_skel' }
$library = [HexagonLibrary]::Create($script:Hexagon, [HexagonTarget]::V73(), "lib$module.so", "${module}_handle_invoke", $typed)
[void][IO.Directory]::CreateDirectory($OutputDirectory)
$path = Join-Path $OutputDirectory "lib$module.so"
[IO.File]::WriteAllBytes($path, $library.Bytes)
[IO.File]::WriteAllText((Join-Path $OutputDirectory 'blocks.txt'), [string]$Blocks)
[IO.File]::WriteAllText((Join-Path $OutputDirectory 'digest.txt'), [string][int]$Digest.IsPresent)
[IO.File]::WriteAllText((Join-Path $OutputDirectory 'invalidate.txt'), [string][int]$InvalidateWeights.IsPresent)
[IO.File]::WriteAllText((Join-Path $OutputDirectory 'activation-cache.txt'), [string][int]$InvalidateActivations.IsPresent)
if ($Overlap) {
    & (Join-Path $PSScriptRoot 'Build-BankSwitchOverlapData.ps1') -OutputDirectory $OutputDirectory
    $manifest = [Collections.Generic.List[string]]::new()
    $manifest.Add("PscCommit=$($script:Psc.Commit)"); $manifest.Add("PscSHA256=$($script:Psc.SHA256)")
    $manifest.Add("ElfSHA256=$((Get-FileHash -LiteralPath $path).Hash)")
    foreach ($source in 'Build-BankSwitch.ps1','Build-BankSwitchOverlapData.ps1','BankSwitch.Reference.ps1') {
        $manifest.Add("Source:$source=$((Get-FileHash -LiteralPath (Join-Path $PSScriptRoot $source)).Hash)")
    }
    foreach ($source in 'src/jobs/Kokoro.HmxConvRun.ps1','src/kernels/Kokoro.HmxConv.ps1','src/jobs/PowerML.ResidentPayload.ps1') {
        $manifest.Add("Source:$source=$((Get-FileHash -LiteralPath (Join-Path $root $source)).Hash)")
    }
    foreach ($bank in 0,1) { foreach ($kind in 'weights','expected') {
        $name = "overlap-$kind-$bank.bin"
        $manifest.Add("Data:$name=$((Get-FileHash -LiteralPath (Join-Path $OutputDirectory $name)).Hash)")
    } }
    [IO.File]::WriteAllLines((Join-Path $OutputDirectory 'overlap-manifest.txt'),$manifest)
}
[pscustomobject]@{ Library = $path; SHA256 = (Get-FileHash -LiteralPath $path).Hash; PSC = $script:Psc.Commit; Layout = $run.Layout; Imports = $library.Layout.Imports }
