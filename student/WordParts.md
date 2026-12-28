# Words from their parts

A word the dictionary lacks was guessed from its spelling, so *unkillability* came out as "un-kyle-ability" although *unkillable* is listed. `StudentWordParts` in [PowerML.ps1](../PowerML.ps1) builds such a word from known ones: un- + kill + -able + -ability. Pieces are in [word-pieces.csv](word-pieces.csv): spelling, the spelling it replaced, the sound it removes and adds, what it does to stress, and the kinds of word it goes on and makes. The result keeps its parts as objects.

While it looks for the best way, a reading is a number, and its parts are other numbers. It reads the phonemizer's own tables in place and makes no strings. Only the winner is turned into objects and given its sound; two readings that tie, and a piece that removes a sound, also have theirs worked out. What has been answered is kept for the one word, by letters, kinds and depth, because a word asked for deeper down has fewer ways to be built.

`student/Test-WordParts.ps1 -ReferencePath <older kernel>` checks this against the solver before December 24, 2026, whose kernel is `git show 7344bef:assets/word-parts/build/StudentWordParts-pull.dll.1`. On December 24, 2026 both built 100,838 words alike in every part: 93,382 dictionary words passed over as unknown, 7,440 made up and 16 odd ones. A word took 0.08 ms on average against 0.74 ms, call included, on a laptop busy with other work.

The kernel, `StudentWordParts-tables.dll`, was compiled by passing PSC the same classes and switches that `Build-StudentAcousticField.ps1` passes. That script itself has not been run to the end for this kernel, so it is not yet shown that it gives the same file.

`Open-StudentWordParts` wraps a frontend. Only words whose source was the spelling guess change. The shipping voice does not use it.

## What was there

The phonemizer already had ten pieces (re-, un-, -s twice, -er twice, -ly, -ness, -less, -ful) and a list of regular endings (-s, -ed, -ing). It had no spelling changes for its pieces, no -able, -ability or -ingly, and no joined words. A word none of these fit was sounded out by spelling.

## Measured

`student/Test-WordParts.ps1`, baseline package, one laptop thread. Each dictionary word is built with its own entry withheld. Families are divided by root; piece sounds and the choice of pieces came from one half, these numbers from the other. "Near" ignores secondary stress and which weak vowel.

| Families kept apart | Words | Parts exact | Parts near | Spelling guess exact | Near |
|---|---|---|---|---|---|
| Put together with pieces | 2,244 | 54% | 70% | 24% | 34% |
| Two words joined | 1,154 | 38% | 50% | 13% | 44% |

- Of 1,243 misses: 860 change a vowel or the stress, 275 differ in consonants (usually the wrong parts: kosher is not kos + her), 108 only move the stress. Some are the dictionary's own errors.
- 27 pieces came later: kilo- to exa-, milli-, micro-, nano-, macro-, hyper-, cyber-, multi-, ultra-, auto-, bio-, pseudo-, co-, en-, up-, post-, trans-, -teenth, -ieth, -ionth, -ify, -some. On the 687 kept-apart words they touch, 353 come out right or nearly, against 31 before them and 165 for the spelling guess. The averages in the table fell a little because these words are harder and now count. Tele-, under-, -let, -ess and -ways were tried and left out: no gain on the half used to choose. Giga- is said with a hard g, where the dictionary's *gigawatt* has "jig".
- Of 94,426 entries, 44% split into known parts. On 92,566 of them with an earlier draft of the pieces, 16,585 (18%) could go because the rest rebuilds their first reading exactly, or 22,243 (24%) counting near ones. Nothing was removed.
- Cost: a word built from nothing held is 0.05 ms on average and 0.2 ms for *unkillability*. Whole sentences took 1.3 to 2.4 ms, known words included.
- Seven sentences with built words all reached the generator's inputs. Nobody has listened to them.

## Where a new word fails

344 forms the dictionary lacks, made from 61 kept-apart verbs with -able, un- -able, -ability, re-, -er and -ingly, each said in one sentence. All fail the dictionary lookup by construction. Each is put in the first class it reaches after that.

| Class | Words |
|---|---|
| Not split into known parts | 0 |
| Split two equally good ways that sound different | 1 |
| Refused, because the voice has no evidence for a sound | 0 |
| Said, but some sound stands in a sequence the voice never measured | 343 |
| Said, every sequence measured | 0 |

No pronunciation exists to judge these words by, so wrong sounds are counted only on the withheld dictionary words above. The forms are built from known verbs, so the first row says nothing about names or foreign words.

