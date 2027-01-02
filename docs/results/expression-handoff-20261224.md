# Expression: handoff

**A record.** The code and the test scripts it names are not in main; they are at commit `721acfc`.

24 December 2026. For someone who knows nothing about this project.
Code: branch `expressive-context`, setting `Relations = 'Sentence'` (composition `Related` in `Kokoroku.psd1`). Off, the output is exactly that of the front end branch it was merged from. Test scripts and labelled lines: `tools/experiments/expression-20261224/`, prototypes, written for one PC, with paths to change.

"Stock" is the original Kokoro with the voice Heart. "Ours" is this repository's front end. Both end in the same generator, which makes the sound.

This hands over evidence. The code that made it is not a foundation to build on.

## Two answers first

**My biggest mistake.** I kept building relations after the listener had already shown that the voice underneath them was losing. On two sentences he picked full stock, and heard no difference between our front end with our decoder and with stock's. That put the fault in our timing and melody. I tried to copy stock with a large network, put it aside as too slow, and went back to adding relations on the same melody. I tested whether they understood the sentence (40 of 40 on two sets), which says nothing about sound. It cost a morning's work and several rounds of listening. At the end stock won all four short lines.

**The fatal flaw, for expression.** Nothing in the front end holds the utterance as one thing. Length, pitch, loudness and voicing are each guessed separately, mostly as averages, and rules then write over them. No part knows that *why* is one gesture, in which the voice rises, falls and lets go into breath. Widening our pitch to stock's spread made no difference to the ear, so it is not a matter of size.

## What the representation must be able to carry

The owner's direction: three representations of one utterance, at different resolutions and not three steps in a row.

- **Linguistic relations:** what is meant, what refers to what, what is asked, answered, set aside.
- **Articulatory relations:** how sounds overlap, pass into each other, and strengthen or limit each other.
- **Acoustic realization:** how both appear, continuously, in what the generator takes in.

The relations are the computation. They do not correct its result. *Why* must come out of its sounds, its use, its neighbours, the speaker and the story, never out of a rule for *why*. From the evidence below, the least it must carry:

1. Pitch as a moving curve, a value every 12.5 ms, decided together with length, voicing and loudness.
2. Voicing as strength, at the same resolution, so that a vowel can end in breath.
3. For each sound, its whole phrase, what the sentence does, and what was said before.
4. Movement that belongs to the gesture and not to the average of many places.

What the generator takes in is fixed: the field (512 numbers every 12.5 ms), pitch in Hz (every 12.5 ms, 0 for no voice), and a voice row of 128 numbers. Lengths are whole steps of 25 ms. Loudness and breath have no input of their own; they go in through the field and the pitch.

| | Stock | Ours |
|---|---|---|
| Symbols | about 50 used for English | the same. Neither has a breathy *wh* |
| Length | a network that has read the whole passage | a table over place and context |
| Pitch and loudness | the same network, a value every 12.5 ms | averages of 420 small trees, four values a sound joined by lines, then rules |
| Voicing | falls out of the pitch | a table of rules |
| Field | 31 million weights | 1.8 million, sees 16 sounds ahead, fixed normalizing levels |
| Voice row | by the passage's length | always the same one |

## Measured: where she is lost

**The swap test**, one part at a time between ours and stock. It ran on two lines only: *Why?* and *Why, what a surprise!* The other three planned lines were not finished.

| Lengths | Pitch and voicing | Field made by | Cleanness of the tone, dB (lower is raspier) | Small movements of pitch, semitones |
|---|---|---|---:|---:|
| ours | ours | ours (`Streaming`) | 13.2 | 0.01 |
| ours | ours | stock | 9.0 | 0.01 |
| ours | stock | stock | 7.2 | 0.19 |
| stock | stock | ours (`Streaming`) | 8.9 | 0.19 |
| stock | stock | `Fidelity`, larger small decoder, moving levels | 7.1 | 0.19 |
| stock | stock | stock | 6.9 | 0.19 |

So on short lines the rasp is lost in two places, our pitch and voicing and our field step, and not in the lengths. The field step is 134 % and 97 % off stock on these two lines, against 35 % on normal sentences. `Fidelity` is 28 % and 23 % off. The fixed levels are the main suspect, since they were measured on long passages, but `Streaming` and `Fidelity` differ in size too.
Cleanness is the harmonics-to-noise ratio over voiced stretches, `rasp.py`. No listener has judged these swaps.

In *Why?* stock voices 450 ms and lets the end go to breath. Ours voices 675 ms.

**One rule flattening one word.** Pitch of *Why?* in Hz, sampled along the word, in our front end:

