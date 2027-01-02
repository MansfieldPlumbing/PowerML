#requires -Version 7.7
<#
.SYNOPSIS
Builds the Kokoro phone app and prints where the APK is. Nothing has to be installed or signed up for first.
.DESCRIPTION
The app is the small PowerShell host that Speak-OnPhone.ps1 puts on the phone. Its sources, and the PowerShell version that
builds it, are pinned: they are downloaded once into build/ and checked against their SHA-256.

The APK is signed with a key made on this PC the first time and kept outside the repository, in Kokoro-Hexagon/Keys under the
local application data folder. Android only updates an app that has the same signer, so an app signed on another PC has to be
removed from the phone before this one can go on.
#>
param([string] $OutputDirectory = "$PSScriptRoot/build/phone-app", [Parameter(DontShow)][switch] $Building)
$ErrorActionPreference = 'Stop'
$output = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDirectory); $apk = "$output/Kokoro-Hexagon.apk"
if ([IO.File]::Exists($apk)) { return Get-Item -LiteralPath $apk }
$say = { param([string] $Text) Write-Host $Text -ForegroundColor Cyan }
Import-Module "$PSScriptRoot/tools/PowerML.Evaluator.psm1" -Scope Local
$source = Get-PowerMLPwshSource -Pin pwshUpstream

if (!$Building) {
    # The host has to be built by the PowerShell version whose engine goes into it.
    $version = '7.7.0-preview.5'
    $engine = $IsWindows ? @{ File = 'pwsh.exe'; Archive = "PowerShell-$version-win-x64.zip"; SHA256 = 'BA727D1890F7DBCBA05286BC0E61FC9F168DE9BA2A1003C4934BCE8E38BBFD1B' } :
        @{ File = 'pwsh'; Archive = "powershell-$version-linux-x64.tar.gz"; SHA256 = '8F7AF867391FDC90B526C28A427F0BABF643F489D76BD407907CE9E236A4D5CF' }
    $home_ = "$PSScriptRoot/build/engine-$version"; $pwsh = "$home_/$($engine.File)"
    if (![IO.File]::Exists($pwsh)) {
        & $say "Downloading PowerShell $version, which builds the app."
        $null = [IO.Directory]::CreateDirectory("$PSScriptRoot/build"); $archive = "$PSScriptRoot/build/$($engine.Archive)"
        Invoke-WebRequest -Uri "https://github.com/PowerShell/PowerShell/releases/download/v$version/$($engine.Archive)" -OutFile $archive
        if ((Get-FileHash -LiteralPath $archive).Hash -cne $engine.SHA256) { Remove-Item -LiteralPath $archive; throw 'The PowerShell download does not match its SHA-256. Run this again.' }
        # Unpacked under another name first, so a stopped run never leaves half an engine in place.
        $new = "$home_.new"; if ([IO.Directory]::Exists($new)) { Remove-Item -LiteralPath $new -Recurse -Force }
        $null = [IO.Directory]::CreateDirectory($new)
        if ($IsWindows) { Expand-Archive -LiteralPath $archive -DestinationPath $new } else { tar -xzf $archive -C $new; if ($LASTEXITCODE) { throw 'The PowerShell archive did not unpack.' }; chmod +x "$new/pwsh" }
        [IO.Directory]::Move($new, $home_); Remove-Item -LiteralPath $archive
    }
    & $say 'Building the phone app. The first time also downloads its parts, about 100 MB.'
    & $pwsh -NoProfile -File $PSCommandPath -OutputDirectory $output -Building | Out-Host
    if ($LASTEXITCODE -or ![IO.File]::Exists($apk)) { throw 'The phone app was not built. The reason is above.' }
    & $say "Built $apk"
    return Get-Item -LiteralPath $apk
}

if (!$env:LOCALAPPDATA) { $env:LOCALAPPDATA = [Environment]::GetFolderPath('LocalApplicationData', 'Create') }
$data = "$env:LOCALAPPDATA/Kokoro-Hexagon"; $keys = [IO.Directory]::CreateDirectory("$data/Keys").FullName
# The host is first signed on its own, as Pwsh does it, and Build-KokoroApk.ps1 then makes and signs the Kokoro app from it.
# Pwsh accepts only its owner's key for that first signature. It never leaves this PC, so a key of its own does here.
$key = "$keys/host-development.pfx"; $password = 'android'
if (![IO.File]::Exists($key)) {
    $rsa = [Security.Cryptography.RSA]::Create(2048)
    try {
        $request = [Security.Cryptography.X509Certificates.CertificateRequest]::new('CN=Kokoro local host build', $rsa, [Security.Cryptography.HashAlgorithmName]::SHA256, [Security.Cryptography.RSASignaturePadding]::Pkcs1)
        $made = $request.CreateSelfSigned([DateTimeOffset]::UtcNow.AddDays(-1), [DateTimeOffset]::UtcNow.AddYears(30))
        try { [IO.File]::WriteAllBytes($key, $made.Export([Security.Cryptography.X509Certificates.X509ContentType]::Pkcs12, $password)) } finally { $made.Dispose() }
    } finally { $rsa.Dispose() }
}
$certificate = [Security.Cryptography.X509Certificates.X509CertificateLoader]::LoadPkcs12([IO.File]::ReadAllBytes($key), $password, [Security.Cryptography.X509Certificates.X509KeyStorageFlags]::EphemeralKeySet)
try { $signer = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($certificate.RawData)) } finally { $certificate.Dispose() }
# A copy of the checked setup that names this signer. The checked file itself is not changed, and every other check in it stays.
$text = [IO.File]::ReadAllText("$source/setup.ps1"); $pin = [regex]::Matches($text, "(?m)^\`$script:SigningCertificateSha256 = '([0-9A-F]{64})'")
if ($pin.Count -ne 1) { throw 'The Pwsh setup does not name its signer where it was expected.' }
$setup = "$source/setup-local.ps1"; [IO.File]::WriteAllText($setup, $text.Replace($pin[0].Groups[1].Value, $signer))
$null = [IO.Directory]::CreateDirectory($output); $base = "$output/host-$([guid]::NewGuid().ToString('N'))"; $null = [IO.Directory]::CreateDirectory($base); $log = "$output/host-build.log"
& $setup -Headless -Step 9 -Architecture arm64 -Payload Minimal -Startup Profile -Debuggable -Packages Folder -CacheDirectory "$data/UpstreamBuild/packages" -SigningKeyPath $key `
    -OutputDirectory $base -ApkPath "$base/host.apk" -AcceptWritePlan *> $log
if (![IO.File]::Exists("$base/host.apk")) { Get-Content -LiteralPath $log -Tail 12 | Out-Host; throw "The app's host was not built. The whole log is $log" }
$null = & "$PSScriptRoot/tools/Build-KokoroApk.ps1" -BaseApk "$base/host.apk" -BaseSHA256 (Get-FileHash -LiteralPath "$base/host.apk").Hash -SetupPath "$source/setup.ps1" -OutputDirectory $output -Debuggable -DiagnosticVendorRpc
Remove-Item -LiteralPath $base -Recurse
