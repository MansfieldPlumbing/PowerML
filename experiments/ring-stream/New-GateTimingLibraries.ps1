#requires -Version 7.4
<#
.SYNOPSIS
Emits variants of the verified 64-row Bonsai gate projection for timing: the projection repeated R times in one call, at two power settings, and with a mark around every call.

.DESCRIPTION
Experiment only. The builder is the one of branch experiment/bonsai-resident-projection-20261231 (the functions New-BonsaiGate* in its PowerML.ps1, taken from -Gate, a git
archive of its commit), compiled by PSC with a few exact text changes made here; its files are not changed. A change that does not match stops the build.
Changes: the calls run -Repeat times in one invocation (the same block again, into the same slots); with marks, a start and end tick around every DMA copy and kernel call
on whichever thread runs it (a mark row of 4,096 bytes a thread instead of 768). The library's name carries the variant's tag.
Each variant also asks the chip for its core and HMX clocks (words 48 and 52 of the returned page). "max" asks for CoreMax, HmxClockMax and BusMax with no sleep modes;
"turbo" is the wrapper's own default (CoreTurbo).
#>
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Gate, [Parameter(Mandatory)][string]$PscPath, [string]$Production,
    # One variant, in a process of its own (the builders' type names are the same): the script starts itself with these
    [string]$Tag, [int]$Repeat = 1, [int]$Marked, [string]$Power, [int]$Split)
$ErrorActionPreference = 'Stop'; $Gate = (Resolve-Path -LiteralPath $Gate).Path; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path
$env:POWERML_PSC = (Resolve-Path -LiteralPath $PscPath).Path
. "$Gate/Invoke-HexagonDevelopment.ps1"; . "$Gate/src/jobs/PowerML.ResBlockRun.ps1"
$faculty = "$Out/faculty"
if (!(Test-Path -LiteralPath "$faculty/HexagonExecution.dll")) {
    $null = New-Item -ItemType Directory -Force -Path $faculty; Copy-Item -Path "$($script:Psc.Folder)/*.dll" -Destination $faculty
    $null = & ([Environment]::ProcessPath) -NoProfile -File $env:POWERML_PSC -Mode BuildFaculty -Faculty HexagonExecution -RuntimeDirectory $faculty
}
$null = [Reflection.Assembly]::LoadFrom("$faculty/HexagonExecution.dll")

$tokens = $null; $errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile("$Gate/PowerML.ps1", [ref]$tokens, [ref]$errors)
function Get-Part([string]$name) {
    $node = $ast.Find({ param($n) ($n -is [Management.Automation.Language.TypeDefinitionAst] -or $n -is [Management.Automation.Language.FunctionDefinitionAst]) -and $n.Name -ceq $name }, $false)
    if (!$node) { throw "Missing $name." }; $node.Extent.Text.Replace("`r`n", "`n")
}
function Edit-Once([string]$text, [string]$old, [string]$new) { if ($text.Split($old).Count -ne 2) { throw "Expected one match of $old" }; $text.Replace($old, $new) }

