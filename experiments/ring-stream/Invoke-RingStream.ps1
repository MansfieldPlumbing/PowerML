#requires -Version 7.4
<#
.SYNOPSIS
Builds and runs the ring stream measurement: one Hexagon session streams 48 slots of 64 MiB through a ring of four registered slots; the PC checks every digest.

.DESCRIPTION
Experiment only. Everything it makes goes to build/ring-stream, which git ignores.

With -Check and -Library it builds no phone library: it runs the one given, checked by SHA-256, on the ring stream library already in build/ring-stream/library and on the fixture folder of -Check, and stops if either
is missing or has another digest. Builds do not belong to this runner: PSC compiles them first (AGENTS.md). The runner is tools/Invoke-GeneratorTailProbe.ps1 of the pinned commit of
branch bonsai-phone-test, taken out with git archive and used unchanged but for the chips it accepts (-Soc). It borrows the installed Kokoro app and puts its files back. That runner's harness
binds setenv natively, which PowerML's policy forbids in the canonical path; none of it is copied here.
The ADB client is platform-tools' adb.ps1 with its own settings passed in; set PLATFORM_TOOLS_ADB_KEY before running.
-CloudPort is for a phone in Qualcomm's Device Cloud: the local end of its SSH tunnel, in place of the three ADB arguments (device-cloud/adb.ps1).
Before the first launch every file under the app's files directory is hashed and the small ones are copied to the PC; afterwards they are put back and compared.
#>
param(
    # the three are needed for a phone here, over USB or its own socket; a cloud phone takes -CloudPort instead
    [string]$NativeArtifact,
    [string]$NativeSha256,
    [string]$RegistryRoot,
    [ValidateRange(0, 65535)][int]$CloudPort = 0,
    [string]$Adb = "$PSScriptRoot/../../../platform-tools/android/adb.ps1",
    [string]$Psc = "$PSScriptRoot/../../../PSC/PSC.ps1",
    # The phone by its chip and its model. The libraries are V73 ones: on V75 (SM8650), V79 (SM8750) and V81 (SM8850) that they run at all is what a run finds out
    [ValidateSet('SM8550', 'SM8635', 'SM8650', 'SM8750', 'SM8850')][string]$Soc = 'SM8550',
    [string]$DeviceModel = $(if ($Soc -eq 'SM8550' -and !$CloudPort) { 'CPH2451' } else { '' }),
    [ValidateSet('memory', 'file')][string[]]$Modes = @('memory', 'file'),
    [ValidateRange(1, 2000)][int]$Passes = 3,
    # Appended to the job's arguments, to try the ways of giving up: StallAt:5 or AbortAt:5
    [ValidatePattern('^((StallAt|AbortAt):[0-9]+)?$')][string]$GiveUp,
    # Delayed handles instead of the copying ring: no buffer is copied (RingStream.Handles.Host.ps1). It only registers until one is refused.
    [switch]$Handles,
    [ValidateRange(8, 1984)][int]$BufferMB = 256,
    [ValidateRange(1, 112)][int]$Buffers = 24,
    [ValidateSet('rpcmem', 'alloc2')][string]$Alloc = 'rpcmem',
    [uint32]$AllocFlags = 0,
    [ValidateRange(1, 2)][int]$Sessions = 1,
    [switch]$Probe,
    # Times the 64-row gate projection (New-GateTimingLibraries.ps1, RingStream.Gate.Host.ps1): the folder of the verified production emission; -GateReference a page-warm.bin of its device run
    [string]$Gate, [string]$GateReference,
    # How fast DMA reads mapped buffers into fast memory (RingStream.Read.Host.ps1): -Buffers of 256 MiB, -Passes reads of each set
    [switch]$Read,
    # one library to a run: a second library opened in the same process did not run
    [ValidateSet('on', 'off', 'onbus', 'offbus', 'nodst', 'cached')][string]$ReadVariant = 'on',
    # The long matrix run over 2-bit weights (RingStream.Hmx.Host.ps1)
    [switch]$Hmx,
    # One of the MLP slice's matrix runs (RingStream.Mlp.Host.ps1): the folder New-MlpSlice.ps1 wrote, and which of its two runs
    [string]$Mlp, [ValidateSet('gateup', 'down', 'downfull')][string]$Slice = 'gateup',
    # -Mlp only: DMA instead of the processor's copies, with two-place rings for weights and sums; -MostGroups caps the groups a weight load serves; -Vtcm the chip's fast memory, for -Mlp, -Hmx and -Check
    [switch]$Dma, [ValidateRange(1, 64)][int]$MostGroups = 64, [long]$Vtcm = 8388608,
    # The joined block's first stage (RingStream.Joined.Host.ps1): the folder New-JoinedSlice.ps1 wrote
    [string]$Joined,
    # The layer's first row step (RingStream.Row.Host.ps1): the folder New-RowFixture.ps1 wrote. NOT run on a phone yet.
    [string]$Row,
    # Any one-call check (RingStream.Check.Host.ps1): a fixture folder with check-run.txt, such as New-SsmFixture.ps1's. NOT run on a phone yet.
    [string]$Check,
    # with -Check of an mlphalf folder: the kernel with no overlap of the matrix unit and the folds (New-MlphalfLibrary.ps1 -Serial), to find a race
    [switch]$Serial,
    # with -Check of an mlphalf folder: New-MlphalfLibrary.ps1's switches of the same names
    [switch]$TwoPlaces,
    [switch]$PlainAdd,
    [switch]$VectorJoin,
    [switch]$OldRoles,
    # with -Check of a projections folder (New-RecurrentModel.ps1 -Fixture): New-MlphalfLibrary.ps1 -Projections
    [switch]$Projections,
    # with -Check of an outproj folder (New-RecurrentModel.ps1 -Fixture): New-MlphalfLibrary.ps1 -OutProj
    [switch]$OutProj,
    [switch]$NearDescriptors,
    [switch]$ScalarJoin,
    # How long handing 64 rows from arena to arena takes, three arenas in three processes (New-Handover.ps1, RingStream.Handover.Host.ps1): -Forms 0 a call a turn, 1 one call with a part of fast memory each, 2 one
    # call that takes all of it a turn, 3 the control, form 2 as it stopped on the phone; -Turns of each arena.
    [switch]$Handover, [ValidatePattern('^[0123]{1,4}$')][string]$Forms = '2013', [ValidateRange(2, 5000)][int]$Turns = 1000, [ValidateRange(1, 4)][int]$Hands = 3,
    # The whole of Bonsai 2.5 27B from tokens to the next word: the host's arguments, such as 'Layers:8;Stretches:2;Passes:2', or 'Passes:3' for all 64 layers. Nothing is built here. -Stage is a finished folder of New-BonsaiStage.ps1
    # (experiments/bonsai-host), whose stage.txt names every file with its SHA-256, and -StageSha256 is stage.txt's own. The host keeps the layers' files on the phone, about 7 GB, which its owner approved; 'Keep:0' doesn't.
    [ValidatePattern('^[A-Za-z]+:[0-9]+(;[A-Za-z]+:[0-9]+)*$')][string]$Bonsai, [string]$Stage, [ValidatePattern('^[0-9A-Fa-f]{64}$')][string]$StageSha256,
    # Log nsp0, skin and battery temperatures once a second on the phone while a run goes on (a shell loop writing /data/local/tmp, removed afterwards)
    [switch]$Temps,
    # With -Joined: the whole block in one call (RingStream.Block.Host.ps1) instead of its first stage
    [switch]$Whole,
    # With -Whole: which form of the block, First, Tight or Close (New-JoinedBlockLibrary.ps1), and -Joined that form's folder of New-BlockFixture.ps1
    [ValidateSet('First', 'Tight', 'Close')][string]$Which = 'First',
    # With -Whole: seconds of calls one after another at the end, to see what holds when the matrix unit, the vector threads and the weight reads work together
    [ValidateRange(0, 80)][int]$Steady = 0,
    [switch]$BuildOnly,
    # With -Check: the phone library that is already built, libbg_<name>_skel.so, and its SHA-256. Nothing is built.
    [string]$Library,
    [ValidatePattern('^[0-9A-Fa-f]{64}$')][string]$LibrarySha256,
    # With -Library, to hold the other files to a digest too: the ring stream library, and check-run.txt, in.bin, tables.bin and expected.bin in that order
    [ValidatePattern('^[0-9A-Fa-f]{64}$')][string]$EmissionSha256,
    [string[]]$FixtureSha256
)
$ErrorActionPreference = 'Stop'; $culture = [Globalization.CultureInfo]::InvariantCulture
$repo = (Resolve-Path -LiteralPath "$PSScriptRoot/../..").Path; $work = Join-Path $repo 'build/ring-stream'; $base = "$work/base"; $emission = "$work/library"
$pin = '04379280ec97704a335cfa2a73b81854b6bb3c21'
if (!$BuildOnly -and !$CloudPort -and !($NativeArtifact -and $NativeSha256 -and $RegistryRoot)) { throw 'Say -NativeArtifact, -NativeSha256 and -RegistryRoot, or -CloudPort for a cloud phone.' }
if ($Soc -eq 'SM8635' -and !$BuildOnly -and (!($Check -or $Hmx) -or $Vtcm -gt 4194304)) { throw 'The SM8635 has 4 MiB of fast memory: only -Hmx and -Check, with -Vtcm 4194304.' }
$null = New-Item -ItemType Directory -Force -Path $work
if (!(Test-Path -LiteralPath "$base/tools/Invoke-GeneratorTailProbe.ps1")) {
    $null = New-Item -ItemType Directory -Force -Path $base
    git -C $repo archive --format=tar -o "$work/base.tar" $pin Invoke-HexagonDevelopment.ps1 PowerML.psd1 src tools yue2/phone-test bonsai/phone-test
    if ($LASTEXITCODE) { throw 'git archive failed.' }
    tar -xf "$work/base.tar" -C $base; if ($LASTEXITCODE) { throw 'tar failed.' }
}
# the runner asks for one of two chips by name; the others are added to that one line
$path = "$base/tools/Invoke-GeneratorTailProbe.ps1"; $text = [IO.File]::ReadAllText($path); $two = "[ValidateSet('SM8550', 'SM8635')]"; $five = "[ValidateSet('SM8550', 'SM8635', 'SM8650', 'SM8750', 'SM8850')]"
if ($text.Contains($two)) { [IO.File]::WriteAllText($path, $text.Replace($two, $five)) } elseif (!$text.Contains($five)) { throw 'The runner does not list its chips as expected.' }
$job = 'RingStream.Host.ps1'; $run = $Modes; $build = @{ Out = $emission; Base = $base; PscPath = $Psc }
if ($Handles) { $job = 'RingStream.Handles.Host.ps1'; $run = @('count'); if ($Probe) { $build.Probe = $true; $build.Out = $emission = "$work/library-probe" } }
if ($Read) { $job = 'RingStream.Read.Host.ps1'; $run = @('read'); $Handles = $true }
function Assert-Built([string]$File, [string]$Sha256) {
    if (!(Test-Path -LiteralPath $File -PathType Leaf)) { throw "Not built: $File. This runner builds nothing when -Library is given." }
    [string]$found_ = (Get-FileHash -LiteralPath $File).Hash
    if ($Sha256 -and $found_ -ine $Sha256) { throw "$File has SHA-256 $found_, not $Sha256." }
    "built: $File SHA256=$found_"
}
if ($Bonsai) {
    if (!($Stage -and $StageSha256) -or $Library -or $Check) { throw '-Bonsai, -Stage and -StageSha256 go together, without -Check and -Library.' }
    $Stage = (Resolve-Path -LiteralPath $Stage).Path; Assert-Built "$Stage/stage.txt" $StageSha256; Assert-Built "$emission/libkokoro_generator_tail_skel.so" $EmissionSha256
}
elseif ($Library -or $LibrarySha256 -or $EmissionSha256 -or $FixtureSha256) {
    if (!($Check -and $Library -and $LibrarySha256)) { throw '-Check, -Library and -LibrarySha256 go together.' }
    foreach ($one in 'Handles', 'Read', 'Gate', 'Hmx', 'Mlp', 'Joined', 'Row', 'Handover', 'Whole', 'Serial', 'TwoPlaces', 'PlainAdd', 'VectorJoin', 'OldRoles', 'ScalarJoin', 'Projections', 'OutProj') {
        if ($PSBoundParameters.ContainsKey($one)) { throw "-$one builds a library; it does not go with -Library." }
    }
    $Library = (Resolve-Path -LiteralPath $Library).Path
    Assert-Built $Library $LibrarySha256
    Assert-Built "$emission/libkokoro_generator_tail_skel.so" $EmissionSha256
    # pwsh -File gives a list as one text
    [string[]]$digests = @(foreach ($one in $FixtureSha256) { $one.Split(',') })
    if ($digests.Length -and $digests.Length -ne 4) { throw '-FixtureSha256 takes four digests: check-run.txt, in.bin, tables.bin, expected.bin.' }
    [int]$at_ = 0; foreach ($part in 'run.txt', 'in.bin', 'tables.bin', 'expected.bin') { Assert-Built "$Check/check-$part" ($digests.Length ? $digests[$at_++] : '') }
}
else { & "$PSScriptRoot/New-RingStreamLibrary.ps1" @build }
$staged = @{}
if ($Read) {
    # L2 bypass at the source on and off, under the wrapper's votes and with the highest core and bus votes added; then destination bypass off, and CPU-cached buffers
    $most = 'HvxPower,CoreMax,HmxPower,BusMax,SleepDisabled'; $lines = @()
    # L2 bypass at the source on and off, each with and without the bus vote; destination bypass off; CPU-cached buffers
    $bus = 'HvxPower,CoreTurbo,HmxPower,BusMax'
    $all = @{ on = 0x3000, '', 0, '1,2'; off = 0x1000, '', 0, '1,2'; onbus = 0x3000, $bus, 0, '1,2'; offbus = 0x1000, $bus, 0, '1,2'; nodst = 0x2000, '', 0, '2'; cached = 0x3000, '', 1, '2' }
    $hi, $votes, $flags, $engines = $all[$ReadVariant]
    # a long run is one number of engines, the better one
    if ($Passes -gt 20) { $engines = '2' }
    & "$PSScriptRoot/New-RingStreamLibrary.ps1" -Out "$work/library-read" -Base $base -PscPath $Psc -Dma -Tag $ReadVariant -DmaHi $hi -Votes $votes
    $staged["kokoro/dsp/libbg_rd_${ReadVariant}_skel.so"] = "$work/library-read/libbg_rd_${ReadVariant}_skel.so"; $lines = @("$ReadVariant $flags $engines")
    [IO.File]::WriteAllLines("$work/library-read/read-variants.txt", [string[]]$lines); $staged['kokoro/generator-tail/read-variants.txt'] = "$work/library-read/read-variants.txt"
}
if ($Gate) {
    $job = 'RingStream.Gate.Host.ps1'; $run = @('gate'); $Handles = $true
    if (!(Test-Path -LiteralPath "$work/gatelib/variants.txt")) { & "$PSScriptRoot/New-GateTimingLibraries.ps1" -Out "$work/gatelib" -Gate "$work/gate" -PscPath $Psc -Production $Gate }
    $staged['kokoro/generator-tail/gate-variants.txt'] = "$work/gatelib/variants.txt"
    foreach ($line in [IO.File]::ReadAllLines("$work/gatelib/variants.txt")) { $tag = $line.Split(' ')[0]; $staged["kokoro/dsp/libbg_${tag}_skel.so"] = "$work/gatelib/libbg_${tag}_skel.so"; $staged["kokoro/generator-tail/gate-given-$tag.bin"] = "$work/gatelib/given-$tag.bin" }
}
if ($Hmx) {
    $job = 'RingStream.Hmx.Host.ps1'; $run = @('hmx'); $Handles = $true
    # a third of the tiles, and everything closer together, where fast memory is 4 MiB
    $tiles = $Vtcm -lt 8388608 ? 32 : 96; $small = $tiles -eq 32 ? @{ Tiles = 32; ActAt = 1310720; TablesAt = 1966080; PlanesAt = 2097152; VtcmBytes = $Vtcm } : @{}; $folder = "$work/hmx$($tiles -eq 32 ? '-small' : '')"
    & "$PSScriptRoot/New-HmxRunLibrary.ps1" -Out $folder -Base $base -PscPath $Psc @small
    $staged['kokoro/dsp/libbg_hmx_skel.so'] = "$folder/libbg_hmx_skel.so"
    $reference = "$work/HmxRunPlain-$((Get-FileHash "$PSScriptRoot/HmxRun.Arithmetic.ps1").Hash.Substring(0, 8)).dll"
    if (!(Test-Path -LiteralPath $reference)) { $null = & (Resolve-Path -LiteralPath $Psc).Path -Mode Compile -SourcePath "$PSScriptRoot/HmxRun.Arithmetic.ps1" -OutputPath $reference -Deterministic -ClassName HmxRunPlain }
}
if ($Mlp) {
    $job = 'RingStream.Mlp.Host.ps1'; $run = @("mlp-$Slice"); $Handles = $true; $Mlp = (Resolve-Path -LiteralPath $Mlp).Path
    $tiles, $depth = @{ gateup = 64, 160; down = 160, 32; downfull = 160, 544 }[$Slice]
    # as many groups of 64 rows as fit beside the weights in fast memory: all the tiles' weights and sums, or with -Dma two tiles' of each
    [long]$held = if ($Dma) { 2 } else { $tiles }
    [long]$actAt = $held * 256 * $depth
    [int]$most = [math]::Min($MostGroups, [math]::Floor(($Vtcm - $actAt - 4096) / (2048 * $depth + $held * 8192)))
    & "$PSScriptRoot/New-HmxRunLibrary.ps1" -Out "$work/mlplib-$Slice" -Base $base -PscPath $Psc -Tiles $tiles -Depth $depth -Groups $most -VtcmBytes $Vtcm -ActAt $actAt -TablesAt ($actAt + $most * 2048 * $depth) -PlanesAt ($Vtcm - $held * $most * 8192) -LibraryName mlp -Dma:$Dma
    [IO.File]::WriteAllText("$Mlp/mlp-$Slice-run.txt", "$tiles $depth $most")
    $staged['kokoro/dsp/libbg_mlp_skel.so'] = "$work/mlplib-$Slice/libbg_mlp_skel.so"
    foreach ($part in 'weights.bin', 'acts.bin', 'run.txt') { $staged["kokoro/generator-tail/mlp-$part"] = "$Mlp/mlp-$Slice-$part" }
}
if ($Joined) {
    $job = 'RingStream.Joined.Host.ps1'; $run = @('joined'); $Handles = $true; $Joined = (Resolve-Path -LiteralPath $Joined).Path
    # jn-run.txt: tiles, multiply pairs, and inputs over 32 where that is not 160
    $shape = [IO.File]::ReadAllText("$Joined/jn-run.txt").Split(' '); $size = @{ Tiles = [int]$shape[0]; Pairs = [int]$shape[1] }
    if ($shape.Length -gt 2) { $size.Depth = [int]$shape[2]; $size.ActAt = [Math]::Max(131072, 512 * $size.Depth); $size.TablesAt = $size.ActAt + 2048 * $size.Depth; $size.PlanesAt = $size.TablesAt + 65536 }
    & "$PSScriptRoot/New-JoinedLibrary.ps1" -Out "$work/joinedlib" -Base $base -PscPath $Psc @size
    $staged['kokoro/dsp/libbg_joined_skel.so'] = "$work/joinedlib/libbg_joined_skel.so"
    foreach ($part in 'weights.bin', 'tables.bin', 'acts.bin', 'expected.bin', 'run.txt') { $staged["kokoro/generator-tail/jn-$part"] = "$Joined/jn-$part" }
}
if ($Row) {
    $job = 'RingStream.Row.Host.ps1'; $run = @('row'); $Handles = $true; $Row = (Resolve-Path -LiteralPath $Row).Path
    & "$PSScriptRoot/New-RowLibrary.ps1" -Out "$work/rowlib" -Base $base -PscPath $Psc
    $staged['kokoro/dsp/libbg_row_skel.so'] = "$work/rowlib/libbg_row_skel.so"
    foreach ($part in 'in', 'tables', 'expected', 'found') { $staged["kokoro/generator-tail/row-$part.bin"] = "$Row/row-$part.bin" }
}
if ($Check) {
    $Check = (Resolve-Path -LiteralPath $Check).Path; $name = [IO.File]::ReadAllText("$Check/check-run.txt").Split(' ')[0]; if ($name -cnotmatch '^[a-z]+$') { throw 'check-run.txt does not name a library.' }
    $job = 'RingStream.Check.Host.ps1'; $run = @('check'); $Handles = $true
    $fast = @{}; if ($PSBoundParameters.ContainsKey('Vtcm')) { $fast.VtcmBytes = $Vtcm }
    $serially = @{}; if ($Serial) { if ($name -ne 'mlphalf') { throw '-Serial is for mlphalf only.' }; $serially.Serial = $true }
    if ($NearDescriptors) { throw '-NearDescriptors is not to be run: the phone restarted during its one run (README).' }
    foreach ($one_ in 'TwoPlaces', 'PlainAdd', 'VectorJoin', 'OldRoles', 'ScalarJoin', 'Projections', 'OutProj') { if ($PSBoundParameters[$one_]) { if ($name -ne 'mlphalf') { throw "-$one_ is for mlphalf only." }; $serially[$one_] = $true } }
    if ($Library) {
        if ((Split-Path -Leaf $Library) -cne "libbg_${name}_skel.so") { throw "The fixture is for libbg_${name}_skel.so." }
        $staged["kokoro/dsp/libbg_${name}_skel.so"] = $Library
    }
    else {
        & "$PSScriptRoot/New-$((Get-Culture).TextInfo.ToTitleCase($name))Library.ps1" -Out "$work/${name}lib" -Base $base -PscPath $Psc @serially @fast
        $staged["kokoro/dsp/libbg_${name}_skel.so"] = "$work/${name}lib/libbg_${name}_skel.so"
    }
    foreach ($part in 'run.txt', 'in.bin', 'tables.bin', 'expected.bin') { $staged["kokoro/generator-tail/check-$part"] = "$Check/check-$part" }
}
if ($Handover) {
    $job = 'RingStream.Handover.Host.ps1'; $run = @('handover'); $Handles = $true; if ($Turns * $Hands * 128 -gt 2097152) { throw 'The baton has room for 16,384 turns in all.' }
    & "$PSScriptRoot/New-Handover.ps1" -Out "$work/hand" -Base $base -PscPath $Psc
    foreach ($one in 'hand', 'handpart') { $staged["kokoro/dsp/libbg_${one}_skel.so"] = "$work/hand/libbg_${one}_skel.so" }; foreach ($one in 'hand-child', 'libhand-calls.so') { $staged["kokoro/generator-tail/$one"] = "$work/hand/$one" }
}
if ($Whole) {
    $job = 'RingStream.Block.Host.ps1'; $run = @('block'); $staged = @{}
    $pairs = [IO.File]::ReadAllText("$Joined/jb-run.txt").Split(' ')
    & "$PSScriptRoot/New-JoinedBlockLibrary.ps1" -Out "$work/blocklib" -Base $base -PscPath $Psc -Pairs ([int]$pairs[0]) -DownPairs ([int]$pairs[1]) -Which $Which
    $staged['kokoro/dsp/libbg_block_skel.so'] = "$work/blocklib/libbg_block_skel.so"
    foreach ($part in 'jn-weights', 'jn-tables', 'jn-acts', 'jn-expected', 'jb-weights', 'jb-tables', 'jb-rows') { $staged["kokoro/generator-tail/$part.bin"] = "$Joined/$part.bin" }
}
$needs = 4096; $seconds = 300
if ($Bonsai) {
    $job = 'Bonsai.Chip.Host.ps1'; $run = @('bonsai'); $Handles = $true; $seconds = 600
    foreach ($line in [IO.File]::ReadAllLines("$Stage/stage.txt")) {
        if ($line -cnotmatch '^([0-9A-F]{64}) (kokoro/(?:dsp|generator-tail))/([A-Za-z0-9._-]+)$' -or $Matches[3].StartsWith('.')) { throw "stage.txt has a line that this runner doesn't know: $line" }
        Assert-Built "$Stage/$($Matches[3])" $Matches[1]; $staged["$($Matches[2])/$($Matches[3])"] = "$Stage/$($Matches[3])"
    }
    if (!$staged.ContainsKey("kokoro/generator-tail/$job")) { throw "The stage has no $job." }
    # weights and states in shared memory, 104 MB a layer and 0.6 GB for the two ends, and 2 GB for the host while it makes them
    $layers = 64; if ($Bonsai -match '(^|;)Layers:(\d+)') { $layers = [int]$Matches[2] }; $needs = [Math]::Max(4096, 2700 + 104 * $layers)
}
else { $staged["kokoro/generator-tail/$job"] = "$PSScriptRoot/$job" }
# The PC's arithmetic, compiled by PSC
$plain = "$work/RingPlain-$((Get-FileHash "$PSScriptRoot/RingStream.Arithmetic.ps1").Hash.Substring(0, 8)).dll"
if (!(Test-Path -LiteralPath $plain)) { $null = & (Resolve-Path -LiteralPath $Psc).Path -Mode Compile -SourcePath "$PSScriptRoot/RingStream.Arithmetic.ps1" -OutputPath $plain -Deterministic -ClassName RingPlain }
$null = [Reflection.Assembly]::LoadFrom($plain)
if ($BuildOnly) { return }

