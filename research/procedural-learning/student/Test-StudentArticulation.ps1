#requires -Version 7.7
# Known answers for made consonants. Needs no evidence files.
$ErrorActionPreference = 'Stop'; Import-Module "$PSScriptRoot/StudentArticulation.psm1" -Force
function Show($Recipe) { ($Recipe.GetEnumerator() | Sort-Object { [int][char]$_.Key } | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ' ' }
$bad = 0; function Check([string] $Name, [bool] $Good) { "$($Good ? 'pass' : 'FAIL')  $Name"; if (!$Good) { $script:bad++ } }
Check 'p is b and t less d, averaged with b and k less g' ((Show (Get-StudentSoundRecipe 'p')) -ceq 'b=1 d=-0.5 k=0.5 t=0.5 ɡ=-0.5')
Check 'a sound left out is not used' ((Show (Get-StudentSoundRecipe 'p' 't')) -ceq 'b=1 k=1 ɡ=-1')
$made = 'p', 'b', 't', 'd', 'k', 'ɡ', 'f', 'v', 'θ', 'ð', 's', 'z', 'm', 'n' | ForEach-Object { $r = Get-StudentSoundRecipe $_; $r -and !$r.ContainsKey($_) -and [Math]::Abs([Linq.Enumerable]::Sum([double[]]@($r.Values)) - 1) -lt 1e-9 }
Check 'fourteen sounds are reached, none from itself, weights sum to one' ($made.Count -eq 14 -and $made -notcontains $false)
Check 'sh and h are not reached' (!(Get-StudentSoundRecipe 'ʃ') -and !(Get-StudentSoundRecipe 'h'))
$refused = $false; try { $null = Get-StudentSoundRecipe 'ʔ' } catch { $refused = $true }; Check 'an undescribed sound is refused' $refused
exit $bad
