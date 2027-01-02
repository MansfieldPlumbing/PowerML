# latents to a 48 kHz stereo WAV: song-name ...
. $PSScriptRoot/Yue2.ps1
$net = [Yue2Sound]::new($SoundFile)
foreach ($song in $args) {
    $bytes = [IO.File]::ReadAllBytes("$Work/lat-$song.bin"); $latents = [float[]]::new($bytes.Length / 4); [Buffer]::BlockCopy($bytes, 0, $latents, 0, $bytes.Length)
    $pcm = $net.Decode($latents); [Yue2Sound]::Save("$Work/$song.wav", $pcm); "$song.wav, $($pcm.Length / 96000) s"
}