if ($CloudPort) { $Adb = "$PSScriptRoot/device-cloud/adb.ps1"; $settings = @{ Port = $CloudPort } } else { $settings = @{ RegistryRoot = $RegistryRoot; NativeArtifact = $NativeArtifact; NativeSha256 = $NativeSha256 } }
$Adb = (Resolve-Path -LiteralPath $Adb).Path; foreach ($key in $settings.Keys) { $global:PSDefaultParameterValues["adb.ps1:$key"] = $settings[$key] }
$app = 'dev.mansfieldplumbing.kokoro'
$found = @(& $Adb devices -Api | Where-Object { $_.IsAccessible -or $_.Connected } | ForEach-Object { [string]$_.Index } | Where-Object {
        ([string](& $Adb shell -Api -Device $_ 'getprop ro.soc.model').Stdout).Trim() -ceq $Soc -and (!$DeviceModel -or ([string](& $Adb shell -Api -Device $_ 'getprop ro.product.model').Stdout).Trim() -ceq $DeviceModel) })
if ($found.Count -ne 1) { throw "Expected one $Soc $DeviceModel, found $($found.Count)." }
$device = $found[0]
$ask = { param([string]$c) $r = & $Adb shell -Api -Device $device $c; if ([int]$r.ExitCode) { throw "Device command failed: $c" }; ([string]$r.Stdout).Trim() }
$named = if ($DeviceModel) { @{ DeviceModel = $DeviceModel } } else { @{} }

