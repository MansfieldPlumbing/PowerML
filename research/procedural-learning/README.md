# Front end experiments from ProceduralLearning

A record, not a starting point. These are the last four commits of the retired ProceduralLearning repository (branch `text-encoder-procedure`, `50504b1` to `318196e`, December 19, 2026), which were never pushed there. The first commit here holds the files they build on, as they stood at `ade2951`. The four commits follow with their own messages.

- **Consonants from voicing and place:** `student/StudentArticulation.psm1`, `docs/results/consonants-from-articulation-20261219.md`
- **The second text window in two shares:** `student/StudentBentOperation.ps1`, `docs/results/window-in-two-shares-20261219.md`
- **The field step, each product as often as its inputs change:** `student/StudentFieldOperation.ps1`, `docs/results/front-end-against-stock-20261219.md`. `Kokoroku.ps1` on main already holds this operation.
- **What the field step lacks, and how small the decoder can be:** `docs/results/field-step-against-the-decoder-20261219.md`

Reports may name files that stayed in ProceduralLearning. The evidence they cite is not in either repository.

## Tests

```powershell
$at = './research/procedural-learning/student'
& $at/Test-StudentArticulation.ps1
& $at/Test-StudentText.ps1 -PscPath <PSC.ps1> -PscRuntime <runtime folder of the same PSC>
& $at/Test-StudentField.ps1 -PscPath <PSC.ps1> -PscRuntime <runtime folder of the same PSC>
```