| After | Pitch |
|---|---|
| the learned melody and accents | 226, 227, 233, 246, 242, 237, 226, 210, 190, 183 |
| the rule for questions | 226, 270, 270, 270, 270, 270, 254, 254, 185, 183 |
| stock, for comparison | 142, 214, 220, 252, 260, 227, 196, 197, 210, 224, then no voice |

The melody's movement was already small, 5 semitones and all downhill at the end. The rule replaced it with a held note.
In *Why, what a surprise!* stock moves 7.6 semitones inside *Why* (201, 301, 194 Hz) and ours 4.6 (230, 270, 207).

**On ordinary sentences.** The planned comparison on 48 lines of narration and dialogue was not finished. What there is, from earlier: over 120 passages of novels our pitch spreads 2.97 semitones and stock's 3.81. Over six lines, our pitch moved less than half as much from moment to moment, our unstressed vowels were about a quarter longer, and whole lines 6 % longer.

## The decoder was tested by ear before

- 19 December, blind: the small decoder and the original were "nearly the same", with a slight favour for the original. The middle size, Balanced, was then chosen.
- 21 December: fixed levels against moving ones, three lines of 4 to 9 seconds, no difference. Four lines of one to three words: "it all sounds fine to me".
- 24 December: ours with the small decoder, ours with stock's decoder, and full stock, on two sentences. Full stock won both. "Swapping decoders on our front end makes no difference."

So on full sentences the decoder is not why ours loses. Not covered by ear: a word said alone, and stock's own lengths and pitch through our decoder. The fixed levels were measured on long passages only: on lines under 3 seconds they were 72 % off, and 20 % when measured on short lines instead. That fix was not built in.

## Every fix, marked

**Keep: words that were wrong in the dictionary.** *Lied* (was the German song, "leed"), *old* (had a sound without a timing, which stopped the front end), *belie, belied, belies*. In `student/word-corrections.csv`, already in main. A sweep of 4,920 short words that start with *o*, in three sentences each, found only *old*.

**Do not port: compensation.**

| Fix | What it hides |
|---|---|
| A beat after *why*, *oh*, *well*, and longer *why* | lengths do not know an opening that stands apart from what follows |
| Four pitch values written onto *Why*, asked or startled | no gesture of a word's use |
| At least 50 ms for a *w* after a vowel | sounds do not know they are joined. Ours and stock give the *w* of *what* 25 ms, readers 80 (3,268 cases) |
| Special shapes for one-word replies | the melody was fitted on long passages |
| A curve written over the end of questions | the average loses the rise. It also flattens, see above |
| At least 175 ms on a leaned word | length and pitch do not share a stress |
| A rest set by hand after a short call before *he said* | rests do not know what comes next |
| Limits and shares set by hand, such as 5 semitones | nobody measured how far readers go |
| Relations as height, range and lean added to a finished melody | the relation is not in the computation |

**Worth keeping as knowledge, not as code.** What the text can tell, and how well it was read:

- Which event is a loss, a wrong, good news or odd, from clues that multiply (who, how near, how told, how doubtful): 40, 38 and 37 of 40 right at first try, on lines written afterwards. Lines: `unseen*.tsv` and `student/event-lines.tsv`.
- What a sentence answers or stands against, from a stack of open questions: 18 of 20. It fails on *She ate the soup* after *She didn't eat the bread*.
- *If* in front: 75 readers hold that clause about 1.7 semitones higher than a clause before *and*, and end it 1.9 higher. Few sentences (18 and 19 in two halves).
- News told all at once is accented on whom it is about (*my DOG barked*), and the verb falls.
- After a call of one word before the narrator goes on, readers rest 460 ms (13 cases).
- In replies of one word, 1,890 real ones usually move 2 semitones. Ours moved 9 and sounded disappointed.

## Every verdict by ear

One listener, blind order unless noted.

| Line | Won | Said |
|---|---|---|
| Just found out my dog died | ours with relations: lower, slower, narrower | |
| Just found out my dog barked | stock | accent on *dog*, the verb falls |
| Just found out my dog lied | stock, "if it said lied" | all said "leed"; fixed since |
| My father's sick; wallet; race (new lines) | could not tell | the change was too small |
| Why, what on earth are you doing with Steffy's cigars? | the ending that falls | "Why, what on earth" weird on all |
| The same, *Why* asked or startled | startled, "way better" | higher, falling, short beat |
| Why? | stock | ours has "no expressivity and sounds synthetic" |
| Why, what a surprise! | stock | |
| Why wait for Walt White? | stock | |
| We were with him in my mind. | stock | "she has a raspy quality ... we are throwing away" |
| She tried, but he wouldn't listen. / It was cold, and the wind had been blowing since morning. | stock, twice | our front end lost with either decoder |

