#requires -Version 7.4
# Stock generator tail at 16 bits: leaky_relu(0.01) -> conv_post -> exp / sin -> iSTFT -> PCM.
# Kokoro dfb907a02bba8152ca444717ca5d78747ccb4bec istftnet.py Generator.forward and TorchSTFT.inverse; the integer
# contract and every constant: tools/New-KokoroGeneratorTail16Fixture.ps1.
# Streamed per batch of output tiles; VTCM holds one batch with its halo, whatever the range:
#   new spectrum tiles: DMA of their input with two tiles of halo, Kokoro.LeakyRelu16.ps1 (input -> conv_post
#               input window), HMX conv_post (three groups, 128 -> 64), combine -> 16-bit logits (64 channels,
#               magnitude bins in block 0, phase bins in block 1), Kokoro.TailSpectrum16.ps1 (logits -> Re/Im
#               planes) into the spectrum window, which holds the batch and one tile each side.
#   then:       HMX iSTFT conv (64 -> 64, taps at frame shifts -1..2), combine -> PCM int16 (biased) in lanes
#               0..4 of each frame, scalar copy to DDR as sample 5m + r; the first and last five samples take
#               their envelope gains. The spectrum window's last two tiles move to its front for the next batch.
# Method 2, five buffers: config (tiles), input (128-channel biased u16 croutons), weights (conv_post Wh, Wl,
# iSTFT Wh, Wl), parameters (16384 B), output: [0] start ticks, [8] end ticks, [36] wrapper stage, [44] 1 when
# done, PCM int16 at 256 (5 * 32 * tiles samples written; the first 5 (frames - 1) are the audio).

function Get-KokoroGeneratorTail16Layout {
    # VTCM for one batch of BatchTiles output tiles and its halo, independent of the range.
    param([ValidateRange(2,1048576)][int]$Frames=7801,[ValidateRange(1,64)][int]$BatchTiles=16)
    $tiles=[int][math]::Ceiling($Frames/32)
    $al={param([long]$v) [long]([math]::Ceiling($v/65536)*65536)}
    $regions=[ordered]@{}; $at=0L
    # HMX activation sources first, none crossing a 4 MiB VTCM page. -RoundedKernels: three sets of planes before them, in
    # the first 1 MiB, so one is convolved into while the hands read another; no HMX source crosses a 1 MiB page.
    foreach($r in @($(if($RoundedKernels){ foreach($name in 'Planes','PlanesNext','PlanesPcm'){ ,@($name,(6L*$BatchTiles*4096)) }; ,@('Tables',16384) })+@(@('Window',(($BatchTiles+2)*8192)),@('WindowLow',(($BatchTiles+2)*8192)),@('Spectrum',(($BatchTiles+2)*4096)),@('SpectrumLow',(($BatchTiles+2)*4096)),
        $(if(-not $RoundedKernels){ ,@('Planes',(6L*$BatchTiles*4096)) }),@('Weights',172032),$(if(-not $RoundedKernels){ ,@('Tables',16384) }),@('Logits',($BatchTiles*4096)),@('Pcm',($BatchTiles*4096)),@('Input',(($BatchTiles+2)*8192)))+$(if($RoundedKernels){ ,@('InputNext',(($BatchTiles+2)*8192)); ,@('Samples',($BatchTiles*320)) }) | Where-Object { $_ })){
        $regions[$r[0]]=[ordered]@{Offset=$at;Bytes=[long]$r[1]}; $at+=& $al $r[1]
    }
    if($RoundedKernels -and $regions.PlanesPcm.Offset+$regions.PlanesPcm.Bytes -gt 1048576){ throw 'The tail planes must lie in the first 1 MiB of VTCM.' }
    if($RoundedKernels){ foreach($name in 'Window','WindowLow','Spectrum','SpectrumLow','Weights'){ $w=$regions[$name]; if([math]::Floor($w.Offset/1048576) -ne [math]::Floor(($w.Offset+$w.Bytes-1)/1048576)){ throw "$name crosses a 1 MiB page of VTCM." } } }
    $page=4194304
    foreach($name in 'Window','WindowLow','Spectrum','SpectrumLow'){ $w=$regions[$name]; if([math]::Floor($w.Offset/$page) -ne [math]::Floor(($w.Offset+$w.Bytes-1)/$page)){throw "$name crosses a 4 MiB VTCM boundary"} }
    $pcmBytes=[long]([math]::Ceiling(2*5*32*$tiles/256)*256)
    [pscustomobject]@{Frames=$Frames;Tiles=$tiles;InputBytes=($tiles*8192);BatchTiles=$BatchTiles;Regions=$regions;VtcmBytes=$at
        Samples=(5*($Frames-1));PcmOffset=256;OutputBytes=(256+$pcmBytes);PlaneStride=([long]$BatchTiles*4096)}
}

