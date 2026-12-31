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

# The rescale written here for -Split 2 to 5. It replaces the builder's scalar one (conv-w2sf, sfmpy, sfadd a value). The HVX sf-in, sf-out add and multiply leave zeros on this
# V73, so this goes through QFloat and converts back after each step. PSC's catalog has no int32-to-float vector conversion (V73's "Vd.sf = Vu.w"), so the step is written as
# "v29.sf = v6.qf32" and that one word is turned into the conversion in the finished library (see below).
$packed = @{
    # 2 and 3: the packed rescale; 4: each value's conversion alone, by the scalar instruction; 5: the same by the vector one
    2 = @'
function New-BonsaiGateRescaleSteps {
    $k=[StepList, HexagonExecution]::new('rescale'); $k.Imm(4,64); $k.Loop(0,4,'values')
    $k.Load('vload',6,0,0); $k.Load('vload',7,1,0); $k.Load('vload',8,2,0)
    $k.R2('vconv-qf32-sf',29,6); $k.R3('vmpy-sf-qf32',9,29,7); $k.R2('vconv-qf32-sf',9,9); $k.R3('vadd-sf-qf32',9,9,8); $k.R2('vconv-qf32-sf',9,9)
    $k.Store('vstore',9,2,0); for([int]$r=0;$r -lt 3;$r++){ $k.I('addi',$r,$r,128) }
    $k.Op('endloop0'); $k.Op('return'); $k.Steps.ToArray()
}
'@
    4 = @'
function New-BonsaiGateRescaleSteps {
    $k=[StepList, HexagonExecution]::new('rescale'); $k.Imm(4,2048); $k.Loop(0,4,'values')
    $k.Load('load',5,0,0); $k.R2('conv-w2sf',5,5); $k.Store('store',5,2,0); for([int]$r=0;$r -lt 3;$r++){ $k.I('addi',$r,$r,4) }
    $k.Op('endloop0'); $k.Op('return'); $k.Steps.ToArray()
}
'@
    5 = @'
function New-BonsaiGateRescaleSteps {
    $k=[StepList, HexagonExecution]::new('rescale'); $k.Imm(4,64); $k.Loop(0,4,'values')
    $k.Load('vload',6,0,0); $k.R2('vconv-qf32-sf',29,6); $k.Store('vstore',29,2,0); for([int]$r=0;$r -lt 3;$r++){ $k.I('addi',$r,$r,128) }
    $k.Op('endloop0'); $k.Op('return'); $k.Steps.ToArray()
}
'@
}

function Get-Builder([int]$repeat, [bool]$marked, [string]$tag, [int]$kind) {
    [bool]$split = $kind -in 1, 3
    $rescale = if ($kind -ge 2) { $packed[$(if ($kind -eq 3) { 2 } else { $kind })].Replace("`r`n", "`n") } else { Get-Part 'New-BonsaiGateRescaleSteps' }
    if ($split) { $rescale = if ($kind -eq 3) { Edit-Once $rescale '$k.Imm(4,64)' '$k.Imm(4,16)' } else { Edit-Once $rescale '$k.Imm(4,2048)' '$k.Imm(4,512)' } }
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
    $parts = @($class, (Get-Part 'BonsaiGateNativeLibrary'), $rescale, (Get-Part 'New-BonsaiGateUnpackSteps'), (Get-Part 'New-BonsaiGateCall'),
        (Get-Part 'Add-BonsaiGateCopy'), (Get-Part 'New-BonsaiGateMark'), $plan, $make)
    # the class that holds the functions takes its name from the file's
    $null = New-Item -ItemType Directory -Force -Path "$Out/builder-$tag"; $source = "$Out/builder-$tag/BonsaiGateNative.ps1"; [IO.File]::WriteAllText($source, ($parts -join "`n")); $dll = "$Out/builder-$tag/BonsaiGateNative.dll"
    $null = & $env:POWERML_PSC -Mode Compile -SourcePath $source -ClassName BonsaiGateNativePlan -Deterministic -OutputPath $dll
    , [Reflection.Assembly]::LoadFrom($dll).GetType('BonsaiGateNative', $false)
    $dll
}