function Get-Builder([int]$repeat, [bool]$marked, [string]$tag, [bool]$split) {
    $class = Edit-Once (Get-Part 'BonsaiGateNativePlan') '[bool]$DiagnosticReadback' "[bool]`$DiagnosticReadback`n    [string[]]`$Marks"
    $plan = Get-Part 'New-BonsaiGateResidentPlan'
    if ($split) {
        # one rescale call a batch becomes four, a quarter of the folds each, so the four vector threads share it
        $a = $plan.IndexOf('        $calls.Add((New-BonsaiGateCall 2 7 '); if ($a -lt 0 -or $plan.IndexOf('New-BonsaiGateCall 2 7 ', $a + 40) -ge 0) { throw 'The rescale call was not found once.' }
        $b = $plan.IndexOf("`n", $a)
        $four = '        for([int]$q=0;$q -lt 4;$q++){ [long]$f=81920+2048*$q; [long]$m=90112+2048*$q; [long]$y=98304+2048*$q; $calls.Add((New-BonsaiGateCall 2 7 ([int[]]@(3,3,3)) ([long[]]@($f,$m,$y)) ([long[]]@(3,$f,2048,3,$m,2048,3,$y,2048)) ([long[]]@(3,$y,2048)) 3)) }'
        $plan = $plan.Substring(0, $a) + $four + $plan.Substring($b)
    }
    $plan = Edit-Once $plan 'Add-BonsaiGateCopy $calls 1 ($payload+999424) 3 108544 512' "for([int]`$rep=0;`$rep -lt $repeat;`$rep++){`n    Add-BonsaiGateCopy `$calls 1 (`$payload+999424) 3 108544 512"
    $plan = Edit-Once $plan '    Add-BonsaiGateCopy $calls 3 98304 2 $layout[''ReadbackOutput''] 8192' "    }`n    Add-BonsaiGateCopy `$calls 3 98304 2 `$layout['ReadbackOutput'] 8192"
    $plan = Edit-Once $plan 'if($marks -ne 40 -or' "if(`$marks -ne $(40 * $repeat) -or"
    if ($marked) {
        $plan = Edit-Once $plan '        $marked=[IO.MemoryStream]::new()' "        [int]`$own=0`n        `$marked=[IO.MemoryStream]::new()"
        $a = $plan.IndexOf('            if($routine -eq 4){'); $b = $plan.IndexOf('        $mark=(New-BonsaiGateMark 8)')
        if ($a -lt 0 -or $b -lt $a) { throw 'The mark block was not found.' }
        $loop = @'
            if($routine -ge 3){$mark=(New-BonsaiGateMark (16+16*$own)); $marked.Write($mark,0,32)}
            $marked.Write($buf,$i,32)
            if($routine -ge 3){
                $mark=(New-BonsaiGateMark (24+16*$own));$marked.Write($mark,0,32)
                $noted.Add("$t $own $routine"); $own++
                if($routine -eq 4){$marks++}
            }
        }

'@.Replace("`r`n", "`n")
        $plan = $plan.Substring(0, $a) + $loop + $plan.Substring($b)
        $plan = Edit-Once $plan '[int]$marks=0' "[int]`$marks=0; `$noted=[Collections.Generic.List[string]]::new()"
        $plan = Edit-Once $plan '[StepPhase[], HexagonExecution]@($phase),768,' '[StepPhase[], HexagonExecution]@($phase),4096,'
        $plan = Edit-Once $plan '$result.VtcmBytes=131072;' '$result.Marks=$noted.ToArray();$result.VtcmBytes=131072;'
    }
    $make = Edit-Once (Get-Part 'New-BonsaiGateResidentLibrary') "'libbonsai_gate_skel.so','bonsai_gate_skel_handle_invoke'" "'libbg_${tag}_skel.so','bg_${tag}_skel_handle_invoke'"
    $parts = @($class, (Get-Part 'BonsaiGateNativeLibrary'), $(if ($split) { Edit-Once (Get-Part 'New-BonsaiGateRescaleSteps') '$k.Imm(4,2048)' '$k.Imm(4,512)' } else { Get-Part 'New-BonsaiGateRescaleSteps' }), (Get-Part 'New-BonsaiGateUnpackSteps'), (Get-Part 'New-BonsaiGateCall'),
        (Get-Part 'Add-BonsaiGateCopy'), (Get-Part 'New-BonsaiGateMark'), $plan, $make)
    # the class that holds the functions takes its name from the file's
    $null = New-Item -ItemType Directory -Force -Path "$Out/builder-$tag"; $source = "$Out/builder-$tag/BonsaiGateNative.ps1"; [IO.File]::WriteAllText($source, ($parts -join "`n")); $dll = "$Out/builder-$tag/BonsaiGateNative.dll"
    $null = & $env:POWERML_PSC -Mode Compile -SourcePath $source -ClassName BonsaiGateNativePlan -Deterministic -OutputPath $dll
    , [Reflection.Assembly]::LoadFrom($dll).GetType('BonsaiGateNative', $false)
    $dll
}

