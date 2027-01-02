#requires -Version 7.4
<#
.SYNOPSIS
Makes what runs on the phone to take a prompt through the whole of Bonsai 2.5 27B: BonsaiHost.dll with every assembly it stands on, the children's arm64 program, and the kernel's calls. Gives the files' paths.
.DESCRIPTION
PSC compiles all of it; the sources stand in its transfer/hexagon-kernels/bonsai. BonsaiHost.dll is Arena.ps1 and Bonsai.Host.ps1, against the assembly that also makes the layers' files (../bonsai-layers/Use-LayersFixtures.ps1), so the phone makes them itself from the checkpoint that it has. The child's
program and the calls come out of Arena.Program.ps1. Bonsai.Chip.Host.ps1, which the phone's runner starts, only loads the assemblies and binds the C functions.
.EXAMPLE
./experiments/bonsai-host/New-BonsaiHost.ps1 -Psc ../PSC/PSC.ps1 -Out build/bonsai-host
#>
param([Parameter(Mandatory)][string]$Psc, [Parameter(Mandatory)][string]$Out)
$ErrorActionPreference = 'Stop'; $Psc = (Resolve-Path -LiteralPath $Psc).Path; $Out = (New-Item -ItemType Directory -Force -Path $Out).FullName; $programs = "$(Split-Path $Psc)/transfer/hexagon-kernels/bonsai"; $typed = "$programs/../New-TypedAssembly.ps1"; $build = (New-Item -ItemType Directory -Force -Path "$PSScriptRoot/../../build/bonsai-programs").FullName
$layers = & "$PSScriptRoot/../bonsai-layers/Use-LayersFixtures.ps1" -Psc $Psc | Select-Object -Last 1
# what the assembly stands on, from what is loaded now: each once, those that stand on nothing first
$all = [Collections.Generic.List[string]]::new(); $loaded = @{}; foreach ($one in [AppDomain]::CurrentDomain.GetAssemblies()) { if (!$one.IsDynamic -and $one.Location) { $loaded[$one.GetName().Name] = $one } }
function Add-Assembly([string]$name) { $one = $loaded[$name]; if (!$one -or $one.Location.StartsWith($PSHOME) -or $all.Contains($one.Location)) { return }; foreach ($other in $one.GetReferencedAssemblies()) { Add-Assembly $other.Name }; if (!$all.Contains($one.Location)) { $all.Add($one.Location) } }
Add-Assembly ([Reflection.AssemblyName]::GetAssemblyName($layers).Name)
$program = & $typed -Psc $Psc -Name ArenaProgram -Source "$programs/Arena.Program.ps1" -Reference @($all.Where({ $_ -match '(NativeEncoding|ElfEncoding)\.dll$' })) -OutputDirectory $build; [void][Reflection.Assembly]::LoadFrom($program)
[IO.File]::WriteAllBytes("$Out/arena", [ArenaProgram]::Child()); [IO.File]::WriteAllBytes("$Out/libarena-calls.so", [ArenaProgram]::Calls())
$made = & $typed -Psc $Psc -Name BonsaiHost -Source "$programs/Arena.ps1", "$programs/Bonsai.Host.ps1" -Reference $all.ToArray() -OutputDirectory $build
$order = [Collections.Generic.List[string]]::new(); foreach ($one in @($all) + $made) { $name = [Reflection.AssemblyName]::GetAssemblyName($one).Name; [IO.File]::Copy($one, "$Out/$name.dll", $true); $order.Add("$name.dll") }; [IO.File]::WriteAllLines("$Out/assemblies.txt", $order)
foreach ($one in @('arena', 'libarena-calls.so') + $order + 'assemblies.txt') { "$Out/$one" }
