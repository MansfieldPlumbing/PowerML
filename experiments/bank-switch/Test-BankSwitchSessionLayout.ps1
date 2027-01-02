#requires -Version 7.7
<# Host-only ABI and lifecycle tests. The control and handle objects are mocks. #>
[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'BankSwitch.Session.ps1')

class MockBankSessionControl {
    [int] $Closed
    [bool] $FailClose
    [bool] $FailReserve
    [int] Invoke([uint32] $request, [IntPtr] $data, [uint32] $size) {
        $m = [Runtime.InteropServices.Marshal]
        if ($request -eq 14) {
            if ($size -ne 24 -or [Runtime.InteropServices.Marshal]::PtrToStringUTF8([Runtime.InteropServices.Marshal]::ReadIntPtr($data,0)) -ne 'cdsp' -or
                [Runtime.InteropServices.Marshal]::ReadInt32($data,8) -ne 4) { throw 'Invalid domain query layout.' }
            [int] $session = [Runtime.InteropServices.Marshal]::ReadInt32($data,12)
            [Runtime.InteropServices.Marshal]::WriteInt32($data,16,(3 + 8 * $session))
        } elseif ($request -eq 13) {
            if ($size -ne 40 -or [Runtime.InteropServices.Marshal]::ReadInt32($data,8) -ne 4 -or
                [Runtime.InteropServices.Marshal]::PtrToStringUTF8([Runtime.InteropServices.Marshal]::ReadIntPtr($data,0)) -ne 'cdsp' -or
                [Runtime.InteropServices.Marshal]::ReadInt32($data,24) -ne 21) { throw 'Invalid reservation layout.' }
            if ($this.FailReserve) { return 17 }
            [Runtime.InteropServices.Marshal]::WriteInt32($data,28,11)
            [Runtime.InteropServices.Marshal]::WriteInt32($data,32,1)
        } elseif ($request -eq 2) {
            if ($size -ne 8 -or [Runtime.InteropServices.Marshal]::ReadInt32($data,0) -ne 11 -or
                [Runtime.InteropServices.Marshal]::ReadInt32($data,4) -ne 1) { throw 'Invalid unsigned control layout.' }
        } elseif ($request -eq 15) {
            if ($size -ne 48 -or [Runtime.InteropServices.Marshal]::ReadInt32($data,12) -lt 0 -or
                [Runtime.InteropServices.Marshal]::ReadInt32($data,40) -ne 4096) { throw 'Invalid URI layout.' }
            [int] $session = [Runtime.InteropServices.Marshal]::ReadInt32($data,12)
            [string] $module = [Runtime.InteropServices.Marshal]::PtrToStringUTF8([Runtime.InteropServices.Marshal]::ReadIntPtr($data,16))
            if ([Runtime.InteropServices.Marshal]::ReadInt32($data,24) -ne $module.Length) { throw 'Invalid module length.' }
            [byte[]] $encoded = [Text.Encoding]::UTF8.GetBytes($module + "&_dom=cdsp&_session=$session" + [char]0)
            [Runtime.InteropServices.Marshal]::Copy($encoded,0,[Runtime.InteropServices.Marshal]::ReadIntPtr($data,32),$encoded.Length)
        } elseif ($request -eq 6) {
            if ($size -ne 4 -or [Runtime.InteropServices.Marshal]::ReadInt32($data,0) -ne 11) { throw 'Refused wrong domain close.' }
            if ($this.FailClose) { return 18 }
            $this.Closed++
        } else { throw 'Unexpected request.' }
        return 0
    }
}

class MockBankOpen {
    [bool] $Fail
    [int] DynamicInvoke([object[]] $arguments) {
        if ($this.Fail) { return 19 }
        if (![Runtime.InteropServices.Marshal]::PtrToStringUTF8([IntPtr]$arguments[0]).EndsWith('&_dom=cdsp&_session=1')) { throw 'Invalid open URI.' }
        $arguments[1] = [uint64]123
        return 0
    }
}

class MockBankQuery {
    [int] Invoke([uint64] $handle, [uint32] $request, [IntPtr] $data, [uint32] $size) {
        if ($handle -ne 123 -or $request -ne 4 -or $size -ne 4) { throw 'Invalid handle query.' }
        [Runtime.InteropServices.Marshal]::WriteInt32($data,0,11)
        return 0
    }
}

class MockBankClose {
    [int] Invoke([uint64] $handle) { throw 'Unexpected individual handle close.' }
}

function Assert-BankSession([string] $Name, [bool] $Condition) {
    if (!$Condition) { throw "FAIL $Name" }
    "PASS $Name"
}

$control = [MockBankSessionControl]::new()
$open = [MockBankOpen]::new()
$fixture = @{ Control=$control; Open=$open; Query=[MockBankQuery]::new(); Close=[MockBankClose]::new() }
$bind = { param($library,$name,$returnType,$parameterTypes)
    switch ($name) {
        'remote_session_control' { $fixture.Control }
        'remote_handle64_open' { $fixture.Open }
        'remote_handle64_close' { $fixture.Close }
        'remote_handle64_control' { $fixture.Query }
        default { throw 'Unexpected export.' }
    }
}.GetNewClosure()
$abi = [pscustomobject]@{ BindExport=$bind }
$module = 'file:///libbank_switch_probe_skel.so?bank_switch_probe_skel_handle_invoke&_modver=1.0'
$session = Open-BankSwitchReservedSession -Abi $abi -Library ([IntPtr]1) -ModuleUri $module
Assert-BankSession 'reserved identity and URI' ($session.EffectiveDomain -eq 11 -and $session.DefaultDomain -eq 3 -and $session.SessionId -eq 1 -and $session.Handle -eq 123)
$refused = $false
try { Close-BankSwitchReservedSession $session -MappingsReleased:$false } catch { $refused = $_.Exception.Message -like '*unreleased mappings*' }
Assert-BankSession 'unreleased mappings prevent close' ($refused -and $control.Closed -eq 0)
$control.FailClose = $true
$refused = $false
try { Close-BankSwitchReservedSession $session -MappingsReleased } catch { $refused = $_.Exception.Message -like '*SESSION_CLOSE*rc=18*' }
Assert-BankSession 'close failure remains visible' ($refused -and $session.Owned)
$control.FailClose = $false
Close-BankSwitchReservedSession $session -MappingsReleased
Assert-BankSession 'owned session closed once' (!$session.Owned -and !$session.HandleOpen -and $control.Closed -eq 1)
$refused = $false
try { Close-BankSwitchOwnedDomain $control 3 3 } catch { $refused = $_.Exception.Message -like '*default*' }
Assert-BankSession 'default domain never closed' ($refused -and $control.Closed -eq 1)
$open.Fail = $true
$refused = $false
try { $null = Open-BankSwitchReservedSession -Abi $abi -Library ([IntPtr]1) -ModuleUri $module }
catch { $refused = $_.Exception.Message -like '*Reserved handle open failed rc=19*' }
Assert-BankSession 'open failure attempts owned cleanup' ($refused -and $control.Closed -eq 2)
$control.FailReserve = $true
$refused = $false
try { $null = Open-BankSwitchReservedSession -Abi $abi -Library ([IntPtr]1) -ModuleUri $module }
catch { $refused = $_.Exception.Message -like '*RESERVE_NEW_SESSION failed rc=17*' }
Assert-BankSession 'failed reservation closes no domain' ($refused -and $control.Closed -eq 2)
'Evidence=mock ABI and lifecycle only; FastRPC=False; device=False'
