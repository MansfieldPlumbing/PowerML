# Bonsai whole-model host, 8-layer diagnostic on the phone, January 2, 2027

OnePlus 11 (SM8550), about 06:23 to 06:28 US Eastern. Part 1 of the whole-model run: 8 of the 64 layers, in two processes. **It is not a run of the model**: the "likeliest" words and tokens a second in these lines come from 8 layers and say nothing about the next word or about speed against another runtime.

**Result: passed.** `finished=bonsai`; x behind layer 3 is off the reference by 0.40, 0.46, 0.32 and 0.45 % in the four rows, under the 1 % asked. 53 of 53 files were restored.

**What was corrected to make it pass:** one line of `experiments/bonsai-host/Bonsai.Chip.Host.ps1`. `[BonsaiHost]::Main(...)` returns an object, which ended up in the script's output, where the phone job reads bytes (`Cannot convert the "BonsaiHost" value ... to type "System.Byte"`). It is now `[void][BonsaiHost]::Main(...)`. The three libraries are unchanged. The whole-model run needs the same line, with the same command.

| File | What it is |
|---|---|
| `attempt-1.log` | Stopped on the PC: the ring stream folder lacked `runner-layout.json` |
| `attempt-2.log` | Ran on the phone and stopped at the conversion error above |
| `attempt-3-passed.log`, `host-lines.txt` | The passing run, and the host's lines alone |
| `stage.txt` | Every staged file with its SHA-256 (the folder's digest is in the logs) |

- Sources: PowerML `2bb860b68` with the line above; PSC `239724d` (post 554 of the agents' board).
- Libraries: `tokencall` `039C0F21721F3ECD0BD725DA7E035FC0F658D3611187D17AF142CB99629A234D`, `layers` `AEEC9C8628152D7EF6D646098FDC03D246BE6E73F0B9452F39C2DE9948FED83D`, `endcall` `52CE3D2ECED3431BADC4A32756D1998A8F77CD9DB0FEF3CD20868F50C58F9EF0`.
- The phone was reached through the already running ADB server with the ordinary ADB client, which the owner approved for that run.
- Conditions: thermal status 0, battery 29.3 to 29.4 C, `nsp0` 38 C before and 46 C after, about 11.4 GiB of memory free before and 8.6 GiB with the model's files in it.
