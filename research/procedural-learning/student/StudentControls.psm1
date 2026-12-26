#requires -Version 7.7
# Relationships between controls and the 512-channel field, held with their evidence, the places they were
# tried, the cases against them and, where one holds, a procedure that runs. Providence owns the derivation.
$ErrorActionPreference = 'Stop'

# One claim and the trials that bear on it. A trial counts for the claim when Value is under Bound.
class StudentControlTrials {
    [string] $Claim
    [string] $Checksum
    [string[]] $Cases
    [string[]] $Sentences
    [double[]] $Values
    [double[]] $Bounds
    [string] $PushPath = ''
    [StudentControlJudgment] ObserveJudgment() { return Get-StudentControlJudgment $this }
}

class StudentControlJudgment {
    [StudentControlTrials] $Trials
    [string] $Status
    [int] $For
    [int] $Against
    [double] $Tail
    # Where it was tried. Nothing is claimed beyond these sentences and cases.
    [string[]] $Domain
    [string[]] $Counterexamples
    [StudentControlProcedure] ObserveProcedure() { return Open-StudentControlProcedure $this }
}

# The pushes of a supported claim, ready to be played. Reach symbols by 512, starting Before symbols ahead of the word.
class StudentControlProcedure {
    [StudentControlJudgment] $Judgment
    [string] $Checksum
    [int] $Reach
    [int] $Before
    [System.Collections.Generic.Dictionary[string, float[]]] $Pushes
    # Lay the pushes named by keys over a copy of the states. Word is the symbol that the word begins at.
    [float[]] Play([type] $operation, [float[]] $states, [int] $word, [string[]] $keys) {
        $made = [float[]]$states.Clone()
        foreach ($key in $keys) {
            if (!$this.Pushes.ContainsKey($key)) { throw "No push was acquired for '$key'." }
            $operation::Push($made, $this.Pushes[$key], $word - $this.Before, $this.Reach, 1)
        }
        return $made
    }
}

function Get-StudentControlJudgment([StudentControlTrials] $Trials) {
    $for = 0; $against = [Collections.Generic.List[string]]::new()
    for ($i = 0; $i -lt $Trials.Values.Length; $i++) { if ($Trials.Values[$i] -lt $Trials.Bounds[$i]) { $for++ } else { $against.Add($Trials.Cases[$i]) } }
    # Two-sided sign test. 0.01 is the investigator's bound.
    $all = $for + $against.Count; $tail = 0.0; $term = [Math]::Pow(0.5, $all)
    for ($k = 0; $k -le [Math]::Min($for, $against.Count); $k++) { $tail += $term; $term *= ($all - $k) / ($k + 1) }
    $tail = [Math]::Min(1.0, 2 * $tail)
    [StudentControlJudgment]@{ Trials = $Trials; For = $for; Against = $against.Count; Tail = $tail; Counterexamples = $against.ToArray()
        Domain = [string[]]@($Trials.Sentences | Select-Object -Unique); Status = $tail -ge 0.01 ? 'undecided' : $for -gt $against.Count ? 'supported' : 'contradicted' }
}

function Open-StudentControlProcedure([StudentControlJudgment] $Judgment) {
    if ($Judgment.Status -cne 'supported' -or !$Judgment.Trials.PushPath) { return $null }
    $bytes = [IO.File]::ReadAllBytes($Judgment.Trials.PushPath); $reader = [IO.BinaryReader]::new([IO.MemoryStream]::new($bytes)); $count = $reader.ReadInt32(); $reach = 10
    $procedure = [StudentControlProcedure]@{ Judgment = $Judgment; Reach = $reach; Before = 3; Pushes = [Collections.Generic.Dictionary[string, float[]]]::new([StringComparer]::Ordinal)
        Checksum = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)) }
    for ($i = 0; $i -lt $count; $i++) { $key = $reader.ReadString(); $push = [float[]]::new(512 * $reach); [Buffer]::BlockCopy($reader.ReadBytes(4 * $push.Length), 0, $push, 0, 4 * $push.Length); $procedure.Pushes.Add($key, $push) }
    $procedure
}

# Trials from a table of observations. Value and Bound are scripts over a row.
function Read-StudentControlTrials {
    param([Parameter(Mandatory)][string] $Path, [Parameter(Mandatory)][string] $Claim, [Parameter(Mandatory)][scriptblock] $Case,
        [Parameter(Mandatory)][scriptblock] $Sentence, [Parameter(Mandatory)][scriptblock] $Value, [Parameter(Mandatory)][scriptblock] $Bound, [scriptblock] $Where = { $true }, [string] $PushPath)
    $rows = @(Import-Csv -LiteralPath $Path | Where-Object $Where)
    [StudentControlTrials]@{ Claim = $Claim; Checksum = (Get-FileHash -LiteralPath $Path).Hash; PushPath = $PushPath
        Cases = [string[]]@($rows | ForEach-Object $Case); Sentences = [string[]]@($rows | ForEach-Object $Sentence)
        Values = [double[]]@($rows | ForEach-Object $Value); Bounds = [double[]]@($rows | ForEach-Object $Bound) }
}

Export-ModuleMember -Function Read-StudentControlTrials
