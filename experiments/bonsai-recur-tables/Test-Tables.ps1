#requires -Version 7.4
<#
.SYNOPSIS
Runs a call for one of Bonsai 2.5 27B's recurrent layers in QEMU, 64 or 128 rows, and holds its answer against exact arithmetic or the committed digests. No phone.
.DESCRIPTION
The program, the runner and the arithmetic are compiled by PSC (Use-RecurrentFixtures.ps1). The matrix unit, the copies, the threads and the vector unit's float steps are stand-ins (../bonsai-attention/README.md, "What stands in"); there is no cache.
The switches choose the call as New-TablesLibrary.ps1's do. Limits, set before the first runs: 1 % relative RMS for the heads, the tables and x1, and 3 % for x2. -Next, with 64 rows: also the next 64, on the tables and rows that the first call left.
-Late and -Stall: copies that come late, or stop after 100; not for -Half and -Layer. -Touch, from -Recurrence on: the matrix unit's thread runs the recurrence's jobs by the phone's own steps, with a routine in place of each of the unit's words. -Cached as in New-TablesLibrary.ps1.
A case takes 3 to 90 s.
.EXAMPLE
./experiments/bonsai-recur-tables/Test-Tables.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Half -Next
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$Psc, [string]$Qemu = 'qemu-hexagon', [ValidateRange(0, 62)][int]$Number = 0, [ValidateRange(1, 2)][int[]]$RowGroups = 1, [switch]$Recurrence, [switch]$OutProj, [switch]$Half, [switch]$Layer, [switch]$Next, [switch]$Late, [switch]$Stall, [switch]$Touch, [switch]$Cached, [int]$Threads = [Math]::Min(16, [Environment]::ProcessorCount))
$ErrorActionPreference = 'Stop'; if (($Half -or $Layer) -and ($Late -or $Stall)) { throw '-Late and -Stall are for the single calls.' }; $null = & "$PSScriptRoot/Use-RecurrentFixtures.ps1" -Psc $Psc
$model = (Resolve-Path -LiteralPath "$Weights/bonsai-2.5-27b-ptq1_0-from-gguf.safetensors").Path; $from = (Resolve-Path -LiteralPath $Values).Path; $part = $Layer ? 'layer' : $Half ? 'half' : $OutProj ? 'out' : $Recurrence ? 'recur' : 'tables'; $single = $part -in 'tables', 'out'
foreach ($count in $RowGroups) {
    $folder = (New-Item -ItemType Directory -Force -Path "$PSScriptRoot/../../build/bonsai-recur-tables/test-$part-$Number-$count-$PID").FullName; try {
        # for the tables alone also the rows themselves, as the committed digests' runs had them
        $null = [RecurrentFixture]::Make($model, $from, $folder, '', $Number, $count, $part, 0, $false, ($part -eq 'tables'), $Threads); $check = [RecurrentCheck]::new($model, $from); $check.Qemu = $Qemu; $check.Late = $Late; $check.Stall = $Stall; $check.Stepped = $Touch; $check.Cached = $Cached; $check.Call($folder, [byte[]]@())
        if (!$Stall) { if ($single) { $check.Hold($PSScriptRoot) }; if ($part -ne 'tables') { $check.Near() }; if ($Next -and $count -eq 1 -and !$single) { $check.Call($folder, $check.All); $check.Near() } }; $check.Said
    } finally { Remove-Item -LiteralPath $folder -Recurse }
}
'All checks passed. The multiply, the copies and the threads are stand-ins here; nothing ran on a phone.'
