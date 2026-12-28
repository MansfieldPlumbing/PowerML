# Where things are. YUE2_WORK holds the weights, tik.txt and everything the scripts write; YUE2_GGML holds libggml-base and libggml-cpu.
$ErrorActionPreference = 'Stop'
$Work = $env:YUE2_WORK ? $env:YUE2_WORK : (Join-Path (Split-Path $PSScriptRoot) 'work')
$GgmlFolder = $env:YUE2_GGML ? $env:YUE2_GGML : (Join-Path $Work 'ggml')
$WriterFile = Join-Path $Work 'q8.gguf'
$SoundFile = Join-Path $Work 'vae16.gguf'
function Read-Codes([string]$Path) { , [int[]]((Get-Content $Path) -split ' ') }
