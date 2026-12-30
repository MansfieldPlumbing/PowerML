#requires -Version 7.7
# Host-side exact verification of synthetic overlap output.
function Test-BankSwitchOverlapOutput {
    param([Parameter(Mandatory)][object]$Output, [Parameter(Mandatory)][byte[]]$Expected,
          [Parameter(Mandatory)][byte[]]$Scratch)
    if ($Expected.Length -ne 524288 -or $Scratch.Length -ne $Expected.Length) { throw 'Invalid oracle extent.' }
    for ($chunk=0; $chunk -lt 256; $chunk++) {
        [Runtime.InteropServices.Marshal]::Copy([IntPtr]::Add($Output.Pointer,64+$chunk*$Scratch.Length),$Scratch,0,$Scratch.Length)
        if (![Linq.Enumerable]::SequenceEqual[byte]($Scratch,$Expected)) {
            throw "Exact output mismatch in 512 KiB chunk $chunk."
        }
    }
    return 67108864L # 4096 output elements per panel, 16384 panels
}
