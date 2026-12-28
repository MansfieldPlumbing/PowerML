# How the front end learns

**Intrinsically motivated insight learning through representational restructuring and analogical transfer.**

That is what the front end is working towards. The sentence is this project's own summary of established ideas, not a quotation.

| Part | What it means here | Today |
|---|---|---|
| Intrinsically motivated | It picks what to study by where its rules fail and are still improving, not from a list someone wrote. | Partly. It finds the listed readings its own rules find strangest. It does not yet choose its next subject. |
| Insight | One new fact settles many cases that looked unrelated, all at once. | Partly. A rule is admitted for the cases it mends in one step. |
| Representational restructuring | When no fact it can ask about separates two cases, it needs a new kind of fact. | Not yet. A person still chooses the kinds of fact. |
| Analogical transfer | What it learned in one subject helps in another with the same shape. | Not yet. Words, PowerShell and machine code are the three subjects planned. |

The ideas behind it: representational change in insight (Knoblich, Ohlsson, Haider and Rhenius 1999), structure-mapping (Gentner 1983), schema induction and analogical transfer (Gick and Holyoak 1983), and learning progress as its own reward (Oudeyer, Kaplan and Hafner 2007).

## Rules that keep their exceptions

`StudentLearner` in `PowerML.ps1` reads a word from its last letter to its first. Each letter starts from its usual sound. A rule is one fact and the sound that follows from it, and it owns narrower rules that correct it:

```text
c => k | 0 0 0 0 | 
  next=e => s | 1296 19 578 4 | accelerando
    previous=s => silent | 109 0 66 0 | acescent
```

The four numbers are the cases the rule mended and broke where it was found, then the same where it was tested on other words. The last word is one that asked for it. A new rule can only change cases its owner covers, so nothing learned elsewhere is disturbed. The method is ripple-down rules (Compton and Jansen 1990), found automatically much as in Default&Refine (Davel and Barnard 2008).

- `Why('chemist')` gives, for each letter, the rules from the widest to the one that decided.
- `Propose('sch | begins=sch => sk')` weighs a rule a person wrote on every word at hand. It answers Admitted, AlreadyKnown, InsufficientEvidence, Contradicted with the words against it, or NotUnderstood. Only Admitted changes anything.
- `Write()` and `Load()` keep the rules as plain text.

## Truthy

A rule is truthy when its mends outnumber its breaks by three sigma: (mends - breaks)² is at least 9 times (mends + breaks). It is good enough to act on. It is never recorded as proven, and later evidence can overturn it. A rule below that line is provisional and says so in its numbers.

Of 3,766 rules, 1,246 are truthy and the rest are provisional.

Three sigma is weaker than it sounds here, because the learner picks the best of thousands of candidate rules. Shuffling the sounds among words of the same length shows how much weaker. Counting only rules that rest on spelling alone, 831 of 2,568 pass on the real words and 117 of 1,834 still pass on the shuffled ones. So some truthy rules are chance, which is why none is recorded as proven.

## What it gained

The words were divided by family into parts that propose, test, stay unseen, and stay sealed.

| Exactly the listed reading | Words | The phonemizer's guess | Learned rules |
|---|---|---|---|
| Unseen | 7,101 | 20.6% | 43.5% |
| Sealed | 18,333 | 19.9% | 41.3% |

The sealed part was opened once by mistake during the first run, with other settings (40.1%). The settings were then chosen on the unseen part alone.

The rules speak only where the lexicon has no entry and `StudentWordParts` finds no parts, because parts read better when there are any: on held-out words with plain parts, 53.5% exact against 40.7%. In 19 chapters (a private story and *Alice*), 176 of 29,665 words were read by rule, most of them names. The same chapters had 26 sentences the front end could not finish, and now have none.

Known to be worse than before: "betrayal" and Alice's drawn-out "oop". A rule was proposed for each and answered InsufficientEvidence. "Chakotay" is closer but still wrong. Errors in the listed words are dealt with below.

## Marks, and what a generator cannot use

`Read-StudentMarks` reads quotation marks, left-out letters, possessives, brackets and shouted words before the words are read. Each becomes a `StudentMark` with what was written and where. `Used` is false when no later stage takes up its meaning. Emphasis is kept that way today: the words are said normally, and the mark waits for a generator that can use it. A dash and an ellipsis stay in what the front end hands over, and `Invoke-KokoroStages` says them as a comma or a full stop because this voice's tables hold too little evidence for them. The front end says what is meant; what a generator can take is that generator's concern.

## Listed words that were wrong

`student/word-corrections.csv` holds 3,005 words (113 were added on 2026-12-22 from the 16,000 commonest, 37 of them on the stock dictionary alone because Wiktionary lists no such form; a last column of `stock` says so). The first 2,892 were chosen this way: each has the reading of the stock Kokoro dictionary (Misaki) where Wiktionary gives the same one and the front end said something else. Differences of stress or of a weak vowel alone are left out. The reading comes from Misaki; Wiktionary's text is not copied. Every row names its witnesses.

A private check against Oxford, on the 165 of these differences it lists: it sides with the correction 130 times, with the old reading 29 times and with neither 6 times. Words where it sides with the old reading are not corrected. Most of those 29 are two good readings, such as "era" and "almond".

The WordNet readings match Wiktionary's on 22,868 of the 23,852 words both list. Too alike to be two witnesses, so they count as one.

A word already in the table of retained readings takes its correction only when nothing in the sentence decides.

Two mistakes were general, so they are sound laws and not rows: a d between vowels was flapped like a t ("freedom", "ready", "didn't"), and one-syllable words with u lost their stress to -ing and -ed ("tugging", "grunted").

## Tried and not kept

A description-length test for accepting rules, from an outside exploration, in place of three sigma. Each line keeps only the rules that pass, and their exceptions.

| Test | Rules kept | Kept when sounds are shuffled | Unseen words right |
|---|---|---|---|
| No test beyond learning | 3,766 | 4,850 | 43.5% |
| Three sigma | 1,211 | 588 | 37.1% |
| Description length, 10 bits | 518 | 270 | 25.1% |
| Description length, 20 bits | 328 | 167 | 23.1% |

It throws away good rules as fast as chance ones, so the rules stay as they were and three sigma stays the mark of a truthy one.

## Sources and witnesses

Two sources that copied from one another are one witness. These rules have not corrected a listed reading by themselves.
