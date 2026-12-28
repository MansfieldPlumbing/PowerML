#requires -Version 7.7
# Prepare just the host K/M/S records for one selected Heart row. The phone
# checks the style digest before submitting the request on its resident handle.
param(
    [Parameter(Mandatory)][string[]] $Text,
    # The frontend package with scales.bin. With -Composition, the two files from Build-PowerML.ps1 are used instead.
    [Parameter(Mandatory)][string] $HeartDirectory,
    [Parameter(Mandatory)][string] $CpuPackage,
    [ValidatePattern('^[A-Za-z]*$')][string] $Composition,
    # Passages in Text are then said as one document this many times, overlapped and not.
    [ValidateRange(0, 100)][int] $Document,
    [switch] $StreamDocument,
    # Voice packs for passages tagged [voice:name] (on the phone).
    [string[]] $VoicePacks,
    # With -PreparedOnPc: the voice the PC says each passage in.
    [string] $Voice = 'Heart',
    # name=ratio: that pack's height against Heart's, on the PC and the phone (as VoicePacks.Height).
    [string] $VoiceHeight,
    [switch] $Silent,
    [string] $DeviceModel,
    [ValidateRange(1, 8)][int] $Workers = 1,
    [switch] $FrontOnly,
    [string] $ScalesPath = "$HeartDirectory/scales.bin",
    [Parameter(Mandatory)][string] $GeneratorAssembly,
    [string] $PackingPath,
    [Parameter(Mandatory)][string] $OutputDirectory,
    [Parameter(Mandatory)][string] $Adb,
    [ValidateRange(2,121)][int] $Runs = 3,
    # How long the phone may take. A whole chapter takes longer than the default.
    [ValidateRange(10,600)][int] $TimeoutSeconds = 180,
    [ValidateSet('SM8550', 'SM8635')][string] $Soc = 'SM8550',
    # The PC makes each passage's generator coefficients, as before the phone made its own. Kept to compare the two.
    [switch] $PreparedOnPc
)
$ErrorActionPreference = 'Stop'
if (@($Text).Where({ !$_.Trim() -or $_ -match '[\r\n]' }).Count -or ($Text.Count -gt 1 -and !$Document)) { throw 'Expected one utterance' }
$dest = (New-Item -ItemType Directory -Path $OutputDirectory).FullName
. "$PSScriptRoot/../PowerML.ps1"
if (!$PackingPath) {
    $PackingPath = "$dest/packing.json"
    & {
        . "$PSScriptRoot/../Invoke-HexagonDevelopment.ps1"
        . "$PSScriptRoot/../src/jobs/Kokoro.Generator60x16Run.ps1"
        $job = New-KokoroGenerator60x16RunSteps -Frames 56521 -BatchTiles 4 -HvxThreads 4 -AdaInMode Constants -Tail -Front -Whole -Source -Schedule Backward -SpanTiles 120 -SeededNoise -WeightPlanes 1 -ResidentSourceChannels @(128,256) -AsyncWeights -HostCoefficients -VectorPackets -PowerVotes @('HvxPower','CoreMax','HmxPower') -FullPrecision # the packing is the same either way
        $job.Layout.ConstantPacking | ConvertTo-Json -Depth 6 | Set-Content $PackingPath
    }
}
$packing = Get-Content -LiteralPath $PackingPath -Raw | ConvertFrom-Json
if ($packing.MomentSites.Count -ne 48 -or $packing.HostCoefficientsOffset -ne 1593344 -or
    $packing.KmBytes -ne 110592 -or $packing.ConstantsTableOffset -ne 1445888) { throw 'Unexpected generator layout' }
