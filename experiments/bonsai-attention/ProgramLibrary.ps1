# From a program (StepProgram.ps1) to a phone library: the phone wrapper in front, the routines in packets behind, the threads' starts and the matrix unit's weight word filled in. PSC compiles it on its Hexagon faculties and PhoneWrapper.dll.
class ProgramLibrary {
    # $weightByte: how the unit takes the weights, 0xE2 as 2 bits, 0xF1 as bytes with a sign and a size
    static [PhoneLibrary] Make([StepProgram]$program, [string]$name, [long]$inputBytes, [long]$weightBytes, [long]$outputBytes, [long]$vtcmBytes, [int]$weightByte) {
        [HexagonCatalog]$catalog = [HexagonCatalog]::V73(); [hashtable[]]$job = $program.K.Steps.ToArray(); [hashtable[]]$front = [PhoneWrapper]::Front($catalog, $job, $inputBytes, $weightBytes, 4096L, $outputBytes, $vtcmBytes)
        # as PSC's own kernel test packs them
        [Collections.Generic.List[HexagonStep]]$tail = [Collections.Generic.List[HexagonStep]]::new()
        foreach ($part in $program.Parts) {
            [hashtable[]]$steps = [hashtable[]]$part.Steps; [HexagonStep[]]$list = [HexagonStep]::FromTables($catalog, $steps)
            if ([string]$part.Mode -ceq 'Group') { $list = [HexagonPackets]::Group($catalog, $list, [HexagonPacketOptions]::Create(4, 63, $true)) }; $tail.AddRange($list)
        }
        [int[]]$at = [int[]]::new($program.Wired.Count); [string[]]$to = [string[]]::new($program.Wired.Count); for ([int]$n = 0; $n -lt $at.Length; $n++) { $at[$n] = [int]$program.Wired[$n].At; $to[$n] = [string]$program.Wired[$n].To }
        return [PhoneLibrary]::Create($catalog, $name, $front, $job, $tail.ToArray(), $at, $to, $program.Multiplies, $weightByte)
    }
}