The last gap belongs to the voice more than to the words: 60.6% of the new words' sounds stand in an unmeasured sequence (the sound before, itself, the sound after), and so do 48.0% of the sounds in the dictionary verbs they came from. The voice then falls back on shorter sequences.

| Step, median | ms |
|---|---|
| Find in the dictionary | 0.03 |
| Build from parts, nothing held | 0.08 |
| Guess from spelling | 0.22 |
| Whole sentence to phones | 1.6 |
| Its timing | 1.1 |
| All the way to the generator's inputs, with the shipping field step | 38 |

So a new word is not slow. Reductions that stand alone: parts are kept as objects and reused, where the phonemizer splits its rule text again at every step; and 18% of entries could be dropped.

Columns and Providence were not used. Nothing here needed acquisition: the dictionary already held the evidence.

## A built word's type, and the words beside it

Each piece takes kinds of word and gives kinds of word: -er takes a verb and gives a noun. On 15,746 kept-apart words with their own entries unused, the type from the parts is the dictionary's exactly for 67% and shares at least one kind for 88%.

Telling the neighbouring words that type was tried and left out, because it does not help them. Scored on 444 held-out labelled sentences where a word with two readings stands within two places of a word that could be built, with that word's own entry hidden:

| What the neighbour is told | Right, all evidence | Right, grammar alone |
|---|---|---|
| Nothing | 414 of 433 decided | 341 of 367 |
| The type from its parts | 412 of 432 | 330 of 354 |
| The dictionary's own type | 410 of 430 | 335 of 359 |

Even the right type does not help, so better parts would not either. The other words in the sentence already settle nearly all of these.

## Short forms from chat

In lowercase the phonemizer guessed these from their spelling: *jfc* had no vowel at all and *btw* was three consonants. Now a guessed word with no vowel letter is said by its letters, and `short-forms.csv` holds what that rule cannot know: forms with a vowel (*idk*, *lmao*), forms said as words (*lol*, *pls*) and sounds to leave alone (*hmm*, *shh*). The rule covers *btw*, *jfc*, *ngl*, *brb* and the like without a row.

In 1,611 sentences of ordinary prose it touches nine words, all abbreviations (*mpg*, *ft*, *sq*). *Irl* is a dictionary word and is said as letters instead.

## The rules that move stress

Measured over every dictionary word of three syllables or more with the ending (some are chance spellings, not the ending):

| Ending | Where the main stress falls | Words | Keep to it |
|---|---|---|---|
| -ic | the vowel just before | 3,235 | 96% |
| -ity | the vowel just before | 937 | 98% |
| -ify | the vowel just before | 141 | 99% |
| -logy, -graphy, -metry, -cracy | the vowel just before | 624 | 98 to 100% |
| -ical | the vowel just before | 428 | 93% |
| -ion | the vowel just before | 1,977 | 91% |
| -ette, -esque, -ese | the ending itself | 173 | 78 to 96% |
| -ness, -ly, -er, -ing, -able | where it was | | |

Type moves it too. Of two-syllable words whose noun and verb readings differ in stress, the noun has it first and the verb second in all 34.

A piece marked Pull puts the stress on the vowel just before it, and three more rules follow from that:

- That vowel may have worn down to a schwa in the shorter word. Its letter says which it was: *atom* has "uh", *atomic* has "ah". This is why the rule needs the spelling as well as the sound.
- The vowel that loses the stress wears down if it stands right beside the new one (*atomic*), and keeps a lighter stress if not (*telegraphic*).
- A long vowel goes short (*divine*, *divinity*), except before -ian and -ial, where all but *i* go long (*editor*, *editorial*).

On the 1,539 kept-apart words these endings touch, 785 come out right or nearly, against 59 before and 409 for the spelling guess. *Telegrapher* is now right. -tian was tried and left out.

## What public-domain books add

`Read-WordSources.ps1` reads Project Gutenberg's Webster's Unabridged (1913), Swinton's New Word-Analysis (1879) and Moby Hyphenator into one row a statement: word, syllables, stress, origin, parts, and the line it came from. It is acquisition, outside deployment. The texts stay in the evidence folder. Nothing here needs attribution or share-alike terms.

**Stress.** Webster marks it for nearly every word. Where our dictionary has the word with as many syllables (37,247 words), the stress agrees for 96.2%. It lists 40,972 words the dictionary lacks. `word-stress.txt` holds only what the rules cannot already do (below), as facts only: the word, its syllables, its stress. An unknown word is now said with the first of its candidate sounds whose stress is the book's, or with its stress moved there.

