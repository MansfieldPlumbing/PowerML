# What Music settings needs, how big it is, and whether you have it. Nothing is downloaded unless you name it:
#   ./Get-KnobsFiles.ps1                       just the list
#   ./Get-KnobsFiles.ps1 -Get ggml, words, sound
param([ValidateSet('ggml', 'words', 'sound', 'q4', 'q2', 'q8', 'bf16')][string[]]$Get = @(), [string]$HomeFolder = (Join-Path $HOME 'YuE2-knobs'))
$ErrorActionPreference = 'Stop'; $ProgressPreference = 'SilentlyContinue'
$files = Join-Path $HomeFolder 'files'; $llama = 'https://github.com/ggml-org/llama.cpp/releases/download/b13723'
$yue2 = 'https://huggingface.co/audio-cpp/Yue2-3B-GGUF/resolve/main'; $other = 'https://huggingface.co/ngquocvinh/YuE2-3B-GGUF/resolve/main'
$list = @(
    $IsWindows ? @{ Name = 'ggml'; For = 'the math library (needed)'; Bytes = 27791715; To = 'ggml'; Url = "$llama/llama-b13723-bin-win-cpu-x64.zip"; Sha = '79AF08E3CE39DF2DE79030790E33036A82304C25CABCF662E769D38E23B8B2B2' } : @{ Name = 'ggml'; For = 'the math library (needed)'; Bytes = 24831765; To = 'ggml'; Url = "$llama/llama-b13723-bin-ubuntu-x64.tar.gz"; Sha = '4A2064CAC615891310966CFE621F3C6A81B22A37536C92B88EA513DD6E9BF54B' }
    @{ Name = 'words'; For = 'the word list (needed)'; Bytes = 2561218; To = 'tik.txt'; Url = "$yue2/sidecars/yue2-qwen.tiktoken"; Sha = 'B2B1B8DFB5CC5F024BAFC373121C6ABA3F66F9A5A0269E243470A1DE16A33186' }
    @{ Name = 'sound'; For = 'the sound half (needed)'; Bytes = 265218656; To = 'vae16.gguf'; Url = "$yue2/yue2-vae-f16.gguf"; Sha = 'D4F4A05D8F291AE820CD1E43609DA3FA91B56465810091A2B08C3350B751719D' }
    @{ Name = 'q4'; For = 'weights at 4 bits (one set of weights is needed)'; Bytes = 2665641504; To = 'yue2-3b-q4_0.gguf'; Url = "$yue2/yue2-3b-q4_0.gguf"; Sha = 'B80215B59A7FE41A4C76B6163C0AE1031672F892B5951D66FEFAA2053A815029' }
    @{ Name = 'q2'; For = 'weights at 2 bits (optional)'; Bytes = 1916537024; To = 'yue2-3b-q2_k.gguf'; Url = "$other/yue2-3b-q2_k.gguf"; Sha = '53AC334ACD032E93B68C65EF737C7C4E00C8F39490F1A8B382218F28EF7DBDC4' }
    @{ Name = 'q8'; For = 'weights at 8 bits (optional)'; Bytes = 4264195616; To = 'yue2-3b-q8_0.gguf'; Url = "$yue2/yue2-3b-q8_0.gguf"; Sha = '52BE345B5155BF9EF0B2411E7DF8D1D2B8E13B6D977A2F70C35612EC69B1F591' }
    @{ Name = 'bf16'; For = 'weights at 16 bits (optional)'; Bytes = 7261484576; To = 'yue2-3b-bf16.gguf'; Url = "$yue2/yue2-3b-bf16.gguf"; Sha = '4CF3FDFFBAAED2D8E30A3122AC7CD27D0C96F8921805F173DA9758C685B3C7D6' }
)
$null = New-Item -ItemType Directory -Force $files
foreach ($item in $list | Where-Object { $_.Name -in $Get }) {
    $to = Join-Path $files $item.To; if (Test-Path $to) { "$($item.Name): already there"; continue }
    $part = Join-Path $files "$($item.Name).part"; "$($item.Name): downloading $([Math]::Round($item.Bytes / 1e6, 1)) MB"; Invoke-WebRequest $item.Url -OutFile $part
    if ((Get-FileHash $part -Algorithm SHA256).Hash -ne $item.Sha) { Remove-Item $part; throw "$($item.Name): the download is not the file it should be, so it was removed" }
    if ($item.Name -ne 'ggml') { Move-Item $part $to; continue }
    $null = New-Item -ItemType Directory $to
    if ($IsWindows) { Rename-Item $part 'ggml.zip'; Expand-Archive (Join-Path $files 'ggml.zip') $to; Remove-Item (Join-Path $files 'ggml.zip') } else { tar xzf $part -C $to --strip-components=1; Remove-Item $part }
}
$list | ForEach-Object { [pscustomobject]@{ Name = $_.Name; MB = [Math]::Round($_.Bytes / 1e6, 1); Here = Test-Path (Join-Path $files $_.To); For = $_.For } } | Format-Table -AutoSize
"They go in $files. A weights file you already have can stay where it is: ./Start-Knobs.ps1 -Weights <file or folder>"
