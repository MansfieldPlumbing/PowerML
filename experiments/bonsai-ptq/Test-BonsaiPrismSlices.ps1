#requires -Version 7.7
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ArtifactPath,
    [Parameter(Mandatory)][string]$ManifestPath,
    [Parameter(Mandatory)][string]$ReferenceDirectory,
    [Parameter(Mandatory)][string]$PscFacultyDirectory
)
$ErrorActionPreference = 'Stop'
foreach ($name in 'HandleTable', 'ScriptType', 'Sha256', 'ByteSource', 'Tensor', 'Json', 'Safetensors') {
    $null = [Reflection.Assembly]::LoadFrom([IO.Path]::Combine($PscFacultyDirectory, "$name.dll"))
}
$mapping = @{
    'input_layernorm' = 'attn_norm'; 'post_attention_layernorm' = 'post_attention_norm'
    'mlp.gate_proj' = 'ffn_gate'; 'mlp.up_proj' = 'ffn_up'; 'mlp.down_proj' = 'ffn_down'
    'linear_attn.in_proj_qkv' = 'attn_qkv'; 'linear_attn.in_proj_z' = 'attn_gate'
    'linear_attn.in_proj_a' = 'ssm_alpha'; 'linear_attn.in_proj_b' = 'ssm_beta'
    'linear_attn.out_proj' = 'ssm_out'; 'linear_attn.norm' = 'ssm_norm'
    'linear_attn.conv1d' = 'ssm_conv1d'
}
function Get-PrismSliceHash([byte[]]$payload) {
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($payload))
}
function Get-PrismSourceRow([int]$Row, [int]$Unit) {
    return [int](([Math]::Floor($Row / (3 * $Unit)) * $Unit) +
        (([Math]::Floor($Row / $Unit) % 3) * 16 * $Unit) + ($Row % $Unit))
}
function Convert-PrismRowOrder([byte[]]$payload, [string]$tensorKind, [int]$Rows) {
    $unit = 0; $prefix = 0
    switch -Exact ($tensorKind) {
        'attn_qkv' { $unit = 128; $prefix = 4096 }
        'attn_gate' { $unit = 128 }
        'ssm_alpha' { $unit = 1 }
        'ssm_beta' { $unit = 1 }
        'ssm_a' { $unit = 1 }
        'ssm_dt.bias' { $unit = 1 }
        'ssm_conv1d' { $unit = 128; $prefix = 4096 }
    }
    if ($unit -eq 0) { return ,$payload }
    if ($Rows -le 0 -or $payload.Length % $Rows -ne 0 -or $Rows - $prefix -ne 48 * $unit) {
        throw 'Unexpected row permutation shape.'
    }
    [int]$rowBytes = $payload.Length / $Rows
    $result = [byte[]]::new($payload.Length)
    if ($prefix -gt 0) { [Buffer]::BlockCopy($payload, 0, $result, 0, $prefix * $rowBytes) }
    for ($row = $prefix; $row -lt $Rows; $row++) {
        $sourceRow = $prefix + (Get-PrismSourceRow ($row - $prefix) $unit)
        [Buffer]::BlockCopy($payload, ($sourceRow * $rowBytes), $result, ($row * $rowBytes), $rowBytes)
    }
    return ,$result
}
$manifest = Import-PowerShellDataFile -LiteralPath $ManifestPath
if ($manifest.Tensors.Count -ne 32) { throw 'Expected the pinned 32-slice manifest.' }
$artifact = [Safetensors]::Open([IO.Path]::GetFullPath($ArtifactPath))
$results = [Collections.Generic.List[object]]::new()
try {
    if ($artifact.Faults.Count -ne 0) { throw 'The artifact has a malformed header.' }
    foreach ($entry in $manifest.Tensors) {
        $referencePath = [IO.Path]::Combine($ReferenceDirectory, $entry.File)
        $expected = [IO.File]::ReadAllBytes($referencePath)
        if ($expected.Length -ne $entry.Bytes -or (Get-PrismSliceHash $expected) -cne $entry.SHA256) {
            throw 'A reference slice does not match its pinned manifest.'
        }
        $prefix = 'language_model.model.layers.0.'
        if (!$entry.Name.StartsWith($prefix, [StringComparison]::Ordinal)) { throw 'Unexpected reference name.' }
        $suffix = $entry.Name.Substring($prefix.Length)
        $transform = 'identity'; $stem = ''; $part = ''
        if ($suffix -ceq 'linear_attn.A_log') { $stem = 'ssm_a'; $part = ''; $transform = 'row-order+log-negative' }
        elseif ($suffix -ceq 'linear_attn.dt_bias') { $stem = 'ssm_dt.bias'; $part = '' }
        else {
            $split = $suffix.LastIndexOf('.')
            if ($split -lt 0) { throw 'Unexpected reference name.' }
            $base = $suffix.Substring(0, $split); $part = $suffix.Substring($split + 1)
            if (!$mapping.ContainsKey($base)) { throw "Unmapped reference name $suffix" }
            $stem = $mapping[$base]
        }
        if ($part -ceq 'signs') {
            $tensorName = 'prism.hadamard.signs.' + [string]$entry.Shape[0]
        } elseif ($part -eq '') { $tensorName = 'blk.0.' + $stem }
        elseif ($part -in 'weight', 'scales', 'biases') {
            $tensorName = 'blk.0.' + $stem + '.' + $(if ($part -eq 'weight') { 'weight' } else { $part })
        } else { throw 'Unexpected reference tensor component.' }
        $tensor = $artifact.Find($tensorName)
        if ($null -eq $tensor -or $tensor.Length -ne $entry.Bytes -or $tensor.Element.Name -cne $entry.DType) {
            throw "Missing or incompatible artifact tensor $tensorName"
        }
        $shape = $entry.Shape
        if ($stem -ceq 'ssm_conv1d') { $shape = @($shape[0], $shape[1]) }
        if (($tensor.Dimensions -join ',') -cne ($shape -join ',')) { throw "Incompatible artifact shape $tensorName" }
        if ($part -cne 'signs' -and $stem -in 'attn_qkv','attn_gate','ssm_alpha','ssm_beta','ssm_dt.bias','ssm_conv1d') { $transform = 'row-order' }
        $actual = $tensor.Bytes(0, [int]$tensor.Length)
        if ($part -cne 'signs') {
            $actual = Convert-PrismRowOrder $actual $stem ([int]$entry.Shape[0])
            if ($stem -eq 'ssm_a') {
                for ($i = 0; $i -lt $actual.Length; $i += 4) {
                    [single]$value = [BitConverter]::ToSingle($actual, $i)
                    if ($value -ge 0) { throw 'An SSM A value is not negative.' }
                    $logBytes = [BitConverter]::GetBytes([single][Math]::Log(-[double]$value))
                    [Buffer]::BlockCopy($logBytes, 0, $actual, $i, 4)
                }
            }
        }
        $same = (Get-PrismSliceHash $actual) -ceq $entry.SHA256
        $results.Add([pscustomobject]@{ Name = $entry.Name; Bytes = $entry.Bytes; Transform = $transform; Exact = $same })
    }
} finally { $artifact.Close() }
$results
if (@($results | Where-Object { !$_.Exact }).Count -ne 0) { throw 'One or more pinned slices differ.' }
