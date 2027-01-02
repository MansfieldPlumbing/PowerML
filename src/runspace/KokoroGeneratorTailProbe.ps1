#requires -Version 7.0
# Device harness for the emitted generator tail job (src/jobs/Kokoro.GeneratorTailRun.ps1).
# One unsigned-PD session, one handle; Runs invocations of method 2 (sc 0x02040100). Run 0's
# whole output buffer is saved for host verification; every run's PCM must be identical.
# The PCM is then played once through AAudio at 24 kHz mono.
param([switch]$BindingsOnly)

# The existing native search-path binding is shared with test harnesses that
# own the entire process. It changes the process environment for its lifetime.
function Set-KokoroNativeSearchPath {
    param([Parameter(Mandatory)][object]$Abi, [Parameter(Mandatory)][string]$Search,
          [scriptblock]$OnBound)
    $marshal = [Runtime.InteropServices.Marshal]
    $libc = [Runtime.InteropServices.NativeLibrary]::Load('libc.so')
    $valuePtr = [IntPtr]::Zero
    try {
        $setenv = & $Abi.BindExport $libc 'setenv' ([int]) ([Type[]]@([IntPtr], [IntPtr], [int]))
        if ($OnBound) { & $OnBound }
        $valuePtr = $marshal::StringToCoTaskMemUTF8($Search)
        foreach ($name in 'ADSP_LIBRARY_PATH', 'DSP_LIBRARY_PATH') {
            [Environment]::SetEnvironmentVariable($name, $Search)
            $namePtr = $marshal::StringToCoTaskMemUTF8($name)
            try {
                if ($setenv.Invoke($namePtr, $valuePtr, 1) -ne 0) { throw 'DSP search path configuration failed' }
            }
            finally { $marshal::FreeCoTaskMem($namePtr) }
        }
    }
    finally {
        if ($valuePtr -ne [IntPtr]::Zero) { $marshal::FreeCoTaskMem($valuePtr) }
        [Runtime.InteropServices.NativeLibrary]::Free($libc)
    }
}
if ($BindingsOnly) { return }

