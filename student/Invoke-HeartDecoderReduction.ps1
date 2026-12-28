using module ./SpeakerObservation.psm1
#requires -Version 7.7
param(
    [Parameter(Mandatory)][string] $Root,
    [Parameter(Mandatory)][string] $KernelAssembly,
    [Parameter(Mandatory)][string] $PriorEvidence,
    [Parameter(Mandatory)][string] $HeartPackage,
    [Parameter(Mandatory)][string] $Renderer,
    [Parameter(Mandatory)][string] $InputRepository,
    [string] $HeldoutCorpus,
    [string] $MeasuredRanking,
    [switch] $CombineEarly,
    [ValidateRange(3,11)][int] $Runs = 3
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
. "$repo/PowerML.ps1"
foreach ($pin in @{
    $HeartPackage='86469EE83815131A83C4C5BD0C98F3784538A4F7484086B6440344FFC28D2097'
    $Renderer='BBEC406C4BF75ABA9CDFDE90FA7DF64037C5A3AF9192C2F79ED92DF8FF2688AD'
    "$PSScriptRoot/HeartFieldQualification.csv"='79EDFE0062D2ED32F82D740F3EEF348DA2B31552F61A48BEC4148F23F290FAA9'
}.GetEnumerator()) {
    if ((Get-FileHash -LiteralPath $pin.Key).Hash -cne $pin.Value) { throw "Pinned input differs: $($pin.Key)" }
}
if (Test-Path -LiteralPath $Root) { throw 'Choose a fresh result directory.' }
$out = [IO.Directory]::CreateDirectory($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Root)).FullName
Get-FileHash -LiteralPath $HeartPackage,$Renderer,$KernelAssembly,$PSCommandPath,"$repo/PowerML.ps1",
    "$PSScriptRoot/HeartFieldQualification.csv","$repo/tools/Invoke-KokoroPrecomputedDecoder.ps1","$PSScriptRoot/HeartDecoderReduction.Operations.ps1" |
    Export-Csv "$out/artifacts.csv"

# Compose controls from the accepted definitions. Remove the single Predict call
# and expose the context at that boundary. The production functions stay intact.
$raw = (Get-Command Invoke-StudentHeart -CommandType Function).ScriptBlock.Ast.Extent.Text
$predict = '(?m)^    \$field = \$Kernel::Predict\([^\r\n]+\r?\n        \$Model\.Bias, \$Model\.Indices, \$Model\.Weights\)'
if ([regex]::Matches($raw,$predict).Count -ne 1) { throw 'Student field boundary changed.' }
$control = [regex]::Replace($raw,$predict,'    $field = $null').Replace('Field = $field','Context = $context; Tokens = $Tokens')
$entry = (Get-Command ConvertTo-StudentHeartInput -CommandType Function).ScriptBlock.Ast.Extent.Text
if ([regex]::Matches($entry,'\bInvoke-StudentHeart\b').Count -ne 1) { throw 'Student caller boundary changed.' }
. ([scriptblock]::Create($control.Replace('function Invoke-StudentHeart','function Invoke-HeartControlProbe')))
. ([scriptblock]::Create($entry.Replace('Invoke-StudentHeart','Invoke-HeartControlProbe').Replace('function ConvertTo-StudentHeartInput','function ConvertTo-HeartControlProbe')))

$pkg = [Reflection.Assembly]::LoadFile((Resolve-Path -LiteralPath $HeartPackage).Path)
$kernel = [Reflection.Assembly]::Load((Read-HeartResource $pkg 'StudentProsody.dll')).GetType('StudentAcousticField',$true)
$model = Open-StudentHeart $pkg
if ($model.Calibration) { throw 'Expected uncalibrated Student.' }
$frontend = Open-StudentPronunciation $pkg
$reductionKernel = [Reflection.Assembly]::LoadFile((Resolve-Path -LiteralPath $KernelAssembly).Path).GetType('HeartDecoderReduction',$true)
$stock = New-Module -ArgumentList "$repo/tools/Invoke-KokoroPrecomputedDecoder.ps1",$InputRepository,$Renderer,
    "$repo/build/heart-decoder-reduction","$PSScriptRoot/HeartDecoderReduction.Operations.ps1",$reductionKernel -ScriptBlock {
    param($entry,$inputs,$renderer,$output,$operations,$reductionKernel)
    . $entry -Mode Library -InputRepository $inputs -CompiledAssembly $renderer -OutputDirectory $output -Threads 4 -Seed 17
    . $operations
}