# The tail job portion, appended to a caller's step list: DMA of the input tensor, weights and parameters into
# VTCM (r18) from the given base registers and offsets, the three phases, PCM int16 to PcmBase + PcmOffset.
# Uses r0..r15 only; the caller provides r18 (VTCM) and r24 (DMA descriptor slots) and keeps r16..r27.
function Add-KokoroGeneratorTail16JobSteps {
    param([Parameter(Mandatory)][AllowEmptyCollection()][Collections.Generic.List[hashtable]]$Steps,[Parameter(Mandatory)][AllowEmptyCollection()][Collections.Generic.List[object]]$Calls,
        [ValidateRange(2,1048576)][int]$Frames=7801,[ValidateRange(1,64)][int]$BatchTiles=16,
        [int]$InputBase=20,[long]$InputOffset=0,[int]$WeightsBase=21,[long]$WeightsOffset=0,[int]$TablesBase=22,[long]$TablesOffset=0,
        [int]$PcmBase=23,[long]$PcmOffset=256,
        # The output tiles FirstTile to EndTile - 1 only (default all), from the input tensor at its full-length offsets:
        # conv_post and the spectrum run one tile past each side of the range, inside the tensor, so every output tile
        # sees exactly what the whole run gives it; the PCM goes to its samples' place.
        [int]$FirstTile=0,[int]$EndTile=-1,
        # Given the step index where a PCM batch's DMA begins and its destination offset, marks that address (a PCM ring).
        [scriptblock]$PcmTagger=$null,
        # Prefix of this call's labels (one per call when a job runs several ranges).
        [string]$LabelPrefix='t16',
        # Diagnosis: DMA the 16-bit logits (64-channel croutons) to DumpBase + DumpOffset after conv_post, then the
        # spectrum high and low planes ((tiles + 2) * 4096 bytes each, halo tiles included) after them.
        [int]$DumpBase=-1,[long]$DumpOffset=0,
        [scriptblock]$BeforePcmBatch, [scriptblock]$EmitParallel)
    $layout=Get-KokoroGeneratorTail16Layout -Frames $Frames -BatchTiles $BatchTiles
    $tiles=$layout.Tiles; $batch=$BatchTiles; $reg=$layout.Regions
    if($EndTile -lt 0){ $EndTile=$tiles }
    if($FirstTile -lt 0 -or $EndTile -gt $tiles -or $FirstTile -ge $EndTile){throw 'Tail tile range out of bounds.'}
    $s=$Steps; $calls=$Calls
    $imm={param([int]$r,[long]$v) $u=[long]([uint32]($v -band 0xffffffffL));$s.Add(@{Op='lo';x=$r;i=($u -band 65535)});$s.Add(@{Op='hi';x=$r;i=($u -shr 16)})}
    $ptr={param([int]$r,[int]$baseReg,[long]$offset) $offsetReg=if($r -eq $baseReg){15}else{$r}; & $imm $offsetReg $offset;$s.Add(@{Op='add';d=$r;s=$baseReg;t=$offsetReg}) }
    $call={param([string]$label) $pc=@{Op='add-pc';d=14;i=0};$lo=@{Op='lo';x=15;i=0};$hi=@{Op='hi';x=15;i=0};$s.Add($pc);$s.Add($lo);$s.Add($hi);$s.Add(@{Op='add';d=14;s=14;t=15});$s.Add(@{Op='callr';s=14});$calls.Add(@{pc=$pc;low=$lo;high=$hi;label=$label})}
    $script:__t16=0
    $label={ $script:__t16++; "${LabelPrefix}_$($script:__t16)" }
    $dma={param([int]$destBase,[long]$destOff,[int]$srcBase,[long]$srcOff,[long]$length)
        if($length -lt 2 -or $length -ge 2*16777215){throw 'DMA length out of range'}
        & $ptr 1 $srcBase $srcOff; & $ptr 2 $destBase $destOff; & $imm 3 $length; $s.Add(@{Op='addi';d=0;s=24;i=0})
        foreach($step in @(New-PowerMLDmaCopySteps -NoReturn)){$s.Add($step)}
    }
    # VTCM vectors <- one 32-bit pattern.
    $fill={param([long]$off,[int]$vectors,[long]$pattern)
        & $ptr 4 18 $off; & $imm 6 $pattern; $s.Add(@{Op='vsplat';d=0;s=6}); & $imm 5 $vectors; $s.Add(@{Op='imm';d=7;i=0})
        $n=& $label; $s.Add(@{Op='label';Name=$n});$s.Add(@{Op='vstore';s=4;t=0;Offset=0});$s.Add(@{Op='addi';d=4;s=4;i=128});$s.Add(@{Op='addi';d=5;s=5;i=-1});$s.Add(@{Op='gtu';d=0;s=5;t=7});$s.Add(@{Op='jump-p';u=0;Label=$n})
    }
    # Rows >= Frames of a 64-channel tile: every halfword <- value.
    $padRows={param([long]$tileOff,[long]$value)
        if($Frames%32 -eq 0){return}
        for($t=$Frames%32;$t -lt 32;$t++){
            for($block=0;$block -lt 2;$block++){
                $lane=$tileOff+$block*2048+[int][math]::Floor($t/2)*128
                & $ptr 4 18 $lane; & $imm 6 $(if($t%2){0x0000ffffL}else{0xffff0000L}); & $imm 8 $(if($t%2){$value -shl 16}else{$value})
                $s.Add(@{Op='imm';d=5;i=32});$s.Add(@{Op='imm';d=7;i=0});$n=& $label
                $s.Add(@{Op='label';Name=$n});$s.Add(@{Op='load';d=0;s=4;Offset=0});$s.Add(@{Op='and';d=0;s=0;t=6});$s.Add(@{Op='or';d=0;s=0;t=8});$s.Add(@{Op='store';s=4;t=0;Offset=0});$s.Add(@{Op='addi';d=4;s=4;i=4});$s.Add(@{Op='addi';d=5;s=5;i=-1});$s.Add(@{Op='gtu';d=0;s=5;t=7});$s.Add(@{Op='jump-p';u=0;Label=$n})
            }
        }
    }
    # One edge sample: halfword at VTCM offset (high half when $High) times gain g (Q14), stored as PCM sample t.
    $edgeSample={param([long]$vtcmOff,[bool]$High,[int]$gainIndex,[long]$sampleIndex)
        & $ptr 4 18 $vtcmOff; $s.Add(@{Op='load';d=8;s=4;Offset=0}); & $imm 9 0x80008000L; $s.Add(@{Op='xor';d=8;s=8;t=9})
        if(-not $High){ $s.Add(@{Op='asl-i';d=8;s=8;i=16}) }
        $s.Add(@{Op='asr-i';d=8;s=8;i=16})
        & $ptr 9 18 ($reg.Tables.Offset+14336+4*$gainIndex); $s.Add(@{Op='load';d=9;s=9;Offset=0})
        $s.Add(@{Op='mpy-d';d=10;s=8;t=9}); $s.Add(@{Op='imm';d=14;i=8192}); $s.Add(@{Op='imm';d=15;i=0})
        $s.Add(@{Op='add-d';d=10;s=10;t=14}); $s.Add(@{Op='asr-d-i';d=10;s=10;i=14})
        & $imm 12 -32768; & $imm 13 32767; $s.Add(@{Op='max';d=10;s=10;t=12}); $s.Add(@{Op='min';d=10;s=10;t=13})
        $edgeStep=$s.Count; & $ptr 5 $PcmBase ($PcmOffset+2*$sampleIndex); $s.Add(@{Op='store-h';s=5;t=10;Offset=0})
        if($PcmTagger){ & $PcmTagger $edgeStep ($PcmOffset+2*$sampleIndex) }
        # Into a PCM ring the host reads during the run: clean the line out of the DSP's cache (batches arrive by DMA).
        if($PcmTagger){ $s.Add(@{Op='dccleana';s=5}) }
    }
    if($DumpBase -ge 0 -and ($FirstTile -ne 0 -or $EndTile -ne $tiles)){throw 'The logits dump covers the whole tail.'}
    & $dma 18 $reg.Weights.Offset $WeightsBase $WeightsOffset 172032
    & $dma 18 $reg.Tables.Offset $TablesBase $TablesOffset 16384
    # VTCM vectors dest <- src in address order (safe for a destination below an overlapping source).
    $copyVectors={param([long]$destOff,[long]$srcOff,[int]$vectors)
        & $ptr 4 18 $srcOff; & $ptr 5 18 $destOff; & $imm 6 $vectors; $s.Add(@{Op='imm';d=7;i=0})
        $n=& $label; $s.Add(@{Op='label';Name=$n}); $s.Add(@{Op='vload';d=0;s=4;Offset=0}); $s.Add(@{Op='vstore';s=5;t=0;Offset=0})
        $s.Add(@{Op='addi';d=4;s=4;i=128}); $s.Add(@{Op='addi';d=5;s=5;i=128}); $s.Add(@{Op='addi';d=6;s=6;i=-1}); $s.Add(@{Op='gtu';d=0;s=6;t=7}); $s.Add(@{Op='jump-p';u=0;Label=$n}) }
    # Spectrum window: spectrum tile t at position t - base, base one tile before the batch's first output tile;
    # tiles -1 and Tiles are the zero halo. The dump places tile t at position t + 1 of each plane.
    $spectrumAt={param([int]$plane,[int]$tile,[int]$base) $(if($plane){$reg.SpectrumLow.Offset}else{$reg.Spectrum.Offset})+($tile-$base)*4096L}
    $spectrumDump={param([int]$tile,[int]$base,[int]$count) if($DumpBase -lt 0){ return }; $s.Add(@{Op='syncht'})
        for($plane=0;$plane -lt 2;$plane++){ & $dma $DumpBase ($DumpOffset+$tiles*4096L+$plane*($tiles+2)*4096L+($tile+1)*4096L) 18 (& $spectrumAt $plane $tile $base) ($count*4096L) } }
    # One chunk of the input to conv_post's planes: its input, the leaky ReLU into the window, the convolution. $Meanwhile
    # starts the other hands' work between the last two; they are joined after the convolution.
    $toPlanes={param([int]$chunkAt,[int]$chunk,[long]$planesAt,[scriptblock]$Meanwhile)
        $first=[math]::Max(0,$chunkAt-1);$last=[math]::Min($tiles,$chunkAt+$chunk+1)
        $inputAt=$reg.Input.Offset
        if($queueInput){
            if($chunks[$script:tailChunk][0] -ne $chunkAt -or $chunks[$script:tailChunk][1] -ne $chunk){ throw 'The tail queued another chunk.' }
            if($script:tailReady -lt $script:tailChunk){ & $loadChunk $script:tailChunk }; & $dmaWait
            if($script:tailChunk%2){ $inputAt=$reg.InputNext.Offset }; $script:tailChunk++
            if($script:tailChunk -lt $chunks.Count){ & $loadChunk $script:tailChunk; $script:tailReady=$script:tailChunk }
        } else { & $dma 18 $reg.Input.Offset $InputBase ($InputOffset+$first*8192L) (($last-$first)*8192L) }
        if($chunkAt -eq 0){ & $fill $reg.Window.Offset 64 0x80008000L; & $fill $reg.WindowLow.Offset 64 0 }
        if($chunkAt+$chunk -eq $tiles){ & $fill ($reg.Window.Offset+($chunk+1)*8192) 64 0x80008000L; & $fill ($reg.WindowLow.Offset+($chunk+1)*8192) 64 0 }
        if($EmitParallel){
            & $EmitParallel 'body_leaky' @($inputAt,($reg.Window.Offset+($first-$chunkAt+1)*8192),($reg.WindowLow.Offset+($first-$chunkAt+1)*8192)) @(128,128,128) (64*($last-$first))
        } else {
            & $ptr 0 18 $reg.Input.Offset; & $ptr 1 18 ($reg.Window.Offset+($first-$chunkAt+1)*8192); & $ptr 2 18 ($reg.WindowLow.Offset+($first-$chunkAt+1)*8192); & $imm 3 (64*($last-$first))
            & $call 'body_leaky'
        }
        $s.Add(@{Op='syncht'})
        if($Meanwhile){ & $Meanwhile }
        & $ptr 0 18 ($reg.Window.Offset+8192); & $ptr 1 18 ($reg.WindowLow.Offset+8192); & $ptr 2 18 $reg.Weights.Offset; & $ptr 3 18 $reg.Tables.Offset; & $imm 4 $chunk; & $ptr 5 18 $planesAt
        & $call 'body_conv_post'
        $s.Add(@{Op='syncht'}); if($Meanwhile){ & $join }
    }
    $lastFrame=$Frames-2; $lastTile=[int][math]::Floor($lastFrame/32)
    # Spectrum tiles [haveFrom, haveTo) are in the window at windowBase.
    $haveTo=[math]::Max(0,$FirstTile-1); $haveFrom=$haveTo; $windowBase=$FirstTile-1
    # -RoundedKernels inside a job with a DMA queue: two input buffers. The next chunk's input is queued as this chunk's
    # leaky ReLU starts, and waited for before the batch's PCM leaves. A chunk's input is a function of its place alone.
    $queueInput=$RoundedKernels -and $EmitParallel -and $dmaQueued -and $DumpBase -lt 0
    $chunks=[Collections.Generic.List[int[]]]::new(); $script:tailChunk=0; $script:tailReady=-1; $ahead=-1
    if($queueInput){
        for($a=$FirstTile;$a -lt $EndTile;$a+=$batch){ $to=[math]::Min($tiles,[math]::Min($a+$batch,$EndTile)+1); $from=if($chunks.Count){$chunks[-1][0]+$chunks[-1][1]}else{$haveTo}
            for($q=$from;$q -lt $to;$q+=$batch){ $chunks.Add([int[]]@($q,[math]::Min($batch,$to-$q))) } }
    }
    $loadChunk={param([int]$index) $q,$n=$chunks[$index]; $f=[math]::Max(0,$q-1); $l=[math]::Min($tiles,$q+$n+1)
        & $dmaQueued 18 $(if($index%2){$reg.InputNext.Offset}else{$reg.Input.Offset}) $InputBase ($InputOffset+$f*8192L) (($l-$f)*8192L) }
    for($startTile=$FirstTile;$startTile -lt $EndTile;$startTile+=$batch){
        $count=[math]::Min($batch,$EndTile-$startTile); $base=$startTile-1
        if($BeforePcmBatch){ & $BeforePcmBatch $startTile ($startTile+$count) }
        # The spectrum the previous batch left from this base on moves to the window's front.
        $keep=[math]::Max($haveFrom,$base)
        if($haveTo -gt $keep -and $base -ne $windowBase){ for($plane=0;$plane -lt 2;$plane++){ & $copyVectors (& $spectrumAt $plane $keep $base) (& $spectrumAt $plane $keep $windowBase) (32*($haveTo-$keep)) } }
        $haveFrom=$keep; $windowBase=$base
        if($base -lt 0){ & $fill (& $spectrumAt 0 -1 $base) 32 0x80008000L; & $fill (& $spectrumAt 1 -1 $base) 32 0; & $spectrumDump -1 $base 1 }
        # New spectrum tiles up to one past the batch: conv_post per chunk from its input and two tiles of halo.
        $need=[math]::Min($tiles,$startTile+$count+1)
        for($chunkAt=$haveTo;$chunkAt -lt $need;$chunkAt+=$batch){
            $chunk=[math]::Min($batch,$need-$chunkAt)
            if($queueInput){
                # HMX convolves the next chunk while the other hands take this one from its planes to the spectrum window.
                $at=0; while($chunks[$at][0] -ne $chunkAt){ $at++ }
                $planes=@($reg.Planes.Offset,$reg.PlanesNext.Offset)
                if($ahead -ne $chunkAt){ & $toPlanes $chunkAt $chunk $planes[$at%2] }
                $toSpectrum=@(($planes[$at%2]),$reg.Logits.Offset,(& $spectrumAt 0 $chunkAt $base),($reg.Tables.Offset+8192)); $toStrides=@(4096,4096,4096,0); $toCount=$chunk  # $chunk is the next one inside the block below
                if($at+1 -lt $chunks.Count){
                    $ahead=$chunks[$at+1][0]
                    & $toPlanes $ahead $chunks[$at+1][1] $planes[($at+1)%2] { & $parallelStart 'body_planes_spectrum' $toSpectrum $toCount $toStrides }
                } else { & $EmitParallel 'body_planes_spectrum' $toSpectrum $toStrides $chunk }
            } else {
            & $toPlanes $chunkAt $chunk $reg.Planes.Offset
            if($EmitParallel){
                & $EmitParallel 'body_combine' @($reg.Planes.Offset,$reg.Logits.Offset,0) @(4096,4096,0) $chunk
            } else {
                & $ptr 0 18 $reg.Planes.Offset; & $ptr 1 18 $reg.Logits.Offset; & $imm 3 $chunk
                & $call 'body_combine'
            }
            if($DumpBase -ge 0){ $s.Add(@{Op='syncht'}); & $dma $DumpBase ($DumpOffset+$chunkAt*4096L) 18 $reg.Logits.Offset ($chunk*4096L) }
            # Spectrum, with zero rows past the frames.
            if($EmitParallel){
                & $EmitParallel 'body_spectrum' @($reg.Logits.Offset,(& $spectrumAt 0 $chunkAt $base),(& $spectrumAt 1 $chunkAt $base),($reg.Tables.Offset+8192)) @(4096,4096,4096,0) $chunk
            } else {
                & $ptr 0 18 $reg.Logits.Offset; & $ptr 1 18 (& $spectrumAt 0 $chunkAt $base); & $ptr 2 18 (& $spectrumAt 1 $chunkAt $base); & $ptr 3 18 ($reg.Tables.Offset+8192); & $imm 4 $chunk
                & $call 'body_spectrum'
            }
            }
            if($chunkAt+$chunk -eq $tiles){ & $padRows (& $spectrumAt 0 ($tiles-1) $base) 0x8000; & $padRows (& $spectrumAt 1 ($tiles-1) $base) 0 }
            $s.Add(@{Op='syncht'})
            & $spectrumDump $chunkAt $base $chunk
        }
        $haveTo=$need
        if($startTile+$count+1 -gt $tiles){ & $fill (& $spectrumAt 0 $tiles $base) 32 0x80008000L; & $fill (& $spectrumAt 1 $tiles $base) 32 0; & $spectrumDump $tiles $base 1 }
        $s.Add(@{Op='syncht'})
        # iSTFT, then PCM to DDR.
        & $ptr 0 18 (& $spectrumAt 0 $startTile $base); & $ptr 1 18 (& $spectrumAt 1 $startTile $base); & $ptr 2 18 ($reg.Weights.Offset+114688); & $ptr 3 18 ($reg.Tables.Offset+4096); $pcmPlanes=if($queueInput){$reg.PlanesPcm.Offset}else{$reg.Planes.Offset}; & $imm 4 $count; & $ptr 5 18 $pcmPlanes
        & $call 'body_conv_istft'
        $s.Add(@{Op='syncht'})
        $samplesAt=$reg.Input.Offset; $packHere=$RoundedKernels -and $EmitParallel  # each thread packs the samples it combined
        if($packHere){
            $samplesAt=$reg.Samples.Offset
            & $EmitParallel 'body_pcm_combine_pack' @($pcmPlanes,$reg.Pcm.Offset,$samplesAt) @(4096,4096,320) $count
        } elseif($EmitParallel){
            & $EmitParallel 'body_pcm_combine' @($pcmPlanes,$reg.Pcm.Offset,0) @(4096,4096,0) $count
        } else {
            & $ptr 0 18 $reg.Planes.Offset; & $ptr 1 18 $reg.Pcm.Offset; & $imm 3 $count
            & $call 'body_pcm_combine'
        }
        $s.Add(@{Op='syncht'})
        # Copy: frame m, lane r (word lane r of the row pair holds frames m (low) and m + 1 (high)) -> samples 5m + r.
        if(-not $packHere){
        & $ptr 4 18 $reg.Pcm.Offset; & $ptr 5 18 $reg.Input.Offset; & $imm 12 0x80008000L
        & $imm 6 $count; $s.Add(@{Op='imm';d=8;i=0})
        $tl=& $label; $pl=& $label
        $s.Add(@{Op='label';Name=$tl}); $s.Add(@{Op='imm';d=7;i=16})
        $s.Add(@{Op='label';Name=$pl})
        for($r=0;$r -lt 5;$r++){
            $s.Add(@{Op='load';d=0;s=4;Offset=(4*$r)}); $s.Add(@{Op='xor';d=0;s=0;t=12})
            $s.Add(@{Op='store-h';s=5;t=0;Offset=(2*$r)}); $s.Add(@{Op='asr-i';d=1;s=0;i=16}); $s.Add(@{Op='store-h';s=5;t=1;Offset=(10+2*$r)})
        }
        $s.Add(@{Op='addi';d=4;s=4;i=128}); $s.Add(@{Op='addi';d=5;s=5;i=20})
        $s.Add(@{Op='addi';d=7;s=7;i=-1}); $s.Add(@{Op='gtu';d=0;s=7;t=8}); $s.Add(@{Op='jump-p';u=0;Label=$pl})
        $s.Add(@{Op='addi';d=4;s=4;i=2048})
        $s.Add(@{Op='addi';d=6;s=6;i=-1}); $s.Add(@{Op='gtu';d=0;s=6;t=8}); $s.Add(@{Op='jump-p';u=0;Label=$tl})
        }
        $s.Add(@{Op='syncht'}); if($queueInput){ & $dmaWait }; $pcmStep=$s.Count; & $dma $PcmBase ($PcmOffset+320L*$startTile) 18 $samplesAt (320L*$count)
        if($PcmTagger){ & $PcmTagger $pcmStep ($PcmOffset+320L*$startTile) }
        if($startTile -eq 0){ for($r=0;$r -lt 5;$r++){ & $edgeSample ($reg.Pcm.Offset+4*$r) $false $r $r } }
        if($lastTile -ge $startTile -and $lastTile -lt $startTile+$count){
            $pairOff=($lastTile-$startTile)*4096+128*[int][math]::Floor(($lastFrame%32)/2)
            for($r=0;$r -lt 5;$r++){ & $edgeSample ($reg.Pcm.Offset+$pairOff+4*$r) ([bool]($lastFrame%2)) (5+$r) (5L*$lastFrame+$r) }
        }
    }
}

