# Reading the meter and the sound of a lyric

December 28, 2026. `yue2/song/Read-Lyric.ps1` takes lyrics and gives the beats of each line, the lines that don't fit their partner, rhymes, vowels to hold and words that are hard to sing fast. It uses the sounds and stresses that `PowerML.ps1` already gives through `$kokoro.Read`; that file is unchanged. Rules and sums only, no model.

## What it is for

Three lines of a verse in four beats, and a fourth that ran away (all the words here are our own):

```text
   3 B     8 syl  4 beats  i FOUND a MATCH, i FOUND a FLAME
   4 B    18 syl  7 beats  and I was alREADy STANding THERE in the DARK when it WHISpered my NAME
     >> 18 syllables and 7 beats; line 3, its partner, has 8 and 4
```

After the rewrite:

```text
   3 B     8 syl  4 beats  i FOUND a MATCH, i FOUND a FLAME
   4 B     8 syl  4 beats  it LIT and WHISpered MY own NAME
```

## How well it does

The answers are in the script, and `./yue2/song/Read-Lyric.ps1 -Practice` scores them. The lines came in four sets. The rules were set on the first. Each other set was committed before it was run, and its first run is the fair number, because rules changed after it.

| Set | First run at | Syllables | Pattern as sung | Lines that need a flag | Lines that need none | Rhyme letters |
| --- | --- | --- | --- | --- | --- | --- |
| held | `3628f14` | 34 of 34 | 29 of 33 | 2 of 3 | 31 of 31 | 10 of 10 |
| late | `a361358` | 16 of 16 | 10 of 15 | 1 of 1 | 14 of 15 | 5 of 5 |
| last | `a1dd631` | 20 of 20 | 17 of 19 | 2 of 2 | 17 of 18 | 6 of 6 |
| the three, first runs added up | | 70 of 70 | 56 of 67 | 5 of 6 | 62 of 64 | 21 of 21 |

With today's rules the same three sets give 61 of 67 patterns; the first set gives 21 of 21. That is after looking at them, so it is not a forecast.

- After held: a small word that ends a line takes the beat ("comes UP"), unless it is a pronoun.
- After late: a section moves in twos or in threes. Before that it heard two light syllables where a singer alternates, as in "the bus PULLED in at HALF past NINE".
- After last: nothing.

Hard clusters: 4 of 4 found over the three sets, no false ones. Inner rhymes: 2 of 2, and three more that it was right about and the answers had left out (car / guitar, no / go, all / hall).

What it still gets wrong:

- **Names.** The front end says LAkeisha, anJAli and ELena. A wrong stress makes a wrong flag: 1 of the 2 false flags. Lakeisha and Anjali are listed under `guessed`, because the dictionary lacks them. Elena is in it, so nothing warns you. `-Say @{ Anjali = 'ˈɑnʤəli' }` sets one right.
- **Two readings.** "Underneath the yellow light on the floor" can be sung with four beats, un-der-NEATH, or five. It took four and didn't flag it; the answer said five.
- **Two strong syllables in a row.** "to LET someone GO" came out as "to LET SOMEone go", the other false flag.
- **Small words with a beat.** "TURN it up and LET", where most would sing "TURN it UP and LET".
- Three words are said wrongly for singing and are set right inside the script only: the front end has y'all as "I all", uh as "oo" and la as "law". The speech voice still has them.
- Stress for meaning isn't in the sounds, so it can't hear it.

## Words on notes

- With `-Place`, each line gets a rhythm in its section's bars. All 92 practice lines pass their own rhythm, and 84 of 92 are caught when the same rhythm is moved by a beat.
- With `-Abc`, it lays the syllables on the Vocal notes of a score. On an eight-line score of ours whose words were written for it, all eight lines pass. With every sung note moved a beat later, all eight are caught. A line of ten syllables put on six notes is caught.
- The strength of a note is the beat it starts on, or the beat it holds over, less a half. So a bossa's early notes don't count as mistakes.

Nobody has sung or heard any of these rhythms yet.

## What didn't change

`Song.ps1` has one more function, `Read-SongLyric`. The text it makes for YuE2 is the same as before: the four ready-made forms give the same prompts, shapes and plans, digest `CBA624A7...` before and after.

## Time

On 4 cloud processor cores, PowerShell 7.7.0-preview.5, as a script: 48 different lines take 4.6 s from the command to the report, 3.1 s of it reading. A song of 26 lines read again in the same session takes about 0.1 s.

PSC `010036c` compiles every class. The compiled sections match the script's on all 27 practice sections, and take 7 ms where the script takes 350. Placing words on notes was compiled but not compared. To compile it, use the lines in `Read-Stem.ps1` with this file and `-ClassName LyricSection`.
