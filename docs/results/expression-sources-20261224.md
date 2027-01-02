# Four sources, and what each gives the relations

**A record** that belongs to the [expression handoff](expression-handoff-20261224.md). The code is not in main.

Read on 2026-12-24. What was read is said for each, because only one of the four was open in its published form.
Costs are for the front end's budget: at 300 times real time a second of speech may take 3.3 ms of everything before the generator.

## What the relations cost now

60 lines, 158 s of speech, on the PC, in one running story, best of four: 85.7 ms a line without `Relations='Sentence'`, 92.2 with it, so 7.6 % more.
Most of it is `Read-StudentRelations`. It is typed code that is not yet compiled ahead. The PC was not idle, and the phone has not been measured.
Everything below has to fit in what compiling it gives back.

## 1. Probabilistic dynamic semantics (Grove and White, NASSLLI 2025)

Read: the main pages of the course notes, https://juliangrove.github.io/nasslli-2025/ . Not read: most of the factivity part.

- **What it is.** An utterance changes a state. The state holds the common ground, as a distribution over ways the world may be, and a stack of questions under discussion. To assert narrows the first, to ask puts a question on the second.
- **What it adds here.** We have `StudentAwaits`, which waits for one thing at a time, and a list of what was heard. The stack is better: what answers the question on top is the news of a sentence and is leaned on, what was already in the common ground is not. Being unsure becomes a weight and not a missing answer.
- **What it does not give.** Nothing on how any of it sounds. No pitch, no accent, no focus.
- **Cost.** Their own fitting uses Stan, which samples, and that is out of the question here. A stack of four questions and two or three weighted readings is a few comparisons a word.

## 2. Prosodic constructions (Ward, Cambridge Handbook of Construction Grammar, 2025)

Read: the chapter in full, from the author's page, https://www.cs.utep.edu/nigel/papers/prosodic-constructions2025.pdf .

- **What it is.** A meaning is carried by several features laid out in time. It can be there more or less. Several are said at once and are added together.
- **What it adds here.** The most, and at once. Today the first lean on a word wins and a later one is dropped. A dog that died and is contrasted with a cat gets one of the two. Added together, both are heard.
- **Shapes it gives, for American English:**

| Construction | Shape | Says |
|---|---|---|
| Late peak | pitch peaks about 80 ms after the loudest point of the stressed syllable | suggestion, disbelief, correcting: at least 24 uses |
| Positive assessment | high on the first part, then long and louder on the next | *good job* |
| Minor third | a step down of about 3 semitones, flat, loud and long on both sides | calling, prompting |
| Turn holding | louder, careful, narrow at both ends, slowly falling | there is more to come |

- **How sure.** That the order in time matters, and that more of it says more, was tested on listeners. The chapter gives few numbers, and the shapes are from conversation, not from reading aloud. The disbelief of *what on earth* fits the late peak, which our three endings do not have yet.
- **Cost.** A sum over the ticks each gesture covers. By far the cheapest of the four.

## 3. Distributional construction grammar (Blache, Chersoni, Rambelli and Lenci)

Read: the open version, arXiv 2412.07419v2. The journal's version (Constructions and Frames, 2026) is closed.

- **What it is.** A pattern of words and meaning is not found or missed. Each cue raises its activation: what it had, plus for each cue its weight times how strongly it points there. A cue that points to many patterns counts for less, by the logarithm of how many. What fits only in part may still pass.
- **What it adds here.** It is the right form for the event relation, which is a chain of conditions today. *Just found out*, *my*, *dog* and *died* would each add their part, and a sentence nobody foresaw gets part of the effect instead of none. Each cue's share is there to be read, so it can say why.
- **What it does not give.** It is a proposal. It has no experiment for the whole, no weights and no timing, and leaves its measure of distance open. Its vectors are not needed: a word's kind from our own lists does the same work.
- **Cost.** A few additions for each cue that is present. Words without cues cost one look at a list.

## 4. Enhanced rhetorical structure (Zeldes and others, Computational Linguistics)

Read: the accepted manuscript, arXiv 2403.13560v2.

- **What it is.** Sentences and clauses are joined by relations of 32 kinds. Several may join the same two, and each names the words that show it.
- **What it adds here.** Relations between clauses, which we hardly have: concession, cause, condition, evidence, restating. And how far to trust them: 63 % of the relations in their corpus have any signal, 23 connectives for every hundred. The best parser with a large model gets 48 % of the tree right, so what is not signalled should stay neutral.
- **It is here already.** The English corpus on this PC (GUM, 256,739 words) has these annotations. Its licence is non-commercial, so only counts are taken. For a connective alone, what it turns out to mean:

| Word | Seen | Means |
|---|---|---|
| although, even though | 87 | concession, 96 to 100 % |
| if | 431 | condition 94 % |
| when | 395 | circumstance 92 % |
| or | 175 | a choice 85 % |
| then | 227 | what came next 79 % |
| but | 707 | concession 62 %, contrast 26 % |
| because | 287 | cause 63 %, justifying 21 % |
| while | 125 | circumstance 41 %, concession 34 % |
| so | 274 | result 32 %, cause 25 % |

  Taking the likeliest for each is right 65 % of the time, on the same corpus it was counted on. The sure words can be used as they are. *But*, *while* and *so* need more than the word.
- **What it does not give.** Nothing on sound. What a reader does with a concession has to be measured on our own readers.
- **Cost.** One look at a list a word.

## The order to build in

1. **Gestures that add up** (2). Every relation then hands over its amount, and nothing is thrown away. All the others speak through it.
2. **Cues that add up** (3), first for the event relation, in place of its conditions.
3. **Clause relations from the sure connectives** (4), with how each is said taken from readers.
4. **The stack of questions** (1), in place of `StudentAwaits`. Last, because it needs the other three to be heard.

A learned part, of whatever kind, gets the same contract as a hand-written one: named relations in, an amount for a named gesture out.
So a small network, an evolved expression, a fitted formula and a rule can be put in the same place and compared.