if ($Tag) {
    $type = @(Get-Builder $Repeat ([bool]$Marked) $Tag ([bool]$Split))[0]
    $wrapper = New-PowerMLResBlockRunSteps -Frames 64 -Kernel 11 -WrapperOnly -PowerVotes ($Power.Split(','))
    $built = $type::'New-BonsaiGateResidentLibrary'([HexagonStep].Assembly, $script:Hexagon, [hashtable[]]$wrapper.Steps, [long]$wrapper.Layout.VtcmBytes, $false)[0]
    $plan = $built.Composition
    [IO.File]::WriteAllBytes("$Out/libbg_${Tag}_skel.so", $built.Library.Bytes); [IO.File]::WriteAllBytes("$Out/given-$Tag.bin", $plan.Given)
    [long]$bytes = 0; [int]$copies = 0; foreach ($call in $plan.Plan.Calls) { if ([string]$call.Unit -eq 'Copy') { $copies++; $bytes += $call.Values[2] } }
    [IO.File]::WriteAllText("$Out/plan-$Tag.txt", "small=$($plan.Runner.Small) head=$($plan.Runner.Head) ticks=$($plan.Runner.Ticks) row=$($plan.Runner.Row) threads=$($plan.Runner.Threads) calls=$($plan.Plan.Calls.Length) copies=$copies bytes=$bytes psc=$($script:Psc.Commit) marks=$($plan.Marks -join ';')")
    return
}
$given = [IO.File]::ReadAllBytes("$((Resolve-Path -LiteralPath $Production).Path)/given.bin")
if ((Get-FileHash -LiteralPath "$Production/given.bin").Hash -ine 'CA6683A29DB032D212221E0F4F413CEAEBCE96934E76E79AB9792DF59BF94CC9') { throw 'The given buffer is not the verified one.' }
$votes = @{ turbo = 'HvxPower', 'CoreTurbo', 'HmxPower', 'CoreClock', 'HmxClock'; max = 'HvxPower', 'CoreMax', 'HmxPower', 'HmxClockMax', 'BusMax', 'SleepDisabled', 'CoreClock', 'HmxClock' }
$list = [Collections.Generic.List[string]]::new()
# t: turbo, the rescale as verified (one call a batch); m: the highest votes, the same; w: turbo, each batch's rescale in four calls, a quarter of the folds each
foreach ($kind in @('t', 'turbo', 0), @('m', 'max', 0), @('w', 'turbo', 1)) {
    $letter, $power, $split = $kind
    foreach ($variant in @(1, $false), @($(if ($split) { 4 } else { 8 }), $false), @(1, $true)) {
        $repeat, $marked = $variant; $tag = "$letter$repeat$(if ($marked) { 'm' })"
        # a variant already built is kept
        $said = if (Test-Path -LiteralPath "$Out/plan-$tag.txt") { $global:LASTEXITCODE = 0 } else { & ([Environment]::ProcessPath) -NoProfile -File $PSCommandPath -Out $Out -Gate $Gate -PscPath $env:POWERML_PSC -Repeat $repeat -Marked ([int]$marked) -Tag $tag -Power ($votes[$power] -join ',') -Split $split }
        if ($LASTEXITCODE -or !(Test-Path -LiteralPath "$Out/libbg_${tag}_skel.so")) { throw "Variant $tag did not build: $($said -join "`n")" }
        $made = [IO.File]::ReadAllBytes("$Out/given-$tag.bin"); [Array]::Copy($given, 131072, $made, 131072, $given.Length - 131072); [IO.File]::WriteAllBytes("$Out/given-$tag.bin", $made)
        $list.Add("$tag $((Get-Content -Raw "$Out/plan-$tag.txt").Trim())")
        "gate $tag SHA256=$((Get-FileHash "$Out/libbg_${tag}_skel.so").Hash) $($list[$list.Count - 1].Split(' marks=')[0])"
    }
}
[IO.File]::WriteAllLines("$Out/variants.txt", $list)
