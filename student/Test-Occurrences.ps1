# Words as objects in a sentence: whether each is a name, who it is, how it is said and why.
param([Parameter(Mandatory)][string] $Package)
$ErrorActionPreference = 'Stop'; [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false); . "$PSScriptRoot/../PowerML.ps1"; $script:failed = 0; $assembly = [Reflection.Assembly]::LoadFrom((Resolve-Path $Package))
$name = @($assembly.GetManifestResourceNames().Where({ $_.EndsWith('HeartReadings.tsv') }))[0]; $table = Read-StudentReadings ([IO.StreamReader]::new($assembly.GetManifestResourceStream($name)).ReadToEnd()); $shipping = Open-StudentPronunciation $assembly
$front = Open-StudentOccurrences (Open-StudentNames (Open-StudentReadings $shipping $table)) $shipping.Pronounce.Method.DeclaringType.Assembly.GetType('Lexicon', $true) ([IO.File]::ReadAllLines("$PSScriptRoot/names.txt"))
function Assert-Word([string] $What, [string[]] $Before, [string] $Sentence, [int] $Which, [string] $Name, [string] $Who, [string] $Sound) {
    & $front.Forget; foreach ($s in $Before) { $null = $front.Pronounce.Invoke($s) }; $w = $front.Pronounce.Invoke($Sentence).Words[$Which]
    $is = $w.Status -cne 'Resolved' ? '?' : $w.IsProperName() ? 'name' : 'word'; $person = $w.Referent ? (@($w.Referent.Names) + $w.Referent.Surname) -join ' ' : ''
    $ok = $is -ceq $Name -and $person -ceq $Who -and (!$Sound -or $w.Pronunciations[0].Replace('ˈ', '') -ceq $Sound); if (!$ok) { $script:failed++ }; "$($ok ? 'ok' : 'FAILED') $What`: '$Sentence' $($w.Text) is $is $person $($w.Pronunciations[0]), because $($w.Evidence -join '; ')"
}
$red = 'ɹɛd'; $reed = 'ɹid'; $report = 'Major Read read the report.'
Assert-Word 'the title' @() $report 0 word ''
Assert-Word 'the name, sound not stated' @() $report 1 name 'Major Read' $reed
Assert-Word 'the verb' @() $report 2 word '' $red
Assert-Word 'the name, sound stated' @('Major Read, pronounced like red, lived upstairs.', 'It rained all day.') $report 1 name 'Major Read' $red
Assert-Word 'known by surname alone' @($report) 'Nobody had seen Read since noon.' 3 name 'Major Read'
Assert-Word 'a name, but which of two' @($report, 'Doctor Read left.') 'Nobody had seen Read since noon.' 3 name ''
Assert-Word 'a name, but nobody known' @() 'Nobody had seen Sutton since noon.' 3 name ''
Assert-Word 'cannot say' @() 'Read said nothing.' 0 '?' ''
Assert-Word 'plain verb after did' @() 'Did Major Read read it?' 3 word '' $reed
Assert-Word 'plain verb after suggested' @() 'She suggested Sutton read it.' 3 word '' $reed
Assert-Word 'after have' @() 'She has not read the report.' 3 word '' $red
Assert-Word 'they read could be either' @() 'They read the report.' 1 word '' $reed
Assert-Word 'you is never a name' @() 'You never read about it.' 2 word '' $reed
Assert-Word 'the town' @() 'He lived in Reading for years.' 3 name '' 'ɹɛɾɪŋ'
"$script:failed failed"; if ($script:failed) { exit 1 }
