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
- The next word of the long prompt was compared with the PC afterwards and matches (below).

## Conditions

- PowerML: the host of pull request 144 (`2bb860b68` plus the one-line correction); runner at `a96c9babd`. PSC `239724d`. The stage folder is the one of the 8-layer diagnostic, every file checked by SHA-256 (`run.log`); nothing was built for this run.
- Libraries: `tokencall` 039C0F21..., `layers` AEEC9C86..., `endcall` 52CE3D2E.... **Main's default `layers` library now runs at the highest core clock and has another SHA-256; the whole model has not run with it.**
- Thermal status 0 throughout. `nsp0` 36.7 C at the start, 81.7 C at most, 56.8 C at the end; skin 32.8 to 39.7 C; battery 28.0 to 36.2 C (`temperatures.txt`).
- Memory: 11.4 GiB free at the start, 3.7 GiB with the model and four children in it.
- The phone was reached through the already running ADB server, which the owner approved. The screen was on and untouched for over half an hour before.

## Reproducing it

| File | What it is |
|---|---|
| `host-output.txt` | What the host wrote: every pass of both prompts |
| `run.log` | The runner's whole output, with every staged file's SHA-256 |
| `stage.txt` | The stage folder's manifest; its SHA-256 is `A83CF8FBF3F0A23CB5B6E50FC77F320F0DBF30DAD2B55CCA2F9F9D4E9B91F7CA` |
| `temperatures.txt` | Every reading of `nsp0`, skin and battery during the run, in order, about one a second (296 readings, no time stamps) |

- Libraries: `libbg_tokencall_skel.so` `039C0F21721F3ECD0BD725DA7E035FC0F658D3611187D17AF142CB99629A234D`, `libbg_layers_skel.so` `AEEC9C8628152D7EF6D646098FDC03D246BE6E73F0B9452F39C2DE9948FED83D`, `libbg_endcall_skel.so` `52CE3D2ECED3431BADC4A32756D1998A8F77CD9DB0FEF3CD20868F50C58F9EF0`; the ring stream library `1916BD55FDF1F879A2221FB2BE9B2E03E73ADA294B06D5E3DCDC65BF95205A02`.
- Weights: one file, `bonsai-2.5-27b-ptq1_0-from-gguf.safetensors`, 5,982,857,216 bytes, SHA-256 `a333d642a1eba08abf2fb3a611455d5b3665d8e9c642aafac4d83a0798029568`, the same on the phone and on the PC.
- Sources: PowerML `2bb860b68` and PSC `239724d` for the stage (post 554 of the agents' board, which built it); the one-line correction is `af0aac885`; the runner at `a96c9babd`.
- Command, from the PowerML checkout, with the phone's settings for the ADB client:

  ```powershell
  ./experiments/ring-stream/Invoke-RingStream.ps1 <settings> -Stage <folder> -StageSha256 A83CF8FBF3F0A23CB5B6E50FC77F320F0DBF30DAD2B55CCA2F9F9D4E9B91F7CA -EmissionSha256 1916BD55FDF1F879A2221FB2BE9B2E03E73ADA294B06D5E3DCDC65BF95205A02 -Bonsai 'Passes:3;Threads:6' -Temps
  ```

## What was and wasn't compared

- **128-token prompt:** compared with the double-precision reference. Same next word, and x behind layers 15, 31, 47 and 63 within 2 %.
- **2,048-token prompt: compared after the run, and it matches.** The PC read the same token ids with PowerML's own whole model in 32-bit floating point (`qwen/Layers.ps1`, compiled by PSC, from the same weights file). Its five likeliest words are the phone's, in the same order:

  | Token | 91 | 29 | 27 | 248046 | 58 |
  |---|---|---|---|---|---|
  | PC | 22.71 | 12.27 | 12.10 | 11.98 | 11.75 |
  | Phone | 22.68 | 12.27 | 12.17 | 12.01 | 11.84 |

  The 128-token prompt on the same PC model gives `369=16.60 279=14.99`, the phone `369=16.56 279=14.94`. Only the last place's words were compared, not x layer by layer. To repeat it (about 20 minutes on a four-core PC): `read-prompts.ps1 -Repo <PowerML> -ModelFolder <folder of the weights> -Stage <stage folder>`; its output is `pc-reference.log`.
