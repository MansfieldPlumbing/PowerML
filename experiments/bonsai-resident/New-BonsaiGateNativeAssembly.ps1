#requires -Version 7.4
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Psc,[Parameter(Mandatory)][string]$FacultyDirectory,
      [Parameter(Mandatory)][string]$OutputDirectory)
$ErrorActionPreference='Stop'
$root=(Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
foreach($name in 'NativeEncoding','ElfEncoding','Hexagon','HexagonExecution'){
    [void][Reflection.Assembly]::LoadFrom((Join-Path $FacultyDirectory "$name.dll"))
}
$tokens=$null;$errors=$null
$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'PowerML.ps1'),[ref]$tokens,[ref]$errors)
if($errors.Count){throw $errors[0].Message}
$parts=[Collections.Generic.List[string]]::new()
foreach($name in 'BonsaiGateNativePlan','BonsaiGateNativeLibrary'){
    $node=$ast.Find({param($n) $n -is [Management.Automation.Language.TypeDefinitionAst] -and $n.Name -ceq $name},$false)
    if(!$node){throw "Missing canonical type $name."};$parts.Add($node.Extent.Text)
}
foreach($name in 'New-BonsaiGateRescaleSteps','New-BonsaiGateUnpackSteps','New-BonsaiGateCall','Add-BonsaiGateCopy',
        'New-BonsaiGateMark','New-BonsaiGateResidentPlan','New-BonsaiGateResidentLibrary'){
    $node=$ast.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq $name},$false)
    if(!$node){throw "Missing canonical function $name."};$parts.Add($node.Extent.Text)
}
[void][IO.Directory]::CreateDirectory($OutputDirectory)
$source=Join-Path $OutputDirectory 'BonsaiGateNative.ps1'
[IO.File]::WriteAllText($source,($parts -join "`n"))
$assembly=Join-Path $OutputDirectory 'BonsaiGateNative.dll'
& $Psc -Mode Compile -SourcePath $source -ClassName BonsaiGateNativePlan -Deterministic -OutputPath $assembly | Out-Null
if(!(Test-Path -LiteralPath $assembly)){throw 'PSC did not emit the native builder.'}
$assembly
