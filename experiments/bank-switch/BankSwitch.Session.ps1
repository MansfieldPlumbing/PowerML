#requires -Version 7.7
<#
Test-only FastRPC session control for an existing Native.Binding owner.
ABI: qualcomm/fastrpc d247519650fe5cb16de6c78edaa95bcc4be25073,
inc/remote.h:514-566,603-622,902-903,935. The implementation in
src/fastrpc_apps_user.c:2355-2420,2667-2688,2813-2903 reserves sessions
within a process and closes all handles on the specified effective domain.
Never close the default domain or a session owned by another client.
The caller must release its mappings before closing the reserved session.
#>

function New-BankSwitchAbiBuffer {
    [OutputType([IntPtr])]
    param([Parameter(Mandatory)][int] $Bytes)
    if ([IntPtr]::Size -ne 8 -or $Bytes -le 0 -or $Bytes -gt 4096) { throw 'A 64-bit host and bounded ABI buffer are required.' }
    [IntPtr] $buffer = [Runtime.InteropServices.Marshal]::AllocHGlobal($Bytes)
    for ([int] $i = 0; $i -lt $Bytes; $i++) { [Runtime.InteropServices.Marshal]::WriteByte($buffer, $i, 0) }
    return $buffer
}

function Get-BankSwitchEffectiveDomain {
    [OutputType([int])]
    param([Parameter(Mandatory)][object] $Control, [Parameter(Mandatory)][int] $SessionId)
    if ($SessionId -lt 0) { throw 'Invalid session ID.' }
    [IntPtr] $name = [Runtime.InteropServices.Marshal]::StringToCoTaskMemUTF8('cdsp')
    [IntPtr] $data = [IntPtr]::Zero
    try {
        # remote_rpc_effective_domain_id_t on a 64-bit host: ptr, u32, u32, u32, padding.
        $data = New-BankSwitchAbiBuffer 24
        [Runtime.InteropServices.Marshal]::WriteIntPtr($data, 0, $name)
        [Runtime.InteropServices.Marshal]::WriteInt32($data, 8, 4)
        [Runtime.InteropServices.Marshal]::WriteInt32($data, 12, $SessionId)
        [Runtime.InteropServices.Marshal]::WriteInt32($data, 16, -1)
        [int] $rc = $Control.Invoke([uint32]14, $data, [uint32]24)
        if ($rc -ne 0) { throw "GET_EFFECTIVE_DOMAIN_ID failed rc=$rc." }
        [int] $domain = [Runtime.InteropServices.Marshal]::ReadInt32($data, 16)
        if ($domain -lt 0) { throw 'GET_EFFECTIVE_DOMAIN_ID returned an invalid ID.' }
        return $domain
    } finally {
        if ($data -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::FreeHGlobal($data) }
        [Runtime.InteropServices.Marshal]::FreeCoTaskMem($name)
    }
}

function Get-BankSwitchSessionUri {
    [OutputType([string])]
    param([Parameter(Mandatory)][object] $Control, [Parameter(Mandatory)][int] $SessionId,
          [Parameter(Mandatory)][string] $ModuleUri)
    if ($SessionId -lt 0 -or $ModuleUri -notmatch '^file:///lib[A-Za-z0-9_]+\.so\?[A-Za-z0-9_]+&_modver=1\.0$') { throw 'Invalid session URI input.' }
    [IntPtr] $name = [IntPtr]::Zero
    [IntPtr] $module = [IntPtr]::Zero
    [IntPtr] $uri = [IntPtr]::Zero
    [IntPtr] $data = [IntPtr]::Zero
    try {
        $name = [Runtime.InteropServices.Marshal]::StringToCoTaskMemUTF8('cdsp')
        $module = [Runtime.InteropServices.Marshal]::StringToCoTaskMemUTF8($ModuleUri)
        $uri = New-BankSwitchAbiBuffer 4096
        $data = New-BankSwitchAbiBuffer 48
        # remote_rpc_get_uri_t: ptr/u32/u32/ptr/u32/padding/ptr/u32/padding.
        [Runtime.InteropServices.Marshal]::WriteIntPtr($data, 0, $name)
        [Runtime.InteropServices.Marshal]::WriteInt32($data, 8, 4)
        [Runtime.InteropServices.Marshal]::WriteInt32($data, 12, $SessionId)
        [Runtime.InteropServices.Marshal]::WriteIntPtr($data, 16, $module)
        [Runtime.InteropServices.Marshal]::WriteInt32($data, 24, $ModuleUri.Length)
        [Runtime.InteropServices.Marshal]::WriteIntPtr($data, 32, $uri)
        [Runtime.InteropServices.Marshal]::WriteInt32($data, 40, 4096)
        [int] $rc = $Control.Invoke([uint32]15, $data, [uint32]48)
        if ($rc -ne 0) { throw "GET_URI failed rc=$rc." }
        [string] $result = [Runtime.InteropServices.Marshal]::PtrToStringUTF8($uri)
        if (!$result.StartsWith($ModuleUri, [StringComparison]::Ordinal) -or $result.Length -ge 4096) { throw 'GET_URI returned an invalid URI.' }
        return $result
    } finally {
        if ($data -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::FreeHGlobal($data) }
        if ($uri -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::FreeHGlobal($uri) }
        if ($module -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::FreeCoTaskMem($module) }
        if ($name -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::FreeCoTaskMem($name) }
    }
}