| | Before | Parts | Parts and the book |
|---|---|---|---|
| 1,108 real words the dictionary lacks, stress right | 73% | 77% | 95% |

The book decides the stress, so that last figure shows only that it was followed. Whether the words sound better was scored on dictionary words with their own entries hidden, 1,825 from the kept-apart half: right or nearly, 45.4% before and 49.2% after. The vowels are still the larger error.

**Rules before lists.** The full list took 425 KB, and three quarters of it said what the word parts and the guess already did. Seven endings carry a rule of their own, nominated on half of the words and scored on the other half:

| Ending | Stress from the end | Kept words | Right before | Right after |
|---|---|---|---|---|
| -ion | 2 | 942 | 860 | 920 |
| -ic | 2 | 720 | 680 | 710 |
| -cally | 4 | 105 | 38 | 105 |
| -ia | 3 | 188 | 142 | 176 |
| -ogy | 3 | 76 | 53 | 74 |
| -ity | 3 | 367 | 354 | 363 |
| -meter | 3 | 58 | 47 | 57 |

They broke 6 words (mismeter, unpity). With them, 32,408 words need no entry, 6,871 stay listed, and 1,693 are right neither way and are left out. The file is 71 KB.

**What breaks a rule.** Reading the words that broke the seven rules found three things. Nearly half were no exception: the book prints two main marks (inflexibility), and the reader took the first. Those words now have no stress from the book. The dictionary sides with the first mark 191 times of 354 and the last 145, so neither is assumed. Some show where a rule stops: un- and mis- do not count (unpity, mismeter), and Spanish -ia and Greek -ion follow their own language (residencia, symposion). The rest are single words (sublimation, captivation), some perhaps misprints. The rules also reach words no book lists; that was not scored.

**False splits.** When a split puts the stress somewhere Webster does not, it is nearly always wrong: 9 of 10 or more are for joined words, against 79% right where the stress agrees and Webster gives no other origin.

**Origin as a type.** It separates some sounds well and others not:

| Spelling | Origin | Said |
|---|---|---|
| ch | Greek | k in 188 of 190 |
| ch | Latin | k in 193 of 208 |
| ch | English | ch in 127 of 142 |
| ch | French | ch in 117, sh in 101, k in 28 of 247 |
| -age | French, stressed earlier | "ij" in 72 of 77 |
| -age | French, stressed on -age | "ahzh" in 8 of 15 |

French came in twice. Early loans (courage, chain) sound English; late ones (garage, chef) keep French sounds. The label French cannot tell them apart, but for -age the stress partly can. Origin is not used yet.

Swinton gave only 114 rows in a form this reader takes, so it added little. Moby's syllables have no stress and were not needed.

**An s that is an ending.** The shipping phonemizer spells out a word it does not know when it has *'s*: *Shakespeare's* and *Sony's* were read letter by letter, and *dm's* as D-M-S. In 1,811 ordinary sentences that was 46 words. Now the word is said as it is alone, with the ending after it. An apostrophe or a small *s* after capitals (*DVDs*) shows the ending; *IRS* has neither and keeps its S. In lowercase *cds* and *gps* look alike, so the plurals are in the table. A name it has to guess can still be wrong: *Sony's* now rhymes with *funny's*.

## Where parts are not enough

- The same letters can end two kinds of word. -age is "ij" in leakage and storage but "ahzh" in *sabotage*, which is also not sabot + -age in sound. Its entry stays, and *sabotaged* is built from it. *Hostage* is not host + -age either.
- Stress that some endings move only sometimes: academe, academism. -ian on a word as it stands gets a third right (61 of 186).
- Nouns and verbs with different stress depend on the dictionary's word kinds, which have gaps.
- A joined word is only slightly better than a guess, and can split in the wrong place.
- A word is built without its sentence, so *unlockable* has one reading.

## What the passage said earlier

`Open-StudentPassage` reads a passage a sentence at a time. A word with two sounds that its own sentence does not settle takes the one an earlier sentence pointed to, at any distance, and the decision names the word that decided and its sentence. `Test-Passage.ps1` puts 500 words between "fishing for trout" and "The bass was huge."

It knows three words: bass, bow and lead. These have the same part of speech either way and have labelled sentences for both sounds. The 87 clues in `passage-clues.txt` come from those sentences and WordNet's definitions, weighed against 14,206 ordinary sentences. `Learn-PassageClues.ps1` made them.

- **One sentence, not a sum.** Added up over 500 words, weak clues swamp the real one. Only the strongest single sentence is kept.
- **Only where the sentence is silent.** Memory first overruled the sentence it was in. Now it counts for less the more that sentence says.

