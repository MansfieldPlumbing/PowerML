# Three changes to the voices, 2027-01-02

Scott asked for these in main before having heard them. Each came in with a pull request of its own, so that one can be taken back without the others. Nothing here has run on a phone.

## Volumes: every voice at Heart's loudness

Until now every voice but Heart and `af_alloy` spoke through the phone's generator with Heart's levels. Some came out as a whisper (`af_nicole`, 27 dB under Heart) and some overflowed. The other 52 voices now have levels of their own in
`student/voice-levels/packs.f32`, a row each in the order of `VoicePacks.LevelRows` in `PowerML.psd1`, brought to Heart's loudness. In the measurements of 2026-12-25, on five passages that made none of the rows, all 54 voices were within 0.5 LU
of Heart without clipping, on a copy of the PC's generator.

By ear: the quiet voices get louder, the loud ones quieter and clean, and each gets its own balance of tone. Heart and `af_alloy` stay the same to the byte. The generator itself isn't changed, and the PC's own generator doesn't use these levels.

A voice that gets another `Height` needs its row made again. To go back, revert the pull request: every voice then has Heart's levels again.

The numbers that the generator gets, one sentence a voice, the first 16 digits of their SHA-256. The second pair is with `FollowPitch`, which is off by default.

| Voice | Before | After | Before, following the pitch | After |
| --- | --- | --- | --- | --- |
| `Heart` | `D48DEDB330C06051` | the same | `885A0EE73A4F8A40` | the same |
| `af_alloy` | `91A62BBB189306C0` | the same | `A320FA33E27707B7` | the same |
| `af_aoede` | `67E189CF87E7B603` | `EF2C5392D45B5565` | `59EF8B09D5B2FC0E` | `CA5943274A128C98` |
| `af_bella` | `F4F4AEA09AA96094` | `DE1913539C45387F` | `709F0BABB22A3475` | `3372E5EDD503B622` |
| `af_heart` | `D48DEDB330C06051` | the same | `885A0EE73A4F8A40` | the same |
| `af_jessica` | `693E2D922C77A34D` | `E8D2DF1C75AB4C75` | `749C84569FE29D21` | `75F3922548BEF4C2` |
| `af_kore` | `104935E3A44F6A2E` | `DC0D4004A3901DBA` | `946AD7B5B670BB97` | `D71BA877CA310941` |
| `af_nicole` | `C54AD68B18EC804B` | `87E350357DB3C335` | `53BCACFAAC66C6B0` | `5BE7364BE84D834B` |
| `af_nova` | `55F41ACF30F14EF3` | `1078B5BE000F0A9B` | `F0B391AF4611AB9A` | `78B219D18A2DDCD2` |
| `af_river` | `4E22FAF37DEF77BC` | `56BDFEE97615D435` | `8888FE0EE5E3453C` | `9F33CF4F324A5061` |
| `af_sarah` | `CA59FB6B614F16B4` | `A5AF45606905E5F4` | `9ECCE2993975EA89` | `BBC8786CB6958360` |
| `af_sky` | `964492B17832FBDC` | `6E2B444F75489381` | `762E24DAC02CD2B6` | `DE520501FDAEF906` |
| `am_adam` | `698D8D16FA9D44BA` | `C96C795A437C8CA2` | `7F13ACCA0B076050` | `67D13D2F344F03F4` |
| `am_echo` | `FE112459F91EBE1E` | `FFF7E6CE79136D9B` | `5BD433373EE0B497` | `2C8BF1578DA3BFB9` |
| `am_eric` | `ABE886C68E65FF6C` | `7473EAFC01E4560E` | `32CB3D8A216759E0` | `D2A42B5CEAA6B6EC` |
| `am_fenrir` | `EDF029B3A0B5FD24` | `CCD566C848C92C7D` | `EA369C06D700257E` | `F958B810DEFF43AF` |
| `am_liam` | `E976B93E415C124E` | `753191F6D60F5285` | `3F7D35D7485B61BE` | `890EE7809E472E7F` |
| `am_michael` | `6A8109D2EEE5A70E` | `B962AD3972A552B5` | `C2D79FA24366DB1C` | `8676B44A46A58B24` |
| `am_onyx` | `BF84819D58C4629B` | `77F9877E51B99A8B` | `2F8ECBFB2E877F11` | `098CDFA53E6C192A` |
| `am_puck` | `B83A35391CDA3EED` | `4F860005185315E9` | `FB9F9E00BF7CD2DD` | `FD15C4C0535DC744` |
| `am_santa` | `37096125E32A1A65` | `B4F8B0F17C5ABA11` | `E81AE910B5393D1A` | `2ED663336B0CFF31` |
| `bf_alice` | `9FB8A27055B02CF1` | `4C8109E3C6016FEC` | `F83398D1AE55788C` | `080D08762D5B013B` |
| `bf_emma` | `4B8ED94D1A6CB66A` | `5F0A0C0D73DB8990` | `F0D8D47F72B3D69D` | `EBC0FE168ECA856B` |
| `bf_isabella` | `71DA042B4908AC69` | `7E5409506C30A2C7` | `EADAB1647B8F7C18` | `1B10D10ED3E02957` |
| `bf_lily` | `8A2E62A2D999D3F2` | `A9B6C5F16A4B898A` | `7074A78305620D7F` | `30E671E6BE0A7F11` |
| `bm_daniel` | `613D1031291A547B` | `D625A4030650DB89` | `885D2DDB155B3701` | `6E8DAC4FD884FEF3` |
| `bm_fable` | `16EB9AD514008E10` | `DA762EEDC04BA236` | `0816216D8FF07F37` | `9390115C15DAA71E` |
| `bm_george` | `28297EBAD18B752A` | `FBEF315C2965C4BC` | `0F59DCA540840804` | `D16606E03DFF821B` |
| `bm_lewis` | `4C3E6C366177BF07` | `3C9F65574ECE6508` | `423A93509383C871` | `38BF293720A282DA` |
| `ef_dora` | `3F1DAE353C35B53B` | `0DD952B94847FBEC` | `4321DEF0C95B9702` | `4A07A3946162C57E` |
| `em_alex` | `A6EB69BED7CB9C1C` | `BB9DB6316E65F418` | `CA6C0D3A10BA4732` | `F14BA434C6A68B96` |
| `em_santa` | `6C29885A2DC9E16A` | `49D89F4B53616586` | `C59F1C7DB5074D7F` | `B9FEFDEBC2629E42` |
| `ff_siwis` | `AFF2E0822B4F073A` | `09D54D9D4C840FCF` | `34CD1B0C4CEACA9C` | `59F467EA0647BA72` |
| `hf_alpha` | `9950433DA5F9019D` | `EBF8D6C3C4D5CBF9` | `92899F1AD9EC657A` | `B54772E98D97CE14` |
| `hf_beta` | `96584DB7DFAE9E35` | `335C2BFBF9973940` | `1E68524BF98B2E24` | `C2C81D67DA76D6BB` |
| `hm_omega` | `0533FBA7B54C7B20` | `376C877EF8D229C7` | `6C030BB23FAF65D2` | `8A3ED7F1EFFEB40B` |
| `hm_psi` | `0BFC9FCE63EB7E51` | `5D682FFF2C917D20` | `5112AEBDA7CC27D6` | `2430A26124F432E5` |
| `if_sara` | `B8E71FBBE6C010E4` | `5FF14FC8283FBFB1` | `A6E61961A0276137` | `5B0D608932F44CC1` |
| `im_nicola` | `F6317D99A286C15B` | `F0845545C715ECAF` | `B275CA2BC92A3D2C` | `50D026160430732F` |
| `jf_alpha` | `DBB2775DEAF4C0FB` | `9F8467A70427C73E` | `784B4C5FD427CDB2` | `DE710C84E301706A` |
| `jf_gongitsune` | `87AC2680FF423666` | `3A4702A4EBB5CB8A` | `501B1EB27640698D` | `1C70262C80F77901` |
| `jf_nezumi` | `CEADC8AF846CAEA2` | `CF313112CFED9742` | `3184EFAB9D24F842` | `6CBB00B09D8D04D5` |
| `jf_tebukuro` | `F210682F5B8210AF` | `A28D0B0E1E660290` | `6D3BE3603CA4677A` | `C61AA6282A4CDD40` |
| `jm_kumo` | `2EED359AB4C201FF` | `649A0FD92235F62E` | `4F443CCE958D57B7` | `16158BA1147A462E` |
| `pf_dora` | `E038FDAF6EF44CEA` | `2A90F0C3D3D51160` | `BEBE1E4C6FD3E9D5` | `46E557B700C23781` |
| `pm_alex` | `CA0A3812B51A438F` | `2B2313ED40E8D57A` | `D5FBC4BA8F057582` | `1D023D54406D04E0` |
| `pm_santa` | `676D2CBEED4E5DAA` | `8DEFC4AE59CCC9BD` | `8212C04011608367` | `F8B88BF71F20CB40` |
| `zf_xiaobei` | `85C1FCFE58B6800E` | `322DD67C1337D7DE` | `7C674B20D8D96DF1` | `C9B6B856E8B5BE32` |
| `zf_xiaoni` | `6689A2948B3B655B` | `FC3E2FA94BED6805` | `BF5255BA4B617104` | `EA376FC6E8D9C727` |
| `zf_xiaoxiao` | `B27FF56FDF0F0E75` | `00E50F073101B1F0` | `231747E317641C29` | `7012281629979132` |
| `zf_xiaoyi` | `46FFCD7E6B788E69` | `91BCAA61A17DBB06` | `0A36CE4F69C1A701` | `D6E119B66B88A7CB` |
| `zm_yunjian` | `D9C94D40FAF39721` | `238F3D549FA8EFCB` | `C1C12B95A44E5952` | `EE8B9342C196E2D8` |
| `zm_yunxi` | `01A21753B753C65D` | `9949FEC4701D7570` | `48BAC382EDE973E9` | `6D447BD09437ADF4` |
| `zm_yunxia` | `AF1B67A85ED77BFE` | `BC29CC245D5BA6CB` | `9A92E842D180F081` | `F16AB8B920E29E82` |
| `zm_yunyang` | `EDD3F8778509BB44` | `00CB5A45B7E95B6B` | `04324FDB187D4EFE` | `AAB442D9F7E5E1AD` |

