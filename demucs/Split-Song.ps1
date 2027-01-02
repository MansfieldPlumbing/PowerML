<#
.SYNOPSIS
Splits songs into six stems (drums, bass, other, vocals, guitar, piano) and makes a mixer page to play, remix and save them.
.EXAMPLE
pwsh -ExecutionPolicy Bypass -File .\Split-Song.ps1 song.mp3
.EXAMPLE
pwsh -ExecutionPolicy Bypass -File .\Split-Song.ps1 one.flac two.m4a -OutDir D:\stems
.DESCRIPTION
Leaves a folder "<song> stems" beside each song: six WAV files (44.1 kHz stereo, 32-bit float) and Mixer.html, which opens in any
browser and needs no network. The page opens by itself as soon as the first seconds are split, and the rest keeps arriving while it plays.

The first run asks before it downloads the model's weights (55 MB, from their author's page), because they have terms of their own.
Everything downloaded is checked against a known SHA-256 and kept in the downloads folder beside this script. Nothing is installed.

On Windows it reads whatever Windows can play: MP3, M4A, FLAC, WMA, WAV, and the sound of most videos. Elsewhere, and for other files,
it uses ffmpeg if that is on the path. WAV files at 44.1 kHz need neither.

The model runs on the processor. Demucs.ps1 beside this holds it, and everything else that touches the sound, as typed PowerShell that PSC compiles.
.PARAMETER Song
One or more songs.
.PARAMETER OutDir
Where the "<song> stems" folders go. Default: beside each song.
.PARAMETER Threads
How many of the processor's threads to use. Default: all of them.
.PARAMETER Weights
The author's 5c90dfd2.safetensors, if you already have it.
.PARAMETER AcceptWeightsTerms
Says that you have read the weights' terms, so that the first run doesn't stop to ask.
.PARAMETER NoMixer
Leaves only the six WAV files.
.PARAMETER NoOpen
Makes the mixer page but doesn't open it.
#>
#requires -Version 7.5
[CmdletBinding()]
param(
    [Parameter(Position = 0, ValueFromRemainingArguments)][string[]] $Song,
    [string] $OutDir,
    [ValidateRange(1, 256)][int] $Threads = [Environment]::ProcessorCount,
    [string] $Weights,
    [switch] $AcceptWeightsTerms,
    [switch] $NoMixer,
    [switch] $NoOpen
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$StemNames = 'drums', 'bass', 'other', 'vocals', 'guitar', 'piano'
$Rate = 44100
$Downloads = Join-Path $PSScriptRoot 'downloads'
$WeightsFile = '5c90dfd2.safetensors'
$WeightsUrl = "https://huggingface.co/adefossez/HTDemucs-6s/resolve/3c5ee475be622df764938de97e4281a7b07ffa58/$WeightsFile"
$WeightsHash = 'D2A1745F0744721F6B8CA5BF469B67C651EA5ED1B52998CAB033B2158609D411'

# ---- the compiled part ----
# A download has it in the bin folder, for processors that work on 16, 8 or 4 numbers at a time. In a clone, PSC makes it on the first run.
function Import-Demucs([int] $wide) {
    if ('DemucsSong' -as [type]) { return }
    if (-not $wide) { $wide = if ([System.Runtime.Intrinsics.Vector512]::IsHardwareAccelerated) { 512 } elseif ([System.Runtime.Intrinsics.Vector256]::IsHardwareAccelerated) { 256 } else { 128 } }
    $file = Join-Path $PSScriptRoot "bin/Demucs$wide.dll"
    if (-not (Test-Path -LiteralPath $file)) { $file = & (Join-Path $PSScriptRoot 'Build-Demucs.ps1') -Wide $wide }
    $compute = Join-Path (Split-Path $file) 'D3D12Compute.dll'
    if (Test-Path -LiteralPath $compute) { $null = [Reflection.Assembly]::LoadFrom($compute) }
    $null = [Reflection.Assembly]::LoadFrom($file)
}

# ---- reading a song ----
# Writes the song to a file of plain 32-bit floats, left and right by turns, so that a long one never has to fit in memory.
function Read-Song([string] $Path, [string] $Raw) {
    $why = @(); $f = [IO.File]::Create($Raw)
    try {
        if ([DemucsSong]::ReadWav($Path, $f)) { return }
        if ($IsWindows) { try { $f.SetLength(0); [DemucsWindows]::Read($Path, $f); if ($f.Length) { return }; $why += 'Windows found no sound in it.' } catch { $why += "Windows can't read it ($($_.Exception.GetBaseException().Message))." } }
    } finally { $f.Dispose() }
    if (Get-Command ffmpeg -CommandType Application -ErrorAction Ignore) {
        $said = ffmpeg -nostdin -v error -i $Path -map 0:a:0 -f f32le -ac 2 -ar $Rate -y $Raw 2>&1
        if ($LASTEXITCODE -eq 0 -and (Get-Item -LiteralPath $Raw).Length) { return }
        $why += "ffmpeg can't read it ($("$said".Trim()))."
    } else { $why += 'Installing ffmpeg would add more kinds of files.' }
    throw "Could not read $(Split-Path $Path -Leaf). $($why -join ' ') A WAV file at 44.1 kHz always works."
}

# ---- the weights ----
function Get-Weights {
    if ($Weights) {
        $path = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Weights)
        if (-not (Test-Path -LiteralPath $path)) { throw "Weights not found: $path" }
        if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $WeightsHash) { throw "$path is not the author's $WeightsFile (its SHA-256 is different)." }
        return $path
    }
    $path = Join-Path $Downloads $WeightsFile
    if (Test-Path -LiteralPath $path) { if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -eq $WeightsHash) { return $path }; Remove-Item -LiteralPath $path }
    Write-Host ''
    Write-Host 'The model needs its weights: 55 MB, once, from huggingface.co/adefossez/HTDemucs-6s, the page of their author, Alexandre Défossez.'
    Write-Host 'They are not covered by this project''s licence. The author says that they were trained on data inside Meta, that this likely makes'
    Write-Host 'them CC BY-NC (no commercial use), and that they can''t make it clearer: https://github.com/adefossez/demucs#license'
    Write-Host ''
    if (-not $AcceptWeightsTerms) {
        $said = try { Read-Host 'Download them on those terms? (y/n)' } catch { '' }
        if ($said -notmatch '^\s*y(es)?\s*$') { throw 'Nothing was downloaded. Run it again and answer y, or add -AcceptWeightsTerms.' }
    }
    Write-Host 'Downloading the weights'
    $null = [IO.Directory]::CreateDirectory($Downloads); $part = "$path.$PID.part"; $ProgressPreference = 'SilentlyContinue'
    Invoke-WebRequest -Uri $WeightsUrl -OutFile $part
    if ((Get-FileHash -LiteralPath $part -Algorithm SHA256).Hash -ne $WeightsHash) { Remove-Item -LiteralPath $part; throw 'The weights did not arrive intact. Run this again.' }
    [IO.File]::Move($part, $path, $true)
    return $path
}

