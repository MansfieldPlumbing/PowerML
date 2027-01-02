#requires -Version 7.7
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'

# Static inspection of PSC-emitted V73 words. No device or instruction execution.
function Get-HandshakeWord {
    param([byte[]]$Image, [long]$At)
    return [long][BitConverter]::ToUInt32($Image, [int]$At)
}
function Get-HandshakeBranchTarget {
    param([long]$Word, [long]$Pc)
    if (($Word -band 0xFF201C01L) -ne 0x5C000000L) { throw 'Expected jump-p encoding.' }
    $immediate = ((($Word -shr 23) -band 1) -shl 14) -bor ((($Word -shr 22) -band 1) -shl 13) -bor
        ((($Word -shr 16) -band 31) -shl 8) -bor ((($Word -shr 13) -band 1) -shl 7) -bor (($Word -shr 1) -band 127)
    if (($immediate -band 0x4000) -ne 0) { $immediate -= 0x8000 }
    return $Pc + 4*$immediate
}
function Get-HandshakeMemoryOffset {
    param([long]$Word, [bool]$Store)
    $low = if ($Store) { ($Word -band 255) -bor ((($Word -shr 13) -band 1) -shl 8) } else { ($Word -shr 5) -band 511 }
    $immediate = $low -bor ((($Word -shr 25) -band 3) -shl 9)
    if (($immediate -band 0x400) -ne 0) { $immediate -= 0x800 }
    return 4*$immediate
}
function Get-HandshakeImmediate {
    param([long]$Word)
    return ((($Word -shr 5) -band 511) -bor ((($Word -shr 16) -band 31) -shl 9) -bor ((($Word -shr 22) -band 3) -shl 14))
}
function Assert-HandshakeAddImmediate {
    param([long]$Word, [int]$Destination, [int]$Source, [int]$Value)
    $immediate = (($Word -shr 5) -band 511) -bor ((($Word -shr 21) -band 127) -shl 9)
    if (($immediate -band 32768) -ne 0) { $immediate -= 65536 }
    if (($Word -band 31) -ne $Destination -or (($Word -shr 16) -band 31) -ne $Source -or $immediate -ne $Value) {
        throw 'Incorrect handshake address calculation.'
    }
}
function Assert-HandshakeComparison {
    param([long]$Word, [ValidateSet('eq','gtu')][string]$Kind, [int]$Left, [int]$Right)
    $opcode = if ($Kind -eq 'eq') { 0xF2000000L } else { 0xF2600000L }
    if (($Word -band 0xFFE020FCL) -ne $opcode -or ($Word -band 3) -ne 0 -or
        (($Word -shr 16) -band 31) -ne $Left -or (($Word -shr 8) -band 31) -ne $Right) {
        throw "Incorrect $Kind comparison of r$Left and r$Right."
    }
}
function Assert-HandshakeBranch {
    param([object]$Instruction, [long]$Target)
    if ((($Instruction.Word -shr 8) -band 3) -ne 0 -or
        (Get-HandshakeBranchTarget $Instruction.Word $Instruction.Pc) -ne $Target) { throw 'Incorrect p0 branch target.' }
}
function Assert-HandshakeMemory {
    param([long]$Word, [bool]$Store, [int]$Register, [int]$Offset)
    $registerAt = if ($Store) { ($Word -shr 8) -band 31 } else { $Word -band 31 }
    if ((($Word -shr 16) -band 31) -ne 5 -or $registerAt -ne $Register -or
        (Get-HandshakeMemoryOffset $Word $Store) -ne $Offset) { throw "Incorrect handshake memory access at offset $Offset." }
}
function Test-HandshakeConditions {
    param([int]$Blocks, [int]$StartRemaining)
    foreach ($signal in 0,1,8640,16383,16384,-1) {
        $starts = 0; $acks = 0; $previous = 0
        for ($completed=0; $completed -lt $Blocks; $completed++) {
            $remaining = $Blocks-$completed
            if ($remaining -eq $StartRemaining) {
                if ($completed -ne 1) { throw 'Start condition is not after the first panel.' }
                $starts++
            }
            $flag = [int]($signal -ge 0 -and $completed -ge $signal)
            if ($flag -ne 0 -and !($previous -gt 0)) { $previous = $remaining; $acks++ }
            $expectedNow = [int]($signal -ge 0 -and $completed -ge $signal)
            if ($acks -ne $expectedNow) { throw "First acknowledgement timing differs at $completed." }
        }
        $expectedAcks = [int]($signal -ge 0 -and $signal -lt $Blocks)
        $expectedRemaining = if ($expectedAcks) { $Blocks-$signal } else { 0 }
        if ($starts -ne 1 -or $acks -ne $expectedAcks -or $previous -ne $expectedRemaining) { throw "Incorrect signal boundary $signal." }
        "SignalAfter=$signal StartConditions=$starts AckConditions=$acks Remaining=$previous"
    }
    foreach ($previous in 0,1,16384,4294967295L) {
        foreach ($flag in 0,1,2) {
            $ack = $flag -ne 0 -and !($previous -gt 0)
            if ($ack -ne ($flag -ne 0 -and $previous -eq 0)) { throw 'Incorrect acknowledgement truth table.' }
        }
    }
}

