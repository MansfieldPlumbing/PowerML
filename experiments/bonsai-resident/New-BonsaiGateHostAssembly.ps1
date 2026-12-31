#requires -Version 7.4
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Psc,[Parameter(Mandatory)][string]$OutputPath)
$ErrorActionPreference='Stop'
$root=(Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$types=@(
    @{Path=(Join-Path $root 'PowerML.ps1');Names=@('BonsaiGateQuantization','BonsaiGateResidentPayload')},
    @{Path=(Join-Path $PSScriptRoot 'Bonsai.GateProjectionMath.ps1');Names=@('BonsaiGateProjectionResult','BonsaiGateProjectionMath')}
)
$declarations=[Collections.Generic.List[string]]::new()
foreach($source in $types){
    $tokens=$null; $errors=$null
    $ast=[Management.Automation.Language.Parser]::ParseFile($source.Path,[ref]$tokens,[ref]$errors)
    if($errors.Count){throw $errors[0].Message}
    foreach($name in $source.Names){
        $type=$ast.Find({param($node) $node -is [Management.Automation.Language.TypeDefinitionAst] -and $node.Name -ceq $name},$false)
        if(!$type){throw "Missing typed declaration $name."}
        $declarations.Add($type.Extent.Text)
    }
}
$tokens=$null; $errors=$null
$source=[Management.Automation.Language.Parser]::ParseInput(($declarations -join "`n"),[ref]$tokens,[ref]$errors)
if($errors.Count){throw $errors[0].Message}
& $Psc -Mode Compile -SourceAst $source -ClassName BonsaiGateResidentPayload `
    -ClassNames @('BonsaiGateQuantization','BonsaiGateResidentPayload','BonsaiGateProjectionResult','BonsaiGateProjectionMath') `
    -DeclarationsOnly -Deterministic -OutputPath $OutputPath | Out-Null
if(!(Test-Path -LiteralPath $OutputPath)){throw 'PSC did not emit the gate host assembly.'}