Not settled: lines about a dog and a wallet, sent as A (ours) and B (stock). He may have picked B.
Also said: a reply of one word sounded disappointed, two audiobook readers were too dramatic, and stock itself has "metronome issues", the same tune whatever the words mean.

## Tried and dropped

- **A wider range** (`Lively`, ours times 1.3): the spread then equals stock's, but it sounds the same. Scaling is not movement.
- **A large network copying stock's timing and melody:** put aside. It copies stock's sameness, and the owner accepts no network that takes the front end under 300 times real time on the phone.
- **Rules from textbooks on spoken English:** dropped by the owner.
- **One reason a word, first come:** replaced by adding.
- **Conditions in chains for events:** replaced by clues with shares that multiply. 40, 38 and 37 of 40 right at first try on three new sets. The shares are set by hand.
- **Evolved small networks (NEAT):** planned as an experiment. Nothing was built.

## Two ideas nobody has heard

1. **Bare:** our front end with every hand-made rule that writes over lengths, pitch or voicing switched off. `bare.ps1` turns them into empty functions. It may come closer to stock at no cost. Not rendered.
2. **Percepts with a remembered gesture.** The owner's direction: a network whose nodes are named, typed percepts, between a rule and a neural net. Several are active at once, by degrees. Strengths can be learned, and each result can say what moved it. A percept carries a whole gesture, with length, pitch, loudness and voicing from one moment.
   As a first try, take the gestures from stock's own readings. 6,005 stored ones (9.2 hours, 97,387 words, 8,054 different) hold length, pitch and energy together. *Why* is there 137 times, often in speech just before a comma. *Walt* is not there, so pieces smaller than a word are needed. `pieces.py` makes the index and a first list of graded relations. Choosing, joining, store size and lookup cost were not done. Copied gestures are also stock's, so the meaning has to do the choosing. The readings themselves are not in git.
   If pieces could carry the field too, they would replace the small decoder, which is 82 % of the front end's work on the phone when warm.

**Percepts we already recognise from text, and whether they have a gesture:**

| Percept | Recognised | Gesture |
|---|---|---|
| Loss, wrong | 115 of 120 lines at first try, with odd, glad and neutral ones | by hand. *Died* won by ear |
| Odd news | in the same set | by hand. *Barked* lost |
| Contrast, answer, old and new | 18 of 20 | a lean only |
| Aside, quotation, return | works on test lines, not scored | by hand, not judged since |
| Condition | the word *if* | measured on readers, not judged |
| Asked or startled *why* | not told apart. Which one was picked by hand | by hand. Startled won |
| Hoped, forbidden, announced and arriving | works on test lines, not scored | a lean only |
| Concession, cause, circumstance | not built. The words alone are 63 to 96 % sure | none |
| Suggestion, disbelief, calling | not built | shapes described by Ward, no numbers |
| The voice letting go | not recognised | none. It is what the ear missed |

## The four sources (`student/Sources.md` has the notes)

1. **Prosodic constructions** (Ward): the best one for sound. A meaning is several features laid out in time, and several meanings add. Few numbers. Its late peak, for disbelief, is not built.
2. **Distributional construction grammar** (Blache and others): the form for weighing clues. No weights given.
3. **Enhanced rhetorical structure** (Zeldes and others): which clause does what. *If*, *although* and *when* can be trusted. *But*, *because*, *while* and *so* cannot, from the word alone.
4. **Probabilistic dynamic semantics** (Grove and White): what is known and what is asked. Good for the question stack. Nothing on sound.

## Cost

The whole front end may take 3.3 ms for each second of speech on a Snapdragon 8 Gen 2 (300 times real time). It measured 266 to 271 times there, without relations.
The relations took 1 to 2 ms for each second of speech on a busy PC, as script that was not compiled. They were never timed on the phone.

## Where each thing can be tested

- **In the cloud:** everything up to the sound. The front end runs on x64 PowerShell 7.7, given the asset files, which are not all in git. Reading tests, movement of pitch, length and voicing against stock, whether *off* is unchanged, compiling.
- **On the phone only:** speed, and the ARM paths of the field step.
- **By ear only:** whether it is better. No measure here has predicted the listener well. Error against stock improved while the listener still chose stock.

## Open questions

1. Which small model can move and stay in the budget? Averages cannot move. This comes first.
2. Learn from stock's movement, from human readers, or both? Stock wins today on movement. It lost to ours on *died*, where the meaning asked for something else.
3. How should overlap between sounds be held, so that a glide belongs to two of them?
4. Would fuller forms of sounds help? The owner suspects the set is too small. Stock sounds alive with the same set, so it is not the first cause, but it may be a limit later.
5. Voicing and breath have no input of their own. How much can be reached through pitch and field?
