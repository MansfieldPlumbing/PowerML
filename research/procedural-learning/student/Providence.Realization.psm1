#requires -Version 7.7
# Realize source declarations through PSC and describe the result to Providence. PSC supplies the
# contract, with its identity and revision, and the image. This module compares the two and keeps
# the image by its digest. Nothing here compiles, and nothing here grants a supplier authority.
using module ./Providence.Field.psm1

# Read every class of one source file as a unit. Each needs [PscDefinitionRevision(...)].
function New-ProvidenceRealization {
    param(
        [Parameter(Mandatory)][string] $SourcePath,
        [Parameter(Mandatory)][string] $Compiler,
        # A PSC runtime of the same compiler revision. BuildRuntime makes it when it is absent.
        [Parameter(Mandatory)][string] $RuntimeDirectory,
        # Images are kept here as <digest>.dll.
        [Parameter(Mandatory)][string] $Directory
    )
    $ErrorActionPreference = 'Stop'
    $file = (Resolve-Path -LiteralPath $SourcePath).Path
    $compilerPath = (Resolve-Path -LiteralPath $Compiler).Path
    $images = [IO.Directory]::CreateDirectory($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Directory)).FullName
    $digest = (Get-FileHash -LiteralPath $file).Hash
    if (!(Test-Path -LiteralPath $RuntimeDirectory)) { $null = & $compilerPath -Mode BuildRuntime -RuntimeDirectory $RuntimeDirectory }
    $api = & $compilerPath
    try {
        $project = $api.EnterProject($file)
        # OpenRuntime refuses a runtime that another compiler revision made.
        $runtime = $api.OpenRuntime((Resolve-Path -LiteralPath $RuntimeDirectory).Path)
        try {
            $units = @($project.Units | Where-Object Kind -CEQ 'class')
            $contracts = $runtime.Contracts($project, $units)
            $supplier = $project.CompilerDigest
            $entries = foreach ($contract in $contracts) {
                if ($contract.IsEnum -or $contract.BaseTypes.Length) { throw "$($contract.Name) is an enum or inherits. Neither is admitted." }
                if (!$contract.SemanticIdentity) { throw "$($contract.Name) declares no definition and revision identity." }
                $entry = [ProvidenceRealization]@{
                    Name = $contract.Name; Supplier = $supplier; Source = $digest
                    Semantic = [guid]::new([byte[]]$contract.SemanticIdentity); Revision = [guid]::new([byte[]]$contract.RevisionIdentity)
                }
                if ($contract.PredecessorRevisionIdentity) { $entry.Predecessor = [guid]::new([byte[]]$contract.PredecessorRevisionIdentity) }
                $lines = [Collections.Generic.List[string]]::new()
                foreach ($member in $contract.Members) {
                    if ($member.Constructor) { throw "$($contract.Name) declares a constructor, which is not admitted." }
                    $prefix = if ($member.Static) { 'static ' } else { '' }
                    $result = if ($member.Operation -and $member.ResultType -eq 'void') { 'System.Void' } else { Get-ContractTypeName $member.ResultReference }
                    if ($member.Operation) {
                        $arguments = foreach ($reference in $member.ParameterReferences) { Get-ContractTypeName $reference }
                        $lines.Add("$prefix$result $($member.Name)($($arguments -join ','))")
                    } else { $lines.Add("$prefix$result $($member.Name)") }
                }
                $lines.Sort([StringComparer]::Ordinal)
                $entry.Surface = $lines.ToArray()
                $entry
            }
        } finally { $runtime.Close() }
    } finally { $api.CloseSession() }
    if ($supplier -cne (Get-FileHash -LiteralPath $compilerPath).Hash) { throw 'The compiler changed while it was read.' }
    $tokens = $null
    $errors = $null
    $ast = [Management.Automation.Language.Parser]::ParseFile($file, [ref]$tokens, [ref]$errors)
    # PowerShell cannot resolve PSC's revision attribute. Any other finding is a fault in the source.
    $faults = @($errors | Where-Object { $_.ErrorId -cne 'CustomAttributeTypeNotFound' -or $_.Extent.Text -cne 'PscDefinitionRevision' })
    if ($faults.Count) { throw $faults[0] }
    $temporary = [IO.Directory]::CreateDirectory([IO.Path]::Join($images, [guid]::NewGuid().ToString('N'))).FullName
    $built = [IO.Path]::Join($temporary, [IO.Path]::GetFileNameWithoutExtension($file) + '.dll')
    $null = & $compilerPath -SourceAst $ast -ClassName $entries[-1].Name -DeclarationsOnly -OutputPath $built -Deterministic
    if ((Get-FileHash -LiteralPath $file).Hash -cne $digest) { throw 'The source changed while it was compiled.' }
    $artifact = (Get-FileHash -LiteralPath $built).Hash
    $kept = [IO.Path]::Join($images, "$artifact.dll")
    if (!(Test-Path -LiteralPath $kept)) { [IO.File]::Move($built, $kept) } else { [IO.File]::Delete($built) }
    [IO.Directory]::Delete($temporary)
    foreach ($entry in $entries) { $entry.Artifact = $artifact }
    return $entries
}

# Spell a contract reference as reflection spells the type that realizes it.
function Get-ContractTypeName($Reference) {
    switch ([string]$Reference.Kind) {
        'Source' { return $Reference.Definition.Name }
        'Clr' { return [type]::GetType($Reference.ClrIdentity, $true).ToString() }
        'Array' { return (Get-ContractTypeName $Reference.Element) + '[' + (',' * ($Reference.Rank - 1)) + ']' }
        default { return [type]::GetType($Reference.ClrIdentity, $true).ToString() }
    }
}

# Admit a unit, realizing it only when the field does not already hold this exact source.
function Add-ProvidenceRealization {
    param(
        [Parameter(Mandatory)] $Field,
        [Parameter(Mandatory)][string] $SourcePath,
        [Parameter(Mandatory)][string] $Compiler,
        [Parameter(Mandatory)][string] $RuntimeDirectory,
        [Parameter(Mandatory)][string] $Directory
    )
    $digest = (Get-FileHash -LiteralPath $SourcePath).Hash
    $unit = @($Field.Realizations.Values | Where-Object { $_.Source -ceq $digest -and $_.Type })
    if (!$unit) {
        $unit = @(New-ProvidenceRealization $SourcePath $Compiler $RuntimeDirectory $Directory)
        $Field.Admit($unit, [IO.Path]::Join($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Directory), $unit[0].Artifact + '.dll'))
    }
    return $unit
}
Export-ModuleMember -Function New-ProvidenceRealization, Add-ProvidenceRealization