function New-KokoroOutputPackSteps {
    $s=[Collections.Generic.List[hashtable]]::new()
    $s.Add(@{Op='addi';d=4;s=0;i=0})
    $s.Add(@{Op='addi';d=5;s=1;i=0})
    $s.Add(@{Op='addi';d=6;s=2;i=0})
    $s.Add(@{Op='lo';x=12;i=32768})
    $s.Add(@{Op='hi';x=12;i=32768})
    $s.Add(@{Op='imm';d=8;i=0})
        $tl='pack_output_tile'; $pl='pack_output_pair'
        $s.Add(@{Op='label';Name=$tl}); $s.Add(@{Op='imm';d=7;i=16})
        $s.Add(@{Op='label';Name=$pl})
        for($r=0;$r -lt 5;$r++){
            $s.Add(@{Op='load';d=0;s=4;Offset=(4*$r)}); $s.Add(@{Op='xor';d=0;s=0;t=12})
            $s.Add(@{Op='store-h';s=5;t=0;Offset=(2*$r)}); $s.Add(@{Op='asr-i';d=1;s=0;i=16}); $s.Add(@{Op='store-h';s=5;t=1;Offset=(10+2*$r)})
        }
        $s.Add(@{Op='addi';d=4;s=4;i=128}); $s.Add(@{Op='addi';d=5;s=5;i=20})
        $s.Add(@{Op='addi';d=7;s=7;i=-1}); $s.Add(@{Op='gtu';d=0;s=7;t=8}); $s.Add(@{Op='jump-p';u=0;Label=$pl})
        $s.Add(@{Op='addi';d=4;s=4;i=2048})
        $s.Add(@{Op='addi';d=6;s=6;i=-1}); $s.Add(@{Op='gtu';d=0;s=6;t=8}); $s.Add(@{Op='jump-p';u=0;Label=$tl})
    $s.Add(@{Op='return'})
    $s.ToArray()
}
# The same samples by vectors: a row pair's five words deal into its two frames' halfwords, each frame's five stored
# unaligned over what the store before spilled. The last six row pairs of a share go by words, so no store passes its end.
# r0 combined tiles, r1 output, r2 tiles >= 1. Uses r3..r12, v0..v2.
function New-KokoroVectorOutputPackSteps {
    $s=[Collections.Generic.List[hashtable]]::new()
    foreach($move in @(4,0),@(5,1),@(6,2)){ $s.Add(@{Op='addi';d=$move[0];s=$move[1];i=0}) }
    $s.Add(@{Op='lo';x=12;i=32768}); $s.Add(@{Op='hi';x=12;i=32768}); $s.Add(@{Op='vsplat';d=0;s=12})
    $s.Add(@{Op='imm';d=8;i=0}); $s.Add(@{Op='imm';d=3;i=64}); $s.Add(@{Op='imm';d=9;i=1})
    $s.Add(@{Op='label';Name='vpack_tile'}); $s.Add(@{Op='imm';d=7;i=16})
    $s.Add(@{Op='gtu';d=0;s=6;t=9}); $s.Add(@{Op='jump-p';u=0;Label='vpack_pair'}); $s.Add(@{Op='imm';d=7;i=10})
    $s.Add(@{Op='label';Name='vpack_pair'})
    $s.Add(@{Op='vload';d=1;s=4;Offset=0}); $s.Add(@{Op='vxor';d=1;s=1;t=0}); $s.Add(@{Op='vdeal-h';d=1;s=1})
    $s.Add(@{Op='vstore-u';s=5;t=1;Offset=0}); $s.Add(@{Op='addi';d=5;s=5;i=10}); $s.Add(@{Op='valign';d=2;s=1;t=1;x=3})
    $s.Add(@{Op='vstore-u';s=5;t=2;Offset=0}); $s.Add(@{Op='addi';d=5;s=5;i=10}); $s.Add(@{Op='addi';d=4;s=4;i=128})
    $s.Add(@{Op='addi';d=7;s=7;i=-1}); $s.Add(@{Op='gtu';d=0;s=7;t=8}); $s.Add(@{Op='jump-p';u=0;Label='vpack_pair'})
    $s.Add(@{Op='addi';d=4;s=4;i=2048}); $s.Add(@{Op='addi';d=6;s=6;i=-1}); $s.Add(@{Op='gtu';d=0;s=6;t=8}); $s.Add(@{Op='jump-p';u=0;Label='vpack_tile'})
    # r4 stands 2048 past the last tile's eleventh row pair.
    $s.Add(@{Op='addi';d=4;s=4;i=-2048}); $s.Add(@{Op='syncht'}); $s.Add(@{Op='imm';d=7;i=6}); $s.Add(@{Op='label';Name='vpack_last'})
    for($r=0;$r -lt 5;$r++){
        $s.Add(@{Op='load';d=0;s=4;Offset=(4*$r)}); $s.Add(@{Op='xor';d=0;s=0;t=12})
        $s.Add(@{Op='store-h';s=5;t=0;Offset=(2*$r)}); $s.Add(@{Op='asr-i';d=1;s=0;i=16}); $s.Add(@{Op='store-h';s=5;t=1;Offset=(10+2*$r)})
    }
    $s.Add(@{Op='addi';d=4;s=4;i=128}); $s.Add(@{Op='addi';d=5;s=5;i=20})
    $s.Add(@{Op='addi';d=7;s=7;i=-1}); $s.Add(@{Op='gtu';d=0;s=7;t=8}); $s.Add(@{Op='jump-p';u=0;Label='vpack_last'})
    $s.Add(@{Op='return'})
    $s.ToArray()
}
function New-KokoroCombinedOutputPackSteps {
    param([long]$PlaneStride)
    @{Op='allocframe';Bytes=16}
    foreach($r in 1,2,3){ @{Op='store';s=29;t=$r;Offset=(4*($r-1))} }
    $combinePackets=Group-HexagonPackets @(New-KokoroPlaneCombineSteps -Mode Conv -Channels 64 -Groups 3 -PlaneStride $planeStride -LabelPrefix 't16pcm_pack' -FirstBlockOnly -NoReturn)
    foreach($packet in $combinePackets){$packet}
    foreach($r in 0,1,2){ @{Op='load';d=$r;s=29;Offset=(4*$r)} }
    $pack=@(New-KokoroVectorOutputPackSteps)
    $pack[0..($pack.Count-2)]
    @{Op='dealloc-return'}
}
# conv_post's planes to the spectrum window: the combine, then the spectrum, of a share of tiles.
# r0 planes, r1 logits, r2 high spectrum tiles, r3 constants, r4 tiles; the low spectrum tiles lie LowDelta after the high.
function New-KokoroPlanesSpectrumSteps {
    param([long]$PlaneStride,[long]$LowDelta)
    @{Op='allocframe';Bytes=24}
    foreach($r in 1,2,3,4){ @{Op='store';s=29;t=$r;Offset=(4*($r-1))} }
    @{Op='addi';d=3;s=4;i=0}
    foreach($packet in $(Group-HexagonPackets @(New-KokoroPlaneCombineSteps -Mode Conv -Channels 64 -Groups 3 -PlaneStride $PlaneStride -LabelPrefix 't16planes' -NoReturn))){$packet}
    @{Op='load';d=0;s=29;Offset=0}; @{Op='load';d=1;s=29;Offset=4}; @{Op='load';d=3;s=29;Offset=8}; @{Op='load';d=4;s=29;Offset=12}
    @{Op='lo';x=2;i=($LowDelta -band 65535)}; @{Op='hi';x=2;i=($LowDelta -shr 16)}; @{Op='add';d=2;s=1;t=2}
    foreach($packet in $(Group-HexagonPackets @(New-KokoroTailSpectrum16Steps -LabelPrefix 't16planespectrum' -NoReturn))){$packet}
    @{Op='dealloc-return'}
}
function Get-KokoroGeneratorTail16Bodies {
    param([Parameter(Mandatory)][long]$PlaneStride,[long]$SpectrumLowDelta)
    $planeStride=$PlaneStride
    $bodies=@(
        @('body_leaky',@(New-KokoroLeakyRelu16Steps)),
        @('body_conv_post',@(New-KokoroHmxConvPlanesSteps -LowByteOnlyGroup3 -InputChannels 128 -OutputChannels 64 -Kernel 7 -Dilation 1 -WeightPlanes 2 -PlaneStride $planeStride -LabelPrefix 't16post')),
        @('body_combine',@(New-KokoroPlaneCombineSteps -Mode Conv -Channels 64 -Groups 3 -PlaneStride $planeStride -LabelPrefix 't16combine')),
        @('body_pcm_combine',@(New-KokoroPlaneCombineSteps -Mode Conv -Channels 64 -Groups 3 -PlaneStride $planeStride -LabelPrefix 't16pcm' -FirstBlockOnly)),
        $(if($RoundedKernels -and $SpectrumLowDelta){ ,@('body_planes_spectrum',@(New-KokoroPlanesSpectrumSteps -PlaneStride $planeStride -LowDelta $SpectrumLowDelta)) }),
        $(if($RoundedKernels){ ,@('body_pcm_combine_pack',@(New-KokoroCombinedOutputPackSteps -PlaneStride $planeStride)) })
        @('body_spectrum',@(New-KokoroTailSpectrum16Steps)),
        @('body_conv_istft',@(New-KokoroHmxConvPlanesSteps -LowByteOnlyGroup3 -InputChannels 64 -OutputChannels 64 -Kernel 7 -Dilation 1 -WeightPlanes 2 -PlaneStride $planeStride -FirstOutputBlockOnly -ActivePanels (4..11) -LabelPrefix 't16istft')))
    @($bodies | Where-Object { $_ })
}

