# The digest kernel of the ring stream measurement, written with StepList from PSC's HexagonExecution faculty, which must be loaded first (RingStream.Faculty.ps1).
class RingStreamKernels {
    # r0 = a chunk in fast memory, r1 = its vectors, r2 = the two state vectors a and b
    static [hashtable[]] Digest([string]$Name) {
        $k = ([type]'StepList')::new($Name); $k.Load('vload', 1, 2, 0); $k.Load('vload', 2, 2, 128)
        $k.Loop(0, 1, 'vector'); $k.Load('vload', 0, 0, 0); $k.I('addi', 0, 0, 128); $k.R3('vadd-w', 1, 1, 0); $k.R3('vadd-w', 2, 2, 1); $k.Op('endloop0')
        $k.Store('vstore', 1, 2, 0); $k.Store('vstore', 2, 2, 128); $k.Op('return'); return $k.Steps.ToArray()
    }
}