$generator = [Reflection.Assembly]::LoadFrom((Resolve-Path $GeneratorAssembly).Path).GetType('Kokoroku.Generator',$true)
$stream = $generator.GetMethod('OpenTables').Invoke($null,$null)
try {
    $tables = [byte[]]::new($stream.Length)
    $stream.ReadExactly($tables,0,$tables.Length)
} finally { $stream.Dispose() }
# The original tables, and the same with the constant second group of section-constant-group (Kokoro.FoldedTables.ps1).
if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($tables)) -cnotin
    '0CECC381D7F0FC692CA958C4AC890FD2B32F0DA699A34EF2BA8898B0785985A5',
    '49C22FB5BB592533519796215813A1B1D18224410C340D17600C419CD91F6F0D') { throw 'Unknown generator tables' }
$layout = [pscustomobject]@{ ConstantPacking=$packing }
$check = ConvertTo-KokoroGeneratorStageCoefficients $tables $layout
$original = [byte[]]::new($packing.KmBytes)
[Buffer]::BlockCopy($tables,$packing.HostCoefficientsOffset,$original,0,$original.Length)
if (![Linq.Enumerable]::SequenceEqual[byte]($check,$original)) { throw 'Base coefficient parity failed' }
$cpu = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes((Resolve-Path $CpuPackage).Path))
$checkpoint = @{ Tensors=@{} }
foreach ($name in $cpu.GetManifestResourceNames()) { $checkpoint.Tensors[($name -creplace '\.br$','')] = $true }
function Read-OfflineWeight([string] $Name) {
    $bytes = Read-HeartResource $cpu $Name
    $offset = 4*(1+[BitConverter]::ToInt32($bytes,0))
    $values = [float[]]::new(($bytes.Length-$offset)/4)
    [Buffer]::BlockCopy($bytes,$offset,$values,0,$bytes.Length-$offset)
    return ,$values
}
$kokoro = $Composition ? (& (Resolve-Path "$HeartDirectory/PowerML.ps1","$HeartDirectory/Kokoroku.ps1" -ErrorAction Ignore)[0].Path -Mode Api).With($Composition) : $null
$speaker = $Composition ? $kokoro.Voices.$Voice : $null
$onPhone = $Composition -and !$PreparedOnPc
$payloads = foreach ($Passage in ($onPhone ? @() : $Text)) {
if ($Composition) {
    $said = $speaker; $spoken = $Passage
    if ($Passage -cmatch '^\[voice:([a-z_]+)\] (.*)$') { $said = $kokoro.Voices[$Matches[1]]; $spoken = $Matches[2] }
    if ($VoiceHeight) { $said.System.Manifest.VoicePacks.Height[$VoiceHeight.Split('=')[0]] = [double]$VoiceHeight.Split('=')[1] }
    $made = $said.Analyze($spoken)
    if ($made.Pitch.Length -gt 942) { throw "The generator takes 942 ticks and this is $($made.Pitch.Length)." }
    $style = $made.Style; Write-Host "Ticks=$($made.Pitch.Length) Seconds=$($made.Pitch.Length / 80.0)"
} else {
$heart = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes((Resolve-Path "$HeartDirectory/Kokoroku.dll").Path))
$front = Open-StudentPronunciation $heart
$phones = $front.Pronounce.Invoke($Passage)
$n = $phones.KokoroPhones.Length
if (!$phones.Complete -or $n -lt 1 -or $n -gt 510) { throw 'FAIL_PHONEMIZER' }
$style = [float[]]::new(128)
[Array]::Copy($front.Styles,128*($n-1),$style,0,128)
}
$styleBytes = [byte[]]::new(512)
[Buffer]::BlockCopy($style,0,$styleBytes,0,512)
Set-OfflineGeneratorStyle $tables $packing.MomentSites $style
# The voice's steady levels, made as the phone makes them. Without a composition the generator keeps its own fixed ones.
if ($Composition) { $levelStyle = Open-KokoroGeneratorStyle $said.System $tables; $kms = Get-KokoroGeneratorCoefficients $levelStyle $style (Get-KokoroVoiceLevels $said.System $levelStyle $said.Name) }
else { $kms = ConvertTo-KokoroGeneratorStageCoefficients $tables $layout }
# One row is the generator's own, so a document may hold a passage that changes nothing.
if (!$Document -and [Linq.Enumerable]::SequenceEqual[byte]($kms,$original)) { throw 'Style failed to change coefficients' }
$payload = [byte[]]::new(32+$kms.Length)
[Security.Cryptography.SHA256]::HashData($styleBytes).CopyTo($payload,0)
$kms.CopyTo($payload,32)
, $payload
}
if (!$onPhone) { [IO.File]::WriteAllBytes("$dest/heart-style.bin",[byte[]]@(@($payloads).ForEach({ $_ }))) }
[IO.File]::WriteAllText("$dest/heart.txt",($Text -join "`n"))
Copy-Item -LiteralPath "$HeartDirectory/Kokoroku.dll",$ScalesPath -Destination $dest
if ($Composition) { Copy-Item -LiteralPath (Resolve-Path "$HeartDirectory/PowerML.ps1","$HeartDirectory/Kokoroku.ps1" -ErrorAction Ignore)[0].Path -Destination $dest }
Get-FileHash -LiteralPath (@($CpuPackage,$GeneratorAssembly,$PackingPath) + @($onPhone ? @() : "$dest/heart-style.bin") + @("$dest/heart.txt","$dest/Kokoroku.dll","$dest/scales.bin")) | Export-Csv "$dest/inputs.csv"
$probeOptions = @{
    EmissionDirectory = $dest; FixtureDirectory = $dest; GeneratorAssembly = (Resolve-Path $GeneratorAssembly).Path
    StudentHeart = $true; HeartStyle = $true; SharedWorkspace = $true; ResidentPayloads = $true; CapturePcm = $true
    Composition = $Composition; Document = $Document; Workers = $Workers; FrontOnly = $FrontOnly; Runs = $Runs; TimeoutSeconds = $TimeoutSeconds
    Soc = $Soc; PhoneStyle = $onPhone; Adb = $Adb; Silent = ($Silent -or $StreamDocument); StreamDocument = $StreamDocument.IsPresent
}
if ($VoiceHeight) { $probeOptions.VoiceHeight = $VoiceHeight }
if ($VoicePacks) { $probeOptions.VoicePacks = @($VoicePacks | ForEach-Object { (Resolve-Path $_).Path }) }
if ($DeviceModel) { $probeOptions.DeviceModel = $DeviceModel }
& "$PSScriptRoot/../tools/Invoke-GeneratorTailProbe.ps1" @probeOptions | Tee-Object -FilePath "$dest/phone.log"
$log = Get-Content "$dest/phone.log" -Raw
if (!$log.Contains('Passed=True') -or !$log.Contains('StartupRestored=True') -or
    !$log.Contains('HeartStyleSHA256=') -or (!$Silent -and !$log.Contains('XRunCount=0'))) { throw 'Incomplete Heart playback' }
$pcm = [IO.File]::ReadAllBytes((Get-Item "$dest/device-pcm-*.bin").FullName)
$wav = [IO.BinaryWriter]::new([IO.File]::Open("$dest/Heart.wav",'CreateNew'))
try {
    $wav.Write([Text.Encoding]::ASCII.GetBytes('RIFF'))
    $wav.Write([int](36+$pcm.Length))
    $wav.Write([Text.Encoding]::ASCII.GetBytes('WAVEfmt '))
    $wav.Write(16)
    $wav.Write([short]1)
    $wav.Write([short]1)
    $wav.Write(24000)
    $wav.Write(48000)
    $wav.Write([short]2)
    $wav.Write([short]16)
    $wav.Write([Text.Encoding]::ASCII.GetBytes('data'))
    $wav.Write([int]$pcm.Length)
    $wav.Write($pcm)
} finally { $wav.Dispose() }
Get-FileHash "$dest/Heart.wav"