$directory = Join-Path ([IO.Path]::GetTempPath()) ('bank-switch-handshake-' + [Guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($directory)
try {
    if (![BitConverter]::IsLittleEndian) { throw 'The V73 ELF requires little-endian word inspection.' }
    # Inspect the same typed steps and ELF bytes produced by the ordinary build.
    . (Join-Path $PSScriptRoot 'Build-BankSwitch.ps1') -OutputDirectory $directory -Blocks 16384 -Overlap | Out-Null
    $first = $library.Layout.Labels['bank_block']
    $last = $library.Layout.Labels['bank_no_ack']
    if ($last -le $first) { throw 'Invalid handshake label range.' }
    $blockLabels = @(for ($index=0; $index -lt $typed.Length; $index++) { if ($typed[$index].Name -eq 'bank_block') { $index } })
    $loopBranches = @(for ($index=0; $index -lt $typed.Length; $index++) { if ($typed[$index].Label -eq 'bank_block') { $index } })
    if ($blockLabels.Count -ne 1 -or $loopBranches.Count -ne 1) { throw 'Expected one block label and one loop back edge.' }
    $blockIndex = $blockLabels[0]; $loopIndex = $loopBranches[0]
    $initial = @(
        for ($index=$blockIndex-3; $index -lt $blockIndex; $index++) {
            $word = Get-HandshakeWord $library.Bytes ($library.Entry+$library.Layout.At[$index])
            [pscustomobject]@{ Op=([HexagonEncoder]::Find($script:Hexagon,$word)).Name; Word=$word }
        }
    )
    if ($initial[0].Op -ne 'lo' -or $initial[1].Op -ne 'hi' -or $initial[2].Op -ne 'imm' -or
        (($initial[0].Word -shr 16) -band 31) -ne 24 -or (($initial[1].Word -shr 16) -band 31) -ne 24) { throw 'Unexpected loop initialization.' }
    $low = ($initial[0].Word -band 0x3FFF) -bor ((($initial[0].Word -shr 22) -band 3) -shl 14)
    $high = ($initial[1].Word -band 0x3FFF) -bor ((($initial[1].Word -shr 22) -band 3) -shl 14)
    if (($low -bor ($high -shl 16)) -ne 16384) { throw 'Incorrect encoded loop count.' }
    $back = @(
        for ($index=$loopIndex-3; $index -le $loopIndex; $index++) {
            $word = Get-HandshakeWord $library.Bytes ($library.Entry+$library.Layout.At[$index])
            [pscustomobject]@{ Op=([HexagonEncoder]::Find($script:Hexagon,$word)).Name; Word=$word; Pc=$library.Layout.At[$index] }
        }
    )
    $decrement = (($back[0].Word -shr 5) -band 511) -bor ((($back[0].Word -shr 21) -band 127) -shl 9)
    if ($back[0].Op -ne 'addi' -or $decrement -ne 65535 -or ($back[0].Word -band 31) -ne 24 -or
        (($back[0].Word -shr 16) -band 31) -ne 24 -or $back[1].Op -ne 'imm' -or
        ($back[1].Word -band 31) -ne 0 -or (Get-HandshakeImmediate $back[1].Word) -ne 0 -or
        $back[2].Op -ne 'gtu' -or $back[3].Op -ne 'jump-p') { throw 'Unexpected encoded loop decrement or back edge.' }
    Assert-HandshakeComparison $back[2].Word 'gtu' 24 0
    Assert-HandshakeBranch $back[3] $first

    $code = [Collections.Generic.List[object]]::new()
    for ($index=0; $index -lt $typed.Length; $index++) {
        $pc = $library.Layout.At[$index]
        if ($pc -lt $first -or $pc -ge $last -or $script:Hexagon.All.get_Item($typed[$index].Op).Bytes -eq 0) { continue }
        $word = Get-HandshakeWord $library.Bytes ($library.Entry+$pc)
        $decoded = [HexagonEncoder]::Find($script:Hexagon,$word)
        if ($decoded.Name -ne $script:Hexagon.All.get_Item($typed[$index].Op).Name -or
            (($word -shr 14) -band 3) -ne 3) { throw "Unexpected opcode or packet at $pc." }
        $code.Add([pscustomobject]@{ Op=$decoded.Name; Word=$word; Pc=$pc })
    }
    $expectedOps = 'addi','lo','hi','eq','jump-p','eq','jump-p','imm','store','addi','dccleana','syncht',
        'dcinva','syncht','load','imm','eq','jump-p','load','gtu','jump-p','hwticks','store-d','store',
        'addi','dccleana','addi','dccleana','syncht'
    if (($code.Op -join ',') -ne ($expectedOps -join ',')) { throw 'Handshake instruction order changed.' }
    $threshold = ($code[1].Word -band 0x3FFF) -bor ((($code[1].Word -shr 22) -band 3) -shl 14)
    $upper = ($code[2].Word -band 0x3FFF) -bor ((($code[2].Word -shr 22) -band 3) -shl 14)
    if ((($code[1].Word -shr 16) -band 31) -ne 6 -or (($code[2].Word -shr 16) -band 31) -ne 6 -or
        $threshold -ne 16383 -or $upper -ne 0 -or ($code[7].Word -band 31) -ne 6 -or
        (Get-HandshakeImmediate $code[7].Word) -ne 1 -or ($code[15].Word -band 31) -ne 7 -or
        (Get-HandshakeImmediate $code[15].Word) -ne 0) { throw 'Incorrect handshake constants.' }
    Assert-HandshakeComparison $code[3].Word 'eq' 24 6
    Assert-HandshakeComparison $code[5].Word 'eq' 0 0
    Assert-HandshakeComparison $code[16].Word 'eq' 6 7
    Assert-HandshakeComparison $code[19].Word 'gtu' 6 7
    Assert-HandshakeAddImmediate $code[0].Word 5 22 1024
    Assert-HandshakeAddImmediate $code[9].Word 7 5 32
    Assert-HandshakeAddImmediate $code[24].Word 7 5 32
    Assert-HandshakeAddImmediate $code[26].Word 7 5 64
    if ($library.Layout.Labels['bank_publish_start'] -ne $code[7].Pc -or
        $library.Layout.Labels['bank_no_start'] -ne $code[12].Pc -or $last -ne $code[28].Pc+4) { throw 'Incorrect handshake labels.' }
    Assert-HandshakeBranch $code[4] $code[7].Pc
    Assert-HandshakeBranch $code[6] $code[12].Pc
    Assert-HandshakeBranch $code[17] $last
    Assert-HandshakeBranch $code[20] $last
    Assert-HandshakeMemory $code[8].Word $true 6 32
    Assert-HandshakeMemory $code[14].Word $false 6 0
    Assert-HandshakeMemory $code[18].Word $false 6 64
    Assert-HandshakeMemory $code[23].Word $true 24 64
    "PSC=$($script:Psc.Commit) ELF=$((Get-FileHash -LiteralPath $path).Hash) HandshakeWords=$($code.Count)"
    foreach ($index in 3,4,5,6,8,14,16,17,18,19,20,23) {
        $record = $code[$index]
        $target = if ($record.Op -eq 'jump-p') { ' Target={0:X}' -f (Get-HandshakeBranchTarget $record.Word $record.Pc) } else { '' }
        'Pc={0:X} Word={1:X8} Op={2}{3}' -f $record.Pc,$record.Word,$record.Op,$target
    }
    Test-HandshakeConditions -Blocks 16384 -StartRemaining $threshold
    foreach ($defect in 'start','ack') {
        $rejected = $false
        try {
            if ($defect -eq 'start') { Assert-HandshakeComparison ($code[3].Word -bor 0x00600000L) 'eq' 24 6 }
            else { Assert-HandshakeComparison ($code[19].Word -band (-bnot 0x00600000L)) 'gtu' 6 7 }
        } catch { $rejected = $true }
        if (!$rejected) { throw "The $defect predicate mutation was accepted." }
        "RejectedPredicateMutant=$defect"
    }
    'PASS emitted V73 handshake words, branch targets and boundary conditions'
} finally {
    foreach ($file in [IO.Directory]::GetFiles($directory)) { [IO.File]::Delete($file) }
    [IO.Directory]::Delete($directory)
}
