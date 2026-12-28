using module ./SpeakerObservation.psm1
#requires -Version 7.7
param(
    [Parameter(Mandatory)][string] $Root,
    [string] $Plan = (Join-Path $PSScriptRoot 'SpeakerObservationPlan.csv'),
    [ValidateSet('Acquire','Verify')][string] $Mode = 'Acquire',
    [string] $InputRepository,
    [string] $HeartPackage,
    [string] $Renderer,
    [ValidateRange(16,65536)][int] $MaxStoreMiB = 1024,
    [ValidateRange(0,10000)][int] $Limit = 0,
    [string[]] $Voices = @('af_heart','am_michael','af_bella'),
    [ValidateRange(1,64)][int] $Threads = 4,
    [ValidateRange(1,510)][int] $MaxPhones = 510,
    [string] $ControlPath,
    [switch] $NaturalOnly
)
$ErrorActionPreference = 'Stop'
$rootPath = [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Root))
$repo = Split-Path $PSScriptRoot -Parent
$catalog = [ordered]@{
    af_heart='0AB5709B8FFAB19BFD849CD11D98F75B60AF7733253AD0D67B12382A102CB4FF'
    am_michael='9A443B79A4B22489A5B0AB7C651A0BCD1A30BEF675C28333F06971ABBD47BD37'
    af_bella='8CB64E02FCC8DE0327A8E13817E49C76C945ECF0052CEAC97D3081480E8E48D6'
}
$voiceHashes = [ordered]@{}
foreach ($name in $Voices) {
    if ($name -cnotin $catalog.Keys -or $voiceHashes.Contains($name)) { throw "Unknown or repeated voice $name." }
    $voiceHashes[$name] = $catalog[$name]
}
if (!$voiceHashes.Count -or (!$NaturalOnly -and $Voices[0] -cne 'af_heart')) { throw 'Fixed-clock capture requires Heart as the first voice.' }
$revision = 'f3ff3571791e39611d31c381e3a41a3af07b4987'
$planRows = @(Import-Csv -LiteralPath $Plan)
if (!$planRows.Count) { throw 'The acquisition plan is empty.' }
$groups = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
$cases = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
$texts = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
foreach ($row in $planRows) {
    if ($row.Case -cnotmatch '^[a-z0-9-]+$' -or $row.Group -cnotmatch '^[a-z0-9-]+$' -or
        $row.Split -cnotin 'train','development','withheld' -or $row.Components -cnotin 'true','false' -or
        [string]::IsNullOrWhiteSpace($row.Text) -or !$cases.Add($row.Case) -or !$texts.Add($row.Text)) { throw 'Invalid or duplicate plan row.' }
    if (!$groups.TryAdd($row.Group, $row.Split) -and $groups[$row.Group] -cne $row.Split) { throw "Group $($row.Group) crosses partition boundaries." }
}

function Assert-SpeakerFile([string] $Path, [string] $Hash) {
    if ((Get-FileHash -LiteralPath $Path).Hash -cne $Hash) { throw "Pinned source mismatch $Path." }
}

function New-SpeakerInput($Row, $Front, [string] $Recipe) {
    $normalized = [regex]::Replace($Row.Text.Normalize([Text.NormalizationForm]::FormC).Trim(), '\s+', ' ')
    $result = $Front.Pronounce.Invoke($normalized)
    $phones = [string]$result.KokoroPhones
    if (!$result.Complete -or !$phones -or $phones.Length -gt $MaxPhones) { throw "Unsupported input or phone budget exceeded for $($Row.Case): $phones" }
    $tokens = [Collections.Generic.List[object]]::new()
    $tokens.Add([ordered]@{Index=0; Id=0; PhoneUtf16=$null})
    for ($i=0; $i -lt $phones.Length; $i++) {
        $symbol = [string]$phones[$i]
        if (!$Front.Vocab.Contains($symbol)) { throw "Unknown stock phone $symbol in $($Row.Case)." }
        $tokens.Add([ordered]@{Index=$i+1; Id=[int]$Front.Vocab[$symbol]; PhoneUtf16=$i})
    }
    $tokens.Add([ordered]@{Index=$tokens.Count; Id=0; PhoneUtf16=$null})
    [ordered]@{
        Schema='Kokoroku.SpeakerInput/1'; RecipeSHA256=$Recipe; Case=$Row.Case; Split=$Row.Split; Group=$Row.Group
        Components=($Row.Components -ceq 'true'); OriginalText=$Row.Text; NormalizedText=$normalized
        DriverProjectedText=$result.ProjectedText
        Phonemes=$phones; StyleRow=$phones.Length-1; Tokens=$tokens.ToArray()
        Lexical=@(foreach ($word in $result.Tokens) {
            [ordered]@{Identity=$word.Identity; Word=$word.Word; TextStart=$word.SourceStart; TextEnd=$word.SourceEnd
                Phones=$word.Pron; EmissionStart=$word.EmissionStart; EmissionEnd=$word.EmissionEnd}
        })
    }
}

