#requires -Version 7.7
<#
.SYNOPSIS
Inspect Student through PSC's retained STS runtime and compile its FP32 operations.
.EXAMPLE
./student/Build-StudentAcousticField.ps1 -Compiler C:/Dev/PSC/PSC.ps1 -RuntimeDirectory build/sts -OutputPath build/Student.dll
#>
param(
    [Parameter(Mandatory)][string] $Compiler,
    [Parameter(Mandatory)][string] $RuntimeDirectory,
    [Parameter(Mandatory)][string] $OutputPath,
    # StudentTiming is the timing candidate's kernel, StudentFieldSplit the baseline voice's field, StudentWordParts the words built from parts, StudentLearner the reading rules, StudentSmallDecoder and StudentTextOperation the small decoder, StudentGeneratorStyle the Hexagon generator's coefficients.
    [ValidateSet('StudentAcousticField', 'StudentTiming', 'StudentFieldSplit', 'StudentWordParts', 'StudentLearner', 'StudentSmallDecoder', 'StudentTextOperation', 'StudentGeneratorStyle', 'StudentMelody', 'StudentCurves', 'StudentSpeller', 'StudentDiscovery')][string] $ClassName = 'StudentAcousticField'
)
$ErrorActionPreference = 'Stop'
$compilerPath = (Resolve-Path -LiteralPath $Compiler).Path
$source = Join-Path $PSScriptRoot '../PowerML.ps1'
$runtimePath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($RuntimeDirectory)
$destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputPath)
if (Test-Path -LiteralPath $destination) { throw "Output already exists at $destination" }
if (!(Test-Path -LiteralPath $runtimePath)) {
    & $compilerPath -Mode BuildRuntime -RuntimeDirectory $runtimePath | Out-Null
}
$api = & $compilerPath
try {
    $project = $api.EnterProject($source)
    $runtime = $api.OpenRuntime($runtimePath)
    try {
        $unit = $api.SelectUnit($ClassName)
        $contracts = $runtime.Contracts($project, @($unit))
        $contracts.Members | Select-Object Name, ParameterNames
        # PSC emits every class in a source file, so compile the declaration that was inspected.
        $declaration = $unit.Ast.Extent.Text
        if ($ClassName -ceq 'StudentLearner') { $declaration = $api.SelectUnit('StudentRule').Ast.Extent.Text + "`n" + $declaration }
        if ($ClassName -ceq 'StudentSpeller') { $declaration = $api.SelectUnit('StudentSpelling').Ast.Extent.Text + "`n" + $declaration }
        $beside = @{ StudentTextOperation = 'StudentTextPart'; StudentSmallDecoder = 'StudentPlayPart'; StudentCurves = 'StudentSpoken', 'StudentMotion', 'StudentKinds', 'StudentBreathing', 'StudentTurn', 'StudentFrame', 'StudentTurns', 'StudentContexts', 'StudentCommaFinder' }[$ClassName]
        foreach ($other in $beside) { $declaration = $declaration + "`n" + $api.SelectUnit($other).Ast.Extent.Text }
        if ($ClassName -ceq 'StudentWordParts') { $declaration = (@('StudentWordPiece', 'StudentWord' | ForEach-Object { $api.SelectUnit($_).Ast.Extent.Text }) + $declaration) -join "`n" }
    } finally { $runtime.Close() }
} finally { $api.CloseSession() }
$tokens = $null
$errors = $null
$ast = [Management.Automation.Language.Parser]::ParseInput($declaration, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw $errors[0] }
& $compilerPath -SourceAst $ast -ClassName $ClassName -DeclarationsOnly -OutputPath $destination -Deterministic