function Get-PhoneState {
    $t = & $ask 'grep -E "^(MemAvailable|Cached):" /proc/meminfo; dumpsys thermalservice | grep -E "Thermal Status:|mName=(nsp0|battery|skin)," | sort -u; dumpsys battery | grep -E "temperature|level"; cat /sys/class/power_supply/battery/temp 2>/dev/null || true; dumpsys power | grep -E "mWakefulness=|mLastUserActivityTime|mLastWakeTime"'
    $one = { param($p) $m = [regex]::Match($t, $p); if ($m.Success) { $m.Groups[1].Value } else { $null } }
    $wake = [regex]::Match($t, 'mLastWakeTime=(\d+) \((\d+) ms ago\)'); $user = & $one 'mLastUserActivityTime[^=]*=(\d+)'
    [pscustomobject]@{
        AvailableMB = [int]([long](& $one 'MemAvailable:\s+(\d+)') / 1024); CachedMB = [int]([long](& $one '(?m)^Cached:\s+(\d+)') / 1024)
        ThermalStatus = [int](& $one 'Thermal Status: (\d+)'); BatteryC = [double](& $one '(?m)^\s*temperature: (\d+)') / 10
        Nsp0 = & $one 'mValue=([0-9.]+), mType=\d+, mName=nsp0'
        IdleSeconds = if ($wake.Success -and $user) { [int](([long]$wake.Groups[1].Value + [long]$wake.Groups[2].Value - [long]$user) / 1000) } else { -1 }
        Awake = $t -match 'mWakefulness=Awake'
    }
}
function Show-State([string]$when) { $s = Get-PhoneState; [string]::Format($culture, 'state {0}: available {1} MiB, cached {2} MiB, thermal status {3}, battery {4} C, nsp0 {5} C, user idle {6} s, awake {7}', $when, $s.AvailableMB, $s.CachedMB, $s.ThermalStatus, $s.BatteryC, $s.Nsp0, $s.IdleSeconds, $s.Awake) }
function Assert-Phone {
    # nobody holds a cloud phone, so it is woken instead of left alone
    if ($CloudPort) { $null = & $ask 'input keyevent KEYCODE_WAKEUP' }
    $s = Get-PhoneState
    if ($s.ThermalStatus -ne 0 -or $s.BatteryC -gt 41) { throw "The phone is warm: thermal status $($s.ThermalStatus), battery $($s.BatteryC) C." }
    if ($s.AvailableMB -lt $needs) { throw "Memory is low: $($s.AvailableMB) MiB, and $needs are needed." }
    if (!$s.Awake -or (!$CloudPort -and $s.IdleSeconds -lt 120)) { throw "The phone may be in use or asleep: awake $($s.Awake), idle $($s.IdleSeconds) s." }
    if (& $ask "pidof $app || true") { throw 'The app is running.' }
}
function Get-Inventory {
    $map = [ordered]@{}
    foreach ($l in (& $ask "run-as $app find files -type f -exec sha256sum {} +") -split "`r?`n") { if ($l -match '^([0-9a-f]{64})\s+(.+)$') { $map[$Matches[2]] = $Matches[1] } }
    $map
}

