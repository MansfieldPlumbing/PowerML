# Matched: an experiment, not for release

**A record.** The code is not in main; it is at commit `25a08ed`.

Two small convolutional networks fitted only to how the original Heart reads 6,005 stretches of 14 novels. One gives lengths, the other pitch, energy and
voicing every 12.5 ms. They are the choices `Timing = 'Matched'` and `Pitch = 'Matched'`. Stopped on 2026-12-24 by Scott's decision: no network goes into the front
end unless the whole front end, network included, is shown to run at 300 times real time or better. These were never shown to come near that.

| Against the original on 294 readings of other novels, on its own lengths | Correlation of pitch | Movement inside a word |
|---|---|---|
| Trees in use (`melody/heart.bin`) | 0.72 | 2.7 semitones |
| Network, 35 minutes of fitting | 0.91 | 4.8 |
| The original | 1 | 5.3 |

In whole sentences, on our own lengths and with our rules after it: 0.74, against 0.65 for today's (60 lines).

- Size: 977,000 numbers for the voice (1.5 MB), 519,000 for lengths (0.7 MB).
- Cost: 72 ms for 3.1 s of speech on a PC that was also training, one thread, after warming up. Not measured on an idle PC or on a phone.
- The lengths network came out about 7 % short and was not finished.
- It learns the original's sameness too. "Just found out my dog died / lied / barked": the first five words differ by 0.14 semitones between the lines, 0.61 in the original, 0 in ours today.
- It is given the sounds, the 29 questions of `StudentMelody` and the 16 word types of `StudentContext`. It is not given the relations.

The scripts are in `experiments/matched`. They read recordings and results that stay on the PC.
