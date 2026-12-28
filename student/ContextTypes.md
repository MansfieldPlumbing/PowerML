# How a word is said, from what stands around it

The same word is said another way when it ends a phrase, says who spoke, or was said a moment ago. `StudentContext` in `PowerML.ps1` names
those contexts, one bit each, so a text is a column of numbers. `$voice.Analyze($text).Contexts` shows each word with its own:

    can    [BeforeStop, Small, Quoted]
    said   [Resumes, Reports]
    Paris  [BeforeStop, Speaker]

| Type | When |
| --- | --- |
| Opens, Resumes | first word of a sentence, first after a mark inside one |
| BeforeLast | the word before the last one of a phrase |
| BeforeComma, BeforeBreak, BeforeStop, BeforeCry, BeforeAsk | the mark that follows: , or : ; and dash or . or ! or ? |
| LeadsOut | ends a quotation that runs on into who said it |
| Reports, Speaker | said, and the rest of that phrase |
| Small | a word readers pass over when another follows |
| Given | said already within 40 words |
| Alone, Quoted, Raised | a sentence of one word, inside quotation marks, written in capitals |

A type says what is there, not how it is said. How it is said was learned.

## What real readers do with them

Helsinki Prosody Corpus (how hard a reader leans on each word) joined with the LibriTTS-R alignments (how long each sound is and where they
pause), both CC BY 4.0. Learned from about 29,000 sentences by 225 readers, checked on 79 readers left out. Length is against the reader's own normal
for the same sounds, and the word itself is taken out first.

| Type | Leans | Holds |
| --- | ---: | ---: |
| Small | -0.59 | x 0.96 |
| Small and BeforeStop | +0.31 more | x 1.26 more |
| BeforeStop | -0.12 | x 1.25 |
| BeforeAsk | +0.59 | x 1.36 |
| Reports | -0.28 | |
| Speaker | -0.34 | x 0.96 |
| Given | -0.11 | |

Each is over 6 standard errors from nothing, counted over 12 groups of readers, and has the same sign in the readers left out. With the types,
the share of leaning explained for unheard readers goes from 0.37 to 0.41, and of length from 0.27 to 0.34.

The pause before who said it, in the middle of 2,782 places: 30 to 90 ms after a comma, 130 to 180 ms after ! or ?. The voice took 650 ms after !
or ?. It now takes 150 ms, and 100 to 125 ms after a comma. In six novels the rule was not made from, 98 % of what it marks is right and it marks 96 % of what
is there (Project Dialogism Novel Corpus, marked by hand). That was counted on the rule as first written in Python, not on the port here.

## Commas

A comma is a hint about the phrasing and not an order to stop. What 1,106 readers do at 177,856 commas became the lines of `comma-rules.txt`,
each with its counts and those of 78 readers left out. The first that fits decides:

| Choice | Rest | What happens |
| --- | --- | --- |
| Ignore | none | the comma is taken out before anything is timed: one phrase |
| Lean | under 40 ms | no stop, and the word before it is held 17 % longer instead of the tables' 80 % |
| Touch | under 150 ms | |
| Breathe | 190 to 410 ms | |

Mostly it is how much is said on each side. With 3 words or fewer on both sides half of the commas are skipped, with 4 or more on both 12 %. The
lone comma in the middle of a sentence is asked about, not the one beside a quotation mark.

**Says how it was said** is the first type that earned its place: *he said, irritably*. After 7 words or more, readers skip the comma before it 69 % of
the time (278 commas), against 34 % for other short additions. It holds in both halves of the readers, 71 % and 66 %. Readers who skip an ordinary comma still
hold the word before it by 13 to 20 %, but only by 2 % before this type. The 78 readers left out have 37 such commas, too few to tell.

A partner comma that closes an aside says less than length does. The next word (and, a preposition, a verb) helps a little: how well unheard readers are foretold goes from
a log loss of 0.480 by length to 0.466, of 0.564 with no rule at all. The rules use it only for *and, or, but*. How much readers differ among themselves is large: the rules explain 0.22 of
the length of a pause. The readers read old books. On 25 modern stories the rules gave a like mix, but no reader was there to check them.

`Commas` on what the stages return has one `StudentCommaChoice` for each: the choice, the second, by how much, the rule, and the digest of the rules in force.
Deciding takes 4 to 7 ms a sentence as a script. What a word means (animal, person, thing) could tell an aside from a list. WordNet would be the first source. That is not built.