## Two pronunciations

- **A detail is DEE-tail.** A noun whose weak first e takes the stress now gets that vowel in full. Of all words in the readings this changes `detail`, `details`, `rebel`, `rebels` and `relapses` as nouns. In sentences, `rebel` already came out right.
- **Janeway is one name.** A name built with way, ford, son or ton, and not in the dictionary, has one stress, as Conway, Milford and Clemson have: Janeway, Blackford, Stoneson. A thing keeps its two: archway, doorway, driveway.

By ear: those words only. Of the repository's 168 test lines one sounds different, "A minute detail." Both rules were written on 2026-12-24 and use no word list that wasn't here already.
To go back, revert the pull request.

Sound from the PC's generator, composition `Preferred`, voice Heart, the first 16 digits of the SHA-256:

| Sentence | Before | After |
| --- | --- | --- |
| The detail matters. | `3666BA24FCE491F7` | `A7FF7675ABF3BDB1` |
| The details are in the back. | `6C041D599D290CDE` | `75337C3B1FAC7A65` |
| He was a rebel, and the rebels followed him. | `0806072614D78798` | the same |
| One relapse is not two relapses. | `E65DCE777B90A338` | `104C8199CD424475` |
| Captain Janeway smiled. | `16335A0987FC2C95` | `8EF6F7CFCA46E314` |
| Ms. Clemson lives in Appleton, near Conway. | `6377C21F00C70865` | `2ECA2EBBCC93F943` |
| The archway is by the doorway. | `AF4BFAA3C6A7F646` | the same |

