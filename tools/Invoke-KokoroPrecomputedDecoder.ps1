<#
.SYNOPSIS
Offline float32 decoder/generator admission and precomputed-unit join experiment.
.DESCRIPTION
Numeric kernels are lowered through the unchanged frontend PSLowering pin.
No phone access. -h prints help. Admission precedes the render gates.
.PARAMETER Mode
Admit checks compiled SIMD workers; Nodes compares 25 dog intermediates;
Levels checks exact normalization replay; Gate measures ten Supplied renders;
Seeded renders the capture inputs with deterministic noise; Join runs the bank experiment.
Speech runs our compiled phonemizer and the lowered teacher from Text in process.
ExcitationPair reuses a single decoded utterance and seeded excitation draws for
two host float renders. The second scales only the voiced harmonic noise term.
Pass Text and DriverReceiptPath for the local phonemizer build.
RenderTiming takes the same text and driver receipt. Each run recomputes text to
float PCM. GeneratorSeconds includes the seeded draws. Timers exclude driver
and numeric assembly loading, WAV writing and repeat-output checks. Run zero
includes first-use initialization; compare subsequent runs as warm.
CompareConvolution checks every returned teacher boundary against the previous convolution.
Kernels checks short spans, phase tails, output padding and dilation against the previous kernel.
FrontEnd runs ALBERT, bert_encoder, the predictor and the text encoder on the phonemes of every stored stock capture
and compares token ids, ALBERT and bert_encoder output, F0, N and the aligned text encoding with stock.
.PARAMETER AlbertQuantization
FrontEnd: run ALBERT's and bert_encoder's linears in a DSP integer format, simulated in float, and also compare the
stream after each of ALBERT's 12 repeats. Keys: Rotation (block Hadamard width, 0 none), ActivationBits (0 exact, per
token), WeightBits (0 exact), WeightGroup (input columns per weight step, 0 the whole row), PowerOfTwo (activation steps),
SignSets (random +-1 diagonals ahead of the rotation, cycled over the repeats, 0 none), AlternateRounding (the complement
weight rounding on odd repeats, so the shared layer's rounding errors alternate in sign).
Library compiles and loads the reference, then returns without rendering; dot-source
it (. ./Invoke-KokoroPrecomputedDecoder.ps1 -Mode Library) to call Invoke-OfflineDecoder,
Invoke-OfflineGenerator and the compiled delegates from the caller's scope.
.PARAMETER Threads
Compiled convolution workers, 2 through 64; default 4.
.PARAMETER Runs
Supplied gate renders per case, 1 through 10; default 10. Report run ten as warm.
Speech defaults to one render; an explicit Runs repeats in process with resident weights and kernels.
.PARAMETER CaseName
Optional dog or peach filter for capture diagnostics.
.PARAMETER InputRepository
Read-only main checkout containing the preserved captures, checkpoint and bank.
.PARAMETER OutputDirectory
Outputs below this worktree's build directory. Join defaults to
build/precomputed-decoder-20261014; other modes choose a fresh timestamped child.
Completed results and existing compiled artifacts are never overwritten.
.PARAMETER Seed
Seeded and Join reset this seed for each render, using uniform phase and Gaussian noise.
.PARAMETER Text
Speech mode input for the pinned compiled English phonemizer. One group of at most 510 phonemes.
.PARAMETER Convolution
Direct uses packed 256-bit vectors with the reference FP32 rounding schedule; Reference uses the previous 128-bit worker.
.PARAMETER CompareConvolution
Render the same phonemes and seeded draws through both methods; require bit equality at every returned boundary.
.PARAMETER ReferenceSpeechDirectory
Compare every boundary with an existing Speech receipt instead of rendering a second teacher pass.
.PARAMETER Dense
Vector uses packed double-precision SIMD for dense layers and independent recurrent direction workers.
Scalar retains the original accumulation loops. Both preserve the same rounding boundaries.
.PARAMETER ConvolutionTileFrames
Maximum time tile in frames. Each phase reduces it to fit the declared active-cache budget.
.PARAMETER SelectedUnits
An existing in-process mine.ps1 result, or its selection.clixml record. Reuses
the recorded paths; the unchanged reference reader supplies donor provenance.
.PARAMETER DonorRecords
The existing donors.clixml objects. Reads their precomputed native features and
moments, validates source chunks, and runs the join/generator stage without
decoding the same donors again. Existing WAVs must reproduce exactly.
.PARAMETER h
Show help without compiling, loading weights or rendering.
.EXAMPLE
& ./Invoke-PowerMLDevelopment.ps1 PrecomputedDecoder -Parameters @{Mode='Join'; Seed=17}
.EXAMPLE
& ./Invoke-PowerMLDevelopment.ps1 PrecomputedDecoder -Parameters @{Mode='Speech'; Text='Text to render.'; CompareConvolution=$true}
#>

#requires -Version 7.4
using namespace System.Runtime.Intrinsics
[CmdletBinding()]
param(
    [ValidateSet('Admit','Nodes','Levels','Gate','Seeded','Join','Library','Speech','ExcitationPair','RenderTiming','Kernels','FrontEnd')][string] $Mode = 'Gate',
    [string] $DriverReceiptPath,
    [ValidateRange(0.0,1.0)][double] $VoicedNoiseGain = 0,
    [switch] $BenchmarkDraws,
    [string] $CompareStftAssembly,
    [ValidateRange(2,64)][int] $Threads = [Environment]::ProcessorCount,
    [ValidateRange(1,10)][int] $Runs = 10,
    [ValidateSet('','dog','peach')][string] $CaseName = '',
    [string] $InputRepository = (Split-Path $PSScriptRoot -Parent),
    [string] $OutputDirectory = '',
    [int] $Seed = 17,
    [string] $Text = '',
    [ValidateSet('af_heart','am_michael')][string] $Voice = 'af_heart',
    [ValidateRange(0.1,10)][double] $Speed = 1,
    [ValidateSet('Direct','Reference')][string] $Convolution = 'Direct',
    [switch] $CompareConvolution,
    [string] $ReferenceSpeechDirectory = '',
    [ValidateSet('Vector','Scalar')][string] $Dense = 'Vector',
    [ValidateRange(8,1024)][int] $ConvolutionTileFrames = 1024,
    [Collections.IDictionary] $SelectedUnits = $null,
    [Collections.IDictionary] $AlbertQuantization = $null,
    [object[]] $DonorRecords = @(),
    # A Kokoro.OfflineRender.dll compiled from this file elsewhere (the phone runs no compiler); it must reference
    # System.Private.CoreLib only. Without it the classes below are compiled here.
    [string] $CompiledAssembly = '',
    # Additional original voice-pack pins, supplied by the caller's verified catalog.
    [Collections.Generic.Dictionary[string,string]] $VoicePins = $null,
    [switch] $AlbertWideDense,
    [switch] $AlbertTiledDense,
    [switch] $AlbertRegisterDense,
    [switch] $AlbertWideInput,
    [switch] $AlbertExpansionDense,
    [switch] $AlbertFusedFfn,
    [ValidateRange(12,384)][int] $AlbertFfnTileRows = 24,
    [switch] $AlbertWideAttention,
    [switch] $AlbertBlockedAttention,
    [switch] $AlbertParallelGelu,
    [switch] $VectorLstmProjection,
    [switch] $VectorLstmRecurrence,
    [switch] $ReuseText,
    [ValidateRange(1,65536)][int] $TextPreparationCapacity = 1,
    [switch] $h
)

# A token sequence is a value: two are equal when every token is equal. It keeps its own copy of the tokens, so a
# caller's later change to its array cannot change a key already in a dictionary. Whole sequences are compared, so a
# hash collision cannot produce a match. It derives from System.Object, as the pinned lowering requires of every class.
class OfflineTokenSequence {
    [int[]] $Tokens
    hidden [int] $Hash
    OfflineTokenSequence([int[]] $sequence) {
        $this.Tokens = [int[]]$sequence.Clone()
        [long]$running = 17
        foreach ($token in $this.Tokens) { $running = ($running * 31L + [long]$token) -band 2147483647L }
        $this.Hash = [int]$running
    }
    [bool] Equals([object] $other) {
        if ($null -eq $other -or -not [object]::ReferenceEquals($other.GetType(), $this.GetType())) { return $false }
        $that = [OfflineTokenSequence]$other
        if ($this.Hash -ne $that.Hash -or $this.Tokens.Length -ne $that.Tokens.Length) { return $false }
        for ($i = 0; $i -lt $this.Tokens.Length; $i++) { if ($this.Tokens[$i] -ne $that.Tokens[$i]) { return $false } }
        return $true
    }
    [int] GetHashCode() { return $this.Hash }
}

class OfflineTextPreparation {
    [int[]] $TokenIds
    [float[]] $Bert
    [float[]] $BertEncoder
    [float[]] $TextEncoding
}

# Measured mode: how each generator tick's (point's) AdaIN moments are formed from the cumulative sums of the site's own
# input. Whole: the whole utterance (the stock scope). Block: BlockTicks-tick blocks from the start, each point by its
# own block; a last remainder shorter than half a block joins the block before it. Groups: GroupEnds, each group's last
# tick. Running: everything so far (WindowTicks 0) or the last WindowTicks ticks, reading LookaheadTicks ahead. Every
# scope may add a prior of PriorTicks ticks of the supplied moments (rows never played). TokenContributes, one flag
# per token (null: every token), says whose rows enter the sums; a point is still normalized when its token does not
# contribute. A point with no rows and no prior is an error. Moments are rounded through float as MeasureLevels rounds.
# NudgeSite/NudgePoint/NudgeChannel move that one mean up one float unit (a control); NudgeSite empty is off.
# SuppliedSites (null: none) names the sites that do not measure: each takes its supplied moments for the whole
# utterance, as Supplied mode does, and records what its input then had.
class OfflineMomentPolicy {
    [string[]] $SuppliedSites
    [string] $Scope
    [int] $BlockTicks
    [int[]] $GroupEnds
    [int] $PriorTicks
    [int] $WindowTicks
    [int] $LookaheadTicks
    [bool[]] $TokenContributes
    [int[]] $Probes
    [string] $NudgeSite
    [int] $NudgePoint
    [int] $NudgeChannel

    # cumulative: MeasureCumulative's table. prior: 2 x channels (means, variances) or null. Returns points x channels
    # means (point-major), then points x channels variances.
    [double[]] Moments([double[]] $cumulative, [int] $channels, [int] $points, [int] $rowsPerTick, [double[]] $prior) {
        if ($cumulative.Length -ne $points + 2 * $points * $channels) { throw [System.ArgumentException]::new('Cumulative table shape mismatch.') }
        $usePrior = $this.PriorTicks -gt 0
        if ($usePrior -and ([object]::ReferenceEquals($prior, $null) -or $prior.Length -lt 2 * $channels)) { throw [System.ArgumentException]::new('The policy has a prior and none was supplied.') }
        $kind = 0
        if ($this.Scope -ceq 'Whole') { $kind = 1 } elseif ($this.Scope -ceq 'Block') { $kind = 2 } elseif ($this.Scope -ceq 'Groups') { $kind = 3 } elseif ($this.Scope -ceq 'Running') { $kind = 4 }
        if ($kind -eq 0) { throw [System.ArgumentException]::new('Unknown moment scope.') }
        if ($kind -eq 2 -and $this.BlockTicks -lt 1) { throw [System.ArgumentException]::new('Block scope needs BlockTicks.') }
        if ($kind -eq 3 -and ([object]::ReferenceEquals($this.GroupEnds, $null) -or $this.GroupEnds.Length -lt 1 -or $this.GroupEnds[$this.GroupEnds.Length - 1] -ne $points - 1)) { throw [System.ArgumentException]::new('Groups must end at the last point.') }
        if ($this.WindowTicks -lt 0 -or $this.LookaheadTicks -lt 0 -or $this.PriorTicks -lt 0) { throw [System.ArgumentException]::new('Negative policy span.') }
        $lastBlock = 0
        if ($kind -eq 2) {
            $full = [int][System.Math]::Floor([double]$points / [double]$this.BlockTicks); $remainder = $points - $full * $this.BlockTicks
            $lastBlock = $full - 1
            if ($full -eq 0 -or 2 * $remainder -ge $this.BlockTicks) { $lastBlock = $full }
        }
        $priorRows = [double]$this.PriorTicks * [double]$rowsPerTick
        $output = [double[]]::new(2 * $points * $channels)
        $group = 0
        for ($p = 0; $p -lt $points; $p++) {
            $first = 0; $last = $points - 1
            if ($kind -eq 2) {
                $block = [int][System.Math]::Floor([double]$p / [double]$this.BlockTicks)
                if ($block -gt $lastBlock) { $block = $lastBlock }
                $first = $block * $this.BlockTicks
                if ($block -lt $lastBlock) { $last = $first + $this.BlockTicks - 1 }
            } elseif ($kind -eq 3) {
                while ($this.GroupEnds[$group] -lt $p) { $group++ }
                if ($group -gt 0) { $first = $this.GroupEnds[$group - 1] + 1 }
                $last = $this.GroupEnds[$group]
            } elseif ($kind -eq 4) {
                $last = $p + $this.LookaheadTicks
                if ($last -gt $points - 1) { $last = $points - 1 }
                if ($this.WindowTicks -gt 0) { $first = $last - $this.WindowTicks + 1; if ($first -lt 0) { $first = 0 } }
            }
            $count = $cumulative[$last]
            if ($first -gt 0) { $count = $count - $cumulative[$first - 1] }
            if ($usePrior) { $count = $count + $priorRows }
            if (-not ($count -gt [double]0)) { throw [System.ArgumentException]::new('A point has no rows and no prior.') }
            for ($c = 0; $c -lt $channels; $c++) {
                $sum = $cumulative[$points + $last * $channels + $c]; $squared = $cumulative[$points + ($points + $last) * $channels + $c]
                if ($first -gt 0) { $sum = $sum - $cumulative[$points + ($first - 1) * $channels + $c]; $squared = $squared - $cumulative[$points + ($points + $first - 1) * $channels + $c] }
                if ($usePrior) {
                    $priorMean = $prior[$c]; $priorVariance = $prior[$channels + $c]
                    $sum = $sum + $priorRows * $priorMean; $squared = $squared + $priorRows * ($priorVariance + $priorMean * $priorMean)
                }
                $mean = $sum / $count
                $variance = [System.Math]::Max([double]0, $squared / $count - $mean * $mean)
                $output[$p * $channels + $c] = [double][float]$mean; $output[($points + $p) * $channels + $c] = [double][float]$variance
            }
        }
        return $output
    }
}
# Where per-token AdaIN levels are measured (Live) or replayed (Supplied): one part of the network (Decoder, its ten
# sites, or Generator, its 48), the tokens' durations in decoder frames, the supplied records by site name, and the
# records each site exports.

class OfflineExperimentMath {
    static [int[]] Durations([short[]] $source, [int] $start, [int] $count) {
        $result = [int[]]::new($count)
        for ($i = 0; $i -lt $count; $i++) {
            $value = [int]$source[$start + $i]
            if ($value -le 0) { throw [ArgumentException]::new('Nonpositive bank duration.') }
            $result[$i] = $value
        }
        return $result
    }
    static [int[]] Offsets([int[]] $durations) {
        $result = [int[]]::new($durations.Length + 1)
        for ($i = 0; $i -lt $durations.Length; $i++) { $result[$i + 1] = $result[$i] + $durations[$i] }
        return $result
    }
    static [float[]] EncoderSlice([short[]] $source, [float[]] $scales, [int] $allTokens, [int] $start, [int] $count) {
        if ($source.Length -ne 512 * $allTokens -or $scales.Length -ne 512 -or $start -lt 0 -or $start + $count -gt $allTokens) { throw [ArgumentException]::new('Bank encoder shape mismatch.') }
        $result = [float[]]::new(512 * $count)
        for ($c = 0; $c -lt 512; $c++) {
            for ($i = 0; $i -lt $count; $i++) { $result[$c * $count + $i] = [float]([float]$source[$c * $allTokens + $start + $i] * $scales[$c]) }
        }
        return $result
    }
    static [float[]] HalfSlice([ushort[]] $source, [int] $start, [int] $count) {
        if ($start -lt 0 -or $start + $count -gt $source.Length) { throw [ArgumentException]::new('Bank contour range mismatch.') }
        $result = [float[]]::new($count)
        for ($i = 0; $i -lt $count; $i++) {
            $bits = [int]$source[$start + $i]; $exponent = ($bits -shr 10) -band 31; $mantissa = $bits -band 1023
            $value = [float]0
            if ($exponent -eq 0) { $value = [float]([double]$mantissa * [double]0.000000059604644775390625) }
            elseif ($exponent -lt 31) { $value = [BitConverter]::Int32BitsToSingle((($exponent + 112) -shl 23) -bor ($mantissa -shl 13)) }
            else { throw [ArgumentException]::new('Nonfinite bank contour.') }
            if (($bits -band 32768) -ne 0) { $value = -$value }
            $result[$i] = $value
        }
        return $result
    }
    static [void] CopyFrames([float[]] $source, [int] $sourceFrames, [int] $firstFrame, [int] $count, [float[]] $destination, [int] $destinationFrames, [int] $destinationFirst) {
        if ($source.Length -ne 512 * $sourceFrames -or $destination.Length -ne 512 * $destinationFrames -or $firstFrame -lt 0 -or $firstFrame + $count -gt $sourceFrames -or $destinationFirst -lt 0 -or $destinationFirst + $count -gt $destinationFrames) { throw [ArgumentException]::new('Feature slice range mismatch.') }
        for ($c = 0; $c -lt 512; $c++) { [Array]::Copy($source, $c * $sourceFrames + $firstFrame, $destination, $c * $destinationFrames + $destinationFirst, $count) }
    }
    static [void] AddTokenMoments([double[]] $source, [int] $channels, [int] $tokens, [int] $token, [double[]] $total) {
        if ($source.Length -ne 2 * $channels * ($tokens + 1) -or $total.Length -ne 2 * $channels -or $token -lt 0 -or $token -ge $tokens) { throw [ArgumentException]::new('Token moment shape mismatch.') }
        for ($c = 0; $c -lt $channels; $c++) {
            $total[$c] += $source[2 * $channels + $token * $channels + $c]
            $total[$channels + $c] += $source[2 * $channels + $tokens * $channels + $token * $channels + $c]
        }
    }
    static [double[]] FinishMoments([double[]] $total, [int] $frames) {
        if ($frames -le 0 -or $total.Length % 2 -ne 0) { throw [ArgumentException]::new('Invalid composed moments.') }
        $channels = [int]($total.Length / 2); $result = [double[]]::new($total.Length)
        for ($c = 0; $c -lt $channels; $c++) {
            $mean = $total[$c] / [double]$frames
            $variance = [Math]::Max([double]0, $total[$channels + $c] / [double]$frames - $mean * $mean)
            $result[$c] = [double][float]$mean; $result[$channels + $c] = [double][float]$variance
        }
        return $result
    }
    static [void] AddLiveLevels([double[]] $source, [double[]] $total) {
        if ($source.Length -lt $total.Length) { throw [ArgumentException]::new('Live level shape mismatch.') }
        for ($i = 0; $i -lt $total.Length; $i++) { $total[$i] += $source[$i] }
    }
    static [double[]] AverageLevels([double[]] $total, [int] $count) {
        $result = [double[]]::new($total.Length)
        for ($i = 0; $i -lt $total.Length; $i++) { $result[$i] = [double][float]($total[$i] / [double]$count) }
        return $result
    }
    static [double] Median([double[]] $values) {
        if ($values.Length -eq 0) { return [double]0 }
        $sorted = [double[]]$values.Clone(); [Array]::Sort($sorted)
        $middle = [int][Math]::Floor([double]$sorted.Length / [double]2)
        if ($sorted.Length % 2 -ne 0) { return $sorted[$middle] }
        return ($sorted[$middle - 1] + $sorted[$middle]) / [double]2
    }
    static [double[]] LevelErrors([double[]] $supplied, [double[]] $live, [int] $channels) {
        $means = [double[]]::new($channels); $deviations = [double[]]::new($channels); $maxMean = [double]0; $maxDeviation = [double]0
        for ($c = 0; $c -lt $channels; $c++) {
            $means[$c] = [Math]::Abs($supplied[$c] - $live[$c]) / [Math]::Max([double]0.000000000001, [Math]::Abs($live[$c]))
            $sd = [Math]::Sqrt($live[$channels + $c]); $bankSd = [Math]::Sqrt($supplied[$channels + $c])
            $deviations[$c] = [Math]::Abs($bankSd - $sd) / [Math]::Max([double]0.000000000001, $sd)
            $maxMean = [Math]::Max($maxMean, $means[$c]); $maxDeviation = [Math]::Max($maxDeviation, $deviations[$c])
        }
        return [double[]]@($maxMean, [OfflineExperimentMath]::Median($means), $maxDeviation, [OfflineExperimentMath]::Median($deviations))
    }
    static [float[]] Windows([int[]] $frameOffsets, [int] $extension) {
        if ($extension -le 0 -or $frameOffsets.Length -lt 2) { throw [ArgumentException]::new('Invalid overlap window.') }
        $units = $frameOffsets.Length - 1; $frames = $frameOffsets[$units]; $result = [float[]]::new($units * $frames)
        for ($t = 0; $t -lt $frames; $t++) {
            $leftRamp = [double]1; $accumulated = [float]0
            for ($u = 0; $u -lt $units; $u++) {
                $rightRamp = [double]0
                if ($u + 1 -lt $units) {
                    $position = ([double]$t + [double]0.5 - [double]($frameOffsets[$u + 1] - $extension)) / [double](2 * $extension)
                    if ($position -ge [double]1) { $rightRamp = [double]1 }
                    elseif ($position -gt [double]0) { $sine = [Math]::Sin([double]1.5707963267948966 * $position); $rightRamp = $sine * $sine }
                }
                # A rising sine-squared ramp at each ordered join. Differences telescope,
                # including when a short unit lies inside two overlap windows.
                $weight = [float]($leftRamp - $rightRamp)
                if ($rightRamp -eq [double]0) { $weight = [float]([float]1 - $accumulated) }
                if ($weight -lt [float]0) { throw [ArgumentException]::new('Negative overlap weight.') }
                $result[$u * $frames + $t] = $weight; $accumulated = [float]($accumulated + $weight); $leftRamp = $rightRamp
            }
            if ($accumulated -ne [float]1) { throw [ArgumentException]::new('Overlap weights do not sum exactly to one.') }
        }
        return $result
    }
    static [void] AddWindowedUnit([float[]] $source, [int] $sourceFirst, [int] $targetFirst, [int] $unit, [float[]] $weights, [float[]] $destination, [int] $frames) {
        $sourceFrames = [int]($source.Length / 512)
        if ($destination.Length -ne 512 * $frames -or $weights.Length % $frames -ne 0) { throw [ArgumentException]::new('Overlap shape mismatch.') }
        for ($t = 0; $t -lt $frames; $t++) {
            $weight = $weights[$unit * $frames + $t]
            if ($weight -eq [float]0) { continue }
            $from = $sourceFirst + $t - $targetFirst
            if ($from -lt 0 -or $from -ge $sourceFrames) { throw [ArgumentException]::new('Required donor neighbouring frame is unavailable; no padding invented.') }
            for ($c = 0; $c -lt 512; $c++) {
                $at = $c * $frames + $t
                $destination[$at] = [float]($destination[$at] + [float]($source[$c * $sourceFrames + $from] * $weight))
            }
        }
    }
    static [double[]] JoinMetrics([float[]] $pcm, [int[]] $joins) {
        if ($pcm.Length -lt 480) { throw [ArgumentException]::new('Audio shorter than 20 ms.') }
        $differences = [double[]]::new($pcm.Length - 1)
        for ($i = 0; $i -lt $differences.Length; $i++) { $differences[$i] = [Math]::Abs([double]$pcm[$i + 1] - [double]$pcm[$i]) }
        # Every complete 480-sample window, one-sample hop; 479 differences.
        $windows = [double[]]::new($pcm.Length - 479); $deque = [int[]]::new($differences.Length); $head = 0; $tail = 0
        for ($i = 0; $i -lt $differences.Length; $i++) {
            while ($tail -gt $head -and $differences[$deque[$tail - 1]] -le $differences[$i]) { $tail-- }
            $deque[$tail] = $i; $tail++
            while ($tail -gt $head -and $deque[$head] -lt $i - 478) { $head++ }
            if ($i -ge 478) { $windows[$i - 478] = $differences[$deque[$head]] }
        }
        $baseline = [OfflineExperimentMath]::Median($windows); $ratios = [double[]]::new($joins.Length); $largest = [double]0
        for ($j = 0; $j -lt $joins.Length; $j++) {
            $peak = [double]0; $first = [Math]::Max(0, $joins[$j] - 240); $last = [Math]::Min($differences.Length - 1, $joins[$j] + 239)
            for ($i = $first; $i -le $last; $i++) { $peak = [Math]::Max($peak, $differences[$i]) }
            $ratio = [double]0
            if ($baseline -gt [double]0) { $ratio = $peak / $baseline } elseif ($peak -gt [double]0) { $ratio = [double]::PositiveInfinity }
            $ratios[$j] = $ratio; $largest = [Math]::Max($largest, $ratio)
        }
        return [double[]]@($largest, [OfflineExperimentMath]::Median($ratios), $baseline)
    }
}

class OfflineConvolutionWorker {
    [float[]] $Input
    [float[]] $Weights
    [float[]] $Bias
    [float[]] $Output
    [int[]] $Indices
    [System.Runtime.Intrinsics.Vector128[float][]] $VectorInput
    [bool[]] $ActiveTaps
    [int] $InputChannels
    [int] $OutputChannels
    [int] $InputFrames
    [int] $OutputFrames
    [int] $Kernel
    [int] $Stride
    [int] $Dilation
    [int] $Padding
    [int] $Groups
    [bool] $Transpose
    [int] $FirstChannel
    [int] $LastChannel

    [float] ReadInput([int] $channel, [int] $frame, [int] $tap) {
        $at = $frame * $this.Stride + $tap * $this.Dilation - $this.Padding
        if ($this.Transpose) {
            $at = $frame + $this.Padding - $tap * $this.Dilation
            if ($at -lt 0 -or $at % $this.Stride -ne 0) { return [float]0 }
            $at = [int]($at / $this.Stride)
        }
        if ($at -lt 0 -or $at -ge $this.InputFrames) { return [float]0 }
        return $this.Input[$channel * $this.InputFrames + $at]
    }

    [void] Run() {
        $inputsPerGroup = [int]($this.InputChannels / $this.Groups)
        $outputsPerGroup = [int]($this.OutputChannels / $this.Groups)
        for ($oc = $this.FirstChannel; $oc -lt $this.LastChannel; $oc++) {
            $group = [int](($oc - $oc % $outputsPerGroup) / $outputsPerGroup)
            for ($t = 0; $t -lt $this.OutputFrames; $t += 4) {
                $sum = [System.Runtime.Intrinsics.Vector128[float]]::Zero
                $timeGroup = [int]($t / 4)
                $packedBase = $timeGroup * $this.InputChannels * $this.Kernel
                for ($local = 0; $local -lt $inputsPerGroup; $local++) {
                    $ic = $group * $inputsPerGroup + $local
                    for ($tap = 0; $tap -lt $this.Kernel; $tap++) {
                        $at = ($oc * $inputsPerGroup + $local) * $this.Kernel + $tap
                        if ($this.Transpose) { $at = ($ic * $outputsPerGroup + $oc % $outputsPerGroup) * $this.Kernel + $tap }
                        if (-not $this.ActiveTaps[$timeGroup * $this.Kernel + $tap]) { continue }
                        $values = $this.VectorInput[$packedBase + $ic * $this.Kernel + $tap]
                        $weight = [System.Runtime.Intrinsics.Vector128]::Create($this.Weights[$at])
                        $sum = [System.Runtime.Intrinsics.Vector128]::Add($sum, [System.Runtime.Intrinsics.Vector128]::Multiply($values, $weight))
                    }
                }
                $sum = [System.Runtime.Intrinsics.Vector128]::Add($sum, [System.Runtime.Intrinsics.Vector128]::Create($this.Bias[$oc]))
                $base = $oc * $this.OutputFrames + $t
                $this.Output[$base] = [System.Runtime.Intrinsics.Vector128]::GetElement($sum, 0)
                if ($t + 1 -lt $this.OutputFrames) { $this.Output[$base + 1] = [System.Runtime.Intrinsics.Vector128]::GetElement($sum, 1) }
                if ($t + 2 -lt $this.OutputFrames) { $this.Output[$base + 2] = [System.Runtime.Intrinsics.Vector128]::GetElement($sum, 2) }
                if ($t + 3 -lt $this.OutputFrames) { $this.Output[$base + 3] = [System.Runtime.Intrinsics.Vector128]::GetElement($sum, 3) }
            }
        }
    }
}

class OfflineDirectConvolutionWorker {
    # Stride-1, ungrouped Conv1d: out[oc, t] = bias[oc] + sum over ic, tap of w[oc, ic, tap] * x[ic, t + tap * dilation - padding].
    # Weights are packed once as 16-output-channel 512-bit vectors; the input is a zero-padded copy, so
    # every read is in bounds. Each step loads one weight vector and updates eight time positions.
    [float[]] $Padded
    [System.Runtime.Intrinsics.Vector512[float][]] $Packed
    [float[]] $Bias
    [float[]] $Output
    [int] $InputChannels
    [int] $OutputChannels
    [int] $PaddedFrames
    [int] $OutputFrames
    [int] $WorkFrames
    [int] $OutputStep
    [int] $OutputOffset
    [int] $InputOffset
    [int] $TimeTile
    [int] $Kernel
    [int] $Dilation
    [int] $FirstBlock
    [int] $LastBlock

    [void] Store([System.Runtime.Intrinsics.Vector512[float]] $sum, [int] $block, [int] $frame) {
        if ($frame -ge $this.WorkFrames) { return }
        $destinationFrame = $this.OutputOffset + $frame * $this.OutputStep
        for ($lane = 0; $lane -lt 16; $lane++) {
            $oc = $block * 16 + $lane
            if ($oc -ge $this.OutputChannels) { return }
            $value = [System.Runtime.Intrinsics.Vector512]::GetElement($sum, $lane)
            $this.Output[$oc * $this.OutputFrames + $destinationFrame] = [float]($value + $this.Bias[$oc])
        }
    }

    [void] Run() {
      # Two output-channel blocks share each input broadcast (32 accumulators). Each output's
      # summation order (input channel, then tap) is unchanged, so results stay bit-identical.
      $source = $this.Padded; $weights = $this.Packed
      $inputs = $this.InputChannels; $kernelTaps = $this.Kernel; $tapStride = $this.Dilation
      $rowFrames = $this.PaddedFrames; $shift = $this.InputOffset
      for ($tile = 0; $tile -lt $this.WorkFrames; $tile += $this.TimeTile) {
        $tileEnd = [Math]::Min($tile + $this.TimeTile, $this.WorkFrames)
        $pairEnd = $this.LastBlock - ($this.LastBlock - $this.FirstBlock) % 2
        for ($block = $this.FirstBlock; $block -lt $pairEnd; $block += 2) {
            for ($t = $tile; $t -lt $tileEnd; $t += 8) {
                $a0 = [System.Runtime.Intrinsics.Vector512[float]]::Zero; $a1 = $a0; $a2 = $a0; $a3 = $a0; $a4 = $a0; $a5 = $a0; $a6 = $a0; $a7 = $a0
                $b0 = $a0; $b1 = $a0; $b2 = $a0; $b3 = $a0; $b4 = $a0; $b5 = $a0; $b6 = $a0; $b7 = $a0
                for ($ic = 0; $ic -lt $inputs; $ic++) {
                    $row = $ic * $rowFrames + $t + $shift
                    $firstAt = ($block * $inputs + $ic) * $kernelTaps
                    $secondAt = (($block + 1) * $inputs + $ic) * $kernelTaps
                    for ($tap = 0; $tap -lt $kernelTaps; $tap++) {
                        $wa = $weights[$firstAt + $tap]; $wb = $weights[$secondAt + $tap]
                        $at = $row + $tap * $tapStride
                        $x = [System.Runtime.Intrinsics.Vector512]::Create($source[$at])
                        $a0 = [System.Runtime.Intrinsics.Vector512]::Add($a0, [System.Runtime.Intrinsics.Vector512]::Multiply($wa, $x)); $b0 = [System.Runtime.Intrinsics.Vector512]::Add($b0, [System.Runtime.Intrinsics.Vector512]::Multiply($wb, $x))
                        $x = [System.Runtime.Intrinsics.Vector512]::Create($source[$at + 1])
                        $a1 = [System.Runtime.Intrinsics.Vector512]::Add($a1, [System.Runtime.Intrinsics.Vector512]::Multiply($wa, $x)); $b1 = [System.Runtime.Intrinsics.Vector512]::Add($b1, [System.Runtime.Intrinsics.Vector512]::Multiply($wb, $x))
                        $x = [System.Runtime.Intrinsics.Vector512]::Create($source[$at + 2])
                        $a2 = [System.Runtime.Intrinsics.Vector512]::Add($a2, [System.Runtime.Intrinsics.Vector512]::Multiply($wa, $x)); $b2 = [System.Runtime.Intrinsics.Vector512]::Add($b2, [System.Runtime.Intrinsics.Vector512]::Multiply($wb, $x))
                        $x = [System.Runtime.Intrinsics.Vector512]::Create($source[$at + 3])
                        $a3 = [System.Runtime.Intrinsics.Vector512]::Add($a3, [System.Runtime.Intrinsics.Vector512]::Multiply($wa, $x)); $b3 = [System.Runtime.Intrinsics.Vector512]::Add($b3, [System.Runtime.Intrinsics.Vector512]::Multiply($wb, $x))
                        $x = [System.Runtime.Intrinsics.Vector512]::Create($source[$at + 4])
                        $a4 = [System.Runtime.Intrinsics.Vector512]::Add($a4, [System.Runtime.Intrinsics.Vector512]::Multiply($wa, $x)); $b4 = [System.Runtime.Intrinsics.Vector512]::Add($b4, [System.Runtime.Intrinsics.Vector512]::Multiply($wb, $x))
                        $x = [System.Runtime.Intrinsics.Vector512]::Create($source[$at + 5])
                        $a5 = [System.Runtime.Intrinsics.Vector512]::Add($a5, [System.Runtime.Intrinsics.Vector512]::Multiply($wa, $x)); $b5 = [System.Runtime.Intrinsics.Vector512]::Add($b5, [System.Runtime.Intrinsics.Vector512]::Multiply($wb, $x))
                        $x = [System.Runtime.Intrinsics.Vector512]::Create($source[$at + 6])
                        $a6 = [System.Runtime.Intrinsics.Vector512]::Add($a6, [System.Runtime.Intrinsics.Vector512]::Multiply($wa, $x)); $b6 = [System.Runtime.Intrinsics.Vector512]::Add($b6, [System.Runtime.Intrinsics.Vector512]::Multiply($wb, $x))
                        $x = [System.Runtime.Intrinsics.Vector512]::Create($source[$at + 7])
                        $a7 = [System.Runtime.Intrinsics.Vector512]::Add($a7, [System.Runtime.Intrinsics.Vector512]::Multiply($wa, $x)); $b7 = [System.Runtime.Intrinsics.Vector512]::Add($b7, [System.Runtime.Intrinsics.Vector512]::Multiply($wb, $x))
                    }
                }
                $this.Store($a0, $block, $t); $this.Store($a1, $block, $t + 1); $this.Store($a2, $block, $t + 2); $this.Store($a3, $block, $t + 3)
                $this.Store($a4, $block, $t + 4); $this.Store($a5, $block, $t + 5); $this.Store($a6, $block, $t + 6); $this.Store($a7, $block, $t + 7)
                $this.Store($b0, $block + 1, $t); $this.Store($b1, $block + 1, $t + 1); $this.Store($b2, $block + 1, $t + 2); $this.Store($b3, $block + 1, $t + 3)
                $this.Store($b4, $block + 1, $t + 4); $this.Store($b5, $block + 1, $t + 5); $this.Store($b6, $block + 1, $t + 6); $this.Store($b7, $block + 1, $t + 7)
            }
        }
        for ($block = $pairEnd; $block -lt $this.LastBlock; $block++) {
            for ($t = $tile; $t -lt $tileEnd; $t += 8) {
                $s0 = [System.Runtime.Intrinsics.Vector512[float]]::Zero; $s1 = $s0; $s2 = $s0; $s3 = $s0
                $s4 = $s0; $s5 = $s0; $s6 = $s0; $s7 = $s0
                for ($ic = 0; $ic -lt $this.InputChannels; $ic++) {
                    $row = $ic * $this.PaddedFrames + $t + $this.InputOffset
                    $packedAt = ($block * $this.InputChannels + $ic) * $this.Kernel
                    for ($tap = 0; $tap -lt $this.Kernel; $tap++) {
                        $w = $this.Packed[$packedAt + $tap]
                        $at = $row + $tap * $this.Dilation
                        $s0 = [System.Runtime.Intrinsics.Vector512]::Add($s0, [System.Runtime.Intrinsics.Vector512]::Multiply($w, [System.Runtime.Intrinsics.Vector512]::Create($this.Padded[$at])))
                        $s1 = [System.Runtime.Intrinsics.Vector512]::Add($s1, [System.Runtime.Intrinsics.Vector512]::Multiply($w, [System.Runtime.Intrinsics.Vector512]::Create($this.Padded[$at + 1])))
                        $s2 = [System.Runtime.Intrinsics.Vector512]::Add($s2, [System.Runtime.Intrinsics.Vector512]::Multiply($w, [System.Runtime.Intrinsics.Vector512]::Create($this.Padded[$at + 2])))
                        $s3 = [System.Runtime.Intrinsics.Vector512]::Add($s3, [System.Runtime.Intrinsics.Vector512]::Multiply($w, [System.Runtime.Intrinsics.Vector512]::Create($this.Padded[$at + 3])))
                        $s4 = [System.Runtime.Intrinsics.Vector512]::Add($s4, [System.Runtime.Intrinsics.Vector512]::Multiply($w, [System.Runtime.Intrinsics.Vector512]::Create($this.Padded[$at + 4])))
                        $s5 = [System.Runtime.Intrinsics.Vector512]::Add($s5, [System.Runtime.Intrinsics.Vector512]::Multiply($w, [System.Runtime.Intrinsics.Vector512]::Create($this.Padded[$at + 5])))
                        $s6 = [System.Runtime.Intrinsics.Vector512]::Add($s6, [System.Runtime.Intrinsics.Vector512]::Multiply($w, [System.Runtime.Intrinsics.Vector512]::Create($this.Padded[$at + 6])))
                        $s7 = [System.Runtime.Intrinsics.Vector512]::Add($s7, [System.Runtime.Intrinsics.Vector512]::Multiply($w, [System.Runtime.Intrinsics.Vector512]::Create($this.Padded[$at + 7])))
                    }
                }
                $this.Store($s0, $block, $t); $this.Store($s1, $block, $t + 1); $this.Store($s2, $block, $t + 2); $this.Store($s3, $block, $t + 3)
                $this.Store($s4, $block, $t + 4); $this.Store($s5, $block, $t + 5); $this.Store($s6, $block, $t + 6); $this.Store($s7, $block, $t + 7)
            }
        }
      }
    }

    static [System.Runtime.Intrinsics.Vector512[float][]] PackWeights([float[]] $weights, [int] $outputs, [int] $inputs, [int] $tapCount, [bool] $transpose, [int] $tapStep, [int] $firstTap) {
        if ($weights.Length -ne $outputs * $inputs * $tapCount) { throw [ArgumentException]::new('Packed weight shape mismatch.') }
        if ($tapStep -lt 1 -or $firstTap -lt 0) { throw [ArgumentException]::new('Invalid convolution phase.') }
        $selectedTaps = 0
        if ($firstTap -lt $tapCount) { $selectedTaps = [int](($tapCount - 1 - $firstTap - ($tapCount - 1 - $firstTap) % $tapStep) / $tapStep) + 1 }
        $blocks = [int](($outputs + 15 - ($outputs + 15) % 16) / 16)
        $vectors = [System.Runtime.Intrinsics.Vector512[float][]]::new($blocks * $inputs * $selectedTaps)
        $lanes = [float[]]::new(16)
        for ($block = 0; $block -lt $blocks; $block++) {
            for ($ic = 0; $ic -lt $inputs; $ic++) {
                for ($tap = 0; $tap -lt $selectedTaps; $tap++) {
                    for ($lane = 0; $lane -lt 16; $lane++) {
                        $oc = $block * 16 + $lane; $lanes[$lane] = [float]0
                        if ($oc -lt $outputs) {
                            $weightAt = ($oc * $inputs + $ic) * $tapCount + $firstTap + $tap * $tapStep
                            if ($transpose) { $weightAt = ($ic * $outputs + $oc) * $tapCount + $firstTap + $tap * $tapStep }
                            $lanes[$lane] = $weights[$weightAt]
                        }
                    }
                    $vectors[($block * $inputs + $ic) * $selectedTaps + $tap] = [System.Runtime.Intrinsics.Vector512]::Create($lanes[0], $lanes[1], $lanes[2], $lanes[3], $lanes[4], $lanes[5], $lanes[6], $lanes[7], $lanes[8], $lanes[9], $lanes[10], $lanes[11], $lanes[12], $lanes[13], $lanes[14], $lanes[15])
                }
            }
        }
        return $vectors
    }

    static [float[]] PadInput([float[]] $values, [int] $channels, [int] $frames, [int] $padding, [int] $copyFrames) {
        if ($values.Length -ne $channels * $frames -or $copyFrames -lt $frames + 2 * $padding) { throw [ArgumentException]::new('Padded input shape mismatch.') }
        $copy = [float[]]::new($channels * $copyFrames)
        for ($c = 0; $c -lt $channels; $c++) { [Array]::Copy($values, $c * $frames, $copy, $c * $copyFrames + $padding, $frames) }
        return $copy
    }
}

class OfflineDenseWorker {
    [float[]] $Input
    [System.Runtime.Intrinsics.Vector256[double][]] $Packed
    [System.Runtime.Intrinsics.Vector256[double][]] $Bias
    [float[]] $Output
    [int] $Rows
    [int] $InputChannels
    [int] $OutputChannels
    [int] $FirstBlock
    [int] $LastBlock

    [void] Store([System.Runtime.Intrinsics.Vector256[double]] $sum, [int] $block, [int] $row) {
        if ($row -ge $this.Rows) { return }
        $at = $row * $this.OutputChannels + $block * 4
        $this.Output[$at] = [float][System.Runtime.Intrinsics.Vector256]::GetElement($sum, 0)
        if ($block * 4 + 1 -lt $this.OutputChannels) { $this.Output[$at + 1] = [float][System.Runtime.Intrinsics.Vector256]::GetElement($sum, 1) }
        if ($block * 4 + 2 -lt $this.OutputChannels) { $this.Output[$at + 2] = [float][System.Runtime.Intrinsics.Vector256]::GetElement($sum, 2) }
        if ($block * 4 + 3 -lt $this.OutputChannels) { $this.Output[$at + 3] = [float][System.Runtime.Intrinsics.Vector256]::GetElement($sum, 3) }
    }

    [void] Run() {
        for ($block = $this.FirstBlock; $block -lt $this.LastBlock; $block++) {
            for ($r = 0; $r -lt $this.Rows; $r += 4) {
                $s0 = $this.Bias[$block]; $s1 = $s0; $s2 = $s0; $s3 = $s0
                $xAt = $r * $this.InputChannels; $wAt = $block * $this.InputChannels
                for ($i = 0; $i -lt $this.InputChannels; $i++) {
                    $w = $this.Packed[$wAt + $i]
                    $s0 = [System.Runtime.Intrinsics.Vector256]::Add($s0, [System.Runtime.Intrinsics.Vector256]::Multiply($w, [System.Runtime.Intrinsics.Vector256]::Create([double]$this.Input[$xAt + $i])))
                    $s1 = [System.Runtime.Intrinsics.Vector256]::Add($s1, [System.Runtime.Intrinsics.Vector256]::Multiply($w, [System.Runtime.Intrinsics.Vector256]::Create([double]$this.Input[$xAt + $this.InputChannels + $i])))
                    $s2 = [System.Runtime.Intrinsics.Vector256]::Add($s2, [System.Runtime.Intrinsics.Vector256]::Multiply($w, [System.Runtime.Intrinsics.Vector256]::Create([double]$this.Input[$xAt + 2 * $this.InputChannels + $i])))
                    $s3 = [System.Runtime.Intrinsics.Vector256]::Add($s3, [System.Runtime.Intrinsics.Vector256]::Multiply($w, [System.Runtime.Intrinsics.Vector256]::Create([double]$this.Input[$xAt + 3 * $this.InputChannels + $i])))
                }
                $this.Store($s0, $block, $r); $this.Store($s1, $block, $r + 1); $this.Store($s2, $block, $r + 2); $this.Store($s3, $block, $r + 3)
            }
        }
    }

    static [System.Runtime.Intrinsics.Vector256[double][]] Pack([float[]] $weights, [int] $outputs, [int] $inputs) {
        if ($outputs -lt 1 -or $inputs -lt 1 -or $weights.Length -ne $outputs * $inputs) { throw [ArgumentException]::new('Dense weight shape mismatch.') }
        $blocks = [int](($outputs + 3 - ($outputs + 3) % 4) / 4)
        $vectors = [System.Runtime.Intrinsics.Vector256[double][]]::new($blocks * $inputs)
        $lanes = [double[]]::new(4)
        for ($block = 0; $block -lt $blocks; $block++) {
            for ($i = 0; $i -lt $inputs; $i++) {
                for ($lane = 0; $lane -lt 4; $lane++) {
                    $o = $block * 4 + $lane; $lanes[$lane] = [double]0
                    if ($o -lt $outputs) { $lanes[$lane] = [double]$weights[$o * $inputs + $i] }
                }
                $vectors[$block * $inputs + $i] = [System.Runtime.Intrinsics.Vector256]::Create($lanes[0], $lanes[1], $lanes[2], $lanes[3])
            }
        }
        return $vectors
    }
}

class OfflineAttentionWorker {
    [float[]] $Query
    [float[]] $Key
    [float[]] $Value
    [float[]] $Context
    [double[]] $Attention
    [int] $Rows
    [int] $FirstHead
    [int] $LastHead

    [void] Run() {
        [OfflineUpstreamMath]::AttentionHeads($this.Query, $this.Key, $this.Value, $this.Rows, 12, 768, $this.Context, $this.FirstHead, $this.LastHead, $this.Attention)
    }
}
class OfflineLstmWorker {
    [float[]] $Values
    [float[]] $InputWeights
    [float[]] $HiddenWeights
    [float[]] $InputBias
    [float[]] $HiddenBias
    [float[]] $Output
    [int] $Rows
    [int] $Inputs
    [int] $Hidden
    [int] $FirstDirection
    [int] $LastDirection
    # Phase 0 computes every step's input projection for gates [FirstGate, LastGate) of one
    # direction; phase 1 runs that direction's recurrence. Both add in the same order as
    # OfflineUpstreamMath.Lstm (biases, then inputs, then hidden state) in double precision.
    [double[]] $Projection
    [double[]] $RecurrenceTrace
    [int] $Phase
    [int] $FirstGate
    [int] $LastGate
    [void] Run() {
        if ($this.Phase -eq 0) { [OfflineUpstreamMath]::LstmProjection($this.Values, $this.Rows, $this.Inputs, $this.Hidden, $this.InputWeights, $this.InputBias, $this.HiddenBias, $this.Projection, $this.FirstDirection, $this.FirstGate, $this.LastGate); return }
        if ($this.Phase -eq 1) { [OfflineUpstreamMath]::LstmRecurrence($this.Projection, $this.Rows, $this.Hidden, $this.HiddenWeights, $this.Output, $this.FirstDirection, $this.RecurrenceTrace); return }
        $completed = [OfflineUpstreamMath]::Lstm($this.Values, $this.Rows, $this.Inputs, $this.Hidden, $this.InputWeights, $this.HiddenWeights, $this.InputBias, $this.HiddenBias, $this.Output, $this.FirstDirection, $this.LastDirection, $this.RecurrenceTrace)
    }
}

class OfflineAdaInWorker {
    [float[]] $Values
    [int] $Channels
    [int] $Frames
    [float[]] $Style
    [float[]] $Fc
    [float[]] $Bias
    [float[]] $NormWeight
    [float[]] $NormBias
    [float[]] $Output
    [int] $FirstChannel
    [int] $LastChannel

    [void] Run() {
        $inValues = $this.Values; $outValues = $this.Output; $tFrames = $this.Frames
        $styleValues = $this.Style; $weightFc = $this.Fc; $weightBias = $this.Bias
        $nw = $this.NormWeight; $nb = $this.NormBias
        $totalChannels = $this.Channels; $styleLen = $styleValues.Length
        $framesF = [float]$tFrames
        for ($c = $this.FirstChannel; $c -lt $this.LastChannel; $c++) {
            $gamma = [float]0; $beta = [float]0
            $cStyle = $c * $styleLen
            $cChanStyle = ($c + $totalChannels) * $styleLen
            for ($j = 0; $j -lt $styleLen; $j++) {
                $gamma = [float]($gamma + [float]($weightFc[$cStyle + $j] * $styleValues[$j]))
                $beta = [float]($beta + [float]($weightFc[$cChanStyle + $j] * $styleValues[$j]))
            }
            $gamma = [float]([float]1 + [float]($gamma + $weightBias[$c])); $beta = [float]($beta + $weightBias[$c + $totalChannels])
            $base = $c * $tFrames
            $mean = [float]0
            for ($t = 0; $t -lt $tFrames; $t++) { $mean = [float]($mean + $inValues[$base + $t]) }
            $mean = [float]($mean / $framesF); $variance = [float]0
            for ($t = 0; $t -lt $tFrames; $t++) { $delta = [float]($inValues[$base + $t] - $mean); $variance = [float]($variance + [float]($delta * $delta)) }
            $inverse = [float]([float]1 / [MathF]::Sqrt([float]($variance / $framesF + [float]0.00001)))
            $normW = $nw[$c]; $normB = $nb[$c]
            for ($t = 0; $t -lt $tFrames; $t++) {
                $normal = [float]([float]($inValues[$base + $t] - $mean) * $inverse)
                $normal = [float]([float]($normal * $normW) + $normB)
                $outValues[$base + $t] = [float]([float]($normal * $gamma) + $beta)
            }
        }
    }
}

class OfflineSnakeWorker {
    [float[]] $Values
    [float[]] $alpha
    [int] $Frames
    [float[]] $Output
    [int] $FirstChannel
    [int] $LastChannel

    [void] Run() {
        $inValues = $this.Values; $outValues = $this.Output; $alphaArray = $this.alpha; $tFrames = $this.Frames
        for ($c = $this.FirstChannel; $c -lt $this.LastChannel; $c++) {
            $alphaVal = $alphaArray[$c]
            $inverse = [float]([float]1 / $alphaVal)
            $base = $c * $tFrames
            for ($t = 0; $t -lt $tFrames; $t++) {
                $at = $base + $t; $sine = [MathF]::Sin([float]($alphaVal * $inValues[$at]))
                $outValues[$at] = [float]($inValues[$at] + [float]($inverse * [float]($sine * $sine)))
            }
        }
    }
}

class OfflineRenderMath {
    static [double[]] MeasureLevels([float[]] $values, [int] $channels, [int] $frames, [int[]] $tokenFrames) {
        $totalFrames = 0
        for ($token = 0; $token -lt $tokenFrames.Length; $token++) { if ($tokenFrames[$token] -lt 1) { throw [ArgumentException]::new('Invalid token frame count.') }; $totalFrames += $tokenFrames[$token] }
        if ($totalFrames -ne $frames -or $values.Length -ne $channels * $frames) { throw [ArgumentException]::new('Level export alignment mismatch.') }
        $tokenValues = $channels * $tokenFrames.Length
        $output = [double[]]::new(2 * $channels + 2 * $tokenValues)
        for ($c = 0; $c -lt $channels; $c++) {
            $at = 0; $total = [double]0; $totalSquared = [double]0
            for ($token = 0; $token -lt $tokenFrames.Length; $token++) {
                $sum = [double]0; $squared = [double]0
                for ($i = 0; $i -lt $tokenFrames[$token]; $i++) { $value = [double]$values[$c * $frames + $at]; $sum += $value; $squared += $value * $value; $at++ }
                $output[2 * $channels + $token * $channels + $c] = $sum
                $output[2 * $channels + $tokenValues + $token * $channels + $c] = $squared
                $total += $sum; $totalSquared += $squared
            }
            $mean = $total / [double]$frames
            $variance = [Math]::Max([double]0, $totalSquared / [double]$frames - $mean * $mean)
            $output[$c] = [double][float]$mean; $output[$channels + $c] = [double][float]$variance
        }
        return $output
    }
    # Measured mode: per point (one generator tick's rows; a first extra row joins point 0) the cumulative row count,
    # and per point and channel the cumulative sum and sum of squares of the site's input through the end of that point.
    # Layout: points counts, points x channels sums (point-major), points x channels squares. Accumulated in
    # MeasureLevels' order (each token's sum from zero, added to the total when the token ends; a point inside a token
    # reads total plus the partial token sum), so with every token contributing the last point equals MeasureLevels'
    # totals bit for bit. A token whose flag is false (contributes null: all true) adds nothing.
    static [double[]] MeasureCumulative([float[]] $values, [int] $channels, [int] $frames, [int[]] $tokenFrames, [int] $rowsPerPoint, [bool[]] $contributes) {
        $totalFrames = 0
        for ($token = 0; $token -lt $tokenFrames.Length; $token++) { if ($tokenFrames[$token] -lt 1) { throw [ArgumentException]::new('Invalid token frame count.') }; $totalFrames += $tokenFrames[$token] }
        if ($totalFrames -ne $frames -or $values.Length -ne $channels * $frames -or $rowsPerPoint -lt 1) { throw [ArgumentException]::new('Level export alignment mismatch.') }
        if (-not [object]::ReferenceEquals($contributes, $null) -and $contributes.Length -ne $tokenFrames.Length) { throw [ArgumentException]::new('Token contribution flags do not match the tokens.') }
        $points = [int][Math]::Floor([double]$frames / [double]$rowsPerPoint); $extra = $frames - $points * $rowsPerPoint
        if ($points -lt 1 -or $extra -gt 1) { throw [ArgumentException]::new('Site rows are not whole points.') }
        $output = [double[]]::new($points + 2 * $points * $channels)
        for ($c = 0; $c -lt $channels; $c++) {
            $at = 0; $total = [double]0; $totalSquared = [double]0; $point = 0; $pointEnd = $rowsPerPoint + $extra; $rowsBefore = 0
            for ($token = 0; $token -lt $tokenFrames.Length; $token++) {
                $on = $true
                if (-not [object]::ReferenceEquals($contributes, $null)) { $on = $contributes[$token] }
                $sum = [double]0; $squared = [double]0
                for ($i = 0; $i -lt $tokenFrames[$token]; $i++) {
                    $value = [double]$values[$c * $frames + $at]; $sum += $value; $squared += $value * $value; $at++
                    if ($at -eq $pointEnd) {
                        if ($on) {
                            $output[$points + $point * $channels + $c] = $total + $sum; $output[$points + ($points + $point) * $channels + $c] = $totalSquared + $squared
                            if ($c -eq 0) { $output[$point] = [double]($rowsBefore + $i + 1) }
                        } else {
                            $output[$points + $point * $channels + $c] = $total; $output[$points + ($points + $point) * $channels + $c] = $totalSquared
                            if ($c -eq 0) { $output[$point] = [double]$rowsBefore }
                        }
                        $point++; $pointEnd += $rowsPerPoint
                    }
                }
                if ($on) { $total += $sum; $totalSquared += $squared; $rowsBefore += $tokenFrames[$token] }
            }
        }
        return $output
    }
    # Measured mode: ApplyLevels with each point's own moments (Moments' layout), in the same float arithmetic.
    static [float[]] ApplyPointLevels([float[]] $values, [int] $channels, [int] $frames, [int] $rowsPerPoint, [float[]] $style, [float[]] $fc, [float[]] $bias, [float[]] $normWeight, [float[]] $normBias, [double[]] $moments) {
        $points = [int][Math]::Floor([double]$frames / [double]$rowsPerPoint); $extra = $frames - $points * $rowsPerPoint
        if ($values.Length -ne $channels * $frames -or $points -lt 1 -or $extra -gt 1 -or $moments.Length -ne 2 * $points * $channels -or $fc.Length -ne 2 * $channels * $style.Length -or $bias.Length -ne 2 * $channels) { throw [ArgumentException]::new('Point level shape mismatch.') }
        $output = [float[]]::new($values.Length)
        for ($c = 0; $c -lt $channels; $c++) {
            $gamma = [float]0; $beta = [float]0
            for ($j = 0; $j -lt $style.Length; $j++) {
                $gamma = [float]($gamma + [float]($fc[$c * $style.Length + $j] * $style[$j]))
                $beta = [float]($beta + [float]($fc[($c + $channels) * $style.Length + $j] * $style[$j]))
            }
            $gamma = [float]([float]1 + [float]($gamma + $bias[$c])); $beta = [float]($beta + $bias[$c + $channels])
            $t = 0
            for ($p = 0; $p -lt $points; $p++) {
                $mean = [float]$moments[$p * $channels + $c]; $variance = [float]$moments[($points + $p) * $channels + $c]
                if (-not [float]::IsFinite($mean) -or -not [float]::IsFinite($variance) -or $variance -lt [float]0) { throw [ArgumentException]::new('Invalid point level.') }
                $inverse = [float]([float]1 / [MathF]::Sqrt([float]($variance + [float]0.00001)))
                $end = $t + $rowsPerPoint
                if ($p -eq 0) { $end += $extra }
                while ($t -lt $end) {
                    $normal = [float]([float]($values[$c * $frames + $t] - $mean) * $inverse)
                    $normal = [float]([float]($normal * $normWeight[$c]) + $normBias[$c])
                    $output[$c * $frames + $t] = [float]([float]($normal * $gamma) + $beta)
                    $t++
                }
            }
        }
        return $output
    }
    static [int[]] ScaleFrames([int[]] $durations, [int] $scale) {
        $output = [int[]]::new($durations.Length)
        for ($i = 0; $i -lt $durations.Length; $i++) { $output[$i] = $durations[$i] * $scale }
        return $output
    }
    static [float[]] ApplyLevels([float[]] $values, [int] $channels, [int] $frames, [float[]] $style, [float[]] $fc, [float[]] $bias, [float[]] $normWeight, [float[]] $normBias, [double[]] $statistics) {
        if ($values.Length -ne $channels * $frames -or $statistics.Length -lt 2 * $channels -or $fc.Length -ne 2 * $channels * $style.Length -or $bias.Length -ne 2 * $channels) { throw [ArgumentException]::new('Supplied level shape mismatch.') }
        $output = [float[]]::new($values.Length)
        for ($c = 0; $c -lt $channels; $c++) {
            $mean = [float]$statistics[$c]; $variance = [float]$statistics[$channels + $c]
            if (-not [float]::IsFinite($mean) -or -not [float]::IsFinite($variance) -or $variance -lt [float]0) { throw [ArgumentException]::new('Invalid supplied level.') }
            $gamma = [float]0; $beta = [float]0
            for ($j = 0; $j -lt $style.Length; $j++) {
                $gamma = [float]($gamma + [float]($fc[$c * $style.Length + $j] * $style[$j]))
                $beta = [float]($beta + [float]($fc[($c + $channels) * $style.Length + $j] * $style[$j]))
            }
            $gamma = [float]([float]1 + [float]($gamma + $bias[$c])); $beta = [float]($beta + $bias[$c + $channels])
            $inverse = [float]([float]1 / [MathF]::Sqrt([float]($variance + [float]0.00001)))
            for ($t = 0; $t -lt $frames; $t++) {
                $normal = [float]([float]($values[$c * $frames + $t] - $mean) * $inverse)
                $normal = [float]([float]($normal * $normWeight[$c]) + $normBias[$c])
                $output[$c * $frames + $t] = [float]([float]($normal * $gamma) + $beta)
            }
        }
        return $output
    }
    static [System.Runtime.Intrinsics.Vector128[float][]] PackInputs([float[]] $values, [int[]] $indices, [int] $channels, [int] $inputFrames, [int] $outputFrames, [int] $kernel) {
        $rounded = $outputFrames + (4 - $outputFrames % 4) % 4
        $output = [System.Runtime.Intrinsics.Vector128[float][]]::new([int]($rounded / 4) * $channels * $kernel)
        for ($t = 0; $t -lt $rounded; $t += 4) {
            $packedBase = [int]($t / 4) * $channels * $kernel
            for ($c = 0; $c -lt $channels; $c++) {
                for ($tap = 0; $tap -lt $kernel; $tap++) {
                    $map = $t * $kernel + $tap; $base = $c * $inputFrames
                    $i0 = $indices[$map]; $i1 = $indices[$map + $kernel]; $i2 = $indices[$map + 2 * $kernel]; $i3 = $indices[$map + 3 * $kernel]
                    $v0 = [float]0; $v1 = [float]0; $v2 = [float]0; $v3 = [float]0
                    if ($i0 -ge 0) { $v0 = $values[$base + $i0] }; if ($i1 -ge 0) { $v1 = $values[$base + $i1] }
                    if ($i2 -ge 0) { $v2 = $values[$base + $i2] }; if ($i3 -ge 0) { $v3 = $values[$base + $i3] }
                    $output[$packedBase + $c * $kernel + $tap] = [System.Runtime.Intrinsics.Vector128]::Create($v0, $v1, $v2, $v3)
                }
            }
        }
        return $output
    }
    static [bool[]] ActiveIndices([int[]] $indices, [int] $kernel) {
        $output = [bool[]]::new([int]($indices.Length / (4 * $kernel)))
        # One active flag for every time group and kernel tap.
        $output = [bool[]]::new([int]($indices.Length / 4))
        for ($t = 0; $t -lt [int]($indices.Length / $kernel); $t += 4) {
            for ($tap = 0; $tap -lt $kernel; $tap++) {
                $at = $t * $kernel + $tap
                $output[[int]($t / 4) * $kernel + $tap] = $indices[$at] -ge 0 -or $indices[$at + $kernel] -ge 0 -or $indices[$at + 2 * $kernel] -ge 0 -or $indices[$at + 3 * $kernel] -ge 0
            }
        }
        return $output
    }
    static [int[]] FrameIndices([int] $inputFrames, [int] $outputFrames, [int] $kernel, [int] $stride, [int] $dilation, [int] $padding, [bool] $transpose) {
        $rounded = $outputFrames + (4 - $outputFrames % 4) % 4; $output = [int[]]::new($rounded * $kernel)
        for ($t = 0; $t -lt $rounded; $t++) {
            for ($tap = 0; $tap -lt $kernel; $tap++) {
                $at = $t * $stride + $tap * $dilation - $padding
                if ($transpose) {
                    $at = $t + $padding - $tap * $dilation
                    if ($at -ge 0 -and $at % $stride -eq 0) { $at = [int]($at / $stride) } else { $at = -1 }
                }
                if ($t -ge $outputFrames -or $at -lt 0 -or $at -ge $inputFrames) { $at = -1 }
                $output[$t * $kernel + $tap] = $at
            }
        }
        return $output
    }
    static [float[]] FoldWeights([float[]] $values, [float[]] $gain) {
        if ($gain.Length -lt 1 -or $values.Length % $gain.Length -ne 0) { throw [ArgumentException]::new('Weight normalization shape mismatch.') }
        $width = [int]($values.Length / $gain.Length); $output = [float[]]::new($values.Length)
        for ($row = 0; $row -lt $gain.Length; $row++) {
            $sum = [float]0
            for ($i = 0; $i -lt $width; $i++) { $v = $values[$row * $width + $i]; $sum = [float]($sum + [float]($v * $v)) }
            $scale = [float]($gain[$row] / [MathF]::Sqrt($sum))
            for ($i = 0; $i -lt $width; $i++) { $output[$row * $width + $i] = [float]($values[$row * $width + $i] * $scale) }
        }
        return $output
    }
    static [float[]] Align([float[]] $encoder, [int[]] $durations) {
        $frames = 0
        for ($i = 0; $i -lt $durations.Length; $i++) { if ($durations[$i] -lt 1) { throw [ArgumentException]::new('Nonpositive duration.') }; $frames += $durations[$i] }
        if ($encoder.Length -ne 512 * $durations.Length) { throw [ArgumentException]::new('Encoder alignment shape mismatch.') }
        $output = [float[]]::new(512 * $frames)
        for ($c = 0; $c -lt 512; $c++) {
            $at = 0
            for ($i = 0; $i -lt $durations.Length; $i++) {
                $value = $encoder[$c * $durations.Length + $i]
                for ($j = 0; $j -lt $durations[$i]; $j++) { $output[$c * $frames + $at] = $value; $at++ }
            }
        }
        return $output
    }
    static [float[]] AdaIn([float[]] $values, [int] $channels, [int] $frames, [float[]] $style, [float[]] $fc, [float[]] $bias, [float[]] $normWeight, [float[]] $normBias) {
        if ($values.Length -ne $channels * $frames -or $fc.Length -ne $channels * 2 * $style.Length -or $bias.Length -ne $channels * 2 -or $normWeight.Length -ne $channels -or $normBias.Length -ne $channels) { throw [ArgumentException]::new('AdaIN shape mismatch.') }
        $output = [float[]]::new($values.Length)
        for ($c = 0; $c -lt $channels; $c++) {
            $gamma = [float]0; $beta = [float]0
            for ($j = 0; $j -lt $style.Length; $j++) {
                $gamma = [float]($gamma + [float]($fc[$c * $style.Length + $j] * $style[$j]))
                $beta = [float]($beta + [float]($fc[($c + $channels) * $style.Length + $j] * $style[$j]))
            }
            $gamma = [float]([float]1 + [float]($gamma + $bias[$c])); $beta = [float]($beta + $bias[$c + $channels])
            $mean = [float]0
            for ($t = 0; $t -lt $frames; $t++) { $mean = [float]($mean + $values[$c * $frames + $t]) }
            $mean = [float]($mean / [float]$frames); $variance = [float]0
            for ($t = 0; $t -lt $frames; $t++) { $delta = [float]($values[$c * $frames + $t] - $mean); $variance = [float]($variance + [float]($delta * $delta)) }
            $inverse = [float]([float]1 / [MathF]::Sqrt([float]($variance / [float]$frames + [float]0.00001)))
            for ($t = 0; $t -lt $frames; $t++) {
                $normal = [float]([float]($values[$c * $frames + $t] - $mean) * $inverse)
                $normal = [float]([float]($normal * $normWeight[$c]) + $normBias[$c])
                $output[$c * $frames + $t] = [float]([float]($normal * $gamma) + $beta)
            }
        }
        return $output
    }
    # Field-major order: mean, variance, stdev, epsilon-stdev, projected gamma,
    # beta, gamma with identity offset, norm weight, norm bias, ideal scale, ideal offset.
    static [float[]] ObserveAdaIn([float[]] $values, [int] $channels, [int] $frames, [float[]] $style, [float[]] $fc, [float[]] $bias, [float[]] $nw, [float[]] $nb, [double[]] $levels) {
        $result = [float[]]::new(11 * $channels)
        for ($c = 0; $c -lt $channels; $c++) {
            $mean = [float]0; $variance = [float]0
            if ([object]::ReferenceEquals($null,$levels)) {
                for ($t = 0; $t -lt $frames; $t++) { $mean = [float]($mean + $values[$c * $frames + $t]) }
                $mean = [float]($mean / [float]$frames)
                for ($t = 0; $t -lt $frames; $t++) { $d = [float]($values[$c * $frames + $t] - $mean); $variance = [float]($variance + [float]($d * $d)) }
                $variance = [float]($variance / [float]$frames)
            } else { $mean = [float]$levels[$c]; $variance = [float]$levels[$channels + $c] }
            $gamma = [float]0; $beta = [float]0
            for ($j = 0; $j -lt $style.Length; $j++) {
                $gamma = [float]($gamma + [float]($fc[$c * $style.Length + $j] * $style[$j]))
                $beta = [float]($beta + [float]($fc[($c + $channels) * $style.Length + $j] * $style[$j]))
            }
            $projected = [float]($gamma + $bias[$c]); $gamma = [float]([float]1 + $projected)
            $beta = [float]($beta + $bias[$channels + $c])
            $denominator = [MathF]::Sqrt([float]($variance + [float]0.00001))
            $scale = [float]([float]($nw[$c] * $gamma) / $denominator)
            $result[$c] = $mean; $result[$channels + $c] = $variance
            $result[2 * $channels + $c] = [MathF]::Sqrt($variance); $result[3 * $channels + $c] = $denominator
            $result[4 * $channels + $c] = $projected; $result[5 * $channels + $c] = $beta; $result[6 * $channels + $c] = $gamma
            $result[7 * $channels + $c] = $nw[$c]; $result[8 * $channels + $c] = $nb[$c]
            $result[9 * $channels + $c] = $scale
            $result[10 * $channels + $c] = [float]([float]($nb[$c] * $gamma) + $beta - [float]($mean * $scale))
        }
        return $result
    }
    static [float[]] Leaky([float[]] $values, [float] $slope) {
        $output = [float[]]::new($values.Length)
        for ($i = 0; $i -lt $values.Length; $i++) { $value = $values[$i]; if ($value -lt [float]0) { $value = [float]($value * $slope) }; $output[$i] = $value }
        return $output
    }
    static [float[]] Residual([float[]] $a, [float[]] $b, [float] $scale) {
        if ($a.Length -ne $b.Length) { throw [ArgumentException]::new('Residual shape mismatch.') }
        $output = [float[]]::new($a.Length)
        for ($i = 0; $i -lt $a.Length; $i++) { $output[$i] = [float]([float]($a[$i] + $b[$i]) * $scale) }
        return $output
    }
    static [float[]] Nearest2([float[]] $values, [int] $channels, [int] $frames) {
        $output = [float[]]::new(2 * $values.Length)
        for ($c = 0; $c -lt $channels; $c++) {
            for ($t = 0; $t -lt $frames; $t++) { $output[$c * 2 * $frames + 2 * $t] = $values[$c * $frames + $t]; $output[$c * 2 * $frames + 2 * $t + 1] = $values[$c * $frames + $t] }
        }
        return $output
    }
    static [float[]] Snake([float[]] $values, [float[]] $alpha, [int] $frames) {
        if ($alpha.Length * $frames -ne $values.Length) { throw [ArgumentException]::new('Snake shape mismatch.') }
        $output = [float[]]::new($values.Length)
        for ($c = 0; $c -lt $alpha.Length; $c++) {
            $inverse = [float]([float]1 / $alpha[$c])
            for ($t = 0; $t -lt $frames; $t++) {
                $at = $c * $frames + $t; $sine = [MathF]::Sin([float]($alpha[$c] * $values[$at]))
                $output[$at] = [float]($values[$at] + [float]($inverse * [float]($sine * $sine)))
            }
        }
        return $output
    }
    static [float[]] Average3([float[]] $a, [float[]] $b, [float[]] $c) {
        if ($a.Length -ne $b.Length -or $a.Length -ne $c.Length) { throw [ArgumentException]::new('Average shape mismatch.') }
        $output = [float[]]::new($a.Length)
        for ($i = 0; $i -lt $a.Length; $i++) { $output[$i] = [float]([float]([float]($a[$i] + $b[$i]) + $c[$i]) / [float]3) }
        return $output
    }
    static [float[]] ReflectLeft([float[]] $values, [int] $channels, [int] $frames) {
        $output = [float[]]::new($channels * ($frames + 1))
        for ($c = 0; $c -lt $channels; $c++) {
            $output[$c * ($frames + 1)] = $values[$c * $frames + 1]
            [Array]::Copy($values, $c * $frames, $output, $c * ($frames + 1) + 1, $frames)
        }
        return $output
    }
    static [float[]] Draws([int] $seed, [int] $samples) {
        $rng = [Random]::new($seed); $output = [float[]]::new(9 + 10 * $samples)
        for ($i = 0; $i -lt 9; $i++) { $output[$i] = $rng.NextSingle() }
        for ($i = 9; $i -lt $output.Length; $i += 2) {
            $uniform = $rng.NextDouble()
            while ($uniform -le [double]0) { $uniform = $rng.NextDouble() }
            $radius = [Math]::Sqrt([double]-2 * [Math]::Log($uniform)); $angle = [double]6.283185307179586 * $rng.NextDouble()
            $output[$i] = [float]($radius * [Math]::Cos($angle))
            if ($i + 1 -lt $output.Length) { $output[$i + 1] = [float]($radius * [Math]::Sin($angle)) }
        }
        return $output
    }
    static [float[]] Harmonic([float[]] $f0, [float[]] $draw0, [float[]] $draw1, [float[]] $draw2, [float[]] $weight, [float[]] $bias, [float[]] $components) {
        $samples = 300 * $f0.Length
        if ($draw0.Length -ne 9 -or $draw1.Length -ne 9 * $samples -or $draw2.Length -ne $samples -or $weight.Length -ne 9 -or $bias.Length -ne 1) { throw [ArgumentException]::new('Harmonic source shape mismatch.') }
        $phase = [float[]]::new(9 * $f0.Length)
        for ($h = 0; $h -lt 9; $h++) {
            $sum = [double]0
            for ($t = 0; $t -lt $f0.Length; $t++) {
                $rad = [float]([float]($f0[$t] * [float]($h + 1)) / [float]24000)
                $rad = [float]($rad - [MathF]::Floor($rad)); $sum += [double]$rad
                $phase[$h * $f0.Length + $t] = [float]([float]([float]([float]$sum * [float]2) * [float]3.141592653589793) * [float]300)
            }
        }
        # The initial rand draw is added at sample zero before 300x linear
        # downsampling. Its first sample location is 149.5, so that added value
        # has no contribution to the downsampled phase in this stock graph.
        $output = [float[]]::new($samples)
        for ($t = 0; $t -lt $samples; $t++) {
            # PyTorch area_pixel_compute_source_index multiplies by the
            # float32 reciprocal scale; dividing by 300 rounds differently.
            $position = [float]([float]([float]0.0033333333333333335 * [float]([float]$t + [float]0.5)) - [float]0.5)
            if ($position -lt [float]0) { $position = [float]0 }
            $lower = [int][MathF]::Floor($position); $upper = $lower + 1
            if ($upper -ge $f0.Length) { $upper = $f0.Length - 1 }
            $fraction = [float]($position - [float]$lower); $level = [float]0
            $ft = [int](($t - $t % 300) / 300); $voiced = $f0[$ft] -gt [float]10
            $noiseAmplitude = [float]([float]0.1 / [float]3)
            if ($voiced) { $noiseAmplitude = [float]0.003 }
            for ($h = 0; $h -lt 9; $h++) {
                $angle = [float]([float]([float]([float]1 - $fraction) * $phase[$h * $f0.Length + $lower]) + [float]($fraction * $phase[$h * $f0.Length + $upper]))
                $value = [float]0
                if ($voiced) { $value = [float]([MathF]::Sin($angle) * [float]0.1) }
                $noise = [float]($noiseAmplitude * $draw1[$t * 9 + $h])
                if (-not [object]::ReferenceEquals($null,$components)) { $components[$t * 9 + $h] = $value; $components[9 * $samples + $t * 9 + $h] = $noise }
                $value = [float]($value + $noise)
                $level = [float]($level + [float]($value * $weight[$h]))
            }
            $output[$t] = [MathF]::Tanh([float]($level + $bias[0]))
        }
        return $output
    }
    static [float[]] Stft([float[]] $values) {
        $frames = [int](($values.Length - $values.Length % 5) / 5) + 1
        $output = [float[]]::new(22 * $frames); $window = [float[]]::new(20)
        $cosine = [float[]]::new(220); $sine = [float[]]::new(220)
        for ($i = 0; $i -lt 20; $i++) {
            $window[$i] = [float]([float]0.5 * [float]([float]1 - [MathF]::Cos([float]([float]0.3141592653589793 * [float]$i))))
            for ($k = 0; $k -lt 11; $k++) { $angle = [double]6.283185307179586 * [double]$k * [double]$i / [double]20; $cosine[$k * 20 + $i] = [float][Math]::Cos($angle); $sine[$k * 20 + $i] = [float][Math]::Sin($angle) }
        }
        $windowed = [float[]]::new(20)
        for ($t = 0; $t -lt $frames; $t++) {
            for ($i = 0; $i -lt 20; $i++) {
                $at = $t * 5 + $i - 10
                if ($at -lt 0) { $at = -$at }; if ($at -ge $values.Length) { $at = 2 * $values.Length - 2 - $at }
                $windowed[$i] = [float]($values[$at] * $window[$i])
            }
            for ($k = 0; $k -lt 11; $k++) {
                $real = [float]0; $imaginary = [float]0
                for ($i = 0; $i -lt 20; $i++) {
                    $v = $windowed[$i]; $real = [float]($real + [float]($v * $cosine[$k * 20 + $i])); $imaginary = [float]($imaginary - [float]($v * $sine[$k * 20 + $i]))
                }
                # A real even-length FFT has real DC and Nyquist bins. Do not
                # let rounded sine coefficients create an imaginary residue
                # that changes angle's negative-real branch from +pi to -pi.
                if ($k -eq 0 -or $k -eq 10) { $imaginary = [float]0 }
                $output[$k * $frames + $t] = [MathF]::Sqrt([float]([float]($real * $real) + [float]($imaginary * $imaginary)))
                $output[($k + 11) * $frames + $t] = [MathF]::Atan2($imaginary, $real)
            }
        }
        return $output
    }
    static [float[]] SourceExtra([float[]] $f0, [float[]] $draw2) {
        if ($draw2.Length -ne 300 * $f0.Length) { throw [ArgumentException]::new('Source noise shape mismatch.') }
        $output = [float[]]::new(2 * $draw2.Length)
        for ($t = 0; $t -lt $draw2.Length; $t++) {
            $output[$t] = [float]([float]($draw2[$t] * [float]0.1) / [float]3)
            if ($f0[[int](($t - $t % 300) / 300)] -gt [float]10) { $output[$draw2.Length + $t] = [float]1 }
        }
        return $output
    }
    static [float[]] InverseStft([float[]] $values, [int] $frames) {
        if ($values.Length -ne 22 * $frames) { throw [ArgumentException]::new('iSTFT shape mismatch.') }
        $length = ($frames - 1) * 5 + 20; $wave = [float[]]::new($length); $envelope = [float[]]::new($length)
        $window = [float[]]::new(20); $cosine = [float[]]::new(220); $sine = [float[]]::new(220)
        for ($i = 0; $i -lt 20; $i++) {
            $window[$i] = [float]([float]0.5 * [float]([float]1 - [MathF]::Cos([float]([float]0.3141592653589793 * [float]$i))))
            for ($k = 0; $k -lt 11; $k++) { $angle = [double]6.283185307179586 * [double]$k * [double]$i / [double]20; $cosine[$k * 20 + $i] = [float][Math]::Cos($angle); $sine[$k * 20 + $i] = [float][Math]::Sin($angle) }
        }
        $real = [float[]]::new(11); $imaginary = [float[]]::new(11)
        for ($t = 0; $t -lt $frames; $t++) {
            for ($k = 0; $k -lt 11; $k++) {
                $magnitude = [MathF]::Exp($values[$k * $frames + $t]); $phase = [MathF]::Sin($values[($k + 11) * $frames + $t])
                $real[$k] = [float]($magnitude * [MathF]::Cos($phase)); $imaginary[$k] = [float]($magnitude * [MathF]::Sin($phase))
            }
            for ($i = 0; $i -lt 20; $i++) {
                $sum = [float]0
                for ($k = 0; $k -lt 11; $k++) {
                    $term = [float]([float]($real[$k] * $cosine[$k * 20 + $i]) - [float]($imaginary[$k] * $sine[$k * 20 + $i]))
                    if ($k -gt 0 -and $k -lt 10) { $term = [float]($term * [float]2) }
                    $sum = [float]($sum + $term)
                }
                $at = $t * 5 + $i; $wave[$at] = [float]($wave[$at] + [float]([float]($sum / [float]20) * $window[$i]))
                $envelope[$at] = [float]($envelope[$at] + [float]($window[$i] * $window[$i]))
            }
        }
        $output = [float[]]::new($length - 20)
        for ($i = 0; $i -lt $output.Length; $i++) { $output[$i] = [float]($wave[$i + 10] / $envelope[$i + 10]) }
        return $output
    }
    static [double[]] Compare([float[]] $actual, [float[]] $expected) {
        if ($actual.Length -ne $expected.Length) { throw [ArgumentException]::new('PCM shape mismatch.') }
        $signal = [double]0; $squaredError = [double]0; $maximum = [double]0
        for ($i = 0; $i -lt $actual.Length; $i++) {
            if (-not [float]::IsFinite($actual[$i]) -or -not [float]::IsFinite($expected[$i])) { throw [ArgumentException]::new('Nonfinite PCM.') }
            $delta = [double]$actual[$i] - [double]$expected[$i]; $squaredError += $delta * $delta; $signal += [double]$expected[$i] * [double]$expected[$i]
            $maximum = [Math]::Max($maximum, [Math]::Abs($delta))
        }
        $snr = [double]::PositiveInfinity
        if ($squaredError -gt [double]0) { $snr = [double]10 * [Math]::Log10($signal / $squaredError) }
        return [double[]]@($snr, $maximum)
    }
}

# Stock KModel upstream of the decoder: transformers AlbertModel (PL-BERT), bert_encoder,
# the prosody predictor's LSTMs and AdaLayerNorm, and duration rounding (kokoro/model.py,
# kokoro/modules.py). Arrays are time-major [rows x columns] unless a name says channels.
class OfflineUpstreamMath {
    static [float[]] Linear([float[]] $x, [int] $rows, [int] $inputs, [float[]] $weight, [float[]] $bias, [int] $outputs) {
        if ($x.Length -ne $rows * $inputs -or $weight.Length -ne $outputs * $inputs -or $bias.Length -ne $outputs) { throw [ArgumentException]::new('Linear shape mismatch.') }
        $y = [float[]]::new($rows * $outputs)
        for ($r = 0; $r -lt $rows; $r++) {
            $xAt = $r * $inputs
            for ($o = 0; $o -lt $outputs; $o++) {
                $wAt = $o * $inputs; $sum = [double]$bias[$o]
                for ($i = 0; $i -lt $inputs; $i++) { $sum += [double]$x[$xAt + $i] * [double]$weight[$wAt + $i] }
                $y[$r * $outputs + $o] = [float]$sum
            }
        }
        return $y
    }
    static [float[]] LayerNorm([float[]] $x, [int] $rows, [int] $columns, [float[]] $gamma, [float[]] $beta, [double] $epsilon) {
        if ($x.Length -ne $rows * $columns -or $gamma.Length -ne $columns -or $beta.Length -ne $columns) { throw [ArgumentException]::new('LayerNorm shape mismatch.') }
        $y = [float[]]::new($x.Length)
        for ($r = 0; $r -lt $rows; $r++) {
            $at = $r * $columns; $mean = [double]0; $variance = [double]0
            for ($c = 0; $c -lt $columns; $c++) { $mean += [double]$x[$at + $c] }
            $mean = $mean / [double]$columns
            for ($c = 0; $c -lt $columns; $c++) { $delta = [double]$x[$at + $c] - $mean; $variance += $delta * $delta }
            $inverse = [double]1 / [Math]::Sqrt($variance / [double]$columns + $epsilon)
            for ($c = 0; $c -lt $columns; $c++) { $y[$at + $c] = [float](([double]$x[$at + $c] - $mean) * $inverse * [double]$gamma[$c] + [double]$beta[$c]) }
        }
        return $y
    }
    static [float[]] AdaLayerNorm([float[]] $x, [int] $rows, [int] $columns, [float[]] $affine, [double] $epsilon) {
        # AdaLayerNorm: layer_norm without affine, then (1 + gamma) * x + beta, gamma and beta from fc(style).
        if ($x.Length -ne $rows * $columns -or $affine.Length -ne 2 * $columns) { throw [ArgumentException]::new('AdaLayerNorm shape mismatch.') }
        $y = [float[]]::new($x.Length)
        for ($r = 0; $r -lt $rows; $r++) {
            $at = $r * $columns; $mean = [double]0; $variance = [double]0
            for ($c = 0; $c -lt $columns; $c++) { $mean += [double]$x[$at + $c] }
            $mean = $mean / [double]$columns
            for ($c = 0; $c -lt $columns; $c++) { $delta = [double]$x[$at + $c] - $mean; $variance += $delta * $delta }
            $inverse = [double]1 / [Math]::Sqrt($variance / [double]$columns + $epsilon)
            for ($c = 0; $c -lt $columns; $c++) {
                $normal = ([double]$x[$at + $c] - $mean) * $inverse
                $y[$at + $c] = [float](([double]1 + [double]$affine[$c]) * $normal + [double]$affine[$columns + $c])
            }
        }
        return $y
    }
    static [float[]] Hadamard([float[]] $x, [int] $rows, [int] $columns, [int] $block) {
        # Orthonormal block Hadamard over each row's columns, block a power of two dividing columns: W x = (W H)(H x).
        if ($x.Length -ne $rows * $columns -or $block -lt 2 -or ($block -band ($block - 1)) -ne 0 -or $columns % $block -ne 0) { throw [ArgumentException]::new('Hadamard shape mismatch.') }
        $y = [double[]]::new($x.Length); $out = [float[]]::new($x.Length); $scale = [double]1 / [Math]::Sqrt([double]$block)
        for ($i = 0; $i -lt $x.Length; $i++) { $y[$i] = [double]$x[$i] }
        for ($base = 0; $base -lt $x.Length; $base += $block) {
            for ($h = 1; $h -lt $block; $h = $h * 2) {
                for ($i = $base; $i -lt $base + $block; $i += 2 * $h) {
                    for ($j = $i; $j -lt $i + $h; $j++) { $a = $y[$j]; $b = $y[$j + $h]; $y[$j] = $a + $b; $y[$j + $h] = $a - $b }
                }
            }
        }
        for ($i = 0; $i -lt $x.Length; $i++) { $out[$i] = [float]($y[$i] * $scale) }
        return $out
    }
    static [float[]] ScaleColumns([float[]] $x, [int] $rows, [int] $columns, [float[]] $factors) {
        # Each column times its factor (a diagonal on the right).
        if ($x.Length -ne $rows * $columns -or $factors.Length -ne $columns) { throw [ArgumentException]::new('ScaleColumns shape mismatch.') }
        $y = [float[]]::new($x.Length)
        for ($i = 0; $i -lt $x.Length; $i++) { $y[$i] = [float]([double]$x[$i] * [double]$factors[$i % $columns]) }
        return $y
    }
    static [float[]] QuantizeRowsComplement([float[]] $x, [int] $rows, [int] $columns, [int] $group, [int] $bits) {
        # The complement of nearest rounding on the same grid: q2 = round(2 v / step - q1), so q1 and q2 average to within
        # a quarter step of v and their errors point opposite ways.
        if ($x.Length -ne $rows * $columns -or $group -lt 1 -or $columns % $group -ne 0) { throw [ArgumentException]::new('QuantizeRowsComplement shape mismatch.') }
        $y = [float[]]::new($x.Length); $top = [Math]::Pow([double]2, [double]($bits - 1)) - [double]1
        for ($start = 0; $start -lt $x.Length; $start += $group) {
            $peak = [double]0
            for ($i = $start; $i -lt $start + $group; $i++) { $peak = [Math]::Max($peak, [Math]::Abs([double]$x[$i])) }
            if ($peak -eq [double]0) { continue }
            $step = $peak / $top
            for ($i = $start; $i -lt $start + $group; $i++) {
                $v = [double]$x[$i] / $step; $q1 = [Math]::Max(-$top, [Math]::Min($top, [Math]::Round($v)))
                $y[$i] = [float]([Math]::Max(-$top, [Math]::Min($top, [Math]::Round([double]2 * $v - $q1))) * $step)
            }
        }
        return $y
    }
    static [float[]] QuantizeRows([float[]] $x, [int] $rows, [int] $columns, [int] $group, [int] $bits, [bool] $powerOfTwo) {
        # Symmetric integer rounding with one step per row and group of columns (largest magnitude over 2^(bits-1) - 1,
        # or the next power of two at or above it); returns the dequantized values.
        if ($x.Length -ne $rows * $columns -or $group -lt 1 -or $columns % $group -ne 0) { throw [ArgumentException]::new('QuantizeRows shape mismatch.') }
        $y = [float[]]::new($x.Length); $top = [Math]::Pow([double]2, [double]($bits - 1)) - [double]1
        for ($start = 0; $start -lt $x.Length; $start += $group) {
            $peak = [double]0
            for ($i = $start; $i -lt $start + $group; $i++) { $peak = [Math]::Max($peak, [Math]::Abs([double]$x[$i])) }
            if ($peak -eq [double]0) { continue }
            $step = $peak / $top
            if ($powerOfTwo) { $step = [Math]::Pow([double]2, [Math]::Ceiling([Math]::Log2($step))) }
            for ($i = $start; $i -lt $start + $group; $i++) { $y[$i] = [float]([Math]::Max(-$top, [Math]::Min($top, [Math]::Round([double]$x[$i] / $step))) * $step) }
        }
        return $y
    }
    static [float[]] Add([float[]] $a, [float[]] $b) {
        if ($a.Length -ne $b.Length) { throw [ArgumentException]::new('Add shape mismatch.') }
        $y = [float[]]::new($a.Length)
        for ($i = 0; $i -lt $a.Length; $i++) { $y[$i] = [float]([double]$a[$i] + [double]$b[$i]) }
        return $y
    }
    static [float[]] GeluNew([float[]] $x) {
        # transformers gelu_new: 0.5 x (1 + tanh(sqrt(2 / pi) (x + 0.044715 x^3)))
        $y = [float[]]::new($x.Length); $scale = [Math]::Sqrt([double]2 / [Math]::PI)
        for ($i = 0; $i -lt $x.Length; $i++) {
            $v = [double]$x[$i]
            $y[$i] = [float]([double]0.5 * $v * ([double]1 + [Math]::Tanh($scale * ($v + [double]0.044715 * $v * $v * $v))))
        }
        return $y
    }
    static [float[]] AlbertEmbeddings([int[]] $ids, [float[]] $words, [float[]] $positions, [float[]] $types, [int] $width) {
        # word + position (0..rows-1) + token type 0; LayerNorm is applied by the caller.
        $rows = $ids.Length
        if ($rows * $width -gt $positions.Length -or $types.Length -lt $width) { throw [ArgumentException]::new('Embedding extent exceeded.') }
        $y = [float[]]::new($rows * $width)
        for ($t = 0; $t -lt $rows; $t++) {
            if ($ids[$t] -lt 0 -or ($ids[$t] + 1) * $width -gt $words.Length) { throw [ArgumentException]::new('Token outside vocabulary.') }
            for ($c = 0; $c -lt $width; $c++) {
                $y[$t * $width + $c] = [float]([double]$words[$ids[$t] * $width + $c] + [double]$positions[$t * $width + $c] + [double]$types[$c])
            }
        }
        return $y
    }
    static [float[]] SelfAttention([float[]] $query, [float[]] $key, [float[]] $value, [int] $rows, [int] $heads, [int] $width, [double[]] $attention) {
        $context = [float[]]::new($rows * $width)
        [OfflineUpstreamMath]::AttentionHeads($query, $key, $value, $rows, $heads, $width, $context, 0, $heads, $attention)
        return $context
    }

    static [void] AttentionHeads([float[]] $query, [float[]] $key, [float[]] $value, [int] $rows, [int] $heads, [int] $width, [float[]] $context, [int] $firstHead, [int] $lastHead, [double[]] $attention) {
        # Unmasked scaled dot-product attention per head (a single unpadded utterance).
        $headWidth = [int]($width / $heads)
        if ($query.Length -ne $rows * $width -or $key.Length -ne $query.Length -or $value.Length -ne $query.Length -or $headWidth * $heads -ne $width) { throw [ArgumentException]::new('Attention shape mismatch.') }
        $scores = [double[]]::new($rows)
        $scale = [double]1 / [Math]::Sqrt([double]$headWidth)
        for ($h = $firstHead; $h -lt $lastHead; $h++) {
            $offset = $h * $headWidth
            for ($i = 0; $i -lt $rows; $i++) {
                $maximum = [double]::NegativeInfinity
                for ($j = 0; $j -lt $rows; $j++) {
                    $dot = [double]0
                    for ($d = 0; $d -lt $headWidth; $d++) { $dot += [double]$query[$i * $width + $offset + $d] * [double]$key[$j * $width + $offset + $d] }
                    $scores[$j] = $dot * $scale
                    if ($scores[$j] -gt $maximum) { $maximum = $scores[$j] }
                }
                $total = [double]0
                for ($j = 0; $j -lt $rows; $j++) { $scores[$j] = [Math]::Exp($scores[$j] - $maximum); $total += $scores[$j] }
                if (-not [object]::ReferenceEquals($null,$attention)) { for ($j = 0; $j -lt $rows; $j++) { $attention[($h * $rows + $i) * $rows + $j] = $scores[$j] / $total } }
                for ($d = 0; $d -lt $headWidth; $d++) {
                    $sum = [double]0
                    for ($j = 0; $j -lt $rows; $j++) { $sum += $scores[$j] * [double]$value[$j * $width + $offset + $d] }
                    $context[$i * $width + $offset + $d] = [float]($sum / $total)
                }
            }
        }

    }
    static [float[]] Lstm([float[]] $x, [int] $rows, [int] $inputs, [int] $hidden, [float[]] $inputWeights, [float[]] $hiddenWeights, [float[]] $inputBias, [float[]] $hiddenBias, [float[]] $y, [int] $firstDirection, [int] $lastDirection, [double[]] $trace) {
        # Bidirectional single-layer nn.LSTM, gate order i, f, g, o. Weights hold the forward
        # direction followed by the reverse direction. Output [rows x 2 hidden], forward first.
        $gates = 4 * $hidden
        if ($x.Length -ne $rows * $inputs -or $inputWeights.Length -ne 2 * $gates * $inputs -or $hiddenWeights.Length -ne 2 * $gates * $hidden -or
            $inputBias.Length -ne 2 * $gates -or $hiddenBias.Length -ne 2 * $gates -or $y.Length -ne $rows * 2 * $hidden -or
            $firstDirection -lt 0 -or $lastDirection -gt 2 -or $firstDirection -ge $lastDirection) { throw [ArgumentException]::new('LSTM shape mismatch.') }
        $state = [double[]]::new($hidden); $cell = [double[]]::new($hidden); $pre = [double[]]::new($gates)
        for ($direction = $firstDirection; $direction -lt $lastDirection; $direction++) {
            for ($j = 0; $j -lt $hidden; $j++) { $state[$j] = [double]0; $cell[$j] = [double]0 }
            for ($step = 0; $step -lt $rows; $step++) {
                $t = $step
                if ($direction -eq 1) { $t = $rows - 1 - $step }
                for ($g = 0; $g -lt $gates; $g++) {
                    $row = $direction * $gates + $g
                    $sum = [double]$inputBias[$row] + [double]$hiddenBias[$row]
                    $wAt = $row * $inputs; $xAt = $t * $inputs
                    for ($i = 0; $i -lt $inputs; $i++) { $sum += [double]$inputWeights[$wAt + $i] * [double]$x[$xAt + $i] }
                    $hAt = $row * $hidden
                    for ($i = 0; $i -lt $hidden; $i++) { $sum += [double]$hiddenWeights[$hAt + $i] * $state[$i] }
                    $pre[$g] = $sum
                }
                for ($j = 0; $j -lt $hidden; $j++) {
                    $inputGate = [double]1 / ([double]1 + [Math]::Exp(-$pre[$j]))
                    $forgetGate = [double]1 / ([double]1 + [Math]::Exp(-$pre[$hidden + $j]))
                    $candidate = [Math]::Tanh($pre[2 * $hidden + $j])
                    $outputGate = [double]1 / ([double]1 + [Math]::Exp(-$pre[3 * $hidden + $j]))
                    $cell[$j] = $forgetGate * $cell[$j] + $inputGate * $candidate
                    $state[$j] = $outputGate * [Math]::Tanh($cell[$j])
                    $y[$t * 2 * $hidden + $direction * $hidden + $j] = [float]$state[$j]
                    if (-not [object]::ReferenceEquals($null,$trace)) { [OfflineUpstreamMath]::StoreLstmTrace($trace,$rows,$hidden,$direction,$t,$j,$inputGate,$forgetGate,$candidate,$outputGate,$cell[$j],$state[$j]) }
                }
            }
        }
        return $y
    }
    static [void] LstmProjection([float[]] $x, [int] $rows, [int] $inputs, [int] $hidden, [float[]] $inputWeights, [float[]] $inputBias, [float[]] $hiddenBias, [double[]] $projection, [int] $direction, [int] $firstGate, [int] $lastGate) {
        $gates = 4 * $hidden
        if ($projection.Length -ne 2 * $rows * $gates -or $firstGate -lt 0 -or $lastGate -gt $gates) { throw [ArgumentException]::new('LSTM projection shape mismatch.') }
        for ($t = 0; $t -lt $rows; $t++) {
            $xAt = $t * $inputs; $outAt = ($direction * $rows + $t) * $gates
            for ($g = $firstGate; $g -lt $lastGate; $g++) {
                $row = $direction * $gates + $g
                $sum = [double]$inputBias[$row] + [double]$hiddenBias[$row]
                $wAt = $row * $inputs
                for ($i = 0; $i -lt $inputs; $i++) { $sum += [double]$inputWeights[$wAt + $i] * [double]$x[$xAt + $i] }
                $projection[$outAt + $g] = $sum
            }
        }
    }
    static [void] LstmRecurrence([double[]] $projection, [int] $rows, [int] $hidden, [float[]] $hiddenWeights, [float[]] $y, [int] $direction, [double[]] $trace) {
        $gates = 4 * $hidden
        $state = [double[]]::new($hidden); $cell = [double[]]::new($hidden); $pre = [double[]]::new($gates)
        for ($step = 0; $step -lt $rows; $step++) {
            $t = $step
            if ($direction -eq 1) { $t = $rows - 1 - $step }
            $inAt = ($direction * $rows + $t) * $gates
            for ($g = 0; $g -lt $gates; $g++) {
                $sum = $projection[$inAt + $g]
                $hAt = ($direction * $gates + $g) * $hidden
                for ($i = 0; $i -lt $hidden; $i++) { $sum += [double]$hiddenWeights[$hAt + $i] * $state[$i] }
                $pre[$g] = $sum
            }
            for ($j = 0; $j -lt $hidden; $j++) {
                $inputGate = [double]1 / ([double]1 + [Math]::Exp(-$pre[$j]))
                $forgetGate = [double]1 / ([double]1 + [Math]::Exp(-$pre[$hidden + $j]))
                $candidate = [Math]::Tanh($pre[2 * $hidden + $j])
                $outputGate = [double]1 / ([double]1 + [Math]::Exp(-$pre[3 * $hidden + $j]))
                $cell[$j] = $forgetGate * $cell[$j] + $inputGate * $candidate
                $state[$j] = $outputGate * [Math]::Tanh($cell[$j])
                $y[$t * 2 * $hidden + $direction * $hidden + $j] = [float]$state[$j]
                if (-not [object]::ReferenceEquals($null,$trace)) { [OfflineUpstreamMath]::StoreLstmTrace($trace,$rows,$hidden,$direction,$t,$j,$inputGate,$forgetGate,$candidate,$outputGate,$cell[$j],$state[$j]) }
            }
        }
    }
    static [void] StoreLstmTrace([double[]] $trace, [int] $rows, [int] $hidden, [int] $direction, [int] $row, [int] $unit, [double] $inputGate, [double] $forgetGate, [double] $proposal, [double] $outputGate, [double] $cell, [double] $hiddenState) {
        $offset=(($direction*$rows+$row)*6)*$hidden+$unit
        $trace[$offset]=$inputGate
        $trace[$offset+$hidden]=$forgetGate
        $trace[$offset+2*$hidden]=$proposal
        $trace[$offset+3*$hidden]=$outputGate
        $trace[$offset+4*$hidden]=$cell
        $trace[$offset+5*$hidden]=$hiddenState
    }
    static [float[]] AppendStyle([float[]] $x, [int] $rows, [int] $columns, [float[]] $style) {
        $width = $columns + $style.Length
        if ($x.Length -ne $rows * $columns) { throw [ArgumentException]::new('Style append shape mismatch.') }
        $y = [float[]]::new($rows * $width)
        for ($r = 0; $r -lt $rows; $r++) {
            for ($c = 0; $c -lt $columns; $c++) { $y[$r * $width + $c] = $x[$r * $columns + $c] }
            for ($c = 0; $c -lt $style.Length; $c++) { $y[$r * $width + $columns + $c] = $style[$c] }
        }
        return $y
    }
    static [int[]] Durations([float[]] $logits, [int] $rows, [int] $bins, [double] $speed) {
        # sigmoid(logits).sum(-1) / speed, rounded half to even (torch.round), clamped to at least 1.
        if ($logits.Length -ne $rows * $bins -or $speed -le [double]0) { throw [ArgumentException]::new('Duration shape mismatch.') }
        $durations = [int[]]::new($rows)
        for ($r = 0; $r -lt $rows; $r++) {
            $sum = [float]0
            for ($b = 0; $b -lt $bins; $b++) { $sum += [float]([double]1 / ([double]1 + [Math]::Exp(-[double]$logits[$r * $bins + $b]))) }
            $rounded = [Math]::Round([double]$sum / $speed)
            if ($rounded -lt [double]1) { $rounded = [double]1 }
            $durations[$r] = [int]$rounded
        }
        return $durations
    }
    static [float[]] ExpandChannels([float[]] $x, [int] $rows, [int] $columns, [int[]] $durations) {
        # Time-major token rows to channel-major frames: x^T @ alignment.
        if ($x.Length -ne $rows * $columns -or $durations.Length -ne $rows) { throw [ArgumentException]::new('Expansion shape mismatch.') }
        $frames = 0
        for ($r = 0; $r -lt $rows; $r++) { $frames += $durations[$r] }
        $y = [float[]]::new($columns * $frames); $at = 0
        for ($r = 0; $r -lt $rows; $r++) {
            for ($k = 0; $k -lt $durations[$r]; $k++) {
                for ($c = 0; $c -lt $columns; $c++) { $y[$c * $frames + $at] = $x[$r * $columns + $c] }
                $at++
            }
        }
        return $y
    }
    static [float[]] ChannelsToRows([float[]] $x, [int] $channels, [int] $frames) {
        if ($x.Length -ne $channels * $frames) { throw [ArgumentException]::new('Transpose shape mismatch.') }
        $y = [float[]]::new($x.Length)
        for ($c = 0; $c -lt $channels; $c++) { for ($f = 0; $f -lt $frames; $f++) { $y[$f * $channels + $c] = $x[$c * $frames + $f] } }
        return $y
    }
    static [float[]] RowsToChannels([float[]] $x, [int] $frames, [int] $channels) {
        if ($x.Length -ne $channels * $frames) { throw [ArgumentException]::new('Transpose shape mismatch.') }
        $y = [float[]]::new($x.Length)
        for ($f = 0; $f -lt $frames; $f++) { for ($c = 0; $c -lt $channels; $c++) { $y[$c * $frames + $f] = $x[$f * $channels + $c] } }
        return $y
    }
}

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($h) { Get-Help $PSCommandPath -Detailed; return }
if ($Mode -eq 'Speech' -and [string]::IsNullOrWhiteSpace($Text)) { throw 'Speech requires Text.' }
if ($CompareConvolution -and $Mode -ne 'Speech') { throw 'CompareConvolution requires Speech mode.' }
if ($ReferenceSpeechDirectory -and $Mode -ne 'Speech') { throw 'ReferenceSpeechDirectory requires Speech mode.' }
if ($CompareConvolution -and $ReferenceSpeechDirectory) { throw 'Choose a fresh convolution comparison or a recorded speech reference.' }
if ($CaseName) { $CaseName = $CaseName.ToLowerInvariant() }
if ($Mode -eq 'Nodes' -and $CaseName -eq 'peach') { throw 'The supplied intermediate-node reference covers dog only.' }
. "$PSScriptRoot/../PowerML.ps1"
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
if (-not $OutputDirectory) {
    $OutputDirectory = Join-Path $root 'build/precomputed-decoder-20261014'
    if ($Mode -ne 'Join') { $OutputDirectory = Join-Path $OutputDirectory ($Mode + '-' + [DateTime]::UtcNow.ToString('yyyyMMdd-HHmmssfff')) }
}
$output = [IO.Path]::GetFullPath($OutputDirectory)
if (-not $output.StartsWith((Join-Path $root 'build') + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) { throw 'Output must be in this worktree build/.' }
[void][IO.Directory]::CreateDirectory($output)
$finishedOutputs = switch ($Mode) {
    'Gate' { 'part1-gate.clixml' }
    'Nodes' { 'nodes.clixml' }
    'Levels' { 'dog-level-gate.clixml'; 'peach-level-gate.clixml' }
    'Seeded' { 'dog-seeded-pcm.f32'; 'peach-seeded-pcm.f32' }
    'Join' { 'store-size.clixml' }
    'Speech' { 'speech.clixml'; 'speech.wav' }
    'ExcitationPair' { 'baseline.wav'; 'voiced-noise-off.wav'; 'voiced-noise-scaled.wav'; 'excitation-pair.clixml' }
    'RenderTiming' { 'render-times.csv'; 'timed.wav' }
    'FrontEnd' { 'frontend.clixml' }
}
foreach ($finishedOutput in $finishedOutputs) {
    if ([IO.File]::Exists((Join-Path $output $finishedOutput))) { throw 'Existing completed result is immutable; choose a fresh output directory.' }
}
$sourceHash = (Get-FileHash -LiteralPath $PSCommandPath).Hash
$referenceSourceTokens=$null;$referenceSourceErrors=$null
$referenceSourceAst=[Management.Automation.Language.Parser]::ParseFile($PSCommandPath,[ref]$referenceSourceTokens,[ref]$referenceSourceErrors)
if($referenceSourceErrors.Count -or (Get-FileHash -LiteralPath $PSCommandPath).Hash -cne $sourceHash){throw 'Reference source changed or failed parsing during initialization.'}
if ($CompiledAssembly) {
    $dll = [IO.Path]::GetFullPath($CompiledAssembly)
    $assembly = [Reflection.Assembly]::LoadFrom($dll)
    $references = @($assembly.GetReferencedAssemblies() | ForEach-Object Name)
    if ($references.Count -ne 1 -or $references[0] -cne 'System.Private.CoreLib') { throw 'The supplied numeric kernels must reference System.Private.CoreLib only.' }
    $admission = [pscustomobject]@{ SHA256 = (Get-FileHash -LiteralPath $dll).Hash; ClrOnlyAdmitted = $true }
}
else {
    # The pinned single-file PSLowering compiler (as Invoke-HexagonDevelopment.ps1 pins it), cached under build/ by hash.
    $loweringCommit = 'bb0f67a2bf16e54086c35ff96c0d8a5e523f0519'
    $loweringHash = '6900FC735D5F463ECFDB0241B326D959CF7A8B8A252B56B1A7734F20D3BD9BD6'
    $compiler = Join-Path $root "build/lowered-hexagon/compiler/$loweringHash/Export-LoweredAssembly.ps1"
    if (-not [IO.File]::Exists($compiler)) {
        $loweringBytes = (Invoke-WebRequest -Uri "https://raw.githubusercontent.com/MansfieldPlumbing/PSC/$loweringCommit/Export-LoweredAssembly.ps1" -UseBasicParsing).RawContentStream.ToArray()
        if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($loweringBytes)) -cne $loweringHash) { throw 'Pinned PSLowering compiler hash mismatch.' }
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($compiler)); [IO.File]::WriteAllBytes($compiler, $loweringBytes)
    }
    if ((Get-FileHash -LiteralPath $compiler).Hash -cne $loweringHash) { throw 'Pinned compiler integrity mismatch.' }
    $dllDirectory = Join-Path $output $sourceHash
    [void][IO.Directory]::CreateDirectory($dllDirectory)
    $dll = Join-Path $dllDirectory 'Kokoro.OfflineRender.dll'
    if ([IO.File]::Exists($dll)) { throw 'Existing compiled artifact is immutable; choose a fresh output directory.' }
    $null = & $compiler -SourcePath $PSCommandPath -ClassName OfflineConvolutionWorker -OutputPath $dll -Deterministic
    $admission = & $compiler -Mode Inspect -AssemblyPath $dll
    if (-not $admission.ClrOnlyAdmitted) { throw 'Offline numeric kernels reference SMA.' }
    $assembly = [Reflection.Assembly]::LoadFrom($dll)
}
. Initialize-HeartConvolutionBindings $assembly
$upstreamMath = $assembly.GetType('OfflineUpstreamMath', $true)
$attentionWorker = $assembly.GetType('OfflineAttentionWorker', $false)
$denseWorker = $assembly.GetType('OfflineDenseWorker', $true)
$lstmWorker = $assembly.GetType('OfflineLstmWorker', $true)
$workers = [Collections.Generic.List[object]]::new()
$tasks = [Collections.Generic.List[Threading.Tasks.Task]]::new()
$testOutput = [float[]]::new(16)
for ($index = 0; $index -lt 2; $index++) {
    $worker = [Activator]::CreateInstance($workerType)
    $worker.Input = [float[]]@(1,2,3,4,5,6,7,8); $worker.Weights = [float[]]@(2,3); $worker.Bias = [float[]]@(1,2)
    $worker.Output = $testOutput; $worker.InputChannels = 1; $worker.OutputChannels = 2
    $worker.Indices = $frameIndices.Invoke(8,8,1,1,1,0,$false)
    $worker.VectorInput = $packInputs.Invoke($worker.Input, $worker.Indices, 1, 8, 8, 1)
    $worker.ActiveTaps = $activeIndices.Invoke($worker.Indices, 1)
    $worker.InputFrames = 8; $worker.OutputFrames = 8; $worker.Kernel = 1; $worker.Stride = 1; $worker.Dilation = 1; $worker.Groups = 1
    $worker.FirstChannel = $index; $worker.LastChannel = $index + 1
    $action = $workerType.GetMethod('Run').CreateDelegate([Action], $worker)
    $workers.Add($worker); $tasks.Add([Threading.Tasks.Task]::Run($action))
}
[Threading.Tasks.Task]::WaitAll($tasks.ToArray())
$expected = [float[]]@(3,5,7,9,11,13,15,17,5,8,11,14,17,20,23,26)
if (-not [Linq.Enumerable]::SequenceEqual[float]($testOutput, $expected)) { throw 'Threaded SIMD convolution admission failed.' }
if ($Mode -eq 'Admit') { $admission; return }

