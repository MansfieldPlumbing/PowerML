# Consonants made from voicing, place and manner, December 19, 2026

A consonant that is never read can be made from other consonants through voicing and place, and the result speaks in unseen words and sentences. This works at the text encoder's symbol input. The encoder and decoder then supply the anticipation, overlap and release. No weight was fitted. Shipping and PSC are unchanged, and all 512 channels are kept.

"Left" is the root of the squared difference that remains, as a share of the root of the move named.

## The leftover voicing in the Student

Listeners heard voicing in words built from a "b". The Student's field step also reads the phone's name and 512 channels of its own, and the earlier movements left both at the start.

Twelve starting consonants were tried against six wanted ones in "He took the _ul to the island", with the exact text state, durations, pitch, N, noise and all other inputs unchanged.

- **The error follows the start and nothing else.** It is the same for every wanted consonant to 0.000001, where the error itself reaches 4.7. The step is a weighted sum, so this had to be so.
- **It is audible energy.** Under 400 Hz, a "b" start adds 2.5 dB to p, 2.1 to t and 1.4 to k over the right start, and 0.6 to f and s. It changes m by -0.9. The prediction was at least 3 dB for all five voiceless sounds, so it failed on size.
- **Where it enters.** For p, t and k the second 512 channels alone add 1.2 to 2.1 dB, and the name alone 0.7 to 1.3.
- **Moving them too removes it.** In "pool" the excess over the Student's own word falls from 3.9 dB to 0.3, in "keys" from 2.7 to 0.1, in "seal" from 1.2 to 0.4.
- **What remains is another error.** Over 20 words the difference falls only from 60% to 51%, and 35% had been predicted. With the exact text state and the second channels moved, 13% is left. So the rest comes from the measured text movements, which this step passes on and the original decoder softens.
- Even with the right start the Student has 1 to 4 dB more of this energy than the original in five of the six sounds.

A recognizer wrote "seal" and "keys" for these clips one at a time, and "zeal" and "geese" when they were joined in one file. It does not settle a voicing difference of this size.

## Making a sound

Each of 23 consonants has a place, a manner and a voicing, written by hand from textbooks. A hidden sound is reached from one that differs in one dimension, plus a movement in that dimension seen between two others: p = b + t - d, and p = b + k - g. All such ways are averaged.

One sound hidden at a time, in "Please say _ again" with two vowels, judged in the original decoder's field against all 23:

| Ways used | Right, at the symbol input | Left of the distance to the closest real consonant | Right, on the encoder's output | Left |
|---|---|---|---|---|
| Voicing and place, manner kept | 24 of 24 | 25% | 23 of 24 | 120% |
| Voicing and manner, place kept | 14 of 16 | 49% | 10 of 16 | 106% |
| Place and manner, voicing kept | 15 of 22 | 72% | 12 of 22 | 136% |
| All three pairs together | 28 of 28 | 32% | 28 of 28 | 84% |
| All three dimensions crossed (seven other sounds) | 16 of 16 | 20% | 16 of 16 | 114% |
| Control: the closest partner, unmoved | 0 of 28 | 112% | | |

- **Voicing and place are independent inside a manner.** That is the relationship with the widest domain.
- **Place and manner are not independent.** The step from lips to ridge is another step for stops than for fricatives. Crossing all three dimensions repairs this, so pairs interact and the triple adds little.
- **Weak:** the two "th" sounds, 46 to 51% left. Not reached at all: sh, h, ch, j, ng at the start of a word, w, r, y and l. Nothing here has the sounds that their relationships would need, or they were not tried.

## Unseen words

The rule, bounds and seed were written down first: manner kept, and all ways for m and n. Both consonants of each word are made, and neither may use the other. Five other sentences, 12 words each.

| | Predicted | Found |
|---|---|---|
| Nearest to the right word, among it and 44 with one other consonant | at least 54 of 60 | 56 of 60 |
| Left, of the move from "b-ah-t" | under 20% | 18% (12 to 24% by sentence) |

The fourteen measured movements left 35% in the same five sentences, on other words. Their vowel was moved too, while here the vowel is a real symbol, so the two are not a strict comparison.

The misses are "meeb" and "moob" taken as "neeb" and "noob", "seez" as "seev", and "vaff" as "zaff". "Vaff" is the one word left over half of the move.

The first run of this test was stopped after two sentences with 0 of 24. The script had passed empty recipes. Known answers found the fault. The rule, seed and bounds did not change.

## Heard by a recognizer

"Soup", "van", "goose" and "cat" were made from other consonants in "He took the _ to the island". whisper base.en wrote all four correctly from the original decoder. In the Student, with the same recipe applied to its own channels and names, it wrote "zoo" for "soup" and the other three correctly. It is a guard and not a listening result.

**Listening, 20:13 UTC.** Astra found the made words in the original decoder remarkably close to the originals. In the Student the first word sounded like "zoob", so the Student's "soup" is wrong at both ends.

## Why it works at the input

The symbol rows themselves do not look like this. A made row is as far from the real one as the closest other consonant is (98 to 114%), and the voicing movements of seven pairs point in only loosely similar directions (cosine 0.08 to 0.46). Yet after the encoder and decoder the made sound is mostly right. So most of what separates two rows is ignored by the machinery, and the part it uses is close to voicing, place and manner.

This corrects the reading of `known-speech-facts-20261219.md`, which found that facts explain the encoder's output poorly. They do, in size. They explain much more of what the decoder uses.

## Limits

- The movements are differences between stored symbol rows of the original. They are no longer stored one by one, but the rows are.
- Storage hardly changes. The result is control, and sounds that were never measured.
- One voice, six sentences, and an original decoder that is not in the product. Vowels, clusters and unstressed syllables were not made.
- The features and the rules tried are the investigator's. The rule was chosen on the home sentence.

## Kept

`StudentArticulation.psm1` gives the recipe for a sound, and `Test-StudentArticulation.ps1` holds its known answers. `Invoke-StudentControlInquiry.ps1` now judges thirteen claims. New: making one consonant at the symbol input (22 to 2), the same on the output (14 to 10, undecided), two consonants in unseen words (59 to 1) and nearest to the right word (56 to 4). Each bound is half of the move or distance named. The fourteen earlier movements were run again and gave byte-identical files.

Evidence: release assets, `text-encoder-procedure/time/` (`start`, `whole`, `articulate-*`, `rows`) and scripts `Start`, `Whole`, `Features`, `Articulate*`, `Rows`.
