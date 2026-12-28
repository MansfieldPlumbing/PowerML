# Adapter around the unchanged combined synthesis body. No model arithmetic,
# weights, parameter tables or runtime-frame implementation is transformed.
function Add-PowerMLResidentPayloadEntry {
    param([hashtable[]]$Steps, [object]$Layout, [switch]$DocumentStream)
    $s = [Collections.Generic.List[hashtable]]::new()
    $imm = { param([int]$Register, [long]$Value)
        $s.Add(@{Op='lo';x=$Register;i=($Value -band 65535)})
        $s.Add(@{Op='hi';x=$Register;i=(($Value -shr 16) -band 65535)})
    }
    $s.Add(@{Op='hwticks';d=4}) # First instruction, before dispatch or setup.
    $s.Add(@{Op='lo';x=6;i=0x0100}); $s.Add(@{Op='hi';x=6;i=0x0302})
    $s.Add(@{Op='eq';d=0;s=2;t=6}); $s.Add(@{Op='jump-p';u=0;Label='resident_payload'})
    $s.Add(@{Op='imm';d=6;i=0}); $s.Add(@{Op='eq';d=0;s=6;t=6})
    $s.Add(@{Op='jump-p';u=0;Label='original_payload_entry'})
    $s.Add(@{Op='label';Name='resident_payload'})
    $s.Add(@{Op='imm';d=6;i=0}); $s.Add(@{Op='eq';d=0;s=3;t=6}); $s.Add(@{Op='jump-p';u=0;Label='resident_bad'})
    $s.Add(@{Op='load';d=6;s=3;Offset=4}); $s.Add(@{Op='imm';d=7;i=19})
    $s.Add(@{Op='gtu';d=0;s=6;t=7}); $s.Add(@{Op='jump-p';u=0;Label='resident_config'})
    $s.Add(@{Op='label';Name='resident_bad'}); $s.Add(@{Op='imm';d=0;i=14}); $s.Add(@{Op='return'})
    $s.Add(@{Op='label';Name='resident_config'})
    $s.Add(@{Op='load';d=6;s=3;Offset=0}); $s.Add(@{Op='imm';d=7;i=0})
    $s.Add(@{Op='eq';d=0;s=6;t=7}); $s.Add(@{Op='jump-p';u=0;Label='resident_bad'})
    $s.Add(@{Op='allocframe';Bytes=64})
    $s.Add(@{Op='store-d';s=29;t=4;Offset=40})
    # DSP remote_arg entries are eight bytes, unlike their ARM64 host form.
    foreach ($pair in @(@(0,0),@(4,4),@(8,8),@(12,12),@(32,16),@(36,20))) {
        $s.Add(@{Op='load';d=7;s=3;Offset=$pair[1]}); $s.Add(@{Op='store';s=29;t=7;Offset=$pair[0]})
    }
    foreach ($pair in @(@(16,4),@(20,8),@(24,12),@(28,16))) {
        $s.Add(@{Op='load';d=7;s=6;Offset=$pair[1]}); $s.Add(@{Op='store';s=29;t=7;Offset=$pair[0]})
    }
    if ($DocumentStream) {
        if ($null -eq $Layout.ValidPcmOffset -or !$Layout.ConstantPacking.KmBytes) { throw 'Document stream requires valid PCM spans and host coefficients.' }
        # Extended config adds statically mapped input mailbox and output workspace addresses.
        # Mailbox state is zero when empty, the valid sample count when ready, or -1 at end of input.
        $s.Add(@{Op='load';d=7;s=3;Offset=4}); $s.Add(@{Op='imm';d=5;i=27})
        $s.Add(@{Op='gtu';d=0;s=7;t=5}); $s.Add(@{Op='jump-p';u=0;Label='resident_stream_config'})
        $s.Add(@{Op='eq';d=0;s=0;t=0}); $s.Add(@{Op='jump-p';u=0;Label='resident_invoke'})
        $s.Add(@{Op='label';Name='resident_stream_config'})
        $s.Add(@{Op='load';d=7;s=6;Offset=20})
        $s.Add(@{Op='addi';d=7;s=7;i=128}); $s.Add(@{Op='store';s=29;t=7;Offset=8})
        & $imm 5 $Layout.InputBytes; $s.Add(@{Op='store';s=29;t=5;Offset=12})
        $s.Add(@{Op='load';d=7;s=6;Offset=24}); $s.Add(@{Op='store';s=29;t=7;Offset=32})
        & $imm 5 $Layout.OutputBytes; $s.Add(@{Op='store';s=29;t=5;Offset=36})
        $s.Add(@{Op='label';Name='resident_invoke'})
    }
    $s.Add(@{Op='addi';d=3;s=29;i=0})
    $s.Add(@{Op='lo';x=2;i=0x0100}); $s.Add(@{Op='hi';x=2;i=0x0204})
    $callPc=@{Op='add-pc';d=14;i=0}; $callLo=@{Op='lo';x=15;i=0}; $callHi=@{Op='hi';x=15;i=0}
    $s.Add($callPc); $s.Add($callLo); $s.Add($callHi)
    $s.Add(@{Op='add';d=14;s=14;t=15}); $s.Add(@{Op='callr';s=14})
    # Original body has completed all release/unlock work. Leave r0 unchanged.
    $s.Add(@{Op='imm';d=5;i=0}); $s.Add(@{Op='eq';d=0;s=0;t=5})
    $s.Add(@{Op='jump-p';u=0;Label='resident_timing'})
    $s.Add(@{Op='dealloc-return'})
    $s.Add(@{Op='label';Name='resident_timing'})
    $s.Add(@{Op='load';d=4;s=29;Offset=32})
    $s.Add(@{Op='load';d=5;s=29;Offset=36})
    $s.Add(@{Op='lo';x=6;i=($Layout.OutputBytes -band 65535)}); $s.Add(@{Op='hi';x=6;i=($Layout.OutputBytes -shr 16)})
    $s.Add(@{Op='gtu';d=0;s=6;t=5}); $s.Add(@{Op='jump-p';u=0;Label='resident_return'})
    $s.Add(@{Op='load-d';d=6;s=29;Offset=40}); $s.Add(@{Op='store-d';s=4;t=6;Offset=64})
    $s.Add(@{Op='hwticks';d=6}); $s.Add(@{Op='store-d';s=4;t=6;Offset=72})
    $s.Add(@{Op='label';Name='resident_return'}); $s.Add(@{Op='dealloc-return'})
    $s.Add(@{Op='label';Name='original_payload_entry'})
    $pc=0L; $callOffset=0L; $isa=Get-InstructionSet
    foreach($step in $s) { if([object]::ReferenceEquals($step,$callPc)){$callOffset=$pc}; $pc+=$isa.Bytes[$step.Op] }
    $delta=$pc-$callOffset; $callLo.i=$delta -band 65535; $callHi.i=$delta -shr 16
    foreach($step in $Steps){$s.Add($step)}
    $s.ToArray()
}