| Sentences read right | Alone | After ordinary text | After a true clue | After a misleading clue |
|---|---|---|---|---|
| 31 sealed | 26 | 26 | 30 | 16 |
| 138 others, used to make the clues | 135 | 135 | 137 | 126 |

The sealed sentences chose none of the clues, but the second rule was added after seeing them, so that row is no longer independent. The misleading clue is the worst case: a clear sentence about the other meaning, then one whose own words are not enough.

Clues are sparse. With the word itself taken out of a sealed sentence and about 500 ordinary words after it, the right sound was remembered in 41 of 155 tries (31 sentences, five fillers each), the wrong one in 2, and nothing in 112. "Tear", "row", "sewer" and "wind" are not covered.

### Looking ahead, counted

A listener who does not know yet whether a *bow* is a greeting or a weapon may learn it later. 172 uses of *bow*, *bass* and *lead* in 27 novels were marked by reading each one, then decided with more and more text:

| What could be used | Right |
|---|---|
| The sentence alone | 118 |
| and 15,000 characters before it | 119 |
| and a page (1,800 characters) after it | 119 |
| and a chapter (15,000 characters) after it | 119 |
| clues from another place instead | 113 |

A strong clue in the chapter ahead was right 17 times in 27, which is not clearly better than guessing (clues from another place: 18 in 37). So for these words and these 87 clues, reading ahead is worth nothing yet; the clues know sentences from Wikipedia, not stories.

The count found something else: a person reading the sentence nearly always had enough, and she read it badly. *He made a bow* was said as a bow and arrow. `word-frames.txt` holds the
words that stand around each sound, first fit wins. *Bow* went from 64 to 107 of 118 in the novels the frames were written from, and from 78 to 109 of 121 in lines from other books. Those lines had been
looked at before the frames were written, so that is not a sealed result. *Lead* went from 43 to 49 of 50. With the frames, the whole count is 159 of 172, and the same 159 with anything read before or ahead.

## What the passage says about a name

`Open-StudentNames` listens for a sentence that says how a name sounds ("His surname was Read, pronounced like the color red"), says that word, and keeps its sound with the person. A title or first name picks between two people with one spelling. A correction replaces the statement before it, which is kept. When two people fit, the name keeps its usual reading as InsufficientEvidence. `Forget` ends the story, so nothing passes to the next one. `Test-Names.ps1` runs 13 beginnings with 480 words before the last line, and checks that "Read the sign" in between is left alone.

The statements it understands are a few written patterns, so this is a rule I wrote and not one that was found. "Rhymes with" and spelled-out sounds are not understood.

`Save-StudentStory` writes the people and every statement about them, replaced ones too, and `Read-StudentStory` opens them in a later process, which then reads the last line without the passage. An altered file is refused and leaves the open story as it was. It covers names only, not the bass, bow and lead memory, and one story is open at a time.

**In Providence.** The same objects were put to it as questions, with no change to it. One match is Resolved, two people are Ambiguous and no statement is Blocked, and the answer names the path it came by. Three things are missing for this use:

- It does not know that a correction is later. Two statements about one person are Ambiguous until one is released.
- Releasing the replaced statement leaves the question Unbound instead of answered by the one that remains.
- A saved field holds the relationships and the history but not the statement's words or sound, so a reloaded question is Unbound until the objects are given back.

Three questions took 439 ms in a new process, so speech keeps the plain objects. Providence suits what should outlast the story.

## A word as an object where it stands

`Open-StudentOccurrences` gives a sentence's words as `StudentOccurrence` objects: Types, Referent, Pronunciations, Evidence, Status and `IsProperName()`. That a word is a name, which person it is and how it is said are separate answers. In "Major Read read the report" the first Read is a name and a person whose sound nobody has stated, and the second is a verb in the past, because one person and no *s* leaves no other reading.

`names.txt` has 22,086 names from Moby (public domain), made by `Read-NameBook.ps1`; 1,956 are ordinary words too. It holds no sounds, because the dictionary already has all but seven of these names.

| Labelled sentences | Used to build | Sealed, opened once |
|---|---|---|
| Names inside a sentence, called names | 236 of 265, 29 undecided | 24 of 28, 4 undecided |
| Ordinary words called names | 33 of 499 | 3 of 59 |
| Names that open a sentence | 1 of 18, 17 undecided | 0 of 3, 3 undecided |
| "read" said right: shipping, readings, with the tense rule | 90, 105, 107 of 112 | 9, 10, 9 of 13 |

