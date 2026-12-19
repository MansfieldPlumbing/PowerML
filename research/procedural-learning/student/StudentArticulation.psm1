#requires -Version 7.7
# Consonants made from other consonants through place, manner and voicing. The result is a recipe: weights over sounds that sum to one.
# It is meant for the symbol table that a text encoder reads. The same sums on the encoder output are unreliable, fricatives most of all.
$ErrorActionPreference = 'Stop'

# Textbook description, written by hand.
$script:Sounds = [Collections.Generic.Dictionary[string, string[]]]::new([StringComparer]::Ordinal)
foreach ($row in 'p lips stop no', 'b lips stop yes', 't ridge stop no', 'd ridge stop yes', 'k back stop no', 'ɡ back stop yes', 'ʧ palate affricate no',
    'ʤ palate affricate yes', 'f lips fricative no', 'v lips fricative yes', 'θ teeth fricative no', 'ð teeth fricative yes', 's ridge fricative no',
    'z ridge fricative yes', 'ʃ palate fricative no', 'h throat fricative no', 'm lips nasal yes', 'n ridge nasal yes', 'ŋ back nasal yes',
    'w lips glide yes', 'ɹ ridge glide yes', 'j palate glide yes', 'l ridge side yes') { $part = $row.Split(' '); $script:Sounds[$part[0]] = $part[1..3] }

function Find-StudentSound([string[]] $Features, [string[]] $Hidden) {
    foreach ($key in $script:Sounds.Keys) { if ($key -cnotin $Hidden -and [Linq.Enumerable]::SequenceEqual($script:Sounds[$key], $Features)) { return $key } }
}

# Each way starts from a sound that differs in one dimension and adds a movement in that dimension, seen between two other sounds.
function Get-StudentSoundWay([string] $Sound, [string[]] $Hidden) {
    $want = $script:Sounds[$Sound]
    foreach ($pair in @(0, 1), @(0, 2), @(1, 2)) {
        $kept = 3 - $pair[0] - $pair[1]
        $one = foreach ($key in $script:Sounds.Keys) { $f = $script:Sounds[$key]; if ($key -cnotin $Hidden -and $f[$pair[0]] -cne $want[$pair[0]] -and $f[$pair[1]] -ceq $want[$pair[1]] -and $f[$kept] -ceq $want[$kept]) { $key } }
        $two = foreach ($key in $script:Sounds.Keys) { $f = $script:Sounds[$key]; if ($key -cnotin $Hidden -and $f[$pair[0]] -ceq $want[$pair[0]] -and $f[$pair[1]] -cne $want[$pair[1]] -and $f[$kept] -ceq $want[$kept]) { $key } }
        foreach ($a in $one) { foreach ($b in $two) {
            $both = [string[]]$want.Clone(); $both[$pair[0]] = $script:Sounds[$a][$pair[0]]; $both[$pair[1]] = $script:Sounds[$b][$pair[1]]
            $from = Find-StudentSound $both $Hidden
            if ($from) { [pscustomobject]@{ Start = $a; To = $b; From = $from; Kept = ('place', 'manner', 'voicing')[$kept] } }
        } }
    }
}

<#
.SYNOPSIS
Weights over other sounds that make one sound, or nothing when no relationship reaches it.
.DESCRIPTION
Ways inside one manner are averaged. Where there are none, every way is. Sounds named in Without are not used either.
#>
function Get-StudentSoundRecipe([Parameter(Mandatory)][string] $Sound, [string[]] $Without = @()) {
    if (!$script:Sounds.ContainsKey($Sound)) { throw "'$Sound' has no description." }
    $ways = @(Get-StudentSoundWay $Sound (@($Sound) + $Without)); $inside = @($ways | Where-Object Kept -CEQ 'manner'); if ($inside) { $ways = $inside }
    if (!$ways) { return }
    $recipe = [Collections.Generic.Dictionary[string, double]]::new([StringComparer]::Ordinal)
    foreach ($way in $ways) { foreach ($term in @($way.Start, 1), @($way.To, 1), @($way.From, -1)) { $sum = 0.0; $null = $recipe.TryGetValue($term[0], [ref]$sum); $recipe[$term[0]] = $sum + $term[1] / $ways.Count } }
    $recipe
}

Export-ModuleMember -Function Get-StudentSoundRecipe
