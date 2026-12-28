# Heart pronunciation candidate

A layer after the existing phonemizer that chooses between readings the phonemizer drops or decides from one neighbouring word. `-Pronunciation Readings` turns it on. Shipping was the default then, and its library and launcher still rebuild to their pins. [Timing](HeartTimingCandidate.md) is a separate choice.

**Recommendation: keep it selectable, and listen before making it the default.** It is right more often on every set, but it gets some words wrong that shipping gets right.

## Correctness

Expected readings come from dictionaries and human labels, never from stock Heart.

| | Shipping | Bass rule, `f56e3a6` | Candidate |
| --- | ---: | ---: | ---: |
| 64 fresh cases, scored once | 42 | 42 | 51 |
| 134 development cases | 73 | 76 | 106 |
| 1,615 labelled sentences held out of acquisition | 1,184 | | 1,471 |

The [development](../phonemizer/corpora/pronunciation-qualification.tsv) and [fresh](../phonemizer/corpora/pronunciation-qualification-fresh.tsv) sets cover ambiguous words, stress, contractions, punctuation, quoted speech and conversation. I saw the candidate's errors on the first set while developing, so only the fresh set is unbiased. It is spent now, and a next candidate needs new cases.

On the labelled sentences 307 got better, 20 got worse and 35 stayed undecided.

**Agreement with stock Kokoro is a separate question.** Its own dictionary lists the candidate's version alone for 155 of the 574 changed words, shipping's alone for 104, both for 284, neither for 29, and has no entry for 2. That does not say which is correct.

## What the phonemizer loses

- **Bass** is listed only as the fish, even inside "bass drum" and "bass guitar".
- **Capitalised rows** are merged into ordinary words, and the shortest reading wins.
- **Contractions.** It holds the right weak forms but reads the letters before the apostrophe first, so "doesn't" becomes more than one doe.
- **Endings.** "Using" is built from "us" and "-ing".
- **Choice** depends on the previous word alone.

## How it chooses

There is no branch for any one word. One [table](percepts/pronunciation/readings.tsv) holds readings with their source, and four relationships score them: whether the place is a verb's, the words nearby, the sense definitions, and capitals. A margin under 0.7 returns `InsufficientEvidence` and keeps the shipping reading. Every decision keeps its alternatives, scores and basis in `Decisions`. A reading that needs ʒ, which Heart cannot voice, is reported and not used.

## Known counterexamples

Of 41 misses in both sets, 8 differ only in a vowel, 10 have no retained reading and 8 were left undecided.

- **Shipping was right, candidate wrong (fresh set):** "He caught a huge bass off the dock", "Please moderate the discussion", "Yes, close it", He said, "We live upstairs."
- **Bass:** "A bass swam past the boat" and "We grilled the bass" become the instrument. The bass rule gets both right. The candidate gets "deep bass voice" and "Turn the bass down" right, which the bass rule misses.
- **Commands.** A verb that opens a sentence or follows "please" looks like a noun: "Close the window", "Please excuse the mess".
- **Right choice, poor row.** "I object" and "They project a profit" choose the verb, but Moby's vowel is off.
- **Wrong rows in ordinary words:** chassis, coke, lion, renaissance, tower, lower. "Van", "began" and "mate" had no second source here; see the next section.

## Ordinary words, checked against a second dictionary

The phonemizer says "said" as "side", "man" as "mon", "began" as "bee-an" and "singer" as "sinjer". Shipping does the same.

| 9,207 words of the Oxford Basic American Dictionary (2011) | |
| --- | ---: |
| Candidate's sounds differ from Oxford's inside a sentence | 510 |
| An open dictionary agrees with Oxford and not with the candidate | 239 |
| Added as corrections ("from" and "than" left alone: weak and strong forms) | 237 |

- **Rule.** A word changes only when two dictionaries agree with each other and not with us. The value comes from the open one, Misaki's United States dictionary or WordNet. Oxford only confirms, and none of its text is in this repository or in the package. Misaki is stock Kokoro's own dictionary, so these 237 are no longer independent of it.
- **Reach.** 1 word in 100 and 1 sentence in 7 of the labelled encyclopedia sentences. "Said" makes dialogue more.
- **The two question sets above:** 157 of 198 right before, 161 after ("van", "began", "mate", "afternoon"), none worse. Both sets were spent already.
- **Still open.** Of the other differences many are accepted variants, some are faults in reading the book's layout, and some are real errors with one witness. 78 words have the right sounds and another stress. "Tower" is still "toe-er": it has readings of its own, which corrections do not touch.

**Choosing a reading from the book alone** was tried on the 370 labelled sentences whose two readings it lists, with weights set by hand and no counts from labelled text. Grammar and definitions together get 296 right, shipping 286, the candidate 343. The book is right on 18 of the candidate's 27 misses, so it is a useful second opinion and not a replacement. It lists "bass" only as the low sound, never the fish.

## Run it

```powershell
./student/percepts/Build-HeartPercepts.ps1 -Baseline $baseline -StudentAssembly $student -TimingAssembly $out/StudentTiming.dll -PronunciationCandidate -CheckpointPath $checkpoint -OutputDirectory $out/package
./student/Test-HeartPronunciation.ps1 -PackagePath $out/package/Kokoroku.dll -Candidate
./PowerML.ps1 -Mode Speak -Composition Baseline -Text 'Yes. The bass guitar is on the table.' -Out bass.wav
```

Opening the table takes 0.7 to 1 second once. A sentence of 94 characters takes 12 ms instead of 1 (Windows x64, PowerShell 7.7, warm mean of 300). The table is 1.55 MB. Android was not tried.

## What pronunciation and timing can share

| Relationship | Pronunciation | Timing | Retain once? |
| --- | --- | --- | --- |
| Words and marks of the text, with positions | Yes | Yes, rebuilt from phones | Yes |
| Phrase limits, first phrase, quotation state | Neighbours only | Yes | Yes |
| Stress | Result | Contradicted on held-out strings | No |
| Class of the next word | Yes | Promising, from one look at nine relationships | Test next |
| Whether a place is a verb's | Yes | No gain | No |

Today the two derive words and marks separately. Both candidates stay independently selectable because of that. The natural single owner is the token list the phonemizer already returns.

## For PSC

- **The phonemizer needs an older compiler.** Its source is compiled by the pinned lowering recipe, so this is a layer over its result. Moving the choice inside needs current PSC to reproduce that library.
- **Eleven functions with no class.** They take text and tables and return records, which fits functions typed by STS contracts. PSC cannot compile selected functions yet, so they run interpreted: that is the 11 ms.
- **Callable values lose their functions.** A closure finds its helpers by name in the caller's scope. Called from another script, this layer printed an error and kept the shipping reading. It now carries its functions and stops on an error. A compiled unit should bind its callees, as [already recorded](HeartSourceOwnership.md#functions-typed-by-sts-contracts).
- **Extents need a contract.** A list literal gave one timing relationship a size of 1 instead of 57, and nothing refused it. A typed table should check each index against its extent.
- **One scoring operation.** Summing retained weights by key serves the verb relationship, company, definitions and the timing table.

## Sources

Pins and licences are in [HeartReadings.psd1](percepts/HeartReadings.psd1). Open English WordNet is CC BY 4.0, so a release that includes the table must credit it and Princeton WordNet. Acquisition scripts, inputs and scores are in `C:/Dev/Kokoroku-Heart-release-assets/pronunciation-qualification`.