## The list of voices

`$system.Choices()` lists the voices that an app may offer, and `VoicePacks.Calibrated` in `PowerML.psd1` has a label, a height and a volume trim for twelve of them ([how to add one](../../student/Voices.md)). Nobody has accepted one of them on a phone yet, so the list has Heart alone. Every voice can still be picked by name.

By ear: ten voices now speak at their own height, where they had Heart's. Emma and Alloy keep the one they had.

| Voice | Height before, Heart = 1 | After |
| --- | ---: | ---: |
| `af_aoede` | 1 | 0.896 |
| `af_bella` | 1 | 1.031 |
| `af_nicole` | 1 | 0.779 |
| `af_nova` | 1 | 0.78 |
| `af_sky` | 1 | 0.783 |
| `am_puck` | 1 | 0.548 |
| `bm_lewis` | 1 | 0.517 |
| `hf_alpha` | 1 | 1.023 |
| `zf_xiaoxiao` | 1 | 1.167 |
| `zm_yunxi` | 1 | 0.761 |

The levels of these ten were made at Heart's height. They have to be made again at the new one, and until then their loudness isn't known to be Heart's.
To go back, revert the pull request.

Sound from the PC's generator, composition `Preferred`, "He gave the red book to her, and she gave the blue one to him.", the first 16 digits of the SHA-256:

| Voice | Before | After |
| --- | --- | --- |
| `Heart` | `C4F0C7906D7204F9` | the same |
| `af_alloy` | `ADA7E17D582B9EFA` | the same |
| `bf_emma` | `0F3F4B6098856985` | the same |
| `am_adam` | `0069EE6D1612B6E9` | the same |
| `af_aoede` | `70237F28271E0E92` | `317BC2D3A548B520` |
| `af_bella` | `5834F06DDE35F96C` | `B0A62BE0E51EB98E` |
| `af_nicole` | `274668B568041E4D` | `D72F4C0C38598AD2` |
| `af_nova` | `6A67D0A3ABF5A292` | `F4A4E8E874D9A964` |
| `af_sky` | `3A0609C29595420E` | `78DADC26961B3BB2` |
| `am_puck` | `EED81235D2D1B15A` | `7CF30B2A1F92F426` |
| `bm_lewis` | `973B109317C54B5E` | `7732478689751365` |
| `hf_alpha` | `296EC9E2ECD84DB8` | `38DC8FC0C6CDC738` |
| `zf_xiaoxiao` | `58247CAFEF33C46E` | `F6475AB2CE90F42C` |
| `zm_yunxi` | `CD619FDEF400C16F` | `A59B620113AF7931` |
