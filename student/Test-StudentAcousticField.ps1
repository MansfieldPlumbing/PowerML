#requires -Version 7.7
param(

    [Parameter(Mandatory)][string] $PackagePath,
    [Parameter(Mandatory)][string] $Baseline
)
$ErrorActionPreference = 'Stop'

. "$PSScriptRoot/../PowerML.ps1"
$package = [Reflection.Assembly]::LoadFrom((Resolve-Path $PackagePath).Path)
$kernel = [Reflection.Assembly]::Load((Read-HeartResource $package 'StudentProsody.dll')).GetType('StudentAcousticField', $true)
$model = Open-StudentHeart $package
$frontend = Open-StudentPronunciation $package
$expandedDuration = $model.Duration
$expandedMotion = $model.Motion
$previousDuration = Read-StudentProsodyTable ([IO.File]::OpenRead((Resolve-Path "$Baseline/Native-Prosody/results/fold1-duration.fpr").Path)) 1
$previousMotion = Read-StudentProsodyTable ([IO.File]::OpenRead((Resolve-Path "$Baseline/Native-Prosody/results/fold1-motion.fpr").Path)) 2
$expandedIndex = $model.Index
$previousIndex = New-StudentIndex $model.Context $previousDuration $previousMotion
$acquisition = (Resolve-Path "$Baseline/Kokoroku-Acquisition").Path
$cases = @(Import-Csv "$acquisition/audition/timing.csv" | Where-Object Arm -in previous,expanded)
if ($cases.Count -ne 6) { throw 'Expected six audition cases.' }
foreach ($case in $cases) {
    if ($case.Arm -eq 'previous') {
        $model.Duration = $previousDuration
        $model.Index = $previousIndex
        $model.Motion = $previousMotion
    } else {
        $model.Duration = $expandedDuration
        $model.Index = $expandedIndex
        $model.Motion = $expandedMotion
    }
    $result = ConvertTo-StudentHeartInput $kernel $model $frontend $case.Text
    if ($result.Status -cne $case.Status -or $result.Unsupported.Count -ne [int]$case.Unsupported) {
        throw "Support mismatch for $($case.Id) $($case.Arm)"
    }
    $folder = "$acquisition/audition/$($case.Id)/$($case.Arm)"
    foreach ($file in 'Durations.i32','F0.f32','N.f32','Field.f32','Style.f32') {
        $tensor = $result.($file.Split('.')[0])
        $bytes = [byte[]]::new($tensor.Length * 4)
        [Buffer]::BlockCopy($tensor, 0, $bytes, 0, $bytes.Length)
        if (![Linq.Enumerable]::SequenceEqual[byte]($bytes, [IO.File]::ReadAllBytes("$folder/$file"))) {
            throw "Tensor mismatch in $folder/$file"
        }
    }
    "PASS $($case.Arm) $($case.Text) $($result.F0.Length) ticks, $($result.Unsupported.Count) unsupported"
}