function New-KokoroGeneratorTail16RunSteps {
    # -DumpLogits: the output buffer also holds the logits after the PCM (Layout.LogitsOffset).
    param([ValidateRange(2,32768)][int]$Frames=7801,[ValidateRange(1,64)][int]$BatchTiles=16,[switch]$DumpLogits)
    . (Join-Path $PSScriptRoot 'PowerML.ResBlockRun.ps1')
    foreach($file in '../kernels/Kokoro.HmxConvPlanes.ps1','../kernels/Kokoro.PlaneCombine.ps1','../kernels/Kokoro.LeakyRelu16.ps1','../kernels/Kokoro.TailSpectrum16.ps1','../hexagon/PowerML.DmaCopy.ps1') { . (Join-Path $PSScriptRoot $file) }
    $layout=Get-KokoroGeneratorTail16Layout -Frames $Frames -BatchTiles $BatchTiles
    $tiles=$layout.Tiles; $batch=$BatchTiles; $reg=$layout.Regions; $planeStride=$layout.PlaneStride
    $weightBytes=172032; $parameterBytes=16384
    $s=[Collections.Generic.List[hashtable]]::new()
    $calls=[Collections.Generic.List[object]]::new()
    $imm={param([int]$r,[long]$v) $u=[long]([uint32]($v -band 0xffffffffL));$s.Add(@{Op='lo';x=$r;i=($u -band 65535)});$s.Add(@{Op='hi';x=$r;i=($u -shr 16)})}
    $script:__t16=0

    # Checked resource wrapper of the frozen K=11 resblock runner (as Kokoro.GeneratorTailRun.ps1).
    $wrapperSource=New-PowerMLResBlockRunSteps -Frames $Frames -Kernel 11
    $base=@($wrapperSource.Steps);$start=-1
    for($i=0;$i -lt $base.Count;$i++){if($base[$i].Op -eq 'label' -and $base[$i].Name -eq 'connected_job'){$start=$i;break}}
    if($start -lt 0){throw 'Connected wrapper anchor changed'}
    $outputBytes=$layout.OutputBytes; $logitsOffset=0L
    if($DumpLogits){ $logitsOffset=[long]([math]::Ceiling($outputBytes/256)*256); $outputBytes=$logitsOffset+$tiles*4096L+2L*($tiles+2)*4096 }
    $minimum=@(4,$layout.InputBytes,$weightBytes,$parameterBytes,$outputBytes)
    $oldVtcm=[long]$wrapperSource.Layout.VtcmBytes; $patched=@{request=0;check=0}
    for($i=0;$i -lt $start;$i++){
        $step=$base[$i].Clone()
        if($step.Op -eq 'lo' -and $step.x -eq 1 -and $i -ge 2 -and $base[$i-1].Op -eq 'load' -and $base[$i-1].s -eq 3){$a=[int](($base[$i-1].Offset-4)/8);$v=$minimum[$a]-1;$step.i=$v -band 65535;$base[$i+1]=$base[$i+1].Clone();$base[$i+1].i=$v -shr 16}
        elseif($step.Op -eq 'lo' -and $i+1 -lt $start -and $base[$i+1].Op -eq 'hi' -and $base[$i+1].x -eq $step.x){
            $value=[long]$step.i -bor ([long]$base[$i+1].i -shl 16); $new=$null
            if($step.x -eq 1 -and $value -eq $oldVtcm){$new=$layout.VtcmBytes;$patched.request++}
            elseif($step.x -eq 15 -and $value -eq $oldVtcm-1){$new=$layout.VtcmBytes-1;$patched.check++}
            if($null -ne $new){$step.i=$new -band 65535;$base[$i+1]=$base[$i+1].Clone();$base[$i+1].i=$new -shr 16}
        }
        $s.Add($step)
    }
    if($patched.request -ne 1 -or $patched.check -ne 1){throw "VTCM size anchors changed ($($patched.request),$($patched.check))"}

    # Job. r18 VTCM, r20 input, r21 weights, r22 parameters, r23 output, r24 descriptors, r26:27 start ticks.
    $s.Add(@{Op='label';Name='connected_job'});$s.Add(@{Op='allocframe';Bytes=256})
    foreach($r in 16,18,20,22,24,26){$s.Add(@{Op='store-d';s=29;t=$r;Offset=(($r-16)*4)})}
    $s.Add(@{Op='addi';d=24;s=29;i=(64+63)}); & $imm 0 -64; $s.Add(@{Op='and';d=24;s=24;t=0})
    $s.Add(@{Op='hwticks';d=26})
    Add-KokoroGeneratorTail16JobSteps -Steps $s -Calls $calls -Frames $Frames -BatchTiles $BatchTiles -DumpBase $(if($DumpLogits){23}else{-1}) -DumpOffset $logitsOffset
    $s.Add(@{Op='hwticks';d=0});$s.Add(@{Op='store-d';s=23;t=26;Offset=0});$s.Add(@{Op='store-d';s=23;t=0;Offset=8})
    $s.Add(@{Op='imm';d=0;i=1});$s.Add(@{Op='store';s=23;t=0;Offset=44})
    foreach($r in 16,18,20,22,24,26){$s.Add(@{Op='load-d';d=$r;s=29;Offset=(($r-16)*4)})}
    $s.Add(@{Op='dealloc-return'})

    foreach($pair in (Get-KokoroGeneratorTail16Bodies -PlaneStride $planeStride)){$s.Add(@{Op='label';Name=$pair[0]});foreach($step in $pair[1]){$s.Add($step)}}
    $labels=@{};$pcs=[Collections.Generic.Dictionary[object,long]]::new();$pc=0L;$isa=Get-InstructionSet
    foreach($step in $s){if($step.Op -eq 'label'){if($labels.ContainsKey($step.Name)){throw "Duplicate label $($step.Name)"};$labels[$step.Name]=$pc};$pcs[$step]=$pc;$pc+=$isa.Bytes[$step.Op]}
    foreach($c in $calls){$delta=[long]([uint32](($labels[$c.label]-$pcs[$c.pc]) -band 0xffffffffL));$c.low.i=$delta -band 65535;$c.high.i=$delta -shr 16}
    [pscustomobject]@{Steps=$s.ToArray();Layout=[ordered]@{Frames=$Frames;Tiles=$tiles;InputBytes=$layout.InputBytes;WeightBytes=$weightBytes;ParameterBytes=$parameterBytes;LogitsOffset=$logitsOffset;OutputBytes=$outputBytes;VtcmBytes=$layout.VtcmBytes;Samples=$layout.Samples;PcmOffset=$layout.PcmOffset;BatchTiles=$batch;Regions=$reg}}
}
