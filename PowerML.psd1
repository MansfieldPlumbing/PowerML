# What Kokoro, the speech model, is made of. PowerML.ps1 reads this file, and every resource is checked against its digest when it is opened.
# Status is Production (the default, Preferred), Candidate (can be chosen, not the default) or Reference (kept to compare against).
# Open says what is still unqualified. Nothing here is a default because it is newer.
@{
    Schema = 'Kokoroku/1'
    # Where resources marked Assets live, beside this checkout. -Assets or POWERML_ASSETS (or the older KOKOROKU_ASSETS) names another place.
    Assets = 'Kokoroku-Heart-release-assets'

    # One choice for every stage.
    Compositions = @{
        Shipping = @{ Pronunciation = 'Shipping'; Timing = 'Shipping'; Pitch = 'Shipping'; Field = 'Shipping'; Voice = 'Heart'; Generator = 'Cpu'; Gestures = 'None' }
        Baseline = @{ Pronunciation = 'Readings'; Timing = 'Context'; Pitch = 'Steady'; Field = 'Split'; Voice = 'Heart'; Generator = 'Cpu'; Gestures = 'None' }
        Stock = @{ Pronunciation = 'Shipping'; Timing = 'Stock'; Pitch = 'Stock'; Field = 'Stock'; Voice = 'Heart'; Generator = 'Cpu'; Gestures = 'None' }
        Preferred = @{ Pronunciation = 'Objects'; Timing = 'Context'; Pitch = 'Learned'; Field = 'Streaming'; Voice = 'Heart'; Generator = 'Cpu'; Gestures = 'Laughs' }
    }

    Stages = @{
        Pronunciation = @{
            Shipping = @{ Status = 'Reference'; Needs = @('Package')
                About = 'The released phonemizer.'
                Open = 'Says "said" as "side" and other dictionary errors' }
            Readings = @{ Status = 'Candidate'; Needs = @('Package')
                About = 'Retained readings and 237 corrected words over Shipping. Better on every set measured, with named regressions. student/HeartPronunciationCandidate.md'
                Open = 'Not the default until chosen' }
            Objects = @{ Status = 'Production'; Needs = @('Package', 'WordPartsKernel', 'SpellerKernel', 'NameBook', 'PassageClues', 'WordPieces', 'WordStress', 'ShortForms', 'LearnerKernel', 'ReadingRules', 'WordCorrections', 'WordFrames')
                About = 'Readings with corrected words, then names, words as objects, words from their parts or by learned rules, and numbers by their role. student/WordParts.md, student/Learning.md'
                Open = 'The layers were each checked alone, not together on a sealed set. Slower: plain PowerShell' }
        }
        Timing = @{
            Shipping = @{ Status = 'Reference'; Needs = @('Package')
                About = 'Released duration table.'
                Open = '' }
            Context = @{ Status = 'Production'; Needs = @('Package')
                About = 'Durations from phrase context. student/HeartTimingCandidate.md'
                Open = 'Chosen by ear. It did not meet the bar on its sealed set' }
            Composition = @{ Status = 'Candidate'; Needs = @('Package')
                About = 'First timing candidate.'
                Open = 'Pauses after short openings are too long' }
            Compact = @{ Status = 'Candidate'; Needs = @('Package')
                About = 'Composition in fewer numbers.'
                Open = 'As Composition' }
            Stock = @{ Status = 'Reference'; Needs = @('StockCheckpoint', 'StockConfig', 'StockList', 'StockKernel')
                About = 'Durations of the original model, whole, in PowerShell.'
                Open = 'Slow. Follows the chosen pack, and Heart for any other voice' }
        }
        Pitch = @{
            Shipping = @{ Status = 'Reference'; Needs = @('Package')
                About = 'Pitch as acquired.'
                Open = 'Its jitter is heard as flutter' }
            Steady = @{ Status = 'Candidate'; Needs = @('Package')
                About = 'The same curve without its tick-to-tick jitter. The ear heard no flutter in two blind clips.'
                Open = '3 to 6 semitones from stock on six sentences' }
            Learned = @{ Status = 'Production'; Needs = @('Package', 'MelodyKernel', 'CurvesKernel', 'Melody', 'VoiceRules', 'EnergyDips', 'WordLeans', 'LoneReplies', 'QuestionEndings'); Range = 1.0; Accents = 1.0
                About = 'Pitch and energy from the contexts of each word, learned from how the original Heart reads. Needs Pronunciation Objects.'
                Open = 'Heard and liked with its breaths. Its range is narrower than hers' }
            Californian = @{ Status = 'Candidate'; Needs = @('Package', 'MelodyKernel', 'CurvesKernel', 'Melody', 'VoiceRules', 'EnergyDips', 'WordLeans', 'LoneReplies', 'QuestionEndings'); Range = 1.0; Accents = 1.0
                About = 'As Learned, and questions end the way a listener heard as a Californian accent: up early, level, and the last sound held.'
                Open = 'One listener, two questions. Not checked against speakers from there' }
            Lively = @{ Status = 'Candidate'; Needs = @('Package', 'MelodyKernel', 'CurvesKernel', 'Melody', 'VoiceRules', 'EnergyDips'); Range = 1.3
                About = 'As Learned, with as wide a range as hers.'
                Open = 'Sounds the same as Learned to the ear so far' }
            Stock = @{ Status = 'Reference'; Needs = @('StockCheckpoint', 'StockConfig', 'StockList', 'StockKernel')
                About = 'Pitch and energy of the original model for whatever timing it is given.'
                Open = 'As Timing Stock' }
        }
        Field = @{
            Shipping = @{ Status = 'Reference'; Needs = @('Package')
                About = 'Field step of the released package.'
                Open = '68% off the original decoder, and the largest difference from stock Heart' }
            Split = @{ Status = 'Candidate'; Needs = @('Package')
                About = 'The Shipping sum to 0.000006, with each product done as often as its inputs change.'
                Open = 'As Shipping' }
            Fidelity = @{ Status = 'Candidate'; Needs = @('Package', 'SmallDecoderKernel', 'TextKernel', 'DecoderFidelity')
                About = 'Small decoder, 22.5% off the original on kept-apart sentences. student/SmallDecoder.md'
                Open = 'Judged by ear on Heart only' }
            Balanced = @{ Status = 'Candidate'; Needs = @('Package', 'SmallDecoderKernel', 'TextKernel', 'DecoderBalanced')
                About = 'Small decoder, 35.3% off. Preferred by ear for its size.'
                Open = 'Judged by ear on Heart only' }
            Streaming = @{ Status = 'Production'; Needs = @('Package', 'SmallDecoderKernel', 'TextKernel', 'DecoderBalanced', 'DecoderLevels')
                About = 'Balanced with levels that never move and a text encoder that looks 16 sounds ahead, so nothing in it waits for an end. Preferred by ear with Balanced: no difference on three lines of 4 to 9 seconds, and four of one to three words sound fine. docs/results/front-end-stream-20261221.md'
                Open = 'A line of a word or two spoken alone comes out about 1.5 dB quieter than Balanced' }
            Economy = @{ Status = 'Candidate'; Needs = @('Package', 'SmallDecoderKernel', 'TextKernel', 'DecoderEconomy')
                About = 'Small decoder, 50.3% off.'
                Open = 'Weaker articulation by ear' }
            Reference = @{ Status = 'Reference'; Needs = @('Package', 'SmallDecoderKernel', 'TextKernel', 'DecoderReference')
                About = 'Every weight of the original decoder, to compare against. 127 MB.'
                Open = 'Its text encoder is the compact one' }
            Stock = @{ Status = 'Reference'; Needs = @('StockCheckpoint', 'StockConfig', 'StockList', 'StockKernel')
                About = 'The original text encoder and decoder for whatever timing, pitch and energy they are given.'
                Open = 'As Timing Stock' }
        }
        Generator = @{
            Cpu = @{ Status = 'Production'; Needs = @('Package')
                About = 'Kokoro generator, whole, through PSC kernels.'
                Open = 'Agrees with PyTorch to 40 dB with the same noise. The rest has not been traced' }
        }
        Gestures = @{
            None = @{ Status = 'Production'; Needs = @()
                About = '"lol" is read as a word.'
                Open = '' }
            Laughs = @{ Status = 'Production'; Needs = @('LaughShort', 'LaughLong')
                About = '"lol" at the edge of a clause is a laugh. student/WordParts.md'
                Open = 'Two fixed laughs. The rule is hand-written' }
        }
    }

    # A voice is the acoustic half of a Kokoro voice. Pronunciation, timing, pitch and energy stay Heart's for all of them.
    Voices = @{
        Heart = @{ Form = 'Package'; Status = 'Production'; About = 'Kokoro af_heart, 510 rows'; Open = '' }
        HeartRecovered = @{ Form = 'Row'; Resource = 'HeartRecovered'; Status = 'Candidate'; About = 'One row found from recordings with the real pack hidden'; Open = 'Found with stock timing given. Not tried on long sentences or human recordings' }
        MichaelRecovered = @{ Form = 'Row'; Resource = 'MichaelRecovered'; Status = 'Candidate'; About = 'As HeartRecovered, for am_michael'; Open = 'As HeartRecovered' }
    }
    # The original packs of Kokoro 82M v1.0 (Apache-2.0), revision f3ff3571791e39611d31c381e3a41a3af07b4987. Each is a voice by its file name.
    VoicePacks = @{
        Folder = 'consolidation/voices/packs'; Status = 'Reference'; Open = 'With Heart''s timing and pitch, so not the stock speaker''s delivery'
        # Middle pitch against Heart's 194.3 Hz, on five sentences said by the original: Emma 182.5, Adam 113.1. A voice not here speaks at Heart's height.
        Height = @{ bf_emma = 0.939; am_adam = 0.582 }
        # The voices to choose from besides Heart, one entry each. Height is as above. GainDb is a volume trim for the phone's sound. Only an
        # entry with Heard and with its own Levels is offered to anyone: Heard says who accepted the voice by ear, when, and on what.
        # How to add one: student/Voices.md
        Calibrated = @{
            af_alloy = @{ Label = 'Alloy'; Height = 0.717; GainDb = 0.0
                Open = 'Scott, 2026-12-24, of a PC clip with the steady level set: "way way better". Not offered until a phone run sounds the same: then this becomes Heard. Heart''s timing and melody at Alloy''s height' }
            af_aoede = @{ Label = 'Aoede'; Height = 0.896; GainDb = 0.0; Open = 'Not heard' }
            af_bella = @{ Label = 'Bella'; Height = 1.031; GainDb = 0.0; Open = 'Not heard' }
            af_nicole = @{ Label = 'Nicole'; Height = 0.779; GainDb = 0.0; Open = 'Not heard' }
            af_nova = @{ Label = 'Nova'; Height = 0.78; GainDb = 0.0; Open = 'Not heard' }
            af_sky = @{ Label = 'Sky'; Height = 0.783; GainDb = 0.0; Open = 'Not heard' }
            am_puck = @{ Label = 'Puck'; Height = 0.548; GainDb = 0.0; Open = 'Not heard' }
            bf_emma = @{ Label = 'Emma'; Height = 0.939; GainDb = 0.0; Open = 'Not heard' }
            bm_lewis = @{ Label = 'Lewis'; Height = 0.517; GainDb = 0.0; Open = 'Not heard' }
            hf_alpha = @{ Label = 'Alpha'; Height = 1.023; GainDb = 0.0; Open = 'Not heard' }
            zf_xiaoxiao = @{ Label = 'Xiaoxiao'; Height = 1.167; GainDb = 0.0; Open = 'Not heard' }
            zm_yunxi = @{ Label = 'Yunxi'; Height = 0.761; GainDb = 0.0; Open = 'Not heard' }
        }
        # The generator's levels for a voice: the log variance and then the mean, in deviations, of each of its 9,216 channels, in the phone's
        # units, over five long passages with row 120 (3,968 ticks). These two have files of their own.
        Levels = @{
            Heart = 'DFE7BA6CDB9ECCD67DC03E2A6BCE47618A19DCAFA52C69493A378C11655334C4'
            af_alloy = '229E9F735AA66D61D37A4A936BD1218524B4CCF893755F13E621C79E3BCDC3E1'
        }
        # The other packs' levels, one after another in student/voice-levels/packs.f32, each as long as one of the two above. Made at the height
        # the voice had on 2026-12-25: a voice given another Height needs its row made again. That is still to do for the ten whose Height came
        # after that: af_aoede, af_bella, af_nicole, af_nova, af_sky, am_puck, bm_lewis, hf_alpha, zf_xiaoxiao and zm_yunxi.
        LevelRows = @(
            'af_aoede', 'af_bella', 'af_jessica', 'af_kore', 'af_nicole', 'af_nova', 'af_river', 'af_sarah', 'af_sky', 'am_adam',
            'am_echo', 'am_eric', 'am_fenrir', 'am_liam', 'am_michael', 'am_onyx', 'am_puck', 'am_santa', 'bf_alice', 'bf_emma',
            'bf_isabella', 'bf_lily', 'bm_daniel', 'bm_fable', 'bm_george', 'bm_lewis', 'ef_dora', 'em_alex', 'em_santa',
            'ff_siwis', 'hf_alpha', 'hf_beta', 'hm_omega', 'hm_psi', 'if_sara', 'im_nicola', 'jf_alpha', 'jf_gongitsune',
            'jf_nezumi', 'jf_tebukuro', 'jm_kumo', 'pf_dora', 'pm_alex', 'pm_santa', 'zf_xiaobei', 'zf_xiaoni', 'zf_xiaoxiao',
            'zf_xiaoyi', 'zm_yunjian', 'zm_yunxi', 'zm_yunxia', 'zm_yunyang'
        )
        SHA256 = @{
            af_alloy = '6D877149DD8B348FBAD12E5845B7E43D975390E9F3B68A811D1D86168BEF5AA3'
            af_aoede = 'C03BD1A4C3716C2D8EAA3D50022F62D5C31CFBD6E15933A00B17FEFE13841CC4'
            af_bella = '8CB64E02FCC8DE0327A8E13817E49C76C945ECF0052CEAC97D3081480E8E48D6'
            af_heart = '0AB5709B8FFAB19BFD849CD11D98F75B60AF7733253AD0D67B12382A102CB4FF'
            af_jessica = 'CDFDCCB8CC975AA34EE6B89642963B0064237675DE0E41A30AE64CC958DD4E87'
            af_kore = '8BFBC512321C3DB49DFF984AC675FA5AC7EAED5A96CC31104D3A9080E179D69D'
            af_nicole = 'C5561808BCF5250FE8C5F5DE32CAF2D94F27E57E95BEFDB098C5C85991D4C5DA'
            af_nova = 'E0233676DDC21908C37A1F102F6B88A59E4E5C1BD764983616EB9EDA629DBCD2'
            af_river = 'E149459BD9C084416B74756B9BD3418256A8B839088ABB07D463730C369DAB8F'
            af_sarah = '49BD364EA3BE9EB3E9685E8F9A15448C4883112A7C0FF7AB139FA4088B08CEF9'
            af_sky = 'C799548AED06E0CB0D655A85A01B48E7F10484D71663F9A3045A5B9362E8512C'
            am_adam = 'CED7E284ABA12472891BE1DA3AB34DB84CC05CC02B5889535796DBF2D8B0CB34'
            am_echo = '8BCFDC852BC985FB45C396C561E571FFB9183930071F962F1B50DF5C97B161E8'
            am_eric = 'ADA66F0EEFFF34EC921B1D7474D7AC8BEC00CD863C170F1C534916E9B8212AAE'
            am_fenrir = '98E507ECA1DB08230AE3B6232D59C10AEC9630022D19ACCAC4F5D12FCEC3C37A'
            am_liam = 'C82550757DDB31308B97F30040DDA8C2D609A9E2DE6135848D0A948368138518'
            am_michael = '9A443B79A4B22489A5B0AB7C651A0BCD1A30BEF675C28333F06971ABBD47BD37'
            am_onyx = 'E8452BE16CD0F6DA7B4579EAF7B1E4506E92524882053D86D72B96B9A7FED584'
            am_puck = 'DD1D8973F4CE4B7D8AE407C77A435F485DABC052081B80EA75C4F30B84F36223'
            am_santa = '7F2F7582FA2B1F160E90AAFE6D0B442A685E773608B6667E545D743B073E97A7'
            bf_alice = 'D292651B6AF6C0D81705C2580DCB4463FCCC0FF7B8D618A471DBB4E45655B3F3'
            bf_emma = 'D0A423DEABF4A52B4F49318C51742C54E21BB89BBBE9A12141E7758DDB5DA701'
            bf_isabella = 'CDD4C37003805104D1D08FB1E05855C8FB2C68DE24CA6E71F264A30AAA59EEFD'
            bf_lily = '6E09C2E481E2D53004D7E5AE7D3A325369E130A6F45C35A6002DE75084BE9285'
            bm_daniel = 'FC3FCE4E9C12ED4DBC8FA9680CFE51EE190A96444CE7C3AD647549A30823FC5D'
            bm_fable = 'D44935F3135257A9064DF99F007FC1342FF1AA767552B4A4FA4C3B2E6E59079C'
            bm_george = 'F1BC812213DC59774769E5C80004B13EEB79BD78130B11B2D7F934542DAB811B'
            bm_lewis = 'B5204750DCBA01029D2AC9CEC17AEC3B20A6D64073C579D694A23CB40EFFBD0E'
            ef_dora = 'D9D69B0F8A2B87A345F269D89639F89DFBD1A6C9DA0C498AE36DD34AFCF35530'
            em_alex = '5EAC53F767C3F31A081918BA531969AEA850BED18FE56419B804D642C6973431'
            em_santa = 'AA8620CB96CEC705823EFCA0D956A63E158E09AD41ACA934D354B7F0778F63CB'
            ff_siwis = '8073BF2D2C4B9543A90F2F0FD2144DE4ED157E2D4B79DDEB0D5123066171FBC9'
            hf_alpha = '06906FE05746D13A79C5C01E21FD7233B05027221A933C9ADA650F5AAFC8F044'
            hf_beta = '63C0A1A6272E98D43F4511BBA40E30DD9C8CEAF5F39AF869509B9F51A71C503E'
            hm_omega = 'B55F02A8E8483FFFE0AFA566E7D22ED8013ACF47AD4F6BBEE2795A840155703E'
            hm_psi = '2F0F055CEA4F1083F4EF127ECE48D71606347F6557DBB961C0CA5740A2DA485B'
            if_sara = '6C0B253B955FE32F1A1A86006AEBE83D050EA95AFD0E7BE15182F087DEEDBF55'
            im_nicola = '234ED06648649F9BD874B37508EA17560B9C993EF85B4DDB3E3A71E062BD2C12'
            jf_alpha = '1BF4C9DC69E45EE46183B071F4DB766349AAC5592ACBCFEAF051018048A5D787'
            jf_gongitsune = '1B171917F18F351E65F2BF9657700CD6BFEC4E65589C297525B9CF3C20105770'
            jf_nezumi = 'D83F007A7F01783B77014561A7D493D327A0210E143440E91C9B697590D27661'
            jf_tebukuro = '0D6917904438AEC85F73A6FA1F7AC2BE6481AAE47C697834936930A91796C576'
            jm_kumo = '98340AFD68B1CEE84FE0CD95528CFA6D4B39E416AA75A9DF64049D52C8B55896'
            pf_dora = '07E4FF987C5D5A8C3995EFD15CC4F0DB7C4C15E881B198D8AB7F67ECF51F5EB7'
            pm_alex = 'CF0BA8C573C2480FC54123683A35CF1E2AE130428E441EB91F9149BDB188A526'
            pm_santa = 'D42103169C5C872ABBAFB9129133AF7E942BB9D272C3CC3B95C203E7D7198C29'
            zf_xiaobei = '9B76BE63DAB4F4F96962030ACC0126A9AEE9728608FBBE115E2B58A2BD504DF6'
            zf_xiaoni = '95B49F169BF1640F4F43C25E13DAA39F7B98D15D00823E83EF5C14B3CED59E49'
            zf_xiaoxiao = 'CFAF6F2DED1EE56F1FF94FCD2B0E6CDF32E5B794BDC05B44E7439D44AEF5887C'
            zf_xiaoyi = 'B5235DBAEEF85A4C613BF78AF9A88FF63C25BAC5F26BA77E36186D8B7EBF05E2'
            zm_yunjian = '76CBF8BAD35901D011D9628A2FDCEB7B4F1F127E7A3269CB393B3941EB7FC417'
            zm_yunxi = 'DBE6E1CE7C3DBAF2F5667432947B638B1C6831CCBE154C4610DBCC44F431E27B'
            zm_yunxia = 'BB2B03B08E84D64E1214440CE3B624987FAC177F2EEB5BAB8571799A3D980ACD'
            zm_yunyang = '5238AC22E0C7F8B6CDD2EDDD6E444B8A700B73C4674D9A047D59A94FF96379A2'
        }
    }

    # Kind is Observation, Relationship, Voice, Machinery, Realization or Investigation. Pack is what Build-PowerML.ps1 puts in
    # the assembly beside the released package. Everything else is found beside the packed pair, voice packs included.
    Resources = @{
        Package = @{ In = 'Assets'; File = 'heart-baseline/package/Kokoroku.dll'; Kind = 'Realization'; SHA256 = '16DE4727CE313AC1019B68DE71E72E9D1BC0CC427403488FBA5F8AADB41E3A50'
            Source = 'Released Heart package: phonemizer, tables, timing tables, readings and the CPU generator of Kokoro 82M v1.0 (Apache-2.0)'
            Producer = 'student/percepts/Build-HeartPercepts.ps1' }
        WordPartsKernel = @{ Pack = $true; In = 'Assets'; File = 'word-parts/build/StudentWordParts-tables.dll'; Kind = 'Realization'; SHA256 = 'CC938C8FCAF566A5B9D524C265B12812CFD634A9959689597E5CD0E9127B31F5'
            Source = 'StudentWordParts in PowerML.ps1, compiled by PSC'
            Producer = 'student/Build-StudentAcousticField.ps1' }
        LearnerKernel = @{ Pack = $true; In = 'Assets'; File = 'front-end-ratchet/build/StudentLearner.dll'; Kind = 'Realization'; SHA256 = '69CAE3A53E3BFC2ED1517F321382DFFE7D35801C1C49E83E0F8D71D484E4C437'
            Source = 'StudentRule and StudentLearner in PowerML.ps1, compiled by PSC'
            Producer = 'student/Build-StudentAcousticField.ps1' }
        SmallDecoderKernel = @{ Pack = $true; In = 'Assets'; File = 'front-end-speed/build/StudentSmallDecoder.dll'; Kind = 'Realization'; SHA256 = 'C9C256FB0913207C6B877AFFB7A49AD0A6D50E2964A5305DD0A4C3A16276F8D7'
            Source = 'StudentSmallDecoder in PowerML.ps1, compiled by PSC'
            Producer = 'student/Build-StudentAcousticField.ps1' }
        TextKernel = @{ Pack = $true; In = 'Assets'; File = 'front-end-speed/build/StudentTextOperation.dll'; Kind = 'Realization'; SHA256 = '9D317025040B0C67A9BE9CB78BCB21F0346338DBB50CBB835E53CE35DA24B9BC'
            Source = 'StudentTextOperation in PowerML.ps1, compiled by PSC'
            Producer = 'student/Build-StudentAcousticField.ps1' }
        DecoderFidelity = @{ In = 'Assets'; File = 'small-decoder/HeartDecoderFidelity.bin'; Kind = 'Machinery'; SHA256 = '441987B791F00F61B125E7CF81032AE22D96DE8B83DDA02395FF1508039388B3'
            Source = 'Narrowed copy of the original decoder, fitted to its output on 46 sentences, with the compact text encoder'
            Producer = 'Assets small-decoder/scripts' }
        DecoderBalanced = @{ Pack = $true; In = 'Assets'; File = 'small-decoder/HeartDecoderBalanced.bin'; Kind = 'Machinery'; SHA256 = 'B8E03B3D88475F5CFBEAEA9B54A35036E6387847CE200B540F6536173CFFD97A'
            Source = 'As Fidelity, narrower'
            Producer = 'Assets small-decoder/scripts' }
        DecoderLevels = @{ Pack = $true; In = 'Assets'; File = 'small-decoder/HeartDecoderLevels.bin'; Kind = 'Machinery'; SHA256 = 'B81A423F6C66BF158EEF5DAFBCB53290659DED27E35DB0AAFB738F97416B1E1F'
            Source = 'Averages and spreads of Balanced over 110 random passages of public domain novels in the NLTK Gutenberg selection'
            Producer = 'student/Measure-DecoderLevels.ps1' }
        DecoderEconomy = @{ In = 'Assets'; File = 'small-decoder/HeartDecoderEconomy.bin'; Kind = 'Machinery'; SHA256 = '8D1A9D631AE3BEE852BD3E6598E4905B45FB172107A1E904A4B8424BE1C0DCAE'
            Source = 'As Balanced, narrower'
            Producer = 'Assets small-decoder/scripts' }
        DecoderReference = @{ In = 'Assets'; File = 'small-decoder/HeartDecoderReference.bin'; Kind = 'Machinery'; SHA256 = 'CEFF874FDAE9B46549974F30E1B6E2079D31A2C212005E6B6A93495E228CB357'
            Source = 'Every weight of the original decoder, with the compact text encoder'
            Producer = 'Assets small-decoder/scripts' }
        NameBook = @{ Pack = $true; In = 'Repository'; File = 'student/names.txt'; Kind = 'Relationship'; SHA256 = 'ECA500BBC3828EE2B1A8654B391A7B7EEE7482E5E40FF07625B404FA7173A70A'
            Source = 'Moby word lists, public domain. A star marks a name that is also an ordinary word'
            Producer = 'student/Read-NameBook.ps1' }
        SpellerKernel = @{ Pack = $true; In = 'Assets'; File = 'front-end-speed/build/StudentSpeller.dll'; Kind = 'Realization'; SHA256 = 'E9D8E980BABD73D832C96C08474A7B8F59AF3FED09CFF15C9DD6B34D2AAFE526'
            Source = 'StudentSpelling and StudentSpeller in PowerML.ps1, compiled by PSC'
            Producer = 'student/Build-StudentAcousticField.ps1' }
        CurvesKernel = @{ Pack = $true; In = 'Assets'; File = 'front-end-speed/build/StudentCurves.dll'; Kind = 'Realization'; SHA256 = '6CC120B2DAAC675792CC635731386A56704CFB4393EECBC1423C94F6AC492494'
            Source = 'StudentCurves in PowerML.ps1, compiled by PSC'
            Producer = 'student/Build-StudentAcousticField.ps1' }
        MelodyKernel = @{ Pack = $true; In = 'Assets'; File = 'front-end-speed/build/StudentMelody.dll'; Kind = 'Realization'; SHA256 = '7D273587658B2F5CF403809ED24B0638C16CF9D86DAAD3E801D0D48C7D7322D0'
            Source = 'StudentMelody in PowerML.ps1, compiled by PSC'
            Producer = 'student/Build-StudentAcousticField.ps1' }
        Melody = @{ Pack = $true; In = 'Repository'; File = 'student/melody/heart.bin'; Kind = 'Relationship'; SHA256 = 'B1F87FD5C65C27EA33408E429101FACA57B47A897DD1E6AA57FB97F7C82C9473'
            Source = 'Decision trees fitted to the original Heart reading stretches of 14 novels. See student/ContextTypes.md' }
        ContextTypes = @{ Pack = $true; In = 'Repository'; File = 'student/context-types.txt'; Kind = 'Relationship'; SHA256 = 'CCAE398B0147B616957F2901ED3B4CB5E1620DD5C10BC6CE129BC336BDA7157D'
            Source = 'Small words from the Helsinki Prosody Corpus (CC BY 4.0), reporting verbs counted in the Project Dialogism Novel Corpus' }
        CommaRules = @{ Pack = $true; In = 'Repository'; File = 'student/comma-rules.txt'; Kind = 'Relationship'; SHA256 = '094F13828F5A6F94AD6A455DCD9A62E23E90090790EB6DBB2EB0FA7F394509F2'
            Source = 'What readers of LibriTTS-R do at commas (Helsinki Prosody Corpus and LibriTTS-R alignments, CC BY 4.0). See student/ContextTypes.md' }
        BreathRules = @{ Pack = $true; In = 'Repository'; File = 'student/breath-rules.txt'; Kind = 'Relationship'; SHA256 = 'ECD662FC4F5D7ECA302FB74F5D39C9809753B1D55AA16C2C36ACC8C53A554905'
            Source = 'What readers of LibriTTS-R do where no mark is written (Helsinki Prosody Corpus and LibriTTS-R alignments, CC BY 4.0). See student/ContextTypes.md' }
        EnergyDips = @{ Pack = $true; In = 'Repository'; File = 'student/energy-dips.txt'; Kind = 'Relationship'; SHA256 = '12E9BEB8CE0F22DB859CFD05DDEFAF8F6D67AE36D03003E4A8E0E05B6CEF37E9'
            Source = 'Energy of the original Heart against the learned melody, 2,003 stretches of 14 novels. See student/ContextTypes.md' }
        WordLeans = @{ Pack = $true; In = 'Repository'; File = 'student/word-leans.txt'; Kind = 'Relationship'; SHA256 = '580CCC08C6DEE6BF5D5954AE5D59F0B40B5D68EA1305A456F66EE1D866472F7A'
            Source = 'Learned from the Helsinki prosody corpus over LibriTTS, CC BY 4.0. student/ContextTypes.md' }
        LoneReplies = @{ Pack = $true; In = 'Repository'; File = 'student/lone-replies.txt'; Kind = 'Relationship'; SHA256 = '10CD16F8E6A2C15129A2C1305369FB3FAE2BF0619F774C7CC4CD65A3CF8CA2FB'
            Source = 'Measured on the Santa Barbara Corpus of Spoken American English. Only counts and averages. student/ContextTypes.md' }
        QuestionEndings = @{ Pack = $true; In = 'Repository'; File = 'student/question-endings.txt'; Kind = 'Observation'; SHA256 = '8FEEBCD2C4BEF05BA521B87C5439EB61D6C90515169A6746135EE8E59259CAA7'
            Source = 'Pitch measured in questions of LibriTTS-R, CC BY 4.0, weighed with student/heard.tsv. student/ContextTypes.md' }
        VoiceRules = @{ Pack = $true; In = 'Repository'; File = 'student/voice-rules.txt'; Kind = 'Relationship'; SHA256 = 'FAF3AA10A547089138890B405ECEE99B990A5111ED63D57994EC3951B11CEE3E'
            Source = 'What StudentDiscovery found in the original Heart reading stretches of 14 novels. See student/ContextTypes.md' }
        PassageClues = @{ Pack = $true; In = 'Repository'; File = 'student/passage-clues.txt'; Kind = 'Relationship'; SHA256 = 'CFCA0192E7578034997DE0E9394F43ADA1DBA22EE8234DCD9B6AA464D57F851A'
            Source = 'Words that point to one meaning of bass, bow and lead'
            Producer = 'student/Learn-PassageClues.ps1' }
        WordPieces = @{ Pack = $true; In = 'Repository'; File = 'student/word-pieces.csv'; Kind = 'Relationship'; SHA256 = '900844F0730712E716B5EA991325DB28B1CC44A79A50D2396B1716A2CFF5423E'
            Source = 'Beginnings and endings and how they change a word'
            Producer = 'Written by hand, see student/WordParts.md' }
        WordStress = @{ Pack = $true; In = 'Repository'; File = 'student/word-stress.txt'; Kind = 'Relationship'; SHA256 = 'C35B99A88A2E830857AAB8C27E59B85132DEEB7146644B8CDABD7AF93FAB53B4'
            Source = 'Stress rules by ending, and the words they miss, from Webster 1913 and Moby'
            Producer = 'student/Read-WordSources.ps1' }
        WordFrames = @{ Pack = $true; In = 'Repository'; File = 'student/word-frames.txt'; Kind = 'Relationship'; SHA256 = 'FB02A8DF10003494D738C0E56E6FE12AD892CEA76487BE90D39CB4F486759078'
            Source = 'The words that stand around bow and lead, by their sound'
            Producer = 'Written by hand, see student/WordParts.md' }
        WordCorrections = @{ Pack = $true; In = 'Repository'; File = 'student/word-corrections.csv'; Kind = 'Relationship'; SHA256 = '8BEBEB3FEC141FBE1470030A1C2ACAEB2D6C36345DB5BF5E157D1A24BD601BB5'
            About = 'Words the front end said wrong, with the reading the stock Kokoro dictionary gives and Wiktionary confirms'
            Producer = 'student/Learning.md' }
        ReadingRules = @{ Pack = $true; In = 'Repository'; File = 'student/reading-rules.txt'; Kind = 'Relationship'; SHA256 = '521A5841CD12D47D01E4CE51EFD4EFA4705570B77BBA64B8176AEB7F82B5AD50'
            Source = 'Letter rules and their exceptions, learned from the readings in the released lexicon'
            Producer = 'student/Learn-ReadingRules.ps1' }
        ShortForms = @{ Pack = $true; In = 'Repository'; File = 'student/short-forms.csv'; Kind = 'Relationship'; SHA256 = 'E6C31F8C6731C6FBBE26889A66D8008794FB165414C8A63831685F00E8896DCD'
            Source = 'Chat short forms'
            Producer = 'Written by hand' }
        Hesitations = @{ Pack = $true; In = 'Repository'; File = 'student/gestures/hesitations.psd1'; Kind = 'Relationship'; SHA256 = 'FB4215FB50891AF60BB7A884E1646FC47120ADE6F4C2F543416EE2B2CA50BC7C'
            Source = 'Three starts the voice held in one clip on 2026-12-21, kept by ear' }
        LaughShort = @{ Pack = $true; In = 'Repository'; File = 'student/gestures/laugh-short.f32'; Kind = 'Voice'; SHA256 = '06646FA2D9D71DA9ECFC8ABE13F356C2E79B12CB0F5896782D1D99C4F45FD5F4'
            Source = 'Generator input that reproduces a laugh in the authors paralinguistics.mp3. That recording is probably itself generated'
            Producer = 'Assets generator-reach/scripts/lol.py' }
        LaughLong = @{ Pack = $true; In = 'Repository'; File = 'student/gestures/laugh-long.f32'; Kind = 'Voice'; SHA256 = '1C84AAB62F769B86F17C8C95189E1663A9EA02D68558DFCCCF1F6E978D21C084'
            Source = 'As LaughShort'
            Producer = 'Assets generator-reach/scripts/lol.py' }
        PackLevels = @{ Pack = $true; In = 'Repository'; File = 'student/voice-levels/packs.f32'; Kind = 'Relationship'; SHA256 = 'AB647E3C4D83104AA57D574CC4B0638BA03DA316EB4FB27386DB58727672DF8E'
            Source = 'The levels of the voices in VoicePacks.LevelRows. Each is Heart''s file plus what the voice''s own log variances and means differ from Heart''s over the same five long passages, row 120, with the voice''s loudness brought to Heart''s in the last three sites'
            Producer = 'Measured and fitted outside the repository, 2026-12-25, on a copy of the CPU generator that agrees with it to 35 dB. The same steps give back af_alloy''s file to 0.02 in log variance' }
        PitchLevels = @{ Pack = $true; In = 'Repository'; File = 'student/voice-levels/pitch.f32'; Kind = 'Relationship'; SHA256 = 'C3343E85FB1BD236B24C778CE7178D0714E03C8A6C887E0D80E764DD30267B89'
            Source = 'How each level inside the Hexagon generator moves with the pitch and its spread, for the FollowPitch switch. From the CPU generator on 164 sentences in the Preferred voice'
            Producer = 'The last third of student/heart-levels.f32 at 22f0f0f. Assets hexagon-sound, Learn.ps1, Short.ps1, Fit.ps1 and Pack.ps1' }
        GeneratorStyleKernel = @{ Pack = $true; In = 'Assets'; File = 'generator-style/StudentGeneratorStyle.dll'; Kind = 'Realization'; SHA256 = 'F8B4B43C43F19A25F522CD09CE8CDAB991DA3539914F2E98035A4628D32182EF'
            Source = 'StudentGeneratorStyle in PowerML.ps1, compiled by PSC'
            Producer = './student/Build-StudentAcousticField.ps1 -ClassName StudentGeneratorStyle -OutputPath <assets>/generator-style/StudentGeneratorStyle.dll' }
        GeneratorSites = @{ Pack = $true; In = 'Repository'; File = 'student/heart-generator-sites.txt'; Kind = 'Machinery'; SHA256 = '9688933136E02045518DA24562AF8BE3A28CF0ED4301CB939D1DB43DD94BEC82'
            Source = 'The Hexagon generator''s 48 AdaIN sites in coefficient order, from android-reference/packing.json'
            Producer = 'Written once from the generator layout; the phone makes each passage''s coefficients from it' }
        AndroidGenerator = @{ In = 'Assets'; File = 'hexagon-sound/Generator-default.dll'; Kind = 'Realization'; SHA256 = 'A4E37D7B815BDD63FD765549336BBE6BA390804E15491334E5AC53CBE69D2428'
            Source = 'The default generator for SM8550: rounded, with every speedup and the document stream (program 29E08729), with its weights and folded tables. Chosen by ear beside full precision, 2026-12-22'
            Producer = 'Export-ExperimentGenerator.ps1 -ResidentPayloads -ValidPcmSpans -DocumentStream, then New-ManagedGeneratorAssembly.ps1, both in tools/experiments/generator-throughput-20261119' }
        AndroidGeneratorFull = @{ In = 'Assets'; File = 'Android-Resident-Generator.dll'; Kind = 'Realization'; SHA256 = '2BA5870F58C2171ABBD84E74754A6AF52617AD62B1AB7EBB8383020762B9585C'
            Source = 'The full-precision reference: the resident depth-first generator for SM8550, variant section-hmx-group-loop, with its weights and tables'
            Producer = 'student/HeartOnDevice.md, Rebuild the resident program and package' }
        AndroidScales = @{ In = 'Assets'; File = 'android-reference/vector/scales.bin'; Kind = 'Machinery'; SHA256 = '3461183C298395DD3F128026DEE3DFC8CAA2ECBF69C83EB499D095BB604DB611'
            Source = 'The 512 channel scales the phone packs the field with'
            Producer = 'Assets android-reference' }
        AndroidPacking = @{ In = 'Assets'; File = 'android-reference/packing.json'; Kind = 'Machinery'; SHA256 = '148D34D8A050E8EF0C8D8599F26C85F1C0E7DF15145254861AF73555CA9D9115'
            Source = 'Where the generator keeps its level records, ratios and coefficients'
            Producer = 'New-KokoroGenerator60x16RunSteps in Invoke-HexagonDevelopment.ps1' }
        Adb = @{ In = 'Assets'; File = 'android-reference/adb.ps1'; Kind = 'Machinery'; SHA256 = '3AAEAFB0DD3397461AE6B490E48005CF797CC271CE6A2A62EA2022BDEC89875A'
            Source = 'The PowerShell ADB client pinned by lib/manifest.json'
            Producer = 'Pwsh scripts/adb.ps1' }
        HeartRecovered = @{ In = 'Assets'; File = 'consolidation/voices/Heart-recovered.f32'; Kind = 'Voice'; SHA256 = 'FC621683FCD968AEF72EFD641420AF9736E64145942D73CAEEEEA84CEBB93622'
            Source = '256 numbers found from 27 s of stock Heart, with the length of every sound given'
            Producer = 'Assets voice-acquisition/scripts/acquire.py' }
        MichaelRecovered = @{ In = 'Assets'; File = 'consolidation/voices/Michael-recovered.f32'; Kind = 'Voice'; SHA256 = '2812E50AC0A53DB15D2AB90BF3DC997A17E0224C7E8641C7EEC11B52BC3B700B'
            Source = '256 numbers found from 31 s of stock Michael, with the length of every sound given'
            Producer = 'Assets voice-acquisition/scripts/acquire.py' }
        StockCheckpoint = @{ In = 'Assets'; File = 'stock-kokoro/build/inputs/kokoro/f3ff3571791e39611d31c381e3a41a3af07b4987/kokoro-v1_0.pth'; Kind = 'Machinery'; SHA256 = '496DBA118D1A58F5F3DB2EFC88DBDC216E0483FC89FE6E47EE1F2C53F18AD1E4'
            Source = 'Kokoro 82M v1.0 weights, revision f3ff3571791e39611d31c381e3a41a3af07b4987 (Apache-2.0)'
            Producer = 'hexgrad' }
        StockConfig = @{ In = 'Assets'; File = 'stock-kokoro/build/inputs/kokoro/f3ff3571791e39611d31c381e3a41a3af07b4987/config.json'; Kind = 'Machinery'; SHA256 = '5ABB01E2403B072BF03D04FDE160443E209D7A0DAD49A423BE15196B9B43C17F'
            Source = 'As StockCheckpoint'
            Producer = 'hexgrad' }
        StockList = @{ In = 'Assets'; File = 'stock-kokoro/lib/manifest.json'; Kind = 'Machinery'; SHA256 = 'C75A9D1E75189D502333C42EBE159EA9F003D9BB0A4843962B3D8945CEA39DC0'
            Source = 'The digests this repository pins for the original files'
            Producer = 'lib/manifest.json' }
        StockKernel = @{ In = 'Assets'; File = 'renderer-provenance/Kokoro.OfflineRender.dll'; Kind = 'Realization'; SHA256 = 'BBEC406C4BF75ABA9CDFDE90FA7DF64037C5A3AF9192C2F79ED92DF8FF2688AD'
            Source = 'The arithmetic of tools/Invoke-KokoroPrecomputedDecoder.ps1, compiled by PSC'
            Producer = 'tools/Invoke-KokoroPrecomputedDecoder.ps1' }
        PytorchDurations = @{ In = 'Assets'; File = 'stock-kokoro/reference/photo.d.txt'; Kind = 'Observation'; SHA256 = '8577E3E79D22D32B6753353D054513470920A98BE6ADCC2C0275FCB446F72320'
            Source = 'The original model in PyTorch, af_heart, "The photographer left her camera by the door."'
            Producer = 'Assets heart-baseline/scripts' }
        PytorchF0 = @{ In = 'Assets'; File = 'stock-kokoro/reference/photo.f0.f32'; Kind = 'Observation'; SHA256 = 'FC521BCD92B33023BF30B8CF68568ACD3D09C7A22D93AEDFF99C3EABB8BD5553'
            Source = 'The original model in PyTorch, af_heart, "The photographer left her camera by the door."'
            Producer = 'Assets heart-baseline/scripts' }
        PytorchN = @{ In = 'Assets'; File = 'stock-kokoro/reference/photo.n.f32'; Kind = 'Observation'; SHA256 = '29FD681DF406AC57888426D4594B9C5A93292BC31CEC0544AE39099CBF94FAA7'
            Source = 'The original model in PyTorch, af_heart, "The photographer left her camera by the door."'
            Producer = 'Assets heart-baseline/scripts' }
        PytorchField = @{ In = 'Assets'; File = 'stock-kokoro/reference/photo.field.f32'; Kind = 'Observation'; SHA256 = 'DCB31A83106DD7A6ABABA08A8D2F6B2180AD1F18F2CBB8FC90B75E101FCB45AC'
            Source = 'The original model in PyTorch, af_heart, "The photographer left her camera by the door."'
            Producer = 'Assets heart-baseline/scripts' }
    }

    # Preserved, and not selectable from the entry point yet.
    Elsewhere = @{
        HexagonGenerator = @{ Status = 'Production'; Where = 'Invoke-HexagonDevelopment.ps1 and src/; assets android-reference'; Open = 'Depth-first generator for SM8550, over 100 times real time on the DSP alone. Needs the phone' }
        AndroidHost = @{ Status = 'Candidate'; Where = 'student/HeartOnDevice.md'; Open = 'Needs the phone' }
        DecoderReductions = @{ Status = 'Candidate'; Where = 'student/HeartDecoderReduction.md'; Open = 'Exact and approximate reductions measured by Sol. Not joined to the small decoder' }
        SpeakerObservations = @{ Status = 'Investigation'; Where = 'student/SpeakerObservations.md'; Open = 'Resumable recordings of three stock speakers' }
        MusicalBass = @{ Status = 'Superseded'; Where = 'tag archive/codex/speaker-observation-acquisition'; Open = 'A rule for one word. Readings and PassageClues settle the same cases' }
        GestureScore = @{ Status = 'Investigation'; Where = 'branch codex/kokoroku-supplied-prosody'; Open = 'Not merged: supplied prosody and scored phonetic gestures' }
        AcousticObserver = @{ Status = 'Investigation'; Where = 'tag archive/antigravity/heart-acoustic-observer'; Open = 'Not merged: 24 kHz observer and terminal release study' }
        GeneratorSearch = @{ Status = 'Investigation'; Where = 'assets generator-reach'; Open = 'Finds generator inputs for a recorded sound. Laughs work. Music was ruled out by ear on 2026-12-20: notes follow, tone does not. PyTorch, not in the shipping path' }
        VoiceAcquisition = @{ Status = 'Investigation'; Where = 'assets voice-acquisition'; Open = 'Finds a voice row from recordings. PyTorch, not in the shipping path' }
        RuleFinder = @{ Status = 'Candidate'; Where = 'student/Find-Relationships.ps1'; Open = 'Not language specific. Not connected to Providence' }
    }

    # The finished sound of the launcher that shipped before this entry point, as a digest of its FP32 samples, seed 17.
    # Another processor may round differently. Then compare with the launcher there.
    References = @(
        @{ Composition = 'Shipping'; Voice = 'Heart'; Text = 'The photographer left her camera by the door.'; Audio = 'EE13EF5D3D7C249ABFAF57808358B83E11F0D9C23653CA7496CA4A611FD177CB' }
        @{ Composition = 'Shipping'; Voice = 'Heart'; Text = 'Yes, I think so.'; Audio = 'D7F096B49A9B8CA9A52233BB7F7B3CF4138253B5B0B12CBF89642C3EC00A82E9' }
        @{ Composition = 'Baseline'; Voice = 'Heart'; Text = 'The photographer left her camera by the door.'; Audio = 'F2EA9B0D25D536F53686CBC4D8ACA252410794F8FE86A21CD528482FB4052CD4' }
        @{ Composition = 'Baseline'; Voice = 'Heart'; Text = 'Yes, I think so.'; Audio = '9F94D5CA209ECDF5D7C2D79B3059EE67753C520B0A937FD65651CCAE31959091' }
    )

    Checks = @(
        @{ Name = 'Names'; File = 'student/Test-Names.ps1'; Arguments = @{ Package = 'Package' }; Covers = 'Pronunciation Objects' }
        @{ Name = 'Occurrences'; File = 'student/Test-Occurrences.ps1'; Arguments = @{ Package = 'Package' }; Covers = 'Pronunciation Objects' }
        @{ Name = 'Numbers'; File = 'student/Test-Numbers.ps1'; Arguments = @{ Package = 'Package' }; Covers = 'Pronunciation Objects' }
        @{ Name = 'Phrases'; File = 'student/Test-Phrases.ps1'; Arguments = @{ Package = 'Package' }; Covers = 'Pronunciation Objects' }
        @{ Name = 'WordCorrections'; File = 'student/Test-WordCorrections.ps1'; Arguments = @{ Package = 'Package' }; Covers = 'Pronunciation Objects' }
        @{ Name = 'Passage'; File = 'student/Test-Passage.ps1'; Arguments = @{ Package = 'Package' }; Covers = 'Pronunciation Objects' }
        @{ Name = 'Gestures'; File = 'student/Test-Gestures.ps1'; Arguments = @{}; Covers = 'Gestures Laughs' }
        @{ Name = 'Talk'; File = 'student/Test-Talk.ps1'; Arguments = @{ Package = 'Package' }; Covers = 'Field Streaming' }
        @{ Name = 'Baseline'; File = 'student/Test-HeartBaseline.ps1'; Arguments = @{ PackagePath = 'Package' }; Covers = 'Pitch Steady, Field Split' }
        @{ Name = 'Timing'; File = 'student/Test-HeartTiming.ps1'; Arguments = @{ PackagePath = 'Package' }; Covers = 'Timing Context, Composition, Compact' }
        @{ Name = 'WordParts'; File = 'student/Test-WordParts.ps1'; Arguments = @{ PackagePath = 'Package'; KernelPath = 'WordPartsKernel' }; Covers = 'Pronunciation Objects' }
        @{ Name = 'ReadingRules'; File = 'student/Test-ReadingRules.ps1'; Arguments = @{ Package = 'Package'; KernelPath = 'LearnerKernel' }; Covers = 'Pronunciation Objects' }
    )
}
