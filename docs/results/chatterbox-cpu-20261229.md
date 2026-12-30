# Chatterbox Turbo on a PC's processor, December 29, 2026

Machine: a shared cloud machine with 4 cores of an Intel Xeon at 2.6 GHz with AVX-512, 15 GB of memory, Linux, PowerShell 7.7.0-preview.5. Its neighbours change its speed: a plain loop of multiplications ran at 15 to 35 billion a second on each of the four cores within the same hour, and memory gave 26 to 56 GB/s. So every time below is one run at the moment that it was taken.

Weights: `ResembleAI/chatterbox-turbo` at `749d1c1a46eb10492095d68fbcf55691ccf137cd`. PSC `5fbc75e`. Voices: LibriVox readers. Seed 17.

## Times

| What | Speech | Text | Mel | Sound | All | |
|---|---:|---:|---:|---:|---:|---|
| Three parts of a story, 372 letters, main at `50b335d` | 27.3 s | 19.4 s | 8.1 s | 6.2 s | 33.7 s | 0.81 times real time |
| The same, taken a minute earlier | 27.3 s | 22.8 s | 9.0 s | 3.7 s | 35.5 s | 0.77 times real time |
| One sentence of 124 letters, on the code before pull request 42, at a good moment | 7.4 s | 11.0 s | 6.1 s | 3.1 s | 20.2 s | 0.36 times real time |

These are the times of `Chatterbox.ps1` after the weights are open. Opening takes 3 to 5 s. The first run ever, with the download of 3 GB, took 3 min 48 s to the first sound, from a clean clone. A voice from a new recording takes 3 to 8 s.

## Parity

| Check | Result |
|---|---|
| Tokens for 20 lines in 4 voices, each with its own seed, against `15c0c09` | all 2,364 the same |
| Text model's scores at 181 steps, against `15c0c09` | 124.0 dB |
| Mel, against `15c0c09` | 131.5 dB |
| Sound from the same mel, against `15c0c09` | 101.7 dB |
| Voices from 8 recordings, against Chatterbox's own code | every token the same, numbers 75.9 to 140.5 dB |
| Scores, mel and sound with AVX-512 switched off | the same numbers |
| The same command twice | the same file, to the byte |

`Test-ChatterboxSpeech.ps1` and `Test-ChatterboxVoice.ps1` run these again. The reference numbers were made once by `15c0c09`, and by Chatterbox's own Python for the voices. Not run by them: Windows, and any other processor. For those, see [`chatterbox.yml`](../../.github/workflows/chatterbox.yml): on December 29, 2026, GitHub's Windows and Linux machines wrote the same files, bit for bit, at 0.3 to 0.7 times real time. They have four threads each, and the Linux one had an AMD EPYC 9V74.
