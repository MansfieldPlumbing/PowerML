# codes to latents: prompt-name song-name steps
. $PSScriptRoot/Yue2.ps1
$prompt, $song, $steps = $args; $codes = Read-Codes "$Work/songs-$song.txt"
[int[]]$ids = (Read-Codes "$Work/prompt-$prompt.txt") + @($codes | ForEach-Object { $_ + 151853 }) + 151852
$latents = [Yue2Writer]::new($WriterFile).Paint($ids, [Yue2Writer]::Noise($codes.Count * 64, 831001), [int]$steps)
$bytes = [byte[]]::new($latents.Length * 4); [Buffer]::BlockCopy($latents, 0, $bytes, 0, $bytes.Length); [IO.File]::WriteAllBytes("$Work/lat-$song.bin", $bytes)
