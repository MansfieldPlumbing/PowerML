# Chatterbox's vocoder on the phone: it runs, with a page size of 4 MB

December 25, 2026, OnePlus 11 (CPH2451, SM8550). The patched copy of `Chatterbox-phone-test.zip` (SHA-256 `ED713ADC...`) runs to the end. All 1,105,920 numbers it gives back equal `expected.bin`, on one thread and on six.

| | One thread | Six threads |
|---|---:|---:|
| Best turn, 5.12 s of speech | 135.7 ms | 50.2 ms |
| Against playing time | 38 times | 102 times |

This is the vocoder only, on the one sentence that is packed in the test.

## What was changed

The package had the same fault as Demucs: the wrapper passes 0 as the page size of `compute_resource_attr_set_vtcm_param_v2`, and a matrix-unit read names two tiles that must lie in one page of fast memory.

- 150 of the 2,262 matrix steps (447 tiles) have a pair that crosses the 2 MB mark. None crosses 4 MB.
- So only the request changed: all 8 MB (it was 7.5 MB), with a page size of 4 MB. That is six bytes in each library, made by `work/New-PagedPackage.ps1`. The weights and the step lists are as they came, and nothing is copied or moved, unlike in Demucs.
- The package as it came was not run on the phone, so that it would have crashed is inferred from Demucs, not seen.

## At the source

- Pass the page size in the wrapper, and ask for 8 MB.
- Have the builder refuse a matrix step whose pair crosses 4 MB. This layout passes today, but another length or layout may not.

## Still needed to go on from here

- The source that builds this package. It is not in either repo's branches, nor in the handoff zips.
- The text model's weights. Only `s3gen_meanflow.safetensors` is on this PC, which holds the vocoder and the stage that makes the mel.
