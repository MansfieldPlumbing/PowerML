# Chatterbox on PowerML, preview 1

Give it a recording of a voice and a line of text. It writes a sound file of that voice saying the line, on your PC's processor.

```powershell
./PowerML-Chatterbox/chatterbox/Chatterbox.ps1 -Recording ./me.wav -Text 'The little bird flew home before the rain began.' -Out ./bird.wav
```

The model is [Chatterbox Turbo](https://huggingface.co/ResembleAI/chatterbox-turbo) by **Resemble AI**, who made it and released it under the MIT license. PowerML writes it out in typed PowerShell, compiled by [PSC](https://github.com/MansfieldPlumbing/PSC). It needs no Python, PyTorch or ONNX Runtime.

## Whose voice

**Use your own voice, or the voice of someone who has said yes.**

The original Chatterbox puts an inaudible watermark, Resemble AI's Perth, in everything it says, so that the sound can be recognized as made by a machine. **This version does not.** Tell people when you share what it makes.

## Start

1. Install [PowerShell 7.7](https://github.com/PowerShell/PowerShell/releases), a preview release.
2. Download `PowerML-Chatterbox-preview-1.zip`. On Windows, unblock it before you unpack it: `Unblock-File ./PowerML-Chatterbox-preview-1.zip`
3. Unpack it, and run the command above with a wave file of your own: one person, longer than 5 seconds, 10 to 20 seconds at best, no music.

The first run fetches Turbo's released weights from Hugging Face, 3 GB, and checks each file. They stay in the PowerML folder of your local application data, and so do the voices it makes. Nothing is sent anywhere.

You need a 64-bit processor with AVX2, 8 GB of free memory and 4 GB of free disk space.

## What to expect

- **Speed:** 27 s of speech took 34 s on four shared 2.6 GHz server cores, after 3 to 5 s to open the weights.
- **The same sound every time:** the same recording, text and `-Seed` give the same file. Another seed is another take.
- **Long text:** `-TextFile` takes a whole file and says it a few sentences at a time.
- **Tags:** `[laugh]`, `[chuckle]`, `[sigh]`, `[cough]` and others work in the text.

## Checked, and not checked

Every stage was compared with the original model's numbers, and the voices of 8 recordings match the original's token for token. The [results](https://github.com/MansfieldPlumbing/PowerML/blob/main/docs/results/chatterbox-cpu-20261229.md) are in the repository, with the scripts that make them again.

It runs on Windows and on Linux on GitHub's own machines, where both wrote the same files, bit for bit. **It has not been run on an everyday desktop or laptop yet.** English only.

The code is under the Apache License 2.0. `THIRD_PARTY_NOTICES.md` in the zip has Resemble AI's license.
