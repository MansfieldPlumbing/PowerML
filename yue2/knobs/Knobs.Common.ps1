# Shared by the page's server and the makers: records on disk, the order of the queue, and what a score says about its length.
function Read-Record([string]$Path) { [IO.File]::ReadAllText($Path) | ConvertFrom-Json }

# Written beside and moved into place, so that a reader never sees half a file.
function Write-Whole([string]$Path, [string]$Text) {
    [IO.File]::WriteAllText("$Path.part", $Text)
    for ($try = 0; ; $try++) {
        try { [IO.File]::Move("$Path.part", $Path, $true); return }
        catch [IO.IOException], [UnauthorizedAccessException] { if ($try -ge 20) { throw }; Start-Sleep -Milliseconds 50 }   # on Windows a reader can be holding it
    }
}
function Write-Record([string]$Path, $Value) { Write-Whole $Path (ConvertTo-Json $Value -Depth 8) }

function Get-RoundState([string]$Folder) {
    foreach ($mark in 'done', 'error', 'stopped') { if (Test-Path "$Folder/$mark.txt") { return $mark } }
    'waiting'
}
function Get-NextRound([string]$Rounds) {
    foreach ($folder in Get-ChildItem -LiteralPath $Rounds -Directory | Sort-Object Name) {
        if ((Test-Path "$($folder.FullName)/round.json") -and (Get-RoundState $folder.FullName) -eq 'waiting') { return $folder.FullName }
    }
}

function Limit-Lines([string]$Text) { $Text.Replace("`r", '').Trim() }

# The first lines of a score, for her to go on from. Tempo and meter are always given; without a key she picks one.
function New-ScoreHead($Knobs) {
    $head = "X:1`nT:`nM:$($Knobs.meter)`nL:1/16`nQ:1/4=$($Knobs.tempo)`nV: Vocal clef=treble name=`"Vocal Melody`" snm=`"Vocal`"`nV: Ins clef=treble name=`"Ins Melody`" snm=`"Inst.`"`n"
    $Knobs.key ? "${head}K:$($Knobs.key)`n" : $head
}

# Bars, tempo and codes (25 a second) of a score with "V: Vocal" lines.
function Measure-Score([string]$Abc) {
    $tempo = [regex]::Match($Abc, 'Q:\s*1/4\s*=\s*(\d+)'); $meter = [regex]::Match($Abc, 'M:\s*(\d+)/(\d+)'); $bars = 0
    if (-not $tempo.Success -or -not $meter.Success) { throw 'The score needs a tempo line like Q:1/4=96 and a meter line like M:4/4.' }
    foreach ($line in ($Abc -split "V: Vocal`n" | Select-Object -Skip 1)) {
        $line = ($line -split "`n")[0]; $bars += [regex]::Matches($line, '\|').Count; foreach ($rest in [regex]::Matches($line, 'Z(\d+)\|')) { $bars += [int]$rest.Groups[1].Value - 1 }
    }
    $beats = [int]$meter.Groups[1].Value * 4 / [int]$meter.Groups[2].Value
    [pscustomobject]@{ Bars = $bars; Tempo = [int]$tempo.Groups[1].Value; Codes = [int][Math]::Round($bars * $beats * 60 * 25 / [int]$tempo.Groups[1].Value) }
}
