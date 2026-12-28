# Stable Diffusion 1.5, inpainting first

Paints into a hole in a picture, adds new sides to it, or makes one from words. `directml/StableDiffusion.ps1` is one PowerShell file that writes the networks operator by operator and gives them to DirectML itself: no Python, no ONNX. Any Windows graphics card with DirectX 12 and about 4 GB should do.

| File | What it is |
|---|---|
| `directml/StableDiffusion.ps1` | Text encoder, U-Net, both decoders and encoders, LoRA merging, the sampler, and everything around them that inpainting needs |
| `directml/Test-StableDiffusion.ps1` | Checks all six networks on a real DirectML, with no weights downloaded. GitHub runs it on Microsoft's software renderer |
| `directml/Test-Inpaint.ps1` | Checks what happens around the networks, with stand-ins for them. Needs no graphics card |

```powershell
$model = @{ Checkpoint='sd15-inpainting.safetensors'; TokenizerDir='tokenizer'; LoraPath='lcm-lora-sdv1-5.safetensors'; Steps=4 }
./directml/StableDiffusion.ps1 @model -Prompt 'a stone fountain' -InitImage park.png -MaskImage mask.png -OutputPath out.png
./directml/StableDiffusion.ps1 @model -Prompt 'a park in autumn' -InitImage park.png -OutpaintRight 256 -OutputPath wider.png
```

In the mask, white is painted and black is kept.

**The weights are not here, and this repository's licence doesn't cover them.** Use `stable-diffusion-v1-5/stable-diffusion-inpainting` (CreativeML OpenRAIL-M) with `latent-consistency/lcm-lora-sdv1-5` (OpenRAIL++) from Hugging Face, in one `.safetensors` file with the original layer names. An ordinary 1.5 checkpoint works too, by blending. Both licences carry a list of uses that they forbid, and it has to be passed on with the weights.

## What inpainting is made of

- **Mask:** 1 means paint here. The model can only paint whole cells of 8 by 8 pixels.
- **Inpainting model:** 9 channels in, 4 of noise, 1 of mask, and 4 of the picture with the hole blanked. It knows what to match.
- **Blending:** any ordinary model with 4 channels. The kept cells are put back after each step, and that is all it ever hears of them.

How large the step across the rim of the hole is, against a step anywhere in a true picture, so 1.00 is invisible. Measured on made-up pictures for which the perfect model can be written down, 40 of them, four steps:

| | Seam |
|---|---:|
| **Inpainting model** | **0.99** |
| Blending, kept cells put back with the noise of the next step | 1.40 |
| Blending, kept cells put in clean before the first step | 1.56 |
| Blending, kept cells clean at every step | 1.87 |

So: use the inpainting model where there is one.

| Choice | What the script does | What goes wrong otherwise |
|---|---|---|
| Cells | Paints a cell if any of its pixels is masked | By the middle pixel, 10% of the mask stays, and thin strokes vanish |
| Masked picture | Grey over whole painted cells, then through the encoder | Old pixels leak in, and the model goes on with the thing you wanted gone |
| Feather | All of it outside the mask, and the model paints that strip too | The old object shines through |
| Outside the feather | Copies the old bytes | The decoder changes every pixel a little, each time |
| Small masks | `-InpaintFullRes` cuts out a square around the mask and works on that | A face gets 8 cells and turns to mush |
| Strength | 1 replaces. 0.75 keeps about a fifth of what was there | Removing at 0.8 leaves a ghost |
| New sides | Starts from the edge pixels, blurred more the farther out, and repaints 32 pixels of the old picture | The old edge stays as a straight line |

For new sides, keep at least half of the view old picture. A large extension goes in several passes.

## Measured

| What | Against what | |
|---|---|---:|
| Text encoder and both halves of the VAE, real weights, their operators worked out in 32 bits on a processor | Transformers and Diffusers | 116 to 131 dB |
| U-Net, 1,170 operators, made-up weights, the same way | Diffusers | 117 dB |
| All six networks on DirectML in half precision, Microsoft's software renderer | the same operators on a processor | text 53.5, U-Net 52.4, encoder 49.4, decoder 48.2, small encoder 51.7, small decoder 48.7 dB |
| Around the networks: nothing old left under the mask, no byte changed far from it | | 9 of 9 checks |

`Test-StableDiffusion.ps1` runs every network twice. A healthy card gives the same bytes both times; one Radeon Pro V340L at high clocks did not.

**Not yet done:** a finished picture from this version on a real graphics card.

Three things that DirectML would not do, and that the script goes around:

- Softmax over `n, 1, 1, w` was refused on a V340L, so it goes in as `1, 1, n, w`.
- `SPLIT` gave the second reader the first half, so halves are cut out with slices.
- A graph with an operator that nobody reads is refused, so an unused half is never cut out.

## On Hexagon

The U-Net also runs as Hexagon kernels, in a simulator so far: a whole four-step job at 512 by 512 came out 39 dB from the 32-bit picture where it was painted. The general kernels go to PSC. The part that belongs to this model comes here once it has run on a phone.