## Breaths where nothing is written

Readers also stop where there is no mark: *a theory that nobody questioned | until the war was over*. Over 330,132 runs of words without a mark, 1,126 readers
hardly ever do it in 6 words or fewer (0.15 times a run), once in about 17 words and 1.7 times in 23. Where depends mostly on the word that follows (*but* 34 %, *and* 27 %,
*who* 18 %, *when* 15 % of the time, against 3 % anywhere) and on how much is said on each side. The word before counts too: *during*, *the* and *about* need what follows them. `breath-rules.txt` holds this as points that
add up. A run whose places add up to 0.4 breaths gets one at its best place, and each half is then a run of its own.

On 79 readers left out, that makes as many breaths as they made (4,449 against 4,792). At a chosen place the reader of that line breathes 26 % of the time, and within two words of
it 34 %. Readers differ, so most of the rest is another good place rather than a wrong one, but that has not been counted. The rest is the middle reader's, 230 to 320 ms by
the shorter side, and the word before is held 1.34 times its length, as they do, not the 1.8 of the comma tables. The choice is a `StudentCommaChoice` in `Commas` like the others.

What is heard at a rest is the mark and the spaces beside it, so a rule's rest is all three together. When only the mark had it, each rest sounded 100 to 200 ms too long.

## What she found by herself

`StudentDiscovery` looks for distinctions in any table of facts about things that happened or did not. It knows nothing about speech. It asks where what is believed is
most wrong, proposes the one fact, alone or under a distinction it already kept, that would explain most of it, and has it tested by sources that had no part in
proposing it. It keeps what they bear out by three sigma from one source to the next. The rest sleeps with its evidence and is asked about again if it comes to look a
quarter better. `Find-Distinctions.ps1` runs it, and `breath-distinctions.txt` is what it kept and what it put to sleep.

Asked about breaths from nothing, with 457 readers proposing and 501 testing, it kept 47 distinctions, most of them already in the table above: a breath before *and*, *but*, *who*, *when*,
none after *the*, *to*, *of*. That run is not in the repository.

Begun from the table instead, it kept 8 of 226 that the table missed. Nobody breathes inside *as black as* (it put the *as* together with the *as* two words before). A joining word
said twice is a list, and is breathed before. A word in *-ing*, *-ed* or *'s*, or one after *the*, wants its noun. They are the `found` lines of `breath-rules.txt`,
and a choice they spoke for says so in its rule. The gain is small: log loss 0.1099 to 0.1094 on the 79 sealed readers, opened once for this, 0.1089 to 0.1082 on 169 others.
Those others were among the readers the table was fitted to. The sealed ones were left out of its fit but were also used to judge the table before.

It combines facts it is given. It does not make new ones yet, and what sleeps is not read back in by the next run.

## One reading and the next

`$system.Reading(seed)` begins a reading, and `$voice.Read(text, $reading)` says the next part of it. Without one, nothing varies and every line is said as before.
A `StudentReading` remembers the words since the last rest, how fast it has been going and which sentence it is in. What it does stays inside what readers do:

| | Readers | Used |
| --- | --- | --- |
| Odds of a breath, by words since the last rest | x0.78 after 1 or 2 words, x1.15 after 17 to 22 | the same |
| Length of a rest in the same kind of place, one reader | middle half x0.79 to x1.32 | drawn between the two |
| Length of a rest, after a long or a short one | no relation (r = -0.02) | drawn alone |
| Speed of a sentence | about 6 % either way, of which about 3 % drifts slowly | at most 6 %, drifting |
| Height and range of a sentence, three audiobook readers, 125 sentences | middle half about 0.6 to 1 semitone, x0.85 to x1.15 | 0.5 semitone, x0.88 to x1.12 |

Among places nearly as good for a breath, a draw decides. A draw is a hash of the seed, the sentence and the word, so it does not depend on which worker computed what first, and the same
seed says the same text the same way. It never changes how a word is said. `Notes` keeps every draw. It has not been judged by ear yet.

## The learned melody

`StudentMelody` is 420 small decision trees for pitch and as many for energy. They ask 30 things about each sound: the contexts of its word and
its neighbours, where it is in its phrase and sentence, which sounds are beside it. They were fitted to how the original Heart says 6,005 stretches
of 14 novels. The original was run with its own phone strings: curly quotes, and no space before a mark.