function Test-SpeakerRelations($Record, $Anchor, $MatchedFixed, [string] $TokenHash) {
    $t = $Record.Tensors
    $request = $Record.Request
    if ($t['albert.token_ids'].SHA256 -cne $TokenHash) { throw 'Token coordinates disagree with the stock tokens.' }
    if (!$Anchor) { $Anchor = $Record }
    foreach ($name in 'context.albert','context.predictor_pre_style','context.text_encoder') {
        if ($t[$name].SHA256 -cne $Anchor.Tensors[$name].SHA256) { throw "Shared context drift $name." }
    }
    if ($request.Kind -ceq 'Natural') {
        if ($t['clock.duration'].SHA256 -cne $t['predictor.durations'].SHA256) { throw 'Natural observation uses another clock.' }
        return
    }
    if ($request.ClockParent -cne $Anchor.Id -or $t['clock.duration'].SHA256 -cne $request.ClockDurationSHA256 -or
        $t['text_encoder.aligned'].SHA256 -cne $Anchor.Tensors['text_encoder.aligned'].SHA256) { throw 'Fixed clock drift.' }
    if ($request.Kind -ceq 'AcousticOnly' -and $t['speech.prosody_style'].SHA256 -cne $Anchor.Tensors['speech.prosody_style'].SHA256) {
        throw 'Acoustic-only intervention changed prosodic style.'
    }
    $control = switch ($request.Kind) { 'AcousticOnly' { $Anchor } 'ProsodyOnly' {$MatchedFixed} }
    if ($control) {
        foreach ($name in 'predictor.initial_style_input','predictor.duration_features','predictor.module.F0_proj','predictor.module.N_proj','decoder.module.encode.norm1.input') {
            if ($t[$name].SHA256 -cne $control.Tensors[$name].SHA256) { throw "Intervention changed control stage $name." }
        }
    }
    if ($request.Kind -ceq 'ProsodyOnly' -and $t['speech.style'].SHA256 -cne $Anchor.Tensors['speech.style'].SHA256) {
        throw 'Prosody-only intervention changed acoustic style.'
    }
}

function Test-SpeakerRecord($Record, [string] $RootPath, $State) {
    foreach ($tensor in $Record.Tensors.Values) {
        if (!$tensor.Retained) {
            if ($tensor.Stage -cnotin 'generator.source.harmonic_draw','generator.source.extra_draw' -or $tensor.SHA256 -cnotmatch '^[0-9A-F]{64}$') {
                throw "Invalid digest-only stage $($tensor.Stage)."
            }
            continue
        }
        $key = "$($tensor.SHA256):$($tensor.Count):$($tensor.TypeCode)"
        if ($State.Read.Add($key)) { $null = Read-SpeakerTensor $RootPath $tensor }
    }
    $t = $Record.Tensors
    foreach ($name in $required) { if (!$t.ContainsKey($name)) { throw "Missing stage $name in $($Record.Id)." } }
    foreach ($moduleName in 'predictor.module.','decoder.module.','decoder.module.generator.') {
        $expected = switch ($moduleName) { 'predictor.module.' {12} 'decoder.module.' {10} default {48} }
        $sites = @($t.Keys | Where-Object { $_.StartsWith($moduleName,[StringComparison]::Ordinal) -and $_.EndsWith('.parameters',[StringComparison]::Ordinal) -and
            ($moduleName -cne 'decoder.module.' -or !$_.StartsWith('decoder.module.generator.',[StringComparison]::Ordinal)) })
        if ($sites.Count -ne $expected) { throw "Unexpected AdaIN inventory for $moduleName." }
        foreach ($site in $sites) { if ($t[$site].Count -ne 11*$t[$site].Extent) { throw "Invalid AdaIN shape $site." } }
    }
    $ticks = $t['decoder.generator_input'].Extent
    $durations = Read-SpeakerTensor $RootPath $t['clock.duration']
    $edges = Read-SpeakerTensor $RootPath $t['clock.token_tick_edges']
    $owner = Read-SpeakerTensor $RootPath $t['clock.tick_token']
    if ($ticks -ne $edges[-1] -or $edges[0] -ne 0 -or $edges.Length -ne 1+$durations.Length -or
        $owner.Length -ne $ticks -or $t['albert.token_ids'].Count -ne $durations.Length -or
        $t['decoder.generator_input'].Count -ne 512*$ticks -or $t['decoder.module.encode.norm1.input'].Count -ne 257*$ticks -or
        $t['generator.waveform'].Count -ne 300*$ticks -or $t['predictor.module.N_proj'].Count -ne $ticks -or
        $t['predictor.module.F0_proj'].SHA256 -cne $t['generator.source.f0'].SHA256 -or
        $t['speech.style'].Count -ne 128 -or $t['speech.prosody_style'].Count -ne 128) { throw "Invalid execution clock $($Record.Id)." }
    for ($i=0; $i -lt $durations.Length; $i++) {
        if ($durations[$i] -lt 1 -or $edges[$i+1]-$edges[$i] -ne 2*$durations[$i]) { throw 'Invalid clock edges.' }
        for ($j=$edges[$i]; $j -lt $edges[$i+1]; $j++) { if ($owner[$j] -ne $i) { throw 'Invalid alignment owner.' } }
    }
}