# ---- splitting ----
function Write-Mixer([string] $Path, [string] $Title, [string] $Folder, [long] $Count, [long[]] $Starts) {
    # the only words from outside are the song's name: everything but plain letters, digits and spaces goes in as a code
    $safe = -join $(foreach ($c in $Title.ToCharArray()) { if ($c -cmatch '[A-Za-z0-9 ]') { $c } else { '\u{0:x4}' -f [int]$c } })
    $about = "{ title: '$safe', folder: '$Folder', count: $Count, starts: [$($Starts -join ',')], stems: [$(($StemNames | ForEach-Object { "'$_'" }) -join ',')] }"
    [IO.File]::WriteAllText($Path, $MixerPage.Replace('/*SONG*/null', $about))
}

function Split-Song([string] $Path, $model) {
    $title = [IO.Path]::GetFileNameWithoutExtension($Path)
    $dir = Join-Path $(if ($OutDir) { $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutDir) } else { Split-Path $Path }) "$title stems"
    $null = [IO.Directory]::CreateDirectory($dir); $raw = Join-Path $dir 'song.part'; $page = Join-Path $dir 'Mixer.html'; $parts = ''; $song = $null
    try {
        Write-Host "Reading $(Split-Path $Path -Leaf)"
        Read-Song $Path $raw; $size = (Get-Item -LiteralPath $raw).Length
        if ($size -lt 8) { throw "There is no sound in $(Split-Path $Path -Leaf)." }
        if ($size -gt 4000000000) { throw 'This is longer than three hours, which a WAV file can''t hold. Cut it into pieces.' }
        if (-not $NoMixer) {
            $parts = Join-Path $dir 'mixer-parts'; $null = [IO.Directory]::CreateDirectory($parts)
            Get-ChildItem -LiteralPath $parts -Filter '*.js' | Where-Object Name -Match '^\d{4,}\.js$' | Remove-Item
        }
        $song = [DemucsSong]::Open($model, $raw, $dir, [string[]]$StemNames, $parts)
        if ($parts) { Write-Mixer $page $title 'mixer-parts' $song.Length $song.Starts }
        $clock = [Diagnostics.Stopwatch]::StartNew()
        do {
            $more = $song.Step(); $done = [int](100 * $song.Part / $song.Chunks.Length)
            Write-Progress 'Splitting' "$done%" -PercentComplete $done
            if ($song.Part -eq 1 -and $parts -and -not $NoOpen) { try { Start-Process $page } catch { Write-Host "Open $page to play it." } }
        } while ($more)
        $took = $clock.Elapsed.TotalSeconds; $length = $song.Length / $Rate; Write-Progress 'Splitting' -Completed
        Write-Host ('Six stems{0} are in {1}' -f $(if ($parts) { ' and Mixer.html' } else { '' }), $dir)
        Write-Host ('{0}:{1:d2} of music in {2:n1} s, {3:n1} times real time, on {4} threads' -f [Math]::Floor($length / 60), [int][Math]::Floor($length % 60), $took, ($length / $took), $Threads)
    } finally {
        if ($song) { $song.Close() }
        if (Test-Path -LiteralPath $raw) { Remove-Item -LiteralPath $raw }
    }
}

