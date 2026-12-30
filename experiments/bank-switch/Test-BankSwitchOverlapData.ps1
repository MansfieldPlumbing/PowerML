#requires -Version 7.7
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'BankSwitch.Reference.ps1')
. (Join-Path $PSScriptRoot 'BankSwitch.OutputVerification.ps1')
$directory = Join-Path ([IO.Path]::GetTempPath()) ('bank-switch-test-' + [Guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($directory)
$pointer = [IntPtr]::Zero
try {
    & (Join-Path $PSScriptRoot 'Build-BankSwitchOverlapData.ps1') -OutputDirectory $directory
    $pointer = [Runtime.InteropServices.Marshal]::AllocHGlobal(134217792)
    $scratch = [byte[]]::new(524288)
    foreach ($bank in 0,1) {
        $expected = [IO.File]::ReadAllBytes((Join-Path $directory "overlap-expected-$bank.bin"))
        $one = [byte[]]::new(8256)
        for ($batch=0; $batch -lt 64; $batch++) {
            [Buffer]::BlockCopy($expected,8192*$batch,$one,64,8192)
            if ((Test-BankSwitchOutput -Output $one -Bank $bank -Batch $batch) -ne 0) { throw 'Scalar output mismatch.' }
            for ($at=64; $at -lt 8256; $at+=2) { if ($one[$at] -ne 0) { throw 'Unexpected low output byte.' } }
        }
        for ($chunk=0; $chunk -lt 256; $chunk++) {
            [Runtime.InteropServices.Marshal]::Copy($expected,0,[IntPtr]::Add($pointer,64+$chunk*$expected.Length),$expected.Length)
        }
        $out = [pscustomobject]@{ Pointer=$pointer }
        if ((Test-BankSwitchOverlapOutput -Output $out -Expected $expected -Scratch $scratch) -ne 67108864L) { throw 'Incorrect check count.' }
        [Runtime.InteropServices.Marshal]::WriteByte($pointer,134217791,0xff)
        $rejected = $false
        try { $null = Test-BankSwitchOverlapOutput -Output $out -Expected $expected -Scratch $scratch } catch { $rejected = $true }
        if (!$rejected) { throw 'Final-byte corruption was not detected.' }
    }
    'PASS overlap oracle, all output bytes and final-byte corruption'
} finally {
    if ($pointer -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::FreeHGlobal($pointer) }
    foreach ($file in [IO.Directory]::GetFiles($directory)) { [IO.File]::Delete($file) }
    [IO.Directory]::Delete($directory)
}