Assert-Phone; Show-State 'before all runs'
$before = Get-Inventory
foreach ($startup in 'files/Start.ps1', 'files/PROFILE.PS1') { if ($before.Contains($startup)) { "note: $startup exists and is in the inventory" } }
$stamp = [DateTime]::Now.ToString('yyyyMMdd-HHmmss'); $backup = "$work/phone-backup-$stamp"; $null = New-Item -ItemType Directory -Force -Path $backup
# A copy on the PC of every file of the runner's working folders that is small enough, leaving out other runs' backup folders
$saved = @{}; $n = 0
foreach ($path in $before.Keys) {
    if ($path -match 'generator-tail-backup-' -or $path -notmatch '^files/kokoro/(generator-tail/[^/]+|dsp/[^/]+|[^/]+)$') { continue }
    $local = "$backup/$n"; $n++
    [IO.File]::WriteAllBytes($local, [byte[]](& $Adb exec-out -Api -Device $device "run-as $app cat $path"))
    if ((Get-FileHash -LiteralPath $local).Hash -ine $before[$path]) { throw "Backup of $path did not match." }
    $saved[$path] = $local
}
"inventory: $($before.Count) files, $($saved.Count) copied to the PC"

$pool = $null; $results = [Collections.Generic.List[string]]::new(); $mine = "files/kokoro/generator-tail/$job", 'files/kokoro/generator-tail/ring-stream-progress.txt', 'files/kokoro/generator-tail/ring-stream.bin'
$mine += @($staged.Keys | ForEach-Object { "files/$_" })
try {
    foreach ($mode in $run) {
        Assert-Phone; "== $mode"; Show-State "before $mode"
        $said = [Collections.Generic.List[string]]::new()
        $arguments = if ($Handles) { "Size:$BufferMB;Buffers:$Buffers;Reserve:2500;Alloc:$Alloc;Flags:$AllocFlags;Sessions:$Sessions;Probe:$([int][bool]$Probe)" } else { "Mode:$mode;Passes:$Passes;Reserve:3000;$GiveUp" }
        if ($Read) { $arguments = "Buffers:$Buffers;Passes:$Passes;Reserve:2500" }
        if ($Gate) { $arguments = "Warm:20" }
        if ($Hmx -or $Mlp -or $Joined -or $Row -or $Check) { $arguments = "Warm:10" }
        if ($Handover) { $arguments = "Arenas:$Hands;Turns:$Turns;Bytes:1310720;Forms:$Forms" }
        if ($Hmx) { $arguments += ";Tiles:$tiles" }
        if ($Whole) { $arguments = "Warm:10;Steady:$Steady" }
        if ($Bonsai) { $arguments = $Bonsai }
        $log = '/data/local/tmp/ring-stream-temps.txt'
        if ($Temps) { $null = & $ask "nohup sh -c 'i=0; while [ `$i -lt $($Bonsai ? 540 : 90) ] && [ -e $log ]; do dumpsys thermalservice | grep -E mName=\(nsp0\|skin\|battery\), | sort -u >> $log; i=`$((i+1)); sleep 1; done' >/dev/null 2>&1 & touch $log" }
        try {
            & "$base/tools/Invoke-GeneratorTailProbe.ps1" -EmissionDirectory $emission -FixtureDirectory $emission -Soc $Soc @named -Adb $Adb -Runs 1 -Silent -ResidentPayloads -SharedWorkspace -CapturePcm -TimeoutSeconds $seconds `
                -HostScript $job -HostArguments $arguments -StageFiles $staged | ForEach-Object { $said.Add([string]$_) }
        }
        catch { $said.Add("The runner stopped: $($_.Exception.Message)") }
        if ($Temps) {
            # removing the file ends the loop
            $seen = & $ask "cat $log 2>/dev/null || true"; [IO.File]::WriteAllText("$work/$mode-$stamp-temps.txt", $seen); $null = & $ask "rm -f $log"
            foreach ($name in 'nsp0', 'skin', 'battery') {
                $all = @([regex]::Matches($seen, "mValue=([0-9.]+), mType=-?\d+, mName=$name\b") | ForEach-Object { [double]$_.Groups[1].Value })
                if ($all.Count) { $line = [string]::Format($culture, 'temperature {0}: first {1}, highest {2}, last {3} C over {4} readings about a second apart', $name, $all[0], ($all | Measure-Object -Maximum).Maximum, $all[-1], $all.Count); "  $line"; $results.Add($line) }
            }
        }
        $text = $said -join "`n"; [IO.File]::WriteAllText("$work/$mode-$stamp-runner.txt", $text)
        foreach ($l in $said) { if ($l -match '^(StartupRestored|BackupRemoved|BackupKept|Passed|LibrarySHA256|UnsignedPdRc|The runner|Exception|Error|ProbeStage)') { "  runner: $l" } }
        Show-State "after $mode"
        $pcm = [regex]::Match($text, '(?m)^PcmPath=(.+?)\s*$')
        if (!$pcm.Success) {
            "  no result. Lines the job wrote:"; & $ask "run-as $app cat files/kokoro/generator-tail/ring-stream-progress.txt 2>/dev/null || true"
            throw "The $mode run gave no result; see $mode-$stamp-runner.txt in build/ring-stream."
        }
        $answer = [IO.File]::ReadAllText($pcm.Groups[1].Value); [IO.File]::WriteAllText("$work/$mode-$stamp.txt", $answer); Remove-Item -LiteralPath $pcm.Groups[1].Value
        foreach ($l in $answer -split "`n") { if ($l -and !($Read -and $Passes -gt 20 -and $l -match '^call ') -and $l -notmatch '^(digest|slot)=|^parent_digest=|^child=\d d=|^engine=|^pass=|^page=|^sums=|^joined=|^block=|^results=|^decodecheck=') { "  $l" } }
        if ($Whole) { & "$PSScriptRoot/Show-BlockRun.ps1" -Answer "$work/$mode-$stamp.txt" -Joined $Joined | ForEach-Object { "  $_"; $results.Add($_) }; continue }
        if ($Row -or $Check -or $Handover -or $Bonsai) { Get-Content -LiteralPath "$work/$mode-$stamp.txt" | ForEach-Object { "  $_"; $results.Add($_) }; continue }
        if ($Joined) { & "$PSScriptRoot/Show-JoinedRun.ps1" -Answer "$work/$mode-$stamp.txt" -Tiles $size.Tiles | ForEach-Object { "  $_"; $results.Add($_) }; continue }
        if ($Hmx) { & "$PSScriptRoot/Show-HmxRun.ps1" -Answer "$work/$mode-$stamp.txt" -Plain $reference -Tiles $tiles | ForEach-Object { "  $_"; $results.Add($_) }; continue }
        if ($Mlp) { & "$PSScriptRoot/Show-MlpRun.ps1" -Answer "$work/$mode-$stamp.txt" -Mlp $Mlp -Slice $Slice -Dma:$Dma | ForEach-Object { "  $_"; $results.Add($_) }; continue }
        if ($Gate) { & "$PSScriptRoot/Show-GateTiming.ps1" -Answer "$work/$mode-$stamp.txt" -Variants "$work/gatelib/variants.txt" -Reference $GateReference | ForEach-Object { "  $_"; $results.Add($_) }; continue }
        if ($Read) {
            $calls = @([regex]::Matches($answer, '(?m)^call variant=(?<tag>\S+) power=(?<power>-?\d+) engines=(\d+) pass=(\d+) rc=0 state=1 ticks=(\d+) cycles=(\d+)'))
            $rows = @([regex]::Matches($answer, '(?m)^engine=(?<tag>\S+) (\d+) (\d+) (\d+) (\d+) (\d+) (\d+) (\d+)'))
            $long = [Collections.Generic.List[object]]::new()
            foreach ($call in $calls) {
                $engines = [int]$call.Groups[1].Value; $pass = [int]$call.Groups[2].Value
                $these = @($rows | Where-Object { $_.Groups['tag'].Value -ceq $call.Groups['tag'].Value -and [int]$_.Groups[1].Value -eq $engines -and [int]$_.Groups[2].Value -eq $pass })
                $right = 0
                foreach ($hit in $these) {
                    $e = [int]$hit.Groups[3].Value; [long]$sum = 0
                    for ([int]$c = 128 * $Buffers * $e / $engines; $c -lt 128 * $Buffers * ($e + 1) / $engines; $c++) {
                        $b = $c -shr 7; $m = 2 * ($c -band 127)
                        $sum = ($sum + 0x01010101L * ((29 * $b + $m) -band 255) + 2 * 0x01010101L * ((29 * $b + $m + 1) -band 255)) -band 0xFFFFFFFFL
                    }
                    if ($sum -eq [long]$hit.Groups[6].Value) { $right++ }
                }
                $first = ($these | ForEach-Object { [long]$_.Groups[4].Value } | Measure-Object -Minimum).Minimum; $last = ($these | ForEach-Object { [long]$_.Groups[5].Value } | Measure-Object -Maximum).Maximum
                $bytes = 268435456L * $Buffers; $seconds = ($last - $first) / 19200000.0
                $mhz = [double]$call.Groups[4].Value / ([double]$call.Groups[3].Value / 19.2)
                if ($Passes -gt 20) { $long.Add([pscustomobject]@{ GBs = $bytes / $seconds / 1e9; MHz = $mhz; Wrong = [int]($right -ne $engines); At = [long][regex]::Match($answer.Substring($call.Index, 200), ' at=(\d+)').Groups[1].Value; Bytes = $bytes }); continue }
                $line = $call.Groups['tag'].Value + " (power rc $($call.Groups['power'].Value)): " + [string]::Format($culture, 'engines {0} pass {1} ({2}): {3:0.00} GB/s, {4} bytes in {5:0.0} ms; core {6:0} MHz; sums right {7} of {0}', $engines, $pass, $(if ($pass -eq 1) { 'cold' } else { 'warm' }), ($bytes / $seconds / 1e9), $bytes, ($seconds * 1000), $mhz, $right)
                "  $line"; $results.Add($line)
            }
            if ($long.Count) {
                # by five-second windows of the host's clock: the engines' own rate within a call, and the rate over the window, calls and gaps together
                $from = 0L
                foreach ($window in ($long | Group-Object { [int][math]::Floor($_.At / 5000) } | Sort-Object { [int]$_.Name })) {
                    $rates = @($window.Group.GBs | Sort-Object); $clocks = @($window.Group.MHz | Sort-Object); $last = $window.Group[-1].At
                    $line = [string]::Format($culture, 'seconds {0,3} to {1,3}: {2} calls; GB/s within a call median {3:0.0}, lowest {4:0.0}; over the wall clock {5:0.0}; core {6:0} MHz; calls with wrong sums {7}',
                        (5 * [int]$window.Name), (5 * [int]$window.Name + 5), $window.Count, $rates[$rates.Count -shr 1], $rates[0], ((($window.Group.Bytes | Measure-Object -Sum).Sum / [math]::Max(1, $last - $from)) / 1e6), $clocks[$clocks.Count -shr 1], ($window.Group.Wrong | Measure-Object -Sum).Sum)
                    $from = $last; "  $line"; $results.Add($line)
                }
                $line = [string]::Format($culture, '{0} calls, {1:0.0} GB read in {2:0.0} s', $long.Count, (($long.Bytes | Measure-Object -Sum).Sum / 1e9), ($long[-1].At / 1000.0)); "  $line"; $results.Add($line)
            }
            continue
        }
        if ($Handles) { continue }
        # ---- The digests, worked out here
        if (!$pool) { $pool = [byte[]]::new(64MB + 47 * (1MB + 4096)); [Random]::new(7).NextBytes($pool) }
        $rows = [regex]::Matches($answer, '(?m)^digest=(\d+) (\d+) ([0-9A-F]{512})')
        $seen = [Collections.Generic.HashSet[string]]::new()
        foreach ($pass in 1..$Passes) {
            $right = 0; $all = @($rows | Where-Object { [int]$_.Groups[1].Value -eq $pass })
            foreach ($hit in $all) {
                $k = [int]$hit.Groups[2].Value
                if ([Convert]::ToHexString([RingPlain]::Digest($pool, $k * (1MB + 4096), 64MB, $pass, $k)) -ceq $hit.Groups[3].Value) { $right++ }
                $null = $seen.Add($hit.Groups[3].Value)
            }
            $line = "$mode pass ${pass}: $right of 48 digests right ($($all.Count) returned)"; "  $line"; $results.Add($line)
            # ---- Times of this pass
            $slots = @([regex]::Matches($answer, "(?m)^slot=$pass (\d+) (\d+) (\d+) (\d+) (\d+) (\d+)"))
            $p = [regex]::Match($answer, "(?m)^pass_ms=$pass wall=([0-9.]+)")
            if ($slots.Count -and $p.Success) {
                $sum = { param($g) ($slots | ForEach-Object { [double]$_.Groups[$g].Value } | Measure-Object -Sum).Sum / 19200.0 }
                $wall = [double]::Parse($p.Groups[1].Value, $culture); $bytes = 48 * 64MB
                $t = [string]::Format($culture, '{0} pass {1}: {2:0.000} GB/s ({3} bytes in {4:0.0} ms); chip: waited for a slot {5:0.0} ms, waited for DMA {6:0.0} ms, digest {7:0.0} ms', $mode, $pass, ($bytes / $wall / 1e6), $bytes, $wall, (& $sum 2), (& $sum 3), (& $sum 4))
                "  $t"; $results.Add($t)
            }
        }
        "  distinct digests: $($seen.Count) of $($rows.Count)"
    }
}
finally {
    # ---- Put back and compare
    if (& $ask "pidof $app || true") { $null = & $ask "am force-stop $app" }
    $after = Get-Inventory
    $temp = "/data/local/tmp/ring-stream-$stamp"; $null = & $ask "mkdir -p $temp"
    foreach ($path in @($saved.Keys)) {
        if ($after[$path] -ceq $before[$path]) { continue }
        $null = & $Adb push -Api -Device $device $saved[$path] "$temp/restore"
        $null = & $ask "run-as $app cp $temp/restore $path"; "restored from the PC copy: $path"
    }
    $null = & $ask "rm -rf $temp"
    foreach ($path in @($after.Keys)) { if (!$before.Contains($path) -and $mine -ccontains $path) { $null = & $ask "run-as $app rm -f $path"; "removed: $path" } }
    $final = Get-Inventory
    $differs = @($before.Keys | Where-Object { $final[$_] -cne $before[$_] }); $extra = @($final.Keys | Where-Object { !$before.Contains($_) })
    "restore: $($before.Count) files before, $($final.Count) after; changed or missing: $($differs.Count); new: $($extra.Count)"
    $differs | ForEach-Object { "  differs: $_" }; $extra | ForEach-Object { "  new: $_" }
    Show-State 'at the end'
    foreach ($key in $settings.Keys) { $global:PSDefaultParameterValues.Remove("adb.ps1:$key") }
}
$results
