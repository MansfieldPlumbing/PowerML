# Puts everything the live generator runs with into one new folder, and live-package.clixml with it: which commit made the library,
# which made the rest, and the SHA-256 of every file. An installer refuses a set with a file missing or another hash.
# -Emission: tools/Export-LiveGenerator.ps1's folder. -Fixture: the folder with the packed PowerML.ps1 and Kokoroku.dll, weights.bin,
# tables.bin and scales.bin; their hashes are recorded, and not which commit packed them. The live input is compiled here from this
# checkout. tables.bin comes out folded for this library.
# -LibraryCommit: for a library from before its folder said (library-source.clixml). Its checkout then counts as not clean.
param([Parameter(Mandatory)][string]$Emission,[Parameter(Mandatory)][string]$Fixture,[Parameter(Mandatory)][string]$OutputDirectory,[string]$Psc,[ValidatePattern('^[0-9a-f]{40}$')][string]$LibraryCommit)
$ErrorActionPreference='Stop'; $root=Split-Path $PSScriptRoot
. (Join-Path $root 'src/jobs/Kokoro.FoldedTables.ps1'); . (Join-Path $root 'src/jobs/Kokoro.PairAverages.ps1'); . (Join-Path $root 'src/jobs/Kokoro.SourceState.ps1')
if(Test-Path -LiteralPath $OutputDirectory){ throw 'Choose a new output directory.' }
if(-not $Psc){ $Psc=Join-Path (Split-Path $root) 'PSC/PSC.ps1' }
$from=Join-Path $Emission 'library-source.clixml'; $library='libkokoro_generator_tail_skel.so'
if(Test-Path -LiteralPath $from){
    if($LibraryCommit){ throw 'This library''s folder already says which commit made it.' }; $made=Import-Clixml -LiteralPath $from
    if($made.SHA256 -cne (Get-FileHash -LiteralPath (Join-Path $Emission $library)).Hash){ throw 'library-source.clixml is about another library.' }
    $source=[ordered]@{Commit=$made.Commit;Clean=[bool]$made.Clean} }
elseif($LibraryCommit){ $source=[ordered]@{Commit=$LibraryCommit;Clean=$false} }
else { throw 'Nothing says which commit made this library. Give -LibraryCommit.' }
$packed=Get-KokoroSourceState $root
$files=[ordered]@{ $library=$Emission; 'live-ring.clixml'=$Emission; 'weights.bin'=$Fixture; 'scales.bin'=$Fixture; 'PowerML.ps1'=$Fixture; 'Kokoroku.dll'=$Fixture; 'Kokoro.LiveSession.ps1'=(Join-Path $root 'src/runspace'); 'Native.Binding.psm1'=(Join-Path $root 'src/runspace') }
foreach($name in $files.Keys){ if(-not (Test-Path -LiteralPath (Join-Path $files[$name] $name))){ throw "No $name in $($files[$name])." } }
$tables=[IO.File]::ReadAllBytes((Resolve-Path -LiteralPath (Join-Path $Fixture 'tables.bin')).Path); $folds=@(Get-KokoroFolds $Emission)
if($pairs=Get-KokoroPairAverages $Emission){ $tables=Add-KokoroPairAverages $tables $pairs }
if($folds.Count){ $tables=Convert-KokoroFoldedTables $tables $folds }
$errors=$null; $tokens=$null; $ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'src/runspace/Kokoro.LiveInput.ps1'),[ref]$tokens,[ref]$errors); if($errors.Count){ throw $errors[0].Message }
$out=(New-Item -ItemType Directory -Path $OutputDirectory).FullName
foreach($name in $files.Keys){ Copy-Item -LiteralPath (Join-Path $files[$name] $name) -Destination $out }
[IO.File]::WriteAllBytes((Join-Path $out 'tables.bin'),$tables)
# The two scripts as a fresh checkout has them, with the line ends .gitattributes sets, whatever an editor left here: the installer takes its own.
foreach($name in 'Kokoro.LiveSession.ps1','Native.Binding.psm1'){ $file=Join-Path $out $name; $raw=[Text.Encoding]::Latin1.GetString([IO.File]::ReadAllBytes($file)); [IO.File]::WriteAllBytes($file,[Text.Encoding]::Latin1.GetBytes(($raw -replace "`r?`n","`r`n"))) }
$null=& $Psc -SourceAst $ast -ClassName KokoroLiveInput -DeclarationsOnly -OutputPath (Join-Path $out 'KokoroLiveInput.dll') -Deterministic
$hashes=[ordered]@{}; foreach($name in $library,'live-ring.clixml','tables.bin','weights.bin','scales.bin','PowerML.ps1','Kokoroku.dll','KokoroLiveInput.dll','Kokoro.LiveSession.ps1','Native.Binding.psm1'){ $hashes[$name]=(Get-FileHash -LiteralPath (Join-Path $out $name)).Hash }
$after=Get-KokoroSourceState $root; if($after.Commit -cne $packed.Commit -or -not $after.Clean){ $packed.Clean=$false }
[ordered]@{Format=1;Library=$source;Packed=$packed;Files=$hashes} | Export-Clixml -LiteralPath (Join-Path $out 'live-package.clixml')
foreach($part in 'Library','Packed'){ $one=$part -ceq 'Library' ? $source : $packed; "$part $($one.Commit) Clean=$($one.Clean)" }; foreach($name in $hashes.Keys){ "$($hashes[$name]) $name" }