$required = @('albert.token_ids','context.albert','context.predictor_pre_style','context.text_encoder','predictor.initial_style_input',
    'predictor.text_encoder.0.post_norm','predictor.text_encoder.1.post_norm','predictor.text_encoder.2.post_norm',
    'predictor.module.text_encoder.lstms.0','predictor.module.text_encoder.lstms.2','predictor.module.text_encoder.lstms.4',
    'predictor.module.text_encoder.lstms.1.fc','predictor.module.text_encoder.lstms.3.fc','predictor.module.text_encoder.lstms.5.fc',
    'predictor.duration_features','predictor.durations','predictor.aligned','predictor.shared_channels','predictor.module.F0_proj','predictor.module.N_proj',
    'clock.duration','clock.token_tick_edges','clock.tick_token','text_encoder.aligned','speech.style','speech.prosody_style',
    'decoder.module.F0_conv','decoder.module.N_conv','decoder.module.encode.norm1.input','decoder.module.encode.residual_sum','decoder.generator_input',
    'generator.source.f0','generator.source.uniform_draw','generator.source.harmonic_draw','generator.source.extra_draw','generator.waveform')
$retainedStages = [Collections.Generic.HashSet[string]]::new([string[]]$required, [StringComparer]::Ordinal)
foreach ($name in 'predictor.module.duration_proj.linear_layer','predictor.module.lstm','generator.source.excitation') { $null = $retainedStages.Add($name) }
$state = @{
    Stored=0L; Cap=[long]$MaxStoreMiB*1MB; Tensors=$null
    Verified=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    Read=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
}
$writerLease = $null
$syllabus = $null
try {
    if ($Mode -ceq 'Acquire') {
        if (!$InputRepository -or !$HeartPackage -or !$Renderer) { throw 'Acquire requires InputRepository, HeartPackage and Renderer.' }
        foreach ($dir in 'inputs','records','metadata','stock-activation-buffers') { $null = [IO.Directory]::CreateDirectory((Join-Path $rootPath $dir)) }
        $writerLease = [IO.File]::Open((Join-Path $rootPath 'writer.lock'), [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
        foreach ($dir in 'inputs','records','metadata','stock-activation-buffers') {
            foreach ($temp in [IO.Directory]::EnumerateFiles((Join-Path $rootPath $dir),'*.partial')) { [IO.File]::Delete($temp) }
        }
        $state.Stored = [long]((Get-ChildItem -LiteralPath (Join-Path $rootPath 'stock-activation-buffers') -Filter '*.gz' -File | Measure-Object Length -Sum).Sum)
        $inputRoot = (Resolve-Path -LiteralPath $InputRepository).Path
        $rendererPath = (Resolve-Path -LiteralPath $Renderer).Path
        $heartPath = (Resolve-Path -LiteralPath $HeartPackage).Path
        $modelRoot = Join-Path $inputRoot "build/inputs/kokoro/$revision"
        $stockPath = Join-Path $repo 'tools/Invoke-KokoroPrecomputedDecoder.ps1'
        $pins = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
        foreach ($voice in $voiceHashes.Keys) {
            Assert-SpeakerFile "$modelRoot/voices/$voice.pt" $voiceHashes[$voice]
            $pins.Add($voice,$voiceHashes[$voice])
        }
        $checkpointHash = '496DBA118D1A58F5F3DB2EFC88DBDC216E0483FC89FE6E47EE1F2C53F18AD1E4'
        $heartHash = '86469EE83815131A83C4C5BD0C98F3784538A4F7484086B6440344FFC28D2097'
        $rendererHash = 'BBEC406C4BF75ABA9CDFDE90FA7DF64037C5A3AF9192C2F79ED92DF8FF2688AD'
        Assert-SpeakerFile "$modelRoot/kokoro-v1_0.pth" $checkpointHash
        Assert-SpeakerFile $heartPath $heartHash
        Assert-SpeakerFile $rendererPath $rendererHash
        $sources = [ordered]@{}
        foreach ($path in 'PowerML.ps1','tools/Invoke-KokoroPrecomputedDecoder.ps1','tools/Kokoro.TextEncoder.psm1',
            'src/frontend/Kokoro.TextEncoder.ps1','src/runspace/Torch.Checkpoint.psm1','student/SpeakerObservation.psm1','student/Invoke-SpeakerObservation.ps1') {
            $sources[$path] = (Get-FileHash -LiteralPath (Join-Path $repo $path)).Hash
        }
        $recipe = [ordered]@{
            Schema='Kokoroku.SpeakerRecipe/1'; ModelRevision=$revision; CheckpointSHA256=$checkpointHash
            HeartPackageSHA256=$heartHash; RendererSHA256=$rendererHash; VoiceSHA256=$voiceHashes; Sources=$sources
            ConfigSHA256=(Get-FileHash -LiteralPath "$modelRoot/config.json").Hash
            PowerShell=$PSVersionTable.PSVersion.ToString(); CLR=[Environment]::Version.ToString()
            Architecture=[Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture.ToString()
            Seed=17; Speed=1; Threads=$Threads; Dense='Vector'; Convolution='Direct'
        }
        $recipeRef = Join-Path $rootPath 'recipe.ref'
        $recipeHash = Get-SpeakerDigest (ConvertTo-SpeakerBytes $recipe)
        if ([IO.File]::Exists($recipeRef)) {
            if ((Read-SpeakerMetadata $rootPath $recipeRef).SHA256 -cne $recipeHash) { throw 'Acquisition recipe differs from the sealed corpus.' }
        } else { $null = Publish-SpeakerMetadata $rootPath $recipeRef $recipe }
        . (Join-Path $repo 'PowerML.ps1')
        $front = Open-StudentPronunciation ([Reflection.Assembly]::LoadFile($heartPath))
    } else {
        $recipeInfo = Read-SpeakerMetadata $rootPath (Join-Path $rootPath 'recipe.ref')
        if ($recipeInfo.Value.Schema -cne 'Kokoroku.SpeakerRecipe/1') { throw 'Invalid recipe schema.' }
        $recipeHash = $recipeInfo.SHA256
    }

    # Check the sealed groups before appending a plan, including inputs from earlier plans.
    $known = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    foreach ($ref in Get-ChildItem -LiteralPath (Join-Path $rootPath 'inputs') -Filter '*.ref' -File) {
        $prior = (Read-SpeakerMetadata $rootPath $ref.FullName).Value
        if ($prior.Schema -cne 'Kokoroku.SpeakerInput/1' -or $prior.RecipeSHA256 -cne $recipeHash) { throw 'Input belongs to another recipe.' }
        if ($groups.ContainsKey($prior.Group) -and $groups[$prior.Group] -cne $prior.Split) { throw 'Existing source group crosses partitions.' }
        $known.Add($prior.Case,$ref.Name)
    }
    $made=0; $reused=0; $started=[Diagnostics.Stopwatch]::StartNew()
    foreach ($row in $planRows) {
        $textHash = Get-SpeakerDigest ([Text.Encoding]::UTF8.GetBytes($row.Text))
        $inputRef = Join-Path $rootPath "inputs/$textHash.ref"
        if ($known.ContainsKey($row.Case) -and $known[$row.Case] -cne "$textHash.ref") { throw "Case $($row.Case) is already bound to another text." }
        if (![IO.File]::Exists($inputRef)) {
            if ($Mode -ceq 'Verify') { throw "Missing input $($row.Case)." }
            $null = Publish-SpeakerMetadata $rootPath $inputRef (New-SpeakerInput $row $front $recipeHash)
        }
        $inputInfo = Read-SpeakerMetadata $rootPath $inputRef
        $linguistic = $inputInfo.Value
        if ($linguistic.OriginalText -cne $row.Text -or $linguistic.Case -cne $row.Case -or $linguistic.Split -cne $row.Split -or
            $linguistic.Group -cne $row.Group -or $linguistic.Components -ne ($row.Components -ceq 'true')) { throw "Plan contradicts sealed input $($row.Case)." }
        $arms = [Collections.Generic.List[object]]::new()
        foreach ($voice in $voiceHashes.Keys) { $arms.Add(@{Kind='Natural'; Prosody=$voice; Acoustic=$voice}) }
        foreach ($voice in $voiceHashes.Keys.Where({!$NaturalOnly -and $_ -cne 'af_heart'})) {
            $arms.Add(@{Kind='FixedClock'; Prosody=$voice; Acoustic=$voice})
            if ($linguistic.Components) {
                $arms.Add(@{Kind='AcousticOnly'; Prosody='af_heart'; Acoustic=$voice})
                $arms.Add(@{Kind='ProsodyOnly'; Prosody=$voice; Acoustic='af_heart'})
            }
        }
        [int[]] $ids = $linguistic.Tokens | ForEach-Object Id
        $tokenBytes = [byte[]]::new(4*$ids.Length)
        [Buffer]::BlockCopy($ids,0,$tokenBytes,0,$tokenBytes.Length)
        $tokenHash = Get-SpeakerDigest $tokenBytes
        $anchor = $matchedFixed = $null
        foreach ($arm in $arms) {
            $fixed = $arm.Kind -cne 'Natural'
            $request = [ordered]@{
                RecipeSHA256=$recipeHash; InputSHA256=$inputInfo.SHA256; Kind=$arm.Kind
                ProsodyVoice=$arm.Prosody; AcousticVoice=$arm.Acoustic
                ProsodyPackSHA256=$voiceHashes[$arm.Prosody]; AcousticPackSHA256=$voiceHashes[$arm.Acoustic]
                StyleRow=$linguistic.StyleRow; ClockParent=if ($fixed) {$anchor.Id} else {$null}
                ClockDurationSHA256=if ($fixed) {$anchor.Tensors['clock.duration'].SHA256} else {$null}
            }
            $id = Get-SpeakerDigest (ConvertTo-SpeakerBytes $request)
            $recordRef = Join-Path $rootPath "records/$id.ref"
            if ([IO.File]::Exists($recordRef)) {
                $record = Open-SpeakerObservation $rootPath $id
                $reused++
            } else {
                if ($Mode -ceq 'Verify') { throw "Missing observation $($row.Case)/$($arm.Kind)/$($arm.Acoustic)/$($arm.Prosody)." }
                if ($Limit -and $made -ge $Limit) { "STOP created=$made reused=$reused elapsedSeconds=$($started.Elapsed.TotalSeconds)"; return }
                if ($ControlPath -and [IO.File]::Exists($ControlPath)) {
                    "STOP requested created=$made reused=$reused elapsedSeconds=$($started.Elapsed.TotalSeconds)"
                    return
                }
                if (!$syllabus) {
                    $stockOutput = Join-Path $repo ('build/speaker-observation-'+[guid]::NewGuid())
                    $syllabus = New-Module -ArgumentList $stockPath,$inputRoot,$stockOutput,$rendererPath,$pins,$Threads -ScriptBlock {
                        param($stock,$inputs,$outputDir,$assemblyPath,$voicePinsForCapture,$captureThreads)
                        . $stock -Mode Library -InputRepository $inputs -OutputDirectory $outputDir -CompiledAssembly $assemblyPath -VoicePins $voicePinsForCapture -Threads $captureThreads -Seed 17
                        $script:originalVoiceRow = ${function:Read-OfflineVoiceRow}
                        $script:captureAcousticVoice = $null
                        function Read-OfflineVoiceRow([string] $Voice, [int] $PhonemeCount) {
                            $baseRow = & $script:originalVoiceRow $Voice $PhonemeCount
                            if ($script:captureAcousticVoice -and $script:captureAcousticVoice -cne $Voice) {
                                $baseRow.Acoustic = (& $script:originalVoiceRow $script:captureAcousticVoice $PhonemeCount).Acoustic
                            }
                            return $baseRow
                        }
                    }
                }
                $state.Tensors = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
                $state.Raw = 0L
                $before = $state.Stored
                $sink = [Action[string,string,int,Array]] {
                    param($name,$axes,$extent,$values)
                    if ($retainedStages.Contains($name) -or $name.EndsWith('.parameters',[StringComparison]::Ordinal)) {
                        Add-SpeakerTensor $rootPath $state $name $axes $extent $values ($name -cnotin 'generator.source.harmonic_draw','generator.source.extra_draw')
                    }
                }
                $suppliedDuration = $null
                if ($fixed) { $suppliedDuration = Read-SpeakerTensor $rootPath $anchor.Tensors['clock.duration'] }
                [Console]::WriteLine("BEGIN $($row.Case) $($arm.Kind) $($arm.Prosody) $($arm.Acoustic) $id")
                $timer = [Diagnostics.Stopwatch]::StartNew()
                $speech = & $syllabus {
                    param($phones,$prosodyVoice,$acousticVoice,$duration,[Action[string,string,int,Array]]$captureSink)
                    $script:captureAcousticVoice = $acousticVoice
                    try {
                        $argsForSpeech = @{Phonemes=$phones; Voice=$prosodyVoice; RecomputeText=$true; TensorObservationSink=$captureSink}
                        if ($null -ne $duration) { $argsForSpeech.SuppliedDurations = $duration }
                        $result = Invoke-OfflineSpeech @argsForSpeech
                        $count = $result.TokenIds.Length
                        $captureSink.Invoke('context.albert','token,channel',$count,$result.Bert)
                        $captureSink.Invoke('context.predictor_pre_style','token,channel',$count,$result.BertEncoder)
                        $captureSink.Invoke('context.text_encoder','channel,token',$count,$result.TextEncoding)
                        $captureSink.Invoke('predictor.initial_style_input','token,channel',$count,
                            $upstreamMath::AppendStyle($result.BertEncoder,$count,512,$result.ProsodyStyle))
                        return $result
                    } finally { $script:captureAcousticVoice = $null }
                } $linguistic.Phonemes $arm.Prosody $arm.Acoustic $suppliedDuration $sink
                if (![Linq.Enumerable]::SequenceEqual[int]($ids,$speech.TokenIds)) { throw 'Stock tokens disagree with coordinates.' }
                $edges = [int[]]::new($ids.Length+1)
                $owners = [int[]]::new($speech.F0.Length)
                for ($i=0; $i -lt $ids.Length; $i++) {
                    $edges[$i+1] = $edges[$i]+2*$speech.Durations[$i]
                    [Array]::Fill[int]($owners,$i,$edges[$i],$edges[$i+1]-$edges[$i])
                }
                $sink.Invoke('clock.duration','token',$ids.Length,$speech.Durations)
                $sink.Invoke('clock.token_tick_edges','tokenBoundary',$edges.Length,$edges)
                $sink.Invoke('clock.tick_token','frame@80',$owners.Length,$owners)
                $tensors = @($state.Tensors.Keys | Sort-Object -CaseSensitive | ForEach-Object {$state.Tensors[$_]})
                $candidate = [pscustomobject]@{Id=$id; Request=$request; Tensors=$state.Tensors}
                Test-SpeakerRecord $candidate $rootPath $state
                Test-SpeakerRelations $candidate $anchor $matchedFixed $tokenHash
                $null = Publish-SpeakerMetadata $rootPath $recordRef ([ordered]@{Schema='Kokoroku.SpeakerObservation/1'; Request=$request; Tensors=$tensors})
                $made++
                "COMMIT case=$($row.Case) kind=$($arm.Kind) prosody=$($arm.Prosody) acoustic=$($arm.Acoustic) id=$id ticks=$($speech.F0.Length) stages=$($tensors.Count) retainedBytes=$($state.Raw) newGzipBytes=$($state.Stored-$before) seconds=$($timer.Elapsed.TotalSeconds)"
                $record = Open-SpeakerObservation $rootPath $id
            }
            Test-SpeakerRecord $record $rootPath $state
            Test-SpeakerRelations $record $anchor $matchedFixed $tokenHash
            if (!$anchor) { $anchor=$record }
            if ($arm.Kind -ceq 'FixedClock') { $matchedFixed=$record }
        }
    }
    "DONE created=$made reused=$reused verifiedBuffers=$($state.Read.Count) elapsedSeconds=$($started.Elapsed.TotalSeconds)"
} finally {
    if ($syllabus) { Remove-Module $syllabus }
    if ($writerLease) { $writerLease.Dispose() }
}