- Inside a sentence this is mostly the capital letter. The words wrongly called names are in titles and brands (Windows Mobile, Embassy Row), which are names of another kind.
- A first word that is both a name and an ordinary word stays undecided unless the passage has named it.
- The sealed sentences caught "You never read", where You was taken for a name. That is fixed, and the sealed row is from before the fix. The tense rule has so far shown no gain outside the sentences it was built on.
- A person is made only after a title. Places, companies and first names alone have the type Name and nothing narrower.

## Numbers as typed objects

`Open-StudentNumbers` gives each number as a `StudentNumber`: Written, Value, Parts, Role, Said, Evidence. The role (Amount, Year, Order, Label, Digits, Version, Date, Span) comes from the words beside it and picks the reading. With no evidence the role is empty and the shipping reading stays. `CompareTo` orders versions by their steps, so 3.10 comes after 3.9.

- 24 sentences sealed before the rules were written: 7 read right before, 23 now. The other says "three quarters" where "three fourths" was expected. The same author wrote the sentences and the rules, so this shows the rules generalise to new numbers, not to all English.
- 1,500 Wikipedia sentences: 42 readings changed, 37 right by the author's reading. Years after an owner ("her 2013 memoirs") and rulers named only by a title were then fixed. A foreign ruler with neither (Giovanni II) is still read as "two".
- Dates are read month first. The rules are hand-written and English; only the object and the ordering are not.
- Uncompiled, it adds about 6 ms a sentence on one example with two numbers.

## Laughing at "lol"

`Find-StudentGestures` gives each "lol", "haha" and the like as a `StudentGesture`. It is a laugh (Resolved) at the edge of a clause: "so HMU, lol." In quotation marks, after "typed" or "does", before "means", or loose inside a clause it stays InsufficientEvidence and the voice says the word. `ConvertTo-StudentGesturedInput` speaks the words around it, puts the laugh's generator input between them and makes one generator pass. `Set-StudentGain` then raises the laugh. A sentence without a resolved gesture is returned as the voice gives it.

- The two laughs in `gestures/` are generator inputs found by search, so that the unchanged generator reproduces two laughs from Scott's `paralinguistics.mp3`. That recording is probably itself generated. Each is the same laugh every time.
- The laugh rule is hand-written English. Its 15 test sentences were written by the same author.
- Splitting at the laugh means the words on each side do not see each other when their readings are chosen.
- `Preferred` uses it. Run `Test-Gestures.ps1`.

## Holding the start of a word

`StudentHesitation` holds the start of a word on purpose. It is off unless asked for:

```powershell
$voice.Hesitate('Is the treasure safe? I think we should leave.', @{ Kind = 'Hesitation'; Word = 'we'; Amount = 1 })
```

It began as a mistake. A longer rest between speakers was put on the last space before a word. That space is not silent: the voice is already on its way into the word, so its pitch and level climb there while the first sound is being formed. Holding it drew out or repeated the start of the word, with nothing in the text asking for it.

| Kept take | Space before the word | Time there, before and after | Pitch while held | Level while held |
|---|---|---|---|---|
| `Hesitation`, "i-i-is the treasure safe?" | before "Is" | 50 to 525 ms | 74 to 110 Hz for the first half, then up to 183 | 0 to 3.2, then up to 6.7 |
| `Stammer`, "n-n-n-no" | before "No" | 50 to 500 ms | 85 to 122 Hz for the first half, then up to 196 | 1.4 to 4.2, then up to 8.4 |
| `Drawn`, "ahhh-I'm ready" | before "I'm" | 75 to 500 ms | 118 to 169 Hz for the first half, then up to 224 | 2.4 to 4.7, then up to 8.7 |

So a kind is a climb in pitch and level, and an amount is time. The next word gives the sound. In the hesitation the pitch is low enough that single pulses can be told apart, which is what is heard as "i-i-i". `Amount` 1 adds as much time as the kept take, 0 adds none, and 4 is the most. The first word of a text cannot be held, because no space stands before it. A word that is not in the text is refused.

The numbers and the clip are in [gestures/hesitations.psd1](gestures/hesitations.psd1). Commit 256fd82 makes the clip again to the last bit. Asked for on the same words today, the pitch and level are the same and the sound is close but not identical: the start of "is" is somewhat louder.

- Three takes by one voice in one clip. Which kind is which was judged by one listener.
- On other words it has been measured, not yet judged by ear.
- A kind keeps its climb on every word. A word that opens with a stop, such as "but", has less to hold than one that opens with a vowel, "n" or "m".

A rest is now put on the mark that asks for it, which stays quiet.
