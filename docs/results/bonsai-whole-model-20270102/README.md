# Bonsai 2.5 27B, the whole model on the phone's chip, January 2, 2027

OnePlus 11 (SM8550), one run, 06:37:30 to 06:40:46 US Eastern. All 64 layers in four processes, `Passes:3;Threads:6`.

**Result: right.** Prompt 0 (128 tokens) puts token 369 first with 16.56; the next, 279, has 14.94. That is the reference's word, ahead by 1.62. `finished=bonsai`, 53 of 53 files restored.

## x against the double-precision reference (% off, rows 31, 63, 95, 127)

| Behind layer | | | | |
|---|---|---|---|---|
| 15 | 0.89 | 0.61 | 0.54 | 0.64 |
| 31 | 1.34 | 1.18 | 1.39 | 1.46 |
| 47 | 1.29 | 1.46 | 1.99 | 1.42 |
| 63 | 0.97 | 1.14 | 1.41 | 1.17 |

## Time to read a prompt (128 tokens at a time)

| Prompt | Pass | Time | Tokens a second |
|---|---|---|---|
| 128 tokens | 0, 1, 2 | 398, 389, 401 ms | 321, 329, 319 |
| 2,048 tokens | 0 | 7.15 s | 286.5 |
| 2,048 tokens | 1 | 7.32 s | 279.9 |
| 2,048 tokens | 2 | 7.36 s | 278.4 |

The post that asked for the run set 137 tokens a second (Prism) as the number to hold this against. Read these with care:

- This is reading a prompt. It is not writing words one at a time.
- The time leaves out loading: the model's files were made in shared memory first, 100 s.
- Pass 0 of the long prompt is not a cold phone: it came after three passes of the short one.
- Prism's number was not measured again in this run.
- The next word of the long prompt (token 91) has no reference here, so only prompt 0 says the answer is right.

## Conditions

- PowerML: the host of pull request 144 (`2bb860b68` plus the one-line correction); runner at `a96c9babd`. PSC `239724d`. The stage folder is the one of the 8-layer diagnostic, every file checked by SHA-256 (`run.log`); nothing was built for this run.
- Libraries: `tokencall` 039C0F21..., `layers` AEEC9C86..., `endcall` 52CE3D2E.... **Main's default `layers` library now runs at the highest core clock and has another SHA-256; the whole model has not run with it.**
- Thermal status 0 throughout. `nsp0` 36.7 C at the start, 81.7 C at most, 56.8 C at the end; skin 32.8 to 39.7 C; battery 28.0 to 36.2 C (`temperatures.txt`).
- Memory: 11.4 GiB free at the start, 3.7 GiB with the model and four children in it.
- The phone was reached through the already running ADB server, which the owner approved. The screen was on and untouched for over half an hour before.
