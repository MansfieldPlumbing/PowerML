#requires -Version 7.7
# Scores a package's pronunciations against the qualification sets. The expected readings come from WordNet, Moby or
# regular word endings, never from stock Heart, so a score says nothing about numerical agreement with it.
param(
    [Parameter(Mandatory)][string] $PackagePath,
    # Score the retained readings. Without it the package's shipping pronunciation is scored.
    [switch] $Candidate,
    [string[]] $Set = @("$PSScriptRoot/../phonemizer/corpora/pronunciation-qualification.tsv", "$PSScriptRoot/../phonemizer/corpora/pronunciation-qualification-fresh.tsv"),
    [switch] $PassThru
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../PowerML.ps1"
$package = [Reflection.Assembly]::LoadFile((Resolve-Path $PackagePath).Path)
$shipping = Open-StudentPronunciation $package; $front = $shipping
if ($Candidate) { $front = Open-StudentReadings $shipping (Read-StudentReadings ([Text.Encoding]::UTF8.GetString((Read-HeartResource $package 'HeartReadings.tsv')))) }
$broken = 0
$rows = foreach ($path in $Set) {
    foreach ($case in Import-Csv -LiteralPath $path -Delimiter "`t") {
        $result = @($front.Pronounce.Invoke($case.Text))[0]
        # Each word's span must still hold its pronunciation after the words before it changed length.
        foreach ($token in $result.Tokens) { if ($token.Pron -and $null -ne $token.EmissionStart -and $result.KokoroPhones.Substring($token.EmissionStart, $token.Pron.Length) -cne $token.Pron) { $broken++ } }
        $token = @($result.Tokens).Where({ $_.Word -ieq $case.Word }, 'First')
        $said = $token ? [string]$token[0].Pron : ''; $expected = $case.Expected.Split('|')
        $decision = @($result.Decisions).Where({ $_ -and $_.Word -ieq $case.Word }, 'First')
        [pscustomobject]@{
            Set = [IO.Path]::GetFileNameWithoutExtension($path); Kind = $case.Kind; Word = $case.Word; Text = $case.Text; Expected = $case.Expected; Said = $said
            # More than one expected reading means the sentence does not settle it, and either is accepted.
            Right = [bool]@($expected.Where({ Test-StudentSameReading $said $_ })).Count
            Status = $decision ? $decision[0].Status : 'Shipping'; Basis = $decision ? $decision[0].Basis : ''
        }
    }
}
if ($PassThru) { return $rows }
foreach ($one in $rows | Group-Object Set) {
    $one.Name
    $one.Group | Group-Object Kind | ForEach-Object { '  {0,-13} {1,3} of {2}' -f $_.Name, @($_.Group.Where({ $_.Right })).Count, $_.Count }
    '  {0,-13} {1,3} of {2}' -f 'all', @($one.Group.Where({ $_.Right })).Count, $one.Count
    $one.Group.Where({ !$_.Right }) | ForEach-Object { "  wrong: $($_.Word) $($_.Said), expected $($_.Expected) [$(("$($_.Status) $($_.Basis)").Trim())] $($_.Text)" }
}
"words whose span does not hold their pronunciation: $broken"
exit [int]($broken -gt 0)