if ($Tag) {
    $type = @(Get-Builder $Repeat ([bool]$Marked) $Tag $Split)[0]
    $wrapper = New-PowerMLResBlockRunSteps -Frames 64 -Kernel 11 -WrapperOnly -PowerVotes ($Power.Split(','))
    $built = $type::'New-BonsaiGateResidentLibrary'([HexagonStep].Assembly, $script:Hexagon, [hashtable[]]$wrapper.Steps, [long]$wrapper.Layout.VtcmBytes, $false)[0]
    $plan = $built.Composition; [byte[]]$library = $built.Library.Bytes
    if ($Split -in 2, 3, 5) {
        # "v29.sf = v6.qf32" (0x1E04261D with the packet bits 15:14 as they fell) becomes "v29.sf = v6.w" (0x1E05267D): the same vector unit and registers
        $at = @(for ([int]$i = 0; $i + 4 -le $library.Length; $i += 4) { if (([BitConverter]::ToUInt32($library, $i) -band 0xFFFF3FFFu) -eq 0x1E04261Du) { $i } })
        if ($at.Count -ne 1) { throw "Expected the conversion's placeholder once, found it $($at.Count) times." }
        [Array]::Copy([BitConverter]::GetBytes([uint32]([BitConverter]::ToUInt32($library, $at[0]) + 0x00010060u)), 0, $library, $at[0], 4)
    }
    [IO.File]::WriteAllBytes("$Out/libbg_${Tag}_skel.so", $library); [IO.File]::WriteAllBytes("$Out/given-$Tag.bin", $plan.Given)
    [long]$bytes = 0; [int]$copies = 0; foreach ($call in $plan.Plan.Calls) { if ([string]$call.Unit -eq 'Copy') { $copies++; $bytes += $call.Values[2] } }
    [IO.File]::WriteAllText("$Out/plan-$Tag.txt", "small=$($plan.Runner.Small) head=$($plan.Runner.Head) ticks=$($plan.Runner.Ticks) row=$($plan.Runner.Row) threads=$($plan.Runner.Threads) calls=$($plan.Plan.Calls.Length) copies=$copies bytes=$bytes psc=$($script:Psc.Commit) marks=$($plan.Marks -join ';')")
    return
}
$given = [IO.File]::ReadAllBytes("$((Resolve-Path -LiteralPath $Production).Path)/given.bin")
if ((Get-FileHash -LiteralPath "$Production/given.bin").Hash -ine 'CA6683A29DB032D212221E0F4F413CEAEBCE96934E76E79AB9792DF59BF94CC9') { throw 'The given buffer is not the verified one.' }
$votes = @{ turbo = 'HvxPower', 'CoreTurbo', 'HmxPower', 'CoreClock', 'HmxClock'; max = 'HvxPower', 'CoreMax', 'HmxPower', 'HmxClockMax', 'BusMax', 'SleepDisabled', 'CoreClock', 'HmxClock' }
$list = [Collections.Generic.List[string]]::new()
# t: turbo, the rescale as verified (one call a batch); m: the highest votes, the same; w: turbo, each batch's rescale in four calls, a quarter of the folds each;
# p: the packed rescale, one call a batch; q: the same in four calls; cs and cv: the conversion alone, scalar and vector
foreach ($kind in @('t', 'turbo', 0), @('m', 'max', 0), @('w', 'turbo', 1), @('p', 'turbo', 2), @('q', 'turbo', 3), @('cs', 'turbo', 4), @('cv', 'turbo', 5)) {
    $letter, $power, $split = $kind
    if ($split -ge 4) { $sizes = @(, @(1, $false)) } else { $sizes = @(1, $false), @($(if ($split -in 1, 3) { 4 } else { 8 }), $false), @(1, $true) }
    foreach ($variant in $sizes) {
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
