#requires -Version 7.4
# What the PC and the phone both need to know about the Bonsai test's library: how a task is written, how a record is read. New-BonsaiLibrary.ps1 describes both.

# A panel holds 32 outputs: 256 bytes of weights for each 32 inputs, 64 bytes of scales for each 128, 128 bytes to take off, then zeros up to the next 256.
function Get-BonsaiPanel([int]$Tiles) { [int]((256 * $Tiles + 16 * $Tiles + 128 + 255) -band -256) }

# 32 words that multiply rows by a matrix. Together: up to 32 groups of 128 inputs share a pass, each in rows of its own; without it a pass has one group, the plain way.
function New-BonsaiMultiply {
    param([int]$Tiles = 160, [int]$Panels = 160, [int]$Batch = 16, [ValidateSet(1, 2, 4)][int]$Words = 1, [int]$Rounds = 1, [uint32]$Address = 0, [int]$NumbersAt = 16384, [int]$RowAt = 32768, [int]$OutAt = 32768, [int]$Step = 0,
        # Outputs start again after so many panels; 0: after the matrix
        [int]$OutPanels = 0, [int]$Down = 16, [switch]$Together, [switch]$Relative, [switch]$Stay, [switch]$OtherThread, [switch]$Bare, [switch]$FromLast, [switch]$ToNext)
    [int]$groups = $Tiles / 4; [int]$many = $Together ? 32 / $Words : 1; [int]$panel = Get-BonsaiPanel $Tiles; if (!$OutPanels) { $OutPanels = $Panels }; if (!$Step) { $Step = 64 * $Tiles }
    if ($Panels % $Batch -or $OutPanels % $Batch -or $panel * $Batch -gt 1048576 -or $Tiles -gt 544 -or $groups % 2) { throw 'This matrix does not fit the test.' }
    [int]$passes = [Math]::Ceiling($groups / $many); if (4096 * $passes -gt 163840) { throw 'Too many passes for the room.' }; [int]$last = $groups - $many * ($passes - 1)
    # The scales take two groups a turn. One word's two groups lie in one vector; other groups have vectors of their own. The plain way has a group in each pass, 4,096 bytes apart, and counts as one long pass.
    [int]$kernel = $Words -eq 4 ? 2 : ($Words -eq 1 -and $Together) ? 0 : 1; [int]$apart = !$Together ? 4096 : $Words -eq 4 ? 256 : 128
    [int]$flags = ($Relative ? 1 : 0) + ($FromLast ? 2 : 0) + ($Stay ? 0 : 4) + ($OtherThread ? 8 : 0) + ($Bare ? 16 : 0) + ($ToNext ? 32 : 0); [int]$batches = $Panels / $Batch
    , [uint32[]]@(4, $Address, $flags, ($batches * $Rounds), 0, $Tiles, $panel, $Batch, ($panel * $Batch), $passes, (4 * $many), (4 * $last), $kernel, $groups, $many, $Step,
        ($Together ? $passes : 1), ($Together ? $many / 2 : $groups / 2), ($Together ? $last / 2 : $groups / 2), $apart, $NumbersAt, ($Words * $Step), $RowAt, $OutAt, (128 * $OutPanels), ($OutPanels / $Batch), ($Stay ? 2 : $batches), ($OutPanels / 2), $Down, (16 * $Tiles), 0, 0)
}
# 32 words that fill (1), check (2) or read (3) blocks of 1 MB
function New-BonsaiMemory([int]$Kind, [uint32]$Address, [int]$Blocks, [uint32]$First, [switch]$Relative) { $t = [uint32[]]::new(32); $t[0] = $Kind; $t[1] = $Address; $t[2] = $Relative ? 1 : 0; $t[3] = $Blocks; $t[4] = $First; , $t }

function Read-BonsaiRecord([byte[]]$Bytes, [int]$Task) {
    [int]$r = 4096 + 64 * $Task
    [pscustomobject]@{ State = [BitConverter]::ToInt32($Bytes, $r); Done = [BitConverter]::ToInt32($Bytes, $r + 4); Ms = [BitConverter]::ToInt64($Bytes, $r + 8) / 19200.0; Cycles = [BitConverter]::ToInt64($Bytes, $r + 16); WaitCopies = [BitConverter]::ToInt64($Bytes, $r + 24)
        TilesMs = [BitConverter]::ToInt64($Bytes, $r + 32) / 19200.0; WaitOther = [BitConverter]::ToInt64($Bytes, $r + 40); Wrong = [BitConverter]::ToInt32($Bytes, $r + 48); FirstWrong = [BitConverter]::ToInt32($Bytes, $r + 52) }
}
