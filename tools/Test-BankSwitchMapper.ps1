#requires -Version 7.7
<#
.SYNOPSIS
Checks the logical bank mapping contract using small host-only synthetic data.
.DESCRIPTION
This is an isolated contract test. It neither accesses a device nor establishes
HMX execution, DMA mapping, residency, or physical capacity.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

class SyntheticWeightBacking {
    [long] $Handle
    [long] $ByteLength

    SyntheticWeightBacking([long] $handle, [long] $byteLength) {
        if ($handle -lt 0 -or $byteLength -le 0) { throw 'Invalid backing handle or length.' }
        $this.Handle = $handle
        $this.ByteLength = $byteLength
    }
}

class SyntheticWeightLease {
    [int] $LogicalId
    [SyntheticWeightBacking] $Backing
    [long] $Offset
    [long] $Length

    SyntheticWeightLease([int] $logicalId, [SyntheticWeightBacking] $backing, [long] $offset, [long] $length) {
        $this.LogicalId = $logicalId
        $this.Backing = $backing
        $this.Offset = $offset
        $this.Length = $length
    }
}

class SyntheticWeightMapper {
    hidden [SyntheticWeightBacking[]] $Bindings
    hidden [SyntheticWeightLease[]] $Active

    SyntheticWeightMapper([int] $logicalCount, [int] $maxInvocations) {
        if ($logicalCount -le 0 -or $maxInvocations -le 0) { throw 'Invalid mapper capacity.' }
        $this.Bindings = [SyntheticWeightBacking[]]::new($logicalCount)
        $this.Active = [SyntheticWeightLease[]]::new($maxInvocations)
    }

    [void] Bind([int] $logicalId, [SyntheticWeightBacking] $backing) {
        if ($logicalId -lt 0 -or $logicalId -ge $this.Bindings.Length -or $null -eq $backing) { throw 'Invalid logical bank or backing.' }
        foreach ($lease in $this.Active) {
            if ($null -ne $lease -and $lease.LogicalId -eq $logicalId) { throw 'Cannot rebind a bank with an active invocation.' }
        }
        $this.Bindings[$logicalId] = $backing
    }

    [SyntheticWeightLease] Acquire([int] $logicalId, [long] $offset, [long] $length) {
        if ($logicalId -lt 0 -or $logicalId -ge $this.Bindings.Length -or $null -eq $this.Bindings[$logicalId]) { throw 'Unknown logical bank.' }
        [SyntheticWeightBacking] $backing = $this.Bindings[$logicalId]
        # Subtract before comparing so an overflowing offset + length is refused.
        if ($offset -lt 0 -or $length -le 0 -or $length -gt $backing.ByteLength -or $offset -gt $backing.ByteLength - $length) {
            throw 'Slice is outside the backing.'
        }
        for ([int] $slot = 0; $slot -lt $this.Active.Length; $slot++) {
            if ($null -eq $this.Active[$slot]) {
                [SyntheticWeightLease] $lease = [SyntheticWeightLease]::new($logicalId, $backing, $offset, $length)
                $this.Active[$slot] = $lease
                return $lease
            }
        }
        throw 'No free invocation slot.'
    }

    [void] Release([SyntheticWeightLease] $lease) {
        if ($null -ne $lease) {
            for ([int] $slot = 0; $slot -lt $this.Active.Length; $slot++) {
                if ($this.Active[$slot] -eq $lease) {
                    $this.Active[$slot] = $null
                    return
                }
            }
        }
        throw 'Lease is not active in this mapper.'
    }
}

function Assert-BankMapperCase([string] $Name, [bool] $Condition) {
    if (!$Condition) { throw "FAIL $Name" }
    "PASS $Name"
}

function Assert-BankMapperRefusal([string] $Name, [string] $ExpectedMessage, [scriptblock] $Action) {
    [bool] $refused = $false
    try { & $Action | Out-Null } catch {
        if ($_.Exception.Message -notlike "*$ExpectedMessage*") {
            throw "FAIL $Name raised an unexpected exception: $($_.Exception.Message)"
        }
        $refused = $true
    }
    Assert-BankMapperCase $Name $refused
}

# Small host fixture. Handles identify distinct backing arrays in this test only.
# Each 2048-byte crouton holds 64 by 32 signed-byte values in HMX order.
[int] $bankBytes = 16384
[byte[][]] $storage = [byte[][]]::new(4)
[SyntheticWeightBacking[]] $backings = [SyntheticWeightBacking[]]::new(4)
for ([int] $bank = 0; $bank -lt 4; $bank++) {
    $storage[$bank] = [byte[]]::new($bankBytes)
    for ([int] $tile = 0; $tile -lt $bankBytes / 2048; $tile++) {
        for ([int] $i = 0; $i -lt 64; $i++) {
            for ([int] $c = 0; $c -lt 32; $c++) {
                [int] $position = $tile * 2048 + 128 * ($i -shr 2) + 4 * $c + ($i -band 3)
                [int] $tileBit = ($tile -shr (($i + 3 * $c) -band 31)) -band 1
                $storage[$bank][$position] = [byte](1 + (($bank * 3 + $tileBit * 4 + $i * 2 + $c * 3 + ($i -shr 2)) % 7))
            }
        }
    }
    $backings[$bank] = [SyntheticWeightBacking]::new($bank, $bankBytes)
}

$mapper = [SyntheticWeightMapper]::new(5, 2)
for ([int] $bank = 0; $bank -lt 4; $bank++) { $mapper.Bind($bank, $backings[$bank]) }
$mapper.Bind(4, $backings[1])