$planTable = [ordered]@{
    'exact'=@{}
    'exact-legacy-pool'=@{LegacyPool=$true}
    'donor'=@{Norm='Donor'}
    'final-donor'=@{Norm='Donor';NormBlocks=@('decode.3')}
    'shared-variance'=@{Norm='SharedVariance'}
    'linear'=@{NoActivation=$true}
    'donor-linear'=@{Norm='Donor';NoActivation=$true}
    'no-shortcut'=@{NoShortcut=$true}
    'final-shortcut-only'=@{ShortcutOnly=$true}
    'nearest'=@{Nearest=$true}
    'center-final'=@{Center='Final'}
    'center-final-first'=@{CenterSites=@('decode.3.conv1')}
    'center-final-second'=@{CenterSites=@('decode.3.conv2')}
    'center-final-nearest'=@{Center='Final';Nearest=$true}
    'center-all'=@{Center='All'}
    'skip-early'=@{Skip=@('decode.0')}
    'skip-middle'=@{Skip=@('decode.1')}
    'skip-late'=@{Skip=@('decode.2')}
    'skip-early-middle'=@{Skip=@('decode.0','decode.1')}
    'skip-middle-late'=@{Skip=@('decode.1','decode.2')}
    'skip-early-late'=@{Skip=@('decode.0','decode.2')}
    'skip-decode-stack'=@{Skip=@('decode.0','decode.1','decode.2')}
}
foreach ($block in 'encode','decode.0','decode.1','decode.2') {
    $planTable.Add("center-$block",@{CenterSites=@("$block.conv1","$block.conv2")})
}
foreach ($slot in 'norm1','norm2') {
    $planTable.Add("linear-final-$slot",@{LinearSites=@("decode.3.$slot")})
}
foreach ($blocks in @(
    ,@('encode','decode.0')
    ,@('encode','decode.1')
    ,@('decode.0','decode.1')
    ,@('encode','decode.0','decode.1')
)) {
    $name = "center-$($blocks -join '+')"
    $planTable.Add($name,@{CenterSites=@(foreach ($block in $blocks) { "$block.conv1"; "$block.conv2" })})
}
if ($CombineEarly -and !$MeasuredRanking) {
    $keep = @('exact','center-encode','center-decode.0','center-decode.1')
    foreach ($name in @($planTable.Keys)) {
        if ($name -cnotin $keep -and !$name.Contains('+')) { $planTable.Remove($name) }
    }
}
function Get-ProbeInput([string] $Text) {
    $controls = ConvertTo-HeartControlProbe $kernel $model $frontend $Text
    $textState = $reductionKernel::Text($controls.Context,$controls.Tokens.Length)
    [pscustomobject]@{Controls=$controls;TextState=$textState}
}
function Measure-ReductionPair([float[]] $Field, [float[]] $Reference) {
    $e = $reductionKernel::Error($Field,$Reference)
    [pscustomobject]@{RMSE=[Math]::Sqrt($e[0]+$e[1]);MeanMSE=$e[0];DifferenceMSE=$e[1];MaxError=$e[2]}
}
function Assert-SameVector($Original,$Probe,[string] $Label) {
    if ($Original.Length -ne $Probe.Length -or
        [Linq.Enumerable]::SequenceEqual[object]([object[]]$Original,[object[]]$Probe) -eq $false) { throw "Changed $Label." }
}