Against the original on 120 stretches of 6 other novels, both on our own sound lengths, tick by tick, in semitones:

| | Typical miss | RMS miss | Moves with hers | Spread (hers 3.81) | Typical miss with dialogue |
| --- | ---: | ---: | ---: | ---: | ---: |
| Steady | 2.33 | 4.36 | 0.47 | 3.96 | 2.42 |
| Learned | 1.34 | 2.68 | 0.73 | 2.97 | 1.36 |
| Lively | 1.45 | 2.89 | 0.73 | 3.85 | 1.49 |

Energy misses by 1.72 against 1.95. This says the melody is nearer to the original's. It does not say it sounds better: that is for an ear.
On the two lines kept in `melody/treasure-safe.psd1` it is not the same melody: it typically differs by 2.5 semitones from the one that was
liked, and the question peaks at 238 Hz against 250.

It is a choice of the Pitch stage: `Learned`, and `Lively`, which is the same with 1.3 times the range, because an average moves less than she does.
`Preferred` uses `Learned`: Scott heard it with the learned commas and breaths on 2026-12-22 and liked it. Pitch is measured from one fixed middle, 196.7 Hz, so nothing waits for the end of a passage.
It looks ahead to the end of the sentence, and up to 40 words back.

### Two things joined are one phrase

By ear, breaths that only one reader in four would take were wrong: *she thinks | that you*. So a place now needs odds of 0.3 whatever the run adds up to, and half of that once the run has 16 words. Two shapes hold together:

| Shape | Readers breathe there | Others of the kind |
| --- | --- | --- |
| *and*, *or* between one thing and one other: *admiration and lust* | 19 % of 16,483 | 29 % of 18,817 |
| *that* which says which one: *a way that seemed* | 17 % of 2,440 | 14 % of 19,314 |

The first is borne out. The second is not: readers do not hold it together more than any other *that*, and it is there because a listener asked for it. With the least odds she breathes less often than readers do.

A comma before a last *where*, *when* or number is no aside: *the library, where he had a job*. Two readers in three do rest there (67 % of 514). A listener found the rest wrong, so she leans on the word before and runs on.
Every choice here is in `breath-rules.txt` and `comma-rules.txt`, and the trace names the line that made it.

## Who it is now

*You talked to her about me. But you never talked about her to ME.* A person who is new in a place where someone else just was is leaned on. In the readers, at the end of a phrase, prominence of *me, him, her, you, us, them*:

| What the place held in the last 30 words | Prominence | Cases |
| --- | --- | --- |
| nothing | 0.43 | 9,576 |
| the same person | 0.58 | 209 |
| someone else | 0.83 | 211, from 165 readers |
| someone else, with the same verb | 1.00 | 67 |
| someone else, and this person was in another place | 0.93 | 57 |

`StudentTurns` remembers who was in which place, by the word that governs it, from one passage to the next. It leans when the place held someone else and either the verb is the same or the person has changed places.
How it is said is written by hand: the word before gives way (*tə*), and the pitch climbs to a third over the sentence's level and falls.

**Does it hold for more than persons?** Not unchanged. Names pooled the same way are said with 1.20 against 1.19 anywhere else. It holds in a narrower form: the same verb, and a word not said in the last 30.

| At the end of a phrase | New after the same verb | New anywhere else | The same one again |
| --- | --- | --- | --- |
| names, things, numbers and days together | 1.23 (1,283) | 1.14 (183,970) | 1.08 (489) |
| one half of the readers | 1.21 | 1.14 | 1.07 |
| the other half | 1.26 | 1.15 | 1.09 |

The first count asked for a governing word of five letters or more and gave 1.28 on 873 cases. Numbers (16 cases there) and days (10) are too few to stand alone; they follow the names.

*She called him. No, HE called her.* When two persons change places after the same verb, who does it goes from 0.44 to 0.67, whom from 0.31 to 0.77 and the verb falls from 1.29 to 0.79. That is 58 cases from 47 readers. In 48 % of the near ones readers lean on neither word strongly.
She always leans, because that is what a listener expects of such a line. *You said THURSDAY*: when who and what both changed, readers lean on the last word alone 47 % of the time, on who alone 7 % and on both 8 %. A reading draws in that proportion, and how hard within 0.08.
After a condition the question word is leaned on: *if it is late, HOW do I get home?* Readers give *how* 1.57 there against 1.20 opening a sentence, but only 13 cases were found.

