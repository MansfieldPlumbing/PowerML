# latents to a 48 kHz stereo WAV: song-name ...
. $PSScriptRoot/Yue2.ps1
$net = [Yue2Sound]::new($SoundFile)
foreach ($song in $args) {
    $bytes = [IO.File]::ReadAllBytes("$Work/lat-$song.bin"); $latents = [float[]]::new($bytes.Length / 4); [Buffer]::BlockCopy($bytes, 0, $latents, 0, $bytes.Length)
    $pcm = $net.Decode($latents); $data = [byte[]]::new($pcm.Length * 4); [Buffer]::BlockCopy($pcm, 0, $data, 0, $data.Length)
    $out = [IO.BinaryWriter]::new([IO.File]::Create("$Work/$song.wav"))
    try {
        $out.Write([Text.Encoding]::ASCII.GetBytes('RIFF')); $out.Write([int](36 + $data.Length)); $out.Write([Text.Encoding]::ASCII.GetBytes('WAVEfmt ')); $out.Write(16)
        $out.Write([int16]3); $out.Write([int16]2); $out.Write(48000); $out.Write(384000); $out.Write([int16]8); $out.Write([int16]32)   # 32-bit float
        $out.Write([Text.Encoding]::ASCII.GetBytes('data')); $out.Write([int]$data.Length); $out.Write($data)
    } finally { $out.Dispose() }
    "$song.wav, $($pcm.Length / 96000) s"
}
