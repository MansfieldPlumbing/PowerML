# What the front end's math takes in

A new rule about how something is said changes the inputs below and nothing else. The kernels (text encoder, small decoder, generator
coefficients) never need to know why a sound is longer or a pitch higher. This describes the composition `Preferred`, in
`Invoke-KokoroStages`.

## Units

- A **sound** is one symbol of the phone string: a letter of the phone alphabet, a stress mark, a punctuation mark or a space.
- A **frame** is 25 ms. Lengths are counted in frames.
- A **tick** is 1/80 s, half a frame. Pitch, energy and the field are given for every tick.
- `sounds` is the length of the phone string. `ticks` is 2 x the sum of all lengths.

## The inputs

| Input | Type and shape | Unit | Must be | What this voice uses |
| --- | --- | --- | --- | --- |
| Phones | string, `sounds` | symbols | 1 to 510 of the symbols below | |
| Tokens | int, `sounds` + 2 | vocabulary ids | a 0 first and last, around the phones | made from Phones |
| Durations | int, `sounds` + 2 | frames | 1 to 50 each, padding included | half are 1 or 2, 1 % above 14 |
| F0 (pitch) | float, `ticks` | Hz | finite, exactly `ticks` long | 51 to 251 when voiced |
| N (energy) | float, `ticks` | none, it is signed | finite, exactly `ticks` long | -10 to 8, middle 5 |
| Voicing | not an input | | a tick is voiced when F0 is 40 Hz or more | 86 % of ticks |
| Style | float, 128 | none | one row of the voice pack | see below |

What this voice uses is the middle 98 % over 40 random passages of public-domain novels. The math takes values outside it without an error,
but it has not been heard there. The field stays finite for a flat pitch of 0, 500 and 1000 Hz.

**The symbols:** `; : , . ! ? — " ( )`, the space, `A I O W Y b d f h i j k l m n p s t u v w z ɑ æ ɔ ð ʤ ə ɛ ɜ ɡ ɪ ŋ θ ɹ ɾ ʃ ʧ ʊ ʌ ʒ ˈ ˌ`.
Any other throws `FAIL_INSUFFICIENT_DATA`, so a rule that wants a new sound has to spell it with these. Curly quotes are read as
straight ones, and dashes, brackets and "…" as a comma or a full stop, before the math sees them.

**The field** is what comes out: float, 512 x `ticks`, all ticks of channel 0 first. A rule should not write to it. What a rule says
through length, pitch and energy reaches it by itself.

**Style** reaches only the generator's coefficients. `Preferred`'s field does not depend on it. Today the row is chosen by the number
of sounds. The decoder has a voice share of its own, chosen by the number of sounds under `Balanced` and fixed under `Streaming`.

## Traps

- **Length 0 is not checked.** The small decoder trusts its caller. The pitch step refuses anything outside 1 to 50, so change lengths
  before it. To take a sound out, take it out of Phones.
- **A change of length after pitch is made** needs F0 and N made again or stretched. Otherwise: `Decoder clock mismatch`.
- **Pitch in silence is not zero.** It carries small values and even negative ones. Test for `-ge 40`, and leave the others alone.
- **Smoothing comes first.** `Pitch Steady` evens out the tables' pitch over 12 ticks each way. What a rule writes afterwards is used
  as written, so a rule makes its own soft edges.
- **Energy is not loudness in dB.** To make finished sound louder or softer, use `Set-StudentGain`.
- **942 ticks (11.8 s) is the generator's window**, not a limit of the front end's math.

## Where a rule goes in

| To change | Put it | Like |
| --- | --- | --- |
| which sounds | in Phones, before Tokens | the phone replacements |
| lengths | after the timing table, before pitch | `Set-StudentRests`, `Set-StudentTurnTime` |
| pitch and energy | after smoothing, before the field | `Set-StudentRises`, `Set-StudentClimbs` |

## How far a change reaches

Measured on one line of 1030 ticks, by changing one tick of pitch or energy. Under `Field Streaming`, the one `Preferred` uses, only the ticks from 20 before to
20 after it change. Under `Field Balanced` every tick of the passage changes a little, because its levels are taken over
the whole passage. A changed sound reaches further: up to 53 sounds back in the text
encoder under `Streaming`, and everything after it, more and more faintly.

## What a stream needs to know

A tick of the field is final once lengths, pitch and energy are known for the 20 ticks after it, and phones for up to 53 sounds after
those (`Streaming`; `New-StudentTextStream` keeps the state). So a rule may look ahead as far as it likes, but it may not
change a tick it has handed over. The text encoder is ready for pieces. The decoder and the timing and pitch steps are still called
once per passage.

If a rule needs something that is not in the first table, such as breathiness, that is a new input: ask before working around it.
