<#
.SYNOPSIS
Checks and small tools for this repository. It does not build, speak or run anything on the phone: AGENTS.md names the current
script for each of those.

.DESCRIPTION
  Verify (default)            Parse every script, then check for files .gitignore excludes, C# and Python, file sizes, names that
                              differ only by case, JSON, C runtime bindings, the delayed handoff and the audio measures. CI runs this. No phone, no network.
  Files                       Only the checks on tracked files, a part of Verify: nothing staged or committed may match .gitignore,
                              hold C# or run Python. Run it before every commit.
  LineEndings [-Path]         Give every modified tracked file (or the one at -Path) back its committed line endings: unchanged
                              lines byte for byte from HEAD, changed lines in the file's dominant ending; the text is checked unchanged.
  BuildHost -OutputDirectory  Build and retain the pinned arm64 diagnostic APK under build/.
  MeasureAudio -Path          Read a WAV or folder of WAVs; return typed BS.1770-4 loudness, true peak and RMS measurements.
                              -Pattern Modulation measures periodic amplitude variation in active half-second windows instead.
  CompareAudio -Reference -Path [-OutputDirectory] [-Yardstick <wav>]
                              Compare two mono WAVs: waveform and magnitude SNR, mel-cepstral distortion, loudness envelope, f0 and
                              voicing, HNR; with -OutputDirectory also PNGs. -Pattern SpeechQuality checks aligned 24 kHz speech
                              against a clean render and throws on a regression.
  Api      [-Pattern]         Index of every function in this file, src/ and tools/*.psm1: name, file:line, parameters, summary.
  Find     -Pattern           Search tracked source and docs.
.EXAMPLE
pwsh -NoProfile -File ./Invoke-PowerMLDevelopment.ps1
.EXAMPLE
pwsh -NoProfile -File ./Invoke-PowerMLDevelopment.ps1 Api -Pattern 'Live'
#>
#requires -Version 7.4
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('Verify', 'Files', 'LineEndings', 'BuildHost', 'MeasureAudio', 'CompareAudio', 'Api', 'Find')]
    [string] $Command = 'Verify',
    [string] $Reference,
    [string] $OutputDirectory,
    [string] $Path,
    [string] $Pattern,
    [string] $Yardstick,
    # Pwsh-Development checkout; CI passes its own (checkout cannot write outside the workspace).
    [string] $SharedRoot,
    # Verify: a missing shared library is a failure, not a skip (CI).
    [switch] $RequireShared,
    [Alias('help')][switch] $h
)

$ErrorActionPreference = 'Stop'
if($h){Get-Help $PSCommandPath -Detailed;return}
$Root = $PSScriptRoot
$Build = Join-Path $Root 'build'
$Shared = if ($SharedRoot) { [IO.Path]::GetFullPath($SharedRoot) } else { [IO.Path]::GetFullPath((Join-Path $Root '../Pwsh-Development')) }

# Editors rewrite whole files with one line ending; this repository's files mix them. For each modified tracked file,
# git's hunk map (ignoring carriage returns) says which lines changed: unchanged lines are copied byte for byte from HEAD
# and changed lines take the file's dominant ending. The resulting text must equal the working text.
function Restore-PowerMLLineEndings {
    # File: one repository-relative file instead of every modified one.
    param([string]$File)
    $changed = if ($File) { @($File) } else { @(git -C $Root diff --name-only) }
    foreach ($relative in $changed) {
        $path = Join-Path $Root $relative
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { continue }
        # The committed bytes, read raw: PowerShell's native-command pipeline would split and re-join the lines.
        $info = [Diagnostics.ProcessStartInfo]::new('git', "-C `"$Root`" cat-file blob `"HEAD:$relative`""); $info.RedirectStandardOutput = $true; $info.UseShellExecute = $false
        $process = [Diagnostics.Process]::Start($info); $memory = [IO.MemoryStream]::new(); $process.StandardOutput.BaseStream.CopyTo($memory); $process.WaitForExit()
        $headText = [Text.Encoding]::UTF8.GetString($memory.ToArray())
        $headLines = @([regex]::Matches($headText, "[^`n]*`n|[^`n]+$") | ForEach-Object Value)
        $eol = if (([regex]::Matches($headText, "`r`n")).Count -ge ([regex]::Matches($headText, "(?<!`r)`n")).Count) { "`r`n" } else { "`n" }
        $workingText = [IO.File]::ReadAllText($path)
        $newLines = $workingText -split "`r?`n"; if ($newLines[-1] -eq '') { $newLines = $newLines[0..($newLines.Count - 2)] }
        $hunks = @(git -C $Root diff --ignore-cr-at-eol -U0 -- $relative | Select-String '^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@' | ForEach-Object {
            $g = $_.Matches[0].Groups
            [pscustomobject]@{ OldStart = [int]$g[1].Value; OldCount = $(if ($g[2].Success) { [int]$g[2].Value } else { 1 }); NewStart = [int]$g[3].Value; NewCount = $(if ($g[4].Success) { [int]$g[4].Value } else { 1 }) } })
        $builder = [Text.StringBuilder]::new(); $oldAt = 1
        foreach ($hunk in $hunks) {
            $oldFirst = if ($hunk.OldCount -eq 0) { $hunk.OldStart + 1 } else { $hunk.OldStart }
            while ($oldAt -lt $oldFirst) { $null = $builder.Append($headLines[$oldAt - 1]); $oldAt++ }
            for ($k = 0; $k -lt $hunk.NewCount; $k++) { $null = $builder.Append($newLines[$hunk.NewStart - 1 + $k] + $eol) }
            $oldAt += $hunk.OldCount
        }
        while ($oldAt -le $headLines.Count) { $null = $builder.Append($headLines[$oldAt - 1]); $oldAt++ }
        $rebuilt = $builder.ToString()
        $check = $rebuilt -split "`r?`n"; if ($check[-1] -eq '') { $check = $check[0..($check.Count - 2)] }
        if (($check -join "`n") -cne ($newLines -join "`n")) { throw "Line-ending restoration would change the text of $relative." }
        if ($rebuilt -cne $workingText) { [IO.File]::WriteAllText($path, $rebuilt, [Text.UTF8Encoding]::new($false)) }
        [pscustomobject]@{ Path = $relative; Hunks = $hunks.Count; Rewritten = ($rebuilt -cne $workingText) }
    }
}

# Imported once per process: the module holds the resident device session.
function Import-Evaluator { if (-not (Get-Module PowerML.Evaluator)) { Import-Module (Join-Path $Root 'tools/PowerML.Evaluator.psm1') -Global } }

function Test-KokoroCasePairs {
    $sharedLibrary = Join-Path $Shared 'tools/SharedLibrary.psm1'
    if (-not (Test-Path -LiteralPath $sharedLibrary)) {
        if ($RequireShared) { throw "shared library not present at $Shared" }
        return 'SKIP case-pairs: shared library not present'
    }
    Import-Module $sharedLibrary
    $ps = @(git -C $Root ls-files '*.ps1' '*.psm1') | ForEach-Object { Join-Path $Root $_ }
    if ($LASTEXITCODE -ne 0) { throw 'git ls-files failed.' }
    $findings = @(Test-PowerShellCasePair -Path $ps -MaxResults ([int]::MaxValue) 6>$null)
    $known = (Import-PowerShellDataFile (Join-Path $Root 'tools/Kokoro.CasePairs.psd1')).Known
    $knownKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $currentKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($entry in $known) { [void]$knownKeys.Add("$($entry.File)`0$($entry.Names)") }
    $newFindings = foreach ($finding in $findings) {
        $key = "$($finding.File)`0$($finding.Names)"
        [void]$currentKeys.Add($key)
        if (-not $knownKeys.Contains($key)) { "$($finding.File) $($finding.Names)" }
    }
    foreach ($entry in $known) {
        if (-not $currentKeys.Contains("$($entry.File)`0$($entry.Names)")) {
            Write-Host "resolved: $($entry.File) $($entry.Names)"
        }
    }
    if ($newFindings) { throw ('new findings: ' + ($newFindings -join '; ')) }
    "PASS case-pairs: $($findings.Count) known, 0 new"
}

# Word-wraps text to the console width (120 when redirected) with a hanging indent; never truncates.
function Format-Wrapped([string] $Text, [int] $Indent = 2, [int] $Hang = 0, [string] $Lead = '') {
    $width = 120
    if (-not [Console]::IsOutputRedirected) { try { $w = [Console]::WindowWidth; if ($w -ge 40) { $width = $w - 1 } } catch { } }
    $line = (' ' * $Indent) + $Lead
    $pad = ' ' * ($Indent + $Hang)
    $fresh = $true
    foreach ($word in $Text -split '\s+' | Where-Object { $_ }) {
        if (-not $fresh -and $line.Length + 1 + $word.Length -gt $width) { $line; $line = $pad + $word }
        else { $line += $(if ($fresh) { $word } else { ' ' + $word }) }
        $fresh = $false
    }
    $line
}

# ---- API index ----------------------------------------------------------------------------------------------------------
# Every function in this file, src/ and tools/*.psm1: name, file:line, parameters and its leading comment line.
function Get-PowerMLApi {
    param([string] $Pattern)
    $files = @(Get-Item $PSCommandPath) + @(Get-ChildItem (Join-Path $Root 'src') -Recurse -Filter '*.ps1') + @(Get-ChildItem (Join-Path $Root 'tools') -Filter '*.psm1')
    foreach ($f in $files) {
        $lines = [IO.File]::ReadAllLines($f.FullName)
        $ast = [Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$null)
        foreach ($fn in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
            $i = $fn.Extent.StartLineNumber - 2; $comment = $null
            while ($i -ge 0 -and $lines[$i].TrimStart().StartsWith('#') -and -not $lines[$i].TrimStart().StartsWith('# ----')) { $comment = $lines[$i].Trim().TrimStart('#').Trim(); $i-- }
            if (-not $comment) { $first = $fn.Body.Extent.Text -split "`n" | Select-Object -Skip 1 | Where-Object { $_.Trim() } | Select-Object -First 1; if ($first -and $first.Trim().StartsWith('#')) { $comment = $first.Trim().TrimStart('#').Trim() } }
            $params = @(if ($fn.Body.ParamBlock) { $fn.Body.ParamBlock.Parameters } elseif ($fn.Parameters) { $fn.Parameters }) | ForEach-Object { $_.Name.VariablePath.UserPath }
            $item = [pscustomobject]@{ Name = $fn.Name; Location = "$([IO.Path]::GetRelativePath($Root, $f.FullName)):$($fn.Extent.StartLineNumber)"; Parameters = $params -join ', '; Summary = $comment }
            if (-not $Pattern -or $item.Name -match $Pattern -or "$($item.Summary)" -match $Pattern -or $item.Location -match $Pattern) { $item }
        }
    }
}

function New-PowerMLDiagnosticHost {
    param([Parameter(Mandatory)][string] $OutputDirectory)
    $outputPath = [IO.Path]::GetFullPath($OutputDirectory)
    $buildPrefix = [IO.Path]::GetFullPath($Build) + [IO.Path]::DirectorySeparatorChar
    if (-not $outputPath.StartsWith($buildPrefix, [StringComparison]::OrdinalIgnoreCase) -or
        (Test-Path -LiteralPath $outputPath)) { throw 'Choose a fresh host output directory under build/.' }
    Import-Evaluator
    $sourceRoot = Get-PowerMLPwshSource -Pin pwshUpstream
    $setupPath = Join-Path $sourceRoot 'setup.ps1'
    # Admission also checks that the running emitter and packaged SMA versions match.
    $null = & (Join-Path $Root 'src/build/Import-PwshBuildFunction.ps1') -SetupPath $setupPath -FunctionName New-SignedApk
    $baseDirectory = Join-Path $outputPath 'base'
    [void][IO.Directory]::CreateDirectory($baseDirectory)
    $baseApk = Join-Path $baseDirectory 'pwsh-base-arm64.apk'
    $cacheRoot = Join-Path $env:LOCALAPPDATA 'Kokoro-Hexagon/UpstreamBuild'
    $buildLog = Join-Path $outputPath 'host-build.log'
    if (-not $env:PWSH_SIGNING_KEY -or -not [IO.File]::Exists($env:PWSH_SIGNING_KEY)) {
        throw 'Configure PWSH_SIGNING_KEY with the existing upstream signing identity before building the base host.'
    }
    & $setupPath -Headless -Step 9 -Architecture arm64 -Payload Minimal -Startup Profile -Debuggable -Packages Folder `
        -CacheDirectory (Join-Path $cacheRoot 'packages') -SigningKeyPath $env:PWSH_SIGNING_KEY `
        -OutputDirectory $baseDirectory -ApkPath $baseApk -KeepIntermediates -AcceptWritePlan *> $buildLog
    if (-not (Test-Path -LiteralPath $baseApk)) { throw 'Pinned host build failed; inspect the local host-build.log.' }
    & (Join-Path $Root 'tools/Build-KokoroApk.ps1') -BaseApk $baseApk -BaseSHA256 (Get-FileHash -LiteralPath $baseApk).Hash `
        -SetupPath $setupPath -OutputDirectory $outputPath -Debuggable -DiagnosticVendorRpc
}

# No C runtime in anything this repository emits or binds (skill no-c-runtime). Banned library names, matched on the
# name without directory, version suffix or extension.
$script:PowerMLCRuntimeLibraries = @('libc', 'libm', 'libdl', 'libc++', 'libc++_shared', 'libstdc++', 'libgcc', 'libgcc_s',
    'libunwind', 'msvcrt', 'msvcr', 'ucrtbase', 'vcruntime', 'api-ms-win-crt')
# Open C runtime defects: bindings that exist today and must be replaced. Approved by the team lead on 2026-10-30.
# Verify prints every entry. The list only shrinks: a binding not listed fails Verify, and an entry whose binding is
# gone fails Verify until the entry is removed with the fix.
$script:PowerMLCRuntimeOpenDefects = @(
    [pscustomobject]@{ Path = 'src/runspace/Native.Binding.psm1'; Library = 'libc.so'; Export = 'memcpy'
        Use = 'startup copy of a mapped payload into FastRPC shared memory'; Replacement = 'managed copy (chunked Marshal.Copy or an emitted cpblk method), proven on the phone' }
    [pscustomobject]@{ Path = 'src/runspace/KokoroGeneratorTailProbe.ps1'; Library = 'libc.so'; Export = 'setenv'
        Use = 'ADSP_LIBRARY_PATH and DSP_LIBRARY_PATH for FastRPC library search'; Replacement = 'not identified; FastRPC reads the process environment' }
)


function Test-PowerMLCRuntimeName([string]$Name) {
    $leaf = [IO.Path]::GetFileName($Name).ToLowerInvariant()
    $cut = $leaf.IndexOf('.so'); if ($cut -lt 0) { $cut = $leaf.IndexOf('.dll') }; if ($cut -ge 0) { $leaf = $leaf.Substring(0, $cut) }
    foreach ($banned in $script:PowerMLCRuntimeLibraries) { if ($leaf -ceq $banned -or $leaf.StartsWith($banned + '-') -or ($banned -cin @('msvcr', 'vcruntime', 'api-ms-win-crt') -and $leaf.StartsWith($banned))) { return $true } }
    $false
}

function Get-PowerMLElfImports([string]$Path) {
    # DT_NEEDED names and undefined dynamic symbols of a 32-bit little-endian ELF (the Hexagon libraries we emit).
    $bytes = [IO.File]::ReadAllBytes($Path)
    if ($bytes.Length -lt 52 -or $bytes[0] -ne 0x7f -or $bytes[1] -ne 0x45 -or $bytes[2] -ne 0x4c -or $bytes[3] -ne 0x46) { throw "Not an ELF file: $Path" }
    if ($bytes[4] -ne 1 -or $bytes[5] -ne 1) { throw "Only 32-bit little-endian ELF is read here: $Path" }
    $sectionOffset = [BitConverter]::ToUInt32($bytes, 32); $entrySize = [BitConverter]::ToUInt16($bytes, 46); $sectionCount = [BitConverter]::ToUInt16($bytes, 48)
    $sections = @(for ($i = 0; $i -lt $sectionCount; $i++) {
        $at = $sectionOffset + $i * $entrySize
        [pscustomobject]@{ Type = [BitConverter]::ToUInt32($bytes, $at + 4); Offset = [BitConverter]::ToUInt32($bytes, $at + 16)
            Size = [BitConverter]::ToUInt32($bytes, $at + 20); Link = [BitConverter]::ToUInt32($bytes, $at + 24) }
    })
    $readString = { param($Table, $Index) $start = $Table.Offset + $Index; $end = $start; while ($bytes[$end] -ne 0) { $end++ }; [Text.Encoding]::ASCII.GetString($bytes, $start, $end - $start) }
    $needed = [Collections.Generic.List[string]]::new(); $undefined = [Collections.Generic.List[string]]::new()
    foreach ($section in $sections) {
        if ($section.Type -eq 6) {
            for ($at = $section.Offset; $at -lt $section.Offset + $section.Size; $at += 8) {
                if ([BitConverter]::ToInt32($bytes, $at) -eq 1) { $needed.Add((& $readString $sections[$section.Link] ([BitConverter]::ToUInt32($bytes, $at + 4)))) }
            }
        }
        if ($section.Type -eq 11) {
            for ($at = $section.Offset + 16; $at -lt $section.Offset + $section.Size; $at += 16) {
                $name = & $readString $sections[$section.Link] ([BitConverter]::ToUInt32($bytes, $at))
                if ($name -and [BitConverter]::ToUInt16($bytes, $at + 14) -eq 0) { $undefined.Add($name) }
            }
        }
    }
    [pscustomobject]@{ Needed = $needed.ToArray(); Undefined = $undefined.ToArray() }
}

function Test-PowerMLCRuntime {
    # Emitted DSP libraries, emitted managed assemblies and tracked PowerShell source, against the banned libraries.
    $failures = [Collections.Generic.List[string]]::new()
    $libraries = @(Get-ChildItem -LiteralPath (Join-Path $Root 'build') -Recurse -File -Filter '*.so' -ErrorAction SilentlyContinue |
        Where-Object { $_.Name.StartsWith('libkokoro', [StringComparison]::Ordinal) -or $_.Name.StartsWith('libkqnn', [StringComparison]::Ordinal) })
    foreach ($library in $libraries) {
        foreach ($name in (Get-PowerMLElfImports $library.FullName).Needed) { if (Test-PowerMLCRuntimeName $name) { $failures.Add("$($library.Name) needs $name") } }
    }
    $assemblies = @(Get-ChildItem -LiteralPath (Join-Path $Root 'build/phonemizer/english/driver') -Recurse -File -Filter '*.dll' -ErrorAction SilentlyContinue)
    foreach ($assembly in $assemblies) {
        $stream = [IO.File]::OpenRead($assembly.FullName)
        try {
            $pe = [Reflection.PortableExecutable.PEReader]::new($stream)
            if (-not $pe.HasMetadata) { continue }
            $metadata = [Reflection.Metadata.PEReaderExtensions]::GetMetadataReader($pe)
            foreach ($handle in $metadata.ModuleReferences) {
                $name = $metadata.GetString($metadata.GetModuleReference($handle).Name)
                if (Test-PowerMLCRuntimeName $name) { $failures.Add("$($assembly.Name) imports $name") }
            }
        }
        finally { $stream.Dispose() }
    }
    # Source bindings: NativeLibrary.Load and DllImport of a banned library, found by the SMA parser.
    $found = [Collections.Generic.List[object]]::new()
    $files = @(git -C $Root -c core.quotepath=false ls-files '*.ps1' '*.psm1')
    foreach ($file in $files) {
        $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $Root $file), [ref]$null, [ref]$null)
        $loads = $ast.FindAll({ param($node)
            ($node -is [Management.Automation.Language.InvokeMemberExpressionAst] -and $node.Static -and $node.Member.Extent.Text -ceq 'Load' -and $node.Expression.Extent.Text -match 'NativeLibrary\]$') -or
            ($node -is [Management.Automation.Language.AttributeAst] -and $node.TypeName.Name -match '^DllImport(Attribute)?$') }, $true)
        foreach ($load in $loads) {
            $arguments = if ($load -is [Management.Automation.Language.AttributeAst]) { $load.PositionalArguments } else { $load.Arguments }
            foreach ($argument in @($arguments)) {
                if ($argument -is [Management.Automation.Language.StringConstantExpressionAst] -and (Test-PowerMLCRuntimeName $argument.Value)) {
                    $found.Add([pscustomobject]@{ Path = $file.Replace('\', '/'); Line = $load.Extent.StartLineNumber; Library = $argument.Value })
                }
            }
        }
    }
    foreach ($binding in $found) {
        if (-not @($script:PowerMLCRuntimeOpenDefects | Where-Object { $_.Path -ceq $binding.Path -and $_.Library -ceq $binding.Library }).Count) {
            $failures.Add("$($binding.Path):$($binding.Line) binds $($binding.Library) and is not a recorded open defect")
        }
    }
    foreach ($defect in $script:PowerMLCRuntimeOpenDefects) {
        if (-not @($found | Where-Object { $_.Path -ceq $defect.Path -and $_.Library -ceq $defect.Library }).Count) {
            $failures.Add("$($defect.Path) no longer binds $($defect.Library): remove its open-defect entry with the fix")
        }
    }
    if ($failures.Count) { throw ('C runtime found: ' + ($failures -join '; ')) }
    "PASS no-c-runtime: $($libraries.Count) emitted DSP libraries and $($assemblies.Count) emitted assemblies import no C runtime"
    foreach ($defect in $script:PowerMLCRuntimeOpenDefects) {
        "  OPEN C RUNTIME DEFECT: $($defect.Path) binds $($defect.Export) from $($defect.Library) ($($defect.Use)). Replace with: $($defect.Replacement)."
    }
}

# Files over 1 MB that belong in the repository, at the exact size they were accepted at.
$script:PowerMLLargeFiles = @{
    'student/percepts/pronunciation/readings.tsv' = 1567596       # the retained readings, as text that can be reviewed
    'student/melody/heart.bin' = 1066872                          # the learned melody, a current resource in PowerML.psd1
    'student/voice-levels/packs.f32' = 3833856                     # the generator's levels of 52 voices, a current resource in PowerML.psd1
}

# No JSON that we provide (Pwsh-Development docs/SOURCE-DATA-CONTRACT.md): we read JSON others provide and never store, write or
# exchange it ourselves. A list that only shrinks: a file not listed that uses or is JSON fails Verify, and a listed file that no
# longer does fails until its entry is removed with the change.
$script:PowerMLJsonFiles = @(
    'lib/manifest.json'
    'student/percepts/timing/fixtures.json'
)
$script:PowerMLJsonUses = @(
    # The header of the author's .safetensors weights is JSON by that format's definition. Read, never written.
    'demucs/directml/Demucs.ps1'
    'demucs/directml/Write-DemucsReference.ps1'
    # The header of a .safetensors file and a tokenizer's word list are JSON by their makers' formats. Read, never written.
    'stable-diffusion/directml/StableDiffusion.ps1'
    # A browser page speaks JSON to its server, and the same records are kept on disk.
    'yue2/knobs/Knobs.Common.ps1'
    'yue2/knobs/Maker-Cpu.ps1'
    'yue2/knobs/Start-Knobs.ps1'
    'yue2/knobs/Test-Knobs.ps1'
    'Invoke-HexagonDevelopment.ps1'
    'Invoke-PowerMLDevelopment.ps1'
    'PowerML.ps1'
    'phonemizer/Invoke-EnglishPhonemizer.ps1'
    'src/build/Import-PwshBuildFunction.ps1'
    'src/jobs/Kokoro.FoldedTables.ps1'
    'src/runspace/KokoroGeneratorTailProbe.ps1'
    'student/Find-Distinctions.ps1'
    'student/Invoke-HeartDecoderReduction.ps1'
    'student/Invoke-HeartUtterance.ps1'
    'student/Invoke-SpeakerObservation.ps1'
    'student/SpeakerObservation.psm1'
    'student/Start-SpeakerAcquisition.ps1'
    'student/Test-HeartTiming.ps1'
    'student/percepts/Build-HeartPercepts.ps1'
    'tools/Build-KokoroApk.ps1'
    'tools/Get-KokoroModelInput.ps1'
    'tools/Get-PhonemizerInput.ps1'
    'tools/Invoke-GeneratorTailProbe.ps1'
    'tools/Invoke-KokoroPrecomputedDecoder.ps1'
    'tools/PowerML.Evaluator.psm1'
    'tools/experiments/generator-throughput-20261119/Export-ExperimentGenerator.ps1'
    'tools/experiments/generator-throughput-20261119/New-ManagedGeneratorAssembly.ps1'
    'tools/experiments/generator-throughput-20261119/Read-ExperimentGeneratorTiming.ps1'
)

function Test-PowerMLJsonCensus {
    # The pattern is assembled at run time so this check's own text is not counted as a use.
    $pattern = 'ConvertFrom-' + 'Json|ConvertTo-' + 'Json|Json' + 'Serializer|Json' + 'Document|Utf8Json' + 'Reader|\.' + 'json\b'
    $stored = @(git -C $Root -c core.quotepath=false ls-files | Where-Object { $_.EndsWith('.json', [StringComparison]::OrdinalIgnoreCase) })
    $uses = @(git -C $Root -c core.quotepath=false ls-files '*.ps1' '*.psm1' | Where-Object { Select-String -LiteralPath (Join-Path $Root $_) -Pattern $pattern -Quiet })
    $failures = [Collections.Generic.List[string]]::new()
    foreach ($file in $stored) { if ($script:PowerMLJsonFiles -cnotcontains $file) { $failures.Add("$file is JSON and is not in the census") } }
    foreach ($file in $script:PowerMLJsonFiles) { if ($stored -cnotcontains $file) { $failures.Add("$file is gone: remove it from the census") } }
    foreach ($file in $uses) { if ($script:PowerMLJsonUses -cnotcontains $file) { $failures.Add("$file uses JSON and is not in the census") } }
    foreach ($file in $script:PowerMLJsonUses) { if ($uses -cnotcontains $file) { $failures.Add("$file no longer uses JSON: remove it from the census") } }
    if ($failures.Count) { throw ('JSON census: ' + ($failures -join '; ')) }
    "PASS no-json: census holds at $($stored.Count) JSON files and $($uses.Count) scripts that use JSON; each is to be converted (SOURCE-DATA-CONTRACT.md)"
}

# A tracked file that .gitignore excludes was forced in: weights, pictures, video, built files. The ! lines in .gitignore are
# the allow list.
function Test-PowerMLTrackedFiles {
    $blocked = @(git -C $Root -c core.quotepath=false -c core.ignorecase=true ls-files --cached --ignored --exclude-per-directory=.gitignore)
    if ($LASTEXITCODE -ne 0) { throw 'git ls-files failed.' }
    if ($blocked.Count) { throw ('files that .gitignore keeps out of this repository: ' + ($blocked -join ', ')) }
}

# Scripts that already hold C#, with the number of lines that hand it over. The list only shrinks.
$script:PowerMLCSharpUses = @{
    'demucs/directml/Demucs.ps1' = 1
    'demucs/directml/Write-DemucsReference.ps1' = 1
    'yue2/phone-test/New-LowBitCheck.ps1' = 1
}

# C# handed to a compiler from a script, and Python run by a script or a workflow. Source files are .gitignore's part.
# The words are joined at run time so this check does not find itself.
function Test-PowerMLLanguages {
    $add = 'Add-' + 'Type '; $cs = '.' + 'cs'; $py = 'pyt' + 'hon'
    $scripts = @('*.ps1', '*.psm1', '*.psd1'); $steps = @('*.yml', '*.yaml', '*.sh', '*.cmd', '*.bat')
    $csharp = @(('-Type' + 'Def'), ('-Member' + 'Def'), ($add + '@'), ($add + '$'), ($add + "'"), ($add + '"'), ('CSharp' + 'Comp'), ('CSharp' + 'Code'), ('CSharp' + 'Syntax'),
        ('setup-' + 'dotnet'), ('dotnet ' + 'build'), ('dotnet ' + 'run'), ('dotnet ' + 'publish'), ($cs + "'"), ($cs + '"'), ($cs + ' '))
    $failures = foreach ($search in @(
            @{ Words = $csharp; Files = $scripts + $steps; Allowed = $script:PowerMLCSharpUses; Name = 'C#' }
            @{ Words = @($py, ('pip ' + 'install')); Files = $steps; Allowed = @{}; Name = 'Python' }
            @{ Words = @(("& $py"), "${py}3", "$py -", "$py.exe", ('pip ' + 'install')); Files = $scripts; Allowed = @{}; Name = 'Python' })) {
        $words = foreach ($word in $search.Words) { '-e'; $word }
        $found = @(git -C $Root -c core.quotepath=false grep --cached -I -i -c -F @words -- @($search.Files))
        if ($LASTEXITCODE -gt 1) { throw 'git grep failed.' }
        $global:LASTEXITCODE = 0  # 1 is git grep finding nothing; a caller would read it as a failure
        foreach ($line in $found) {
            $cut = $line.LastIndexOf(':'); $file = $line.Substring(0, $cut); $count = [int]$line.Substring($cut + 1)
            if ($count -gt [int]$search.Allowed[$file]) { "$file holds $($search.Name) on $count lines, $([int]$search.Allowed[$file]) allowed" }
        }
    }
    if ($failures) { throw ('C# and Python stay out of this repository: ' + ($failures -join '; ')) }
}

# Dot-sourced (. ./Invoke-PowerMLDevelopment.ps1): the functions above are the API; no command runs.
if ($MyInvocation.InvocationName -eq '.') { return }

switch ($Command) {
    'Verify' {
        $checks = [ordered]@{
            'parse' = {
                $files = @(git -C $Root -c core.quotepath=false ls-files '*.ps1' '*.psm1' '*.psd1')
                if ($LASTEXITCODE -ne 0) { throw 'git ls-files failed.' }
                $failures = [Collections.Generic.List[string]]::new()
                foreach ($file in $files) {
                    $tokens = $null; $parseErrors = $null
                    $null = [System.Management.Automation.Language.Parser]::ParseFile(
                        (Join-Path $Root $file), [ref]$tokens, [ref]$parseErrors)
                    foreach ($parseError in $parseErrors) {
                        # A script may name a class that another script it is loaded beside declares.
                        if ($parseError.ErrorId -ceq 'TypeNotFound' -and $parseError.Message -match '\[(\w+)\]' -and
                            (git -C $Root grep -lE "^\s*class $($Matches[1])\b" -- '*.ps1' '*.psm1')) { continue }
                        # These PSC-owned types are loaded by Build-Demucs before its mandatory typed compilation.
                        # The offline parser cannot load the generated faculty. Keep the scope and names exact.
                        if ($file -ceq 'demucs/Demucs.ps1' -and $parseError.ErrorId -ceq 'TypeNotFound' -and
                            $parseError.Message -match '\[(\w+)\]' -and $Matches[1] -cin @(
                                'PscDxbcCompute','PscDxbcOperand','PscD3D12Compute','PscD3D12ComputeBuffer','PscD3D12Readback'
                            )) { continue }
                        $failures.Add("${file}:$($parseError.Extent.StartLineNumber): $($parseError.Message)")
                    }
                }
                if ($failures.Count) { throw ($failures -join '; ') }
            }
            'build-untracked' = {
                $files = @(git -C $Root ls-files build)
                if ($LASTEXITCODE -ne 0) { throw 'git ls-files build failed.' }
                if ($files.Count) { throw ('tracked build files: ' + ($files -join ', ')) }
            }
            'files' = { Test-PowerMLTrackedFiles }
            'languages' = { Test-PowerMLLanguages }
            'size' = {
                $files = @(git -C $Root -c core.quotepath=false ls-files)
                if ($LASTEXITCODE -ne 0) { throw 'git ls-files failed.' }
                $oversized = foreach ($file in $files) {
                    $length = (Get-Item -Force -LiteralPath (Join-Path $Root $file)).Length
                    # Parts under assets/ are joined and checked against PowerML.psd1 by Restore-PowerMLAssets.ps1.
                    if ($length -gt 1MB -and $script:PowerMLLargeFiles[$file] -ne $length -and !($file -clike 'assets/*' -and $length -le 45MB)) { "${file}: $length bytes" }
                }
                if ($oversized) { throw ($oversized -join '; ') }
            }
            'delayed-decoder-handoff' = {
                Import-Module (Join-Path $Root 'tools/Kokoro.CaptureKernels.psm1')
                $rng = [Random]::new(41)
                foreach ($ticks in 2,30,32,34,942) {
                    foreach ($delay in 0,2,20,32,34) {
                        $source = [byte[]]::new(7 + 32768 * [int][Math]::Ceiling(($ticks + $delay) / 32))
                        $rng.NextBytes($source)
                        $actual = ConvertFrom-KokoroDelayedCroutons $source 7 $ticks $delay
                        $expected = [uint16[]]::new(16384 * [int][Math]::Ceiling($ticks / 32))
                        [Array]::Fill($expected,[uint16]0x8000)
                        for ($tick = 0; $tick -lt $ticks; $tick += 2) {
                            $from = $tick + $delay
                            for ($block = 0; $block -lt 16; $block++) {
                                $src = 7 + 32768 * ($from -shr 5) + 2048 * $block + 64 * ($from -band 31)
                                $dst = 32768 * ($tick -shr 5) + 2048 * $block + 64 * ($tick -band 31)
                                [Buffer]::BlockCopy($source,$src,$expected,$dst,128)
                            }
                        }
                        $bytes = [byte[]]::new($expected.Length * 2)
                        [Buffer]::BlockCopy($expected,0,$bytes,0,$bytes.Length)
                        if (![Linq.Enumerable]::SequenceEqual[byte]($bytes,$actual)) { throw "Handoff mismatch: ticks=$ticks delay=$delay" }
                    }
                }
            }
            'case-pairs' = { Test-KokoroCasePairs }
            'audio-measurement' = {
                Import-Module (Join-Path $Root 'tools/Kokoro.AudioMeasurement.psm1')
                Test-KokoroAudioMeasurement
            }
            'no-c-runtime' = { Test-PowerMLCRuntime }
            'no-json' = { Test-PowerMLJsonCensus }
        }
        $failed = $false
        foreach ($name in $checks.Keys) {
            try {
                $result = & $checks[$name]
                if ($name -cin @('case-pairs', 'no-c-runtime', 'no-json')) { $result } else { "PASS $name" }
            }
            catch {
                $failed = $true
                'FAIL {0}: {1}' -f $name, ($_.Exception.Message -replace '\s+', ' ')
            }
        }
        if ($failed) { exit 1 }
        exit 0
    }
    'Files' { Test-PowerMLTrackedFiles; 'PASS files'; Test-PowerMLLanguages; 'PASS languages' }
    'LineEndings' { Restore-PowerMLLineEndings -File $Path }
    'BuildHost' {
        if (-not $OutputDirectory) { throw 'BuildHost needs -OutputDirectory under build/.' }
        New-PowerMLDiagnosticHost -OutputDirectory $OutputDirectory
    }
    'MeasureAudio' {
        if (-not $Path) { throw 'MeasureAudio needs -Path (a WAV file or folder).' }
        Import-Module (Join-Path $Root 'tools/Kokoro.AudioMeasurement.psm1')
        if ($Pattern -eq 'Modulation') { Measure-KokoroEnvelopeModulation -Path $Path }
        else { Measure-KokoroAudio -Path $Path }
    }
    'CompareAudio' {
        if (-not $Reference -or -not $Path) { throw 'CompareAudio needs -Reference and -Path (mono WAVs at one rate).' }
        Import-Module (Join-Path $Root 'tools/Kokoro.AudioMeasurement.psm1')
        if ($Pattern -ceq 'SpeechQuality') {
            $quality = Compare-KokoroSpeechQuality -Reference $Reference -Candidate $Path
            $quality
            if (-not $quality.Passed) { throw 'Speech quality regression against the aligned clean reference.' }
            return
        }
        Compare-KokoroAudio -Reference $Reference -Candidate $Path -Yardstick $Yardstick -ImageDirectory $OutputDirectory
    }
    'Api' { Get-PowerMLApi -Pattern $Pattern | Format-Table -AutoSize -Wrap | Out-String -Width 220 }
    'Find' {
        if (-not $Pattern) { throw 'Find needs -Pattern.' }
        $files = @(git -C $Root ls-files) | Where-Object { $_ -match '\.(ps1|psm1|psd1|md|json|py)$' } | ForEach-Object { Join-Path $Root $_ }
        Select-String -Path $files -Pattern $Pattern | Select-Object -First 60 |
            ForEach-Object { Format-Wrapped $_.Line.Trim() -Indent 0 -Hang 4 -Lead ('{0}:{1}: ' -f [IO.Path]::GetRelativePath($Root, $_.Path), $_.LineNumber) }
    }
}
