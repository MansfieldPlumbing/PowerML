# One layer of Mage-Flow-Edit-Turbo for the phone test: where its weights are published, how they are scaled, and the hashes of all that is made from them.
@{
    # Microsoft's model, MIT license. Its own pages are gone; these public copies hold the same file, by its SHA-256. The first is the one this was made from.
    Published = @{
        Bytes = 8231536760
        Sha256 = '29C3726ECD64AFE149EEF28AF3E27B6B40DE52646BFD16757A37DA4B6FBCF288'
        Copies = @(
            @{ Repository = 'mage-flow-community/Mage-Flow-Edit-Turbo'; Revision = '66df6fa1aba5b40cd4120739134292eab9779da3'; File = 'transformer/diffusion_pytorch_model.safetensors' }
            @{ Repository = 'Comfy-Org/Mage-Flow'; Revision = '6ff68fbf3c667325e961d551691b246791d5eec0'; File = 'diffusion_models/mage_flow_edit_turbo_bf16.safetensors' }
        )
        # Bytes of that file, first and one past the last: transformer_blocks.6, without the two matrices (img_mod, txt_mod) that only make the step's scales
        Ranges = @(
            @{ From = 5497146488; To = 5799217272; Sha256 = 'A1910026EB390CF606947B77998F9D6F69797A8832ED3AD218641B479C0533E0' }
            @{ From = 5912500344; To = 6063526008; Sha256 = 'A4787F43B2C040BAAAFC8366CA965B20FABF9C4478CDBC1484AD3A74575A5DA8' }
        )
    }
    # Each matrix of transformer_blocks.6, in the order it has in weights.bin. Weight and Bias: where they start in the published file (bfloat16, outputs by inputs).
    # Sx and Sy: what one step of its inputs and of its outputs is worth, from the largest values seen over 4 pictures. Pairs: see MageWeights.ps1.
    Matrices = @(
        @{ Name = 'attn.add_q_proj'; Weight = 5516033144; Bias = 5516027000; Inputs = 3072; Outputs = 3072; Pairs = $true; Sx = 0.02151812669446275; Sy = 0.016027668206609592 }
        @{ Name = 'attn.add_k_proj'; Weight = 5497152632; Bias = 5497146488; Inputs = 3072; Outputs = 3072; Pairs = $true; Sx = 0.02151812669446275; Sy = 0.03666549125203616 }
        @{ Name = 'attn.add_v_proj'; Weight = 5534913656; Bias = 5534907512; Inputs = 3072; Outputs = 3072; Pairs = $false; Sx = 0.02151812669446275; Sy = 0.015181228479831319 }
        @{ Name = 'attn.to_q'; Weight = 5610436728; Bias = 5610430584; Inputs = 3072; Outputs = 3072; Pairs = $true; Sx = 0.0014189630132913772; Sy = 0.011321365347597478 }
        @{ Name = 'attn.to_k'; Weight = 5572675704; Bias = 5572669560; Inputs = 3072; Outputs = 3072; Pairs = $true; Sx = 0.0014189630132913772; Sy = 0.007381026504073744 }
        @{ Name = 'attn.to_v'; Weight = 5629317240; Bias = 5629311096; Inputs = 3072; Outputs = 3072; Pairs = $false; Sx = 0.0014189630132913772; Sy = 0.015181228479831319 }
        @{ Name = 'attn.to_add_out'; Weight = 5553795192; Bias = 5553789048; Inputs = 3072; Outputs = 3072; Pairs = $false; Sx = 0.015181228479831319; Sy = 0.005034842744215431 }
        @{ Name = 'txt_mlp.net.0.proj'; Weight = 5912524920; Bias = 5912500344; Inputs = 3072; Outputs = 12288; Pairs = $false; Sx = 0.009470836110746186; Sy = 0.0078125 }
        @{ Name = 'txt_mlp.net.2'; Weight = 5988028536; Bias = 5988022392; Inputs = 12288; Outputs = 3072; Pairs = $false; Sx = 0.00390625; Sy = 0.00809159958319286 }
        @{ Name = 'attn.to_out.0'; Weight = 5591556216; Bias = 5591550072; Inputs = 3072; Outputs = 3072; Pairs = $false; Sx = 0.015181228479831319; Sy = 0.006152340536839059 }
        @{ Name = 'img_mlp.net.0.proj'; Weight = 5648216184; Bias = 5648191608; Inputs = 3072; Outputs = 12288; Pairs = $false; Sx = 0.0002675765048276262; Sy = 0.001953125 }
        @{ Name = 'img_mlp.net.2'; Weight = 5723719800; Bias = 5723713656; Inputs = 12288; Outputs = 3072; Pairs = $false; Sx = 0.0009765625; Sy = 0.016921162114143518 }
    )
    # What one step of the queries and of the keys is worth after their norm, for each of the 24 heads
    HeadSteps = @{
        Queries = @(0.0003839031560346484, 0.0004151604662183672, 0.0003085163189098239, 0.0003393817460164428, 0.00030863983556628227, 0.0002980851859319955, 0.0002902322157751769, 0.0003881960001308471, 0.00028740905690938234, 0.00034889031667262316, 0.0004020023625344038, 0.0002982112637255341, 0.0003549280809238553, 0.00034751990460790694, 0.000296525628073141, 0.00039973374805413187, 0.00038007678813301027, 0.0002919058606494218, 0.00028751761419698596, 0.00036705375532619655, 0.00033736281329765916, 0.0003006221086252481, 0.00038576603401452303, 0.0003295589704066515)
        Keys = @(0.00043353179353289306, 0.00034778614644892514, 0.000477882829727605, 0.0004532056045718491, 0.0005163580062799156, 0.0004418058961164206, 0.00045117258559912443, 0.000553908001165837, 0.00052700872765854, 0.00045400788076221943, 0.0003009864885825664, 0.0004925581743009388, 0.0006009958451613784, 0.00024556941934861243, 0.00047299807192757726, 0.00044028268894180655, 0.00037544130464084446, 0.00046912021934986115, 0.0004032897704746574, 0.00048218161100521684, 0.00043738572276197374, 0.0005664080963470042, 0.0003697620122693479, 0.000531286234036088)
    }
    # The norms of queries and keys: where their 128 gains start
    Norms = @(
        @{ Name = 'attn.norm_added_q'; Gains = 5553788280; Steps = 'Queries' }
        @{ Name = 'attn.norm_added_k'; Gains = 5553788024; Steps = 'Keys' }
        @{ Name = 'attn.norm_q'; Gains = 5553788792; Steps = 'Queries' }
        @{ Name = 'attn.norm_k'; Gains = 5553788536; Steps = 'Keys' }
    )
    # layer.br, unpacked: its parts in order, in bytes
    Parts = @{ Spread = 24576; Records = 2519040; Steps = 3182592; Ratios = 23040; Norms = 4608; Answer = 13824 }
    # The program: sizes in bytes, the routines its steps name by number, and the lists of steps for one thread and for six
    Program = @{
        Given = 237375488; Records = 2519040; More = 65536; Room = 45613056; Fast = 7864320; Answer = 7077888; Count = 22956
        Routines = @('copy', 'wait', 'tell', 'mark', 'copyvectors', 'widenorm', 'b96x1h2s8=96:1:2:16384:line:1:1:0', 'joinbytes', 'rmsnorm', 'b96x1h2s16=96:1:2:32768:line:1:1:0', 'rotate', 'transpose', 'liveweights', 'livetables', 'm4x1h2s36=4:1:2:73728:line:1:1:0', 'joinscale', 'softmaxdown0', 'sharenumbers', 'm36x1h2s8=36:1:2:16384:line:1:1:0', 'partadd', 'geluscaled', 'b384x1h2s12=384:1:2:24576:line:1:1:0', 'scaleadd')
        One = @(@{ At = 239894528; Steps = 22964 })
        Six = @(@{ At = 240629376; Steps = 17539 }, @{ At = 241190624; Steps = 10226 }, @{ At = 241517856; Steps = 10089 }, @{ At = 241840704; Steps = 14075 }, @{ At = 242291104; Steps = 13000 }, @{ At = 242707104; Steps = 11542 })
        Layers = @('records', 'txt norm, Q K V', 'img norm, Q K V', 'attention', 'txt out, norm, wide half', 'txt narrow half', 'img out, norm, wide half', 'img narrow half')
    }
    # The PSC commit that the libraries were last built with. Any later one that gives the same hashes will do.
    Psc = '1a1046d5e910bafa2da52fbc15599763b6a90bc3'
    # Every file that is made, by SHA-256. The phone results in results/ came from the libraries before PSC's StepRunner; these ones give the same answer in the simulator and have not run on a phone yet.
    Hashes = @{
        'weights.bin' = '4AFC84623A2C121A297E62B2B667FB66FD7A553221336A3A899281A19392B1EF'
        'one/libkokoro_generator_tail_skel.so' = '51C78A0DEC444C0604378062C59DA0F0E9286BF0F5DA616976AA3385C54868D1'
        'six/libkokoro_generator_tail_skel.so' = '2879CCD3EB1CAC45515A47969314FDA78A8FA2C9A68C04464BC985071EECED2F'
    }
    # The layer's answer: 7,077,888 bytes, 16-bit numbers in 3,456 tiles of 2,048 bytes. layer.br has the first 4 bytes of each tile's SHA-256, to say where a wrong answer differs.
    Answer = '60E9FEC0B1D71A64F22A413AF8D52110D69A64C67AD83684651E25D6FF61CFF2'
}