function Close-BankSwitchOwnedDomain {
    param([Parameter(Mandatory)][object] $Control, [Parameter(Mandatory)][int] $Domain,
          [Parameter(Mandatory)][int] $DefaultDomain)
    if ($Domain -lt 0 -or $Domain -eq $DefaultDomain) { throw 'Refusing to close the default or an invalid domain.' }
    [IntPtr] $data = New-BankSwitchAbiBuffer 4
    try {
        [Runtime.InteropServices.Marshal]::WriteInt32($data, 0, $Domain)
        [int] $rc = $Control.Invoke([uint32]6, $data, [uint32]4)
        if ($rc -ne 0) { throw "SESSION_CLOSE for owned domain $Domain failed rc=$rc; reservation may remain until process teardown." }
    } finally { [Runtime.InteropServices.Marshal]::FreeHGlobal($data) }
}

function Open-BankSwitchReservedSession {
    param([Parameter(Mandatory)][object] $Abi, [Parameter(Mandatory)][IntPtr] $Library,
          [Parameter(Mandatory)][string] $ModuleUri)
    # All exports are bound before reserving anything. Library ownership remains with the caller.
    $control = & $Abi.BindExport $Library 'remote_session_control' ([int]) ([Type[]]@([uint32],[IntPtr],[uint32]))
    $open = & $Abi.BindExport $Library 'remote_handle64_open' ([int]) ([Type[]]@([IntPtr],([uint64]).MakeByRefType()))
    $close = & $Abi.BindExport $Library 'remote_handle64_close' ([int]) ([Type[]]@([uint64]))
    $query = & $Abi.BindExport $Library 'remote_handle64_control' ([int]) ([Type[]]@([uint64],[uint32],[IntPtr],[uint32]))
    [int] $default = Get-BankSwitchEffectiveDomain $control 0
    # Validate the module URI and check GET_URI support before reserving a session.
    $null = Get-BankSwitchSessionUri $control 0 $ModuleUri
    [string] $sessionName = 'bank-' + [Guid]::NewGuid().ToString('N').Substring(0, 16)
    [IntPtr] $name = [IntPtr]::Zero
    [IntPtr] $domainName = [IntPtr]::Zero
    [IntPtr] $data = [IntPtr]::Zero
    [int] $ownedDomain = -1
    [int] $observedDomain = -1
    [bool] $handleOpen = $false
    [uint64] $handle = 0
    try {
        $name = [Runtime.InteropServices.Marshal]::StringToCoTaskMemUTF8($sessionName)
        $domainName = [Runtime.InteropServices.Marshal]::StringToCoTaskMemUTF8('cdsp')
        $data = New-BankSwitchAbiBuffer 40
        # remote_rpc_reserve_new_session_t: ptr/u32/pad/ptr/u32/u32/u32/pad.
        [Runtime.InteropServices.Marshal]::WriteIntPtr($data, 0, $domainName)
        [Runtime.InteropServices.Marshal]::WriteInt32($data, 8, 4)
        [Runtime.InteropServices.Marshal]::WriteIntPtr($data, 16, $name)
        [Runtime.InteropServices.Marshal]::WriteInt32($data, 24, $sessionName.Length)
        [Runtime.InteropServices.Marshal]::WriteInt32($data, 28, -1)
        [Runtime.InteropServices.Marshal]::WriteInt32($data, 32, -1)
        [int] $rc = $control.Invoke([uint32]13, $data, [uint32]40)
        if ($rc -ne 0) { throw "RESERVE_NEW_SESSION failed rc=$rc." }
        [int] $domain = [Runtime.InteropServices.Marshal]::ReadInt32($data, 28)
        [int] $sessionId = [Runtime.InteropServices.Marshal]::ReadInt32($data, 32)
        if ($domain -lt 0 -or $domain -eq $default -or $sessionId -le 0) { throw 'Reservation returned an invalid or default domain; cleanup requires process teardown.' }
        $ownedDomain = $domain
        if ((Get-BankSwitchEffectiveDomain $control $sessionId) -ne $domain) { throw 'Reserved effective domain does not match its query.' }
        # Enable unsigned modules only for this newly reserved session, as in the existing probe.
        [IntPtr] $unsigned = New-BankSwitchAbiBuffer 8
        try {
            [Runtime.InteropServices.Marshal]::WriteInt32($unsigned, 0, $domain)
            [Runtime.InteropServices.Marshal]::WriteInt32($unsigned, 4, 1)
            $rc = $control.Invoke([uint32]2, $unsigned, [uint32]8)
            if ($rc -ne 0) { throw "Unsigned module configuration failed rc=$rc." }
        } finally { [Runtime.InteropServices.Marshal]::FreeHGlobal($unsigned) }
        [string] $uri = Get-BankSwitchSessionUri $control $sessionId $ModuleUri
        [IntPtr] $uriPtr = [Runtime.InteropServices.Marshal]::StringToCoTaskMemUTF8($uri)
        try {
            [object[]] $arguments = @($uriPtr, [uint64]0)
            $rc = [int]$open.DynamicInvoke($arguments)
            if ($rc -ne 0) { throw "Reserved handle open failed rc=$rc." }
            $handle = [uint64]$arguments[1]; $handleOpen = $true
        } finally { [Runtime.InteropServices.Marshal]::FreeCoTaskMem($uriPtr) }
        [IntPtr] $answer = New-BankSwitchAbiBuffer 4
        try {
            [Runtime.InteropServices.Marshal]::WriteInt32($answer, 0, -1)
            $rc = $query.Invoke($handle, [uint32]4, $answer, [uint32]4)
            if ($rc -ne 0) { throw "Handle GET_DOMAIN failed rc=$rc." }
            $observedDomain = [Runtime.InteropServices.Marshal]::ReadInt32($answer, 0)
            if ($observedDomain -ne $domain) { throw 'Opened handle has an unexpected effective domain.' }
        } finally { [Runtime.InteropServices.Marshal]::FreeHGlobal($answer) }
        return [pscustomobject]@{ Handle=$handle; EffectiveDomain=$domain; DefaultDomain=$default; SessionId=$sessionId
            Uri=$uri; Control=$control; Close=$close; HandleOpen=$true; Owned=$true }
    } catch {
        [string] $failure = $_.Exception.Message
        if ($handleOpen -and $observedDomain -ge 0 -and $observedDomain -ne $ownedDomain) {
            try { $rc = $close.Invoke($handle); if ($rc -ne 0) { throw "Handle close failed rc=$rc." } }
            catch { throw "$failure Cleanup failed: $($_.Exception.Message) Reserved domain $ownedDomain retained." }
        }
        if ($ownedDomain -ge 0) {
            try { Close-BankSwitchOwnedDomain $control $ownedDomain $default }
            catch { throw "$failure Cleanup failed: $($_.Exception.Message)" }
        }
        if ($handleOpen -and $observedDomain -lt 0) { throw "$failure Handle domain could not be verified; cleanup of the opened handle is unconfirmed." }
        throw $failure
    } finally {
        if ($data -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::FreeHGlobal($data) }
        if ($domainName -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::FreeCoTaskMem($domainName) }
        if ($name -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::FreeCoTaskMem($name) }
    }
}

function Close-BankSwitchReservedSession {
    param([Parameter(Mandatory)][object] $Session, [Parameter(Mandatory)][switch] $MappingsReleased)
    if (!$MappingsReleased -or !$Session.Owned -or $Session.EffectiveDomain -eq $Session.DefaultDomain) { throw 'Refusing to close an unowned session or one with unreleased mappings.' }
    # SESSION_CLOSE closes the handles in this exclusively owned domain.
    # Closing the final handle first may already deinitialize the domain, so
    # a subsequent SESSION_CLOSE can fail or act on a reused session.
    Close-BankSwitchOwnedDomain $Session.Control $Session.EffectiveDomain $Session.DefaultDomain
    $Session.HandleOpen = $false
    $Session.Owned = $false
}