# Donor is a single pre-existing exploratory sentence, separate from evaluation.
$donorInput = Get-ProbeInput 'The red cup is here.'
$donor = & $stock {
    param($donorProbe)
    $req=$donorProbe.Controls
    $result=Invoke-OfflineDecoder ($align.Invoke($donorProbe.TextState,$req.Durations)) $req.F0 $req.N $req.Style -TokenDurations $req.Durations
    $rows=@{}
    foreach ($site in $result.Levels) {
        $rows[$site.Name] = [double[]]::new(2*$site.Channels)
        [Array]::Copy($site.Statistics,$rows[$site.Name],2*$site.Channels)
    }
    $rows
} $donorInput
$donor | Export-Clixml "$out/donor-levels.clixml"
$rows = [Collections.Generic.List[object]]::new()
$renders = [Collections.Generic.List[object]]::new()
if ([bool]$HeldoutCorpus -ne [bool]$MeasuredRanking) { throw 'Provide both held-out corpus and completed ranking.' }
$qualification = @(Import-Csv "$PSScriptRoot/HeartFieldQualification.csv")
if ($MeasuredRanking) {
    Get-FileHash -LiteralPath "$PSScriptRoot/SpeakerObservationPlan.csv",$MeasuredRanking | Export-Csv "$out/artifacts.csv" -Append
    $qualification = @(Import-Csv "$PSScriptRoot/SpeakerObservationPlan.csv" | Where-Object Split -CEQ 'withheld')
}
$stockText = @{}
if ($HeldoutCorpus) {
    $recipe = Read-SpeakerMetadata $HeldoutCorpus "$HeldoutCorpus/recipe.ref"
    if ($recipe.Value.HeartPackageSHA256 -cne (Get-FileHash $HeartPackage).Hash -or
        $recipe.Value.RendererSHA256 -cne (Get-FileHash $Renderer).Hash) { throw 'Held-out corpus recipe mismatch.' }
    $provenance = foreach ($pointer in Get-ChildItem -LiteralPath "$HeldoutCorpus/records" -Filter '*.ref' -File) {
        $record = Open-SpeakerObservation $HeldoutCorpus $pointer.BaseName
        if ($record.Request.Kind -cne 'Natural' -or $record.Request.ProsodyVoice -cne 'af_heart') { continue }
        $metaPath = "$HeldoutCorpus/metadata/$($record.Request.InputSHA256).json"
        if ((Get-FileHash -LiteralPath $metaPath).Hash -cne $record.Request.InputSHA256) { throw 'Held-out input digest mismatch.' }
        $meta = Get-Content -LiteralPath $metaPath -Raw | ConvertFrom-Json
        if ($meta.Case -cnotin $qualification.Case) { continue }
        $planRow = $qualification | Where-Object Case -CEQ $meta.Case
        if ($meta.OriginalText -cne $planRow.Text -or $meta.Split -cne 'withheld' -or
            $frontend.Pronounce.Invoke($meta.NormalizedText).KokoroPhones -cne $meta.Phonemes) { throw 'Held-out linguistic input mismatch.' }
        $tensor = $record.Tensors['context.text_encoder']
        $stockText.Add($meta.Case,(Read-SpeakerTensor $HeldoutCorpus $tensor))
        [pscustomobject]@{Case=$meta.Case; Observation=$record.Id; Input=$record.Request.InputSHA256; TextState=$tensor.SHA256}
    }
    if ($stockText.Count -ne $qualification.Count) { throw 'Missing held-out observations.' }
    $provenance | Export-Csv "$out/heldout-inputs.csv"
}
if (!$MeasuredRanking) {
foreach ($case in Import-Csv "$PSScriptRoot/HeartFieldQualification.csv") {
    $probe = Get-ProbeInput $case.Text
    $req = $probe.Controls
    $shipping = ConvertTo-StudentHeartInput $kernel $model $frontend $case.Text
    foreach ($key in 'Durations','F0','N','Style','Unsupported') { Assert-SameVector $shipping.$key $req.$key "$($case.Case) $key" }
    $kept = "$PriorEvidence/$($case.Case)"
    $paths = @('reference','baseline','decoder-student-text') | ForEach-Object { "$kept/student-$_.f32" }
    Get-FileHash -LiteralPath $paths | Export-Csv "$out/reference-inputs.csv" -Append
    $teacher = Read-StudentVector ([IO.File]::ReadAllBytes($paths[0]))
    $shippingRetained = Read-StudentVector ([IO.File]::ReadAllBytes($paths[1]))
    $recoveredRetained = Read-StudentVector ([IO.File]::ReadAllBytes($paths[2]))
    if (![Linq.Enumerable]::SequenceEqual[float]($shippingRetained,$shipping.Field)) { throw 'Student field differs from retained result.' }
    $result = & $stock {
        param($probe,$table,$donor,$runs,$retained)
        $req = $probe.Controls
        $aligned = $align.Invoke($probe.TextState,$req.Durations)
        $invoke = {
            param($arm)
            $profile.Clear()
            return ,(Invoke-OfflineDecoder $aligned $req.F0 $req.N $req.Style -TokenDurations $req.Durations -Reduction $arm).Features
        }
        [float[]]$reference = & $invoke $null
        if (![Linq.Enumerable]::SequenceEqual[float]($retained,$reference)) { throw 'Recovered same-input decoder differs from retained result.' }
        foreach ($name in @('recovered') + @($table.Keys)) {
            $arm = $null
            if ($name -cne 'recovered') {
                $arm = $table[$name].Clone()
                $arm.StyleProjection = @{}
                $arm.Donor = $donor
            }
            [float[]]$field = & $invoke $arm
            $elapsed = [double[]]::new($runs); $alloc = [long[]]::new($runs)
            $timer = [Diagnostics.Stopwatch]::new()
            for ($i=0; $i -lt $runs; $i++) {
                $before = [GC]::GetTotalAllocatedBytes($true)
                $timer.Restart()
                [float[]]$field = & $invoke $arm
                $timer.Stop()
                $elapsed[$i] = $timer.Elapsed.TotalMilliseconds
                $alloc[$i] = [GC]::GetTotalAllocatedBytes($true)-$before
            }
            [Array]::Sort($elapsed); [Array]::Sort($alloc)
            $weightBytes = [long]0; $macs = [long]0; $largestArrays = [long]0
            foreach ($op in $profile | Where-Object Kind -In 'DirectConvolution','Convolution','Polyphase') {
                $conv = $convolutionCache["decoder.module.$($op.Stage)"]
                $weightBytes += 4L * ($conv.Weights.Length+$conv.Bias.Length)
                $frames = $op.Frames
                $bytes = 4L * $conv.OutputChannels * $frames
                $products = $conv.Weights.Length * [long]$frames
                if ($op.Kind -ceq 'DirectConvolution') { $bytes += 4L*$conv.InputChannels*($frames+$conv.Kernel+6) }
                if ($op.Stage -ceq 'decode.3.pool') { $products = [long]$conv.InputChannels * (3 * ($frames / 2) - 1) }
                $macs += $products
                $largestArrays = [Math]::Max($largestArrays,$bytes)
            }
            $styleBytes = [long]0
            $sites = if ($null -eq $arm) { $adaInCache.Keys | Where-Object { $_ -match '^decoder\.module\.(encode|decode\.[0-3])\.norm[12]$' } }
                else { $arm.StyleProjection.Keys | ForEach-Object { "decoder.module.$_" } }
            foreach ($key in $sites) {
                $site = $adaInCache[$key]
                $weightBytes += 4L*($site.Fc.Length+$site.Bias.Length+$site.NormWeight.Length+$site.NormBias.Length)
                $styleBytes += 4L*$site.Bias.Length
            }
            $styleCacheBytes = if ($arm) { $styleBytes } else { 0 }
            [pscustomobject]@{Name=$name;Field=$field;Ms=$elapsed[[int][Math]::Floor($runs/2)];
                Allocated=$alloc[[int][Math]::Floor($runs/2)]; StyleBytes=$styleCacheBytes; FoldedBytes=$weightBytes;
                ConvProducts=$macs;LargestDirectArrays=$largestArrays}
        }
    } $probe $planTable $donor $Runs $recoveredRetained
    $studentTimes = for ($i=0; $i -lt $Runs; $i++) {
        $timer = [Diagnostics.Stopwatch]::StartNew()
        $null = $kernel::Predict($req.Tokens,$req.Durations,$req.Context,$req.F0,$req.N,$model.Mean,$model.Scale,$model.Bias,$model.Indices,$model.Weights)
        $timer.Elapsed.TotalMilliseconds
    }
    $studentCoefficients = 4L * ($model.Mean.Length+$model.Scale.Length+$model.Bias.Length+$model.Indices.Length+$model.Weights.Length)
    $arms = @([pscustomobject]@{Name='student';Field=$shipping.Field;Ms=($studentTimes | Sort-Object)[[int][Math]::Floor($Runs/2)];FoldedBytes=$studentCoefficients}) + $result
    $repeatFloor = [Math]::Sqrt($reductionKernel::Error([float[]]::new($recoveredRetained.Length),$recoveredRetained)[1])
    foreach ($variant in $arms) {
        $againstRecovered = Measure-ReductionPair $variant.Field $recoveredRetained
        $againstTeacher = Measure-ReductionPair $variant.Field $teacher
        if ($variant.Name -cin 'exact','exact-legacy-pool' -and $againstRecovered.MaxError -ne 0) {
            throw "Exact reduction drifted on $($case.Case): $($againstRecovered.MaxError)."
        }
        $rows.Add([pscustomobject]@{Case=$case.Case;Arm=$variant.Name;Ticks=$req.F0.Length;
            RecoveredRMSE=$againstRecovered.RMSE;RecoveredMax=$againstRecovered.MaxError;
            PairMeanMSE=$againstRecovered.MeanMSE;PairDifferenceMSE=$againstRecovered.DifferenceMSE;
            TeacherRMSE=$againstTeacher.RMSE;TeacherMeanMSE=$againstTeacher.MeanMSE;TeacherDifferenceMSE=$againstTeacher.DifferenceMSE;
            RepeatedPairRMSEFloor=$repeatFloor; AlignedFieldMs=$variant.Ms;ManagedAllocatedBytes=$variant.Allocated;
            StyleProjectionBytes=$variant.StyleBytes;FoldedCoefficientBytes=$variant.FoldedBytes;
            NominalConvProducts=$variant.ConvProducts;LargestConvOutputAndDirectPadBytes=$variant.LargestDirectArrays})
    }
    $rows | Export-Csv "$out/metrics.csv"
    "Measured $($case.Case) ($($req.F0.Length) ticks)."
}

# Require a material improvement on every utterance. Rank by coefficient size,
# then by the minimum gain, so transient host timing cannot select between equal sizes.
$cases = @($rows | Where-Object Arm -CEQ 'student')
$ranking = foreach ($name in $planTable.Keys) {
    $worst = 0.0; $minGain = 1.0
    foreach ($base in $cases) {
        $value = $rows | Where-Object { $_.Case -ceq $base.Case -and $_.Arm -ceq $name }
        $worst = [Math]::Max($worst,$value.AlignedFieldMs/$base.AlignedFieldMs)
        $minGain = [Math]::Min($minGain,1-$value.TeacherRMSE/$base.TeacherRMSE)
    }
    $bytes = ($rows | Where-Object Arm -CEQ $name | Select-Object -First 1).FoldedCoefficientBytes
    [pscustomobject]@{Arm=$name;MinimumTeacherGain=$minGain;WorstStudentTimeRatio=$worst;FoldedCoefficientBytes=$bytes;Qualified=$minGain -ge 0.20}
}
$ranked = $ranking | Sort-Object FoldedCoefficientBytes,@{Expression='MinimumTeacherGain';Descending=$true}
$ranked | Export-Csv "$out/ranking.csv"
$winner = $ranked | Where-Object Qualified | Select-Object -First 1
if (!$winner) { throw 'Exact control failed the retained quality comparison.' }
} else {
    $winner = Import-Csv -LiteralPath $MeasuredRanking | Where-Object Qualified -CEQ 'True' |
        Sort-Object @{Expression={ [long]$_.FoldedCoefficientBytes }},@{Expression={ [double]$_.MinimumTeacherGain };Descending=$true} | Select-Object -First 1
    if (!$winner -or $winner.Arm -cnotin $planTable.Keys) { throw 'No executable arm in the measured ranking.' }
}
foreach ($case in $qualification) {
    foreach ($name in @('student','recovered','exact',$winner.Arm) | Select-Object -Unique) {
        $timer = [Diagnostics.Stopwatch]::StartNew()
        $req = $null; $probe = $null
        if ($name -ceq 'student') { $req = ConvertTo-StudentHeartInput $kernel $model $frontend $case.Text }
        else { $probe = Get-ProbeInput $case.Text; $req = $probe.Controls }
        $arm = $null
        if ($name -cin $planTable.Keys) { $arm = $planTable[$name].Clone(); $arm.StyleProjection=@{}; $arm.Donor=$donor }
        $wave = & $stock {
            param($req,$probe,$arm,$path,$timer)
            $profile.Clear()
            $field = $null
            if ($null -ne $probe) {
                $field = (Invoke-OfflineDecoder ($align.Invoke($probe.TextState,$req.Durations)) $req.F0 $req.N $req.Style -TokenDurations $req.Durations -Reduction $arm).Features
            } else { $field = $req.Field }
            $frontMs = $timer.Elapsed.TotalMilliseconds
            $draw = New-OfflineDraws ($req.F0.Length*300)
            $pcm = Invoke-OfflineGenerator $field $req.Style $req.F0 $draw.Uniform $draw.Harmonic $draw.Extra
            $timer.Stop()
            if ($pcm.Length -ne $req.F0.Length*300) { throw 'Generator sample extent differs.' }
            $raw = [byte[]]::new(4 * $field.Length)
            [Buffer]::BlockCopy($field,0,$raw,0,$raw.Length)
            [IO.File]::WriteAllBytes([IO.Path]::ChangeExtension($path,'.f32'),$raw)
            Write-OfflineWave $path $pcm
            [pscustomobject]@{FrontMs=$frontMs;Samples=$pcm.Length;Path=$path}
        } $req $probe $arm "$out/$($case.Case)-$name.wav" $timer
        $renders.Add([pscustomobject]@{Case=$case.Case;Arm=$name;Samples=$wave.Samples;FrontMs=$wave.FrontMs;
            TextToPcmMs=$timer.Elapsed.TotalMilliseconds;SHA256=(Get-FileHash -LiteralPath $wave.Path).Hash;Path=$wave.Path})
    }
    $exact = $renders | Where-Object { $_.Case -ceq $case.Case -and $_.Arm -ceq 'exact' }
    $reference = $renders | Where-Object { $_.Case -ceq $case.Case -and $_.Arm -ceq 'recovered' }
    $exactField = (Get-FileHash ([IO.Path]::ChangeExtension($exact.Path,'.f32'))).Hash
    $referenceField = (Get-FileHash ([IO.Path]::ChangeExtension($reference.Path,'.f32'))).Hash
    if ($exactField -cne $referenceField -or $exact.SHA256 -cne $reference.SHA256) {
        throw 'End-to-end recovered WAV identity differs.'
    }
    if (!$HeldoutCorpus -and ($referenceField -cne (Get-FileHash "$PriorEvidence/$($case.Case)/student-decoder-student-text.f32").Hash -or
        $reference.SHA256 -cne (Get-FileHash "$PriorEvidence/$($case.Case)/student-decoder-student-text.wav").Hash)) { throw 'Retained reference identity differs.' }
    if ($HeldoutCorpus) {
        $req = (Get-ProbeInput $case.Text).Controls
        $teacher = & $stock {
            param($text,$req)
            return ,(Invoke-OfflineDecoder ($align.Invoke($text,$req.Durations)) $req.F0 $req.N $req.Style -TokenDurations $req.Durations).Features
        } $stockText[$case.Case] $req
        foreach ($witness in $renders | Where-Object Case -CEQ $case.Case) {
            $field = Read-StudentVector ([IO.File]::ReadAllBytes([IO.Path]::ChangeExtension($witness.Path,'.f32')))
            $measure = Measure-ReductionPair $field $teacher
            $rows.Add([pscustomobject]@{Case=$case.Case;Arm=$witness.Arm;Ticks=$req.F0.Length;TeacherRMSE=$measure.RMSE;
                TeacherMeanMSE=$measure.MeanMSE;TeacherDifferenceMSE=$measure.DifferenceMSE})
        }
        $rows | Export-Csv "$out/heldout-metrics.csv"
    }
    $renders | Export-Csv "$out/render.csv"
    "Rendered $($case.Case)."
}
Remove-Module $stock