# The consumer reads the actual backing through the lease. The expected value
# is computed directly from the requested bank identity and offset, without
# consulting the mapping or the stored bytes.
function Invoke-BankMapperFixture([SyntheticWeightMapper] $Mapper, [byte[][]] $Storage, [int] $LogicalId,
    [int] $ExpectedBank, [int] $Offset, [int] $Length, [long[]] $State) {
    [SyntheticWeightLease] $lease = $Mapper.Acquire($LogicalId, $Offset, $Length)
    try {
        [long] $actual = 0
        [long] $expected = 0
        for ([int] $n = 0; $n -lt $Length; $n++) {
            [int] $index = $Offset + $n
            $actual += [long] $Storage[$lease.Backing.Handle][$index] * (1 + ($n % 7))
            [int] $tile = $index -shr 11
            [int] $withinTile = $index -band 2047
            [int] $row = (($withinTile -shr 7) * 4) + ($withinTile -band 3)
            [int] $column = ($withinTile -band 127) -shr 2
            [int] $bit = ($tile -shr (($row + 3 * $column) -band 31)) -band 1
            $expected += [long] (1 + (($ExpectedBank * 3 + 4 * $bit + 2 * $row + 3 * $column + ($row -shr 2)) % 7)) * (1 + ($n % 7))
        }
        if ($actual -ne $expected) { throw "FAIL computation for logical bank $LogicalId" }
        $State[0] += $actual
    } finally { $Mapper.Release($lease) }
}

[long[]] $stateA = @(0)
[long[]] $stateB = @(0)
foreach ($bank in @(0,1,2,3,3,1,0,2,0)) {
    Invoke-BankMapperFixture $mapper $storage $bank $bank 0 $bankBytes $stateA
}
Assert-BankMapperCase 'sequential arbitrary and returning selection' ($stateA[0] -gt 0)
$alias = $mapper.Acquire(4, 0, 1)
try { Assert-BankMapperCase 'alias retains physical identity' ([object]::ReferenceEquals($alias.Backing, $backings[1])) }
finally { $mapper.Release($alias) }
Invoke-BankMapperFixture $mapper $storage 4 1 256 4096 $stateB
[long] $previous = $stateA[0]
Invoke-BankMapperFixture $mapper $storage 1 1 256 4096 $stateA
Assert-BankMapperCase 'independent mutable state for shared weights' (($stateA[0] - $previous) -eq $stateB[0] -and $stateB[0] -gt 0)

$lease = $mapper.Acquire(1, $bankBytes - 1, 1)
try {
    Assert-BankMapperCase 'last byte accepted' ($lease.Offset -eq $bankBytes - 1)
    Assert-BankMapperRefusal 'rebind during invocation refused' 'Cannot rebind a bank with an active invocation.' { $mapper.Bind(1, $backings[2]) }
    $other = [SyntheticWeightMapper]::new(5, 2)
    Assert-BankMapperRefusal 'foreign release refused' 'Lease is not active in this mapper.' { $other.Release($lease) }
} finally { $mapper.Release($lease) }
Assert-BankMapperRefusal 'double release refused' 'Lease is not active in this mapper.' { $mapper.Release($lease) }
Assert-BankMapperRefusal 'unknown bank refused' 'Unknown logical bank.' { $mapper.Acquire(99, 0, 1) }
Assert-BankMapperRefusal 'negative offset refused' 'Slice is outside the backing.' { $mapper.Acquire(0, -1, 1) }
Assert-BankMapperRefusal 'empty slice refused' 'Slice is outside the backing.' { $mapper.Acquire(0, 0, 0) }
Assert-BankMapperRefusal 'end overrun refused' 'Slice is outside the backing.' { $mapper.Acquire(0, $bankBytes - 1, 2) }
Assert-BankMapperRefusal 'overflowing end refused' 'Slice is outside the backing.' { $mapper.Acquire(0, [long]::MaxValue, 2) }
Assert-BankMapperRefusal 'corrupt backing detected by computation' 'FAIL computation for logical bank 0' {
    [byte] $saved = $storage[0][3000]
    try {
        $storage[0][3000] = 0
        Invoke-BankMapperFixture $mapper $storage 0 0 2048 4096 $stateA
    } finally { $storage[0][3000] = $saved }
}
$first = $mapper.Acquire(0, 0, 1)
$second = $mapper.Acquire(4, 0, 1)
try {
    Assert-BankMapperRefusal 'invocation capacity enforced' 'No free invocation slot.' { $mapper.Acquire(2, 0, 1) }
    Assert-BankMapperRefusal 'active alias prevents rebinding its own identifier' 'Cannot rebind a bank with an active invocation.' { $mapper.Bind(4, $backings[3]) }
} finally {
    $mapper.Release($second)
    $mapper.Release($first)
}
# Metadata-only 64-bit boundary test. No backing memory is allocated here.
$large = [SyntheticWeightMapper]::new(1, 1)
$large.Bind(0, [SyntheticWeightBacking]::new(9, 5GB))
$end = $large.Acquire(0, 5GB - 1, 1)
try { Assert-BankMapperCase '64-bit offset retained' ($end.Offset -eq 5GB - 1) }
finally { $large.Release($end) }
Assert-BankMapperRefusal '64-bit end overrun refused' 'Slice is outside the backing.' { $large.Acquire(0, 5GB - 1, 2) }
$mapper.Bind(1, $backings[2])
Invoke-BankMapperFixture $mapper $storage 1 2 1024 4096 $stateA
Invoke-BankMapperFixture $mapper $storage 4 1 1024 4096 $stateB
Assert-BankMapperCase 'rebind preserves independent alias' $true
'Evidence=host contract only; HMX=False; device mapping=False; resident capacity untested'
