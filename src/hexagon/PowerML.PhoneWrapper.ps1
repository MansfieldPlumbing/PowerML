#requires -Version 7.4
# The phone wrapper of a Hexagon library and the library around it, typed, for PSC to compile: nothing here runs as a script. New-PhoneWrapperAssembly.ps1 makes PhoneWrapper.dll of it.
# The steps are those of Kokoro's checked resource wrapper (New-PowerMLResBlockRunSteps -WrapperOnly on New-KokoroHmxConvRunSteps, Add-PowerMLResidentPayloadEntry, and Get-LowBitFront of
# yue2/phone-test): the HVX, DCVS and HMX votes, fast memory and the matrix unit's context, the locks, one call of the job, and everything given back. Kokoro's scripts keep their own.
# Needs PSC's Hexagon and HexagonExecution faculties (HexagonCatalog, HexagonStep, HexagonLibrary, StepList).
#
# Method 2, sc 0x02040100 (4 in, 1 out). Telemetry in the output: [0] and [8] are the job's, [16] power rc (OR of three), [20] context id, [24] VTCM bytes granted, [28] hvx lock rc,
# [32] hmx lock rc, [36] stage reached. At the job: r18 VTCM, r20 to r22 inputs 1 to 3, r23 the output.
class PhoneWrapper {
    # A word stored in the power request on the stack.
    hidden static [void] Word([StepList, HexagonExecution]$k,[int]$offset,[long]$value){$k.Imm(13,$value);$k.Store('store',13,29,$offset)}
    hidden static [void] Vote([StepList, HexagonExecution]$k){
        $k.Steps.Add(@{Op='add-pc';d=0;i=0});$k.I('addi',1,29,0);[PhoneWrapper]::Import($k,'HAP_power_set');$k.R3('or',24,24,0)
    }
    hidden static [void] Import([StepList, HexagonExecution]$k,[string]$name){$k.Steps.Add(@{Op='got-call';Import=$name;d=14})}
    hidden static [void] Small([StepList, HexagonExecution]$k,[int]$register,[long]$value){$k.Steps.Add(@{Op='imm';d=$register;i=$value})}
    hidden static [void] Mark([StepList, HexagonExecution]$k,[string]$name){$k.Steps.Add(@{Op='label';Name=$name})}
    hidden static [void] Jump([StepList, HexagonExecution]$k,[string]$to){$k.Steps.Add(@{Op='jump-p';u=0;Label=$to})}
    # p0 = r{s} == r{t}, and there if so.
    hidden static [void] Same([StepList, HexagonExecution]$k,[int]$s,[int]$t,[string]$to){$k.R3('eq',0,$s,$t);[PhoneWrapper]::Jump($k,$to)}
    hidden static [void] Stage([StepList, HexagonExecution]$k,[int]$value){[PhoneWrapper]::Small($k,13,$value);$k.Store('store',13,23,36)}
    hidden static [long] Aligned([long]$bytes){return (($bytes+65535) -shr 16) -shl 16}
    # How many bytes the steps from $from on take.
    hidden static [long] Length([HexagonCatalog, Hexagon]$catalog,[StepList, HexagonExecution]$k,[int]$from){
        [long]$bytes=0L
        for([int]$n=$from;$n -lt $k.Steps.Count;$n++){[hashtable]$step=$k.Steps.get_Item($n);$bytes+=[long][HexagonCatalog, Hexagon]::Find($catalog,[string]$step['Op']).Bytes}
        return $bytes
    }
    # A call of what stands $distance behind its first step: add-pc, the distance, callr.
    hidden static [void] Call([StepList, HexagonExecution]$k){
        $k.Steps.Add(@{Op='add-pc';d=14;i=0});$k.Steps.Add(@{Op='lo';x=15;i=0});$k.Steps.Add(@{Op='hi';x=15;i=0});$k.R3('add',14,14,15);$k.Steps.Add(@{Op='callr';s=14})
    }
    hidden static [void] Aim([StepList, HexagonExecution]$k,[int]$call,[long]$distance){
        [hashtable]$low=$k.Steps.get_Item($call+1);[hashtable]$high=$k.Steps.get_Item($call+2);$low['i']=$distance -band 65535L;$high['i']=($distance -shr 16) -band 65535L
    }

