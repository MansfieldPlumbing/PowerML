# PSC's compiled HexagonExecution faculty (StepList, Weave), which the kernel scripts of PSC's transfer/hexagon-kernels stand on since it left them. Dot-source this after the
# pinned base's Invoke-HexagonDevelopment.ps1, which sets $script:Psc, and before those scripts. It is built once for a PSC and a base and kept beside the base's other faculties.
# -Out, a library's own folder, is where it used to be built again each time; it isn't used any more.
. "$PSScriptRoot/../../src/hexagon/PowerML.Execution.ps1"
function Import-HexagonExecution([string]$Out) { Import-PowerMLExecution $script:PowerML }
