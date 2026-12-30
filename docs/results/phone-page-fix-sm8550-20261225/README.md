# The fast-memory page fault on the phone, and the scripts that fixed it

A record from December 25, 2026, OnePlus 11 (SM8550). Not part of the shipping path, and not a harness to build on.

**What the speeds are.** Both packages were older builds, patched by hand after they were built. Each headline figure is the best of 5 turns in one run on one phone: Demucs 384 ms (median 390.4 ms), Chatterbox's vocoder 50.2 ms (median 50.5 ms). They have not been repeated, and they are not speeds of the current source.

The two pages and two phone logs here are copied unchanged from commit `fa24cf4`, on the branch `wip/phone-page-fix`. On this page, only this paragraph, the one above and the link to `Steps.cs` are new. The patch and study scripts were not copied: they stay [at that commit](https://github.com/MansfieldPlumbing/PowerML/tree/fa24cf4/docs/results/phone-page-fix-sm8550-20261225), so keep the branch or a tag on it.

A matrix-unit read names two tiles, and both must lie in one page of fast memory. The test packages asked for no page size, so some reads crossed a page. Demucs crashed for that reason. Chatterbox's vocoder had the same fault in its package.

- [demucs](demucs/README.md): the cause, the fix, and the phone's result.
- [chatterbox-vocoder](chatterbox-vocoder/README.md): the same for the vocoder.
- [`Steps.cs`](https://github.com/MansfieldPlumbing/PowerML/blob/fa24cf4/docs/results/phone-page-fix-sm8550-20261225/Steps.cs): reads the kernels and step lists that both sets of scripts change.

The scripts patch finished packages, at fixed offsets, and their default folders are those of the PC they ran on. The packages hold model weights and are not in this repository. The lasting fix belongs in PSC: ask for the page size, and refuse a matrix step that crosses a page.

The scripts were moved here after they ran. Only the path to `Steps.cs` was changed, and they were not run again.
