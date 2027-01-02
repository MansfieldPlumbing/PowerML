#requires -Version 7.4
# Temporary startup entry for the test app. Both supported startup names use it.
$activityHost = Get-Variable -Name Activity -ValueOnly -ErrorAction Ignore
$files = if ($null -ne $activityHost) { $activityHost.FilesDir.AbsolutePath } else { $PSScriptRoot }
$probe = Join-Path $files 'bank-switch-probe-20261229'
if (-not [IO.File]::Exists((Join-Path $probe 'receipt.txt'))) {
    & (Join-Path $probe 'Probe.ps1')
}