. Initialize-HeartRenderBindings $assembly
$align = $mathType.GetMethod('Align').CreateDelegate([Func[float[],int[],float[]]])
$nearest2 = $mathType.GetMethod('Nearest2').CreateDelegate([Func[float[],int,int,float[]]])
$torch = Import-Module (Join-Path $root 'src/runspace/Torch.Checkpoint.psm1') -PassThru
$reader = $torch.Invoke({ [pscustomobject]@{ Read = $read; Bytes = $bytes; ReadTensor = $readTensor; TensorRow = $tensorRow } })[0]
$modelPath = Join-Path $InputRepository 'build/inputs/kokoro/f3ff3571791e39611d31c381e3a41a3af07b4987/kokoro-v1_0.pth'
if ((Get-FileHash -LiteralPath $modelPath).Hash -cne '496DBA118D1A58F5F3DB2EFC88DBDC216E0483FC89FE6E47EE1F2C53F18AD1E4') { throw 'Checkpoint integrity mismatch.' }
$checkpoint = & $reader.Read $modelPath
$weightCache = [Collections.Generic.Dictionary[string,float[]]]::new([StringComparer]::Ordinal)
$convolutionCache = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
$denseCache = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
$adaInCache = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
$generatorBlockCache = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
$script:OfflineAlbertFormat = $null; $script:OfflineAlbertTrace = $null
$script:OfflineFormatWeights = [Collections.Generic.Dictionary[string,float[]]]::new([StringComparer]::Ordinal)
if ($null -ne $AlbertQuantization) {
    foreach ($key in $AlbertQuantization.Keys) { if ($key -notin 'Rotation','ActivationBits','WeightBits','WeightGroup','PowerOfTwo','SignSets','AlternateRounding') { throw "AlbertQuantization has no setting '$key'." } }
    # Indexers, not properties: a missing key reads as null (0, $false) under strict mode.
    $script:OfflineAlbertFormat = [pscustomobject]@{ Rotation = [int]$AlbertQuantization['Rotation']; ActivationBits = [int]$AlbertQuantization['ActivationBits']
        WeightBits = [int]$AlbertQuantization['WeightBits']; WeightGroup = [int]$AlbertQuantization['WeightGroup']; PowerOfTwo = [bool]$AlbertQuantization['PowerOfTwo']
        SignSets = [int]$AlbertQuantization['SignSets']; AlternateRounding = [bool]$AlbertQuantization['AlternateRounding'] }
}
# ALBERT's current repeat (0..11) for repeat-dependent formats; -1 outside the repeats.
$script:OfflineAlbertRepeat = -1
$lstmCache = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
$profile = [Collections.Generic.List[object]]::new()
$levelContext = $null
$script:OfflineObservationSink = $null
$script:OfflineTensorSink = $null
$script:OfflineDecoderObservationSink = $null
# Residual diagnostics Invoke-OfflineSpeech sets per call; null here so Library callers of Invoke-OfflineGenerator run
# under strict mode.
$script:OfflineResidualTrace = $null
$script:OfflineResidualHook = $null
$script:OfflineDroppedResiduals = $null
$script:OfflineTextPreparation = $null
$script:OfflineTextPreparations = [Collections.Generic.Dictionary[OfflineTokenSequence,OfflineTextPreparation]]::new()
$script:OfflineTextHits = 0L
$script:OfflineTextMisses = 0L
$referenceConfig = Get-Content -LiteralPath (Join-Path $InputRepository 'build/inputs/kokoro/f3ff3571791e39611d31c381e3a41a3af07b4987/config.json') -Raw | ConvertFrom-Json -AsHashtable
$referenceManifest = Get-Content -LiteralPath (Join-Path $InputRepository 'lib/manifest.json') -Raw | ConvertFrom-Json
$referenceVoicePins = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
foreach ($file in $referenceManifest.model.files) {
    $parts=$file.path.Split([char[]]@('\','/'),[StringSplitOptions]::RemoveEmptyEntries)
    if ($parts.Length -eq 2 -and $parts[0] -ceq 'voices') {
        $referenceVoicePins.Add([IO.Path]::GetFileNameWithoutExtension($parts[1]), $file.sha256)
    }
}
if ($null -ne $VoicePins) {
    foreach ($pinnedVoice in $VoicePins.Keys) {
        if ($referenceVoicePins.ContainsKey($pinnedVoice) -and $referenceVoicePins[$pinnedVoice] -ine $VoicePins[$pinnedVoice]) { throw "Conflicting voice pin: $pinnedVoice" }
        $null = [Convert]::FromHexString($VoicePins[$pinnedVoice])
        if ($VoicePins[$pinnedVoice].Length -ne 64) { throw "Invalid voice digest: $pinnedVoice" }
        $referenceVoicePins[$pinnedVoice] = $VoicePins[$pinnedVoice]
    }
}
$referenceVoiceArchives = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
$nodeReferences = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
$nodeResults = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
if ($Mode -eq 'Nodes') {
    $nodeManifest = Import-PowerShellDataFile (Join-Path $InputRepository 'build/node-capture-20261014/nodes.psd1')
    foreach ($node in $nodeManifest.Nodes) {
        if ($node.File -cnotmatch '^[A-Za-z0-9_.-]+\.bin$') { throw 'Invalid node path.' }
        $path = Join-Path $InputRepository ('build/node-capture-20261014/' + $node.File)
        if ((Get-FileHash -LiteralPath $path).Hash -cne $node.SHA256) { throw 'Node reference integrity mismatch.' }
        $count = 1L; foreach ($dimension in $node.Shape) { $count *= $dimension }
        $raw = [IO.File]::ReadAllBytes($path)
        if ($raw.Length -ne 4 * $count) { throw 'Node reference shape mismatch.' }
        $values = [float[]]::new($count); [Buffer]::BlockCopy($raw, 0, $values, 0, $raw.Length)
        $nodeReferences.Add($node.Name, [pscustomobject]@{ Descriptor = $node; Values = $values })
    }
}

function Read-OfflineWeight([string] $Name) {
    if ($weightCache.ContainsKey($Name)) { return , $weightCache[$Name] }
    $tensor = $checkpoint.Tensors[$Name]
    if ($null -eq $tensor -or $tensor.DType -cne 'float32') { throw "Missing/non-FP32 weight: $Name" }
    $stride = 1L
    for ($axis = $tensor.Shape.Length - 1; $axis -ge 0; $axis--) { if ($tensor.Stride[$axis] -ne $stride) { throw 'Noncontiguous model weight.' }; $stride *= $tensor.Shape[$axis] }
    $raw = & $reader.Bytes $checkpoint $Name; $values = [float[]]::new($tensor.Count)
    [Buffer]::BlockCopy($raw, 0, $values, 0, $raw.Length); $weightCache.Add($Name, $values)
    return , $values
}
# Rows of each token at an AdaIN site: the site's rows per decoder frame (1 or 2 in the decoder, 20 or 120 in the
# generator) times each token's duration. A site with one row more (the generator's 128-channel sites, after stock
# Generator.reflection_pad = ReflectionPad1d((1, 0))) gives that row to the first token, which it precedes.
function Join-OfflineChannels([float[]] $A, [float[]] $B, [float[]] $C, [float[]] $D) {
    $result = [float[]]::new($A.Length + $B.Length + $C.Length + $D.Length)
    [Array]::Copy($A, 0, $result, 0, $A.Length); [Array]::Copy($B, 0, $result, $A.Length, $B.Length)
    [Array]::Copy($C, 0, $result, $A.Length + $B.Length, $C.Length); [Array]::Copy($D, 0, $result, $A.Length + $B.Length + $C.Length, $D.Length)
    if($null -ne $script:OfflineDecoderObservationSink){$script:OfflineDecoderObservationSink.Invoke($MyInvocation.MyCommand,$result,0,[object[]]@($A,$B,$C,$D))}
    return , $result
}
function Invoke-OfflineDecoderBlock([float[]] $InputValues, [int] $Frames, [float[]] $AcousticStyle, [string] $Name, [switch] $Upsample, [string] $Module = 'decoder.module.', [int] $FrameRate = 40, [hashtable] $Reduction) {
    if ($null -ne $Reduction) {
        return ,(Invoke-ReducedDecoderBlock $InputValues $Frames $AcousticStyle $Name $Upsample.IsPresent $Reduction)
    }
    # Stock AdainResBlk1d (istftnet.py); the predictor's F0 and N blocks use the same form under predictor.module.
    $cin = [int]($InputValues.Length / $Frames)
    $next = Invoke-OfflineAdaIn $InputValues $cin $Frames $AcousticStyle ($Name + '.norm1') $Module -FrameRate $FrameRate
    $activationInput=$next;$next = $leaky.Invoke($next, [float]0.2); $nextFrames = $Frames
    if($null -ne $script:OfflineDecoderObservationSink){$script:OfflineDecoderObservationSink.Invoke($leaky.Method,$next,$Frames,[object[]]@(,$activationInput))}
    if ($Upsample) { $next = Invoke-OfflineConv $next $Frames ($Name + '.pool') -Stride 2 -Padding 1 -Groups $cin -Transpose -OutputPadding 1 -Module $Module; $nextFrames = 2 * $Frames }
    $next = Invoke-OfflineConv $next $nextFrames ($Name + '.conv1') -Padding 1 -Module $Module
    $cout = [int]($next.Length / $nextFrames)
    $nextRate = if ($Upsample) { 2 * $FrameRate } else { $FrameRate }
    $next = Invoke-OfflineAdaIn $next $cout $nextFrames $AcousticStyle ($Name + '.norm2') $Module -FrameRate $nextRate
    $activationInput=$next;$next = $leaky.Invoke($next, [float]0.2)
    if($null -ne $script:OfflineDecoderObservationSink){$script:OfflineDecoderObservationSink.Invoke($leaky.Method,$next,$nextFrames,[object[]]@(,$activationInput))}
    $next = Invoke-OfflineConv $next $nextFrames ($Name + '.conv2') -Padding 1 -Module $Module
    $shortcut = $InputValues
    if ($Upsample) {
        $shortcut = $nearest2.Invoke($InputValues, $cin, $Frames)
        if($null -ne $script:OfflineDecoderObservationSink){$script:OfflineDecoderObservationSink.Invoke($nearest2.Method,$shortcut,$nextFrames,[object[]]@(,$InputValues))}
    }
    if ($cin -ne $cout) { $shortcut = Invoke-OfflineConv $shortcut $nextFrames ($Name + '.conv1x1') -Module $Module }
    $blockOutput=$residual.Invoke($next, $shortcut, [float]0.70710677)
    if ($null -ne $script:OfflineTensorSink) { $script:OfflineTensorSink.Invoke("$Module$Name.residual_sum", 'channel,frame', $nextFrames, $blockOutput) }
    if($null -ne $script:OfflineDecoderObservationSink){$script:OfflineDecoderObservationSink.Invoke($residual.Method,$blockOutput,$nextFrames,[object[]]@($next,$shortcut))}
    return , $blockOutput
}
function Invoke-OfflineDecoder {
    param([float[]] $AsrValues, [float[]] $PitchCurve, [float[]] $EnergyCurve, [float[]] $AcousticStyle,
        [int[]] $TokenDurations, [ValidateSet('Live','Supplied')][string] $LevelMode = 'Live',
        [Collections.Generic.Dictionary[string,object]] $SuppliedLevels = $null,
        [Action[object,float[],int,object[]]] $ObservationSink=$null,
        [hashtable] $Reduction)
    $previousDecoderSink=$script:OfflineDecoderObservationSink
    $script:OfflineDecoderObservationSink=$ObservationSink
    try {
    $levelContext = New-OfflineLevelContext 'Decoder' $LevelMode $TokenDurations $SuppliedLevels
    $frames = [int]($AsrValues.Length / 512)
    if ($AsrValues.Length -ne 512 * $frames -or $PitchCurve.Length -ne 2 * $frames -or $EnergyCurve.Length -ne $PitchCurve.Length -or $AcousticStyle.Length -ne 128) { throw 'Decoder input shape mismatch.' }
    $pitch = Invoke-OfflineConv $PitchCurve $PitchCurve.Length 'F0_conv' -Stride 2 -Padding 1
    $energy = Invoke-OfflineConv $EnergyCurve $EnergyCurve.Length 'N_conv' -Stride 2 -Padding 1
    $x = Join-OfflineChannels $AsrValues $pitch $energy ([float[]]::new(0))
    $x = Invoke-OfflineDecoderBlock $x $frames $AcousticStyle 'encode' -Reduction $Reduction
    Test-OfflineNode 'dec.encode' $x
    $asrResidual = Invoke-OfflineConv $AsrValues $frames 'asr_res.0'
    for ($block = 0; $block -lt 4; $block++) {
        if ($null -ne $Reduction -and "decode.$block" -cin $Reduction['Skip']) { continue }
        $x = Join-OfflineChannels $x $asrResidual $pitch $energy
        $x = Invoke-OfflineDecoderBlock $x $frames $AcousticStyle "decode.$block" -Upsample:($block -eq 3) -Reduction $Reduction
        Test-OfflineNode ("dec.decode$block") $x
    }
    $result = New-OfflineDecoderResult $x $levelContext
    if ($null -ne $script:OfflineTensorSink) { $script:OfflineTensorSink.Invoke('decoder.generator_input', 'channel,frame', $PitchCurve.Length, $x) }
    return $result
    } finally { $script:OfflineDecoderObservationSink=$previousDecoderSink }
}
function Test-OfflineLevelReplay([OfflineDecoderResult] $LiveResult, [float[]] $AsrValues, [float[]] $PitchCurve, [float[]] $EnergyCurve, [float[]] $AcousticStyle, [int[]] $TokenLengths) {
    $supplied = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    foreach ($site in $LiveResult.Levels) { $supplied.Add($site.Name, $site) }
    $replay = Invoke-OfflineDecoder $AsrValues $PitchCurve $EnergyCurve $AcousticStyle -TokenDurations $TokenLengths -LevelMode Supplied -SuppliedLevels $supplied
    $a = [byte[]]::new(4 * $LiveResult.Features.Length); $b = [byte[]]::new(4 * $replay.Features.Length)
    [Buffer]::BlockCopy($LiveResult.Features, 0, $a, 0, $a.Length); [Buffer]::BlockCopy($replay.Features, 0, $b, 0, $b.Length)
    if (-not [Linq.Enumerable]::SequenceEqual[byte]($a, $b)) { throw 'STOP: exported Live levels did not reproduce Live decoder output bit for bit.' }
    if (@($profile | Where-Object Kind -ceq 'SuppliedAdaIN').Count -ne 10) { throw 'Supplied path did not visit all ten sites.' }
    return $true
}
function Read-OfflineReference([hashtable] $CaptureCase, [string] $Name) {
    $tensor = @($CaptureCase.Tensors | Where-Object Name -CEQ $Name)
    if ($tensor.Count -ne 1 -or $tensor[0].File -cnotmatch '^[A-Za-z0-9_.-]+\.bin$') { throw 'Missing/invalid reference tensor.' }
    $path = Join-Path $InputRepository ('build/score-capture-20261014/' + $tensor[0].File)
    if ((Get-FileHash -LiteralPath $path).Hash -cne $tensor[0].SHA256) { throw 'Reference tensor integrity mismatch.' }
    $raw = [IO.File]::ReadAllBytes($path)
    $values = [float[]]::new($raw.Length / 4)
    if ($tensor[0].DType -ceq 'int32') { $values = [int[]]::new($raw.Length / 4) }
    [Buffer]::BlockCopy($raw, 0, $values, 0, $raw.Length); return , $values
}
function Get-OfflineRms([float[]] $Samples) {
    $sum = 0.0; foreach ($v in $Samples) { $sum += [double]$v * $v }; [Math]::Sqrt($sum / [Math]::Max(1, $Samples.Length))
}
# Update the style-dependent fields of the Q22 generator records before packing K/M/S.
# A compiled OfflineMomentPolicy (its fields are described at the class). Probes are ticks (points) whose moments each
# Measured site keeps in its record.
function New-OfflineMomentPolicy {
    param([Parameter(Mandatory)][ValidateSet('Whole','Block','Groups','Running')][string] $Scope, [int] $BlockTicks = 0, [int[]] $GroupEnds = $null,
        [int] $PriorTicks = 0, [int] $WindowTicks = 0, [int] $LookaheadTicks = 0, [object] $TokenContributes = $null, [int[]] $Probes = $null,
        [string] $NudgeSite = '', [int] $NudgePoint = 0, [int] $NudgeChannel = 0, [string[]] $SuppliedSites = $null)
    $policy = [Activator]::CreateInstance($momentPolicyType); $policy.SuppliedSites = $SuppliedSites
    $policy.Scope = $Scope; $policy.BlockTicks = $BlockTicks; $policy.GroupEnds = $GroupEnds; $policy.PriorTicks = $PriorTicks
    $policy.WindowTicks = $WindowTicks; $policy.LookaheadTicks = $LookaheadTicks; if ($null -ne $TokenContributes) { $policy.TokenContributes = [bool[]]$TokenContributes }; $policy.Probes = $Probes
    $policy.NudgeSite = $NudgeSite; $policy.NudgePoint = $NudgePoint; $policy.NudgeChannel = $NudgeChannel
    return $policy
}
# With -TokenDurations (decoder frames, summing to half the pitch curve's ticks) each of the 48 AdaIN sites measures
# its per-token levels (Live, appended to -LevelRecords) or applies supplied ones (Supplied, by site name), as the
# decoder's Levels mode does; its normalization then uses those levels' mean and variance. Measured: each site
# normalizes every tick by moments its -MomentPolicy forms from the cumulative sums of its own actual input, with
# -SuppliedLevels as the prior when the policy has one; the policy's SuppliedSites take their supplied moments
# instead of measuring. Without -TokenDurations, unchanged.
# Exact FP64 projection: four independent output gates per SIMD vector.
# The accumulated terms remain in input-channel order; no FMA or horizontal reduction.
class OfflineLstmProjectionJob {
    [float[]] $Input
    [System.Runtime.Intrinsics.Vector256[double][]] $Weights
    [System.Runtime.Intrinsics.Vector128[float][]] $CompactWeights
    [System.Runtime.Intrinsics.Vector256[double][]] $Bias
    [double[]] $Output
    [int] $Rows
    [int] $Inputs
    [int] $Gates
    [int] $Direction
    [int] $FirstBlock
    [int] $LastBlock
}
function New-OfflineLstmProjectionMethod([bool]$Compact = $false) {
    $v=[System.Runtime.Intrinsics.Vector256[double]]
    $vt=[System.Runtime.Intrinsics.Vector256]
    $job=[OfflineLstmProjectionJob]
    $dm=[Reflection.Emit.DynamicMethod]::new('ExactLstmProjection',[void],[type[]]@($job),$job,$true)
    $il=$dm.GetILGenerator(); $op=[Reflection.Emit.OpCodes]
    $loc=[Collections.Generic.Dictionary[string,Reflection.Emit.LocalBuilder]]::new()
    foreach($p in $job.GetProperties()){
        $loc.Add($p.Name,$il.DeclareLocal($p.PropertyType));$il.Emit($op::Ldarg_0);$il.Emit($op::Callvirt,$p.GetMethod);$il.Emit($op::Stloc,$loc[$p.Name])
    }
    foreach($n in 'b','t','i','wb','xb','ob','globalBlock'){$loc.Add($n,$il.DeclareLocal([int]))}
    $loc.Add('sum',$il.DeclareLocal($v))
    $create=$vt.GetMethod('Create',[type[]]@([double]))
    $add=($vt.GetMethods()|Where-Object {$_.Name -eq 'Add' -and $_.IsGenericMethodDefinition -and $_.GetParameters().Length -eq 2})[0].MakeGenericMethod([double])
    $mul=($vt.GetMethods()|Where-Object {$_.Name -eq 'Multiply' -and $_.IsGenericMethodDefinition -and $_.GetParameters().Length -eq 2 -and $_.GetParameters()[0].ParameterType.IsGenericType -and $_.GetParameters()[1].ParameterType.IsGenericType})[0].MakeGenericMethod([double])
    $get=($vt.GetMethods()|Where-Object {$_.Name -eq 'GetElement' -and $_.IsGenericMethodDefinition})[0].MakeGenericMethod([double])
    $bl=$il.DefineLabel();$be=$il.DefineLabel();$tl=$il.DefineLabel();$te=$il.DefineLabel();$ilp=$il.DefineLabel();$ie=$il.DefineLabel()
    function LD([string]$n){$il.Emit($op::Ldloc,$loc[$n])}
    function ST([string]$n){$il.Emit($op::Stloc,$loc[$n])}
    function C([int]$n){$il.Emit($op::Ldc_I4,$n)}
    function Inc([string]$n){LD $n;C 1;$il.Emit($op::Add);ST $n}
    LD FirstBlock;ST b
    $il.MarkLabel($bl); LD b;LD LastBlock;$il.Emit($op::Bge,$be)
    LD Direction;LD Gates;C 4;$il.Emit($op::Div);$il.Emit($op::Mul);LD b;$il.Emit($op::Add);ST globalBlock
    LD globalBlock;LD Inputs;$il.Emit($op::Mul);ST wb
    C 0;ST t
    $il.MarkLabel($tl);LD t;LD Rows;$il.Emit($op::Bge,$te)
    LD Bias;LD globalBlock;$il.Emit($op::Ldelem,$v);ST sum
    LD t;LD Inputs;$il.Emit($op::Mul);ST xb
    C 0;ST i
    $il.MarkLabel($ilp);LD i;LD Inputs;$il.Emit($op::Bge,$ie)
    LD sum
    if($Compact){
        $w=[System.Runtime.Intrinsics.Vector128[float]]
        $widen=[System.Runtime.Intrinsics.X86.Avx].GetMethod('ConvertToVector256Double',[type[]]@($w))
        LD CompactWeights;LD wb;LD i;$il.Emit($op::Add);$il.Emit($op::Ldelem,$w);$il.Emit($op::Call,$widen)
    } else { LD Weights;LD wb;LD i;$il.Emit($op::Add);$il.Emit($op::Ldelem,$v) }
    LD Input;LD xb;LD i;$il.Emit($op::Add);$il.Emit($op::Ldelem_R4);$il.Emit($op::Conv_R8);$il.Emit($op::Call,$create)
    $il.Emit($op::Call,$mul);$il.Emit($op::Call,$add);ST sum
    Inc i;$il.Emit($op::Br,$ilp);$il.MarkLabel($ie)
    LD Direction;LD Rows;$il.Emit($op::Mul);LD t;$il.Emit($op::Add);LD Gates;$il.Emit($op::Mul);LD b;C 4;$il.Emit($op::Mul);$il.Emit($op::Add);ST ob
    for($lane=0;$lane -lt 4;$lane++){LD Output;LD ob;C $lane;$il.Emit($op::Add);LD sum;C $lane;$il.Emit($op::Call,$get);$il.Emit($op::Stelem_R8)}
    Inc t;$il.Emit($op::Br,$tl);$il.MarkLabel($te);Inc b;$il.Emit($op::Br,$bl);$il.MarkLabel($be);$il.Emit($op::Ret)
    return $dm
}
function Invoke-OfflineVectorLstmProjection([float[]]$Rows,[int]$RowCount,[int]$Inputs,[int]$Hidden,[string]$Prefix,[object[]]$Parts,[double[]]$Projection){
    $gates=4*$Hidden
    if($gates%4 -ne 0 -or $Rows.Length -ne $RowCount*$Inputs -or $Projection.Length -ne 2*$RowCount*$gates){throw 'Invalid vector projection shape.'}
    $compact=$VectorLstmRecurrence -and [System.Runtime.Intrinsics.X86.Avx]::IsSupported
    $cache=$script:OfflineLstmVectorCache; $method=$script:OfflineLstmProjectionMethod
    if($compact){
        $cache=$script:OfflineLstmCompactProjectionCache
        if($null -eq $script:OfflineLstmCompactPacker){$script:OfflineLstmCompactPacker=New-OfflineLstmCompactPacker}
        if($null -eq $script:OfflineLstmCompactProjectionMethod){$script:OfflineLstmCompactProjectionMethod=New-OfflineLstmProjectionMethod $true}
        $method=$script:OfflineLstmCompactProjectionMethod
    }
    if(!$cache.ContainsKey($Prefix)){
        $weights=$null
        if($compact){$weights=$script:OfflineLstmCompactPacker.Invoke($Parts[0],2*$gates,$Inputs)}else{$weights=$denseWorker::Pack($Parts[0],2*$gates,$Inputs)}
        $bias=[System.Runtime.Intrinsics.Vector256[double][]]::new(2*$gates/4)
        for($b=0;$b -lt $bias.Length;$b++){
            $i=4*$b
            $bias[$b]=[System.Runtime.Intrinsics.Vector256]::Create(([double]$Parts[2][$i]+[double]$Parts[3][$i]),([double]$Parts[2][$i+1]+[double]$Parts[3][$i+1]),([double]$Parts[2][$i+2]+[double]$Parts[3][$i+2]),([double]$Parts[2][$i+3]+[double]$Parts[3][$i+3]))
        }
        $cache.Add($Prefix,[Tuple[object,System.Runtime.Intrinsics.Vector256[double][]]]::new($weights,$bias))
    }
    $packed=$cache[$Prefix];$blocks=$gates/4;$count=[Math]::Min($Threads,2*$blocks)
    $tasks=[Collections.Generic.List[Threading.Tasks.Task]]::new()
    for($d=0;$d -lt 2;$d++){
        $pieces=[Math]::Max(1,[int][Math]::Floor(($count+$d)/2))
        for($p=0;$p -lt $pieces;$p++){
            $job=[OfflineLstmProjectionJob]::new();$job.Input=$Rows;if($compact){$job.CompactWeights=$packed.Item1}else{$job.Weights=$packed.Item1};$job.Bias=$packed.Item2;$job.Output=$Projection;$job.Rows=$RowCount;$job.Inputs=$Inputs;$job.Gates=$gates;$job.Direction=$d
            $job.FirstBlock=[int][Math]::Floor($p*$blocks/$pieces);$job.LastBlock=[int][Math]::Floor(($p+1)*$blocks/$pieces)
            $tasks.Add([Threading.Tasks.Task]::Run($method.CreateDelegate([Action],$job)))
        }
    }
    [Threading.Tasks.Task]::WaitAll($tasks.ToArray())
}
$script:OfflineLstmVectorCache=[Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
$script:OfflineLstmProjectionMethod=$null

# Compact four-gate panels preserve checkpoint FP32 weights; widen on load.
# AVX is required for this realization. Non-AVX and traced calls use the existing worker.
class OfflineLstmRecurrenceJob {
    [double[]] $Projection
    [System.Runtime.Intrinsics.Vector128[float][]] $Weights
    [float[]] $Output
    [int] $Rows
    [int] $Hidden
    [int] $Direction
}
function New-OfflineLstmCompactPacker {
    $v=[System.Runtime.Intrinsics.Vector128[float]]; $vt=[System.Runtime.Intrinsics.Vector128]; $op=[Reflection.Emit.OpCodes]
    $dm=[Reflection.Emit.DynamicMethod]::new('PackLstmFloat32',$v.MakeArrayType(),[type[]]@([float[]],[int],[int]),$true)
    $il=$dm.GetILGenerator();$r=$il.DeclareLocal($v.MakeArrayType());$b=$il.DeclareLocal([int]);$i=$il.DeclareLocal([int]);$at=$il.DeclareLocal([int]);$n=$il.DeclareLocal([int]);$blocks=$il.DeclareLocal([int])
    $create=$vt.GetMethod('Create',[type[]]@([float],[float],[float],[float]));$bl=$il.DefineLabel();$be=$il.DefineLabel();$loop=$il.DefineLabel();$end=$il.DefineLabel()
    $il.Emit($op::Ldarg_1);$il.Emit($op::Ldc_I4_4);$il.Emit($op::Div);$il.Emit($op::Stloc,$blocks)
    $il.Emit($op::Ldloc,$blocks);$il.Emit($op::Ldarg_2);$il.Emit($op::Mul);$il.Emit($op::Newarr,$v);$il.Emit($op::Stloc,$r)
    $il.Emit($op::Ldc_I4_0);$il.Emit($op::Stloc,$b);$il.MarkLabel($bl);$il.Emit($op::Ldloc,$b);$il.Emit($op::Ldloc,$blocks);$il.Emit($op::Bge,$be)
    $il.Emit($op::Ldloc,$b);$il.Emit($op::Ldarg_2);$il.Emit($op::Mul);$il.Emit($op::Stloc,$at)
    $il.Emit($op::Ldc_I4_0);$il.Emit($op::Stloc,$i);$il.MarkLabel($loop);$il.Emit($op::Ldloc,$i);$il.Emit($op::Ldarg_2);$il.Emit($op::Bge,$end)
    $il.Emit($op::Ldloc,$r);$il.Emit($op::Ldloc,$at);$il.Emit($op::Ldloc,$i);$il.Emit($op::Add)
    for($lane=0;$lane -lt 4;$lane++){
        $il.Emit($op::Ldarg_0);$il.Emit($op::Ldloc,$b);$il.Emit($op::Ldc_I4_4);$il.Emit($op::Mul);$il.Emit($op::Ldc_I4,[int]$lane);$il.Emit($op::Add);$il.Emit($op::Ldarg_2);$il.Emit($op::Mul);$il.Emit($op::Ldloc,$i);$il.Emit($op::Add);$il.Emit($op::Ldelem_R4)
    }
    $il.Emit($op::Call,$create);$il.Emit($op::Stelem,$v)
    $il.Emit($op::Ldloc,$i);$il.Emit($op::Ldc_I4_1);$il.Emit($op::Add);$il.Emit($op::Stloc,$i);$il.Emit($op::Br,$loop);$il.MarkLabel($end)
    $il.Emit($op::Ldloc,$b);$il.Emit($op::Ldc_I4_1);$il.Emit($op::Add);$il.Emit($op::Stloc,$b);$il.Emit($op::Br,$bl);$il.MarkLabel($be);$il.Emit($op::Ldloc,$r);$il.Emit($op::Ret)
    return $dm.CreateDelegate([Func[float[],int,int,System.Runtime.Intrinsics.Vector128[float][]]])
}
function New-OfflineLstmRecurrenceMethod {
    $v=[System.Runtime.Intrinsics.Vector256[double]];$vt=[System.Runtime.Intrinsics.Vector256];$w=[System.Runtime.Intrinsics.Vector128[float]];$op=[Reflection.Emit.OpCodes];$job=[OfflineLstmRecurrenceJob]
    $dm=[Reflection.Emit.DynamicMethod]::new('ExactLstmRecurrence',[void],[type[]]@($job),$job,$true)
    $il=$dm.GetILGenerator();$loc=[Collections.Generic.Dictionary[string,Reflection.Emit.LocalBuilder]]::new()
    foreach($p in $job.GetProperties()){$loc.Add($p.Name,$il.DeclareLocal($p.PropertyType));$il.Emit($op::Ldarg_0);$il.Emit($op::Callvirt,$p.GetMethod);$il.Emit($op::Stloc,$loc[$p.Name])}
    foreach($n in 'step','t','b','i','j','gates','at','wb','ob','base','blocks'){$loc.Add($n,$il.DeclareLocal([int]))}
    foreach($n in 'state','cell','pre'){$loc.Add($n,$il.DeclareLocal([double[]]))}
    foreach($n in 'ig','fg','cg','og','c','h'){$loc.Add($n,$il.DeclareLocal([double]))}
    $loc.Add('sum',$il.DeclareLocal($v))
    $create=$vt.GetMethod('Create',[type[]]@([double]));$create4=$vt.GetMethod('Create',[type[]]@([double],[double],[double],[double]));$widen=[System.Runtime.Intrinsics.X86.Avx].GetMethod('ConvertToVector256Double',[type[]]@($w))
    $add=($vt.GetMethods()|Where-Object {$_.Name -eq 'Add' -and $_.IsGenericMethodDefinition -and $_.GetParameters().Length -eq 2})[0].MakeGenericMethod([double])
    $mul=($vt.GetMethods()|Where-Object {$_.Name -eq 'Multiply' -and $_.IsGenericMethodDefinition -and $_.GetParameters().Length -eq 2 -and $_.GetParameters()[0].ParameterType.IsGenericType -and $_.GetParameters()[1].ParameterType.IsGenericType})[0].MakeGenericMethod([double])
    $get=($vt.GetMethods()|Where-Object {$_.Name -eq 'GetElement' -and $_.IsGenericMethodDefinition})[0].MakeGenericMethod([double]);$exp=[Math].GetMethod('Exp',[type[]]@([double]));$tanh=[Math].GetMethod('Tanh',[type[]]@([double]))
    function LD([string]$n){$il.Emit($op::Ldloc,$loc[$n])};function ST([string]$n){$il.Emit($op::Stloc,$loc[$n])};function C([int]$n){$il.Emit($op::Ldc_I4,$n)};function Inc([string]$n){LD $n;C 1;$il.Emit($op::Add);ST $n};function D1{$il.Emit($op::Ldc_R8,[double]1)}
    $sl=$il.DefineLabel();$se=$il.DefineLabel();$forward=$il.DefineLabel();$bl=$il.DefineLabel();$be=$il.DefineLabel();$loop=$il.DefineLabel();$end=$il.DefineLabel();$jl=$il.DefineLabel();$je=$il.DefineLabel()
    LD Hidden;C 4;$il.Emit($op::Mul);ST gates; LD Hidden;ST blocks
    foreach($n in 'state','cell'){LD Hidden;$il.Emit($op::Newarr,[double]);ST $n};LD gates;$il.Emit($op::Newarr,[double]);ST pre
    C 0;ST step;$il.MarkLabel($sl);LD step;LD Rows;$il.Emit($op::Bge,$se)
    LD step;ST t;LD Direction;$il.Emit($op::Brfalse,$forward);LD Rows;C 1;$il.Emit($op::Sub);LD step;$il.Emit($op::Sub);ST t;$il.MarkLabel($forward)
    LD Direction;LD Rows;$il.Emit($op::Mul);LD t;$il.Emit($op::Add);LD gates;$il.Emit($op::Mul);ST at
    C 0;ST b;$il.MarkLabel($bl);LD b;LD blocks;$il.Emit($op::Bge,$be)
    LD Direction;LD blocks;$il.Emit($op::Mul);LD b;$il.Emit($op::Add);LD Hidden;$il.Emit($op::Mul);ST wb
    LD b;C 4;$il.Emit($op::Mul);ST base
    for($lane=0;$lane -lt 4;$lane++){LD Projection;LD at;LD base;$il.Emit($op::Add);C $lane;$il.Emit($op::Add);$il.Emit($op::Ldelem_R8)}
    $il.Emit($op::Call,$create4);ST sum
    C 0;ST i;$il.MarkLabel($loop);LD i;LD Hidden;$il.Emit($op::Bge,$end)
    LD sum;LD Weights;LD wb;LD i;$il.Emit($op::Add);$il.Emit($op::Ldelem,$w);$il.Emit($op::Call,$widen);LD state;LD i;$il.Emit($op::Ldelem_R8);$il.Emit($op::Call,$create);$il.Emit($op::Call,$mul);$il.Emit($op::Call,$add);ST sum
    Inc i;$il.Emit($op::Br,$loop);$il.MarkLabel($end)
    for($lane=0;$lane -lt 4;$lane++){LD pre;LD base;C $lane;$il.Emit($op::Add);LD sum;C $lane;$il.Emit($op::Call,$get);$il.Emit($op::Stelem_R8)}
    Inc b;$il.Emit($op::Br,$bl);$il.MarkLabel($be)
    C 0;ST j;$il.MarkLabel($jl);LD j;LD Hidden;$il.Emit($op::Bge,$je)
    for($g=0;$g -lt 4;$g++){
        if($g -ne 2){D1;D1}
        LD pre;LD j;LD Hidden;C $g;$il.Emit($op::Mul);$il.Emit($op::Add);$il.Emit($op::Ldelem_R8)
        if($g -eq 2){$il.Emit($op::Call,$tanh)}else{$il.Emit($op::Neg);$il.Emit($op::Call,$exp);$il.Emit($op::Add);$il.Emit($op::Div)}
        ST (@('ig','fg','cg','og')[$g])
    }
    LD fg;LD cell;LD j;$il.Emit($op::Ldelem_R8);$il.Emit($op::Mul);LD ig;LD cg;$il.Emit($op::Mul);$il.Emit($op::Add);ST c
    LD cell;LD j;LD c;$il.Emit($op::Stelem_R8);LD og;LD c;$il.Emit($op::Call,$tanh);$il.Emit($op::Mul);ST h
    LD state;LD j;LD h;$il.Emit($op::Stelem_R8)
    LD Output;LD t;LD Hidden;C 2;$il.Emit($op::Mul);$il.Emit($op::Mul);LD Direction;LD Hidden;$il.Emit($op::Mul);$il.Emit($op::Add);LD j;$il.Emit($op::Add);LD h;$il.Emit($op::Conv_R4);$il.Emit($op::Stelem_R4)
    Inc j;$il.Emit($op::Br,$jl);$il.MarkLabel($je);Inc step;$il.Emit($op::Br,$sl);$il.MarkLabel($se);$il.Emit($op::Ret)
    return $dm
}
function Invoke-OfflineVectorLstmRecurrence([double[]]$Projection,[int]$Rows,[int]$Hidden,[string]$Prefix,[float[]]$Weights,[float[]]$Output){
    if($null -eq $script:OfflineLstmCompactPacker){$script:OfflineLstmCompactPacker=New-OfflineLstmCompactPacker}
    if($null -eq $script:OfflineLstmRecurrenceMethod){$script:OfflineLstmRecurrenceMethod=New-OfflineLstmRecurrenceMethod}
    if(!$script:OfflineLstmRecurrentCache.ContainsKey($Prefix)){$script:OfflineLstmRecurrentCache.Add($Prefix,$script:OfflineLstmCompactPacker.Invoke($Weights,8*$Hidden,$Hidden))}
    $running=[Collections.Generic.List[Threading.Tasks.Task]]::new()
    for($direction=0;$direction -lt 2;$direction++){
        $job=[OfflineLstmRecurrenceJob]::new();$job.Projection=$Projection;$job.Weights=$script:OfflineLstmRecurrentCache[$Prefix];$job.Rows=$Rows;$job.Hidden=$Hidden;$job.Direction=$direction;$job.Output=$Output
        $running.Add([Threading.Tasks.Task]::Run($script:OfflineLstmRecurrenceMethod.CreateDelegate([Action],$job)))
    }
    [Threading.Tasks.Task]::WaitAll($running.ToArray())
}
$script:OfflineLstmCompactProjectionCache=[Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
$script:OfflineLstmCompactProjectionMethod=$null
$script:OfflineLstmCompactPacker=$null
$script:OfflineLstmRecurrenceMethod=$null
$script:OfflineLstmRecurrentCache=[Collections.Generic.Dictionary[string,System.Runtime.Intrinsics.Vector128[float][]]]::new([StringComparer]::Ordinal)

function Invoke-OfflineLstm([float[]] $Rows, [int] $rowCount, [string] $Prefix, [int[]] $RepeatDurations = $null) {
    $stageWatch = [Diagnostics.Stopwatch]::StartNew()
    # Stock bidirectional nn.LSTM: forward weights followed by the _reverse weights.
    if (-not $lstmCache.ContainsKey($Prefix)) {
      $joinedParts = @(foreach ($name in 'weight_ih_l0', 'weight_hh_l0', 'bias_ih_l0', 'bias_hh_l0') {
        $forward = Read-OfflineWeight ($Prefix + '.' + $name); $reverse = Read-OfflineWeight ($Prefix + '.' + $name + '_reverse')
        $joined = [float[]]::new($forward.Length + $reverse.Length)
        [Array]::Copy($forward, 0, $joined, 0, $forward.Length); [Array]::Copy($reverse, 0, $joined, $forward.Length, $reverse.Length)
        , $joined
      })
      $lstmCache.Add($Prefix, $joinedParts)
    }
    $parts = $lstmCache[$Prefix]
    $hidden = [int]($parts[2].Length / 8); $inputs = [int]($parts[0].Length / (8 * $hidden))
    # The shared predictor's duration expansion repeats exact token rows.
    # Project those rows once, then expand the double-precision gate inputs.
    $projectionRows = $rowCount
    if ($null -ne $RepeatDurations -and $RepeatDurations.Length -gt 0) {
        if ($Dense -eq 'Scalar' -or $RepeatDurations.Length -ne $rowCount -or $Rows.Length -ne $rowCount * $inputs) { throw 'Invalid repeated LSTM projection geometry.' }
        $rowCount = 0
        foreach ($d in $RepeatDurations) { if ($d -lt 0) { throw 'Negative duration.' }; $rowCount += $d }
        if ($rowCount -lt 1) { throw 'Empty repeated LSTM projection.' }
    }
    $values = [float[]]::new($rowCount * 2 * $hidden)
    $recurrenceTrace=$null
    if ($null -ne $script:OfflineTensorSink) { $recurrenceTrace=[double[]]::new(12*$rowCount*$hidden) }
    if ($Dense -eq 'Scalar') {
        [void]$upstreamMath::Lstm($Rows, $rowCount, $inputs, $hidden, $parts[0], $parts[1], $parts[2], $parts[3], $values, 0, 2, $recurrenceTrace)
    } else {
        # Input projections for every step first, split by gate across all threads; then one
        # recurrence per direction. Bit-identical to the single-pass scalar Lstm.
        $gateCount = 4 * $hidden; $projection = [double[]]::new(2 * $projectionRows * $gateCount)
        $perDirection = [Math]::Max(1, [int][Math]::Floor($Threads / 2))
        foreach ($phase in 0, 1) {
            if ($phase -eq 0 -and $VectorLstmProjection -and [System.Runtime.Intrinsics.Vector256]::IsHardwareAccelerated -and [System.Runtime.CompilerServices.RuntimeFeature]::IsDynamicCodeSupported) {
                if ($null -eq $script:OfflineLstmProjectionMethod) { $script:OfflineLstmProjectionMethod = New-OfflineLstmProjectionMethod }
                Invoke-OfflineVectorLstmProjection $Rows $projectionRows $inputs $hidden $Prefix $parts $projection
            } elseif ($phase -eq 1 -and $VectorLstmRecurrence -and [System.Runtime.Intrinsics.X86.Avx]::IsSupported -and [System.Runtime.CompilerServices.RuntimeFeature]::IsDynamicCodeSupported -and $null -eq $recurrenceTrace) {
                Invoke-OfflineVectorLstmRecurrence $projection $rowCount $hidden $Prefix $parts[1] $values
            } else {
                $running = [Collections.Generic.List[Threading.Tasks.Task]]::new(); $keepWorkers = [Collections.Generic.List[object]]::new()
                for ($direction = 0; $direction -lt 2; $direction++) {
                    $pieces = 1; if ($phase -eq 0) { $pieces = $perDirection }
                    for ($piece = 0; $piece -lt $pieces; $piece++) {
                        $worker = [Activator]::CreateInstance($lstmWorker)
                        $worker.Values = $Rows; $worker.Rows = $(if ($phase -eq 0) { $projectionRows } else { $rowCount }); $worker.Inputs = $inputs; $worker.Hidden = $hidden
                        $worker.InputWeights = $parts[0]; $worker.HiddenWeights = $parts[1]; $worker.InputBias = $parts[2]; $worker.HiddenBias = $parts[3]
                        $worker.Output = $values; $worker.FirstDirection = $direction; $worker.LastDirection = $direction + 1
                        $worker.Projection = $projection; $worker.Phase = $phase; $worker.RecurrenceTrace=$recurrenceTrace
                        $worker.FirstGate = [int][Math]::Floor($piece * $gateCount / [double]$pieces)
                        $worker.LastGate = [int][Math]::Floor(($piece + 1) * $gateCount / [double]$pieces)
                        $keepWorkers.Add($worker); $running.Add([Threading.Tasks.Task]::Run($lstmWorker.GetMethod('Run').CreateDelegate([Action], $worker)))
                    }
                }
                [Threading.Tasks.Task]::WaitAll($running.ToArray())
            }
            if ($phase -eq 0 -and $null -ne $RepeatDurations -and $RepeatDurations.Length -gt 0) {
                $expanded = [double[]]::new(2 * $rowCount * $gateCount)
                for ($direction = 0; $direction -lt 2; $direction++) {
                    $dst = $direction * $rowCount * $gateCount
                    for ($token = 0; $token -lt $projectionRows; $token++) {
                        $src = ($direction * $projectionRows + $token) * $gateCount
                        for ($k = 0; $k -lt $RepeatDurations[$token]; $k++) {
                            [Array]::Copy($projection, $src, $expanded, $dst, $gateCount)
                            $dst += $gateCount
                        }
                    }
                }
                $projection = $expanded
            }
        }
    }
    if ($null -ne $script:OfflineTensorSink) {
        $axes=if ($Prefix -ceq 'predictor.module.shared') { 'direction,frame@40,gateOrState,channel' } else { 'direction,token,gateOrState,channel' }
        $script:OfflineTensorSink.Invoke("$Prefix.state_trace",$axes,$rowCount,$recurrenceTrace)
    }
    $profile.Add([pscustomobject]@{ Stage = $Prefix; Kind = 'Lstm'; Milliseconds = $stageWatch.Elapsed.TotalMilliseconds; Frames = $rowCount })
    if ($null -ne $script:OfflineTensorSink) {
        $label = $Prefix
        if ($Prefix.StartsWith('bert.module.encoder.albert_layer_groups.', [StringComparison]::Ordinal)) { $label = "albert.$script:OfflineAlbertRepeat.$Prefix" }
        $axis = if ($Prefix -ceq 'predictor.module.shared') { 'frame@40,channel' } elseif ($Prefix.EndsWith('.fc')) { 'styleRow,channel' } else { 'token,channel' }
        $script:OfflineTensorSink.Invoke($label, $axis, $rowCount, $values)
    }
    return , $values
}
# Exact ALBERT dense kernel: FP32 packed weights, sequential FP64 accumulation.
class OfflineAlbertDenseJob {
    [double[]] $Output64
    [int] $OutputRowOffset
    [float[]] $Input
    [double[]] $Input64
    [System.Runtime.Intrinsics.Vector256[float][]] $Packed
    [System.Runtime.Intrinsics.Vector256[float][]] $Bias
    [float[]] $Output
    [int] $Rows
    [int] $InputChannels
    [int] $OutputChannels
    [int] $FirstBlock
    [int] $LastBlock
}
function New-OfflineAlbertDensePacker {
    $v=[System.Runtime.Intrinsics.Vector256[float]];$vt=[System.Runtime.Intrinsics.Vector256];$op=[Reflection.Emit.OpCodes]
    $dm=[Reflection.Emit.DynamicMethod]::new('PackAlbertFloat32',$v.MakeArrayType(),[type[]]@([float[]],[int],[int]),$true)
    $il=$dm.GetILGenerator();$r=$il.DeclareLocal($v.MakeArrayType());$b=$il.DeclareLocal([int]);$i=$il.DeclareLocal([int]);$blocks=$il.DeclareLocal([int]);$at=$il.DeclareLocal([int])
    $create=$vt.GetMethod('Create',[type[]]@([float],[float],[float],[float],[float],[float],[float],[float]));$bl=$il.DefineLabel();$be=$il.DefineLabel();$loop=$il.DefineLabel();$end=$il.DefineLabel()
    $il.Emit($op::Ldarg_1);$il.Emit($op::Ldc_I4_8);$il.Emit($op::Div);$il.Emit($op::Stloc,$blocks)
    $il.Emit($op::Ldloc,$blocks);$il.Emit($op::Ldarg_2);$il.Emit($op::Mul);$il.Emit($op::Newarr,$v);$il.Emit($op::Stloc,$r)
    $il.Emit($op::Ldc_I4_0);$il.Emit($op::Stloc,$b);$il.MarkLabel($bl);$il.Emit($op::Ldloc,$b);$il.Emit($op::Ldloc,$blocks);$il.Emit($op::Bge,$be)
    $il.Emit($op::Ldloc,$b);$il.Emit($op::Ldarg_2);$il.Emit($op::Mul);$il.Emit($op::Stloc,$at)
    $il.Emit($op::Ldc_I4_0);$il.Emit($op::Stloc,$i);$il.MarkLabel($loop);$il.Emit($op::Ldloc,$i);$il.Emit($op::Ldarg_2);$il.Emit($op::Bge,$end)
    $il.Emit($op::Ldloc,$r);$il.Emit($op::Ldloc,$at);$il.Emit($op::Ldloc,$i);$il.Emit($op::Add)
    for($lane=0;$lane -lt 8;$lane++){
        $il.Emit($op::Ldarg_0);$il.Emit($op::Ldloc,$b);$il.Emit($op::Ldc_I4_8);$il.Emit($op::Mul);$il.Emit($op::Ldc_I4,[int]$lane);$il.Emit($op::Add);$il.Emit($op::Ldarg_2);$il.Emit($op::Mul);$il.Emit($op::Ldloc,$i);$il.Emit($op::Add);$il.Emit($op::Ldelem_R4)
    }
    $il.Emit($op::Call,$create);$il.Emit($op::Stelem,$v)
    $il.Emit($op::Ldloc,$i);$il.Emit($op::Ldc_I4_1);$il.Emit($op::Add);$il.Emit($op::Stloc,$i);$il.Emit($op::Br,$loop);$il.MarkLabel($end)
    $il.Emit($op::Ldloc,$b);$il.Emit($op::Ldc_I4_1);$il.Emit($op::Add);$il.Emit($op::Stloc,$b);$il.Emit($op::Br,$bl);$il.MarkLabel($be);$il.Emit($op::Ldloc,$r);$il.Emit($op::Ret)
    return $dm.CreateDelegate([Func[float[],int,int,System.Runtime.Intrinsics.Vector256[float][]]])
}
function New-OfflineAlbertDenseMethod {
    $v=[System.Runtime.Intrinsics.Vector512[double]];$vt=[System.Runtime.Intrinsics.Vector512];$w=[System.Runtime.Intrinsics.Vector256[float]];$op=[Reflection.Emit.OpCodes];$job=[OfflineAlbertDenseJob];$avx=[System.Runtime.Intrinsics.X86.Avx512F]
    $dm=[Reflection.Emit.DynamicMethod]::new('ExactAlbertDense8x8',[void],[type[]]@($job),$job,$true)
    $il=$dm.GetILGenerator();$loc=[Collections.Generic.Dictionary[string,Reflection.Emit.LocalBuilder]]::new()
    foreach($p in $job.GetProperties()){$loc.Add($p.Name,$il.DeclareLocal($p.PropertyType));$il.Emit($op::Ldarg_0);$il.Emit($op::Callvirt,$p.GetMethod);$il.Emit($op::Stloc,$loc[$p.Name])}
    foreach($n in 'b','r','i','wb','xb','ob'){$loc.Add($n,$il.DeclareLocal([int]))}
    foreach($n in @('weight','bias')+@(0..7|%{"s$_"})){$loc.Add($n,$il.DeclareLocal($v))}
    $create=$vt.GetMethod('Create',[type[]]@([double]));$widen=$avx.GetMethod('ConvertToVector512Double',[type[]]@($w));$narrow=$avx.GetMethod('ConvertToVector256Single',[type[]]@($v))
    $add=($vt.GetMethods()|Where-Object {$_.Name -eq 'Add' -and $_.IsGenericMethodDefinition -and $_.GetParameters().Length -eq 2})[0].MakeGenericMethod([double])
    $mul=($vt.GetMethods()|Where-Object {$_.Name -eq 'Multiply' -and $_.IsGenericMethodDefinition -and $_.GetParameters().Length -eq 2 -and $_.GetParameters()[0].ParameterType.IsGenericType -and $_.GetParameters()[1].ParameterType.IsGenericType})[0].MakeGenericMethod([double])
    $store=([System.Runtime.Intrinsics.Vector256].GetMethods()|Where-Object {$_.Name -eq 'StoreUnsafe' -and $_.GetParameters().Length -eq 2})[0].MakeGenericMethod([float])
    function LD([string]$n){$il.Emit($op::Ldloc,$loc[$n])};function ST([string]$n){$il.Emit($op::Stloc,$loc[$n])};function C([int]$n){$il.Emit($op::Ldc_I4,$n)};function Inc([string]$n,[int]$step=1){LD $n;C $step;$il.Emit($op::Add);ST $n}
    $bl=$il.DefineLabel();$be=$il.DefineLabel();$rl=$il.DefineLabel();$re=$il.DefineLabel();$loop=$il.DefineLabel();$end=$il.DefineLabel()
    LD FirstBlock;ST b;$il.MarkLabel($bl);LD b;LD LastBlock;$il.Emit($op::Bge,$be)
    LD b;LD InputChannels;$il.Emit($op::Mul);ST wb;LD b;C 8;$il.Emit($op::Mul);ST ob
    LD Bias;LD b;$il.Emit($op::Ldelem,$w);$il.Emit($op::Call,$widen);ST bias
    C 0;ST r;$il.MarkLabel($rl);LD r;LD Rows;$il.Emit($op::Bge,$re)
    LD r;LD InputChannels;$il.Emit($op::Mul);ST xb
    for($row=0;$row -lt 8;$row++){LD bias;ST "s$row"}
    C 0;ST i;$il.MarkLabel($loop);LD i;LD InputChannels;$il.Emit($op::Bge,$end)
    LD Packed;LD wb;LD i;$il.Emit($op::Add);$il.Emit($op::Ldelem,$w);$il.Emit($op::Call,$widen);ST weight
    for($row=0;$row -lt 8;$row++){
        LD "s$row";LD weight;LD Input;LD xb;LD i;$il.Emit($op::Add)
        if($row -gt 0){LD InputChannels;C $row;$il.Emit($op::Mul);$il.Emit($op::Add)}
        $il.Emit($op::Ldelem_R4);$il.Emit($op::Conv_R8);$il.Emit($op::Call,$create);$il.Emit($op::Call,$mul);$il.Emit($op::Call,$add);ST "s$row"
    }
    Inc i;$il.Emit($op::Br,$loop);$il.MarkLabel($end)
    for($row=0;$row -lt 8;$row++){
        $skip=$il.DefineLabel();LD r;C $row;$il.Emit($op::Add);LD Rows;$il.Emit($op::Bge,$skip)
        LD "s$row";$il.Emit($op::Call,$narrow);LD Output;LD r;C $row;$il.Emit($op::Add);LD OutputChannels;$il.Emit($op::Mul);LD ob;$il.Emit($op::Add);$il.Emit($op::Ldelema,[float]);$il.Emit($op::Call,$store);$il.MarkLabel($skip)
    }
    Inc r 8;$il.Emit($op::Br,$rl);$il.MarkLabel($re);Inc b;$il.Emit($op::Br,$bl);$il.MarkLabel($be);$il.Emit($op::Ret)
    return $dm
}
function New-OfflineAlbertTiledMethod {
    $v=[System.Runtime.Intrinsics.Vector512[double]];$vt=[System.Runtime.Intrinsics.Vector512];$w=[System.Runtime.Intrinsics.Vector256[float]];$op=[Reflection.Emit.OpCodes];$job=[OfflineAlbertDenseJob];$avx=[System.Runtime.Intrinsics.X86.Avx512F]
    $dm=[Reflection.Emit.DynamicMethod]::new('ExactAlbertDense16x8',[void],[type[]]@($job),$job,$true)
    $il=$dm.GetILGenerator();$loc=[Collections.Generic.Dictionary[string,Reflection.Emit.LocalBuilder]]::new()
    foreach($p in $job.GetProperties()){$loc.Add($p.Name,$il.DeclareLocal($p.PropertyType));$il.Emit($op::Ldarg_0);$il.Emit($op::Callvirt,$p.GetMethod);$il.Emit($op::Stloc,$loc[$p.Name])}
    foreach($n in 'b','r','i','wb','xb','ob'){$loc.Add($n,$il.DeclareLocal([int]))}
    foreach($n in @('weight','bias')+@(0..15|%{"s$_"})){$loc.Add($n,$il.DeclareLocal($v))}
    $loc.Add('xptr',$il.DeclareLocal([float].MakeByRefType()));$loc.Add('wptr',$il.DeclareLocal($w.MakeByRefType()))
    $unsafeAdd=([System.Runtime.CompilerServices.Unsafe].GetMethods()|Where-Object {$_.Name -eq 'Add' -and $_.IsGenericMethodDefinition -and $_.GetParameters()[0].ParameterType.IsByRef -and $_.GetParameters()[1].ParameterType -eq [int]})[0]
    $xadd=$unsafeAdd.MakeGenericMethod([float]);$wadd=$unsafeAdd.MakeGenericMethod($w)
    $fma=$avx.GetMethod('FusedMultiplyAdd',[type[]]@($v,$v,$v));$create=$vt.GetMethod('Create',[type[]]@([double]));$widen=$avx.GetMethod('ConvertToVector512Double',[type[]]@($w));$narrow=$avx.GetMethod('ConvertToVector256Single',[type[]]@($v))
    $add=($vt.GetMethods()|Where-Object {$_.Name -eq 'Add' -and $_.IsGenericMethodDefinition -and $_.GetParameters().Length -eq 2})[0].MakeGenericMethod([double])
    $mul=($vt.GetMethods()|Where-Object {$_.Name -eq 'Multiply' -and $_.IsGenericMethodDefinition -and $_.GetParameters().Length -eq 2 -and $_.GetParameters()[0].ParameterType.IsGenericType -and $_.GetParameters()[1].ParameterType.IsGenericType})[0].MakeGenericMethod([double])
    $store=([System.Runtime.Intrinsics.Vector256].GetMethods()|Where-Object {$_.Name -eq 'StoreUnsafe' -and $_.GetParameters().Length -eq 2})[0].MakeGenericMethod([float])
    function LD([string]$n){$il.Emit($op::Ldloc,$loc[$n])};function ST([string]$n){$il.Emit($op::Stloc,$loc[$n])};function C([int]$n){$il.Emit($op::Ldc_I4,$n)};function Inc([string]$n,[int]$step=1){LD $n;C $step;$il.Emit($op::Add);ST $n}
    $bl=$il.DefineLabel();$be=$il.DefineLabel();$rl=$il.DefineLabel();$re=$il.DefineLabel();$loop=$il.DefineLabel();$end=$il.DefineLabel()
    LD FirstBlock;ST b;$il.MarkLabel($bl);LD b;LD LastBlock;$il.Emit($op::Bge,$be)
    LD b;LD InputChannels;$il.Emit($op::Mul);ST wb;LD b;C 8;$il.Emit($op::Mul);ST ob
    LD Bias;LD b;$il.Emit($op::Ldelem,$w);$il.Emit($op::Call,$widen);ST bias
    C 0;ST r;$il.MarkLabel($rl);LD r;LD Rows;$il.Emit($op::Bge,$re)
    LD r;LD InputChannels;$il.Emit($op::Mul);ST xb
    for($row=0;$row -lt 16;$row++){LD bias;ST "s$row"}
    LD Input;LD xb;$il.Emit($op::Ldelema,[float]);ST xptr
    LD Packed;LD wb;$il.Emit($op::Ldelema,$w);ST wptr
    C 0;ST i;$il.MarkLabel($loop)
    LD wptr;$il.Emit($op::Ldobj,$w);$il.Emit($op::Call,$widen);ST weight
    for($row=0;$row -lt 16;$row++){
        LD weight;LD xptr
        if($row -gt 0){C $row;$il.Emit($op::Call,$xadd)}
        $il.Emit($op::Ldind_R4);$il.Emit($op::Conv_R8);$il.Emit($op::Call,$create);LD "s$row";$il.Emit($op::Call,$fma);ST "s$row"
    }
    Inc i;LD i;LD InputChannels;$il.Emit($op::Bge,$end);LD xptr;C 16;$il.Emit($op::Call,$xadd);ST xptr;LD wptr;C 1;$il.Emit($op::Call,$wadd);ST wptr;$il.Emit($op::Br,$loop);$il.MarkLabel($end)
    for($row=0;$row -lt 16;$row++){
        $skip=$il.DefineLabel();LD r;C $row;$il.Emit($op::Add);LD Rows;$il.Emit($op::Bge,$skip)
        LD "s$row";$il.Emit($op::Call,$narrow);LD Output;LD r;C $row;$il.Emit($op::Add);LD OutputChannels;$il.Emit($op::Mul);LD ob;$il.Emit($op::Add);$il.Emit($op::Ldelema,[float]);$il.Emit($op::Call,$store);$il.MarkLabel($skip)
    }
    Inc r 16;$il.Emit($op::Br,$rl);$il.MarkLabel($re);Inc b;$il.Emit($op::Br,$bl);$il.MarkLabel($be);$il.Emit($op::Ret)
    return $dm
}
function New-OfflineAlbertRegisterMethod([switch]$WideInput,[int]$TileRows=8,[int]$Groups=3,[switch]$GeluPackedOutput,[switch]$OutputOffset) {
    $inputType=if($WideInput){[double]}else{[float]};$inputField=if($WideInput){'Input64'}else{'Input'}
    $v=[System.Runtime.Intrinsics.Vector512[double]];$vt=[System.Runtime.Intrinsics.Vector512];$w=[System.Runtime.Intrinsics.Vector256[float]];$op=[Reflection.Emit.OpCodes];$job=[OfflineAlbertDenseJob];$avx=[System.Runtime.Intrinsics.X86.Avx512F]
    $dm=[Reflection.Emit.DynamicMethod]::new(("ExactAlbertDense${TileRows}x$(8*$Groups)"),[void],[type[]]@($job),$job,$true)
    $il=$dm.GetILGenerator();$loc=[Collections.Generic.Dictionary[string,Reflection.Emit.LocalBuilder]]::new()
    foreach($p in $job.GetProperties()){$loc.Add($p.Name,$il.DeclareLocal($p.PropertyType));$il.Emit($op::Ldarg_0);$il.Emit($op::Callvirt,$p.GetMethod);$il.Emit($op::Stloc,$loc[$p.Name])}
    foreach($n in 'b','r','i','wb','xb','ob'){$loc.Add($n,$il.DeclareLocal([int]))}
    foreach($n in @('inputValue')+@(0..($Groups-1)|%{"weight$_";"bias$_"})+@(0..($TileRows*$Groups-1)|%{"s$_"})){$loc.Add($n,$il.DeclareLocal($v))}
    if($GeluPackedOutput){
        foreach($n in 'lane','rowIndex','outBase'){$loc.Add($n,$il.DeclareLocal([int]))}
        $loc.Add('narrowed',$il.DeclareLocal($w));$loc.Add('scalar',$il.DeclareLocal([double]))
        $getElement=([System.Runtime.Intrinsics.Vector256].GetMethods()|Where-Object {$_.Name -eq 'GetElement' -and $_.IsGenericMethodDefinition})[0].MakeGenericMethod([float])
        $tanh=[Math].GetMethod('Tanh',[type[]]@([double]))
    }
    $loc.Add('xptr',$il.DeclareLocal($inputType.MakeByRefType()));for($g=0;$g -lt $Groups;$g++){$loc.Add("wptr$g",$il.DeclareLocal($w.MakeByRefType()))}
    $unsafeAdd=([System.Runtime.CompilerServices.Unsafe].GetMethods()|Where-Object {$_.Name -eq 'Add' -and $_.IsGenericMethodDefinition -and $_.GetParameters()[0].ParameterType.IsByRef -and $_.GetParameters()[1].ParameterType -eq [int]})[0]
    $xadd=$unsafeAdd.MakeGenericMethod($inputType);$wadd=$unsafeAdd.MakeGenericMethod($w)
    $fma=$avx.GetMethod('FusedMultiplyAdd',[type[]]@($v,$v,$v));$create=$vt.GetMethod('Create',[type[]]@([double]));$widen=$avx.GetMethod('ConvertToVector512Double',[type[]]@($w));$narrow=$avx.GetMethod('ConvertToVector256Single',[type[]]@($v))
    $add=($vt.GetMethods()|Where-Object {$_.Name -eq 'Add' -and $_.IsGenericMethodDefinition -and $_.GetParameters().Length -eq 2})[0].MakeGenericMethod([double])
    $mul=($vt.GetMethods()|Where-Object {$_.Name -eq 'Multiply' -and $_.IsGenericMethodDefinition -and $_.GetParameters().Length -eq 2 -and $_.GetParameters()[0].ParameterType.IsGenericType -and $_.GetParameters()[1].ParameterType.IsGenericType})[0].MakeGenericMethod([double])
    $store=([System.Runtime.Intrinsics.Vector256].GetMethods()|Where-Object {$_.Name -eq 'StoreUnsafe' -and $_.GetParameters().Length -eq 2})[0].MakeGenericMethod([float])
    function LD([string]$n){$il.Emit($op::Ldloc,$loc[$n])};function ST([string]$n){$il.Emit($op::Stloc,$loc[$n])};function C([int]$n){$il.Emit($op::Ldc_I4,$n)};function Inc([string]$n,[int]$step=1){LD $n;C $step;$il.Emit($op::Add);ST $n}
    $bl=$il.DefineLabel();$be=$il.DefineLabel();$rl=$il.DefineLabel();$re=$il.DefineLabel();$loop=$il.DefineLabel();$end=$il.DefineLabel()
    LD FirstBlock;ST b;$il.MarkLabel($bl);LD b;LD LastBlock;$il.Emit($op::Bge,$be)
    LD b;LD InputChannels;$il.Emit($op::Mul);ST wb;LD b;C 8;$il.Emit($op::Mul);ST ob
    for($g=0;$g -lt $Groups;$g++){LD Bias;LD b;if($g -ne 0){C $g;$il.Emit($op::Add)};$il.Emit($op::Ldelem,$w);$il.Emit($op::Call,$widen);ST "bias$g"}
    C 0;ST r;$il.MarkLabel($rl);LD r;LD Rows;$il.Emit($op::Bge,$re)
    LD r;LD InputChannels;$il.Emit($op::Mul);ST xb
    for($row=0;$row -lt $TileRows;$row++){for($g=0;$g -lt $Groups;$g++){LD "bias$g";ST "s$($TileRows*$g+$row)"}}
    LD $inputField;LD xb;$il.Emit($op::Ldelema,$inputType);ST xptr
    LD Packed;LD wb;$il.Emit($op::Ldelema,$w);ST wptr0
    for($g=1;$g -lt $Groups;$g++){LD "wptr$($g-1)";LD InputChannels;$il.Emit($op::Call,$wadd);ST "wptr$g"}
    C 0;ST i;$il.MarkLabel($loop)
    for($g=0;$g -lt $Groups;$g++){LD "wptr$g";$il.Emit($op::Ldobj,$w);$il.Emit($op::Call,$widen);ST "weight$g"}
    for($row=0;$row -lt $TileRows;$row++){
        LD xptr;if($row -gt 0){C $row;$il.Emit($op::Call,$xadd)}
        if($WideInput){$il.Emit($op::Ldind_R8)}else{$il.Emit($op::Ldind_R4);$il.Emit($op::Conv_R8)};$il.Emit($op::Call,$create);ST inputValue
        for($g=0;$g -lt $Groups;$g++){LD "weight$g";LD inputValue;LD "s$($TileRows*$g+$row)";$il.Emit($op::Call,$fma);ST "s$($TileRows*$g+$row)"}
    }
    Inc i;LD i;LD InputChannels;$il.Emit($op::Bge,$end);LD xptr;C $TileRows;$il.Emit($op::Call,$xadd);ST xptr
    for($g=0;$g -lt $Groups;$g++){LD "wptr$g";C 1;$il.Emit($op::Call,$wadd);ST "wptr$g"}
    $il.Emit($op::Br,$loop);$il.MarkLabel($end)
    for($row=0;$row -lt $TileRows;$row++){
        $skip=$il.DefineLabel();LD r;C $row;$il.Emit($op::Add);LD Rows;$il.Emit($op::Bge,$skip)
        for($group=0;$group -lt $Groups;$group++){
            if($GeluPackedOutput){
                # Round expansion to FP32, apply original GELU, round to FP32 again,
                # then write directly into the contraction's 8-row K-major FP64 tile.
                LD "s$($TileRows*$group+$row)";$il.Emit($op::Call,$narrow);ST narrowed
                LD r;C $row;$il.Emit($op::Add);ST rowIndex
                LD rowIndex;C -8;$il.Emit($op::And);LD OutputChannels;$il.Emit($op::Mul);LD rowIndex;C 7;$il.Emit($op::And);$il.Emit($op::Add)
                LD ob;C (8*$group);$il.Emit($op::Add);C 8;$il.Emit($op::Mul);$il.Emit($op::Add);ST outBase
                C 0;ST lane;$ll=$il.DefineLabel();$le=$il.DefineLabel();$il.MarkLabel($ll);LD lane;C 8;$il.Emit($op::Bge,$le)
                LD narrowed;LD lane;$il.Emit($op::Call,$getElement);$il.Emit($op::Conv_R8);ST scalar
                LD Output64;LD outBase;LD lane;C 8;$il.Emit($op::Mul);$il.Emit($op::Add)
                $il.Emit($op::Ldc_R8,[double]0.5);LD scalar;$il.Emit($op::Mul)
                $il.Emit($op::Ldc_R8,[double]1);$il.Emit($op::Ldc_R8,[Math]::Sqrt([double]2/[Math]::PI));LD scalar;$il.Emit($op::Ldc_R8,[double]0.044715)
                for($k=0;$k -lt 3;$k++){LD scalar;$il.Emit($op::Mul)}
                $il.Emit($op::Add);$il.Emit($op::Mul);$il.Emit($op::Call,$tanh);$il.Emit($op::Add);$il.Emit($op::Mul);$il.Emit($op::Conv_R4);$il.Emit($op::Conv_R8);$il.Emit($op::Stelem_R8)
                Inc lane;$il.Emit($op::Br,$ll);$il.MarkLabel($le)
            }else{
                LD "s$($TileRows*$group+$row)";$il.Emit($op::Call,$narrow);LD Output;LD r;C $row;$il.Emit($op::Add);if($OutputOffset){LD OutputRowOffset;$il.Emit($op::Add)};LD OutputChannels;$il.Emit($op::Mul);LD ob;$il.Emit($op::Add);C (8*$group);$il.Emit($op::Add);$il.Emit($op::Ldelema,[float]);$il.Emit($op::Call,$store)
            }
        };$il.MarkLabel($skip)
    }
    Inc r $TileRows;$il.Emit($op::Br,$rl);$il.MarkLabel($re);Inc b $Groups;$il.Emit($op::Br,$bl);$il.MarkLabel($be);$il.Emit($op::Ret)
    return $dm
}
# Input tiles are K-major: 16 successive token values for each input channel.
function New-OfflineAlbertInputTilePacker([int]$TileRows=16,[switch]$WideInput) {
    $outputType=if($WideInput){[double]}else{[float]}
    $op=[Reflection.Emit.OpCodes]
    $dm=[Reflection.Emit.DynamicMethod]::new("PackAlbertInput$TileRows",$outputType.MakeArrayType(),[type[]]@([float[]],[int],[int]),$true)
    $il=$dm.GetILGenerator();$r=$il.DeclareLocal([int]);$k=$il.DeclareLocal([int]);$out=$il.DeclareLocal($outputType.MakeArrayType());$src=$il.DeclareLocal([int]);$dst=$il.DeclareLocal([int]);$rl=$il.DefineLabel();$re=$il.DefineLabel();$kl=$il.DefineLabel();$ke=$il.DefineLabel()
    $il.Emit($op::Ldarg_1);$il.Emit($op::Ldc_I4,($TileRows-1));$il.Emit($op::Add);if(($TileRows -band ($TileRows-1)) -eq 0){$il.Emit($op::Ldc_I4,(-$TileRows));$il.Emit($op::And);}else{$il.Emit($op::Ldc_I4,$TileRows);$il.Emit($op::Div);$il.Emit($op::Ldc_I4,$TileRows);$il.Emit($op::Mul);};$il.Emit($op::Ldarg_2);$il.Emit($op::Mul);$il.Emit($op::Newarr,$outputType);$il.Emit($op::Stloc,$out)
    $il.Emit($op::Ldc_I4_0);$il.Emit($op::Stloc,$r);$il.MarkLabel($rl);$il.Emit($op::Ldloc,$r);$il.Emit($op::Ldarg_1);$il.Emit($op::Bge,$re)
    $il.Emit($op::Ldloc,$r);$il.Emit($op::Ldarg_2);$il.Emit($op::Mul);$il.Emit($op::Stloc,$src)
    $il.Emit($op::Ldloc,$r);if(($TileRows -band ($TileRows-1)) -eq 0){$il.Emit($op::Ldc_I4,(-$TileRows));$il.Emit($op::And);}else{$il.Emit($op::Ldc_I4,$TileRows);$il.Emit($op::Div);$il.Emit($op::Ldc_I4,$TileRows);$il.Emit($op::Mul);};$il.Emit($op::Ldarg_2);$il.Emit($op::Mul);$il.Emit($op::Ldloc,$r);if(($TileRows -band ($TileRows-1)) -eq 0){$il.Emit($op::Ldc_I4,($TileRows-1));$il.Emit($op::And);}else{$il.Emit($op::Ldc_I4,$TileRows);$il.Emit($op::Rem);};$il.Emit($op::Add);$il.Emit($op::Stloc,$dst)
    $il.Emit($op::Ldc_I4_0);$il.Emit($op::Stloc,$k);$il.MarkLabel($kl);$il.Emit($op::Ldloc,$k);$il.Emit($op::Ldarg_2);$il.Emit($op::Bge,$ke)
    $il.Emit($op::Ldloc,$out);$il.Emit($op::Ldloc,$dst);$il.Emit($op::Ldloc,$k);$il.Emit($op::Ldc_I4,$TileRows);$il.Emit($op::Mul);$il.Emit($op::Add);$il.Emit($op::Ldarg_0);$il.Emit($op::Ldloc,$src);$il.Emit($op::Ldloc,$k);$il.Emit($op::Add);$il.Emit($op::Ldelem_R4);if($WideInput){$il.Emit($op::Conv_R8);$il.Emit($op::Stelem_R8)}else{$il.Emit($op::Stelem_R4)}
    $il.Emit($op::Ldloc,$k);$il.Emit($op::Ldc_I4_1);$il.Emit($op::Add);$il.Emit($op::Stloc,$k);$il.Emit($op::Br,$kl);$il.MarkLabel($ke)
    $il.Emit($op::Ldloc,$r);$il.Emit($op::Ldc_I4_1);$il.Emit($op::Add);$il.Emit($op::Stloc,$r);$il.Emit($op::Br,$rl);$il.MarkLabel($re);$il.Emit($op::Ldloc,$out);$il.Emit($op::Ret)
    if($WideInput){return $dm.CreateDelegate([Func[float[],int,int,double[]]])};return $dm.CreateDelegate([Func[float[],int,int,float[]]])
}
$script:OfflineAlbertExpansionMethod=$null;$script:OfflineAlbertExpansionPacker=$null
$script:OfflineAlbertRegisterMethod=$null;$script:OfflineAlbertRegisterPacker=$null
$script:OfflineAlbertWideInputMethod=$null;$script:OfflineAlbertWideInputPacker=$null
$script:OfflineAlbertTiledMethod=$null;$script:OfflineAlbertInputTilePacker=$null
$script:OfflineAlbertDenseCache=[Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
$script:OfflineAlbertDensePacker=$null;$script:OfflineAlbertDenseMethod=$null
function Invoke-OfflineAlbertDense([float[]]$Rows,[int]$RowCount,[int]$Inputs,[float[]]$Weight,[float[]]$Bias,[string]$Prefix,[double[]]$PackedInput64=$null){
    if($null -eq $script:OfflineAlbertDenseMethod){$script:OfflineAlbertDensePacker=New-OfflineAlbertDensePacker;$script:OfflineAlbertDenseMethod=New-OfflineAlbertDenseMethod}
    if(!$script:OfflineAlbertDenseCache.ContainsKey($Prefix)){
        $script:OfflineAlbertDenseCache.Add($Prefix,[Tuple[System.Runtime.Intrinsics.Vector256[float][],System.Runtime.Intrinsics.Vector256[float][]]]::new($script:OfflineAlbertDensePacker.Invoke($Weight,$Bias.Length,$Inputs),$script:OfflineAlbertDensePacker.Invoke($Bias,$Bias.Length,1)))
    }
    $packed=$script:OfflineAlbertDenseCache[$Prefix]
    $blockGroup=1;$padded64=$null
    if($AlbertExpansionDense -and $AlbertRegisterDense -and $AlbertWideInput -and $Inputs -eq 768 -and $Bias.Length -eq 2048){
        if($RowCount -lt 1 -or $Rows.Length -ne [long]$RowCount*$Inputs -or $packed.Item1.Length -ne [long]($Bias.Length/8)*$Inputs -or $packed.Item2.Length -ne $Bias.Length/8){throw 'ALBERT expansion shape mismatch'}
        if($null -eq $script:OfflineAlbertExpansionMethod){$script:OfflineAlbertExpansionMethod=New-OfflineAlbertRegisterMethod -WideInput -TileRows 12 -Groups 2;$script:OfflineAlbertExpansionPacker=New-OfflineAlbertInputTilePacker 12 -WideInput}
        $padded64=$script:OfflineAlbertExpansionPacker.Invoke($Rows,$RowCount,$Inputs);$padded=$null;$method=$script:OfflineAlbertExpansionMethod;$blockGroup=2
    }elseif($AlbertRegisterDense -and $Bias.Length%24 -eq 0){
        if($RowCount -lt 1 -or $Inputs -lt 1 -or $Rows.Length -ne [long]$RowCount*$Inputs -or $packed.Item1.Length -ne [long]($Bias.Length/8)*$Inputs -or $packed.Item2.Length -ne $Bias.Length/8){throw 'ALBERT register shape mismatch'}
        if($null -eq $script:OfflineAlbertRegisterMethod){$script:OfflineAlbertRegisterMethod=New-OfflineAlbertRegisterMethod;$script:OfflineAlbertRegisterPacker=New-OfflineAlbertInputTilePacker 8}
        if($AlbertWideInput){
            if($null -eq $script:OfflineAlbertWideInputMethod){$script:OfflineAlbertWideInputMethod=New-OfflineAlbertRegisterMethod -WideInput;$script:OfflineAlbertWideInputPacker=New-OfflineAlbertInputTilePacker 8 -WideInput}
            if($null -ne $PackedInput64){
                if($PackedInput64.Length -ne 8*[int][Math]::Ceiling($RowCount/8.0)*$Inputs){throw 'ALBERT shared input shape mismatch'}
                $padded64=$PackedInput64
            }else{$padded64=$script:OfflineAlbertWideInputPacker.Invoke($Rows,$RowCount,$Inputs)}
            $padded=$null;$method=$script:OfflineAlbertWideInputMethod
        }else{$padded=$script:OfflineAlbertRegisterPacker.Invoke($Rows,$RowCount,$Inputs);$method=$script:OfflineAlbertRegisterMethod};$blockGroup=3
    }elseif($AlbertTiledDense){
        if($RowCount -lt 1 -or $Inputs -lt 1 -or $Rows.Length -ne [long]$RowCount*$Inputs -or $Bias.Length -lt 8 -or $Bias.Length%8 -ne 0 -or $packed.Item1.Length -ne [long]($Bias.Length/8)*$Inputs -or $packed.Item2.Length -ne $Bias.Length/8){throw 'ALBERT tile shape mismatch'}
        if($null -eq $script:OfflineAlbertTiledMethod){$script:OfflineAlbertTiledMethod=New-OfflineAlbertTiledMethod;$script:OfflineAlbertInputTilePacker=New-OfflineAlbertInputTilePacker}
        $padded=$script:OfflineAlbertInputTilePacker.Invoke($Rows,$RowCount,$Inputs);$method=$script:OfflineAlbertTiledMethod
    }else{$padded=[float[]]::new([int]([Math]::Ceiling($RowCount/8.0)*8)*$Inputs);[Array]::Copy($Rows,$padded,$Rows.Length);$method=$script:OfflineAlbertDenseMethod}
    $values=[float[]]::new($RowCount*$Bias.Length);$blocks=[int]($Bias.Length/(8*$blockGroup));$workers=[Math]::Min($Threads,$blocks);$tasks=[Threading.Tasks.Task[]]::new($workers)
    for($i=0;$i -lt $workers;$i++){
        $job=[OfflineAlbertDenseJob]::new();$job.Input=$padded;$job.Input64=$padded64;$job.Packed=$packed.Item1;$job.Bias=$packed.Item2;$job.Output=$values;$job.Rows=$RowCount;$job.InputChannels=$Inputs;$job.OutputChannels=$Bias.Length
        $job.FirstBlock=$blockGroup*[int][Math]::Floor($i*$blocks/[double]$workers);$job.LastBlock=$blockGroup*[int][Math]::Floor(($i+1)*$blocks/[double]$workers)
        $tasks[$i]=[Threading.Tasks.Task]::Run($method.CreateDelegate([Action],$job))
    }
    [Threading.Tasks.Task]::WaitAll($tasks);return ,$values
}

function Invoke-OfflineLinear([float[]] $Rows, [int] $rowCount, [string] $Prefix,[double[]]$PackedInput64=$null) {
    $stageWatch = [Diagnostics.Stopwatch]::StartNew()
    $weight = Read-OfflineWeight ($Prefix + '.weight'); $bias = Read-OfflineWeight ($Prefix + '.bias')
    $inputs = [int]($weight.Length / $bias.Length); $cacheKey = $Prefix
    # -AlbertQuantization: ALBERT's and bert_encoder's linears in a DSP integer format (rotation, activation bits per token,
    # weight bits per output row and column group), simulated in float; the rotated quantized weights are cached per prefix.
    if ($null -ne $script:OfflineAlbertFormat -and ($Prefix.StartsWith('bert.module.') -or $Prefix.StartsWith('bert_encoder.'))) {
        $format = $script:OfflineAlbertFormat; $block = [Math]::Min([int]$format.Rotation, $inputs)
        # Within ALBERT's repeats: SignSets cycles that many random +-1 diagonals ahead of the rotation (W D H against H D x,
        # set 0 none), and AlternateRounding uses the complement rounding on odd repeats.
        $repeat = $script:OfflineAlbertRepeat; $set = 0; $complement = $false
        if ($repeat -ge 0 -and [int]$format.SignSets -gt 0) { $set = $repeat % [int]$format.SignSets }
        if ($repeat -ge 0 -and [bool]$format.AlternateRounding) { $complement = ($repeat % 2) -eq 1 }
        $cacheKey = '{0}|{1}|{2}|{3}|{4}|{5}|{6}' -f $Prefix, $block, $format.WeightBits, $format.WeightGroup, $format.PowerOfTwo, $set, $complement
        $signs = $null
        if ($set -gt 0) {
            $signKey = "signs|$inputs|$set"
            if (-not $script:OfflineFormatWeights.ContainsKey($signKey)) {
                $random = [Random]::new(7919 * $set + $inputs); $draw = [float[]]::new($inputs)
                for ($c = 0; $c -lt $inputs; $c++) { $draw[$c] = if ($random.Next(2) -eq 0) { [float]-1 } else { [float]1 } }
                $script:OfflineFormatWeights[$signKey] = $draw
            }
            $signs = $script:OfflineFormatWeights[$signKey]
            $Rows = $upstreamMath::ScaleColumns($Rows, $rowCount, $inputs, $signs)
        }
        if ($block -ge 2) { $Rows = $upstreamMath::Hadamard($Rows, $rowCount, $inputs, $block) }
        if ([int]$format.ActivationBits -gt 0) { $Rows = $upstreamMath::QuantizeRows($Rows, $rowCount, $inputs, $inputs, [int]$format.ActivationBits, [bool]$format.PowerOfTwo) }
        if (-not $script:OfflineFormatWeights.ContainsKey($cacheKey)) {
            $signed = if ($null -ne $signs) { $upstreamMath::ScaleColumns($weight, $bias.Length, $inputs, $signs) } else { $weight }
            $rotated = if ($block -ge 2) { $upstreamMath::Hadamard($signed, $bias.Length, $inputs, $block) } else { $signed }
            $group = if ([int]$format.WeightGroup -gt 0) { [Math]::Min([int]$format.WeightGroup, $inputs) } else { $inputs }
            $script:OfflineFormatWeights[$cacheKey] = if ([int]$format.WeightBits -le 0) { $rotated }
                elseif ($complement) { $upstreamMath::QuantizeRowsComplement($rotated, $bias.Length, $inputs, $group, [int]$format.WeightBits) }
                else { $upstreamMath::QuantizeRows($rotated, $bias.Length, $inputs, $group, [int]$format.WeightBits, $false) }
        }
        $weight = $script:OfflineFormatWeights[$cacheKey]
    }
    if ($AlbertWideDense -and $Dense -eq 'Vector' -and $null -eq $script:OfflineAlbertFormat -and $Prefix.StartsWith('bert.module.',[StringComparison]::Ordinal) -and $bias.Length % 8 -eq 0 -and [System.Runtime.Intrinsics.X86.Avx512F]::IsSupported) {
        $values = Invoke-OfflineAlbertDense $Rows $rowCount $inputs $weight $bias $Prefix $PackedInput64
    } elseif ($Dense -eq 'Scalar') {
        $values = $upstreamMath::Linear($Rows, $rowCount, $inputs, $weight, $bias, $bias.Length)
    } else {
        if ($Rows.Length -ne $rowCount * $inputs -or $rowCount -lt 1) { throw 'Dense input shape mismatch.' }
        if (-not $denseCache.ContainsKey($cacheKey)) {
            $denseCache.Add($cacheKey, [pscustomobject]@{ Weights = $denseWorker::Pack($weight, $bias.Length, $inputs); Bias = $denseWorker::Pack($bias, $bias.Length, 1) })
        }
        $packed = $denseCache[$cacheKey]
        $roundedRows = [int][Math]::Ceiling($rowCount / 4.0) * 4
        $paddedRows = [float[]]::new($roundedRows * $inputs)
        [Array]::Copy($Rows, $paddedRows, $Rows.Length)
        $values = [float[]]::new($rowCount * $bias.Length)
        $blocks = [int][Math]::Ceiling($bias.Length / 4.0); $workerCount = [Math]::Min($Threads, $blocks)
        $running = [Collections.Generic.List[Threading.Tasks.Task]]::new(); $keepWorkers = [Collections.Generic.List[object]]::new()
        $denseRun = $denseWorker.GetMethod('Run')
        for ($workerIndex = 0; $workerIndex -lt $workerCount; $workerIndex++) {
            $worker = [Activator]::CreateInstance($denseWorker)
            $worker.Input = $paddedRows; $worker.Packed = $packed.Weights; $worker.Bias = $packed.Bias; $worker.Output = $values
            $worker.Rows = $rowCount; $worker.InputChannels = $inputs; $worker.OutputChannels = $bias.Length
            $worker.FirstBlock = [int][Math]::Floor($workerIndex * $blocks / [double]$workerCount)
            $worker.LastBlock = [int][Math]::Floor(($workerIndex + 1) * $blocks / [double]$workerCount)
            $keepWorkers.Add($worker); $running.Add([Threading.Tasks.Task]::Run($denseRun.CreateDelegate([Action], $worker)))
        }
        [Threading.Tasks.Task]::WaitAll($running.ToArray())
    }
    $profile.Add([pscustomobject]@{ Stage = $Prefix; Kind = 'Linear'; Milliseconds = $stageWatch.Elapsed.TotalMilliseconds; Frames = $rowCount })
    if ($null -ne $script:OfflineTensorSink) {
        $label = $Prefix
        if ($Prefix.StartsWith('bert.module.encoder.albert_layer_groups.', [StringComparison]::Ordinal)) { $label = "albert.$script:OfflineAlbertRepeat.$Prefix" }
        $axis = if ($Prefix -ceq 'predictor.module.shared') { 'frame@40,channel' } elseif ($Prefix.EndsWith('.fc')) { 'styleRow,channel' } else { 'token,channel' }
        $script:OfflineTensorSink.Invoke($label, $axis, $rowCount, $values)
    }
    return , $values
}
# Each SIMD lane is a different key token (QK) or output channel (AV).
# Neither reduction changes its original sequence of FP64 operations.
class OfflineAlbertAttentionJob {
    [float[]] $Query
    [float[]] $Key
    [float[]] $Value
    [float[]] $Context
    [double[]] $Attention
    [int] $Rows
    [int] $FirstHead
    [int] $LastHead
}
function New-OfflineAlbertAttentionMethod([switch]$Blocked) {
    $v=[System.Runtime.Intrinsics.Vector512[double]];$vt=[System.Runtime.Intrinsics.Vector512];$w=[System.Runtime.Intrinsics.Vector256[float]];$wt=[System.Runtime.Intrinsics.Vector256];$op=[Reflection.Emit.OpCodes];$job=[OfflineAlbertAttentionJob];$avx=[System.Runtime.Intrinsics.X86.Avx512F]
    $dm=[Reflection.Emit.DynamicMethod]::new('ExactAlbertAttention',[void],[type[]]@($job),$job,$true);$il=$dm.GetILGenerator();$loc=[Collections.Generic.Dictionary[string,Reflection.Emit.LocalBuilder]]::new()
    foreach($p in $job.GetProperties()){$loc.Add($p.Name,$il.DeclareLocal($p.PropertyType));$il.Emit($op::Ldarg_0);$il.Emit($op::Callvirt,$p.GetMethod);$il.Emit($op::Stloc,$loc[$p.Name])}
    foreach($n in 'h','offset','i','j','d','b','lane','blocks','pad','qbase','kbase','vbase','at'){$loc.Add($n,$il.DeclareLocal([int]))}
    $loc.Add('packed',$il.DeclareLocal([float[]]));$loc.Add('scores',$il.DeclareLocal([double[]]));foreach($n in 'max','total','score'){$loc.Add($n,$il.DeclareLocal([double]))};foreach($n in 'sum','scale'){$loc.Add($n,$il.DeclareLocal($v))}
    if($Blocked){foreach($n in 'queryValue','scoreValue','sum1','sum2','sum3','sum4','sum5','sum6','sum7'){$loc.Add($n,$il.DeclareLocal($v))}}
    $fma=$avx.GetMethod('FusedMultiplyAdd',[type[]]@($v,$v,$v))
    $create=$vt.GetMethod('Create',[type[]]@([double]));$widen=$avx.GetMethod('ConvertToVector512Double',[type[]]@($w));$narrow=$avx.GetMethod('ConvertToVector256Single',[type[]]@($v))
    $add=($vt.GetMethods()|Where-Object {$_.Name -eq 'Add' -and $_.IsGenericMethodDefinition -and $_.GetParameters().Length -eq 2})[0].MakeGenericMethod([double]);$mul=($vt.GetMethods()|Where-Object {$_.Name -eq 'Multiply' -and $_.IsGenericMethodDefinition -and $_.GetParameters().Length -eq 2 -and $_.GetParameters()[0].ParameterType.IsGenericType -and $_.GetParameters()[1].ParameterType.IsGenericType})[0].MakeGenericMethod([double]);$div=($vt.GetMethods()|Where-Object {$_.Name -eq 'Divide' -and $_.IsGenericMethodDefinition -and $_.GetParameters().Length -eq 2 -and $_.GetParameters()[1].ParameterType.IsGenericType})[0].MakeGenericMethod([double])
    $load=($wt.GetMethods()|Where-Object {$_.Name -eq 'LoadUnsafe' -and $_.GetParameters().Length -eq 1})[0].MakeGenericMethod([float]);$store=($wt.GetMethods()|Where-Object {$_.Name -eq 'StoreUnsafe' -and $_.GetParameters().Length -eq 2})[0].MakeGenericMethod([float]);$storeD=($vt.GetMethods()|Where-Object {$_.Name -eq 'StoreUnsafe' -and $_.GetParameters().Length -eq 2})[0].MakeGenericMethod([double]);$exp=[Math].GetMethod('Exp',[type[]]@([double]))
    function LD([string]$n){$il.Emit($op::Ldloc,$loc[$n])};function ST([string]$n){$il.Emit($op::Stloc,$loc[$n])};function C([int]$n){$il.Emit($op::Ldc_I4,$n)};function EmitDouble([double]$n){$il.Emit($op::Ldc_R8,$n)};function Inc([string]$n,[int]$step=1){LD $n;C $step;$il.Emit($op::Add);ST $n}
    # Emit bounded loops; the scriptblock runs only while constructing IL.
    function Loop([string]$n,[string]$bound,[int]$step,[scriptblock]$body){C 0;ST $n;$l=$il.DefineLabel();$e=$il.DefineLabel();$il.MarkLabel($l);LD $n;LD $bound;$il.Emit($op::Bge,$e);& $body;Inc $n $step;$il.Emit($op::Br,$l);$il.MarkLabel($e)}
    LD Rows;if($Blocked){C 31;$il.Emit($op::Add);C 32;$il.Emit($op::Div);C 4;$il.Emit($op::Mul)}else{C 7;$il.Emit($op::Add);C 8;$il.Emit($op::Div)};ST blocks;LD blocks;C 8;$il.Emit($op::Mul);ST pad
    LD pad;C 64;$il.Emit($op::Mul);$il.Emit($op::Newarr,[float]);ST packed;LD pad;$il.Emit($op::Newarr,[double]);ST scores
    EmitDouble 0.125;$il.Emit($op::Call,$create);ST scale
    LD FirstHead;ST h;$hl=$il.DefineLabel();$he=$il.DefineLabel();$il.MarkLabel($hl);LD h;LD LastHead;$il.Emit($op::Bge,$he);LD h;C 64;$il.Emit($op::Mul);ST offset
    # Pack K into [keyBlock, dimension, lane]; zero-padded last block never enters softmax.
    Loop j Rows 1 {
        LD j;C 768;$il.Emit($op::Mul);LD offset;$il.Emit($op::Add);ST kbase
        C 0;ST d;$dl=$il.DefineLabel();$de=$il.DefineLabel();$il.MarkLabel($dl);LD d;C 64;$il.Emit($op::Bge,$de)
        LD packed;LD j;C 8;$il.Emit($op::Div);C 512;$il.Emit($op::Mul);LD d;C 8;$il.Emit($op::Mul);$il.Emit($op::Add);LD j;C 7;$il.Emit($op::And);$il.Emit($op::Add)
        LD Key;LD kbase;LD d;$il.Emit($op::Add);$il.Emit($op::Ldelem_R4);$il.Emit($op::Stelem_R4)
        Inc d;$il.Emit($op::Br,$dl);$il.MarkLabel($de)
    }
    Loop i Rows 1 {
        LD i;C 768;$il.Emit($op::Mul);LD offset;$il.Emit($op::Add);ST qbase
        if($Blocked){
            # Four key blocks share each query broadcast. FP32 products are exact in FP64.
            Loop b blocks 4 {
                EmitDouble 0;$il.Emit($op::Call,$create);ST sum;LD sum;ST sum1;LD sum;ST sum2;LD sum;ST sum3
                LD b;C 512;$il.Emit($op::Mul);ST kbase
                C 0;ST d;$dl=$il.DefineLabel();$de=$il.DefineLabel();$il.MarkLabel($dl);LD d;C 64;$il.Emit($op::Bge,$de)
                LD Query;LD qbase;LD d;$il.Emit($op::Add);$il.Emit($op::Ldelem_R4);$il.Emit($op::Conv_R8);$il.Emit($op::Call,$create);ST queryValue
                for($g=0;$g -lt 4;$g++){
                    $acc=if($g -eq 0){'sum'}else{"sum$g"}
                    LD packed;LD kbase;LD d;C 8;$il.Emit($op::Mul);$il.Emit($op::Add);if($g){C (512*$g);$il.Emit($op::Add)};$il.Emit($op::Ldelema,[float]);$il.Emit($op::Call,$load);$il.Emit($op::Call,$widen)
                    LD queryValue;LD $acc;$il.Emit($op::Call,$fma);ST $acc
                }
                Inc d;$il.Emit($op::Br,$dl);$il.MarkLabel($de)
                for($g=0;$g -lt 4;$g++){$acc=if($g -eq 0){'sum'}else{"sum$g"};LD $acc;LD scale;$il.Emit($op::Call,$mul);LD scores;LD b;C 8;$il.Emit($op::Mul);if($g){C (8*$g);$il.Emit($op::Add)};$il.Emit($op::Ldelema,[double]);$il.Emit($op::Call,$storeD)}
            }
        }else{
        Loop b blocks 1 {
            EmitDouble 0;$il.Emit($op::Call,$create);ST sum;LD b;C 512;$il.Emit($op::Mul);ST kbase
            C 0;ST d;$dl=$il.DefineLabel();$de=$il.DefineLabel();$il.MarkLabel($dl);LD d;C 64;$il.Emit($op::Bge,$de)
            LD sum;LD packed;LD kbase;LD d;C 8;$il.Emit($op::Mul);$il.Emit($op::Add);$il.Emit($op::Ldelema,[float]);$il.Emit($op::Call,$load);$il.Emit($op::Call,$widen)
            LD Query;LD qbase;LD d;$il.Emit($op::Add);$il.Emit($op::Ldelem_R4);$il.Emit($op::Conv_R8);$il.Emit($op::Call,$create);$il.Emit($op::Call,$mul);$il.Emit($op::Call,$add);ST sum
            Inc d;$il.Emit($op::Br,$dl);$il.MarkLabel($de)
            LD sum;LD scale;$il.Emit($op::Call,$mul);LD scores;LD b;C 8;$il.Emit($op::Mul);$il.Emit($op::Ldelema,[double]);$il.Emit($op::Call,$storeD)
        }
        }
        EmitDouble ([double]::NegativeInfinity);ST max
        Loop j Rows 1 {LD scores;LD j;$il.Emit($op::Ldelem_R8);ST score;LD score;LD max;$skip=$il.DefineLabel();$il.Emit($op::Ble,$skip);LD score;ST max;$il.MarkLabel($skip)}
        EmitDouble 0;ST total
        Loop j Rows 1 {LD scores;LD j;$il.Emit($op::Ldelem_R8);LD max;$il.Emit($op::Sub);$il.Emit($op::Call,$exp);ST score;LD scores;LD j;LD score;$il.Emit($op::Stelem_R8);LD total;LD score;$il.Emit($op::Add);ST total}
        $noTrace=$il.DefineLabel();LD Attention;$il.Emit($op::Brfalse,$noTrace)
        Loop j Rows 1 {LD Attention;LD h;LD Rows;$il.Emit($op::Mul);LD i;$il.Emit($op::Add);LD Rows;$il.Emit($op::Mul);LD j;$il.Emit($op::Add);LD scores;LD j;$il.Emit($op::Ldelem_R8);LD total;$il.Emit($op::Div);$il.Emit($op::Stelem_R8)}
        $il.MarkLabel($noTrace)
        if($Blocked){
            # All 64 context channels share the same key traversal and score broadcast.
            EmitDouble 0;$il.Emit($op::Call,$create);ST sum;for($g=1;$g -lt 8;$g++){LD sum;ST "sum$g"}
            Loop j Rows 1 {
                LD j;C 768;$il.Emit($op::Mul);LD offset;$il.Emit($op::Add);ST vbase
                LD scores;LD j;$il.Emit($op::Ldelem_R8);$il.Emit($op::Call,$create);ST scoreValue
                for($g=0;$g -lt 8;$g++){
                    $acc=if($g -eq 0){'sum'}else{"sum$g"};LD $acc;LD Value;LD vbase;if($g){C (8*$g);$il.Emit($op::Add)};$il.Emit($op::Ldelema,[float]);$il.Emit($op::Call,$load);$il.Emit($op::Call,$widen);LD scoreValue;$il.Emit($op::Call,$mul);$il.Emit($op::Call,$add);ST $acc
                }
            }
            LD total;$il.Emit($op::Call,$create);ST scoreValue
            for($g=0;$g -lt 8;$g++){$acc=if($g -eq 0){'sum'}else{"sum$g"};LD $acc;LD scoreValue;$il.Emit($op::Call,$div);$il.Emit($op::Call,$narrow);LD Context;LD qbase;if($g){C (8*$g);$il.Emit($op::Add)};$il.Emit($op::Ldelema,[float]);$il.Emit($op::Call,$store)}
        }else{
        C 0;ST d;$cl=$il.DefineLabel();$ce=$il.DefineLabel();$il.MarkLabel($cl);LD d;C 64;$il.Emit($op::Bge,$ce);EmitDouble 0;$il.Emit($op::Call,$create);ST sum
        Loop j Rows 1 {LD sum;LD Value;LD j;C 768;$il.Emit($op::Mul);LD offset;$il.Emit($op::Add);LD d;$il.Emit($op::Add);$il.Emit($op::Ldelema,[float]);$il.Emit($op::Call,$load);$il.Emit($op::Call,$widen);LD scores;LD j;$il.Emit($op::Ldelem_R8);$il.Emit($op::Call,$create);$il.Emit($op::Call,$mul);$il.Emit($op::Call,$add);ST sum}
        LD sum;LD total;$il.Emit($op::Call,$create);$il.Emit($op::Call,$div);$il.Emit($op::Call,$narrow);LD Context;LD qbase;LD d;$il.Emit($op::Add);$il.Emit($op::Ldelema,[float]);$il.Emit($op::Call,$store)
        Inc d 8;$il.Emit($op::Br,$cl);$il.MarkLabel($ce)
        }
    }
    Inc h;$il.Emit($op::Br,$hl);$il.MarkLabel($he);$il.Emit($op::Ret);return $dm
}
$script:OfflineAlbertAttentionMethod=$null
$script:OfflineAlbertBlockedAttentionMethod=$null
function Invoke-OfflineAlbertAttention([float[]]$Query,[float[]]$Key,[float[]]$Value,[int]$Rows,[double[]]$Attention){
    if($null -eq $script:OfflineAlbertAttentionMethod){$script:OfflineAlbertAttentionMethod=New-OfflineAlbertAttentionMethod}
    $method=$script:OfflineAlbertAttentionMethod
    if($AlbertBlockedAttention){if($null -eq $script:OfflineAlbertBlockedAttentionMethod){$script:OfflineAlbertBlockedAttentionMethod=New-OfflineAlbertAttentionMethod -Blocked};$method=$script:OfflineAlbertBlockedAttentionMethod}
    $context=[float[]]::new($Rows*768);$count=[Math]::Min($Threads,12);$tasks=[Threading.Tasks.Task[]]::new($count)
    for($i=0;$i -lt $count;$i++){$job=[OfflineAlbertAttentionJob]::new();$job.Query=$Query;$job.Key=$Key;$job.Value=$Value;$job.Context=$context;$job.Attention=$Attention;$job.Rows=$Rows;$job.FirstHead=[int][Math]::Floor(12*$i/[double]$count);$job.LastHead=[int][Math]::Floor(12*($i+1)/[double]$count);$tasks[$i]=[Threading.Tasks.Task]::Run($method.CreateDelegate([Action],$job))}
    [Threading.Tasks.Task]::WaitAll($tasks);return ,$context
}

# Elementwise GELU is independent across coordinates. Preserve the scalar evaluation order.
class OfflineAlbertGeluJob {
    [float[]] $Input
    [float[]] $Output
    [int] $First
    [int] $Last
}
function New-OfflineAlbertGeluMethod {
    $job=[OfflineAlbertGeluJob];$op=[Reflection.Emit.OpCodes]
    $dm=[Reflection.Emit.DynamicMethod]::new('ExactAlbertGelu',[void],[type[]]@($job),$job,$true);$il=$dm.GetILGenerator();$loc=[Collections.Generic.Dictionary[string,Reflection.Emit.LocalBuilder]]::new()
    foreach($p in $job.GetProperties()){$loc.Add($p.Name,$il.DeclareLocal($p.PropertyType));$il.Emit($op::Ldarg_0);$il.Emit($op::Callvirt,$p.GetMethod);$il.Emit($op::Stloc,$loc[$p.Name])}
    $i=$il.DeclareLocal([int]);$v=$il.DeclareLocal([double]);$loop=$il.DefineLabel();$end=$il.DefineLabel()
    $il.Emit($op::Ldloc,$loc['First']);$il.Emit($op::Stloc,$i);$il.MarkLabel($loop);$il.Emit($op::Ldloc,$i);$il.Emit($op::Ldloc,$loc['Last']);$il.Emit($op::Bge,$end)
    $il.Emit($op::Ldloc,$loc['Input']);$il.Emit($op::Ldloc,$i);$il.Emit($op::Ldelem_R4);$il.Emit($op::Conv_R8);$il.Emit($op::Stloc,$v)
    $il.Emit($op::Ldloc,$loc['Output']);$il.Emit($op::Ldloc,$i)
    $il.Emit($op::Ldc_R8,[double]0.5);$il.Emit($op::Ldloc,$v);$il.Emit($op::Mul)
    $il.Emit($op::Ldc_R8,[double]1);$il.Emit($op::Ldc_R8,[Math]::Sqrt([double]2/[Math]::PI));$il.Emit($op::Ldloc,$v);$il.Emit($op::Ldc_R8,[double]0.044715)
    for($k=0;$k -lt 3;$k++){$il.Emit($op::Ldloc,$v);$il.Emit($op::Mul)}
    $il.Emit($op::Add);$il.Emit($op::Mul);$il.Emit($op::Call,[Math].GetMethod('Tanh',[type[]]@([double])));$il.Emit($op::Add);$il.Emit($op::Mul);$il.Emit($op::Conv_R4);$il.Emit($op::Stelem_R4)
    $il.Emit($op::Ldloc,$i);$il.Emit($op::Ldc_I4_1);$il.Emit($op::Add);$il.Emit($op::Stloc,$i);$il.Emit($op::Br,$loop);$il.MarkLabel($end);$il.Emit($op::Ret);return $dm
}
$script:OfflineAlbertGeluMethod=$null
function Invoke-OfflineAlbertGelu([float[]]$InputValues){
    if($null -eq $script:OfflineAlbertGeluMethod){$script:OfflineAlbertGeluMethod=New-OfflineAlbertGeluMethod}
    $output=[float[]]::new($InputValues.Length);$count=[Math]::Min($Threads,[Math]::Max(1,[int][Math]::Ceiling($InputValues.Length/32768.0)));$tasks=[Threading.Tasks.Task[]]::new($count)
    for($i=0;$i -lt $count;$i++){$job=[OfflineAlbertGeluJob]::new();$job.Input=$InputValues;$job.Output=$output;$job.First=[int][Math]::Floor($i*[double]$InputValues.Length/$count);$job.Last=[int][Math]::Floor(($i+1)*[double]$InputValues.Length/$count);$tasks[$i]=[Threading.Tasks.Task]::Run($script:OfflineAlbertGeluMethod.CreateDelegate([Action],$job))}
    [Threading.Tasks.Task]::WaitAll($tasks);return ,$output
}

# ALBERT feed-forward pipeline: a token tile owns its expansion, activation and contraction.
# The expansion never exists as a row-major array. Its GELU epilogue emits the contraction layout.
class OfflineAlbertFfnJob {
    [float[]] $Input
    [int] $First
    [int] $Last
    [int] $TileRows
    [OfflineAlbertDenseJob] $Expand
    [OfflineAlbertDenseJob] $Contract
    [System.Action[float[],int,int,double[]]] $Pack
    [System.Action[OfflineAlbertDenseJob]] $ExpandRun
    [System.Action[OfflineAlbertDenseJob]] $ContractRun
}
function New-OfflineAlbertFfnSlicePack([int]$TileRows=12) {
    $op=[Reflection.Emit.OpCodes];$dm=[Reflection.Emit.DynamicMethod]::new('PackAlbertFfnSlice',[void],[type[]]@([float[]],[int],[int],[double[]]),$true);$il=$dm.GetILGenerator()
    $r=$il.DeclareLocal([int]);$k=$il.DeclareLocal([int]);$src=$il.DeclareLocal([int]);$dst=$il.DeclareLocal([int]);$rl=$il.DefineLabel();$re=$il.DefineLabel();$kl=$il.DefineLabel();$ke=$il.DefineLabel()
    $il.Emit($op::Ldc_I4_0);$il.Emit($op::Stloc,$r);$il.MarkLabel($rl);$il.Emit($op::Ldloc,$r);$il.Emit($op::Ldarg_2);$il.Emit($op::Bge,$re)
    $il.Emit($op::Ldloc,$r);$il.Emit($op::Ldarg_1);$il.Emit($op::Add);$il.Emit($op::Ldc_I4,768);$il.Emit($op::Mul);$il.Emit($op::Stloc,$src)
    $il.Emit($op::Ldloc,$r);$il.Emit($op::Ldc_I4,$TileRows);$il.Emit($op::Div);$il.Emit($op::Ldc_I4,(768*$TileRows));$il.Emit($op::Mul);$il.Emit($op::Ldloc,$r);$il.Emit($op::Ldc_I4,$TileRows);$il.Emit($op::Rem);$il.Emit($op::Add);$il.Emit($op::Stloc,$dst)
    $il.Emit($op::Ldc_I4_0);$il.Emit($op::Stloc,$k);$il.MarkLabel($kl);$il.Emit($op::Ldloc,$k);$il.Emit($op::Ldc_I4,768);$il.Emit($op::Bge,$ke)
    $il.Emit($op::Ldarg_3);$il.Emit($op::Ldloc,$dst);$il.Emit($op::Ldloc,$k);$il.Emit($op::Ldc_I4,$TileRows);$il.Emit($op::Mul);$il.Emit($op::Add);$il.Emit($op::Ldarg_0);$il.Emit($op::Ldloc,$src);$il.Emit($op::Ldloc,$k);$il.Emit($op::Add);$il.Emit($op::Ldelem_R4);$il.Emit($op::Conv_R8);$il.Emit($op::Stelem_R8)
    $il.Emit($op::Ldloc,$k);$il.Emit($op::Ldc_I4_1);$il.Emit($op::Add);$il.Emit($op::Stloc,$k);$il.Emit($op::Br,$kl);$il.MarkLabel($ke)
    $il.Emit($op::Ldloc,$r);$il.Emit($op::Ldc_I4_1);$il.Emit($op::Add);$il.Emit($op::Stloc,$r);$il.Emit($op::Br,$rl);$il.MarkLabel($re);$il.Emit($op::Ret)
    return $dm.CreateDelegate([Action[float[],int,int,double[]]])
}
function New-OfflineAlbertFfnWorker {
    $op=[Reflection.Emit.OpCodes];$job=[OfflineAlbertFfnJob];$dense=[OfflineAlbertDenseJob]
    $dm=[Reflection.Emit.DynamicMethod]::new('AlbertFfnTileWorker',[void],[type[]]@($job),$job,$true);$il=$dm.GetILGenerator();$loc=[Collections.Generic.Dictionary[string,Reflection.Emit.LocalBuilder]]::new()
    foreach($p in $job.GetProperties()){$loc.Add($p.Name,$il.DeclareLocal($p.PropertyType));$il.Emit($op::Ldarg_0);$il.Emit($op::Callvirt,$p.GetMethod);$il.Emit($op::Stloc,$loc[$p.Name])}
    foreach($n in 'at','rows'){$loc.Add($n,$il.DeclareLocal([int]))}
    function LD([string]$n){$il.Emit($op::Ldloc,$loc[$n])};function ST([string]$n){$il.Emit($op::Stloc,$loc[$n])}
    $loop=$il.DefineLabel();$end=$il.DefineLabel();LD First;ST at;$il.MarkLabel($loop);LD at;LD Last;$il.Emit($op::Bge,$end)
    LD Last;LD at;$il.Emit($op::Sub);LD TileRows;$il.Emit($op::Call,[Math].GetMethod('Min',[type[]]@([int],[int])));ST rows
    LD Pack;LD Input;LD at;LD rows;LD Expand;$il.Emit($op::Callvirt,$dense.GetProperty('Input64').GetMethod);$il.Emit($op::Callvirt,[Action[float[],int,int,double[]]].GetMethod('Invoke'))
    LD Expand;LD rows;$il.Emit($op::Callvirt,$dense.GetProperty('Rows').SetMethod)
    LD Contract;LD rows;$il.Emit($op::Callvirt,$dense.GetProperty('Rows').SetMethod)
    LD Contract;LD at;$il.Emit($op::Callvirt,$dense.GetProperty('OutputRowOffset').SetMethod)
    LD ExpandRun;LD Expand;$il.Emit($op::Callvirt,[Action[OfflineAlbertDenseJob]].GetMethod('Invoke'))
    LD ContractRun;LD Contract;$il.Emit($op::Callvirt,[Action[OfflineAlbertDenseJob]].GetMethod('Invoke'))
    LD at;LD rows;$il.Emit($op::Add);ST at;$il.Emit($op::Br,$loop);$il.MarkLabel($end);$il.Emit($op::Ret);return $dm
}
$script:OfflineAlbertSharedPack=$null;$script:OfflineAlbertFfnExpand=$null;$script:OfflineAlbertFfnContract=$null;$script:OfflineAlbertFfnWorker=$null;$script:OfflineAlbertFfnPack=$null
class OfflineAlbertFfnWorkspace {
    [OfflineAlbertFfnJob[]] $Jobs
}
function Invoke-OfflineAlbertFusedFfn([float[]]$InputValues,[int]$Rows,[string]$Layer,[OfflineAlbertFfnWorkspace]$Workspace){
    if($Rows -lt 1 -or $InputValues.Length -ne 768*$Rows -or $AlbertFfnTileRows%12 -ne 0){throw 'ALBERT FFN tile shape mismatch'}
    if($null -eq $script:OfflineAlbertDensePacker){$script:OfflineAlbertDensePacker=New-OfflineAlbertDensePacker;$script:OfflineAlbertDenseMethod=New-OfflineAlbertDenseMethod}
    foreach($name in 'ffn','ffn_output'){
        $prefix=$Layer+$name
        if(!$script:OfflineAlbertDenseCache.ContainsKey($prefix)){
            $w=Read-OfflineWeight ($prefix+'.weight');$b=Read-OfflineWeight ($prefix+'.bias');$k=if($name -eq 'ffn'){768}else{2048};$n=if($name -eq 'ffn'){2048}else{768}
            if($w.Length -ne $k*$n -or $b.Length -ne $n){throw 'ALBERT FFN weight shape mismatch'}
            $script:OfflineAlbertDenseCache.Add($prefix,[Tuple[System.Runtime.Intrinsics.Vector256[float][],System.Runtime.Intrinsics.Vector256[float][]]]::new($script:OfflineAlbertDensePacker.Invoke($w,$n,$k),$script:OfflineAlbertDensePacker.Invoke($b,$n,1)))
        }
    }
    $a=$script:OfflineAlbertDenseCache[$Layer+'ffn'];$b=$script:OfflineAlbertDenseCache[$Layer+'ffn_output']
    if($a.Item1.Length -ne 256*768 -or $a.Item2.Length -ne 256 -or $b.Item1.Length -ne 96*2048 -or $b.Item2.Length -ne 96){throw 'ALBERT FFN packed shape mismatch'}
    if($null -eq $script:OfflineAlbertFfnWorker){
        $script:OfflineAlbertFfnExpand=(New-OfflineAlbertRegisterMethod -WideInput -TileRows 12 -Groups 2 -GeluPackedOutput).CreateDelegate([Action[OfflineAlbertDenseJob]])
        $script:OfflineAlbertFfnContract=(New-OfflineAlbertRegisterMethod -WideInput -OutputOffset).CreateDelegate([Action[OfflineAlbertDenseJob]])
        $script:OfflineAlbertFfnPack=New-OfflineAlbertFfnSlicePack;$script:OfflineAlbertFfnWorker=New-OfflineAlbertFfnWorker
    }
    $output=[float[]]::new($Rows*768);$tiles=[int][Math]::Ceiling($Rows/[double]$AlbertFfnTileRows);$count=[Math]::Min($Threads,$tiles);$tasks=[Threading.Tasks.Task[]]::new($count)
    if($null -eq $Workspace.Jobs){
        $Workspace.Jobs=[OfflineAlbertFfnJob[]]::new($count)
    for($i=0;$i -lt $count;$i++){
        $job=[OfflineAlbertFfnJob]::new();$job.First=$AlbertFfnTileRows*[int][Math]::Floor($i*$tiles/[double]$count);$job.Last=[Math]::Min($Rows,$AlbertFfnTileRows*[int][Math]::Floor(($i+1)*$tiles/[double]$count));$job.TileRows=$AlbertFfnTileRows
        $capacity=[Math]::Min($AlbertFfnTileRows,$job.Last-$job.First);$expand=[OfflineAlbertDenseJob]::new();$contract=[OfflineAlbertDenseJob]::new()
        $expand.Input64=[double[]]::new(12*[int][Math]::Ceiling($capacity/12.0)*768);$expand.Output64=[double[]]::new(8*[int][Math]::Ceiling($capacity/8.0)*2048);$expand.Packed=$a.Item1;$expand.Bias=$a.Item2;$expand.InputChannels=768;$expand.OutputChannels=2048;$expand.FirstBlock=0;$expand.LastBlock=256
        $contract.Input64=$expand.Output64;$contract.Packed=$b.Item1;$contract.Bias=$b.Item2;$contract.InputChannels=2048;$contract.OutputChannels=768;$contract.FirstBlock=0;$contract.LastBlock=96
        $job.Expand=$expand;$job.Contract=$contract;$job.Pack=$script:OfflineAlbertFfnPack;$job.ExpandRun=$script:OfflineAlbertFfnExpand;$job.ContractRun=$script:OfflineAlbertFfnContract
        $Workspace.Jobs[$i]=$job
    }
    }
    for($i=0;$i -lt $count;$i++){
        $job=$Workspace.Jobs[$i];$job.Input=$InputValues;$job.Contract.Output=$output
        $tasks[$i]=[Threading.Tasks.Task]::Run($script:OfflineAlbertFfnWorker.CreateDelegate([Action],$job))
    }
    [Threading.Tasks.Task]::WaitAll($tasks)
    foreach($job in $Workspace.Jobs){$job.Input=$null;$job.Contract.Output=$null}
    return ,$output
}

function New-OfflineAlbertResidualNorm {
    $op=[Reflection.Emit.OpCodes];$dm=[Reflection.Emit.DynamicMethod]::new('AlbertResidualNormInPlace',[void],[type[]]@([float[]],[float[]],[int],[float[]],[float[]]),$true);$il=$dm.GetILGenerator();$loc=[Collections.Generic.Dictionary[string,Reflection.Emit.LocalBuilder]]::new()
    foreach($n in 'r','c','at','idx'){$loc.Add($n,$il.DeclareLocal([int]))};foreach($n in 'mean','var','delta','inv'){$loc.Add($n,$il.DeclareLocal([double]))};$loc.Add('rounded',$il.DeclareLocal([float]))
    function LD([string]$n){$il.Emit($op::Ldloc,$loc[$n])};function ST([string]$n){$il.Emit($op::Stloc,$loc[$n])};function C([int]$n){$il.Emit($op::Ldc_I4,$n)};function D([double]$n){$il.Emit($op::Ldc_R8,$n)};function Inc([string]$n){LD $n;C 1;$il.Emit($op::Add);ST $n}
    function Channels([scriptblock]$body){C 0;ST c;$loop=$il.DefineLabel();$end=$il.DefineLabel();$il.MarkLabel($loop);LD c;C 768;$il.Emit($op::Bge,$end);LD at;LD c;$il.Emit($op::Add);ST idx;& $body;Inc c;$il.Emit($op::Br,$loop);$il.MarkLabel($end)}
    $rl=$il.DefineLabel();$re=$il.DefineLabel();C 0;ST r;$il.MarkLabel($rl);LD r;$il.Emit($op::Ldarg_2);$il.Emit($op::Bge,$re);LD r;C 768;$il.Emit($op::Mul);ST at;D 0;ST mean;D 0;ST var
    Channels {
        $il.Emit($op::Ldarg_0);LD idx;$il.Emit($op::Ldelem_R4);$il.Emit($op::Conv_R8);$il.Emit($op::Ldarg_1);LD idx;$il.Emit($op::Ldelem_R4);$il.Emit($op::Conv_R8);$il.Emit($op::Add);$il.Emit($op::Conv_R4);ST rounded
        $il.Emit($op::Ldarg_0);LD idx;LD rounded;$il.Emit($op::Stelem_R4);LD mean;LD rounded;$il.Emit($op::Conv_R8);$il.Emit($op::Add);ST mean
    }
    LD mean;D 768;$il.Emit($op::Div);ST mean
    Channels {$il.Emit($op::Ldarg_0);LD idx;$il.Emit($op::Ldelem_R4);$il.Emit($op::Conv_R8);LD mean;$il.Emit($op::Sub);ST delta;LD var;LD delta;LD delta;$il.Emit($op::Mul);$il.Emit($op::Add);ST var}
    D 1;LD var;D 768;$il.Emit($op::Div);D 1e-12;$il.Emit($op::Add);$il.Emit($op::Call,[Math].GetMethod('Sqrt',[type[]]@([double])));$il.Emit($op::Div);ST inv
    Channels {
        $il.Emit($op::Ldarg_0);LD idx;$il.Emit($op::Ldarg_0);LD idx;$il.Emit($op::Ldelem_R4);$il.Emit($op::Conv_R8);LD mean;$il.Emit($op::Sub);LD inv;$il.Emit($op::Mul)
        $il.Emit($op::Ldarg_3);LD c;$il.Emit($op::Ldelem_R4);$il.Emit($op::Conv_R8);$il.Emit($op::Mul);$il.Emit($op::Ldarg_S,[byte]4);LD c;$il.Emit($op::Ldelem_R4);$il.Emit($op::Conv_R8);$il.Emit($op::Add);$il.Emit($op::Conv_R4);$il.Emit($op::Stelem_R4)
    }
    Inc r;$il.Emit($op::Br,$rl);$il.MarkLabel($re);$il.Emit($op::Ret);return $dm.CreateDelegate([Action[float[],float[],int,float[],float[]]])
}
$script:OfflineAlbertResidualNorm=$null
function Invoke-OfflineAlbertResidualNorm([float[]]$Projection,[float[]]$Residual,[int]$Rows,[string]$Prefix){
    $gamma=Read-OfflineWeight ($Prefix+'.weight');$beta=Read-OfflineWeight ($Prefix+'.bias')
    if($Projection.Length -ne 768*$Rows -or $Residual.Length -ne $Projection.Length -or [object]::ReferenceEquals($Projection,$Residual) -or $gamma.Length -ne 768 -or $beta.Length -ne 768){throw 'ALBERT residual norm shape mismatch'}
    if($null -eq $script:OfflineAlbertResidualNorm){$script:OfflineAlbertResidualNorm=New-OfflineAlbertResidualNorm}
    $script:OfflineAlbertResidualNorm.Invoke($Projection,$Residual,$Rows,$gamma,$beta)
}

function Invoke-OfflineAlbert([int[]] $Ids) {
    # transformers AlbertModel as used by stock CustomAlbert: one shared layer applied 12 times.
    $p = 'bert.module.'; $layer = $p + 'encoder.albert_layer_groups.0.albert_layers.0.'; $t = $Ids.Length
    $x = $upstreamMath::AlbertEmbeddings($Ids, (Read-OfflineWeight ($p + 'embeddings.word_embeddings.weight')),
        (Read-OfflineWeight ($p + 'embeddings.position_embeddings.weight')), (Read-OfflineWeight ($p + 'embeddings.token_type_embeddings.weight')), 128)
    if ($null -ne $script:OfflineTensorSink) { $script:OfflineTensorSink.Invoke('albert.embedding_sum', 'token,channel', $t, $x) }
    $x = $upstreamMath::LayerNorm($x, $t, 128, (Read-OfflineWeight ($p + 'embeddings.LayerNorm.weight')), (Read-OfflineWeight ($p + 'embeddings.LayerNorm.bias')), [double]1e-12)
    $h = Invoke-OfflineLinear $x $t ($p + 'encoder.embedding_hidden_mapping_in')
    if ($null -ne $script:OfflineTensorSink) { $script:OfflineTensorSink.Invoke('albert.embedding_normalized', 'token,channel', $t, $x) }
    $useFusedFfn=($AlbertFusedFfn -and $AlbertWideDense -and $AlbertRegisterDense -and $AlbertWideInput -and $AlbertExpansionDense -and $Dense -eq 'Vector' -and $null -eq $script:OfflineTensorSink -and $null -eq $script:OfflineAlbertFormat -and [System.Runtime.Intrinsics.X86.Avx512F]::IsSupported)
    $ffnWorkspace=$null;$sharedPacked=$null
    if($useFusedFfn){
        $ffnWorkspace=[OfflineAlbertFfnWorkspace]::new();$sharedPacked=[double[]]::new(8*[int][Math]::Ceiling($t/8.0)*768)
        if($null -eq $script:OfflineAlbertSharedPack){$script:OfflineAlbertSharedPack=New-OfflineAlbertFfnSlicePack 8}
    }
    for ($repeat = 0; $repeat -lt 12; $repeat++) {
        $script:OfflineAlbertRepeat = $repeat
        if($useFusedFfn){$script:OfflineAlbertSharedPack.Invoke($h,0,$t,$sharedPacked)}
        $query = Invoke-OfflineLinear $h $t ($layer + 'attention.query') $sharedPacked
        $key = Invoke-OfflineLinear $h $t ($layer + 'attention.key') $sharedPacked
        $value = Invoke-OfflineLinear $h $t ($layer + 'attention.value') $sharedPacked
        $attentionWatch=[Diagnostics.Stopwatch]::StartNew()
        $attentionWeights = $null
        if ($null -ne $script:OfflineTensorSink) { $attentionWeights = [double[]]::new(12 * $t * $t) }
        if ($AlbertWideAttention -and $Dense -eq 'Vector' -and [System.Runtime.Intrinsics.X86.Avx512F]::IsSupported) {
            $context = Invoke-OfflineAlbertAttention $query $key $value $t $attentionWeights
        } elseif ($null -eq $attentionWorker -or $t -lt 32 -or $Dense -eq 'Scalar') {
            $context = $upstreamMath::SelfAttention($query, $key, $value, $t, 12, 768, $attentionWeights)
        } else {
            $context = [float[]]::new($t * 768)
            $count = [Math]::Min($Threads, 12)
            $tasks = [Threading.Tasks.Task[]]::new($count)
            for ($i = 0; $i -lt $count; $i++) {
                $worker = [Activator]::CreateInstance($attentionWorker)
                $worker.Query = $query; $worker.Key = $key; $worker.Value = $value
                $worker.Context = $context; $worker.Rows = $t; $worker.Attention = $attentionWeights
                $worker.FirstHead = [int][Math]::Floor(12 * $i / $count)
                $worker.LastHead = [int][Math]::Floor(12 * ($i + 1) / $count)
                $tasks[$i] = [Threading.Tasks.Task]::Run($attentionWorker.GetMethod('Run').CreateDelegate([Action], $worker))
            }
            [Threading.Tasks.Task]::WaitAll($tasks)
        }
        if($useFusedFfn){$query=$null;$key=$null;$value=$null}
        $profile.Add([pscustomobject]@{ Stage="albert.$repeat.attention"; Kind='Attention'; Milliseconds=$attentionWatch.Elapsed.TotalMilliseconds; Frames=$t })
        if ($null -ne $script:OfflineTensorSink) { $script:OfflineTensorSink.Invoke("albert.$repeat.attention.weights", 'head,queryToken,keyToken', $t, $attentionWeights) }
        if($useFusedFfn){$script:OfflineAlbertSharedPack.Invoke($context,0,$t,$sharedPacked)}
        $projected = Invoke-OfflineLinear $context $t ($layer + 'attention.dense') $sharedPacked
    if ($null -ne $script:OfflineTensorSink) { $script:OfflineTensorSink.Invoke("albert.$repeat.attention.context", 'token,channel', $t, $context) }
        if($useFusedFfn){
            $context=$null
            Invoke-OfflineAlbertResidualNorm $projected $h $t ($layer+'attention.LayerNorm');$attention=$projected
        }else{
        $attentionResidual = $upstreamMath::Add($h, $projected)
        if ($null -ne $script:OfflineTensorSink) { $script:OfflineTensorSink.Invoke("albert.$repeat.attention.pre_norm",'token,channel',$t,$attentionResidual) }
        $attention = $upstreamMath::LayerNorm($attentionResidual, $t, 768,
            (Read-OfflineWeight ($layer + 'attention.LayerNorm.weight')), (Read-OfflineWeight ($layer + 'attention.LayerNorm.bias')), [double]1e-12)
        if ($null -ne $script:OfflineTensorSink) { $script:OfflineTensorSink.Invoke("albert.$repeat.attention.post_norm",'token,channel',$t,$attention) }
        }
        if($useFusedFfn){
            $ffnWatch=[Diagnostics.Stopwatch]::StartNew();$feedForward=Invoke-OfflineAlbertFusedFfn $attention $t $layer $ffnWorkspace
            $profile.Add([pscustomobject]@{ Stage="albert.$repeat.ffn_fused"; Kind='FusedFfn'; Milliseconds=$ffnWatch.Elapsed.TotalMilliseconds; Frames=$t })
        }else{
        $ffnInput=Invoke-OfflineLinear $attention $t ($layer + 'ffn')
        $geluWatch=[Diagnostics.Stopwatch]::StartNew()
        if($AlbertParallelGelu){$feedForward=Invoke-OfflineAlbertGelu $ffnInput}else{$feedForward=$upstreamMath::GeluNew($ffnInput)}
        $profile.Add([pscustomobject]@{ Stage="albert.$repeat.gelu"; Kind='Gelu'; Milliseconds=$geluWatch.Elapsed.TotalMilliseconds; Frames=$t })
        if ($null -ne $script:OfflineTensorSink) { $script:OfflineTensorSink.Invoke("albert.$repeat.gelu", 'token,channel', $t, $feedForward) }
        $feedForward = Invoke-OfflineLinear $feedForward $t ($layer + 'ffn_output')
        }
        if($useFusedFfn){
            Invoke-OfflineAlbertResidualNorm $feedForward $attention $t ($layer+'full_layer_layer_norm');$h=$feedForward
        }else{
        $outputResidual = $upstreamMath::Add($feedForward, $attention)
        if ($null -ne $script:OfflineTensorSink) { $script:OfflineTensorSink.Invoke("albert.$repeat.output.pre_norm",'token,channel',$t,$outputResidual) }
        $h = $upstreamMath::LayerNorm($outputResidual, $t, 768,
            (Read-OfflineWeight ($layer + 'full_layer_layer_norm.weight')), (Read-OfflineWeight ($layer + 'full_layer_layer_norm.bias')), [double]1e-12)
        }
        if ($null -ne $script:OfflineAlbertTrace) { $script:OfflineAlbertTrace.Add($h) }
    if ($null -ne $script:OfflineTensorSink) { $script:OfflineTensorSink.Invoke("albert.$repeat.hidden", 'token,channel', $t, $h) }
    }
    $script:OfflineAlbertRepeat = -1
    return , $h
}
function Read-OfflineVoiceRow([string] $Voice, [int] $PhonemeCount) {
    # Stock KPipeline: pack[len(phonemes) - 1]; acoustic style is [:128], prosody style [128:].
    if ($Voice.Length -lt 4 -or $Voice[2] -cne '_') { throw 'Invalid voice name.' }
    for ($i=0;$i -lt $Voice.Length;$i++) {
        if ($i -ne 2 -and ([int]$Voice[$i] -lt 97 -or [int]$Voice[$i] -gt 122)) { throw 'Invalid voice name.' }
    }
    if ($PhonemeCount -lt 1 -or $PhonemeCount -gt 510) { throw 'Phoneme count outside the voice pack (1..510).' }
    if (-not $referenceVoicePins.ContainsKey($Voice)) { throw "Voice $Voice has no reference-generation pin." }
    if (-not $referenceVoiceArchives.ContainsKey($Voice)) {
        $archive = & $reader.ReadTensor (Join-Path $InputRepository "build/inputs/kokoro/$($referenceManifest.model.revision)/voices/$Voice.pt") $referenceVoicePins[$Voice]
        $referenceVoiceArchives.Add($Voice, $archive)
    }
    $archive = $referenceVoiceArchives[$Voice]
    $raw = & $reader.TensorRow $archive ($PhonemeCount - 1)
    if ($raw.Length -ne 1024) { throw 'Voice row is not 256 float32 values.' }
    $row = [float[]]::new(256); [Buffer]::BlockCopy($raw, 0, $row, 0, 1024)
    return [pscustomobject]@{ Acoustic = [float[]]$row[0..127]; Prosody = [float[]]$row[128..255] }
}
function Invoke-OfflineSpeech {
    # Stock KModel.forward_with_tokens on the host: phonemes to PCM, every intermediate returned.
    # -SkipGenerator stops at the decoder: Pcm is $null. Teacher evidence for the Student
    # (durations, F0, N, encodings and the generator input Features) does not need PCM.
    # -SuppliedDurations (one per token id, pads included), -SuppliedF0 and -SuppliedN (two per duration frame) supply the
    # prosody: ALBERT, bert_encoder and the predictor are skipped, and only the text encoder, decoder and generator run.
    # -SuppliedFeatures (the generator input x, 512 channels per tick, with the supplied prosody) runs the generator
    # alone. -TraceResiduals returns each generator residual pair's stream and correction RMS (Residuals); -DropResiduals
    # names pairs (generator.resblocks.B.S, generator.noise_res.B.S) whose correction is left out. -ResidualHook is called
    # for every pair with (pair, stream, correction, channels, frames) and may return a replacement correction.
    param([Parameter(Mandatory)][string] $Phonemes, [string] $Voice = 'af_heart', [double] $Speed = 1, [switch] $SkipGenerator,
        [int[]] $SuppliedDurations = $null, [float[]] $SuppliedF0 = $null, [float[]] $SuppliedN = $null, [switch] $SkipDecoder,
        [float[]] $SuppliedFeatures = $null, [switch] $TraceResiduals, [string[]] $DropResiduals = @(), [scriptblock] $ResidualHook = $null,
        [Action[Management.Automation.InvocationInfo,psvariable[]]] $ObservationSink=$null,
        [switch] $RecomputeText,
        [Action[object,float[],int,object[]]] $DecoderObservationSink=$null,
        [Action[string,string,int,Array]] $TensorObservationSink=$null)
    $previousObservationSink=$script:OfflineObservationSink
    $script:OfflineObservationSink=$ObservationSink
    $previousTensorSink=$script:OfflineTensorSink
    $script:OfflineTensorSink=$TensorObservationSink
    try {
    # Assigned in the branches, not from an if expression: an empty collection written to the pipeline would be $null.
    $script:OfflineResidualTrace = $null; $script:OfflineDroppedResiduals = $null; $script:OfflineResidualHook = $ResidualHook
    if ($TraceResiduals) { $script:OfflineResidualTrace = [Collections.Generic.List[object]]::new() }
    if ($DropResiduals.Count) { $script:OfflineDroppedResiduals = [Collections.Generic.HashSet[string]]::new([string[]]$DropResiduals, [StringComparer]::Ordinal) }
    $ids = [Collections.Generic.List[int]]::new(); $ids.Add(0)
    foreach ($symbol in $Phonemes.ToCharArray()) { $id = $referenceConfig.vocab[[string]$symbol]; if ($null -ne $id) { $ids.Add([int]$id) } }
    $ids.Add(0); $tokenIds = $ids.ToArray(); $t = $tokenIds.Length
    if ($null -ne $script:OfflineTensorSink) { $script:OfflineTensorSink.Invoke('albert.token_ids', 'token', $t, $tokenIds) }
    if ($t -gt 512) { throw 'More than 510 phonemes; stock splits longer input.' }
    $style = Read-OfflineVoiceRow $Voice $Phonemes.Length
    if ($null -ne $script:OfflineTensorSink) { $script:OfflineTensorSink.Invoke('speech.style', 'channel', 1, $style.Acoustic) }
    if ($null -ne $script:OfflineTensorSink) { $script:OfflineTensorSink.Invoke('speech.prosody_style', 'channel', 1, $style.Prosody) }
    # With -SuppliedF0 every control is supplied. Without it, -SuppliedDurations (and -SuppliedN) replace the predictor's
    # durations (and N) while its F0 branch runs on those durations.
    $supplied = $null -ne $SuppliedF0
    # Retain exact token preparations up to the caller's capacity, keyed by the token sequence
    # (OfflineTokenSequence compares complete sequences). Experiments bypass it.
    $reuse = $ReuseText -and $null -eq $TensorObservationSink -and -not $RecomputeText -and -not $supplied -and $null -eq $script:OfflineAlbertTrace -and $null -eq $script:OfflineAlbertFormat
    $prepared = $null
    $textHit = $reuse -and $script:OfflineTextPreparations.TryGetValue([OfflineTokenSequence]::new($tokenIds),[ref]$prepared)
    if ($textHit) { $script:OfflineTextHits++ }
    elseif ($reuse) { $script:OfflineTextMisses++ }
    if ($supplied) {
        if ($null -eq $SuppliedDurations -or $null -eq $SuppliedF0 -or $null -eq $SuppliedN) { throw 'Supplied prosody needs -SuppliedDurations, -SuppliedF0 and -SuppliedN together.' }
        if ($SuppliedDurations.Length -ne $t) { throw "SuppliedDurations has $($SuppliedDurations.Length) values for $t token ids." }
        $frames = 0; foreach ($duration in $SuppliedDurations) { $frames += $duration }
        if ($SuppliedF0.Length -ne 2 * $frames -or $SuppliedN.Length -ne 2 * $frames) { throw 'SuppliedF0 and SuppliedN need two values per duration frame.' }
        $bert = $null; $durationInput = $null; $durationFeatures = $null; $durations = [int[]]$SuppliedDurations; $curves = @{ F0 = $SuppliedF0; N = $SuppliedN }
    }
    else {
    # Each front-end stage's total time, beside the per-operator entries, as Kind FrontEndStage.
    $frontStageWatch = [Diagnostics.Stopwatch]::StartNew()
    $endStage = { param([string] $StageName, [int] $StageFrames) $profile.Add([pscustomobject]@{ Stage = $StageName; Kind = 'FrontEndStage'; Milliseconds = $frontStageWatch.Elapsed.TotalMilliseconds; Frames = $StageFrames }); $frontStageWatch.Restart() }
    $bert = if ($textHit) { , ([float[]]$prepared.Bert.Clone()) } else { , (Invoke-OfflineAlbert $tokenIds) }
    & $endStage 'albert' $t
    $durationInput = if ($textHit) { , ([float[]]$prepared.BertEncoder.Clone()) } else { , (Invoke-OfflineLinear $bert $t 'bert_encoder.module') }
    & $endStage 'bert_encoder' $t
    $x = $upstreamMath::AppendStyle($durationInput, $t, 512, $style.Prosody)
    for ($layer = 0; $layer -lt 3; $layer++) {
        $x = Invoke-OfflineLstm $x $t "predictor.module.text_encoder.lstms.$(2 * $layer)"
        $affine = Invoke-OfflineLinear $style.Prosody 1 "predictor.module.text_encoder.lstms.$(2 * $layer + 1).fc"
        $normalized = $upstreamMath::AdaLayerNorm($x, $t, 512, $affine, [double]1e-5)
        if ($null -ne $script:OfflineTensorSink) { $script:OfflineTensorSink.Invoke("predictor.text_encoder.$layer.post_norm",'token,channel',$t,$normalized) }
        $x = $upstreamMath::AppendStyle($normalized, $t, 512, $style.Prosody)
        & $endStage "predictor.text_encoder.$layer" $t
    }
    $durationFeatures = $x
    if ($null -ne $script:OfflineTensorSink) { $script:OfflineTensorSink.Invoke('predictor.duration_features', 'token,channel', $t, $x) }
    $logits = Invoke-OfflineLinear (Invoke-OfflineLstm $durationFeatures $t 'predictor.module.lstm') $t 'predictor.module.duration_proj.linear_layer'
    $durations = $upstreamMath::Durations($logits, $t, 50, $Speed)
    if ($null -ne $script:OfflineTensorSink) { $script:OfflineTensorSink.Invoke('predictor.durations', 'token', $t, $durations) }
    & $endStage 'predictor.duration' $t
    if ($null -ne $SuppliedDurations) {
        if ($SuppliedDurations.Length -ne $t) { throw "SuppliedDurations has $($SuppliedDurations.Length) values for $t token ids." }
        $durations = [int[]]$SuppliedDurations
    }
    $frames = 0; foreach ($duration in $durations) { $frames += $duration }
    if ($Dense -eq 'Scalar' -or $null -ne $script:OfflineTensorSink) {
        $aligned = $upstreamMath::ExpandChannels($durationFeatures, $t, 640, $durations)
        if ($null -ne $script:OfflineTensorSink) { $script:OfflineTensorSink.Invoke('predictor.aligned', 'channel,frame', $frames, $aligned) }
        $shared = Invoke-OfflineLstm ($upstreamMath::ChannelsToRows($aligned, 640, $frames)) $frames 'predictor.module.shared'
    } else {
        $shared = Invoke-OfflineLstm $durationFeatures $t 'predictor.module.shared' -RepeatDurations $durations
    }
    $shared = $upstreamMath::RowsToChannels($shared, $frames, 512)
    if ($null -ne $script:OfflineTensorSink) { $script:OfflineTensorSink.Invoke('predictor.shared_channels', 'channel,frame', $frames, $shared) }
    & $endStage 'predictor.shared' $frames
    $curves = @{}
    foreach ($curve in 'F0', 'N') {
        $values = $shared; $curveFrames = $frames
        for ($block = 0; $block -lt 3; $block++) {
            $values = Invoke-OfflineDecoderBlock $values $curveFrames $style.Prosody "$curve.$block" -Upsample:($block -eq 1) -Module 'predictor.module.' -FrameRate $(if ($block -eq 2) { 80 } else { 40 })
            if ($block -eq 1) { $curveFrames *= 2 }
        }
        $curves[$curve] = Invoke-OfflineConv $values $curveFrames "$($curve)_proj" -Module 'predictor.module.'
        & $endStage "predictor.$curve" $curveFrames
    }
    if ($null -ne $SuppliedN) {
        if ($SuppliedN.Length -ne 2 * $frames) { throw 'SuppliedN needs two values per duration frame.' }
        $curves['N'] = $SuppliedN
    }
    }
    if ($null -ne $SuppliedFeatures) {
        if (-not $supplied) { throw 'Supplied features need the supplied prosody (-SuppliedDurations, -SuppliedF0, -SuppliedN).' }
        $sourceDraws = New-OfflineDraws ($curves.F0.Length * 300)
        $pcm = Invoke-OfflineGenerator $SuppliedFeatures $style.Acoustic $curves.F0 $sourceDraws.Uniform $sourceDraws.Harmonic $sourceDraws.Extra
        return [pscustomobject]@{ Phonemes = $Phonemes; Voice = $Voice; Seed = $Seed; Durations = $durations; F0 = $curves.F0; N = $curves.N
            Features = $SuppliedFeatures; Pcm = $pcm; Residuals = $(if ($null -ne $script:OfflineResidualTrace) { $script:OfflineResidualTrace.ToArray() }) }
    }
    $encoderWatch = [Diagnostics.Stopwatch]::StartNew()
    if ($null -eq $script:OfflineTextEncoder) {
        Import-Module (Join-Path $root 'tools/Kokoro.TextEncoder.psm1')
        $script:OfflineTextEncoder = (Initialize-KokoroTextEncoder -CheckpointPath $modelPath).Engine
    }
    if ($Convolution -eq 'Direct') {
        for ($layer = 0; $layer -lt 3; $layer++) {
            $encoderPrefix = "text_encoder.module.cnn.$layer.0"
            if (-not $convolutionCache.ContainsKey($encoderPrefix)) {
                $encoderWeights = [float[]]::new(1310720); $encoderBias = [float[]]::new(512)
                [Array]::Copy($script:OfflineTextEncoder.ConvWeights, $layer * 1310720, $encoderWeights, 0, 1310720)
                [Array]::Copy($script:OfflineTextEncoder.ConvBias, $layer * 512, $encoderBias, 0, 512)
                $convolutionCache.Add($encoderPrefix, [pscustomobject]@{ Weights = $encoderWeights; Bias = $encoderBias; InputChannels = 512; OutputChannels = 512; Kernel = 5; Packed = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal) })
            }
        }
        $script:OfflineTextEncoder.Convolution = [Func[float[],int,int,float[]]]{
            param([float[]] $Values, [int] $FrameCount, [int] $LayerIndex)
            return , (Invoke-OfflineConv $Values $FrameCount "cnn.$LayerIndex.0" -Padding 2 -Module 'text_encoder.module.')
        }
    } else { $script:OfflineTextEncoder.Convolution = $null }
    $script:OfflineTextEncoder.Observation = $script:OfflineTensorSink
    try {
        $textEncoding = if ($textHit) { , ([float[]]$prepared.TextEncoding.Clone()) } else { , ($script:OfflineTextEncoder.Run($tokenIds, $t)) }
    } finally { $script:OfflineTextEncoder.Observation = $null }
    if ($reuse -and -not $textHit) {
        $script:OfflineTextPreparation = [OfflineTextPreparation]@{
            TokenIds = [int[]]$tokenIds.Clone()
            Bert = [float[]]$bert.Clone()
            BertEncoder = [float[]]$durationInput.Clone()
            TextEncoding = [float[]]$textEncoding.Clone()
        }
        if($script:OfflineTextPreparations.Count -ge $TextPreparationCapacity){$script:OfflineTextPreparations.Clear()}
        $script:OfflineTextPreparations.Add([OfflineTokenSequence]::new($script:OfflineTextPreparation.TokenIds),$script:OfflineTextPreparation)
    }
    $profile.Add([pscustomobject]@{ Stage = 'text_encoder'; Kind = 'TextEncoderTotal'; Milliseconds = $encoderWatch.Elapsed.TotalMilliseconds; Frames = $t })
    # Aligned: the decoder's asr input, [channel][frame] at the duration frames. -SkipDecoder stops here.
    $aligned = $align.Invoke($textEncoding, $durations)
    if ($null -ne $script:OfflineTensorSink) { $script:OfflineTensorSink.Invoke('text_encoder.aligned', 'channel,frame', $frames, $aligned) }
    if ($SkipDecoder) {
        return [pscustomobject]@{ Phonemes = $Phonemes; Voice = $Voice; TokenIds = $tokenIds; Bert = $bert; BertEncoder = $durationInput; DurationFeatures = $durationFeatures; Durations = $durations; F0 = $curves.F0; N = $curves.N; TextEncoding = $textEncoding; Aligned = $aligned
            AcousticStyle = $style.Acoustic; ProsodyStyle = $style.Prosody }
    }
    $decoded = Invoke-OfflineDecoder $aligned $curves.F0 $curves.N $style.Acoustic -TokenDurations $durations -ObservationSink $DecoderObservationSink
    $pcm = $null
    if (-not $SkipGenerator) {
        $sourceDraws = New-OfflineDraws ($curves.F0.Length * 300)
        $pcm = Invoke-OfflineGenerator $decoded.Features $style.Acoustic $curves.F0 $sourceDraws.Uniform $sourceDraws.Harmonic $sourceDraws.Extra
    }
    [pscustomobject]@{ Phonemes = $Phonemes; Voice = $Voice; Seed = $Seed; TokenIds = $tokenIds; Bert = $bert; BertEncoder = $durationInput; DurationFeatures = $durationFeatures
        Durations = $durations; F0 = $curves.F0; N = $curves.N; TextEncoding = $textEncoding; Aligned = $aligned
        AcousticStyle = $style.Acoustic; ProsodyStyle = $style.Prosody; Features = $decoded.Features; Pcm = $pcm }
    } finally { $script:OfflineObservationSink=$previousObservationSink; $script:OfflineTensorSink=$previousTensorSink }
}
$script:OfflineTextEncoder = $null
function Write-OfflineArray([string] $DestinationPath, [Array] $ArrayValues) {
    $raw = [byte[]]::new([Buffer]::ByteLength($ArrayValues)); [Buffer]::BlockCopy($ArrayValues, 0, $raw, 0, $raw.Length)
    [IO.File]::WriteAllBytes($DestinationPath, $raw)
}
function Read-OfflineArray([string] $SourcePath, [type] $ElementType, [int] $ElementCount) {
    $raw = [IO.File]::ReadAllBytes($SourcePath); $values = [Array]::CreateInstance($ElementType, $ElementCount)
    if ($raw.Length -ne [Buffer]::ByteLength($values)) { throw "Native array length mismatch: $SourcePath" }
    [Buffer]::BlockCopy($raw, 0, $values, 0, $raw.Length); return , $values
}
function Invoke-OfflineBankSelection {
    # mine.ps1 was authored for PowerShell's default non-strict indexing:
    # its third context character extends beyond the terminal padding. Keep
    # that existing script's execution semantics without changing its source.
    Set-StrictMode -Off
    $selectionDirectory = Join-Path $output 'selection'
    if ($null -ne $SelectedUnits) { $selectionDirectory = Join-Path $output ('selection-reader-' + [Guid]::NewGuid().ToString('N')) }
    [void][IO.Directory]::CreateDirectory($selectionDirectory)
    $heldoutSource = Join-Path $InputRepository 'build/unit-bank/scripts/heldout.json'; $heldoutCopy = Join-Path $selectionDirectory 'heldout.json'
    if ([IO.File]::Exists($heldoutCopy)) {
        if ((Get-FileHash -LiteralPath $heldoutCopy).Hash -cne (Get-FileHash -LiteralPath $heldoutSource).Hash) { throw 'Held-out copy differs from preserved input.' }
    } else { [IO.File]::Copy($heldoutSource, $heldoutCopy, $false) }
    $savedWeights = $env:KOKORO_TARGETW
    try {
        $env:KOKORO_TARGETW = '4,1,0.5,4,8,2'
        # Existing trusted selector owns its preserved JSON boundary. Retain its
        # in-process objects; this experiment neither parses nor produces JSON.
        $requestedSizes = [int[]]@(1000000)
        if ($null -ne $SelectedUnits) { $requestedSizes = [int[]]::new(0) }
        if(-not $env:KOKORO_NOTES){throw 'Set KOKORO_NOTES to the project notes folder (Invoke-PowerMLDevelopment.ps1 sets it).'}
        . (Join-Path $env:KOKORO_NOTES 'reference/unit-bank/mine.ps1') -Dir $selectionDirectory -Sizes $requestedSizes -K 40 | Out-Host
        $selection = $SelectedUnits
        if ($null -eq $selection) {
            $selection = $results["$sent"]
            $selection | Export-Clixml -LiteralPath (Join-Path $output 'selection.clixml')
        }
        if ($selection['sentences'] -ne $order.Count -or $selection['picks'].Count -ne 9) { throw 'Saved selection does not cover the full bank and nine targets.' }
        return [pscustomobject]@{ Picks = $selection['picks']; Order = $order; ReadNpy = (Get-Command Read-Npy).ScriptBlock; BankSentences = $selection['sentences']; BankUnits = $selection['units'] }
    } finally { $env:KOKORO_TARGETW = $savedWeights }
}
function Read-OfflineBankArray([IO.Compression.ZipArchive] $Archive, [string] $ArrayName, [string] $ExpectedType, [type] $ElementType) {
    $npy = & $bankSelection.ReadNpy $Archive $ArrayName
    if ($npy.Type -cne $ExpectedType) { throw "Unexpected bank dtype: $ArrayName" }
    $width = [int]$ExpectedType.Substring(2)
    if (($npy.Bytes.Length - $npy.Offset) % $width -ne 0) { throw 'Truncated bank array.' }
    $values = [Array]::CreateInstance($ElementType, [int](($npy.Bytes.Length - $npy.Offset) / $width))
    [Buffer]::BlockCopy($npy.Bytes, $npy.Offset, $values, 0, [Buffer]::ByteLength($values)); return , $values
}
function Invoke-OfflineJoinExperiment {
    if (@(Get-ChildItem -LiteralPath $output -Filter '*.wav' -File).Count -and $DonorRecords.Count -eq 0) { throw 'Existing WAVs require their recorded donor inputs.' }
    # KOKORO_MEASURE_AUDIO_REPOSITORY names a checkout of the pinned MeasureAudio commit.
    $measurementRoot = $env:KOKORO_MEASURE_AUDIO_REPOSITORY
    if (-not $measurementRoot) { throw 'Set KOKORO_MEASURE_AUDIO_REPOSITORY to a checkout of MeasureAudio commit 93a6d82.' }
    if ((& git -C $measurementRoot rev-parse HEAD) -cne '93a6d8220ed20734b0f5a943ef95b03c922d5be1') { throw 'MeasureAudio revision differs from requested commit.' }
    $experimentType = $assembly.GetType('OfflineExperimentMath', $true)
    $bankDurations = $experimentType.GetMethod('Durations').CreateDelegate([Func[short[],int,int,int[]]])
    $offsets = $experimentType.GetMethod('Offsets').CreateDelegate([Func[int[],int[]]])
    $encoderSlice = $experimentType.GetMethod('EncoderSlice').CreateDelegate([Func[short[],float[],int,int,int,float[]]])
    $halfSlice = $experimentType.GetMethod('HalfSlice').CreateDelegate([Func[ushort[],int,int,float[]]])
    $copyFrames = $experimentType.GetMethod('CopyFrames').CreateDelegate([Action[float[],int,int,int,float[],int,int]])
    $addMoments = $experimentType.GetMethod('AddTokenMoments').CreateDelegate([Action[double[],int,int,int,double[]]])
    $finishMoments = $experimentType.GetMethod('FinishMoments').CreateDelegate([Func[double[],int,double[]]])
    $addLive = $experimentType.GetMethod('AddLiveLevels').CreateDelegate([Action[double[],double[]]])
    $averageLevels = $experimentType.GetMethod('AverageLevels').CreateDelegate([Func[double[],int,double[]]])
    $levelErrors = $experimentType.GetMethod('LevelErrors').CreateDelegate([Func[double[],double[],int,double[]]])
    $windows = $experimentType.GetMethod('Windows').CreateDelegate([Func[int[],int,float[]]])
    $addWindow = $experimentType.GetMethod('AddWindowedUnit').CreateDelegate([Action[float[],int,int,int,float[],float[],int]])
    $joinMetrics = $experimentType.GetMethod('JoinMetrics').CreateDelegate([Func[float[],int[],double[]]])
    # Verify half conversion against the existing runtime on all 65,536 encodings
    # that represent finite half values; this is data-format admission, not fitting.
    $halfCodes = [ushort[]]::new(63488); $at = 0
    for ($code = 0; $code -lt 65536; $code++) { if (($code -band 31744) -ne 31744) { $halfCodes[$at] = [ushort]$code; $at++ } }
    $halfValues = $halfSlice.Invoke($halfCodes, 0, $halfCodes.Length)
    for ($at = 0; $at -lt $halfCodes.Length; $at++) {
        $expectedHalf = [float][BitConverter]::ToHalf([BitConverter]::GetBytes($halfCodes[$at]), 0)
        if ([BitConverter]::SingleToInt32Bits($expectedHalf) -ne [BitConverter]::SingleToInt32Bits($halfValues[$at])) { throw 'Half decoding admission failed.' }
    }
    $bankSelection = Invoke-OfflineBankSelection
    if ($bankSelection.Picks.Count -ne 9) { throw 'Expected nine held-out selections.' }
    $donorIds = [Collections.Generic.SortedSet[int]]::new()
    foreach ($pick in $bankSelection.Picks) { foreach ($unit in $pick.path) { [void]$donorIds.Add([int]$unit.s) } }
    $voicePath = Join-Path $InputRepository 'build/inputs/kokoro/f3ff3571791e39611d31c381e3a41a3af07b4987/voices/af_heart.pt'
    if ((Get-FileHash -LiteralPath $voicePath).Hash -cne '0AB5709B8FFAB19BFD849CD11D98F75B60AF7733253AD0D67B12382A102CB4FF') { throw 'Voice integrity mismatch.' }
    $voiceArchive = & $reader.ReadTensor $voicePath '0AB5709B8FFAB19BFD849CD11D98F75B60AF7733253AD0D67B12382A102CB4FF'; $rowBytes = & $reader.TensorRow $voiceArchive 25
    $fixedStyle = [float[]]::new(128); [Buffer]::BlockCopy($rowBytes, 0, $fixedStyle, 0, 512)
    $donors = [Collections.Generic.Dictionary[int,OfflineDonor]]::new()
    $prepared = [Collections.Generic.Dictionary[int,object]]::new()
    foreach ($recordedDonor in $DonorRecords) { $prepared.Add([int]$recordedDonor.Sentence, $recordedDonor) }
    if ($prepared.Count -ne 0 -and $prepared.Count -ne $donorIds.Count) { throw 'Prepared donor set does not cover the selected units.' }
    $donorDirectory = Join-Path $output 'donors'; [void][IO.Directory]::CreateDirectory($donorDirectory)
    $donorResults = [Collections.Generic.List[object]]::new(); $lastChunk = -1; $arrays = $null
    foreach ($sourceId in $donorIds) {
        $chunk = [int][Math]::Floor($sourceId / 1000.0)
        if ($chunk -ne $lastChunk) {
            $chunkPath = Join-Path $InputRepository ('build/unit-bank/chunk-{0:D4}.npz' -f $chunk)
            $zip = [IO.Compression.ZipFile]::OpenRead($chunkPath)
            try {
                $arrays = [pscustomobject]@{
                    Tokens = Read-OfflineBankArray $zip 't_en' '<i2' ([short]); Scales = Read-OfflineBankArray $zip 'scale' '<f4' ([float])
                    Durations = Read-OfflineBankArray $zip 'dur' '<i2' ([short]); F0 = Read-OfflineBankArray $zip 'f0' '<f2' ([ushort]); N = Read-OfflineBankArray $zip 'n' '<f2' ([ushort])
                    TokenOffsets = Read-OfflineBankArray $zip 'tok_off' '<i8' ([long]); FrameOffsets = Read-OfflineBankArray $zip 'frm_off' '<i8' ([long])
                }
            } finally { $zip.Dispose() }
            $lastChunk = $chunk
        }
        $localId = $sourceId % 1000; $tokenFirst = [int]$arrays.TokenOffsets[$localId]; $tokenCount = [int]($arrays.TokenOffsets[$localId + 1] - $tokenFirst)
        $frameFirst = [int]$arrays.FrameOffsets[$localId]; $frameCount = [int]($arrays.FrameOffsets[$localId + 1] - $frameFirst)
        $donor = [OfflineDonor]::new(); $donor.Sentence = $sourceId; $donor.Text = $bankSelection.Order[$sourceId].text
        $donor.Durations = $bankDurations.Invoke($arrays.Durations, $tokenFirst, $tokenCount); $donor.Offsets = $offsets.Invoke($donor.Durations)
        if ($donor.Offsets[$tokenCount] -ne $frameCount) { throw 'Bank duration/frame offset mismatch.' }
        $donor.TextEncoder = $encoderSlice.Invoke($arrays.Tokens, $arrays.Scales, $arrays.Durations.Length, $tokenFirst, $tokenCount)
        $donor.F0 = $halfSlice.Invoke($arrays.F0, 2 * $frameFirst, 2 * $frameCount); $donor.N = $halfSlice.Invoke($arrays.N, 2 * $frameFirst, 2 * $frameCount)
        if ($prepared.Count -gt 0) {
            $savedDonor = $prepared[$sourceId]
            if ($savedDonor.SourceChunkSHA256 -cne (Get-FileHash -LiteralPath $chunkPath).Hash -or $savedDonor.Frames -ne $donor.F0.Length -or
                -not [Linq.Enumerable]::SequenceEqual[int]([int[]]$savedDonor.Durations,$donor.Durations)) { throw 'Prepared donor provenance/shape mismatch.' }
            $donor.Decoded = [OfflineDecoderResult]::new(); $donor.Decoded.Features = Read-OfflineArray (Join-Path $donorDirectory "$sourceId-decoder.f32") ([float]) (512 * $donor.F0.Length)
            $restoredSites = [Collections.Generic.List[OfflineLevelRecord]]::new()
            foreach ($savedSite in $savedDonor.Sites) {
                if ($savedSite.Name -cnotmatch '^(encode|decode\.[0-3])\.norm[12]$') { throw 'Invalid prepared site name.' }
                $site = [OfflineLevelRecord]::new(); $site.Name = $savedSite.Name; $site.Channels = $savedSite.Channels; $site.Frames = $savedSite.Frames; $site.TokenFrames = [int[]]$savedSite.TokenFrames
                $site.Statistics = Read-OfflineArray (Join-Path $donorDirectory ("$sourceId-" + $site.Name + '-moments.f64')) ([double]) (2 * $site.Channels * ($tokenCount + 1))
                $restoredSites.Add($site)
            }
            if ($restoredSites.Count -ne 10) { throw 'Incomplete prepared normalization sites.' }
            $donor.Decoded.Levels = $restoredSites.ToArray(); $donor.DecoderMs = $savedDonor.DecoderMs
            $donors.Add($sourceId,$donor); $donorResults.Add($savedDonor); continue
        }
        $donorAsr = $align.Invoke($donor.TextEncoder, $donor.Durations); $profile.Clear(); $donorWatch = [Diagnostics.Stopwatch]::StartNew()
        $donor.Decoded = Invoke-OfflineDecoder $donorAsr $donor.F0 $donor.N $fixedStyle -TokenDurations $donor.Durations
        $donorWatch.Stop(); $donor.DecoderMs = $donorWatch.Elapsed.TotalMilliseconds
        Write-OfflineArray (Join-Path $donorDirectory "$sourceId-decoder.f32") $donor.Decoded.Features
        $originalEncoder = [short[]]::new(512 * $tokenCount)
        for ($channel = 0; $channel -lt 512; $channel++) { [Array]::Copy($arrays.Tokens, $channel * $arrays.Durations.Length + $tokenFirst, $originalEncoder, $channel * $tokenCount, $tokenCount) }
        Write-OfflineArray (Join-Path $donorDirectory "$sourceId-t_en.i16") $originalEncoder
        foreach ($site in $donor.Decoded.Levels) { Write-OfflineArray (Join-Path $donorDirectory ("$sourceId-" + $site.Name + '-moments.f64')) $site.Statistics }
        $donorResults.Add([pscustomobject]@{ Sentence = $sourceId; Text = $donor.Text; Tokens = $tokenCount; Frames = 2 * $frameCount; Durations = $donor.Durations; DecoderMs = $donor.DecoderMs; Sites = @($donor.Decoded.Levels | Select-Object Name, Channels, Frames, TokenFrames); SourceChunkSHA256 = (Get-FileHash -LiteralPath $chunkPath).Hash })
        $donors.Add($sourceId, $donor); $donorResults.ToArray() | Export-Clixml -LiteralPath (Join-Path $output 'donors.clixml')
        Write-Host ('donor {0}: {1} tokens, {2} output frames, decoder {3:F3} ms ({4}/{5})' -f $sourceId,$tokenCount,(2*$frameCount),$donor.DecoderMs,$donors.Count,$donorIds.Count)
    }
    $frozen = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $firstDonor = $donors[$donorIds.Min]
    foreach ($template in $firstDonor.Decoded.Levels) {
        $totals = [double[]]::new(2 * $template.Channels)
        foreach ($donor in $donors.Values) { $site = @($donor.Decoded.Levels | Where-Object Name -CEQ $template.Name)[0]; $addLive.Invoke($site.Statistics, $totals) }
        $record = [OfflineLevelRecord]::new(); $record.Name = $template.Name; $record.Channels = $template.Channels; $record.Statistics = $averageLevels.Invoke($totals, $donors.Count)
        $frozen.Add($record.Name, $record)
    }
    $measurements = [Collections.Generic.List[object]]::new(); $levelsReport = [Collections.Generic.List[object]]::new(); $unitReport = [Collections.Generic.List[object]]::new()
    $targetIndex = 0
    foreach ($pick in $bankSelection.Picks) {
        $targetIndex++; $units = @($pick.path); $targetDurations = [int[]]::new($units.Count)
        for ($u = 0; $u -lt $units.Count; $u++) { $targetDurations[$u] = $donors[[int]$units[$u].s].Durations[[int]$units[$u].i] }
        $targetOffsets = $offsets.Invoke($targetDurations); $targetFrames = $targetOffsets[$units.Count]; $decoderFrames = 2 * $targetFrames
        $targetEncoder = [float[]]::new(512 * $units.Count); $targetF0 = [float[]]::new($decoderFrames); $targetN = [float[]]::new($decoderFrames)
        $rawFeatures = [float[]]::new(512 * $decoderFrames); $outputOffsets = $scaleFrames.Invoke($targetOffsets, 2)
        $joinSamples = [int[]]::new($units.Count - 1)
        for ($u = 0; $u -lt $units.Count; $u++) {
            $donor = $donors[[int]$units[$u].s]; $token = [int]$units[$u].i; $sourceFirst = 2 * $donor.Offsets[$token]; $length = 2 * $targetDurations[$u]; $destinationFirst = 2 * $targetOffsets[$u]
            $copyFrames.Invoke($donor.TextEncoder, $donor.Durations.Length, $token, 1, $targetEncoder, $units.Count, $u)
            [Array]::Copy($donor.F0, $sourceFirst, $targetF0, $destinationFirst, $length); [Array]::Copy($donor.N, $sourceFirst, $targetN, $destinationFirst, $length)
            $copyFrames.Invoke($donor.Decoded.Features, $donor.F0.Length, $sourceFirst, $length, $rawFeatures, $decoderFrames, $destinationFirst)
            if ($u -gt 0) { $joinSamples[$u - 1] = $destinationFirst * 300 }
            $unitReport.Add([pscustomobject]@{ Target = $targetIndex; TargetToken = $u; Donor = $donor.Sentence; DonorText = $donor.Text; TokenFirst = $token; TokenEndExclusive = $token + 1; FrameFirst = $sourceFirst; FrameEndExclusive = $sourceFirst + $length; TargetFrameFirst = $destinationFirst })
        }
        $unitReport.ToArray() | Export-Clixml -LiteralPath (Join-Path $output 'selected-units.clixml')
        $targetAsr = $align.Invoke($targetEncoder, $targetDurations); $profile.Clear(); $targetWatch = [Diagnostics.Stopwatch]::StartNew()
        $planned = Invoke-OfflineDecoder $targetAsr $targetF0 $targetN $fixedStyle -TokenDurations $targetDurations
        $targetWatch.Stop(); $plannedMs = $targetWatch.Elapsed.TotalMilliseconds
        $composed = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
        foreach ($template in $planned.Levels) {
            $totals = [double[]]::new(2 * $template.Channels)
            for ($u = 0; $u -lt $units.Count; $u++) {
                $donor = $donors[[int]$units[$u].s]; $site = @($donor.Decoded.Levels | Where-Object Name -CEQ $template.Name)[0]
                $addMoments.Invoke($site.Statistics, $site.Channels, $donor.Durations.Length, [int]$units[$u].i, $totals)
            }
            $record = [OfflineLevelRecord]::new(); $record.Name = $template.Name; $record.Channels = $template.Channels; $record.Frames = $template.Frames
            $record.Statistics = $finishMoments.Invoke($totals, $record.Frames); $composed.Add($record.Name, $record)
            $relative = $levelErrors.Invoke($record.Statistics, $template.Statistics, $record.Channels)
            $levelsReport.Add([pscustomobject]@{ Target = $targetIndex; Site = $record.Name; MeanMaxRelative = $relative[0]; MeanMedianRelative = $relative[1]; StdMaxRelative = $relative[2]; StdMedianRelative = $relative[3] })
        }
        $levelsReport.ToArray() | Export-Clixml -LiteralPath (Join-Path $output 'level-errors.clixml')
        $seededDraws = New-OfflineDraws ($decoderFrames * 300)
        foreach ($variant in @('A','B','C1','C2','C4','D','E')) {
            $features = $null; $decodeMs = [double]0; $featureSnr = [double]::NaN
            switch ($variant) {
                'A' { $features = $planned.Features; $decodeMs = $plannedMs }
                'B' { $features = $rawFeatures }
                { $_ -in @('C1','C2','C4') } {
                    $extension = [int]$variant.Substring(1); $weights = $windows.Invoke($outputOffsets, $extension); $features = [float[]]::new(512 * $decoderFrames)
                    for ($u = 0; $u -lt $units.Count; $u++) {
                        $donor = $donors[[int]$units[$u].s]; $token = [int]$units[$u].i
                        $addWindow.Invoke($donor.Decoded.Features, 2 * $donor.Offsets[$token], $outputOffsets[$u], $u, $weights, $features, $decoderFrames)
                    }
                }
                'D' {
                    $profile.Clear(); $targetWatch.Restart(); $banked = Invoke-OfflineDecoder $targetAsr $targetF0 $targetN $fixedStyle -TokenDurations $targetDurations -LevelMode Supplied -SuppliedLevels $composed
                    $targetWatch.Stop(); $decodeMs = $targetWatch.Elapsed.TotalMilliseconds; $features = $banked.Features
                    $featureSnr = $compare.Invoke($features, $planned.Features)[0]
                }
                'E' {
                    $profile.Clear(); $targetWatch.Restart(); $control = Invoke-OfflineDecoder $targetAsr $targetF0 $targetN $fixedStyle -TokenDurations $targetDurations -LevelMode Supplied -SuppliedLevels $frozen
                    $targetWatch.Stop(); $decodeMs = $targetWatch.Elapsed.TotalMilliseconds; $features = $control.Features
                    $featureSnr = $compare.Invoke($features, $planned.Features)[0]
                }
            }
            $profile.Clear(); $targetWatch.Restart(); $pcm = Invoke-OfflineGenerator $features $fixedStyle $targetF0 $seededDraws.Uniform $seededDraws.Harmonic $seededDraws.Extra
            $targetWatch.Stop(); $generatorMs = $targetWatch.Elapsed.TotalMilliseconds; $path = Join-Path $output ('{0:D2}-{1}.wav' -f $targetIndex,$variant)
            Write-OfflineWave $path $pcm
            $join = $joinMetrics.Invoke($pcm, $joinSamples)
            $measurements.Add([pscustomobject]@{ Sentence = $targetIndex; Text = $pick.text; Variant = $variant; Path = $path; IntegratedLufs = [double]::NaN; TruePeakDbtp = [double]::NaN; JoinMax = $join[0]; JoinMedian = $join[1]; WindowMedianDelta = $join[2]; DecoderOutputSnrDb = $featureSnr; DecoderMs = $decodeMs; GeneratorMs = $generatorMs; Frames = $decoderFrames; Seed = $Seed; VoiceRow = 25; SourceSHA256 = $sourceHash; AssemblySHA256 = $admission.SHA256 })
            $measurements.ToArray() | Export-Clixml -LiteralPath (Join-Path $output 'measurements.clixml')
            Write-Host ('sentence {0} {1}: join max/median {2:F3}/{3:F3}; generator {4:F3} ms; decoder-output SNR {5:F3} dB' -f $targetIndex,$variant,$join[0],$join[1],$generatorMs,$featureSnr)
        }
    }
    # The requested pinned MeasureAudio command admits folders. Batch all WAVs
    # after rendering, retaining its own implementation and avoiding its
    # single-FileInfo Count failure. Execute from its owning worktree.
    Push-Location -LiteralPath $measurementRoot
    try { $audioMeasurements = @(& ./Invoke-PowerMLDevelopment.ps1 MeasureAudio -Path $output) }
    finally { Pop-Location }
    if ($audioMeasurements.Count -ne $measurements.Count) { throw 'MeasureAudio did not return every variant.' }
    foreach ($render in $measurements) {
        $audio = @($audioMeasurements | Where-Object Path -CEQ $render.Path)
        if ($audio.Count -ne 1) { throw 'Missing/duplicate WAV measurement.' }
        $render.IntegratedLufs = $audio[0].IntegratedLufs; $render.TruePeakDbtp = $audio[0].TruePeakDbtp
    }
    $measurements.ToArray() | Export-Clixml -LiteralPath (Join-Path $output 'measurements.clixml')
    $tokenTotal = [long]0; foreach ($donor in $donors.Values) { $tokenTotal += $donor.Durations.Length }
    $decoderBytes = (Get-ChildItem $donorDirectory -Filter '*-decoder.f32' | Measure-Object Length -Sum).Sum
    $encoderBytes = (Get-ChildItem $donorDirectory -Filter '*-t_en.i16' | Measure-Object Length -Sum).Sum
    $momentBytes = (Get-ChildItem $donorDirectory -Filter '*-moments.f64' | Measure-Object Length -Sum).Sum
    [pscustomobject]@{ Donors = $donors.Count; Units = $tokenTotal; DecoderBytes = $decoderBytes; TextEncoderBytes = $encoderBytes; MomentBytes = $momentBytes; DecoderBytesPerUnit = $decoderBytes / $tokenTotal; TextEncoderBytesPerUnit = $encoderBytes / $tokenTotal } | Export-Clixml -LiteralPath (Join-Path $output 'store-size.clixml')
    return $measurements.ToArray()
}
if ($Mode -eq 'Library') { return }
if ($Mode -in 'ExcitationPair','RenderTiming') {
    if (!$Text -or !$DriverReceiptPath) { throw "$Mode requires Text and DriverReceiptPath." }
    $receipt = Import-PowerShellDataFile -LiteralPath $DriverReceiptPath
    $driver = Join-Path (Split-Path $DriverReceiptPath) ([IO.Path]::GetFileName($receipt.Output))
    if ((Get-FileHash -LiteralPath $driver).Hash -cne $receipt.AssemblySha256) { throw 'Driver receipt mismatch.' }
    $phonemize = [Reflection.Assembly]::LoadFrom((Resolve-Path $driver).Path).GetType('CoreDriver').GetMethod('Run').CreateDelegate([Func[string,object]])
    if ($Mode -eq 'RenderTiming') {
        for ($run = 0; $run -lt $Runs; $run++) {
            $profile.Clear()
            $total = [Diagnostics.Stopwatch]::StartNew()
            $phones = $phonemize.Invoke($Text)
            if (!$phones.Complete) { throw 'Incomplete pronunciation.' }
            $decoded = Invoke-OfflineSpeech -Phonemes $phones.KokoroPhones -Voice $Voice -Speed $Speed -SkipGenerator -RecomputeText
            $generator = [Diagnostics.Stopwatch]::StartNew()
            $sourceDraws = New-OfflineDraws ($decoded.F0.Length * 300)
            $pcm = Invoke-OfflineGenerator $decoded.Features $decoded.AcousticStyle $decoded.F0 $sourceDraws.Uniform $sourceDraws.Harmonic $sourceDraws.Extra
            $generator.Stop()
            $total.Stop()
            $duration = $pcm.Length / 24000.0
            if ($run -eq 0) {
                $referencePcm = $pcm
                Write-OfflineWave (Join-Path $output 'timed.wav') $pcm
            } elseif (![Linq.Enumerable]::SequenceEqual[float]($referencePcm,$pcm)) { throw 'Repeat render differs.' }
            $row = [pscustomobject]@{ Run=$run; AudioSeconds=$duration; Threads=$Threads; GeneratorSeconds=$generator.Elapsed.TotalSeconds; TotalSeconds=$total.Elapsed.TotalSeconds; GeneratorRTF=$generator.Elapsed.TotalSeconds/$duration; TotalRTF=$total.Elapsed.TotalSeconds/$duration }
            $row | Export-Csv -Append -LiteralPath (Join-Path $output 'render-times.csv')
            $row
        }
        return
    }
    $phones = $phonemize.Invoke($Text)
    if (!$phones.Complete) { throw 'Incomplete pronunciation.' }
    $decoded = Invoke-OfflineSpeech -Phonemes $phones.KokoroPhones -Voice $Voice -Speed $Speed -SkipGenerator
    if ($BenchmarkDraws) {
        $drawSampleCount = $decoded.F0.Length * 300
        $bench = foreach ($pair in 0..6) {
            foreach ($arm in 0,1) {
                $verify = ($pair + $arm) % 2 -eq 0
                $watch = [Diagnostics.Stopwatch]::StartNew()
                $result = New-OfflineDraws $drawSampleCount -VerifyRepeat:$verify
                $watch.Stop()
                if ($pair -gt 0) {
                    [pscustomobject]@{Pair=$pair; VerifyRepeat=$verify; Samples=$drawSampleCount; Milliseconds=$watch.Elapsed.TotalMilliseconds}
                }
            }
        }
        $bench | Export-Csv -NoTypeInformation -LiteralPath (Join-Path $output 'draw-times.csv')
    }
    $sourceDraws = New-OfflineDraws ($decoded.F0.Length * 300)
    if ($CompareStftAssembly) {
        $controlAssembly = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes((Resolve-Path $CompareStftAssembly).Path))
        $controlStft = $controlAssembly.GetType('OfflineRenderMath',$true).GetMethod('Stft').CreateDelegate([Func[float[],float[]]])
        $excitation = $harmonic.Invoke($decoded.F0,$sourceDraws.Uniform,$sourceDraws.Harmonic,$sourceDraws.Extra,(Read-OfflineWeight 'decoder.module.generator.m_source.l_linear.weight'),(Read-OfflineWeight 'decoder.module.generator.m_source.l_linear.bias'), $null)
        $timings = foreach ($pair in 0..8) {
            foreach ($arm in 0,1) {
                $candidate = ($arm + $pair) % 2 -eq 1
                $transform = if ($candidate) { $stft } else { $controlStft }
                $watch = [Diagnostics.Stopwatch]::StartNew()
                $spectrum = $transform.Invoke($excitation)
                $watch.Stop()
                if ($pair -eq 0 -and !$candidate) { $referenceSpectrum = $spectrum }
                if (![Linq.Enumerable]::SequenceEqual[float]($spectrum,$referenceSpectrum)) { throw 'Harmonic spectrum mismatch.' }
                if ($pair -gt 0) { [pscustomobject]@{Pair=$pair; Candidate=$candidate; Milliseconds=$watch.Elapsed.TotalMilliseconds} }
            }
        }
        $timings | Export-Csv -NoTypeInformation -LiteralPath (Join-Path $output 'stft-times.csv')
    }
    $candidateName = if ($VoicedNoiseGain -eq 0) { 'voiced-noise-off' } else { 'voiced-noise-scaled' }
    foreach ($variant in 'baseline',$candidateName) {
        if ($variant -eq $candidateName) {
            for ($tick = 0; $tick -lt $decoded.F0.Length; $tick++) {
                if ($decoded.F0[$tick] -gt 10) {
                    $start = $tick * 2700
                    if ($VoicedNoiseGain -eq 0) { [Array]::Clear($sourceDraws.Harmonic, $start, 2700) }
                    else {
                        for ($i = $start; $i -lt $start + 2700; $i++) {
                            $sourceDraws.Harmonic[$i] *= $VoicedNoiseGain
                        }
                    }
                }
            }
        }
        $pcm = Invoke-OfflineGenerator $decoded.Features $decoded.AcousticStyle $decoded.F0 $sourceDraws.Uniform $sourceDraws.Harmonic $sourceDraws.Extra
        Write-OfflineWave (Join-Path $output "$variant.wav") $pcm
    }
    [pscustomobject]@{Text=$Text; Phonemes=$phones.KokoroPhones; Voice=$Voice; Speed=$Speed; Seed=$Seed; Ticks=$decoded.F0.Length; DriverSHA256=$receipt.AssemblySha256; VoicedNoiseGain=$VoicedNoiseGain} |
        Export-Clixml -LiteralPath (Join-Path $output 'excitation-pair.clixml')
    return
}
if ($Mode -eq 'Join') { Invoke-OfflineJoinExperiment; return }
if ($Mode -eq 'Kernels') {
    $kernelCases = @(
        @{ Name = 'generator.ups.0'; Stride = 10; Padding = 5; Dilation = 1; Transpose = $true }
        @{ Name = 'generator.ups.1'; Stride = 6; Padding = 3; Dilation = 1; Transpose = $true }
        @{ Name = 'generator.resblocks.3.convs1.0'; Stride = 1; Padding = 1; Dilation = 1; Transpose = $false }
        @{ Name = 'generator.resblocks.3.convs1.0'; Stride = 1; Padding = 3; Dilation = 3; Transpose = $false }
    )
    $kernelResults = [Collections.Generic.List[object]]::new()
    foreach ($kernelCase in $kernelCases) {
      $definition = Get-OfflineConvolution $kernelCase.Name 1 $kernelCase.Transpose
      foreach ($frameCount in 1,7,17) {
        $values = [float[]]::new($definition.InputChannels * $frameCount)
        $randomValues = $draws.Invoke($Seed, $values.Length)
        [Array]::Copy($randomValues, 9, $values, 0, $values.Length)
        $callParameters = @{ InputValues = $values; Frames = $frameCount; Name = $kernelCase.Name; Stride = $kernelCase.Stride; Padding = $kernelCase.Padding; Dilation = $kernelCase.Dilation; Transpose = $kernelCase.Transpose; OutputPadding = 0 }
        if ($kernelCase.Transpose -and $frameCount -eq 7) { $callParameters.OutputPadding = 1 }
        $Convolution = 'Reference'; $expectedValues = Invoke-OfflineConv @callParameters
        $Convolution = 'Direct'; $actualValues = Invoke-OfflineConv @callParameters
        $metrics = $compare.Invoke($actualValues, $expectedValues)
        $exact = [Linq.Enumerable]::SequenceEqual[float]($actualValues, $expectedValues)
        $kernelResults.Add([pscustomobject]@{ Kernel = $kernelCase.Name; InputFrames = $frameCount; Dilation = $kernelCase.Dilation; OutputPadding = $callParameters.OutputPadding; Exact = $exact; SnrDb = $metrics[0]; MaxAbsError = $metrics[1]; SourceSHA256 = $sourceHash; AssemblySHA256 = $admission.SHA256 })
      }
    }
    $kernelResults.ToArray() | Export-Clixml -LiteralPath (Join-Path $output 'kernel-checks.clixml')
    if (@($kernelResults | Where-Object { -not $_.Exact }).Count -gt 0) { throw 'Packed convolution boundary check failed.' }
    $kernelResults.ToArray()
    return
}
if ($Mode -eq 'Speech') {
    $speechOutput = $output
    $speechRuns = 1
    if ($PSBoundParameters.ContainsKey('Runs')) { $speechRuns = $Runs }
    $speechResults = [Collections.Generic.List[object]]::new()
    for ($speechRun = 1; $speechRun -le $speechRuns; $speechRun++) {
    if ($speechRuns -gt 1) {
        $output = Join-Path $speechOutput ('run-{0:D2}' -f $speechRun)
        [void][IO.Directory]::CreateDirectory($output)
    }
    $speechWatch = [Diagnostics.Stopwatch]::StartNew()
    $driverDirectory = Join-Path $root 'build/phonemizer/english/driver/5DF96F16D24C38A03AFFE6E0DA9AD69062D51D6E930A3FFA044C97BBCF1261AE-library-dll'
    if (-not [IO.Directory]::Exists($driverDirectory)) { $driverDirectory = Join-Path $InputRepository ([IO.Path]::GetRelativePath($root, $driverDirectory)) }
    $driverPin = '0E42E746E5B076874CFD2BB1D79DC1BE694633901B39D12C8D393B46AFA6781B'
    if ($DriverReceiptPath) {
        $driverDirectory = Split-Path (Resolve-Path -LiteralPath $DriverReceiptPath).Path
        $driverReceipt = Import-PowerShellDataFile -LiteralPath $DriverReceiptPath
        $driverPin = $driverReceipt.AssemblySha256
    } else {
        $driverReceipt = Import-PowerShellDataFile (Join-Path $driverDirectory 'driver-receipt.psd1')
    }
    $driverPath = Join-Path $driverDirectory ([IO.Path]::GetFileName($driverReceipt.Output))
    if ($driverReceipt.AssemblySha256 -cne $driverPin -or (Get-FileHash -LiteralPath $driverPath).Hash -cne $driverPin) { throw 'Compiled English phonemizer integrity mismatch.' }
    $driverAssembly = [Reflection.Assembly]::LoadFrom($driverPath)
    $phonemize = $driverAssembly.GetType('CoreDriver', $true).GetMethod('Run').CreateDelegate([Func[string,object]])
    $pronunciation = $phonemize.Invoke($Text)
    if (-not $pronunciation.Complete -or -not $pronunciation.KokoroPhones) { throw 'Compiled phonemizer could not resolve Text.' }
    $phonemizerMs = $speechWatch.Elapsed.TotalMilliseconds
    $profile.Clear()
    $teacherWatch = [Diagnostics.Stopwatch]::StartNew()
    $speech = Invoke-OfflineSpeech -Phonemes $pronunciation.KokoroPhones -Voice $Voice -Speed $Speed
    $teacherWatch.Stop(); $speechWatch.Stop()
    $profile.ToArray() | Export-Clixml -LiteralPath (Join-Path $output 'speech-profile.clixml')
    Write-OfflineWave (Join-Path $output 'speech.wav') $speech.Pcm
    foreach ($boundary in 'TokenIds','Durations','Bert','DurationFeatures','F0','N','TextEncoding','Features','Pcm') {
        Write-OfflineArray (Join-Path $output ($boundary + '.bin')) $speech.$boundary
    }
    $result = [pscustomobject]@{
        Text = $Text; Phonemes = $speech.Phonemes; Voice = $Voice; Seed = $Seed; Speed = $Speed
        Tokens = $speech.TokenIds.Length; Samples = $speech.Pcm.Length; AudioSeconds = $speech.Pcm.Length / 24000.0
        Run = $speechRun; Convolution = $Convolution; Dense = $Dense; Threads = $Threads; ConvolutionTileFrames = $ConvolutionTileFrames; PhonemizerMs = $phonemizerMs; TeacherMs = $teacherWatch.Elapsed.TotalMilliseconds
        TextToPcmMs = $speechWatch.Elapsed.TotalMilliseconds
        RealTimeFactor = $speechWatch.Elapsed.TotalSeconds / ($speech.Pcm.Length / 24000.0)
        TimingScope = 'Host text-to-PCM including phonemizer, excluding teacher compilation and checkpoint loading'
        SourceSHA256 = $sourceHash; AssemblySHA256 = $admission.SHA256; DriverSHA256 = $driverPin
        TextEncoderSHA256 = (Get-FileHash -LiteralPath $script:OfflineTextEncoder.GetType().Assembly.Location).Hash
        PcmSHA256 = (Get-FileHash -LiteralPath (Join-Path $output 'Pcm.bin')).Hash
        Path = Join-Path $output 'speech.wav'; Comparison = @()
    }
    if ($CompareConvolution -or $ReferenceSpeechDirectory) {
        $candidateMethod = $Convolution
        if ($ReferenceSpeechDirectory) {
            $referenceDirectory = [IO.Path]::GetFullPath($ReferenceSpeechDirectory)
            $referenceReceipt = Import-Clixml -LiteralPath (Join-Path $referenceDirectory 'speech.clixml')
            if ($referenceReceipt.Phonemes -cne $speech.Phonemes -or $referenceReceipt.Voice -cne $Voice -or $referenceReceipt.Seed -ne $Seed -or $referenceReceipt.Speed -ne $Speed -or $referenceReceipt.DriverSHA256 -cne $driverPin) { throw 'Speech reference has different inputs.' }
            if ((Get-FileHash -LiteralPath (Join-Path $referenceDirectory 'Pcm.bin')).Hash -cne $referenceReceipt.PcmSHA256) { throw 'Recorded reference PCM integrity mismatch.' }
            $referenceSpeech = @{}
            foreach ($boundary in 'TokenIds','Durations','Bert','DurationFeatures','F0','N','TextEncoding','Features','Pcm') {
                $referenceSpeech[$boundary] = Read-OfflineArray (Join-Path $referenceDirectory ($boundary + '.bin')) $speech.$boundary.GetType().GetElementType() $speech.$boundary.Length
            }
            $comparisonMethod = 'Recorded'; $comparisonMs = $referenceReceipt.TeacherMs
        } else {
            $Convolution = if ($candidateMethod -eq 'Direct') { 'Reference' } else { 'Direct' }
            $profile.Clear(); $teacherWatch.Restart()
            $referenceSpeech = Invoke-OfflineSpeech -Phonemes $pronunciation.KokoroPhones -Voice $Voice -Speed $Speed
            $teacherWatch.Stop()
            $profile.ToArray() | Export-Clixml -LiteralPath (Join-Path $output 'comparison-profile.clixml')
            $comparisonMethod = $Convolution; $comparisonMs = $teacherWatch.Elapsed.TotalMilliseconds
        }
        $comparisons = foreach ($boundary in 'TokenIds','Durations','Bert','DurationFeatures','F0','N','TextEncoding','Features','Pcm') {
            $candidateValues = $speech.$boundary; $referenceValues = $referenceSpeech.$boundary
            $referenceBytes = [byte[]]::new([Buffer]::ByteLength($referenceValues))
            [Buffer]::BlockCopy($referenceValues, 0, $referenceBytes, 0, $referenceBytes.Length)
            $exact = [Linq.Enumerable]::SequenceEqual[byte](
                [IO.File]::ReadAllBytes((Join-Path $output ($boundary + '.bin'))),
                $referenceBytes)
            $metrics = if ($candidateValues.Length -eq $referenceValues.Length) { $compare.Invoke([float[]]$candidateValues, [float[]]$referenceValues) } else { [double[]]@([double]::NegativeInfinity, [double]::PositiveInfinity) }
            [pscustomobject]@{ Boundary = $boundary; BitExact = $exact; SnrDb = $metrics[0]; MaxAbsError = $metrics[1] }
        }
        $result.Comparison = [pscustomobject]@{ Method = $comparisonMethod; TeacherMs = $comparisonMs; Boundaries = @($comparisons) }
        $Convolution = $candidateMethod
    }
    $result | Export-Clixml -LiteralPath (Join-Path $output 'speech.clixml')
    if (($CompareConvolution -or $ReferenceSpeechDirectory) -and @($result.Comparison.Boundaries | Where-Object { -not $_.BitExact }).Count -gt 0) { throw 'Rewrite changed a teacher boundary; inspect speech.clixml.' }
    $speechResults.Add($result)
    Write-Host ('Speech run {0}: {1:F3} seconds, RTF {2:F3}, PCM {3}' -f $speechRun, ($result.TextToPcmMs / 1000), $result.RealTimeFactor, $result.PcmSHA256)
    }
    $output = $speechOutput
    $speechResults.ToArray() | Export-Clixml -LiteralPath (Join-Path $output 'speech-runs.clixml')
    return $speechResults.ToArray()
}
if ($Mode -eq 'FrontEnd') {
    # Stock captures (capture.json with phonemes, voice, style row and hashed tensors): ALBERT captures hold the token ids,
    # ALBERT output (bert_dur, token-major) and bert_encoder output (d_en, channel-major); decoder captures hold the
    # predictor's F0 and N (the F0_conv and N_conv inputs) and the aligned text encoding (the asr_res input).
    $boundaries = @(
        @{ Name = 'TokenIds'; Tensor = 'bert.input_ids'; Property = 'TokenIds'; ChannelMajor = 0 }
        @{ Name = 'Albert'; Tensor = 'bert_dur'; Property = 'Bert'; ChannelMajor = 0 }
        @{ Name = 'BertEncoder'; Tensor = 'd_en'; Property = 'BertEncoder'; ChannelMajor = 512 }
        @{ Name = 'F0'; Tensor = 'decoder.F0_conv.input.0'; Property = 'F0'; ChannelMajor = 0 }
        @{ Name = 'N'; Tensor = 'decoder.N_conv.input.0'; Property = 'N'; ChannelMajor = 0 }
        @{ Name = 'AlignedTextEncoding'; Tensor = 'decoder.asr_res.input.0'; Property = 'Aligned'; ChannelMajor = 0 })
    $captureDirectories = @(Get-ChildItem -LiteralPath (Join-Path $InputRepository 'build') -Directory -Filter 'stock-albert-capture-*') +
        @(Get-ChildItem -LiteralPath (Join-Path $InputRepository 'build') -Directory | Where-Object Name -in 'speak-stock-control-20261010', 'speak-typed-capture-check') +
        @(Get-ChildItem -LiteralPath (Join-Path $InputRepository 'build/capture-timing-passages') -Directory -Filter '*-decoder')
    $frontResults = [Collections.Generic.List[object]]::new(); $frontProfile = [Collections.Generic.List[object]]::new()
    if ($null -ne $script:OfflineAlbertFormat) { $script:OfflineAlbertFormat | Export-Clixml -LiteralPath (Join-Path $output 'albert-format.clixml') }
    foreach ($directory in $captureDirectories) {
        $capture = Get-Content -LiteralPath (Join-Path $directory.FullName 'capture.json') -Raw | ConvertFrom-Json -AsHashtable
        # A capture rendered from a supplied decoder input did not run stock's predictor: it is no front-end reference.
        $spec = Join-Path $directory.FullName 'capture-spec.json'
        if ([IO.File]::Exists($spec) -and (Get-Content -LiteralPath $spec -Raw | ConvertFrom-Json -AsHashtable).ContainsKey('decoderInput')) { Write-Host "$($directory.Name): supplied decoder input, skipped"; continue }
        if ($capture.styleEntry -ne $capture.phonemes.Length - 1) { throw "$($directory.Name): style row $($capture.styleEntry) is not the phoneme count less one." }
        $watch = [Diagnostics.Stopwatch]::StartNew(); $profile.Clear()
        if ($null -ne $script:OfflineAlbertFormat) { $script:OfflineAlbertTrace = [Collections.Generic.List[float[]]]::new() }
        $speech = Invoke-OfflineSpeech -Phonemes $capture.phonemes -Voice $capture.voice -Speed $capture.speed -SkipDecoder
        $hostMs = $watch.Elapsed.TotalMilliseconds
        $frontProfile.AddRange([object[]]@($profile | ForEach-Object { [pscustomobject]@{ Capture = $directory.Name; Phonemes = $capture.phonemes.Length; Stage = $_.Stage; Kind = $_.Kind; Milliseconds = [Math]::Round($_.Milliseconds, 2); Frames = $_.Frames } }))
        $frontProfile.ToArray() | Export-Clixml -LiteralPath (Join-Path $output 'frontend-profile.clixml')
        foreach ($boundary in $boundaries) {
            $tensor = $capture.tensors[$boundary.Tensor]
            if ($null -eq $tensor) { continue }
            if ($tensor.file -cnotmatch '^[A-Za-z0-9_.-]+\.(f32|i32)$') { throw 'Invalid capture tensor file.' }
            $path = Join-Path $directory.FullName $tensor.file
            if ((Get-FileHash -LiteralPath $path).Hash -cne $tensor.sha256) { throw "$($directory.Name): $($boundary.Tensor) integrity mismatch." }
            $raw = [IO.File]::ReadAllBytes($path)
            $expected = [float[]]::new($raw.Length / 4)
            if ($tensor.file.EndsWith('.i32')) { $ints = [int[]]::new($raw.Length / 4); [Buffer]::BlockCopy($raw, 0, $ints, 0, $raw.Length); for ($i = 0; $i -lt $ints.Length; $i++) { $expected[$i] = $ints[$i] } }
            else { [Buffer]::BlockCopy($raw, 0, $expected, 0, $raw.Length) }
            $actual = [float[]]@($speech.($boundary.Property))
            if ($boundary.ChannelMajor) {
                # Token-major rows to the capture's [channel][token] layout.
                $tokens = $actual.Length / $boundary.ChannelMajor; $transposed = [float[]]::new($actual.Length)
                for ($token = 0; $token -lt $tokens; $token++) { for ($channel = 0; $channel -lt $boundary.ChannelMajor; $channel++) { $transposed[$channel * $tokens + $token] = $actual[$token * $boundary.ChannelMajor + $channel] } }
                $actual = $transposed
            }
            $metrics = if ($actual.Length -eq $expected.Length) { $compare.Invoke($actual, $expected) } else { [double[]]@([double]::NegativeInfinity, [double]::PositiveInfinity) }
            $frontResults.Add([pscustomobject]@{ PSTypeName = 'Kokoro.OfflineFrontEndBoundary'; Capture = $directory.Name; Phonemes = $capture.phonemes.Length
                Boundary = $boundary.Name; Values = $expected.Length; HostValues = $actual.Length; SnrDb = [Math]::Round($metrics[0], 2); MaxAbsError = $metrics[1]
                BeyondFloatNoise = ($actual.Length -ne $expected.Length -or $metrics[0] -lt 80); HostMs = [Math]::Round($hostMs); SourceSHA256 = $sourceHash })
        }
        # With a quantization format: the stream after each repeat against the capture's (token-major, as the port).
        if ($null -ne $script:OfflineAlbertTrace) {
            for ($repeat = 0; $repeat -lt $script:OfflineAlbertTrace.Count; $repeat++) {
                $tensor = $capture.tensors["bert.layer.$repeat.output"]; if ($null -eq $tensor) { continue }
                $path = Join-Path $directory.FullName $tensor.file
                if ((Get-FileHash -LiteralPath $path).Hash -cne $tensor.sha256) { throw "$($directory.Name): layer $repeat integrity mismatch." }
                $raw = [IO.File]::ReadAllBytes($path); $expected = [float[]]::new($raw.Length / 4); [Buffer]::BlockCopy($raw, 0, $expected, 0, $raw.Length)
                $metrics = $compare.Invoke($script:OfflineAlbertTrace[$repeat], $expected)
                $frontResults.Add([pscustomobject]@{ PSTypeName = 'Kokoro.OfflineFrontEndBoundary'; Capture = $directory.Name; Phonemes = $capture.phonemes.Length
                    Boundary = "Repeat.$repeat"; Values = $expected.Length; HostValues = $script:OfflineAlbertTrace[$repeat].Length; SnrDb = [Math]::Round($metrics[0], 2); MaxAbsError = $metrics[1]
                    BeyondFloatNoise = ($metrics[0] -lt 80); HostMs = [Math]::Round($hostMs); SourceSHA256 = $sourceHash })
            }
        }
        $frontResults.ToArray() | Export-Clixml -LiteralPath (Join-Path $output 'frontend.clixml')
        Write-Host ('{0}: {1} phonemes, {2:F0} ms' -f $directory.Name, $capture.phonemes.Length, $hostMs)
    }
    return $frontResults.ToArray()
}
$captures =Import-PowerShellDataFile (Join-Path $InputRepository 'build/score-capture-20261014/capture.psd1')
$gateResults = [Collections.Generic.List[object]]::new()
foreach ($case in $captures.Cases) {
    if ($CaseName -and $case.Name -cne $CaseName) { continue }
    if ($Mode -eq 'Nodes' -and $case.Name -cne 'dog') { continue }
    $durations = Read-OfflineReference $case 'durations'; $textEncoder = Read-OfflineReference $case 'text-encoder'
    $asr = $align.Invoke($textEncoder, $durations); $f0 = Read-OfflineReference $case 'f0'; $noise = Read-OfflineReference $case 'n'; $style = Read-OfflineReference $case 'acoustic'
    $draw0 = Read-OfflineReference $case 'draw0-rand'; $draw1 = Read-OfflineReference $case 'draw1-randn_like'; $draw2 = Read-OfflineReference $case 'draw2-randn_like'; $expectedPcm = Read-OfflineReference $case 'pcm'
    if ($Mode -eq 'Seeded') {
        $seededDraws = New-OfflineDraws ($f0.Length * 300) -VerifyRepeat
        $draw0 = $seededDraws.Uniform; $draw1 = $seededDraws.Harmonic; $draw2 = $seededDraws.Extra
    }
    if ($Mode -eq 'Levels') {
        $profile.Clear(); $live = Invoke-OfflineDecoder $asr $f0 $noise $style -TokenDurations $durations
        $profile.Clear(); $passed = Test-OfflineLevelReplay $live $asr $f0 $noise $style $durations
        $live.Levels | Export-Clixml -LiteralPath (Join-Path $output ($case.Name + '-exported-levels.clixml'))
        [pscustomobject]@{ Case = $case.Name; BitExactReplay = $passed; Sites = $live.Levels.Length } | Export-Clixml -LiteralPath (Join-Path $output ($case.Name + '-level-gate.clixml'))
        Write-Host ('PASS {0}: ten Live/Export sites, Supplied replay bit exact' -f $case.Name)
        continue
    }
    $runCount = $Runs; if ($Mode -eq 'Nodes') { $runCount = 1 }
    for ($run = 1; $run -le $runCount; $run++) {
        $profile.Clear(); $watch = [Diagnostics.Stopwatch]::StartNew()
        $decoded = Invoke-OfflineDecoder $asr $f0 $noise $style -TokenDurations $durations
        $decoderOutput = $decoded.Features; $watch.Stop(); $decoderMs = $watch.Elapsed.TotalMilliseconds
        if ($case.Name -ceq 'dog' -and $run -gt 1 -and $decoderMs -gt 10000) {
            $profile.ToArray() | Export-Clixml -LiteralPath (Join-Path $output 'dog-decoder-stop-profile.clixml')
            $profile | Format-Table Stage, Kind, Milliseconds, Frames -AutoSize | Out-Host
            throw 'STOP: warm dog decoder pass exceeded 10 seconds.'
        }
        $watch.Restart(); $pcm = Invoke-OfflineGenerator $decoderOutput $style $f0 $draw0 $draw1 $draw2; $watch.Stop(); $generatorMs = $watch.Elapsed.TotalMilliseconds
        Test-OfflineNode 'pcm' $pcm
        $metrics = $compare.Invoke($pcm, $expectedPcm)
        if ($Mode -eq 'Seeded') {
            $seededBytes = [byte[]]::new(4 * $pcm.Length); [Buffer]::BlockCopy($pcm, 0, $seededBytes, 0, $seededBytes.Length)
            [IO.File]::WriteAllBytes((Join-Path $output ($case.Name + '-seeded-pcm.f32')), $seededBytes)
            [pscustomobject]@{ Case = $case.Name; NoiseMode = 'Seeded'; Seed = $Seed; Samples = $pcm.Length; DecoderMs = $decoderMs; GeneratorMs = $generatorMs }
            continue
        }
        $gateResult = [pscustomobject]@{ Case = $case.Name; Run = $run; Samples = $pcm.Length; SnrDb = $metrics[0]; MaxAbsError = $metrics[1]; DecoderMs = $decoderMs; GeneratorMs = $generatorMs; AssemblySHA256 = $admission.SHA256; SourceSHA256 = $sourceHash; NoiseMode = 'Supplied'; Threads = $Threads }
        $gateResults.Add($gateResult); $gateResults.ToArray() | Export-Clixml -LiteralPath (Join-Path $output 'part1-gate.clixml')
        $profile.ToArray() | Export-Clixml -LiteralPath (Join-Path $output ($case.Name + '-run' + $run + '-profile.clixml'))
        Write-Host ('{0} run {1}: {2:F6} dB, max {3:G9}, decoder {4:F3} ms, generator {5:F3} ms' -f $case.Name,$run,$metrics[0],$metrics[1],$decoderMs,$generatorMs)
        if ($metrics[0] -lt 60 -and $Mode -ne 'Nodes') {
            $raw = [byte[]]::new(4 * $pcm.Length); [Buffer]::BlockCopy($pcm, 0, $raw, 0, $raw.Length); [IO.File]::WriteAllBytes((Join-Path $output ($case.Name + '-failed-pcm.f32')), $raw)
            throw 'STOP: supplied-noise PCM gate below 60 dB. Use Nodes to locate the first divergence against the supplied intermediates.'
        }
    }
}
$gateResults.ToArray()
