# The same digits in different places: what each number is there, and how it is read.
param([Parameter(Mandatory)][string] $Package)
$ErrorActionPreference = 'Stop'; [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false); . "$PSScriptRoot/../PowerML.ps1"; $script:failed = 0; $front = Open-StudentNumbers (Open-StudentPronunciation ([Reflection.Assembly]::LoadFrom((Resolve-Path $Package))))
foreach ($row in @(
        @('She counted 1984 sheep.', 0, 'Amount', 'one thousand nine hundred eighty four'), @('It happened in 1984.', 0, 'Year', ''), @('In her 2013 memoirs she said so.', 0, '', ''), @('I read 1984 last year.', 0, '', ''),
        @('Call 555 1984.', 1, 'Digits', 'one nine eight four'), @('Henry VIII was king.', 0, 'Order', 'the eighth'), @('She met King Magnus VI there.', 0, 'Order', 'the sixth'), @('World War II ended.', 0, 'Label', 'two'),
        @('He is in room 101.', 0, 'Label', 'one oh one'), @('He flew a 747.', 0, 'Label', 'seven forty seven'), @('He paid 747 dollars.', 0, 'Amount', ''), @('Version 3.10 is newer than 3.9.', 0, 'Version', 'three point ten'), @('It is 3.10 meters long.', -1, '', ''),
        @('It happened on 1/2.', 0, 'Date', 'January second'), @('Add 1/2 a cup.', 0, '', ''), @('The score was 3-2.', 0, 'Span', 'three to two'), @('Malcolm X spoke.', -1, '', ''))) {
    $numbers = $front.Pronounce.Invoke($row[0]).Numbers; $n = $row[1] -lt 0 ? $null : $numbers[$row[1]]; $ok = $row[1] -lt 0 ? !$numbers.Count : ($n.Role -ceq $row[2] -and $n.Said -ceq $row[3]); if (!$ok) { $script:failed++ }
    "$($ok ? 'ok' : 'FAILED') $($row[0]) $($n.Role ? $n.Role : 'left alone') $($n.Said) $($n.Evidence -join '; ')"
}
$v = $front.Pronounce.Invoke('Version 3.10 is newer than 3.9.').Numbers; if ($v[0].CompareTo($v[1]) -le 0) { $script:failed++; 'FAILED 3.10 comes after 3.9' }
"$script:failed failed"; if ($script:failed) { exit 1 }
