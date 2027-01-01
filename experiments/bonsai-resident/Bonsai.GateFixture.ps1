#requires -Version 7.4
function Get-BonsaiGateOracleInputs {
    param([Parameter(Mandatory)][type]$Quantization,[Parameter(Mandatory)][float[]]$InputValues,
        [Parameter(Mandatory)][uint16[]]$Scale,[Parameter(Mandatory)][uint16[]]$Bias)
    $coeff=[int[]]::new(1280);$powers=[int[]]::new(320);$codes=[sbyte[]]::new(327680);$steps=[double[]]::new(64)
    for($o=0;$o -lt 32;$o++){for($b=0;$b -lt 10;$b++){
        $powers[10*$o+$b]=$Quantization::Quartet($Scale,$Bias,40*$o+4*$b,$coeff)
    }}
    for($r=0;$r -lt 64;$r++){$steps[$r]=$Quantization::Quantize($InputValues,5120*$r,$codes,5120*$r)}
    [pscustomobject]@{Coefficients=$coeff;Powers=$powers;Codes=$codes;Steps=$steps}
}

function Read-BonsaiGateFixture {
    param([Parameter(Mandatory)][string]$ReplayArchive,[Parameter(Mandatory)][string]$TensorDirectory)
    function Read-GateTensor([string]$name,[long]$length,[string]$sha){
        $p=Join-Path $TensorDirectory $name
        if(([IO.FileInfo]::new($p)).Length -ne $length -or (Get-FileHash -LiteralPath $p).Hash -cne $sha){throw 'Pinned gate tensor mismatch.'}
        return ,([IO.File]::ReadAllBytes($p))
    }
    if((Get-FileHash -LiteralPath $ReplayArchive).Hash -cne '2E06DD67C5FFD99D74B0158D04ABB07F35F70D478CA7AB4CEE644C9876B4E020'){throw 'Replay archive mismatch.'}
    $zip=[IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath $ReplayArchive).Path)
    try {
        $entry=$zip.GetEntry('gate-input-64x5120.f32'); if(!$entry -or $entry.Length -ne 1310720){throw 'Replay entry mismatch.'}
        $stream=$entry.Open(); $mem=[IO.MemoryStream]::new()
        try{$stream.CopyTo($mem);$bytes=$mem.ToArray()}finally{$stream.Dispose();$mem.Dispose()}
    }finally{$zip.Dispose()}
    if([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)) -cne '287D9A8E8EC8769E2704AC2D849A0FC4AFCCEFBB0275AA63438C97F7CA055BAD'){throw 'Replay input mismatch.'}
    $gateInput=[float[]]::new(327680); [Buffer]::BlockCopy($bytes,0,$gateInput,0,$bytes.Length)
    $w=Read-GateTensor '002.bin' 22282240 'F605CB17EC623C8DA01B32048B5814BBFB3B956DD2B27F902953E87BCA704F84'
    $s=Read-GateTensor '031.bin' 1392640 '689E723FE94C789C3EA8266AFBFFB9FCF9FC4085A58140AA144ECC3E199729C8'
    $b=Read-GateTensor '019.bin' 1392640 '8672764E5AA47F714E9CC7EBA790EF7E60EB203FF5CC49C074C679D0FC920613'
    $weight=[byte[]]::new(40960);$words=[uint32[]]::new(10240);$scale=[uint16[]]::new(1280);$bias=[uint16[]]::new(1280)
    [Buffer]::BlockCopy($w,0,$weight,0,40960);[Buffer]::BlockCopy($weight,0,$words,0,40960)
    [Buffer]::BlockCopy($s,0,$scale,0,2560);[Buffer]::BlockCopy($b,0,$bias,0,2560)
    [pscustomobject]@{Input=$gateInput;Weight=$weight;Words=$words;Scale=$scale;Bias=$bias}
}