## I after a rest

A sound is heard 5 steps before its place, so a short vowel after a rest falls mostly into the rest, where nothing is voiced. *I* had 25 to 75 ms, and what was heard began with the next word. The original does this too. Readers give it 100 ms
(572 after a rest, half of them 70 to 130). It now has 125 ms after a rest and 75 elsewhere, and any opening word that is a vowel and little more is voiced and loud from where it is heard.

## Breath under the consonants

Scott heard "erss" for *Earth*. The sounds asked for were right. The learned melody draws energy as lines between averages, which loses the quick drop into some consonants: before a *th* the original
goes to about 0 and the lines stopped near 4, on 501 lines held back. `energy-dips.txt` holds, for each sound and each step into it, how far the original goes from those lines, from 2,003 lines. On the lines held back *th* then
reaches 0.0 against her -0.3, and *k* 1.3 against 0.4 (it was 2.2).

A sound is heard about 5 or 6 steps of 12.5 ms before its place in the durations, in the original as in ours. A measurement that forgets this compares the wrong sounds.

The dips were added step by step onto the lines, and left a corner at each: 11.6 % of steps bent sharply on six lines, against 3.2 % in the original and 6.3 % with no dips. A listener heard flutter. Each step now gives a quarter to either side, which leaves 0.5 %,
and the bottom of a *th* rises from 0.3 to 0.9.

`voice-rules.txt` is when the voice goes off in t, s, k, th and their like. `StudentDiscovery` found the 25 rules in two seconds from 73,414 sounds: log loss 0.478 to 0.171 on lines it never saw. Alone it changed the sound little.

On 13 *th* sounds in six test lines, against the original at the clearest 25 ms of each: too much or too little hiss by 9.8 dB before and 5.9 after, hum by 7.1 before and 5.0 after. So part of the gap is left,
and *Earth come* still hisses. With the decoder of the original and our own timing, pitch and energy much of it was there too, so most of it is not the decoder.

## Tried and left out

Lengths learned the same way explain much of the spread (0.81), but in whole ticks of 25 ms they are no nearer to hers than the
table we have (off by a factor of 1.386 against 1.387, with the trees from the first 3,571 stretches).

Holding pitch level at the edges of voiced sounds, the first idea for the sinking phrase ends, changed little (392 to 371 cents).

## What is ours to publish

`context-types.txt` and `melody/heart.bin` hold counts and fitted numbers. The corpora and novels are not here. UD English GUM is non-commercial and was not used.
`melody/treasure-safe.psd1` keeps two lines that were judged good by ear, to compare a new melody with.

## How questions, and replies of one word, are said

A question's ending was seven rules that undid each other. It is one choice now, from evidence. `question-endings.txt` holds 299 questions as readers of LibriTTS-R said them,
and lines a listener called good: kind, words, words after the one that carries the sense, and pitch at six places. A new question goes with those it is
near to and one is drawn. How much each fact counts for nearness was learned on two thirds of the readers. On 176 questions of the others the distance from how they were
said is 8.3, against 9.2 for the rules (0.93 +- 0.26 nearer).

`heard.tsv` is what the listener said of lines he heard, with how each was said. The learner weighs it: it decides how far a rise may go. How often questions rise
(yes or no 76 %, who and what 35 %) stays with the readers. Letting the ear decide that too made more than half of the yes or no questions fall.
A new verdict is a new row there and another run of `tools/experiments/front-end-learning-20261222`, not a new rule.

`lone-replies.txt`: *Okay* fell 9 semitones every time. In 1,890 clear replies of one word, from 60 conversations of the Santa Barbara Corpus, the usual movement is 2, and six
shapes hold 63 % of it. Shape, length and height are drawn by the kind of reply. A word nobody listed gets everybody's odds.

`word-leans.txt`: how strongly readers lean on 3,717 words and in which places, from 502,547 words by 225 readers. It foretells 41 % of the leaning in readers not used.

Still set by hand: how the voice fades in the last sound, *er* shared between its two signs, how much a lean lifts, and the Californian accent, which is meant to stay as it was heard.
The one-word replies and the leaning have not been judged by ear yet.