    # The fast memory that Kokoro's 128-channel convolution with this kernel takes, which Steps asks for.
    static [long] VtcmBytes([int]$kernel){return 131072L+[PhoneWrapper]::Aligned(16384L*$kernel)+131072L}
    # Everything before the job, which starts right behind it. $least: the bytes that config, the three inputs and the output must have. $tiles: the word that config must hold.
    # $pages: ask for fast memory in pages of 4 MB, because a tile and the next one must lie in one page.
    hidden static [hashtable[]] Before([HexagonCatalog, Hexagon]$catalog,[long[]]$least,[int]$tiles,[long]$vtcmBytes,[bool]$pages){
        [StepList, HexagonExecution]$k=[StepList, HexagonExecution]::new('wrapper')
        # open, close, run
        $k.Imm(4,0x00020001L);[PhoneWrapper]::Same($k,2,4,'open');$k.Imm(4,0x01000010L);[PhoneWrapper]::Same($k,2,4,'success');$k.Imm(4,0x02040100L);[PhoneWrapper]::Same($k,2,4,'run')
        [PhoneWrapper]::Small($k,0,20);$k.Op('return')
        [PhoneWrapper]::Mark($k,'open');[PhoneWrapper]::Small($k,4,0);[PhoneWrapper]::Same($k,3,4,'bad')
        [PhoneWrapper]::Small($k,4,1);$k.Store('store',4,3,16);[PhoneWrapper]::Small($k,4,0);$k.Store('store',4,3,20)
        [PhoneWrapper]::Mark($k,'success');[PhoneWrapper]::Small($k,0,0);$k.Op('return')
        [PhoneWrapper]::Mark($k,'bad');[PhoneWrapper]::Small($k,0,14);$k.Op('return')
        [PhoneWrapper]::Mark($k,'run');[PhoneWrapper]::Small($k,4,0);[PhoneWrapper]::Same($k,3,4,'bad')
        # every buffer by its least length, before any pointer is used
        for([int]$a=0;$a -lt 5;$a++){
            [long]$last=$least[$a]-1L;$k.Load('load',0,3,8*$a+4);$k.Steps.Add(@{Op='lo';x=1;i=($last -band 65535L)});$k.Steps.Add(@{Op='hi';x=1;i=($last -shr 16)})
            $k.R3('gtu',0,0,1);[PhoneWrapper]::Jump($k,'len_'+$a.ToString());[PhoneWrapper]::Small($k,0,14);$k.Op('return');[PhoneWrapper]::Mark($k,'len_'+$a.ToString())
            $k.Load('load',0,3,8*$a);[PhoneWrapper]::Small($k,1,0);[PhoneWrapper]::Same($k,0,1,'bad')
        }
        $k.Load('load',0,3,0);$k.Load('load',0,0,0);[PhoneWrapper]::Small($k,1,$tiles);[PhoneWrapper]::Same($k,0,1,'admitted');[PhoneWrapper]::Small($k,0,14);$k.Op('return');[PhoneWrapper]::Mark($k,'admitted')
        # the frame: request at 0 (120 bytes), attributes at 128 (160), VTCM pointer at 288 and size at 292, r16 to r27 at 296
        $k.Steps.Add(@{Op='allocframe';Bytes=352});for([int]$r=16;$r -le 26;$r+=2){$k.Store('store-d',$r,29,296+4*($r-16))}
        for([int]$n=0;$n -lt 4;$n++){$k.Load('load',20+$n,3,8+8*$n)}
        [PhoneWrapper]::Small($k,24,0);[PhoneWrapper]::Small($k,15,0);for([int]$o=0;$o -lt 64;$o+=4){$k.Store('store',15,23,$o)}
        [PhoneWrapper]::Stage($k,1)
        # HVX up; DCVS v2 off, performance mode, core target, least and most TURBO; HMX up. The context is the address of each call.
        for([int]$vote=0;$vote -lt 3;$vote++){
            for([int]$o=0;$o -lt 120;$o+=4){$k.Store('store',15,29,$o)}
            if($vote -eq 1){[PhoneWrapper]::Word($k,0,7);[PhoneWrapper]::Word($k,8,0x1000);[PhoneWrapper]::Word($k,16,1);[PhoneWrapper]::Word($k,20,0x060606)}
            else{[int]$kind=2;if($vote -eq 2){$kind=13};[PhoneWrapper]::Word($k,0,$kind);[PhoneWrapper]::Word($k,8,1)}
            [PhoneWrapper]::Vote($k)
        }
        $k.Store('store',24,23,16);[PhoneWrapper]::Stage($k,2)
        # fast memory and the matrix unit's context
        for([int]$o=128;$o -lt 296;$o+=4){$k.Store('store',15,29,$o)}
        $k.I('addi',0,29,128);[PhoneWrapper]::Import($k,'compute_resource_attr_init')
        $k.I('addi',0,29,128);$k.Imm(1,$vtcmBytes);if($pages){$k.Imm(2,4194304L)}else{[PhoneWrapper]::Small($k,2,0)};[PhoneWrapper]::Small($k,3,0);[PhoneWrapper]::Import($k,'compute_resource_attr_set_vtcm_param_v2')
        $k.I('addi',0,29,128);[PhoneWrapper]::Small($k,1,1);[PhoneWrapper]::Import($k,'compute_resource_attr_set_hmx_param')
        $k.I('addi',0,29,128);$k.Imm(1,100000);[PhoneWrapper]::Import($k,'compute_resource_acquire')
        $k.I('addi',17,0,0);$k.Store('store',17,23,20);[PhoneWrapper]::Small($k,15,0);[PhoneWrapper]::Same($k,17,15,'no_context')
        $k.I('addi',0,29,128);$k.I('addi',1,29,288);$k.I('addi',2,29,292);[PhoneWrapper]::Import($k,'compute_resource_attr_get_vtcm_ptr_v2')
        $k.Load('load',18,29,288);$k.Load('load',19,29,292);$k.Store('store',19,23,24);[PhoneWrapper]::Small($k,15,0);[PhoneWrapper]::Same($k,18,15,'release')
        $k.Imm(15,$vtcmBytes-1L);$k.R3('gtu',0,19,15);[PhoneWrapper]::Jump($k,'vtcm_ok');[PhoneWrapper]::Same($k,15,15,'release');[PhoneWrapper]::Mark($k,'vtcm_ok')
        [PhoneWrapper]::Stage($k,3);[PhoneWrapper]::Stage($k,4)
        # HVX, then HMX, for this thread
        [PhoneWrapper]::Small($k,0,1);[PhoneWrapper]::Import($k,'qurt_hvx_lock');$k.Store('store',0,23,28)
        $k.I('addi',0,17,0);[PhoneWrapper]::Import($k,'compute_resource_hmx_lock');$k.Store('store',0,23,32)
        [PhoneWrapper]::Small($k,15,0);[PhoneWrapper]::Same($k,0,15,'locked');[PhoneWrapper]::Same($k,15,15,'unlock_hvx');[PhoneWrapper]::Mark($k,'locked');[PhoneWrapper]::Stage($k,5)
        [int]$call=$k.Steps.Count;[PhoneWrapper]::Call($k)
        [PhoneWrapper]::Stage($k,6);$k.I('addi',0,17,0);[PhoneWrapper]::Import($k,'compute_resource_hmx_unlock');[PhoneWrapper]::Mark($k,'unlock_hvx');[PhoneWrapper]::Import($k,'qurt_hvx_unlock');[PhoneWrapper]::Stage($k,7)
        [PhoneWrapper]::Mark($k,'release');$k.I('addi',0,17,0);[PhoneWrapper]::Import($k,'compute_resource_release')
        [PhoneWrapper]::Mark($k,'no_context');for([int]$r=16;$r -le 26;$r+=2){$k.Load('load-d',$r,29,296+4*($r-16))};[PhoneWrapper]::Small($k,0,0);$k.Op('dealloc-return')
        [PhoneWrapper]::Aim($k,$call,[PhoneWrapper]::Length($catalog,$k,$call))
        return $k.Steps.ToArray()
    }
    # The wrapper as Kokoro's residual block uses it, with the label connected_job behind it: New-PowerMLResBlockRunSteps -Frames -Kernel -WrapperOnly.
    static [hashtable[]] Steps([HexagonCatalog, Hexagon]$catalog,[int]$frames,[int]$kernel){
        [int]$tiles=($frames+31) -shr 5;[long]$bytes=8192L*$tiles
        [hashtable[]]$before=[PhoneWrapper]::Before($catalog,[long[]]@(4L,$bytes,(98304L*$kernel),49152L,(6336L+5L*$bytes)),$tiles,[PhoneWrapper]::VtcmBytes($kernel),$false)
        [Collections.Generic.List[hashtable]]$all=[Collections.Generic.List[hashtable]]::new();$all.AddRange($before);$all.Add(@{Op='label';Name='connected_job'})
        return $all.ToArray()
    }
    # The entry for data that stays on the phone, in front of $steps: method 3 finds the buffers by the addresses in its config and leaves two clock readings in the output. Any other method goes to $steps.
    static [hashtable[]] Entry([HexagonCatalog, Hexagon]$catalog,[hashtable[]]$steps,[long]$outputBytes){
        [StepList, HexagonExecution]$k=[StepList, HexagonExecution]::new('entry')
        $k.Steps.Add(@{Op='hwticks';d=4})                                                                                                                # first, before anything else
        $k.Imm(6,0x03020100L);[PhoneWrapper]::Same($k,2,6,'resident_payload');[PhoneWrapper]::Small($k,6,0);[PhoneWrapper]::Same($k,6,6,'original_payload_entry')
        [PhoneWrapper]::Mark($k,'resident_payload');[PhoneWrapper]::Small($k,6,0);[PhoneWrapper]::Same($k,3,6,'resident_bad')
        $k.Load('load',6,3,4);[PhoneWrapper]::Small($k,7,19);$k.R3('gtu',0,6,7);[PhoneWrapper]::Jump($k,'resident_config')
        [PhoneWrapper]::Mark($k,'resident_bad');[PhoneWrapper]::Small($k,0,14);$k.Op('return')
        [PhoneWrapper]::Mark($k,'resident_config');$k.Load('load',6,3,0);[PhoneWrapper]::Small($k,7,0);[PhoneWrapper]::Same($k,6,7,'resident_bad')
        $k.Steps.Add(@{Op='allocframe';Bytes=64});$k.Store('store-d',4,29,40)
        # remote_arg takes eight bytes on the DSP
        [int[]]$to=[int[]]@(0,4,8,12,32,36);for([int]$n=0;$n -lt 6;$n++){$k.Load('load',7,3,4*$n);$k.Store('store',7,29,$to[$n])}
        for([int]$n=0;$n -lt 4;$n++){$k.Load('load',7,6,4+4*$n);$k.Store('store',7,29,16+4*$n)}
        $k.I('addi',3,29,0);$k.Imm(2,0x02040100L)
        [int]$call=$k.Steps.Count;[PhoneWrapper]::Call($k)
        # the body has given everything back; r0 stays as it is
        [PhoneWrapper]::Small($k,5,0);[PhoneWrapper]::Same($k,0,5,'resident_timing');$k.Op('dealloc-return')
        [PhoneWrapper]::Mark($k,'resident_timing');$k.Load('load',4,29,32);$k.Load('load',5,29,36);$k.Imm(6,$outputBytes);$k.R3('gtu',0,6,5);[PhoneWrapper]::Jump($k,'resident_return')
        $k.Load('load-d',6,29,40);$k.Store('store-d',6,4,64);$k.Steps.Add(@{Op='hwticks';d=6});$k.Store('store-d',6,4,72)
        [PhoneWrapper]::Mark($k,'resident_return');$k.Op('dealloc-return');[PhoneWrapper]::Mark($k,'original_payload_entry')
        [PhoneWrapper]::Aim($k,$call,[PhoneWrapper]::Length($catalog,$k,$call));$k.Steps.AddRange($steps)
        return $k.Steps.ToArray()
    }
    # All that stands in front of a job, with its sizes, and the job itself, whose hashtables stay the same ones: Get-LowBitFront.
    static [hashtable[]] Front([HexagonCatalog, Hexagon]$catalog,[hashtable[]]$job,[long]$inputBytes,[long]$weightBytes,[long]$parameterBytes,[long]$outputBytes,[long]$vtcmBytes){
        [Collections.Generic.List[hashtable]]$all=[Collections.Generic.List[hashtable]]::new()
        $all.AddRange([PhoneWrapper]::Before($catalog,[long[]]@(4L,$inputBytes,$weightBytes,$parameterBytes,$outputBytes),1,$vtcmBytes,$true));$all.AddRange($job)
        return [PhoneWrapper]::Entry($catalog,$all.ToArray(),$outputBytes)
    }
}
# A library of a front, which ends with its job, and the routines behind it.
class PhoneLibrary {
    [byte[]]$Bytes
    # how far each thread's start stands behind its add-pc
    [long[]]$Deltas
    [HexagonLibrary, Hexagon]$Library
    hidden static [HexagonLibrary, Hexagon] Build([HexagonCatalog, Hexagon]$catalog,[string]$file,[string]$symbol,[hashtable[]]$front,[HexagonStep[], Hexagon]$tail){
        [HexagonStep[], Hexagon]$first=[HexagonStep, Hexagon]::FromTables($catalog,$front);[HexagonStep[], Hexagon]$all=[HexagonStep[], Hexagon]::new($first.Length+$tail.Length);$first.CopyTo($all,0);$tail.CopyTo($all,$first.Length)
        return [HexagonLibrary, Hexagon]::Create($catalog,[HexagonTarget, Hexagon]::V73(),$file,$symbol,$all)
    }
    # $at: the add-pc steps of the job whose next two steps hold the distance to the label of the same place in $to. They are found in a first build and written for the second.
    # $multiplies: how often the matrix unit's weight word, { activation; weight.n = mxmem(r12,r13) }, stands in the library; its last byte becomes $weightByte
    # (weight.c 0xE2, ubit 0xE3, sbit 0xE4, sc 0xF0, sm 0xF1, from LLVM's HexagonDepInstrInfo.td). With 0 the library stays as it is built.
    static [PhoneLibrary] Create([HexagonCatalog, Hexagon]$catalog,[string]$name,[hashtable[]]$front,[hashtable[]]$job,[HexagonStep[], Hexagon]$tail,[int[]]$at,[string[]]$to,[int]$multiplies,[int]$weightByte){
        return [PhoneLibrary]::Named($catalog,'libbg_'+$name+'_skel.so','bg_'+$name+'_skel_handle_invoke',$front,$job,$tail,$at,$to,$multiplies,$weightByte)
    }
    # The same with the file's and the entry's whole names.
    static [PhoneLibrary] Named([HexagonCatalog, Hexagon]$catalog,[string]$file,[string]$symbol,[hashtable[]]$front,[hashtable[]]$job,[HexagonStep[], Hexagon]$tail,[int[]]$at,[string[]]$to,[int]$multiplies,[int]$weightByte){
        [PhoneLibrary]$made=[PhoneLibrary]::new();[int]$first=$front.Length-$job.Length
        for([int]$n=0;$n -lt $job.Length;$n++){if(![object]::ReferenceEquals($front[$first+$n],$job[$n])){throw [ArgumentException]::new('The front does not end with the job.')}}
        $made.Library=[PhoneLibrary]::Build($catalog,$file,$symbol,$front,$tail);$made.Deltas=[long[]]::new($at.Length)
        if($at.Length -ne 0){
            for([int]$n=0;$n -lt $at.Length;$n++){
                [long]$distance=$made.Library.Layout.Labels.get_Item($to[$n])-$made.Library.Layout.At[$first+$at[$n]];$made.Deltas[$n]=$distance
                [hashtable]$low=$front[$first+$at[$n]+1];[hashtable]$high=$front[$first+$at[$n]+2];$low['i']=$distance -band 65535L;$high['i']=($distance -shr 16) -band 65535L
            }
            $made.Library=[PhoneLibrary]::Build($catalog,$file,$symbol,$front,$tail)
            for([int]$n=0;$n -lt $at.Length;$n++){if($made.Library.Layout.Labels.get_Item($to[$n])-$made.Library.Layout.At[$first+$at[$n]] -ne $made.Deltas[$n]){throw [InvalidOperationException]::new('The layout moved.')}}
        }
        $made.Bytes=$made.Library.Bytes
        if($multiplies -gt 0){
            [int]$found=0;for([int]$b=0;$b+4 -le $made.Bytes.Length;$b+=4){if([BitConverter]::ToUInt32($made.Bytes,$b) -eq 0x920CEDE1u){$made.Bytes[$b]=[byte]$weightByte;$found++}}
            if($found -ne $multiplies){throw [InvalidOperationException]::new('The weight.n word stands '+$found.ToString()+' times, not '+$multiplies.ToString()+'.')}
        }
        return $made
    }
}