$activityHost = Get-Variable -Name Activity -ValueOnly -ErrorAction Ignore
$hostFiles = if ($null -ne $activityHost) { $activityHost.FilesDir.AbsolutePath } else { $PSScriptRoot }
$root = [IO.Path]::Combine($hostFiles, 'kokoro')
$dir = [IO.Path]::Combine($root, 'generator-tail')
$receipt = [IO.Path]::Combine($dir, 'receipt.txt')
$lines = [Collections.Generic.List[string]]::new()
$lines.Add('Job=kokoro-generator-tail')
$inv = [Globalization.CultureInfo]::InvariantCulture
# Written before any loading: an empty receipt means initialization did not reach this point.
[IO.File]::WriteAllLines($receipt, @('Job=kokoro-generator-tail', "Started=$([DateTime]::UtcNow.ToString('o', $inv))"))
function Write-KokoroProbeStage {
    param([string] $Stage)
    [IO.File]::AppendAllText($receipt, "ProbeStage=$Stage`n")
}
$Marshal = [Runtime.InteropServices.Marshal]; $native = [IntPtr]::Zero; $opened = $false; $handle = [uint64]0
$pins = [Collections.Generic.List[object]]::new(); $allocations = [Collections.Generic.List[object]]::new()
$passed = $false; $stream = $null; $audio = $null
$workspace = [IntPtr]::Zero
$workspaceLibc = [IntPtr]::Zero
$managedResident = $false
$sharedPayloads = [Collections.Generic.List[object]]::new()
$managedProgram = $null
$mappedWeights = $null
$progressShell = $null
$progressAsync = $null
try {
    $kv = @{}; foreach ($l in [IO.File]::ReadAllLines([IO.Path]::Combine($dir, 'spec.txt'))) { $p = $l.Split('=', 2); if ($p.Count -eq 2) { $kv[$p[0]] = $p[1] } }
    # Silent: verify and time only; nothing reaches the speaker.
    $silent = $kv.ContainsKey('Silent')
    $load = { param([string]$Name, [object[]]$Arguments)
        $ast = [Management.Automation.Language.Parser]::ParseFile([IO.Path]::Combine($root, $Name), [ref]$null, [ref]$null)
        $ast.GetScriptBlock().InvokeReturnAsIs($Arguments) }
    Write-KokoroProbeStage 'BindingsBegin'
    $abi = & $load 'Native.Binding.psm1' @()
    Write-KokoroProbeStage 'BindingsReady'
    $so = [IO.Path]::Combine($root, 'dsp', 'libkokoro_generator_tail_skel.so')
    $libraryName = [IO.Path]::GetFileName($so)
    if ($kv.GeneratorAssembly) {
        if ($kv.GeneratorAssembly -notmatch '^[0-9a-f]{32}$') { throw 'Invalid probe identifier' }
        $loadTime = [Diagnostics.Stopwatch]::StartNew()
        $assembly = [Reflection.Assembly]::LoadFrom([IO.Path]::Combine($dir, 'Kokoroku.dll'))
        $generator = $assembly.GetType('Kokoroku.Generator', $true)
        $libraryName = "libkokoroku_$($kv.GeneratorAssembly).so"
        $managedProgram = [IO.Path]::Combine($root, 'dsp', $libraryName)
        $so = $managedProgram
        $program = $generator.GetMethod('OpenProgram').Invoke($null, $null)
        try {
            $file = [IO.File]::Open($so, 'CreateNew', 'Write', 'None')
            try { $program.CopyTo($file) } finally { $file.Dispose() }
        } finally { $program.Dispose() }
        $layoutReader = [IO.StreamReader]::new($generator.GetMethod('OpenLayout').Invoke($null, $null))
        try { $embedded = [Text.Json.JsonDocument]::Parse($layoutReader.ReadToEnd()) } finally { $layoutReader.Dispose() }
        foreach ($key in 'Tiles','InputBytes','OutputBytes','PcmOffset','Samples') {
            $kv[$key] = $embedded.RootElement.GetProperty($key).GetInt64()
        }
        $validPcmField = [Text.Json.JsonElement]::new()
        if ($embedded.RootElement.TryGetProperty('ValidPcmOffset', [ref]$validPcmField)) {
            $kv['ValidPcmOffset'] = $validPcmField.GetInt32()
        }
        $documentStreamField = [Text.Json.JsonElement]::new()
        $hasStreamEntry = $embedded.RootElement.TryGetProperty('DocumentStream', [ref]$documentStreamField) -and $documentStreamField.GetBoolean()
        if ($kv.ContainsKey('StreamDocument') -and $hasStreamEntry) {
            $slotBytes = $embedded.RootElement.GetProperty('StreamSlotBytes').GetInt32()
            $tablesAt = $embedded.RootElement.GetProperty('StreamTablesOffset').GetInt32()
            $pcmAt = $embedded.RootElement.GetProperty('StreamPcmOffset').GetInt32()
            if ($tablesAt -lt $kv.InputBytes -or $pcmAt -ne $tablesAt + 1703936 -or $slotBytes -lt 128 + $pcmAt + 320 * $kv.Tiles) {
                throw 'Invalid stream slot layout.'
            }
        }
        if ($kv.ContainsKey('StreamDocument') -and !$hasStreamEntry) {
            throw 'Embedded generator lacks the document stream entry.'
        }
        $managedResident = $kv.ContainsKey('ResidentPayloads')
        if ($managedResident -and !$embedded.RootElement.GetProperty('ResidentPayloads').GetBoolean()) { throw 'Embedded generator lacks resident payload entry.' }
        $embedded.Dispose()
        $readPayload = { param($name)
            $resource = $generator.GetMethod("Open$name").Invoke($null, $null)
            try {
                $bytes = [byte[]]::new($resource.Length)
                $resource.ReadExactly($bytes, 0, $bytes.Length)
                ,$bytes
            } finally { $resource.Dispose() }
        }
        if (!$managedResident) {
            $wts = & $readPayload Weights
            $tbl = & $readPayload Tables
        }
        $loadTime.Stop()
        $payloadInfo = if ($managedResident) { "ManagedResident=True" } else { "WeightBytes=$($wts.Length) TableBytes=$($tbl.Length)" }
        $lines.Add("AndroidAssembly=$($assembly.GetName().Name) Program=$libraryName $payloadInfo PrepareMs=$($loadTime.Elapsed.TotalMilliseconds)")
    }
    $tiles = [int]$kv.Tiles; $runs = [int]$kv.Runs; $outputBytes = [int]$kv.OutputBytes; $pcmOffset = [int]$kv.PcmOffset; $samples = [int]$kv.Samples
    # Serve=True: the resident job listener below instead of one job; each request carries its own job fields.
    $serve = $kv.ContainsKey('Serve')
    # Speech=True: text to WAV in this runspace (the speech mode below) with this job's generator library.
    $speech = $kv.ContainsKey('Speech')
    # Procedural=True: direct procedural crouton synthesis (zero ALBERT, zero Decoder calls)
    $procedural = $kv.ContainsKey('Procedural')
    if (-not $serve -and ($tiles -lt 1 -or $tiles -gt 32768 -or $runs -lt 1 -or $runs -gt 121 -or $samples -lt 1 -or $pcmOffset + 2 * $samples -gt $outputBytes)) { throw 'Spec out of range' }
    $lines.Add("Tiles=$tiles Runs=$runs Samples=$samples")
    $lines.Add('LibrarySHA256=' + [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($so))))
    $search = [IO.Path]::Combine($root, 'dsp') + ';/vendor/lib/rfsa/adsp;/vendor/dsp/cdsp;/dsp'
    Write-KokoroProbeStage 'SearchPathBegin'
    Set-KokoroNativeSearchPath -Abi $abi -Search $search -OnBound { Write-KokoroProbeStage 'SetenvBound' }
    Write-KokoroProbeStage 'SearchPathReady'
    $native = [Runtime.InteropServices.NativeLibrary]::Load('libcdsprpc.so')
    Write-KokoroProbeStage 'RpcLibraryReady'
    $fn = { param($Name, $ReturnType, $Parameters)
        $Marshal::GetDelegateForFunctionPointer([Runtime.InteropServices.NativeLibrary]::GetExport($native, $Name), (& $abi.NewDelegateType ('GeneratorTail_' + $Name) $ReturnType $Parameters)) }
    $control = & $fn 'remote_session_control' ([int]) ([Type[]]@([uint32], [IntPtr], [uint32]))
    $open    = & $fn 'remote_handle64_open'    ([int]) ([Type[]]@([IntPtr], ([uint64]).MakeByRefType()))
    $invoke  = & $fn 'remote_handle64_invoke'  ([int]) ([Type[]]@([uint64], [uint32], [IntPtr]))
    $close   = & $fn 'remote_handle64_close'   ([int]) ([Type[]]@([uint64]))
    $pin = { param([byte[]]$Bytes) $g = [Runtime.InteropServices.GCHandle]::Alloc($Bytes, [Runtime.InteropServices.GCHandleType]::Pinned); $pins.Add($g); $g.AddrOfPinnedObject() }
    $cfg = $Marshal::AllocHGlobal(8); $allocations.Add($cfg)
    $Marshal::WriteInt32($cfg, 0, 3); $Marshal::WriteInt32($cfg, 4, 1)
    try {
        $capability = & $fn 'remote_handle_control' ([int]) ([Type[]]@([uint32], [IntPtr], [uint32]))
        $dspCap = $Marshal::AllocHGlobal(12); $allocations.Add($dspCap)
        foreach ($dspAttr in @(@(1,'UnsignedPd'),@(3,'Hvx128'),@(4,'VtcmPage'),@(5,'VtcmCount'),@(6,'ArchVer'),@(7,'HmxDepth'),@(8,'HmxSpatial'))) {
            $Marshal::WriteInt32($dspCap, 0, 3); $Marshal::WriteInt32($dspCap, 4, $dspAttr[0]); $Marshal::WriteInt32($dspCap, 8, 0)
            $dspRc = [int]$capability.DynamicInvoke([object[]]@([uint32]2, $dspCap, [uint32]12))
            $lines.Add(('DspInfo {0}=0x{1:X} rc={2}' -f $dspAttr[1], $Marshal::ReadInt32($dspCap, 8), $dspRc))
        }
    } catch { $lines.Add('DspInfo failed: ' + $_.Exception.Message) }
    Write-KokoroProbeStage 'SessionControlBegin'
    $rc = [int]$control.DynamicInvoke([object[]]@([uint32]2, $cfg, [uint32]8))
    if ($kv.ContainsKey('FeedProgress')) { Write-KokoroProbeStage 'SessionControlReturned' }
    $lines.Add("UnsignedPdRc=$rc"); if ($rc -ne 0) { throw 'Unsigned PD configuration failed' }
    $uri = [Text.Encoding]::UTF8.GetBytes("file:///${libraryName}?kokoro_generator_tail_skel_handle_invoke&_modver=1.0&_dom=cdsp" + [char]0)
    $oa = [object[]]@((& $pin $uri), [uint64]0)
    if ($kv.ContainsKey('FeedProgress')) { Write-KokoroProbeStage 'HandleOpenBegin' }
    $rc = [int]$open.DynamicInvoke($oa)
    if ($kv.ContainsKey('FeedProgress')) { Write-KokoroProbeStage 'HandleOpenReturned' }
    $lines.Add("OpenRc=$rc"); if ($rc -ne 0) { throw 'Kernel library open failed' }
    $handle = [uint64]$oa[1]; $opened = $true
    # One job on an open handle: method 2 (sc 0x02040100) with the tile count, input, weights, tables and an output
    # buffer, JobRuns times. Keep the first result and compare each subsequent PCM hash to it.
    $runJob = { param([uint64]$JobHandle, [int]$JobTiles, [byte[]]$JobInput, [byte[]]$JobWeights, [byte[]]$JobTables, [int]$JobOutputBytes, [int]$JobPcmOffset, [int]$JobSamples, [int]$JobRuns, [switch]$PcmOnly)
        $out = [byte[]]::new($JobOutputBytes)
        $bufs = @(([BitConverter]::GetBytes([uint32]$JobTiles)), $JobInput, $JobWeights, $JobTables, $out)
        $jobPins = [Collections.Generic.List[object]]::new(); $jobBlock = $Marshal::AllocHGlobal(16 * $bufs.Count)
        $jobLines = [Collections.Generic.List[string]]::new(); $jobTicks = [Collections.Generic.List[long]]::new(); $jobOk = $true; $firstHash = $null; $firstOutput = $null
        try {
            for ($i = 0; $i -lt $bufs.Count; $i++) {
                $g = [Runtime.InteropServices.GCHandle]::Alloc($bufs[$i], [Runtime.InteropServices.GCHandleType]::Pinned); $jobPins.Add($g)
                $Marshal::WriteIntPtr($jobBlock, 16 * $i, $g.AddrOfPinnedObject()); $Marshal::WriteInt64($jobBlock, 16 * $i + 8, [long]$bufs[$i].Length)
            }
            for ($run = 0; $run -lt $JobRuns; $run++) {
                $sw = [Diagnostics.Stopwatch]::StartNew()
                $rc = [int]$invoke.DynamicInvoke([object[]]@($JobHandle, [uint32]0x02040100, $jobBlock))
                $sw.Stop()
                $stage = [BitConverter]::ToInt32($out, 36); $done = [BitConverter]::ToInt32($out, 44)
                $dt = [long]([BitConverter]::ToUInt64($out, 8) - [BitConverter]::ToUInt64($out, 0))
                $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([IO.MemoryStream]::new($out, $JobPcmOffset, 2 * $JobSamples, $false)))
                if ($run -eq 0) {
                    $firstHash = $hash
                    if ($PcmOnly) {
                        $firstOutput = [byte[]]::new(2 * $JobSamples)
                        [Buffer]::BlockCopy($out, $JobPcmOffset, $firstOutput, 0, $firstOutput.Length)
                    } else {
                        $firstOutput = [byte[]]$out.Clone()
                    }
                }
                if ($rc -ne 0 -or $stage -ne 7 -or $done -ne 1 -or $hash -ne $firstHash) { $jobOk = $false }
                if ($rc -eq 0 -and $done -eq 1) { $jobTicks.Add($dt) }
                $jobLines.Add("Run=$run InvokeRc=$rc Stage=$stage Done=$done RegionTicks=$dt InvokeMs=$($sw.Elapsed.TotalMilliseconds.ToString('F3', $inv)) PcmSHA256=$hash")
                if ($rc -ne 0) { break }
            }
        }
        finally { foreach ($g in $jobPins) { $g.Free() }; $Marshal::FreeHGlobal($jobBlock) }
        $medianMs = $null
        if ($jobTicks.Count) { $sorted = $jobTicks.ToArray(); [Array]::Sort($sorted); $medianMs = $sorted[[int][math]::Floor($sorted.Count / 2)] / 19200.0 }
        [pscustomobject]@{ Ok = $jobOk; Output = $firstOutput; PcmSHA256 = $firstHash; MedianMs = $medianMs; Lines = $jobLines.ToArray() }
    }

    if ($serve) {
        # Resident job listener: this session and handle stay open; requests arrive on the abstract socket kokoro-jobs.
        # Frames: int32 header length, UTF-8 JSON header, then the header's blobs. Inputs are cached by SHA-256, so
        # unchanged weights, tables and skel never cross again. A random token in app-private storage must open every
        # request: any process on the phone can reach an abstract socket, and only the app and run-as can read the token.
        $token = [Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(32))
        $tokenPath = [IO.Path]::Combine($dir, 'listener-token.txt')
        [IO.File]::WriteAllText($tokenPath, $token)
        $skelHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($so)))
        $cache = [Collections.Generic.Dictionary[string,byte[]]]::new([StringComparer]::Ordinal)
        $listener = [Net.Sockets.Socket]::new([Net.Sockets.AddressFamily]::Unix, [Net.Sockets.SocketType]::Stream, [Net.Sockets.ProtocolType]::Unspecified)
        $respond = { param($Writer, [hashtable]$Header, [byte[]]$Payload)
            $headerBytes = [Text.Encoding]::UTF8.GetBytes(($Header | ConvertTo-Json -Compress -Depth 4))
            $Writer.Write([int]$headerBytes.Length); $Writer.Write($headerBytes); if ($null -ne $Payload) { $Writer.Write($Payload) }; $Writer.Flush() }
        try {
            $listener.Bind([Net.Sockets.UnixDomainSocketEndPoint]::new([string][char]0 + 'kokoro-jobs')); $listener.Listen(1)
            $lines.Add('Listening=kokoro-jobs'); [IO.File]::WriteAllLines($receipt, $lines)
            $serving = $true; $jobs = 0
            while ($serving) {
                $client = $listener.Accept()
                $network = [Net.Sockets.NetworkStream]::new($client, $true)
                $reader = [IO.BinaryReader]::new($network); $writer = [IO.BinaryWriter]::new($network)
                try {
                    while ($serving) {
                        # Wait for this client's next request or a new connection. A new connection replaces an idle
                        # one, so a client that went away without closing can never block the listener.
                        $ready = [Collections.Generic.List[Net.Sockets.Socket]]::new(); $ready.Add($client); $ready.Add($listener)
                        [Net.Sockets.Socket]::Select($ready, $null, $null, -1)
                        if ($ready.Contains($listener)) { break }
                        $length = $reader.ReadInt32()
                        if ($length -lt 2 -or $length -gt 1048576) { throw 'Request header length out of range.' }
                        $request = [Text.Encoding]::UTF8.GetString($reader.ReadBytes($length)) | ConvertFrom-Json -AsHashtable
                        if ([string]$request.Token -cne $token) { & $respond $writer @{ Ok = $false; Error = 'Token mismatch.' } $null; break }
                        foreach ($blob in @($request.Blobs)) {
                            $bytes = $reader.ReadBytes([int]$blob.Bytes)
                            if ($bytes.Length -ne [int]$blob.Bytes -or [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)) -cne [string]$blob.Sha256) { throw 'Request blob integrity mismatch.' }
                            $cache[[string]$blob.Sha256] = $bytes
                        }
                        if ($request.Op -ceq 'stop') { & $respond $writer @{ Ok = $true; Jobs = $jobs } $null; $serving = $false; break }
                        if ($request.Op -ceq 'ping') { & $respond $writer @{ Ok = $true; Jobs = $jobs; Skel = $skelHash; Held = @($cache.Keys) } $null; continue }
                        if ($request.Op -cne 'job') { & $respond $writer @{ Ok = $false; Error = 'Unknown operation.' } $null; continue }
                        $keys = @([string]$request.Skel, [string]$request.Activations, [string]$request.Weights, [string]$request.Tables)
                        $missing = @($keys | Where-Object { -not $cache.ContainsKey($_) })
                        if ($missing.Count) { & $respond $writer @{ Ok = $false; Missing = $missing } $null; continue }
                        if ($keys[0] -cne $skelHash) {
                            # A different kernel: close the handle, replace the skel and open it again.
                            if ($opened) { $null = $close.DynamicInvoke([object[]]@($handle)); $opened = $false }
                            [IO.File]::WriteAllBytes($so, $cache[$keys[0]])
                            $oa = [object[]]@((& $pin $uri), [uint64]0); $rc = [int]$open.DynamicInvoke($oa)
                            if ($rc -ne 0) { throw "Kernel library open failed: $rc" }
                            $handle = [uint64]$oa[1]; $opened = $true; $skelHash = $keys[0]
                        }
                        $jobTiles = [int]$request.Tiles; $jobRuns = [int]$request.Runs; $jobOutputBytes = [int]$request.OutputBytes; $jobPcmOffset = [int]$request.PcmOffset; $jobSamples = [int]$request.Samples
                        $act = $cache[$keys[1]]; $wts = $cache[$keys[2]]; $tbl = $cache[$keys[3]]
                        if ($jobTiles -lt 1 -or $jobTiles -gt 32768 -or $jobRuns -lt 1 -or $jobRuns -gt 121 -or $jobSamples -lt 1 -or $jobPcmOffset + 2 * $jobSamples -gt $jobOutputBytes -or $act.Length -ne [long]$request.InputBytes) { throw 'Job fields out of range.' }
                        $job = & $runJob $handle $jobTiles $act $wts $tbl $jobOutputBytes $jobPcmOffset $jobSamples $jobRuns
                        $jobOk = $job.Ok; $jobLines = $job.Lines; $medianMs = $job.MedianMs; $firstOutput = $job.Output
                        $jobs++
                        # Only the requested ranges of run 0's buffer cross back, concatenated in request order.
                        $ranges = @(foreach ($range in @($request.Ranges)) { ,([long[]]@($range[0], $range[1])) })
                        $returned = [IO.MemoryStream]::new()
                        foreach ($range in $ranges) {
                            if ($range[0] -lt 0 -or $range[1] -lt 0 -or $range[0] + $range[1] -gt $firstOutput.Length) { throw 'Output range out of bounds.' }
                            $returned.Write($firstOutput, [int]$range[0], [int]$range[1])
                        }
                        $payload = $returned.ToArray()
                        & $respond $writer @{ Ok = $jobOk; Lines = $jobLines; MedianRegionMs = $medianMs; OutputBytes = $payload.Length; BufferBytes = $firstOutput.Length
                            OutputSha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($payload)) } $payload
                        # Keep this job's skel, weights and tables; activations change with every job.
                        foreach ($key in @($cache.Keys)) { if ($key -cne $keys[0] -and $key -cne $keys[2] -and $key -cne $keys[3]) { [void]$cache.Remove($key) } }
                    }
                }
                catch [IO.EndOfStreamException] { }
                catch { try { & $respond $writer @{ Ok = $false; Error = $_.Exception.Message } $null } catch { } }
                finally { $client.Dispose() }
            }
            $lines.Add("Served=$jobs")
        }
        finally { $listener.Dispose(); if ([IO.File]::Exists($tokenPath)) { [IO.File]::Delete($tokenPath) } }
        $passed = $true
    }
    if ($procedural) {
        # Direct Procedural Mode: stream pre-quantized 512-channel croutons and pitch curve directly
        # Zero ALBERT, zero Decoder calls. Runs purely on Hexagon Generator Tail.
        $generatorTables = [IO.File]::ReadAllBytes([IO.Path]::Combine($dir, 'tables.bin'))
        $generatorWeights = [IO.File]::ReadAllBytes([IO.Path]::Combine($dir, 'weights.bin'))
        $proceduralCroutons = [IO.File]::ReadAllBytes([IO.Path]::Combine($dir, 'procedural-croutons.bin'))
        $f0Bytes = [IO.File]::ReadAllBytes([IO.Path]::Combine($dir, 'procedural-f0.bin'))
        $speechTicks = [int]($f0Bytes.Length / 4)
        $pitch = [float[]]::new($speechTicks)
        [Buffer]::BlockCopy($f0Bytes, 0, $pitch, 0, $f0Bytes.Length)
        
        $noiseOffset = if ($kv.ContainsKey('NoiseOffset')) { [long]$kv.NoiseOffset } else { 986880L }
        $noiseScale = if ($kv.ContainsKey('NoiseScale')) { [int]$kv.NoiseScale } else { 5417 }
        $seed = if ($kv.ContainsKey('Seed')) { [uint32]$kv.Seed } else { 1u }
        
        $wave = [IO.Path]::Combine($dir, 'speech.wav')
        if ([IO.File]::Exists($wave)) { [IO.File]::Delete($wave) }
        $speechPcm = $null; $speechHash = $null; $allOk = $true
        
        Import-Module ([IO.Path]::Combine($root, 'Kokoro.CaptureKernels.psm1'))
        
        for ($run = 0; $run -lt $runs; $run++) {
            $total = [Diagnostics.Stopwatch]::StartNew()
            $clock = [Diagnostics.Stopwatch]::StartNew()
            $generatorInput = ConvertTo-KokoroGeneratorInput -XCroutons $proceduralCroutons -Pitch $pitch -Ticks $speechTicks -InputBytes ([long]$kv.InputBytes) -NoiseOffset $noiseOffset -Seed $seed -NoiseScale $noiseScale
            $packMs = $clock.Elapsed.TotalMilliseconds
            
            $clock.Restart()
            $generatorJob = & $runJob $handle $tiles $generatorInput $generatorWeights $generatorTables $outputBytes $pcmOffset $samples 1 -PcmOnly
            $generatorMs = $clock.Elapsed.TotalMilliseconds
            
            if (-not $generatorJob.Ok) { throw "Generator job failed: $($generatorJob.Lines -join ' ')" }
            $pcm = ConvertFrom-KokoroPcm16 -Output $generatorJob.Output -Offset 0 -Samples $samples
            $hash = $generatorJob.PcmSHA256
            $totalMs = $total.Elapsed.TotalMilliseconds
            
            if ($run -eq 0) {
                $speechHash = $hash; $speechPcm = $pcm
                # Write 24 kHz WAV
                $ms = [IO.MemoryStream]::new(); $bw = [IO.BinaryWriter]::new($ms)
                $n = $samples
                $bw.Write([Text.Encoding]::ASCII.GetBytes('RIFF')); $bw.Write([int](36 + 2 * $n)); $bw.Write([Text.Encoding]::ASCII.GetBytes('WAVEfmt '))
                $bw.Write([int]16); $bw.Write([int16]1); $bw.Write([int16]1); $bw.Write([int]24000); $bw.Write([int]48000); $bw.Write([int16]2); $bw.Write([int16]16)
                $bw.Write([Text.Encoding]::ASCII.GetBytes('data')); $bw.Write([int](2 * $n))
                $rawPcmBytes = [byte[]]::new(2 * $n)
                [Buffer]::BlockCopy($generatorJob.Output, 0, $rawPcmBytes, 0, 2 * $n)
                $bw.Write($rawPcmBytes, 0, 2 * $n); $bw.Flush()
                [IO.File]::WriteAllBytes($wave, $ms.ToArray())
            } elseif ($hash -cne $speechHash) { $allOk = $false }
            
            $lines.Add("ProceduralSpeech Run=$run Ticks=$speechTicks AudioSeconds=$(($samples / 24000.0).ToString('F3', $inv)) PackMs=$($packMs.ToString('F2', $inv)) GeneratorDspMs=$($generatorJob.MedianMs.ToString('F2', $inv)) TotalMs=$($totalMs.ToString('F2', $inv)) PcmSHA256=$hash")
            [IO.File]::WriteAllLines($receipt, $lines)
        }
        
        $lines.Add("SpeechWav=speech.wav SHA256=$([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($wave))))")
        if ($allOk -and -not $silent) {
            $audio = & $load 'Audio.AAudio.psm1' @($abi)
            $stream = & $audio.Open 24000 1
            $playClock = [Diagnostics.Stopwatch]::StartNew()
            $written = & $audio.Write $stream $speechPcm $playClock
            $drain = & $audio.Drain $stream 30000
            $lines.Add("Played=True WrittenFrames=$written DrainResult=$drain PlaybackMs=$($playClock.Elapsed.TotalMilliseconds.ToString('F1', $inv))")
        }
        $passed = $allOk
    }
    elseif ($speech) {
        # Text to WAV in this runspace: our phonemizer, the stock front end (the host port in Library mode, its numeric
        # kernels prebuilt on the host) on the CPU, then the decoder in chunks and this job's depth-first generator on the
        # DSP, both packed by Kokoro.CaptureKernels.psm1 as the host renderer packs them. speech-pack.json (written by
        # Invoke-KokoroPhoneSpeech) holds the decoder job's layout, the units and the noise seed; the text is in
        # speech-text.txt. Every run times each stage; run 0 writes speech.wav and later runs must give the same PCM.
        $pack = [IO.File]::ReadAllText([IO.Path]::Combine($dir, 'speech-pack.json')) | ConvertFrom-Json -AsHashtable
        $frontRoot = [IO.Path]::Combine($hostFiles, 'kokoro-frontend')
        $clock = [Diagnostics.Stopwatch]::StartNew()
        Import-Module ([IO.Path]::Combine($root, 'Kokoro.CaptureKernels.psm1'))
        $phonemize = [Reflection.Assembly]::LoadFrom([IO.Path]::Combine($frontRoot, 'build/prebuilt/Phonemizer.dll')).GetType('CoreDriver', $true).GetMethod('Run').CreateDelegate([Func[string,object]])
        $port = New-Module -Name KokoroSpeechFrontEnd -ArgumentList ([IO.Path]::Combine($frontRoot, 'tools/Invoke-KokoroPrecomputedDecoder.ps1')), ([IO.Path]::Combine($frontRoot, 'build/speech-port')), 8, ([IO.Path]::Combine($frontRoot, 'build/prebuilt/Kokoro.OfflineRender.dll')) -ScriptBlock {
            param([string] $Reference, [string] $Output, [int] $WorkerThreads, [string] $Prebuilt)
            . $Reference -Mode Library -OutputDirectory $Output -Threads $WorkerThreads -CompiledAssembly $Prebuilt
            Export-ModuleMember -Function Invoke-OfflineSpeech, Write-OfflineWave }
        $lines.Add("SpeechLoadMs=$($clock.Elapsed.TotalMilliseconds.ToString('F1', $inv))")
        # The decoder's library under its own name beside the generator's, on a second handle of this session.
        [IO.File]::Copy([IO.Path]::Combine($dir, 'decoder.so'), [IO.Path]::Combine($root, 'dsp', 'libkokoro_decoder_skel.so'), $true)
        $decoderUri = [Text.Encoding]::UTF8.GetBytes('file:///libkokoro_decoder_skel.so?kokoro_generator_tail_skel_handle_invoke&_modver=1.0&_dom=cdsp' + [char]0)
        $decoderOpen = [object[]]@((& $pin $decoderUri), [uint64]0); $rc = [int]$open.DynamicInvoke($decoderOpen)
        $lines.Add("DecoderOpenRc=$rc"); if ($rc -ne 0) { throw 'Decoder library open failed' }
        $decoderHandle = [uint64]$decoderOpen[1]
        try {
            $read = { param([string]$Name) , [IO.File]::ReadAllBytes([IO.Path]::Combine($dir, $Name)) }
            $decoderTables = & $read 'decoder-tables.bin'; $decoderWeights = & $read 'decoder-weights.bin'; $coefficients = & $read 'decoder-coefficients.bin'
            $generatorTables = & $read 'tables.bin'; $generatorWeights = & $read 'weights.bin'
            $text = [IO.File]::ReadAllText([IO.Path]::Combine($dir, 'speech-text.txt')).Trim()
            $wave = [IO.Path]::Combine($dir, 'speech.wav'); if ([IO.File]::Exists($wave)) { [IO.File]::Delete($wave) }
            $speechPcm = $null; $speechHash = $null; $allOk = $true
            for ($run = 0; $run -lt $runs; $run++) {
                $total = [Diagnostics.Stopwatch]::StartNew()
                $clock.Restart(); $phonemes = [string]$phonemize.Invoke($text).KokoroPhones; $phonemizeMs = $clock.Elapsed.TotalMilliseconds
                if ($pack['FloatSynthesis']) {
                    $clock.Restart()
                    $floatSpeech = Invoke-OfflineSpeech -Phonemes $phonemes -Voice $pack.Voice
                    $pcm = [float[]]$floatSpeech.Pcm
                    if ($pcm.Length -ne $samples) { throw "Float synthesis returned $($pcm.Length) samples, expected $samples." }
                    $speechTicks = $floatSpeech.F0.Length
                    $frontMs = 0; $decoderMs = 0; $generatorMs = 0
                    $decoded = @{ DspMs=0; Chunks=0 }; $generatorJob = @{ MedianMs=0 }
                    $pcmBytes = [byte[]]::new($pcm.Length * 4)
                    [Buffer]::BlockCopy($pcm, 0, $pcmBytes, 0, $pcmBytes.Length)
                    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($pcmBytes))
                    $lines.Add("FloatSynthesisMs=$($clock.Elapsed.TotalMilliseconds.ToString('F1', $inv)) Run=$run")
                } else {
                    $clock.Restart(); $front = Invoke-OfflineSpeech -Phonemes $phonemes -Voice $pack.Voice -SkipDecoder; $frontMs = $clock.Elapsed.TotalMilliseconds
                    $speechTicks = 2 * [int](([int[]]$front.Durations | Measure-Object -Sum).Sum)
                    if ($speechTicks -ne [int]$pack.Ticks) { throw "The front end gave $speechTicks ticks; this generator library renders $($pack.Ticks)." }
                    $clock.Restart()
                    # Span decoder (DecoderDelayTicks > 0): one job for the whole text, x moved back by its output delay.
                    if ([int]$pack.DecoderDelayTicks -gt 0) {
                        $decoderInput = ConvertTo-KokoroDecoderInput -Aligned ([float[]]$front.Aligned) -Pitch ([float[]]$front.F0) -Energy ([float[]]$front.N) -Capacity $pack.DecoderCapacity -Tiles $pack.DecoderTiles -InputBytes $pack.DecoderInputBytes -FramesOffset $pack.DecoderFramesOffset -AsrScales ([double[]]$pack.AsrScales) -F0CurveScale $pack.F0CurveScale -NCurveScale $pack.NCurveScale -Coefficients $coefficients -CoefficientsOffset $pack.DecoderCoefficientsOffset
                        $decoderJob = & $runJob $decoderHandle $pack.DecoderTiles $decoderInput $decoderWeights $decoderTables $pack.DecoderOutputBytes $pack.DecoderPcmOffset $pack.DecoderSamples 1
                        if (-not $decoderJob.Ok) { throw "Decoder job failed: $($decoderJob.Lines -join ' ')" }
                        $decoded = [pscustomobject]@{ XCroutons = (ConvertFrom-KokoroDelayedCroutons -Output $decoderJob.Output -Offset $pack.DecoderOutputOffset -Ticks $speechTicks -DelayTicks ([int]$pack.DecoderDelayTicks)); DspMs = $decoderJob.MedianMs; Chunks = 1 }
                    } else {
                    $decoded = Invoke-KokoroDecoderChunks -Aligned ([float[]]$front.Aligned) -Pitch ([float[]]$front.F0) -Energy ([float[]]$front.N) -Capacity $pack.DecoderCapacity -RunChunk {
                        param([float[]]$ChunkAligned, [float[]]$ChunkPitch, [float[]]$ChunkEnergy)
                        $chunkInput = ConvertTo-KokoroDecoderInput -Aligned $ChunkAligned -Pitch $ChunkPitch -Energy $ChunkEnergy -Capacity $pack.DecoderCapacity -Tiles $pack.DecoderTiles -InputBytes $pack.DecoderInputBytes -FramesOffset $pack.DecoderFramesOffset -AsrScales ([double[]]$pack.AsrScales) -F0CurveScale $pack.F0CurveScale -NCurveScale $pack.NCurveScale -Coefficients $coefficients -CoefficientsOffset $pack.DecoderCoefficientsOffset
                        $chunkJob = & $runJob $decoderHandle $pack.DecoderTiles $chunkInput $decoderWeights $decoderTables $pack.DecoderOutputBytes $pack.DecoderPcmOffset $pack.DecoderSamples 1
                        if (-not $chunkJob.Ok) { throw "Decoder job failed: $($chunkJob.Lines -join ' ')" }
                        [pscustomobject]@{ Output = $chunkJob.Output; OutputOffset = $pack.DecoderOutputOffset; DspMs = $chunkJob.MedianMs } }
                    }
                    $decoderMs = $clock.Elapsed.TotalMilliseconds
                    $clock.Restart()
                    $generatorInput = ConvertTo-KokoroGeneratorInput -XCroutons $decoded.XCroutons -Pitch ([float[]]$front.F0) -Ticks $speechTicks -InputBytes ([long]$kv.InputBytes) -NoiseOffset $pack.NoiseOffset -Seed $pack.Seed -NoiseScale $pack.NoiseScale
                    $generatorJob = & $runJob $handle $tiles $generatorInput $generatorWeights $generatorTables $outputBytes $pcmOffset $samples 1 -PcmOnly
                    if (-not $generatorJob.Ok) { throw "Generator job failed: $($generatorJob.Lines -join ' ')" }
                    $pcm = ConvertFrom-KokoroPcm16 -Output $generatorJob.Output -Offset 0 -Samples $samples
                    $generatorMs = $clock.Elapsed.TotalMilliseconds
                    $hash = $generatorJob.PcmSHA256
                }
                $totalMs = $total.Elapsed.TotalMilliseconds
                if ($run -eq 0) { $speechHash = $hash; $speechPcm = $pcm; Write-OfflineWave $wave $pcm }
                elseif ($hash -cne $speechHash) { $allOk = $false }
                $lines.Add("Speech Run=$run Phonemes=$($phonemes.Length) Ticks=$speechTicks AudioSeconds=$(($samples / 24000.0).ToString('F3', $inv)) PhonemizeMs=$($phonemizeMs.ToString('F3', $inv)) FrontEndMs=$($frontMs.ToString('F1', $inv)) DecoderMs=$($decoderMs.ToString('F1', $inv)) DecoderDspMs=$($decoded.DspMs.ToString('F2', $inv)) DecoderChunks=$($decoded.Chunks) GeneratorMs=$($generatorMs.ToString('F1', $inv)) GeneratorDspMs=$($generatorJob.MedianMs.ToString('F2', $inv)) TotalMs=$($totalMs.ToString('F1', $inv)) PcmSHA256=$hash")
                [IO.File]::WriteAllLines($receipt, $lines)
            }
            $lines.Add("SpeechWav=speech.wav SHA256=$([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($wave))))")
            if ($allOk -and -not $silent) {
                $audio = & $load 'Audio.AAudio.psm1' @($abi)
                $stream = & $audio.Open 24000 1
                $playClock = [Diagnostics.Stopwatch]::StartNew()
                $written = & $audio.Write $stream $speechPcm $playClock
                $drain = & $audio.Drain $stream 30000
                $lines.Add("Played=True WrittenFrames=$written DrainResult=$drain PlaybackMs=$($playClock.Elapsed.TotalMilliseconds.ToString('F1', $inv))")
            }
            $passed = $allOk
        }
        finally { $null = $close.DynamicInvoke([object[]]@($decoderHandle)); Remove-Module -ModuleInfo $port -Force }
    }
    $liveMode = $kv.ContainsKey('Live')
    if ($liveMode) {
        # Text to sound in one generator call from start to stop (Kokoro.LiveSession.ps1): the text several times over, then a talk
        # with pauses, an interruption and a stop. Everything is timed from the moment the text is given.
        . ([IO.Path]::Combine($dir, 'Kokoro.LiveSession.ps1')); $systemScript = [IO.Path]::Combine($dir, 'system', 'PowerML.ps1'); . $systemScript
        $numbers = Import-Clixml -LiteralPath ([IO.Path]::Combine($dir, 'live-ring.clixml'))
        $scaleBytes = [IO.File]::ReadAllBytes([IO.Path]::Combine($dir, 'scales.bin')); $scales = [double[]]::new(512); [Buffer]::BlockCopy($scaleBytes, 0, $scales, 0, 4096)
        $text = [IO.File]::ReadAllLines([IO.Path]::Combine($dir, 'heart.txt')); $line = $text[0]; $long = @($text | Sort-Object Length)[-1]
        $watch = [Diagnostics.Stopwatch]::StartNew(); $live = Open-KokoroLive @{ Abi = $abi; Native = $native; Invoke = $invoke; Handle = $handle; Weights = [IO.File]::ReadAllBytes([IO.Path]::Combine($dir, 'weights.bin')); Tables = [IO.File]::ReadAllBytes([IO.Path]::Combine($dir, 'tables.bin')); Payloads = $sharedPayloads; Ring = $numbers
            InputType = [Reflection.Assembly]::LoadFile([IO.Path]::Combine($dir, 'KokoroLiveInput.dll')).GetType('KokoroLiveInput', $true); System = $systemScript; Composition = $kv.Composition; Scales = $scales; Workers = [int]$kv.Workers; FollowPitch = $kv.ContainsKey('FollowPitch') }
        try {
            $lines.Add("LiveOpenMs=$($watch.Elapsed.TotalMilliseconds.ToString('F1', $inv)) LiveScript=$($live.Kokoro.SourceSHA256) Workers=$($kv.Workers) Passages=$($text.Length)"); $first = $null
            # LivePlan, a letter a pass: N as usual, P prepared, S the first 40 s of the text, prepared, as long as the generator's short
            # tests, R ten seconds' rest. Without one, the -Runs passes and then P, N, P. A prepared pass has its whole front end done beforehand: what the generator and the feeding side do by themselves.
            $plan = $kv.ContainsKey('LivePlan') ? $kv.LivePlan : 'N' * $runs + 'PNP'; $brief = $null; $briefText = $text[0..($text.Length - 1)]; $whole = $null
            if ($plan.Contains('S')) { $n = 0; $sum = 0; while ($sum -lt 3200) { $sum += (Invoke-KokoroStages $live.Kokoro $text[$n]).F0.Length; $n++ }; $briefText = $text[0..($n - 1)] }
            for ($pass = 0; $pass -lt $plan.Length; $pass++) {
                $kind = $plan[$pass]; if ($kind -ceq 'R') { [Threading.Thread]::Sleep(10000); continue }; $say = $kind -ceq 'S' ? $briefText : $text
                $ahead = $kind -cne 'N'; if ($ahead) { Add-KokoroLiveText $live $say; $limit = [Diagnostics.Stopwatch]::StartNew(); while (@($live.Waiting).Where({ !$_.Done }).Count) { if ($limit.ElapsedMilliseconds -gt 60000) { throw 'The front end took over a minute.' }; [Threading.Thread]::Sleep(5) } }
                Start-KokoroLive $live ([long]$kv.LiveOrigin); if (!$ahead) { Add-KokoroLiveText $live $say }; Wait-KokoroLive $live
                $ms = $live.Clock.Elapsed.TotalMilliseconds; $seconds = $live.Samples / 24000.0; $watch = [Diagnostics.Stopwatch]::StartNew(); Wait-KokoroLive $live -Stop
                $sound = Get-KokoroLiveSound $live; $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($sound)); if ($kind -ceq 'S') { $brief ??= $hash; $wanted = $brief } else { $first ??= $hash; $wanted = $first; $whole ??= $sound }; $pace = Get-KokoroLivePace $live
                $lines.Add("LivePass=$pass Kind=$kind Ahead=$ahead Clock=$(Get-KokoroLiveSpanClock $live) Clocked=$($live.Spans.Count) SpanMs=$($pace.SpanMs.ToString('F2', $inv)) FirstQuarter=$($pace.FirstMs.ToString('F2', $inv)) LastQuarter=$($pace.LastMs.ToString('F2', $inv)) WaitedSpanMs=$($pace.WaitedMs.ToString('F2', $inv)) Backed=$($pace.Backed) StarvedMs=$($pace.StarvedMs.ToString('F1', $inv)) Seconds=$($seconds.ToString('F3', $inv)) Ms=$($ms.ToString('F1', $inv)) Times=$((1000 * $seconds / $ms).ToString('F1', $inv)) FirstMs=$($live.FirstAt.ToString('F1', $inv)) StopMs=$($watch.Elapsed.TotalMilliseconds.ToString('F1', $inv)) Spans=$($live.Feed.Spans) LevelSets=$($live.LevelSets) LevelMs=$($live.LevelMs.ToString('F1', $inv)) PackMs=$($live.PackMs.ToString('F1', $inv)) CopyMs=$($live.CopyMs.ToString('F1', $inv)) FrontMs=$($live.FrontMs.ToString('F1', $inv)) DspWaitMs=$($live.DspWaitMs.ToString('F1', $inv)) PcmSHA256=$hash")
                [IO.File]::WriteAllLines($receipt, $lines); if ($hash -cne $wanted) { throw 'The same text sounded different the second time.' }
            }
            if ($null -eq $whole) { throw 'The plan needs the whole text once.' }
            [IO.File]::WriteAllBytes([IO.Path]::Combine($dir, 'tail-pcm.bin'), $whole); $lines.Add("CapturePcmSHA256=$first")
            Start-KokoroLive $live; $watch = [Diagnostics.Stopwatch]::new()
            # First sound, and where it went: the front end, laying it down, waiting for levels and the like, the generator's first span.
            # Then the same with the text prepared before it is asked for.
            foreach ($gap in 0, 200, 3000, 0, 1000, -1, -1, -1) {
                $early = if ($gap -lt 0) { Start-KokoroLiveText $live $line } else { $null }
                [Threading.Thread]::Sleep($gap -lt 0 ? 300 : $gap); $frontWas = $live.FrontMs; $packWas = $live.PackMs; $nextWas = $live.Feed.Next; $live.FirstAt = $null; $from = $live.Clock.Elapsed.TotalMilliseconds; $had = $live.Samples; if ($early) { Add-KokoroLivePrepared $live $early } else { Add-KokoroLiveText $live $line }; Wait-KokoroLive $live
                $lines.Add("LiveLine Prepared=$([bool]$early) FrontMs=$(($live.FrontMs - $frontWas).ToString('F1', $inv)) LayMs=$(($live.PackMs - $packWas).ToString('F1', $inv)) SentAtMs=$(($live.SentAt[$nextWas] - $from).ToString('F1', $inv)) FirstSpanMs=$(($live.DoneAt[$nextWas] - $live.SentAt[$nextWas]).ToString('F1', $inv)) After=$gap FirstSoundMs=$(($live.FirstAt - $from).ToString('F1', $inv)) AllMs=$(($live.Clock.Elapsed.TotalMilliseconds - $from).ToString('F1', $inv)) Seconds=$((($live.Samples - $had) / 24000.0).ToString('F3', $inv))")
            }
            for ($i = 0; $i -lt 5; $i++) {
                $had = $live.Samples; Add-KokoroLiveText $live @($long, $long, $long); while ($live.Samples -eq $had) { if (!(Step-KokoroLive $live)) { [Threading.Thread]::Sleep(0) } }
                $from = $live.Clock.Elapsed.TotalMilliseconds; Clear-KokoroLive $live; $cut = $live.Samples; Add-KokoroLiveText $live $line; Wait-KokoroLive $live
                # The generator's noise and phase go by the span. So an answer is the same sound, sample for sample, only after as many spans.
                $sound = Get-KokoroLiveSound $live; $answer = [byte[]]::new($sound.Length - 2 * $cut); [Buffer]::BlockCopy($sound, 2 * $cut, $answer, 0, $answer.Length)
                $lines.Add("LiveInterrupt=$i AnswerFirstSoundMs=$(($live.FirstAt - $from).ToString('F1', $inv)) SentBefore=$($live.Mute) AnswerSHA256=$([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($answer)))")
            }
            $watch.Restart(); Wait-KokoroLive $live -Stop; $lines.Add("LiveStopMs=$($watch.Elapsed.TotalMilliseconds.ToString('F1', $inv)) Spans=$($live.Feed.Spans)")
            $talk = Get-KokoroLiveSound $live; [IO.File]::WriteAllBytes([IO.Path]::Combine($dir, 'tail-output.bin'), $talk); $lines.Add("OutputSHA256=$([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($talk)))")
        } finally { Close-KokoroLive $live }
        $passed = $true
    }
    if (-not $serve -and -not $speech -and -not $procedural -and -not $liveMode) {
    $heartMode = $kv.ContainsKey('StudentHeart')
    $styled = $heartMode -and $kv.ContainsKey('HeartStyle')
    $streamDocument = $kv.ContainsKey('StreamDocument'); $frontOnly = $kv.ContainsKey('FrontOnly')
    if ($frontOnly -and $streamDocument) { throw 'FrontOnly times the front end without the generator stream.' }
    $validPcmOffset = if ($kv.ContainsKey('ValidPcmOffset')) { [int]$kv.ValidPcmOffset } else { -1 }
    if ($validPcmOffset -ge 0 -and (!$styled -or $validPcmOffset -ne 1552128 -or $kv.InputBytes -ne $validPcmOffset + ($hasStreamEntry ? 8 : 4))) {
        throw 'Unexpected Heart valid PCM field.'
    }
    $phoneTables = $null
    if ($heartMode) {
        if (!$managedResident -or $samples -ne 282600 -or ($validPcmOffset -lt 0 -and $kv.InputBytes -ne 1552128)) { throw 'Expected resident 942-frame generator' }
        Write-KokoroProbeStage 'StudentLoad'
        # Composition: the two packed files, with every stage before the generator chosen by name.
        $heartSystem = $null
        if ($kv.ContainsKey('Composition')) {
            $systemScript = [IO.Path]::Combine($dir, 'system', 'PowerML.ps1')
            . $systemScript
            $openClock = [Diagnostics.Stopwatch]::StartNew()
            $heartSystem = Open-Kokoro $systemScript '' $kv.Composition
            if ($kv.ContainsKey('VoiceHeight')) { $heartSystem.Manifest.VoicePacks.Height[$kv.VoiceHeight.Split('=')[0]] = [double]$kv.VoiceHeight.Split('=')[1] }
            # A passage tagged [voice:name] is said in that voice (VoiceTags), its pack beside the system.
            $taggedVoices = @{}
            $tagged = { param($text, $clock) $one = $heartSystem
                if ($kv.ContainsKey('VoiceTags') -and $text -cmatch '^\[voice:([a-z_]+)\] (.*)$') { $text = $Matches[2]; if (!$taggedVoices.ContainsKey($Matches[1])) { $taggedVoices[$Matches[1]] = Select-Kokoro $heartSystem @{ Voice = $Matches[1] } }; $one = $taggedVoices[$Matches[1]] }
                if ($null -ne $clock) { Invoke-KokoroStages $one $text $clock } else { Invoke-KokoroStages $one $text } }
            $heartKernel = Open-PowerMLKernel $heartSystem 'StudentProsody' 'StudentAcousticField'
            $lines.Add("Composition=$($kv.Composition) OpenMs=$($openClock.Elapsed.TotalMilliseconds.ToString('F3',$inv)) Script=$($heartSystem.SourceSHA256) Package=$($heartSystem.Manifest.Resources.Package.SHA256) Vector512=$([Runtime.Intrinsics.Vector512]::IsHardwareAccelerated) Processors=$([Environment]::ProcessorCount)")
        } else {
        . ([IO.Path]::Combine($dir, 'Open-StudentHeart.ps1'))
        # Load by bytes to isolate the frontend from the identically named generator.
        $heartPackage = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes([IO.Path]::Combine($dir,'StudentHeart.dll')))
        $heartKernel = [Reflection.Assembly]::Load((Read-HeartResource $heartPackage 'StudentProsody.dll')).GetType('StudentAcousticField',$true)
        $heartModel = Open-StudentHeart $heartPackage
        $heartFront = Open-StudentPronunciation $heartPackage
        }
        $heartText = [IO.File]::ReadAllLines([IO.Path]::Combine($dir,'heart.txt'))
        if ($styled) {
            # A document is several passages with a style each. The first one warms up in the ordinary runs.
            $passages = $kv.ContainsKey('Document') ? $heartText : $null
            if ($kv.ContainsKey('PhoneStyle')) {
                # The phone makes each passage's generator coefficients itself, from the text, with nothing from the PC.
                if (!$heartSystem) { throw 'Phone style needs a composition' }
                $styleClock = [Diagnostics.Stopwatch]::StartNew()
                $tableStream = $generator.GetMethod('OpenTables').Invoke($null, $null)
                try { $phoneTables = [byte[]]::new($tableStream.Length); $tableStream.ReadExactly($phoneTables, 0, $phoneTables.Length) } finally { $tableStream.Dispose() }
                $generatorStyle = Open-KokoroGeneratorStyle $heartSystem $phoneTables; $styleOpenMs = $styleClock.Elapsed.TotalMilliseconds; $styleClock.Restart()
                $firstMade = & $tagged $heartText[0] $null; $firstStagesMs = $styleClock.Elapsed.TotalMilliseconds; $styleClock.Restart()
                $firstVoice = $heartText[0] -cmatch '^\[voice:([a-z_]+)\] ' ? $Matches[1] : [string]$heartSystem.Composition.Voice
                $firstKms = Get-KokoroGeneratorCoefficients $generatorStyle $firstMade.Style (Get-KokoroVoiceLevels $heartSystem $generatorStyle $firstVoice)
                $firstDigest = [byte[]]::new(512); [Buffer]::BlockCopy($firstMade.Style, 0, $firstDigest, 0, 512)
                $heartStyle = [byte[]]::new(110624); [Security.Cryptography.SHA256]::HashData($firstDigest).CopyTo($heartStyle, 0); $firstKms.CopyTo($heartStyle, 32)
                $lines.Add("PhoneStyle=True OpenMs=$($styleOpenMs.ToString('F3',$inv)) FirstStagesMs=$($firstStagesMs.ToString('F3',$inv)) FirstCoefficientsMs=$($styleClock.Elapsed.TotalMilliseconds.ToString('F3',$inv)) FirstCoefficientsSHA256=$([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($firstKms)))")
                if ($passages) { $documentStyles = $null; $heartText = @($passages[0]) }
            } else { $heartStyle = [IO.File]::ReadAllBytes([IO.Path]::Combine($dir,'heart-style.bin')) }
            if ($passages -and !$kv.ContainsKey('PhoneStyle')) { if (!$heartSystem -or $heartStyle.Length -ne 110624 * $passages.Length) { throw 'Expected one style for every passage' }; $documentStyles = $heartStyle; $heartStyle = $documentStyles[0..110623]; $heartText = @($passages[0]) }
            if ($heartText.Length -ne 1 -or $heartStyle.Length -ne 110624) { throw 'Expected one Heart style and utterance' }
            $styleHash = [Convert]::ToHexString($heartStyle,0,32)
        }
        $scaleBytes = [IO.File]::ReadAllBytes([IO.Path]::Combine($dir,'scales.bin'))
        if ($scaleBytes.Length -ne 4096 -or !$heartText.Length) { throw 'Invalid Heart inputs' }
        $heartScales = [double[]]::new(512)
        [Buffer]::BlockCopy($scaleBytes,0,$heartScales,0,4096)
        $act = New-HeartGeneratorInput
        $lines.Add("StudentHeart=True TextCount=$($heartText.Length) AdvSimdAvailable=$([Runtime.Intrinsics.Arm.AdvSimd]::IsSupported) Accelerated=$([Numerics.Vector]::IsHardwareAccelerated) FloatLanes=$([Numerics.Vector[float]]::Count)")
    } else { $act = [IO.File]::ReadAllBytes([IO.Path]::Combine($dir, 'activations.bin')) }
    if ($kv.ContainsKey('WeightAssembly')) {
        if (-not $kv.ContainsKey('ResidentPayloads')) { throw 'Mapped weight assembly requires resident payload transport.' }
        $weightLoader = [Reflection.Assembly]::LoadFile([IO.Path]::Combine($dir, 'Kokoro.MappedPayload.dll'))
        $weightType = $weightLoader.GetType('KokoroMappedPayload', $true)
        $weightIdentity = [Guid]$kv.WeightIdentity
        $mapClock = [Diagnostics.Stopwatch]::StartNew()
        $mappedWeights = $weightType::new([IO.Path]::Combine($dir, 'Kokoro.Generator.Weights.dll'), [long]$kv.WeightOffset, [long]$kv.WeightBytes, [long]$kv.WeightAssemblyBytes, [long]$kv.WeightIdentityOffset, ($weightIdentity.ToByteArray()))
        $mapClock.Stop()
        $weightBytes = [int]$mappedWeights.Bytes
        $wts = $null
        $lines.Add("WeightAssembly=True LaunchMapMs=$($mapClock.Elapsed.TotalMilliseconds.ToString('F3',$inv)) LaunchHashPasses=0")
    } else {
        if (!$kv.GeneratorAssembly) { $wts = [IO.File]::ReadAllBytes([IO.Path]::Combine($dir, 'weights.bin')) }
        if (!$managedResident) { $weightBytes = $wts.Length }
    }
    if (!$kv.GeneratorAssembly) { $tbl = [IO.File]::ReadAllBytes([IO.Path]::Combine($dir, 'tables.bin')) }
    $inputBytes = if ($kv.InputBytes) { [long]$kv.InputBytes } else { $tiles * 8192L }
    # A ring-only input (RingFieldSeeds): the fixture is the whole field, which stays with the feeder.
    $ringField = $kv.ContainsKey('RingFieldSeeds') -and [long]$kv.RingFieldSeeds -ge 0
    if (!$ringField -and $act.Length -ne $inputBytes -and $act.Length -ne $validPcmOffset) { throw 'Input length' }
    $invokeAct = if ($validPcmOffset -ge 0 -or $ringField) { , [byte[]]::new($inputBytes) } else { , $act }
    $config = [BitConverter]::GetBytes([uint32]$tiles)
    $resident = $kv.ContainsKey('ResidentPayloads')
    $mappingMs = 0.0
    if ($resident) {
        $mappingClock = [Diagnostics.Stopwatch]::StartNew()
        $getPointer = $null
        if ($managedResident -and [Runtime.CompilerServices.RuntimeFeature]::IsDynamicCodeSupported) {
            $resourcePointer = [Reflection.Emit.DynamicMethod]::new(
                'ResourcePointer', [IntPtr], [type[]]@([IO.UnmanagedMemoryStream]))
            $il = $resourcePointer.GetILGenerator()
            $il.Emit([Reflection.Emit.OpCodes]::Ldarg_0)
            $il.Emit([Reflection.Emit.OpCodes]::Callvirt, [IO.UnmanagedMemoryStream].GetProperty('PositionPointer').GetMethod)
            $il.Emit([Reflection.Emit.OpCodes]::Conv_I)
            $il.Emit([Reflection.Emit.OpCodes]::Ret)
            $getPointer = $resourcePointer.CreateDelegate([Func[IO.UnmanagedMemoryStream,IntPtr]])
        }
        $mapResource = { param($name)
            $stream = $generator.GetMethod("Open$name").Invoke($null, $null)
            try {
                $remaining = $stream.Length - $stream.Position
                if ($null -ne $getPointer -and $stream -is [IO.UnmanagedMemoryStream] -and $remaining -gt 0 -and $remaining -le [int]::MaxValue) {
                    # Keep the stream alive through the copy into the FastRPC allocation.
                    $lines.Add("DirectManifestCopy=$name")
                    & $abi.NewSharedPayload $native -Source ($getPointer.Invoke($stream)) -Length ([int]$remaining)
                } else {
                    & $abi.NewSharedPayload $native -Stream $stream
                }
            } finally { $stream.Dispose() }
        }
        $sharedWeights = if ($managedResident) { & $mapResource Weights } elseif ($null -ne $mappedWeights) { & $abi.NewSharedPayload $native $null ($mappedWeights.GetPointer()) $weightBytes } else { & $abi.NewSharedPayload $native $wts }
        $sharedPayloads.Add($sharedWeights)
        $weightBytes = $sharedWeights.Bytes
        $sharedTables = if ($managedResident) { & $mapResource Tables } else { & $abi.NewSharedPayload $native $tbl }; $sharedPayloads.Add($sharedTables)
        if ($styled) {
            if ($sharedTables.Bytes -ne 1703936) { throw 'Heart generator table extent mismatch' }
            # Only the K/M/S suffix changes. No DSP call is in flight.
            $Marshal::Copy($heartStyle,32,[IntPtr]::Add($sharedTables.Pointer,1593344),110592)
            $lines.Add("HeartStyleSHA256=$styleHash Sites=48")
        }
        $config = [byte[]]::new(20)
        $fields = [uint32[]]@($tiles,$sharedWeights.RemoteAddress,$weightBytes,$sharedTables.RemoteAddress,$sharedTables.Bytes)
        [Buffer]::BlockCopy($fields,0,$config,0,20)
        $mappingClock.Stop(); $mappingMs = $mappingClock.Elapsed.TotalMilliseconds
        $lines.Add("ResidentPayloads=True MappingMs=$($mappingMs.ToString('F3',$inv)) WeightsBytes=$weightBytes TablesBytes=$($sharedTables.Bytes) Allocation=RpcmemSystemUncached Mapping=RemoteMemMapStatic OncePerSession=True")
    }
    $ticks = [Collections.Generic.List[long]]::new(); $pcmHash = $null; $allOk = $true; $pcm = $null
    $requestLifetime = $kv.ContainsKey('RequestLifetime')
    $requestClock = [Diagnostics.Stopwatch]::StartNew()
    $requestProcess = [Environment]::ProcessId
    $requestThread = [Environment]::CurrentManagedThreadId
    $requestFloats = $null
    if ($requestLifetime) { $lines.Add('RequestLifetime=True ProcessCount=1 FastRpcOpenCount=1 PayloadMapCount=2 Warmups=1 Requests=30') }
    for ($run = 0; $run -lt $runs; $run++) {
        $idleSeconds = if ($requestLifetime -and $run -gt 0) { @(0,1,5)[($run-1)%3] } else { 0 }
        if ($idleSeconds) { [Threading.Thread]::Sleep(1000*$idleSeconds) }
        if ([Environment]::ProcessId -ne $requestProcess -or [Environment]::CurrentManagedThreadId -ne $requestThread) { throw 'Measurement process or runspace thread changed.' }
        if ($requestLifetime) { $lines.Add("Request=$run GapSeconds=$idleSeconds ElapsedMs=$($requestClock.Elapsed.TotalMilliseconds.ToString('F3',$inv)) SameProcess=True SameSession=True") }
        $phaseClock = [Diagnostics.Stopwatch]::StartNew()
        if ($heartMode) {
            $frame = 0
            $packTicks = 0L
            $weakCount = 0
            $heartTiming = [long[]]::new(5); $heartClock = [ordered]@{}
            foreach ($sentence in $heartText) {
                $prediction = $heartSystem ? (& $tagged $sentence $heartClock) : (ConvertTo-StudentHeartInput $heartKernel $heartModel $heartFront $sentence $heartTiming)
                $weakCount += $prediction.Unsupported.Length
                $packStart = $phaseClock.ElapsedTicks
                $heartKernel::PackHeart($prediction.Field,$prediction.F0,$heartScales,$act,$frame)
                $frame += $prediction.F0.Length
                $packTicks += $phaseClock.ElapsedTicks - $packStart
            }
            if ($styled) {
                $styleBytes = [byte[]]::new(512)
                [Buffer]::BlockCopy($prediction.Style,0,$styleBytes,0,512)
                if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($styleBytes)) -cne $styleHash) {
                    throw 'Generator style does not match Student'
                }
                # Keep the fixed DSP extent and neutral padding, return only valid samples.
                $samples = $frame * 300
            } elseif ($frame -ne 942) { throw "Expected 942 ticks, got $frame" }
        }
        if ($validPcmOffset -ge 0) {
            [Buffer]::BlockCopy($act, 0, $invokeAct, 0, $act.Length)
            [BitConverter]::GetBytes([int]$samples).CopyTo($invokeAct, $validPcmOffset)
        }
        $setupEntry = $phaseClock.ElapsedTicks
        if ($run -eq 0) {
            $useSharedWorkspace = $kv.ContainsKey('SharedWorkspace')
            if ($useSharedWorkspace) {
                if (!$resident -or !$kv.ContainsKey('CapturePcm') -or $outputBytes -lt 80 -or $pcmOffset -lt 0 -or $pcmOffset + 2L*$samples -gt $outputBytes) { throw 'Invalid shared workspace layout.' }
                $out = [byte[]]::new([math]::Min(1024,$outputBytes))
                $allocateWorkspace = & $abi.BindExport $native 'rpcmem_alloc' ([IntPtr]) ([type[]]@([int],[uint32],[int]))
                $freeWorkspace = & $abi.BindExport $native 'rpcmem_free' ([void]) ([type[]]@([IntPtr]))
                if ($streamDocument) {
                    $streamWorkspace = & $abi.NewSharedPayload $native -AllocationBytes $outputBytes
                    $sharedPayloads.Add($streamWorkspace)
                    $workspace = $streamWorkspace.Pointer
                } else { $workspace = $allocateWorkspace.Invoke(25, [uint32]0, $outputBytes) }
                if ($workspace -eq [IntPtr]::Zero) { throw 'Workspace allocation failed.' }
                $workspaceLibc = [Runtime.InteropServices.NativeLibrary]::Load('libc.so')
                $clearWorkspace = & $abi.BindExport $workspaceLibc 'memset' ([IntPtr]) ([type[]]@([IntPtr],[int],[UIntPtr]))
                $null = $clearWorkspace.Invoke($workspace, 0, [UIntPtr]::new([uint64]$outputBytes))
                $lines.Add("SharedWorkspaceBytes=$outputBytes PcmBytes=$(2 * $samples) HeaderBytes=$($out.Length)")
            } else { $out = [byte[]]::new($outputBytes) }
            $bufs = if ($resident) { @($config,$invokeAct,$out) } else { @($config, $invokeAct, $wts, $tbl, $out) }
            # RingFeed: the input lives in shared memory, and a feeder fills the ring's slots span by span while the DSP
            # runs (src/jobs/Kokoro.Generator60x16Run.ps1 -InputRingMailbox).
            $ringFeed = $kv.ContainsKey('RingFeed')
            if ($ringFeed) {
                if ($resident) { throw 'RingFeed takes the five-buffer call.' }
                $ringInput = & $abi.NewSharedPayload $native -AllocationBytes $invokeAct.Length; $sharedPayloads.Add($ringInput)
                $Marshal::Copy($invokeAct, 0, $ringInput.Pointer, $invokeAct.Length)
                $ringSpans = @(foreach ($one in ([string]$kv.RingSpans).Split(',')) { , [long[]]@($one.Split(':') | ForEach-Object { [long]$_ }) })
                $ringClear = [byte[]]::new([long]$kv.RingAt + [long]$kv.RingSlots * [long]$kv.RingSlotBytes - [long]$kv.RingMailbox)
                $ringSpace = [runspacefactory]::CreateRunspace([initialsessionstate]::CreateDefault2()); $ringSpace.Open()
                # RingPcmAt >= 0: the PCM comes back through the ring as well, and the feeder takes each span's PCM out of
                # its slot once the span is done, writes junk over the slot and publishes consumed = k + 1.
                $ringPcm = if ([long]$kv.RingPcmAt -ge 0) { , [byte[]]::new(2 * $samples) } else { $null }
                $ringFeeder = {
                    param($Base, $Act, $Slots, $At, $SlotBytes, $XBytes, $Source, $Mailbox, $Spans, $PcmAt, $PcmSlotBytes, $Pcm)
                    $M = [Runtime.InteropServices.Marshal]; $waits = 0; $clock = [Diagnostics.Stopwatch]::StartNew(); $jitter = [Random]::new(20261222)
                    $n = $Spans.Count; $p = 0; $c = if ($Pcm) { 0 } else { $n }; $wait = [Diagnostics.Stopwatch]::StartNew()
                    $junk = if ($Pcm) { $j = [byte[]]::new($PcmSlotBytes); [Array]::Fill($j, [byte]0xA5); , $j } else { $null }
                    while ($p -lt $n -or $c -lt $n) {
                        $done = $M::ReadInt32([IntPtr]::Add($Base, [int]($Mailbox + 128)))
                        if ($c -lt $n -and $done -gt $c) {
                            if ($jitter.Next(4) -eq 0) { [Threading.Thread]::Sleep($jitter.Next(1, 20)) }
                            $span = $Spans[$c]; $slot = [IntPtr]::Add($Base, [int]($PcmAt + ($c % $Slots) * $PcmSlotBytes))
                            $length = [math]::Min(320L * ($span[6] - $span[5]), $Pcm.Length - 320L * $span[5])
                            if ($length -gt 0) { $M::Copy($slot, $Pcm, [int](320L * $span[5]), [int]$length) }
                            $M::Copy($junk, 0, $slot, $junk.Length)
                            [Threading.Thread]::MemoryBarrier(); $M::WriteInt32([IntPtr]::Add($Base, [int]($Mailbox + 4)), $c + 1); $c++; $wait.Restart(); continue
                        }
                        # Input slot p mod Slots is free once span p - Slots is done.
                        if ($p -lt $n -and $done -ge $p - $Slots + 1) {
                            # A short random delay, so that the DSP waits for some spans.
                            if ($jitter.Next(3) -eq 0) { [Threading.Thread]::Sleep($jitter.Next(1, 30)) }
                            $span = $Spans[$p]; $slot = [IntPtr]::Add($Base, [int]($At + ($p % $Slots) * $SlotBytes))
                            if ($span[2] -gt $span[1]) { $M::Copy($Act, [int](32768L * $span[1]), $slot, [int](32768L * ($span[2] - $span[1]))) }
                            if ($span[4] -gt $span[3]) { $M::Copy($Act, [int]($Source + 4L * $span[3]), [IntPtr]::Add($slot, [int]$XBytes), [int](4L * ($span[4] - $span[3]))) }
                            [Threading.Thread]::MemoryBarrier(); $M::WriteInt32([IntPtr]::Add($Base, [int]$Mailbox), $p + 1); $p++; $wait.Restart(); continue
                        }
                        if ($wait.Elapsed.TotalSeconds -gt 10) { throw "The ring stalled: produced $p, consumed $c, done $done." }
                        $waits++; [Threading.Thread]::Sleep(0)
                    }
                    "RingFeedWaits=$waits RingFeedMs=$($clock.Elapsed.TotalMilliseconds.ToString('F1'))"
                }
            }
            $argBlock = $Marshal::AllocHGlobal(16 * $bufs.Count); $allocations.Add($argBlock)
            for ($i = 0; $i -lt $bufs.Count; $i++) {
                $sharedOutput = $useSharedWorkspace -and $i -eq $bufs.Count - 1
                $ptr = if ($sharedOutput) { $workspace } elseif ($ringFeed -and $i -eq 1) { $ringInput.Pointer } else { & $pin $bufs[$i] }
                $length = if ($sharedOutput) { $outputBytes } else { $bufs[$i].Length }
                $Marshal::WriteIntPtr($argBlock, 16 * $i, $ptr)
                $Marshal::WriteInt64($argBlock, 16 * $i + 8, [long]$length)
            }
        }
        if ($run -gt 0 -and !$requestLifetime) {
            # Preserve the original fresh-buffer contract, including the DSP workspace.
            if ($useSharedWorkspace) { $null = $clearWorkspace.Invoke($workspace, 0, [UIntPtr]::new([uint64]$outputBytes)) }
            else { [Array]::Clear($out, 0, $out.Length) }
        }
        $scalars = if ($resident) { [uint32]0x03020100 } else { [uint32]0x02040100 }
        $invokeArguments = [object[]]@($handle, $scalars, $argBlock)
        if ($ringFeed) {
            # Fresh mailbox and slots each run, then the feeder starts before the call.
            $Marshal::Copy($ringClear, 0, [IntPtr]::Add($ringInput.Pointer, [int]$kv.RingMailbox), $ringClear.Length)
            if ($ringField) { $Marshal::Copy($act, [int]$kv.RingFieldSeeds, [IntPtr]::Add($ringInput.Pointer, [int]$kv.RingMailbox + 64), 8) }
            # A build with noise seeds per slot (-StreamSeeds) reads each slot's own, here the fixture's one throughout.
            if ([long]$kv.RingSeedsAt -gt 0) { for ($q = 0; $q -lt [int]$kv.RingSlots; $q++) { $Marshal::Copy($act, [int]$kv.RingFieldSeeds, [IntPtr]::Add($ringInput.Pointer, [int]([long]$kv.RingAt + $q * [long]$kv.RingSlotBytes + [long]$kv.RingSeedsAt)), 8) } }
            # A build with switchable levels (-LevelBanks): every bank of every slot holds the tables' levels, which run in the
            # order 256 channels' blocks, their noise block, 128 channels' blocks, their noise block. All four banks are used.
            if ([long]$kv.RingLevelsAt -gt 0) {
                $switches = [byte[]]::new(64); [Buffer]::BlockCopy([int[]]@(0,0,20,1,60,2,100,3,0,0,120,1,360,2,600,3), 0, $switches, 0, 64)
                for ($q = 0; $q -lt [int]$kv.RingSlots; $q++) {
                    $levelSlot = [long]$kv.RingLevelsAt + $q * [long]$kv.RingLevelSlotBytes; $Marshal::Copy($switches, 0, [IntPtr]::Add($ringInput.Pointer, [int]$levelSlot), 64)
                    foreach ($levelPart in @(128,0,55296), @(221312,73728,27648), @(331904,55296,18432), @(405632,101376,9216)) { for ($bank = 0; $bank -lt 4; $bank++) {
                        $Marshal::Copy($tbl, 1593344 + $levelPart[1], [IntPtr]::Add($ringInput.Pointer, [int]($levelSlot + $levelPart[0] + $bank * $levelPart[2])), $levelPart[2]) } }
                }
            }
            # A build whose end the producer sets (-SpanEndFromProducer) reads the run's span count at mailbox byte 8.
            if ([int]$kv.RingEnd) { $Marshal::WriteInt32([IntPtr]::Add($ringInput.Pointer, [int]$kv.RingMailbox + 8), [int]$kv.RingEnd) }
            $ringShell = [powershell]::Create(); $ringShell.Runspace = $ringSpace
            $null = $ringShell.AddScript($ringFeeder).AddArgument($ringInput.Pointer).AddArgument($act).AddArgument([int]$kv.RingSlots).AddArgument([long]$kv.RingAt).AddArgument([long]$kv.RingSlotBytes).AddArgument([long]$kv.RingXBytes).AddArgument([long]$kv.RingSource).AddArgument([long]$kv.RingMailbox).AddArgument($ringSpans).AddArgument([long]$kv.RingPcmAt).AddArgument([long]$kv.RingPcmSlotBytes).AddArgument($ringPcm)
            $ringWorking = $ringShell.BeginInvoke()
        }
        if ($kv.ContainsKey('FeedProgress')) {
            if (!$useSharedWorkspace -or $run -ne 0 -or $outputBytes -lt 262152) { throw 'Feed progress needs one sufficiently large shared-workspace invocation.' }
            if ([string]$kv.FeedProgress -notmatch '^[0-9a-f]{32}$') { throw 'Invalid feed progress identifier.' }
            $progressFile = [IO.Path]::Combine($dir, "feed-progress-$($kv.FeedProgress).txt")
            [IO.File]::WriteAllText($progressFile, "Host=InvokeReady`n")
            $monitor = {
                param([IntPtr]$Base, [string]$File)
                $m = [Runtime.InteropServices.Marshal]
                $at = [IntPtr]::Add($Base, 262144)
                $last = 0
                $clock = [Diagnostics.Stopwatch]::StartNew()
                while ($clock.Elapsed.TotalSeconds -lt 600) {
                    if ($m::ReadInt32($at, 4) -ne 0) { return }
                    $word = $m::ReadInt32($at)
                    if ($word -ne 0 -and $word -ne $last) {
                        $task = $word -shr 3; $phase = $word -band 7
                        [IO.File]::AppendAllText($File, "DspTask=$task Phase=$phase Word=$word`n")
                        $last = $word
                    }
                    [Threading.Thread]::Sleep(25)
                }
                [IO.File]::AppendAllText($File, "Monitor=Deadline`n")
            }
            $progressShell = [PowerShell]::Create()
            $null = $progressShell.AddScript($monitor.ToString()).AddArgument($workspace).AddArgument($progressFile)
            $progressAsync = $progressShell.BeginInvoke()
            Write-KokoroProbeStage 'InvokeBegin'
        }
        $invokeEntry = $phaseClock.ElapsedTicks
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $rc = [int]$invoke.DynamicInvoke($invokeArguments)
        $sw.Stop()
        if ($kv.ContainsKey('FeedProgress')) { Write-KokoroProbeStage 'InvokeReturned' }
        if ($ringFeed) {
            if (!$ringWorking.AsyncWaitHandle.WaitOne(15000)) { throw 'The ring feeder did not finish.' }
            $lines.Add("Run=$run $(@($ringShell.EndInvoke($ringWorking)) -join ' ') RingDone=$($Marshal::ReadInt32([IntPtr]::Add($ringInput.Pointer, [int]$kv.RingMailbox + 128))) RingLate=$($Marshal::ReadInt32([IntPtr]::Add($ringInput.Pointer, [int]$kv.RingMailbox + 132)))"); $ringShell.Dispose()
            $ringLate = $Marshal::ReadInt32([IntPtr]::Add($ringInput.Pointer, [int]$kv.RingMailbox + 132))
            if ($ringLate) { throw "$ringLate spans gave up waiting for the ring feeder." }
        }
        $invokeExit = $phaseClock.ElapsedTicks
        if ($useSharedWorkspace) { $Marshal::Copy($workspace, $out, 0, $out.Length) }
        $stage = [BitConverter]::ToInt32($out, 36); $done = [BitConverter]::ToInt32($out, 44)
        $t0 = [BitConverter]::ToUInt64($out, 0); $t1 = [BitConverter]::ToUInt64($out, 8); $dt = [long]($t1 - $t0)
        if ($resident) {
            $entryTick = [BitConverter]::ToUInt64($out,64); $returnTick = [BitConverter]::ToUInt64($out,72)
            if ($entryTick -gt $t0 -or $returnTick -lt $t1) { throw "Skel timing order is invalid. InvokeRc=$rc Stage=$stage Done=$done Start=$t0 End=$t1 Entry=$entryTick Return=$returnTick" }
            $lines.Add("Run=$run SkelEntryTicks=$entryTick RegionStartTicks=$t0 RegionEndTicks=$t1 SkelReturnTicks=$returnTick EntryToRegionMs=$((($t0-$entryTick)/19200.0).ToString('F3',$inv)) RegionToReturnMs=$((($returnTick-$t1)/19200.0).ToString('F3',$inv))")
            if ($run -eq 0) { $lines.Add("FirstCallIncludingMappingMs=$(($mappingMs+$sw.Elapsed.TotalMilliseconds+($invokeEntry-$setupEntry)*1000.0/[Diagnostics.Stopwatch]::Frequency).ToString('F3',$inv))") }
        }
        $pcmBytes = [byte[]]::new(2 * $samples)
        if ($useSharedWorkspace) { $Marshal::Copy([IntPtr]::Add($workspace,$pcmOffset), $pcmBytes, 0, $pcmBytes.Length) }
        elseif (!($ringFeed -and $ringPcm)) { [Buffer]::BlockCopy($out, $pcmOffset, $pcmBytes, 0, $pcmBytes.Length) }
        if ($ringFeed -and $ringPcm) { [Buffer]::BlockCopy($ringPcm, 0, $pcmBytes, 0, $pcmBytes.Length) }
        $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($pcmBytes))
        if ($kv.ContainsKey('ExpectedPcmSHA256') -and $hash -cne $kv.ExpectedPcmSHA256) {
            throw 'Baseline PCM mismatch; stopping before playback.'
        }
        if ($run -eq 0) {
            $pcmHash = $hash
            if ($passages) { }
            elseif ($kv.ContainsKey('CapturePcm')) {
                [IO.File]::WriteAllBytes([IO.Path]::Combine($dir, 'tail-pcm.bin'), $pcmBytes)
                $lines.Add("CapturePcmSHA256=$hash")
            } else {
                [IO.File]::WriteAllBytes([IO.Path]::Combine($dir, 'tail-output.bin'), $out)
                $lines.Add('OutputSHA256=' + [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($out)))
            }
            $pcm = [int16[]]::new($samples); [Buffer]::BlockCopy($pcmBytes, 0, $pcm, 0, $pcmBytes.Length)
        }
        if ($rc -ne 0 -or $stage -ne 7 -or $done -ne 1 -or $hash -ne $pcmHash) { $allOk = $false }
        if ($rc -eq 0 -and $done -eq 1) { $ticks.Add($dt) }
        $outputExit = $phaseClock.ElapsedTicks
        $tickMs = 1000.0 / [Diagnostics.Stopwatch]::Frequency
        if ($heartMode) {
            if ($heartSystem) { $lines.Add("Stages=$run $(@($heartClock.Keys).ForEach({ '{0}={1}' -f $_, $heartClock[$_].ToString('F3',$inv) }) -join ' ')") }
            else { $lines.Add("HeartStages=$run Pronounce,Resolve,Prosody,Encode,Predict(ms)=$(($heartTiming | ForEach-Object { ($_*$tickMs).ToString('F3',$inv) }) -join ',')") }
            $lines.Add("HeartRun=$run FrontMs=$((($setupEntry-$packTicks)*$tickMs).ToString('F3',$inv)) PackMs=$(($packTicks*$tickMs).ToString('F3',$inv)) TotalMs=$(($outputExit*$tickMs).ToString('F3',$inv)) Weak=$weakCount InputSHA256=$([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($act)))")
        }
        $lines.Add("Run=$run SetupEntryTicks=$setupEntry InvokeEntryTicks=$invokeEntry InvokeExitTicks=$invokeExit OutputExitTicks=$outputExit StopwatchFrequency=$([Diagnostics.Stopwatch]::Frequency) SetupMs=$((($invokeEntry - $setupEntry) * $tickMs).ToString('F3', $inv)) OutputMs=$((($outputExit - $invokeExit) * $tickMs).ToString('F3', $inv))")
        for ($i = 0; $i -lt $bufs.Count; $i++) {
            if ($useSharedWorkspace -and $i -eq $bufs.Count - 1) { $lines.Add("Run=$run Buffer=$i Bytes=$outputBytes Allocation=RpcmemSystemUncached") }
            else { $lines.Add("Run=$run Buffer=$i Bytes=$($bufs[$i].Length) Allocation=PinnedManagedArray") }
        }
        # Preserve the job-defined timer slots on every invocation. Their meaning
        # belongs to the emitted job; template 1 uses these for convolution only.
        $timer48 = if ($out.Length -ge 64) { [BitConverter]::ToUInt64($out, 48) } else { [uint64]0 }
        $timer56 = if ($out.Length -ge 64) { [BitConverter]::ToUInt64($out, 56) } else { [uint64]0 }
        $timer64 = if ($out.Length -ge 80) { [BitConverter]::ToUInt64($out, 64) } else { [uint64]0 }
        $timer72 = if ($out.Length -ge 80) { [BitConverter]::ToUInt64($out, 72) } else { [uint64]0 }
        $layerTimers = ''
        if ($out.Length -ge 1024 -and [BitConverter]::ToUInt32($out,80) -eq 0x314e4547L) {
            $layerTicks = [long[]]::new(36)
            for ($layer = 0; $layer -lt 36; $layer++) {
                $at = 96 + 16*$layer
                $layerTicks[$layer] = [long][BitConverter]::ToUInt64($out,$at+8) - [long][BitConverter]::ToUInt64($out,$at)
            }
            $layerTimers = ' HmxLayerTicks=' + ($layerTicks -join ',')
        }
        $extentNote = if ($validPcmOffset -ge 0) { " ValidSamplesSeen=$([BitConverter]::ToInt32($out,96)) PcmTiles=$([BitConverter]::ToInt32($out,100))" }
        $lines.Add("Run=$run InvokeRc=$rc Stage=$stage Done=$done RegionTicks=$dt Timer48=$timer48 Timer56=$timer56 Timer64=$timer64 Timer72=$timer72 InvokeMs=$($sw.Elapsed.TotalMilliseconds.ToString('F3', $inv)) PcmSHA256=$hash$layerTimers$extentNote")
        [IO.File]::WriteAllLines($receipt, $lines)
        if (-not $allOk) { throw 'Invocation or PCM parity failed; stopping before playback.' }
        if ($requestLifetime -and -not $silent) {
            if ($null -eq $audio) {
                $audio = & $load 'Audio.AAudio.psm1' @($abi)
                $requestFloats = [float[]]::new($samples)
                for ($j=0;$j -lt $samples;$j++) { $requestFloats[$j]=[float]($pcm[$j]/32768.0) }
            }
            $stream = & $audio.Open 24000 1
            $playClock = [Diagnostics.Stopwatch]::StartNew()
            $written = & $audio.Write $stream $requestFloats $playClock
            $drain = & $audio.Drain $stream 10000
            $lines.Add("Request=$run Played=True WrittenFrames=$written DrainComplete=$($drain.Complete) XRunCount=$($drain.XRunCount) DrainAtMs=$($requestClock.Elapsed.TotalMilliseconds.ToString('F3',$inv))")
            $closeRc = & $audio.Close $stream; $stream=$null
            if (-not $drain.Complete -or $drain.XRunCount -ne 0 -or $closeRc -ne 0) { throw 'Request audio drain, xrun or close gate failed.' }
            [IO.File]::WriteAllLines($receipt,$lines)
        }
        if ($rc -ne 0) { break }
    }
    if ($passages -and $allOk) {
        # The whole document, text to PCM. Overlapped prepares the coming passages in other runspaces while the DSP renders the
        # one before them. Otherwise it prepares and then renders, with the same workers, buffers and calls. Every fourth pass
        # clears the workspace between calls, and all passes have to give the same PCM.
        $jobs = [Collections.Concurrent.BlockingCollection[object]]::new(); $blank = New-HeartGeneratorInput; $workers = [int]$kv.Workers
        # The front end alone packs into buffers of its own: the generator's input may be laid out differently.
        $inputs = @(if ($frontOnly) { $more = [byte[]]$blank.Clone(); [pscustomobject]@{ Bytes = $more; Pointer = & $pin $more } } else { [pscustomobject]@{ Bytes = $act; Pointer = $Marshal::ReadIntPtr($argBlock, 16) } }) + @(for ($i = 0; $i -lt $workers; $i++) { $more = [byte[]]$blank.Clone(); [pscustomobject]@{ Bytes = $more; Pointer = & $pin $more } })
        $workerState = [initialsessionstate]::CreateDefault2()
        # The app adds its commands after its runspace opens, so the others are given the same ones.
        foreach ($command in Get-Command -CommandType Cmdlet) { if (!@($workerState.Commands[$command.Name]).Count) { $workerState.Commands.Add([Management.Automation.Runspaces.SessionStateCmdletEntry]::new($command.Name, $command.ImplementingType, $null)) } }
        if ($streamDocument) {
            $mailbox = & $abi.NewSharedPayload $native -AllocationBytes (2 * $slotBytes)
            $sharedPayloads.Add($mailbox)
            $slots = @(foreach ($offset in 0, $slotBytes) {
                $state = [IntPtr]::Add($mailbox.Pointer, $offset)
                $data = [IntPtr]::Add($state, 128)
                $Marshal::Copy($phoneTables, 0, [IntPtr]::Add($data, $tablesAt), $phoneTables.Length)
                $Marshal::WriteInt32($data, $validPcmOffset + 4, 1)
                [pscustomobject]@{
                    State = $state
                    Data = $data
                    Coefficients = [IntPtr]::Add($data, $tablesAt + 1593344)
                    Pcm = [IntPtr]::Add($data, $pcmAt)
                    Samples = 0
                }
            })
            $consume = { param($slot)
                $wait = [Diagnostics.Stopwatch]::StartNew()
                while ($Marshal::ReadInt32($slot.State) -ne -2) {
                    if ($streamRunning.IsCompleted) { throw 'DSP returned before publishing PCM.' }
                    if ($wait.Elapsed.TotalSeconds -gt 10) { throw 'DSP did not publish PCM for the ready input.' }
                    [Threading.Thread]::Sleep(1)
                }
                [Threading.Thread]::MemoryBarrier()
                $dspWaitTicks += $Marshal::ReadInt32($slot.State, 8)
                $executedTiles += $Marshal::ReadInt32($slot.State, 12)
                $requiredTiles += [long][Math]::Ceiling($slot.Samples / 160.0)
                if ($i -lt $passages.Length) { $capacityWaitMs += $wait.Elapsed.TotalMilliseconds }
                $bytes = [byte[]]::new(2 * $slot.Samples)
                $Marshal::Copy($slot.Pcm, $bytes, 0, $bytes.Length)
                $said.Add($bytes); . $arrive
                $rendered.Add($wait.Elapsed.TotalMilliseconds)
                if ($said.Count -eq 1) { $firstMs = $documentClock.Elapsed.TotalMilliseconds }
            }
            $streamConfig = [byte[]]::new(28)
            [Buffer]::BlockCopy($config, 0, $streamConfig, 0, 20)
            [BitConverter]::GetBytes([uint32]$mailbox.RemoteAddress).CopyTo($streamConfig, 20)
            [BitConverter]::GetBytes([uint32]$streamWorkspace.RemoteAddress).CopyTo($streamConfig, 24)
            $streamArgs = $Marshal::AllocHGlobal(48); $allocations.Add($streamArgs)
            $streamBuffers = @($streamConfig, [byte[]]::new(4), [byte[]]::new(4))
            for ($i = 0; $i -lt $streamBuffers.Count; $i++) {
                $Marshal::WriteIntPtr($streamArgs, 16 * $i, (& $pin $streamBuffers[$i]))
                $Marshal::WriteInt64($streamArgs, 16 * $i + 8, $streamBuffers[$i].Length)
            }
            $streamSpace = [runspacefactory]::CreateRunspace($workerState)
            $streamSpace.Open()
            $streamShell = [powershell]::Create(); $streamShell.Runspace = $streamSpace
            $null = $streamShell.AddScript({ param($Invoke, $Arguments) $Invoke.DynamicInvoke($Arguments) }).AddArgument($invoke).AddArgument([object[]]@($handle, $scalars, $streamArgs))
        }
        # The workers open as the app starts, before any text: each opens the front end and speaks one short word it throws
        # away, so its first passage pays only for itself. The document's clock starts once all are ready.
        $ready = [Threading.CountdownEvent]::new($workers); $readyClock = [Diagnostics.Stopwatch]::StartNew()
        $crewTurns = (Get-Command New-KokoroCrew -ErrorAction Ignore) ? (New-KokoroCrew $workers) : $null    # a package from before has none
        $crew = @(for ($i = 0; $i -lt $workers; $i++) {
        $worker = [powershell]::Create(); $workerSpace = [runspacefactory]::CreateRunspace($workerState); $workerSpace.Open(); $worker.Runspace = $workerSpace
        $null = $worker.AddScript({
            param($Script, $Composition, $Jobs, $Scales, $Blank, $Tables, $Ready, $VoiceTags, $VoiceHeight, $Crew)
            $voices = @{}
            $ErrorActionPreference = 'Stop'
            try {
                . $Script; $system = Open-Kokoro $Script '' $Composition; if ($VoiceHeight) { $system.Manifest.VoicePacks.Height[$VoiceHeight.Split('=')[0]] = [double]$VoiceHeight.Split('=')[1] }; $kernel = Open-PowerMLKernel $system 'StudentProsody' 'StudentAcousticField'
                # A package made before the decoder's kernel could lay out tiles is packed one number at a time. The bytes are the same.
                $tiles = $kernel; $pack = 'PackHeart'; try { $small = Open-PowerMLKernel $system 'SmallDecoderKernel' 'StudentSmallDecoder'; if ($small.GetMethod('Tile')) { $tiles = $small; $pack = 'Tile' } } catch { }
                if ($Crew) { Start-KokoroStages $system 0 0 } else { $null = Invoke-KokoroStages $system 'Yes.' }; $own = @{ Next = 1; Busy = $false }; if ($Tables) { $null = Open-KokoroGeneratorStyle $system $Tables }
            } finally { $null = $Ready.Signal() }
            $job = $null; while ($Crew ? ($job = Receive-KokoroJob $system $Jobs $Crew $own) : $Jobs.TryTake([ref]$job, -1)) {
                try {
                    # The thread's own time on a core (schedstat, ns), against the wall clock: waiting for a core shows as the gap.
                    $cpu0 = try { [long]([IO.File]::ReadAllText('/proc/thread-self/schedstat').Split(' ')[0]) } catch { -1L }
                    $watch = [Diagnostics.Stopwatch]::StartNew(); [Buffer]::BlockCopy($Blank, 0, $job.Target, 0, $Blank.Length)
                    $clock = @{}; $said = $system; $text = $job.Text
                    if ($VoiceTags -and $text -cmatch '^\[voice:([a-z_]+)\] (.*)$') { $text = $Matches[2]; if (!$voices.ContainsKey($Matches[1])) { $voices[$Matches[1]] = Select-Kokoro $system @{ Voice = $Matches[1] } }; $said = $voices[$Matches[1]] }
                    $made = Invoke-KokoroStages $said $text $clock; $stage = [Diagnostics.Stopwatch]::StartNew()
                    $tiles::($pack)($made.Field, $made.F0, $Scales, $job.Target, 0); $clock['Pack'] = $stage.Elapsed.TotalMilliseconds; $stage.Restart()
                    if ($Tables) { $levelStyle = Open-KokoroGeneratorStyle $system $Tables; $job.Kms = Get-KokoroGeneratorCoefficients $levelStyle $made.Style (Get-KokoroVoiceLevels $system $levelStyle ([string]$said.Composition.Voice)); $clock['Levels'] = $stage.Elapsed.TotalMilliseconds; if ($job.Kms -isnot [byte[]] -or $job.Kms.Length -ne 110592) { throw "The coefficients came back as $($job.Kms.GetType().Name) of $($job.Kms.Length), not byte[110592]" } }
                    if ($cpu0 -ge 0) { try { $job.CpuMs = ([long]([IO.File]::ReadAllText('/proc/thread-self/schedstat').Split(' ')[0]) - $cpu0) / 1e6 } catch { } }
                    $job.Ticks = $made.F0.Length; $job.Style = $made.Style; $job.F0 = $made.F0; $job.Clock = $clock; $job.Ms = $watch.Elapsed.TotalMilliseconds
                    # The core this passage finished on (field 39 of the thread's stat), for the profile by core.
                    try { $job.Core = [int](([IO.File]::ReadAllText('/proc/thread-self/stat') -replace '^.*\) ', '').Split(' ')[36]) } catch { $job.Core = -1 }
                } catch { $job.Error = "$($_.Exception.Message) $($_.ScriptStackTrace)" } finally { $job.Done.Set() }
            }
        }).AddArgument($systemScript).AddArgument([string]$kv.Composition).AddArgument($jobs).AddArgument($heartScales).AddArgument($blank).AddArgument($phoneTables).AddArgument($ready).AddArgument($kv.ContainsKey('VoiceTags')).AddArgument([string]$kv.VoiceHeight).AddArgument($crewTurns)
        [pscustomobject]@{ Shell = $worker; Space = $workerSpace; Working = $worker.BeginInvoke() } })
        $prepare = { param($index, $slot) $job = [hashtable]::Synchronized(@{ Text = $passages[$index]; Index = $index; Input = $inputs[$slot]; Target = $inputs[$slot].Bytes; Done = [Threading.ManualResetEventSlim]::new(); Error = $null }); $jobs.Add($job); $job }
        $render = { param($job)
            while (!$job.Done.Wait(1000)) { foreach ($one in $crew) { if ($one.Working.IsCompleted) { $null = $one.Shell.EndInvoke($one.Working); throw 'A worker stopped.' } } }; if ($job.Error) { throw $job.Error }
            $at = 110624 * $job.Index; $digest = [byte[]]::new(512); [Buffer]::BlockCopy($job.Style, 0, $digest, 0, 512)
            if ($documentStyles -and [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($digest)) -cne [Convert]::ToHexString($documentStyles, $at, 32)) { throw 'Generator style does not match the passage' }
        }
        $finish = { param($job)
            $at = 110624 * $job.Index
            $validSamples = [int](300 * $job.Ticks)
            if ($validSamples -lt 1 -or $validSamples -gt 282600) { throw 'Invalid generator sample count.' }
            if ($documentStyles) { $Marshal::Copy($documentStyles, $at + 32, [IntPtr]::Add($sharedTables.Pointer, 1593344), 110592) } else { $Marshal::Copy($job.Kms, 0, [IntPtr]::Add($sharedTables.Pointer, 1593344), 110592) }
                if ($validPcmOffset -ge 0) {
                    [Buffer]::BlockCopy($job.Input.Bytes, 0, $invokeAct, 0, $validPcmOffset)
                    [BitConverter]::GetBytes($validSamples).CopyTo($invokeAct, $validPcmOffset)
                } else { $Marshal::WriteIntPtr($argBlock, 16, $job.Input.Pointer) }
                if ($pass % 4 -eq 3) { $null = $clearWorkspace.Invoke($workspace, 0, [UIntPtr]::new([uint64]$outputBytes)) }
                $call = [Diagnostics.Stopwatch]::StartNew(); $code = [int]$invoke.DynamicInvoke($invokeArguments); $rendered.Add($call.Elapsed.TotalMilliseconds)
            if ($code -or $Marshal::ReadInt32($workspace, 36) -ne 7 -or $Marshal::ReadInt32($workspace, 44) -ne 1) { throw "Generator returned $code" }
            $bytes = [byte[]]::new(2 * $validSamples); $Marshal::Copy([IntPtr]::Add($workspace, $pcmOffset), $bytes, 0, $bytes.Length); , $bytes
        }
        $documentHash = $null; $lines.Add("Document=$($passages.Length) passages Workers=$workers")
        $passes = [int]$kv.Document * ($streamDocument ? 1 : 2)
        try {
        for ($pass = 0; $pass -lt $passes; $pass++) {
            $overlap = $streamDocument -or $frontOnly -or $pass % 2 -eq 0; $cpuTotal = 0.0; $said = [Collections.Generic.List[byte[]]]::new(); $prepared = [Collections.Generic.List[double]]::new(); $firstMs = 0.0; $stageTotals = @{}; $coreMs = @{}; $coreN = @{}; $gc0 = @(0..2 | ForEach-Object { [GC]::CollectionCount($_) }); $gcPause0 = [GC]::GetTotalPauseDuration().TotalMilliseconds
            $given = [Security.Cryptography.IncrementalHash]::CreateHash([Security.Cryptography.HashAlgorithmName]::SHA256)
            # When each passage was there, and how long collections held everything up since the one before. No single pause was longer.
            $arrived = [Collections.Generic.List[double]]::new(); $pauses = @{ Most = 0.0; Before = $gcPause0 }
            $arrive = { $arrived.Add($documentClock.Elapsed.TotalMilliseconds); $held = [GC]::GetTotalPauseDuration().TotalMilliseconds; $pauses.Most = [Math]::Max($pauses.Most, $held - $pauses.Before); $pauses.Before = $held }
            $rendered = [Collections.Generic.List[double]]::new(); $ahead = [Collections.Generic.Queue[object]]::new(); $asked = 0; $deep = $overlap ? $workers : 0
            if ($null -ne $ready) { $null = $ready.Wait(); $lines.Add("WorkersReadyMs=$($readyClock.Elapsed.TotalMilliseconds.ToString('F1',$inv)) Workers=$workers"); $ready = $null }
            $gcPause0 = $pauses.Before = [GC]::GetTotalPauseDuration().TotalMilliseconds; $gc0 = @(0..2 | ForEach-Object { [GC]::CollectionCount($_) })    # not what opening the workers cost
            $documentClock = [Diagnostics.Stopwatch]::StartNew()
            if ($streamDocument) {
                foreach ($slot in $slots) { $Marshal::WriteInt32($slot.State, 0) }
                $dspWaitTicks = $executedTiles = $requiredTiles = 0L
                $capacityWaitMs = 0.0
                $Marshal::WriteInt32($mailbox.Pointer, 64, 0)
                [Threading.Thread]::MemoryBarrier()
            }
            for ($i = 0; $i -lt $passages.Length; $i++) {
                while ($asked -lt $passages.Length -and $asked -le $i + $deep) { $ahead.Enqueue((& $prepare $asked ($asked % $inputs.Count))); $asked++; if (!$i -and $asked -ge [math]::Max(1, $deep)) { break } }
                $job = $ahead.Dequeue(); & $render $job
                while ($deep -and $asked -lt $passages.Length -and $asked -le $i + $deep) { $ahead.Enqueue((& $prepare $asked ($asked % $inputs.Count))); $asked++ }
                try {
                    $prepared.Add($job.Ms)
                    # Front-end time by stage across the pass (each worker's own clock), for the profile.
                    if ($null -ne $job.Core) { $coreMs["cpu$($job.Core)"] = [double]$coreMs["cpu$($job.Core)"] + $job.Ms; $coreN["cpu$($job.Core)"] = [int]$coreN["cpu$($job.Core)"] + 1 }
                    if ($null -ne $job.CpuMs) { $cpuTotal += [double]$job.CpuMs }
                    if ($job.Clock) { foreach ($k in @($job.Clock.Keys)) { $stageTotals[$k] = [double]$stageTotals[$k] + [double]$job.Clock[$k] } }
                    if ($streamDocument) {
                        $slot = $slots[$i % 2]
                        if ($i -ge 2) { . $consume $slot }
                        $slot.Samples = 300 * $job.Ticks
                        if ($slot.Samples -lt 1 -or $slot.Samples -gt 282600) { throw 'Invalid stream extent.' }
                        $Marshal::Copy($job.Input.Bytes, 0, $slot.Data, $validPcmOffset)
                        $Marshal::Copy($job.Kms, 0, $slot.Coefficients, 110592)
                        $Marshal::WriteInt32($slot.Data, $validPcmOffset, $slot.Samples)
                        [Threading.Thread]::MemoryBarrier()
                        $Marshal::WriteInt32($slot.State, $slot.Samples)
                        if (!$i) { $streamRunning = $streamShell.BeginInvoke() }
                    } elseif ($frontOnly) {
                        # The front end alone: silence of the passage's length stands in for its samples. The document's hash then says
                        # nothing, so pass 1 hashes all that the generator would have been given. That pass's time includes it.
                        if ($pass -eq 1) { $given.AppendData($job.Input.Bytes, 0, ($validPcmOffset -gt 0 ? $validPcmOffset : $job.Input.Bytes.Length)); if ($job.Kms -is [byte[]]) { $given.AppendData($job.Kms) } }
                        $said.Add([byte[]]::new(600 * $job.Ticks)); . $arrive
                        if (!$i) { $firstMs = $documentClock.Elapsed.TotalMilliseconds }
                    } else {
                        $said.Add((& $finish $job)); . $arrive
                        if (!$i) { $firstMs = $documentClock.Elapsed.TotalMilliseconds }
                    }
                }
                finally { $job.Done.Dispose() }
            }
            if ($streamDocument) {
                while ($said.Count -lt $passages.Length) { . $consume $slots[$said.Count % 2] }
                $Marshal::WriteInt32($slots[$passages.Length % 2].State, -1)
                [Threading.Thread]::MemoryBarrier()
                $streamResult = $streamShell.EndInvoke($streamRunning)
                $streamRunning = $null
                if ($streamResult.Count -ne 1 -or [int]$streamResult[0]) { throw "DSP stream did not complete: $streamResult" }
            }
            $documentMs = $documentClock.Elapsed.TotalMilliseconds; $documentBytes = [Linq.Enumerable]::Sum([int[]]@($said).ForEach({ $_.Length }))
            $whole = [byte[]]::new($documentBytes); $at = 0; foreach ($bytes in $said) { [Buffer]::BlockCopy($bytes, 0, $whole, $at, $bytes.Length); $at += $bytes.Length }
            $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($whole)); $documentHash ??= $hash; if ($hash -cne $documentHash) { $allOk = $false; throw 'The document changed between passes' }
            $invocations = $streamDocument ? 1 : $passages.Length
            if ($streamDocument) {
                $lines.Add("StreamPass=$pass RequiredPcmTiles=$requiredTiles RenderedPcmTiles=$executedTiles DspInputWaitMs=$(($dspWaitTicks/19200.0).ToString('F3',$inv)) ProducerCapacityWaitMs=$($capacityWaitMs.ToString('F3',$inv))")
            }
            # As a listener has it who starts at the first passage: the longest wait between two passages, the least sound still in hand
            # when one arrived, and the silence there would have been.
            $gap = 0.0; $lead = [double]::PositiveInfinity; $stall = 0.0; $played = 0.0
            for ($k = 1; $k -lt $arrived.Count; $k++) { $gap = [Math]::Max($gap, $arrived[$k] - $arrived[$k - 1]); $played += $said[$k - 1].Length / 48.0; $have = $played + $stall - ($arrived[$k] - $arrived[0]); $lead = [Math]::Min($lead, $have); if ($have -lt 0) { $stall -= $have } }
            if ($frontOnly -and $pass -eq 1) { $lines.Add("GeneratorInputSHA256=$([Convert]::ToHexString($given.GetHashAndReset()))") }
            $slow = [double[]]@($prepared | Sort-Object)
            $lines.Add("Latency=$pass FirstMs=$($firstMs.ToString('F1',$inv)) LongestGapMs=$($gap.ToString('F1',$inv)) LeastLeadMs=$($lead.ToString('F0',$inv)) StallMs=$($stall.ToString('F0',$inv)) PassageMedianMs=$($slow[[int][Math]::Floor($slow.Length / 2)].ToString('F1',$inv)) Passage95Ms=$($slow[[int][Math]::Floor(0.95 * ($slow.Length - 1))].ToString('F1',$inv)) PassageWorstMs=$($slow[-1].ToString('F1',$inv)) MostPauseBetweenPassagesMs=$($pauses.Most.ToString('F1',$inv))")
            $generatorMetric = $streamDocument ? 'ConsumerWaitMs' : 'Generator'
            $lines.Add("DocumentPass=$pass Overlap=$overlap Invocations=$invocations Ms=$($documentMs.ToString('F3',$inv)) Seconds=$(($documentBytes/48000.0).ToString('F3',$inv)) FirstMs=$($firstMs.ToString('F3',$inv)) Cleared=$(!$streamDocument -and $pass % 4 -eq 3) $generatorMetric=$(($rendered.Count ? [Linq.Enumerable]::Average($rendered) : 0.0).ToString('F1',$inv)) Prepare=$(([Linq.Enumerable]::Average($prepared)).ToString('F1',$inv)) Each=$(@($prepared).ForEach({ $_.ToString('F1',$inv) }) -join ',') CpuMs=$($cpuTotal.ToString('F0',$inv)) Stages=$(@($stageTotals.Keys | Sort-Object).ForEach({ "${_}:$(([double]$stageTotals[$_]).ToString('F0',$inv))" }) -join ',') Cores=$(@($coreMs.Keys | Sort-Object).ForEach({ "${_}:$($coreN[$_])x$(([double]$coreMs[$_]/$coreN[$_]).ToString('F0',$inv))" }) -join ',') GC=$(@(0..2 | ForEach-Object { [GC]::CollectionCount($_) - $gc0[$_] }) -join '/') GcPauseMs=$(([GC]::GetTotalPauseDuration().TotalMilliseconds - $gcPause0).ToString('F0',$inv)) SHA256=$hash")
        }
        } finally {
            try {
                if ($streamDocument) {
                    try {
                        if ($null -ne $streamRunning) {
                            $Marshal::WriteInt32($mailbox.Pointer, 64, 1)
                            [Threading.Thread]::MemoryBarrier()
                            $null = $streamShell.EndInvoke($streamRunning)
                        }
                    } finally { $streamShell.Dispose(); $streamSpace.Dispose() }
                }
            } finally {
                $jobs.CompleteAdding()
                foreach ($one in $crew) {
                    try { $null = $one.Shell.EndInvoke($one.Working) }
                    finally { $one.Shell.Dispose(); $one.Space.Dispose() }
                }
                foreach ($pending in $ahead) { $pending.Done.Dispose() }
                $jobs.Dispose()
                $Marshal::WriteIntPtr($argBlock, 16, $inputs[0].Pointer)
            }
        }
        [IO.File]::WriteAllBytes([IO.Path]::Combine($dir, 'tail-pcm.bin'), $whole); $lines.Add("CapturePcmSHA256=$documentHash")
        # The first words after a silence, one passage alone with nothing else running: when its pitch, its first 4.8 s and all of it
        # are ready, by how many threads share it. In turn, so that heat and clocks fall on all alike.
        if ($frontOnly -and (Get-Command Invoke-StudentParts -ErrorAction Ignore)) {
            $replies = [ordered]@{ Short = 'Yes, I can do that for you now.'; Middle = 'It was cold, and the wind had been blowing since morning, but nobody in the house seemed to mind it very much.'
                Long = 'When they reached the bridge at half past ten, the water was so high that they had to turn back, and the road behind them, which had been dry an hour before, was already under the river, so they left the cart where it stood and went on over the hill on foot.' }
            Start-KokoroStages $heartSystem; $took = @{}; $same = @{}; $long = @{}
            for ($round = 0; $round -lt 12; $round++) {
                foreach ($reply in $replies.Keys) { foreach ($n in 1, 2, 3, 4, 5, 6) {
                    $replyAt = @{ Shaped = 0.0; Early = 0.0 }; $clock = @{}; $replyWatch = [Diagnostics.Stopwatch]::StartNew()
                    $made = Invoke-KokoroStages $heartSystem $replies[$reply] $clock $null $false $null @{ Threads = $n; Lead = 384; Shaped = { $replyAt.Shaped = $replyWatch.Elapsed.TotalMilliseconds }; Early = { if (!$replyAt.Early) { $replyAt.Early = $replyWatch.Elapsed.TotalMilliseconds } } }
                    $all = $replyWatch.Elapsed.TotalMilliseconds; $bytes = [byte[]]::new(4 * $made.Field.Length); [Buffer]::BlockCopy($made.Field, 0, $bytes, 0, $bytes.Length); $digest = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes))
                    if (!$same[$reply]) { $same[$reply] = $digest; $long[$reply] = $made.F0.Length }; if ($same[$reply] -cne $digest) { throw "Shared by $n, the field of $reply differs." }
                    if ($round -lt 3) { continue }
                    foreach ($pair in @('Shaped', $replyAt.Shaped), @('Early', $replyAt.Early), @('All', $all), @('Pronunciation', $clock['Pronunciation']), @('Timing', $clock['Timing']), @('Pitch', $clock['Pitch']), @('Field', $clock['Field'])) { $key = "$reply $n $($pair[0])"; if (!$took[$key]) { $took[$key] = [Collections.Generic.List[double]]::new() }; $took[$key].Add([double]$pair[1]) }
                } }
            }
            foreach ($reply in $replies.Keys) { foreach ($n in 1, 2, 3, 4, 5, 6) { $lines.Add("Reply=$reply Ticks=$($long[$reply]) Threads=$n " + (@('Pronunciation', 'Timing', 'Pitch', 'Field', 'Shaped', 'Early', 'All').ForEach({ $v = [double[]]@($took["$reply $n $_"] | Sort-Object); "$_=$($v[$v.Length -shr 1].ToString('F1',$inv))/$($v[-1].ToString('F1',$inv))" }) -join ' ')) } }
            $lines.Add('ReplyFieldsSame=True')
        }
    }
    if ($requestLifetime) {
        $lines.Add("RequestsComplete=30 RequestSpanMs=$($requestClock.Elapsed.TotalMilliseconds.ToString('F3',$inv))")
        if ($requestClock.Elapsed.TotalSeconds -lt 120) { throw 'Request measurement was shorter than two minutes.' }
    }
    if ($allOk -and $kv.ContainsKey('AttributeBuffers')) {
        # The existing HmxConvRun dispatch returns AEE_EUNSUPPORTED (20) before
        # reading buffers for method 127. Keep its four-input/one-output ABI.
        # These calls produce no PCM and never replace the synthesis output.
        $cases = @(
            [pscustomobject]@{Name='Full'; Lengths=[long[]]@(4,$act.Length,$wts.Length,$tbl.Length,$out.Length)},
            [pscustomobject]@{Name='Small'; Lengths=[long[]]@(4,4,4,4,4)},
            [pscustomobject]@{Name='WithoutWeights'; Lengths=[long[]]@(4,$act.Length,4,$tbl.Length,$out.Length)})
        for ($probeRun = 0; $probeRun -lt 6; $probeRun++) {
            foreach ($case in $cases) {
                for ($i = 0; $i -lt 5; $i++) { $Marshal::WriteInt64($argBlock, 16 * $i + 8, $case.Lengths[$i]) }
                $probeArguments = [object[]]@($handle, [uint32]0x7F040100, $argBlock)
                $probeClock = [Diagnostics.Stopwatch]::StartNew()
                $probeRc = [int]$invoke.DynamicInvoke($probeArguments)
                $probeClock.Stop()
                $lines.Add("BufferProbe=$($case.Name) Run=$probeRun InvokeRc=$probeRc InvokeMs=$($probeClock.Elapsed.TotalMilliseconds.ToString('F3', $inv))")
                if ($probeRc -ne 20) { throw 'Buffer attribution dispatch did not return AEE_EUNSUPPORTED.' }
            }
        }
    }
    if ($ticks.Count) { $sorted = $ticks.ToArray(); [Array]::Sort($sorted); $median = $sorted[[int][math]::Floor($sorted.Count / 2)]
        $lines.Add("MedianRegionTicks=$median MedianRegionMs=$(($median / 19200.0).ToString('F3', $inv)) AudioSeconds=$(($samples / 24000.0).ToString('F3', $inv))") }
    # Diagnostic jobs without PCM declare Samples=1: nothing to play.
    if (-not $silent -and -not $requestLifetime -and $allOk -and $null -ne $pcm -and $samples -gt 1) {
        $audio = & $load 'Audio.AAudio.psm1' @($abi)
        $stream = & $audio.Open 24000 1
        $floats = [float[]]::new($samples); for ($j = 0; $j -lt $samples; $j++) { $floats[$j] = [float]($pcm[$j] / 32768.0) }
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $written = & $audio.Write $stream $floats $clock
        $drain = & $audio.Drain $stream 10000
        $lines.Add("Played=True WrittenFrames=$written DrainResult=$drain PlaybackMs=$($clock.Elapsed.TotalMilliseconds.ToString('F1', $inv))")
    }
    $passed = $allOk
    }
}
catch { $lines.Add(('Error=' + $_.Exception.Message + ' ' + $_.ScriptStackTrace).Replace("`r", ' ').Replace("`n", ' ')) }
finally {
    # The monitor reads the uncached workspace. Stop and join it before any
    # unmap/free, including when invocation or later processing throws.
    $keepWorkspace = $false
    if ($null -ne $progressShell) {
        try {
            $lastWord = 0
            if ($workspace -ne [IntPtr]::Zero) {
                $lastWord = $Marshal::ReadInt32([IntPtr]::Add($workspace, 262144))
                $Marshal::WriteInt32([IntPtr]::Add($workspace, 262144), 4, 1)
                [Threading.Thread]::MemoryBarrier()
            }
            if ($null -ne $progressAsync) {
                if (!$progressAsync.AsyncWaitHandle.WaitOne(5000)) { $progressShell.Stop() }
                $null = $progressShell.EndInvoke($progressAsync)
            }
            if ($lastWord -ne 0 -and $progressFile) { [IO.File]::AppendAllText($progressFile, "FinalWord=$lastWord`n") }
        } catch { $passed = $false; $lines.Add('ProgressCleanupError=' + $_.Exception.Message) }
        finally {
            if ($null -ne $progressAsync -and !$progressAsync.IsCompleted) { $keepWorkspace = $true; $passed = $false }
            else { $progressShell.Dispose() }
        }
    }
    if ($null -ne $stream -and $null -ne $audio) { try { $null = & $audio.Close $stream } catch { $lines.Add('CloseError=' + $_.Exception.Message) } }
    if (!$keepWorkspace) { foreach ($payload in $sharedPayloads) {
        try {
            $unmapRc = $payload.Unmap.Invoke(3,[uint64]$payload.RemoteAddress,[UIntPtr]::new([uint64]$payload.MappedBytes))
            $lines.Add("PayloadUnmapRc=$unmapRc")
            if ($unmapRc -eq 0) { $payload.Free.Invoke($payload.Pointer) } else { $passed=$false }
        }
        catch { $passed=$false; $lines.Add('PayloadCleanupError=' + $_.Exception.Message) }
    } }
    if ($null -ne $mappedWeights) { $mappedWeights.Close() }
    if ($opened) { $null = $close.DynamicInvoke([object[]]@($handle)) }
    if (!$keepWorkspace -and $workspace -ne [IntPtr]::Zero -and $null -eq $streamWorkspace) { $freeWorkspace.Invoke($workspace) }
    if ($workspaceLibc -ne [IntPtr]::Zero) { [Runtime.InteropServices.NativeLibrary]::Free($workspaceLibc) }
    foreach ($g in $pins) { $g.Free() }
    foreach ($a in $allocations) { $Marshal::FreeHGlobal($a) }
    if ($native -ne [IntPtr]::Zero) { [Runtime.InteropServices.NativeLibrary]::Free($native) }
    if ($managedProgram -and [IO.File]::Exists($managedProgram)) { [IO.File]::Delete($managedProgram) }
    $lines.Add("Passed=$passed")
    [IO.File]::WriteAllLines($receipt, $lines)
}
