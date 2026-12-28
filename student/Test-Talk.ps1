#requires -Version 7.7
<#
.SYNOPSIS
A talk gives the same speech however its text arrives and whoever reads it.
.DESCRIPTION
The same text whole, in pieces of several sizes, and one paragraph to a worker, compared as field, pitch and noise bit for bit. Then a
voice that runs dry in mid-sentence, an endless paragraph, and a sentence too long to be read at once. Nothing is played.
.EXAMPLE
./student/Test-Talk.ps1 -Package ../Kokoroku-pair/Kokoroku.dll
#>
param([Parameter(Mandatory)][string] $Package)
$ErrorActionPreference = 'Stop'; $script = Join-Path (Split-Path (Resolve-Path $Package).Path) 'PowerML.ps1'; if (![IO.File]::Exists($script)) { $script = "$PSScriptRoot/../PowerML.ps1" }
. $script; $system = Open-Kokoro $script; $script:failed = 0
function Assert-Case([string] $Name, [bool] $Pass, [string] $Seen = '') { if (!$Pass) { $script:failed++ }; "$($Pass ? 'PASS' : 'FAIL') $Name$($Seen ? ": $Seen" : '')" }
function Get-Digest([float[]] $Values) { $bytes = [byte[]]::new(4 * $Values.Length); [Buffer]::BlockCopy($Values, 0, $bytes, 0, $bytes.Length); [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).Substring(0, 12) }
function Get-Pieces($Talk, [switch] $Now, [int] $Threads = 1) { while ($p = Step-KokoroTalk $Talk -Now:$Now -Threads $Threads) { [pscustomobject]@{ At = $p.At; Ticks = $p.F0.Length; Rest = $p.Rest; Digest = "$(Get-Digest $p.Field) $(Get-Digest $p.F0) $(Get-Digest $p.N)"; Piece = $p } } }
function Get-Talk([string] $Text, [int] $Size, [int] $Threads = 1) { $talk = Open-KokoroTalk $system; for ($at = 0; $at -lt $Text.Length; $at += $Size) { $n = [Math]::Min($Size, $Text.Length - $at); Add-KokoroTalk $talk $Text.Substring($at, $n) -End:($at + $n -eq $Text.Length); Get-Pieces $talk -Threads $Threads } }
function Get-Shape($Pieces) { [string]::Join('|', @($Pieces | ForEach-Object { "$($_.At) $($_.Ticks) $($_.Rest) $($_.Digest)" })) }

$text = @'
"Is the ferry late again?" asked Mr. Hill. The ferry was late, and nobody on the pier could say why.
He had 12 letters in his bag. "Wait here," she said, "and keep the letters dry." The rain came at 5 o'clock! Nobody moved.
A dog barked at the ferry, once... Then the lamp on the pier went out.

"Now what?" The old man laughed. He had seen the ferry come home in worse weather than this, and he said so.
'@
$whole = @(Get-Talk $text $text.Length); $shape = Get-Shape $whole; "$($text.Length) characters, $($whole.Length) pieces, $((($whole | Measure-Object Ticks -Sum).Sum / 80).ToString('F1')) s"
foreach ($size in 7, 90) { Assert-Case "pieces of $size characters give the same" ((Get-Shape @(Get-Talk $text $size 2)) -ceq $shape) }
$at = 0; $parts = @(foreach ($part in Split-KokoroTalk $text) { $talk = Open-KokoroTalk $system $part.Before; Add-KokoroTalk $talk $part.Text -End; $last = 0; foreach ($p in Get-Pieces $talk) { $last = $p.At + $p.Ticks; $p.At += $at; $p }; $at += $last })
Assert-Case 'a paragraph to a worker gives the same' ((Get-Shape $parts) -ceq $shape)

$talk = Open-KokoroTalk $system; $kept = @(); $steps = foreach ($part in 'The boat was ', 'old, but the ca', 'ptain would not ', 'sell it. He ', 'loved it.') { Add-KokoroTalk $talk $part -End:($part -ceq 'loved it.'); $new = @(Get-Pieces $talk -Now); $kept += $new; [int]($new | Measure-Object Ticks -Sum).Sum }
Assert-Case 'an unfinished sentence is spoken when the voice runs dry' (@($steps.Where({ $_ -gt 20 })).Count -eq 5) "$steps ticks"
$at = 0; $joined = $true; foreach ($p in $kept) { $joined = $joined -and $p.At -eq $at -and $p.Digest -ceq "$(Get-Digest $p.Piece.Field) $(Get-Digest $p.Piece.F0) $(Get-Digest $p.Piece.N)"; $at += $p.Ticks }
Assert-Case 'its pieces follow each other and stay as they were given' $joined

$talk = Open-KokoroTalk $system; $most = 0; for ($i = 0; $i -lt 30; $i++) { Add-KokoroTalk $talk 'The door was open and she went in. '; $null = @(Get-Pieces $talk); $most = [Math]::Max($most, $talk.Paragraphs[0].Buffer.Length) }
Assert-Case 'a paragraph without an end keeps only what is in view' ($most -lt 600) "$most characters at most of $(30 * 35)"
$long = [string]::Join(', ', @('the wind blew over the hill') * 18); $long = [Text.StringBuilder]::new('First ').Append($long).Append('.').ToString()
$one = Get-Shape @(Get-Talk $long $long.Length); Assert-Case 'a sentence too long to be read at once is spoken, and pieces give the same' ($one.Length -gt 0 -and (Get-Shape @(Get-Talk $long 50)) -ceq $one) "$($long.Length) characters"
Assert-Case 'marks without a word are silent' (!@(Get-Talk "...`n`n* * *" 100).Count)
"$script:failed failed"; exit ($script:failed ? 1 : 0)
