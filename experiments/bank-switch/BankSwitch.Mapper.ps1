#requires -Version 7.7
# Test-only typed mapper from the independently tested host contract.
class SyntheticWeightBacking {
    [long] $Handle
    [long] $ByteLength

    SyntheticWeightBacking([long] $inputHandle, [long] $capacityBytes) {
        if ($inputHandle -lt 0 -or $capacityBytes -le 0) { throw 'Invalid backing handle or length.' }
        $this.Handle = $inputHandle
        $this.ByteLength = $capacityBytes
    }
}

class SyntheticWeightLease {
    [int] $LogicalId
    [SyntheticWeightBacking] $Backing
    [long] $Offset
    [long] $Length

    SyntheticWeightLease([int] $bankId, [SyntheticWeightBacking] $selectedBacking, [long] $startByte, [long] $byteCount) {
        $this.LogicalId = $bankId
        $this.Backing = $selectedBacking
        $this.Offset = $startByte
        $this.Length = $byteCount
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

    [void] Bind([int] $bankId, [SyntheticWeightBacking] $selectedBacking) {
        if ($bankId -lt 0 -or $bankId -ge $this.Bindings.Length -or $null -eq $selectedBacking) { throw 'Invalid logical bank or backing.' }
        foreach ($lease in $this.Active) {
            if ($null -ne $lease -and $lease.LogicalId -eq $bankId) { throw 'Cannot rebind a bank with an active invocation.' }
        }
        $this.Bindings[$bankId] = $selectedBacking
    }

    [SyntheticWeightLease] Acquire([int] $bankId, [long] $startByte, [long] $byteCount) {
        if ($bankId -lt 0 -or $bankId -ge $this.Bindings.Length -or $null -eq $this.Bindings[$bankId]) { throw 'Unknown logical bank.' }
        [SyntheticWeightBacking] $selectedBacking = $this.Bindings[$bankId]
        # Subtract before comparing so an overflowing offset + length is refused.
        if ($startByte -lt 0 -or $byteCount -le 0 -or $byteCount -gt $selectedBacking.ByteLength -or $startByte -gt $selectedBacking.ByteLength - $byteCount) {
            throw 'Slice is outside the backing.'
        }
        for ([int] $slot = 0; $slot -lt $this.Active.Length; $slot++) {
            if ($null -eq $this.Active[$slot]) {
                [SyntheticWeightLease] $lease = [SyntheticWeightLease]::new($bankId, $selectedBacking, $startByte, $byteCount)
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
