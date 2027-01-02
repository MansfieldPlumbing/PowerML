# Third-party notices

Repository code is Apache-2.0; see `LICENSE` and `NOTICE`. A released APK must
carry notices for the exact components it contains.

| Component | License | Role |
| --- | --- | --- |
| Kokoro-82M source, weights and voices (hexgrad) | Apache-2.0 | Pinned stock model. Emitted tensor and voice resources are derived from the weights and are not committed. |
| Moby Pronunciator (Grady Ward) | Public domain | Readings in `student/percepts/pronunciation/readings.tsv`. |
| Open English WordNet 2025, derived from Princeton WordNet | CC BY 4.0 and the WordNet License | Readings, senses and words of definitions in the same table. Changed: selected, converted to Kokoro phones and counted. |
| Wikipedia Homograph Data (Google) | Apache-2.0 | Counts of neighbouring words in the same table. |
| Misaki `us_gold` and `us_silver` dictionaries (hexgrad) | Apache-2.0 | Corrected pronunciations in the same table and in `student/word-corrections.csv`. |
| Demucs v4 (Meta Platforms, Inc. and affiliates) | MIT, text below | The code in `demucs/` follows its design, layer names, constants and position formulas. |
| `htdemucs_6s` weights (Meta) | Not settled; likely CC BY-NC, by its author | Read by the code in `demucs/`. Not committed. |
| Mage-Flow-Edit-Turbo (Microsoft) | MIT, text below | One layer's weights, read from a public copy by `mage/phone-test`. Not committed. Its step scales and channel statistics are in `mage/phone-test/layer.br`. |
| Pwsh Android host (MansfieldPlumbing/Pwsh) | See `NOTICE` | Base APK and build functions, pinned by revision in `lib/manifest.json`. |
| PSLowering (MansfieldPlumbing) | Pinned by commit in `lib/manifest.json` | Lowers the encoder and numeric kernels to IL at build time. |
| Chatterbox Turbo (Resemble AI) | MIT, text below | The code in `chatterbox/` follows its design, layer names, constants and order of work. |
| Chatterbox Turbo weights and sample voice (Resemble AI) | MIT, by its model page | Read by the code in `chatterbox/`. Downloaded by the user, not in the repository. |
| Qwen3.5-4B weights and word list (Qwen team, Alibaba Cloud) | Apache 2.0 | Language model for `qwen/Qwen.ps1`. Downloaded by the user, not in the repository. |
| Hexagon SDK toolchain (Qualcomm) | Qualcomm terms | Optional independent assembly check of emitted instructions during development. Not a build or runtime dependency. |

## Demucs

> MIT License
>
> Copyright (c) Meta Platforms, Inc. and affiliates.
>
> Permission is hereby granted, free of charge, to any person obtaining a copy
> of this software and associated documentation files (the "Software"), to deal
> in the Software without restriction, including without limitation the rights
> to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
> copies of the Software, and to permit persons to whom the Software is
> furnished to do so, subject to the following conditions:
>
> The above copyright notice and this permission notice shall be included in all
> copies or substantial portions of the Software.
>
> THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
> IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
> FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
> AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
> LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
> OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
> SOFTWARE.

## Chatterbox

> MIT License
>
> Copyright (c) 2025 Resemble AI
>
> Permission is hereby granted, free of charge, to any person obtaining a copy
> of this software and associated documentation files (the "Software"), to deal
> in the Software without restriction, including without limitation the rights
> to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
> copies of the Software, and to permit persons to whom the Software is
> furnished to do so, subject to the following conditions:
>
> The above copyright notice and this permission notice shall be included in all
> copies or substantial portions of the Software.
>
> THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
> IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
> FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
> AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
> LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
> OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
> SOFTWARE.

## Mage-Flow

> MIT License
>
> Copyright (c) 2026 Microsoft
>
> Permission is hereby granted, free of charge, to any person obtaining a copy
> of this software and associated documentation files (the "Software"), to deal
> in the Software without restriction, including without limitation the rights
> to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
> copies of the Software, and to permit persons to whom the Software is
> furnished to do so, subject to the following conditions:
>
> The above copyright notice and this permission notice shall be included in all
> copies or substantial portions of the Software.
>
> THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
> IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
> FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
> AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
> LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
> OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
> SOFTWARE.