function Add-PowerMLDocumentStreamBodies {
    param([Collections.Generic.List[hashtable]]$Steps, [int]$ValidPcmOffset, [long]$PcmOffset,
        [int]$MaxSamples, [long]$CoefficientsOffset, [int]$CoefficientsBytes, [long]$TablesOffset)
    $imm = { param([int]$Register, [long]$Value)
        $Steps.Add(@{Op='lo';x=$Register;i=($Value -band 65535)})
        $Steps.Add(@{Op='hi';x=$Register;i=(($Value -shr 16) -band 65535)})
    }
    $cacheRange = { param([string]$Name, [string]$Op)
        # r4 is aligned and r5 is the exclusive end. Cover both cache levels with a 32-byte stride.
        $Steps.Add(@{Op='label';Name=$Name})
        $Steps.Add(@{Op=$Op;s=4}); $Steps.Add(@{Op='addi';d=4;s=4;i=32})
        $Steps.Add(@{Op='gtu';d=0;s=5;t=4}); $Steps.Add(@{Op='jump-p';u=0;Label=$Name})
        $Steps.Add(@{Op='syncht'})
    }
    # Only the controller accesses the mailbox. Workers run the existing kernels.
    $Steps.Add(@{Op='label';Name='body_stream_wait'})
    $Steps.Add(@{Op='hwticks';d=8})
    $Steps.Add(@{Op='label';Name='stream_poll'})
    $Steps.Add(@{Op='addi';d=6;s=20;i=-128}); $Steps.Add(@{Op='load';d=4;s=29;Offset=56})
    $Steps.Add(@{Op='addi';d=4;s=4;i=-64})
    $Steps.Add(@{Op='dcinva';s=4}); $Steps.Add(@{Op='dcinva';s=6}); $Steps.Add(@{Op='syncht'})
    $Steps.Add(@{Op='load';d=4;s=4;Offset=0}); $Steps.Add(@{Op='imm';d=5;i=1})
    $Steps.Add(@{Op='eq';d=0;s=4;t=5}); $Steps.Add(@{Op='jump-p';u=0;Label='stream_drain'})
    $Steps.Add(@{Op='load';d=0;s=6;Offset=0}); $Steps.Add(@{Op='imm';d=5;i=0})
    $Steps.Add(@{Op='eq';d=0;s=0;t=5}); $Steps.Add(@{Op='jump-p';u=0;Label='stream_poll'})
    $Steps.Add(@{Op='imm';d=5;i=-2})
    $Steps.Add(@{Op='eq';d=0;s=0;t=5}); $Steps.Add(@{Op='jump-p';u=0;Label='stream_poll'})
    & $imm 5 $MaxSamples
    $Steps.Add(@{Op='gtu';d=0;s=0;t=5}); $Steps.Add(@{Op='jump-p';u=0;Label='stream_drain'})
    $Steps.Add(@{Op='hwticks';d=10}); $Steps.Add(@{Op='sub-d';d=10;s=10;t=8})
    $Steps.Add(@{Op='store';s=29;t=10;Offset=48})
    $Steps.Add(@{Op='addi';d=4;s=20;i=0}); & $imm 5 ($ValidPcmOffset+8)
    $Steps.Add(@{Op='add';d=5;s=4;t=5}); & $cacheRange 'stream_input_cache' 'dcinva'
    & $imm 4 $TablesOffset; $Steps.Add(@{Op='add';d=22;s=20;t=4})
    & $imm 4 $CoefficientsOffset; $Steps.Add(@{Op='add';d=4;s=22;t=4}); & $imm 5 $CoefficientsBytes
    $Steps.Add(@{Op='add';d=5;s=4;t=5}); & $cacheRange 'stream_coefficient_cache' 'dcinva'
    $Steps.Add(@{Op='return'})
    $Steps.Add(@{Op='label';Name='stream_drain'}); $Steps.Add(@{Op='imm';d=0;i=0}); $Steps.Add(@{Op='return'})
    $Steps.Add(@{Op='label';Name='body_stream_publish'})
    & $imm 4 $PcmOffset; $Steps.Add(@{Op='add';d=4;s=20;t=4}); & $imm 5 $ValidPcmOffset
    $Steps.Add(@{Op='add';d=5;s=20;t=5}); $Steps.Add(@{Op='load';d=5;s=5;Offset=0})
    $Steps.Add(@{Op='add';d=5;s=5;t=5}); $Steps.Add(@{Op='add';d=5;s=4;t=5})
    & $cacheRange 'stream_pcm_cache' 'dccleana'
    $Steps.Add(@{Op='addi';d=6;s=20;i=-128}); $Steps.Add(@{Op='imm';d=5;i=-2})
    $Steps.Add(@{Op='load';d=4;s=29;Offset=48}); $Steps.Add(@{Op='store';s=6;t=4;Offset=8})
    $Steps.Add(@{Op='load';d=4;s=23;Offset=100}); $Steps.Add(@{Op='store';s=6;t=4;Offset=12})
    $Steps.Add(@{Op='store';s=6;t=5;Offset=0}); $Steps.Add(@{Op='dccleana';s=6}); $Steps.Add(@{Op='syncht'})
    $Steps.Add(@{Op='return'})
}