# ---- the mixer page: one file, no libraries, no network ----
$MixerPage = @'
<!doctype html>
<html lang="en">
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Mixer</title>
<style>
:root { color-scheme: light dark; --ink: light-dark(#1b1d21, #ecedf0); --soft: light-dark(#666b75, #9aa0ab); --page: light-dark(#f4f4f2, #131417); --panel: light-dark(#fff, #1d1f24); --line: light-dark(#dcdcd8, #32353c); --accent: light-dark(#1f5fd1, #7fb0ff) }
* { box-sizing: border-box }
body { margin: 0; background: var(--page); color: var(--ink); font: 16px/1.4 system-ui, sans-serif }
main { max-width: 1000px; margin: 0 auto; padding: 24px 16px 48px }
h1 { font-size: 22px; margin: 0 0 16px; overflow-wrap: anywhere }
button { font: inherit; color: inherit; background: var(--panel); border: 1px solid var(--line); border-radius: 8px; padding: 8px 14px; cursor: pointer }
button:hover { border-color: var(--soft) }
button:disabled { opacity: .5; cursor: default }
:focus-visible { outline: 2px solid var(--accent); outline-offset: 2px }
#play, #save { background: var(--accent); border-color: var(--accent); color: light-dark(#fff, #10131a); font-weight: 600; min-width: 92px }
.bar { display: flex; flex-wrap: wrap; gap: 10px; align-items: center; margin-bottom: 14px }
.bar .gap { flex: 1 }
#time { font-variant-numeric: tabular-nums; color: var(--soft) }
.stem { display: grid; grid-template-columns: 76px 1fr 200px auto; gap: 12px; align-items: center; background: var(--panel); border: 1px solid var(--line); border-radius: 10px; padding: 8px 12px; margin-bottom: 8px }
.stem.off canvas { opacity: .25 }
.name { font-weight: 600; text-transform: capitalize }
canvas { width: 100%; height: 52px; display: block; cursor: pointer; touch-action: manipulation }
.level { display: flex; align-items: center; gap: 8px }
.level input { flex: 1; min-width: 0; accent-color: var(--stem) }
.level output { width: 46px; text-align: right; font-variant-numeric: tabular-nums; color: var(--soft); font-size: 14px }
.keys { display: flex; gap: 6px }
.keys button { padding: 6px 10px; font-size: 14px }
.keys button[aria-pressed=true] { background: var(--stem); border-color: var(--stem); color: #10131a; font-weight: 600 }
#say { min-height: 1.4em; color: var(--soft); font-size: 14px }
@media (max-width: 700px) {
  .stem { grid-template-columns: 1fr auto; gap: 6px 12px }
  .stem canvas { grid-column: 1 / -1; grid-row: 2 }
  .level { grid-column: 1 / -1; grid-row: 3 }
}
</style>
<main>
  <h1 id="title"></h1>
  <div class="bar">
    <button id="play">Play</button><button id="start">To the start</button><span id="time"></span>
    <span class="gap"></span>
    <button id="reset">Reset</button><button id="save">Save mix</button>
  </div>
  <div id="stems"></div>
  <p id="say" role="status"></p>
</main>
<script>
'use strict'
const song = /*SONG*/null
const rate = 44100, count = song.count, starts = song.starts, parts = starts.length, $ = id => document.getElementById(id)
const length = i => (i + 1 < parts ? starts[i + 1] : count) - starts[i]
const partAt = p => { let i = 0; while (i + 1 < parts && starts[i + 1] <= p) i++; return i }
const clock = p => { const s = Math.floor(p / rate); return Math.floor(s / 60) + ':' + String(s % 60).padStart(2, '0') }
const say = text => { $('say').textContent = text }
document.title = song.title + ' mixer'; $('title').textContent = song.title

// ---- reading the parts: each is a script beside this page, because a page opened from a folder may not read other files ----
const asked = new Map(), kept = new Map()
window.part = (i, scales, packed) => { const a = asked.get(i); if (a) a.yes({ scales, packed }) }
const pause = ms => new Promise(r => setTimeout(r, ms))
function fetchPart(i) {
  if (!asked.has(i)) {
    const a = {}; a.got = new Promise((yes, no) => { a.yes = yes; a.no = no }).finally(() => asked.delete(i)); asked.set(i, a)
    const s = document.createElement('script'); s.src = song.folder + '/' + String(i).padStart(4, '0') + '.js'
    s.onload = s.onerror = () => { s.remove(); a.no() }      // after part() has been called, this no is ignored
    document.head.append(s)
  }
  return asked.get(i).got
}
function unpack(text, i) {
  if (!text) return new Int16Array(2 * length(i))      // silence
  const b = Uint8Array.fromBase64 ? Uint8Array.fromBase64(text) : Uint8Array.from(atob(text), c => c.charCodeAt(0))
  return new Int16Array(b.buffer)
}
let ready = 0      // parts that are known to be there
async function readPart(i) {
  for (;;) {
    let got; try { got = await fetchPart(i) } catch { got = null }
    if (got) { ready = Math.max(ready, i + 1); return { scales: got.scales, data: got.packed.map(t => unpack(t, i)) } }
    if (!playing) say(`The song is still being split: ${ready} of ${parts} parts are here.`)
    await pause(1000)
  }
}
function getPart(i) {      // a few parts stay in memory, so a long song takes no more room than a short one
  let p = kept.get(i); if (p) kept.delete(i); else p = readPart(i)
  kept.set(i, p); while (kept.size > 6) kept.delete(kept.keys().next().value)
  return p
}

// ---- the stems ----
const colors = { drums: '#f2a33a', bass: '#e5709b', other: '#9aa5b5', vocals: '#5aa9f0', guitar: '#5fc08a', piano: '#b48cf0' }
const bins = 24      // columns of the drawing for each part
const stems = song.stems.map(name => {
  const row = document.createElement('div'); row.className = 'stem'; row.style.setProperty('--stem', colors[name] || '#9aa5b5')
  row.innerHTML = '<span class="name"></span><canvas></canvas><div class="level"><input type="range" min="0" max="150" value="100"><output>100%</output></div><div class="keys"><button aria-pressed="false">Mute</button><button aria-pressed="false">Solo</button></div>'
  $('stems').append(row)
  const [mute, solo] = row.querySelectorAll('button'), slider = row.querySelector('input'), canvas = row.querySelector('canvas')
  const s = { name, row, canvas, slider, out: row.querySelector('output'), mute, solo, gain: null, peaks: new Float32Array(parts * bins) }
  row.querySelector('.name').textContent = name; slider.setAttribute('aria-label', name + ' level')
  mute.setAttribute('aria-label', 'Mute ' + name); solo.setAttribute('aria-label', 'Solo ' + name)
  slider.oninput = change; slider.ondblclick = () => { slider.value = 100; change() }
  for (const b of [mute, solo]) b.onclick = () => { b.setAttribute('aria-pressed', b.getAttribute('aria-pressed') !== 'true'); change() }
  canvas.onclick = e => { const r = canvas.getBoundingClientRect(); seek((e.clientX - r.left) / r.width * count) }
  return s
})
const on = b => b.getAttribute('aria-pressed') === 'true'
function levels() { const any = stems.some(s => on(s.solo)); return stems.map(s => on(s.mute) || any && !on(s.solo) ? 0 : s.slider.value / 100) }
function change() {
  levels().forEach((v, n) => {
    const s = stems[n]; s.out.textContent = s.slider.value + '%'; s.row.classList.toggle('off', v === 0)
    if (s.gain) s.gain.gain.setTargetAtTime(v, sound.currentTime, 0.015)
  })
}

// ---- playing: every part of every stem is handed over early with its exact start, so they stay together to the sample ----
let sound = null, playing = false, turn = 0, at = 0, zero = 0, from = 0, live = []
const now = () => playing ? Math.max(from, Math.min(count, from + (sound.currentTime - zero) * rate)) : at
function hush() { turn++; for (const n of live) { n.onended = null; n.stop(); n.disconnect() } live = [] }
async function play() {
  if (!sound) {
    sound = new AudioContext({ sampleRate: rate })
    for (const s of stems) { s.gain = sound.createGain(); s.gain.connect(sound.destination) }
    levels().forEach((v, n) => { stems[n].gain.gain.value = v })
  }
  await sound.resume(); if (at >= count) at = 0
  hush(); const mine = turn; from = Math.floor(at); let i = partAt(from)
  $('play').textContent = 'Pause'; const first = await getPart(i); if (mine !== turn) return
  zero = Math.ceil((sound.currentTime + 0.1) * rate) / rate; playing = true; say(''); let have = first
  for (; i < parts; i++) {
    have = have || await getPart(i); if (mine !== turn) return
    let skip = Math.max(0, from - starts[i]), when = zero + (starts[i] + skip - from) / rate
    if (when < sound.currentTime + 0.02) {      // the song isn't split this far yet: wait, then carry on from here
      from = starts[i] + skip; zero = Math.ceil((sound.currentTime + 0.1) * rate) / rate; when = zero
    }
    stems.forEach((s, n) => {
      const x = have.data[n], size = length(i), b = sound.createBuffer(2, size, rate), l = b.getChannelData(0), r = b.getChannelData(1), k = have.scales[n] / 32767
      for (let j = 0; j < size; j++) { l[j] = x[2 * j] * k; r[j] = x[2 * j + 1] * k }
      const node = sound.createBufferSource(); node.buffer = b; node.connect(s.gain); node.start(when, skip / rate); live.push(node)
      node.onended = () => { node.disconnect(); live = live.filter(q => q !== node) }
    })
    have = null
    while (mine === turn && i + 1 < parts && starts[i + 1] - now() > 6 * rate) await pause(200)
    if (mine !== turn) return
  }
}
function halt() { at = now(); playing = false; hush(); $('play').textContent = 'Play' }
function seek(p) { const go = playing; if (go) halt(); at = Math.max(0, Math.min(count - 1, p)); if (go) play(); draw() }
$('play').onclick = () => { if ($('play').textContent === 'Pause') halt(); else play() }
$('start').onclick = () => seek(0)
$('reset').onclick = () => { for (const s of stems) { s.slider.value = 100; s.mute.setAttribute('aria-pressed', false); s.solo.setAttribute('aria-pressed', false) } change() }
document.onkeydown = e => {
  if (e.target.tagName === 'BUTTON' && e.key === ' ' || e.ctrlKey || e.metaKey || e.altKey) return
  if (e.key === ' ') { e.preventDefault(); $('play').click() }
  if (e.target.type !== 'range' && (e.key === 'ArrowLeft' || e.key === 'ArrowRight')) seek(now() + (e.key === 'ArrowLeft' ? -5 : 5) * rate)
}

// ---- drawing ----
function draw() {
  const p = now(); $('time').textContent = clock(p) + ' / ' + clock(count)
  if (playing && p >= count) { halt(); at = 0 }
  for (const s of stems) {
    const w = Math.round(s.canvas.clientWidth * devicePixelRatio), h = Math.round(s.canvas.clientHeight * devicePixelRatio)
    if (s.canvas.width !== w || s.canvas.height !== h) { s.canvas.width = w; s.canvas.height = h }
    const c = s.canvas.getContext('2d'); c.clearRect(0, 0, w, h); const step = 3 * devicePixelRatio, x0 = p / count * w
    for (let x = 0; x < w; x += step) {
      const a = (x / w) * count, i = partAt(a), j = Math.min(bins - 1, Math.floor((a - starts[i]) / length(i) * bins)), v = Math.min(1, Math.sqrt(s.peaks[i * bins + j]))
      c.globalAlpha = x <= x0 ? 1 : 0.4; c.fillStyle = colors[s.name] || '#9aa5b5'; const tall = Math.max(devicePixelRatio, v * h); c.fillRect(x, (h - tall) / 2, step * 0.66, tall)
    }
    c.globalAlpha = 1; c.fillStyle = getComputedStyle(document.body).color; c.fillRect(x0, 0, devicePixelRatio, h)
  }
}
async function measure() {
  for (let i = 0; i < parts; i++) {
    const p = kept.has(i) ? await kept.get(i) : await readPart(i), size = length(i)
    stems.forEach((s, n) => {
      const x = p.data[n]
      for (let j = 0; j < bins; j++) { let top = 0; const z = 2 * Math.floor((j + 1) * size / bins); for (let q = 2 * Math.floor(j * size / bins); q < z; q += 7) { const v = Math.abs(x[q]); if (v > top) top = v } s.peaks[i * bins + j] = top / 32767 * p.scales[n] }
    })
    draw(); await pause(0)
  }
  if (!saving) say('')
}
setInterval(() => { if (playing) draw() }, 50); window.onresize = draw

// ---- saving: the same sum in whole numbers, read once for its loudest point and once to write it ----
let saving = false
async function mixPart(i, v) {
  const p = await readPart(i), size = 2 * length(i), y = new Float32Array(size)
  stems.forEach((s, n) => { const x = p.data[n], k = v[n] * p.scales[n] / 32767; if (k) for (let j = 0; j < size; j++) y[j] += x[j] * k })
  return y
}
async function makeMix(v, step) {
  let top = 0
  for (let i = 0; i < parts; i++) { step(i / parts / 2); for (const q of await mixPart(i, v)) { const a = Math.abs(q); if (a > top) top = a } }
  const turned = top > 1 ? 1 / top : 1, head = new DataView(new ArrayBuffer(44)), out = [head.buffer], bytes = 4 * count
  const word = (o, t) => { for (let j = 0; j < 4; j++) head.setUint8(o + j, t.charCodeAt(j)) }
  word(0, 'RIFF'); head.setUint32(4, 36 + bytes, true); word(8, 'WAVE'); word(12, 'fmt '); head.setUint32(16, 16, true); head.setUint16(20, 1, true); head.setUint16(22, 2, true)
  head.setUint32(24, rate, true); head.setUint32(28, 4 * rate, true); head.setUint16(32, 4, true); head.setUint16(34, 16, true); word(36, 'data'); head.setUint32(40, bytes, true)
  for (let i = 0; i < parts; i++) {
    step(0.5 + i / parts / 2); const y = await mixPart(i, v), w = new Int16Array(y.length)
    for (let j = 0; j < y.length; j++) w[j] = Math.round(y[j] * turned * 32767)
    out.push(new Blob([w]))
  }
  return { file: new Blob(out, { type: 'audio/wav' }), turned }
}
$('save').onclick = async () => {
  const v = levels(); if (!v.some(q => q)) { say('Every stem is off, so there is nothing to save.'); return }
  saving = true; $('save').disabled = true
  const made = await makeMix(v, d => say(`Saving the mix: ${Math.round(100 * d)}%`)), a = document.createElement('a')
  a.href = URL.createObjectURL(made.file); a.download = song.title + ' mix.wav'; a.click(); setTimeout(() => URL.revokeObjectURL(a.href), 60000)
  say('Saved as "' + a.download + '" where your browser keeps downloads.' + (made.turned < 1 ? ` Turned down ${(-20 * Math.log10(made.turned)).toFixed(1)} dB so that nothing clips.` : ''))
  saving = false; $('save').disabled = false
}
draw(); measure()
</script>
</html>
'@

# ---- running it ----
if ($MyInvocation.InvocationName -eq '.') { return }      # loaded for its functions
try {
    if (-not $Song) { Write-Host 'Drag a song into this window and press Enter.'; $Song = @((Read-Host 'Song').Trim().Trim('"', "'")) }
    $paths = @(foreach ($s in $Song) {
            $p = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($s)
            if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { throw "Song not found: $p" }; $p })
    $weightPath = Get-Weights
    Import-Demucs
    $model = [DemucsModel]::Open([IO.File]::ReadAllBytes($weightPath), $Threads); $failed = 0
    foreach ($p in $paths) { try { Split-Song $p $model } catch { $failed++; Write-Host $_.Exception.GetBaseException().Message -ForegroundColor Red } }
    if ($failed) { exit 1 }
} catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    Write-Verbose ($_ | Out-String)      # where it happened, with -Verbose
    exit 1
}
