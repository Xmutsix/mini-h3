param(
    [string]$ProjectRoot = (Split-Path -Parent $MyInvocation.MyCommand.Path),
    [string]$InterpolationDir = ""
)

# ASCII-only script for Windows PowerShell 5.1.
$ErrorActionPreference = "Continue"
$ProjectRoot = [System.IO.Path]::GetFullPath($ProjectRoot)
$Labels = @("a000", "a005", "a010", "a025", "a050", "a075", "a100")
$Python = (Get-Command python -ErrorAction Stop).Source
$FfmpegCommand = Get-Command ffmpeg -ErrorAction SilentlyContinue
$Ffmpeg = if ($FfmpegCommand) { $FfmpegCommand.Source } else { $null }
$DecoderScript = Join-Path $ProjectRoot "scripts\decode_h3_with_aitk_reference.py"
$AudioDecoderScript = Join-Path $ProjectRoot "scripts\decode_h3_sampled_latents.py"

function Quote-Arg([string]$Value) {
    $v = [string]$Value
    if ($v -match '[\s"]') {
        $v = $v -replace '(\\*)"', '$1$1\"'
        $v = $v -replace '(\\+)$', '$1$1'
        return '"' + $v + '"'
    }
    return $v
}

function Invoke-LoggedProcess {
    param(
        [string]$FilePath,
        [string[]]$Arguments,
        [string]$WorkingDirectory,
        [string]$LogPrefix
    )
    $stdoutPath = "$LogPrefix.stdout.log"
    $stderrPath = "$LogPrefix.stderr.log"
    Remove-Item $stdoutPath, $stderrPath -Force -ErrorAction SilentlyContinue
    $argumentLine = (($Arguments | ForEach-Object { Quote-Arg ([string]$_) }) -join " ")
    $process = Start-Process -FilePath $FilePath -ArgumentList $argumentLine `
        -WorkingDirectory $WorkingDirectory -NoNewWindow -Wait -PassThru `
        -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath
    if (Test-Path $stdoutPath) {
        Get-Content $stdoutPath | ForEach-Object { Write-Host $_ }
    }
    if (Test-Path $stderrPath) {
        $stderrLines = @(Get-Content $stderrPath)
        if ($stderrLines.Count -gt 0) {
            Write-Host "[stderr captured; see log if needed]" -ForegroundColor DarkYellow
            $stderrLines | ForEach-Object { Write-Host $_ -ForegroundColor DarkYellow }
        }
    }
    return [int]$process.ExitCode
}

function Find-LatestCompleteInterpolation([string]$OutputsRoot, [string[]]$Names) {
    $candidates = @(Get-ChildItem -Path $OutputsRoot -Directory -Filter "h3_latent_interpolation_*" -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending)
    foreach ($candidate in $candidates) {
        $ok = $true
        foreach ($name in $Names) {
            $file = Join-Path $candidate.FullName ("latents\{0}\generated_latents.safetensors" -f $name)
            if (-not (Test-Path $file -PathType Leaf)) { $ok = $false; break }
        }
        if ($ok) { return $candidate.FullName }
    }
    return $null
}

try {
    Write-Host "=============================================================================="
    Write-Host "MINI-H3 | DECODE INTERPOLATION VARIANTS WITH AI TOOLKIT REFERENCE VAE"
    Write-Host "=============================================================================="
    Write-Host "Project: $ProjectRoot"
    Write-Host "Python:  $Python"

    if (-not (Test-Path $DecoderScript -PathType Leaf)) {
        throw "AI Toolkit decoder not found: $DecoderScript"
    }
    if (-not (Test-Path $AudioDecoderScript -PathType Leaf)) {
        throw "Audio decoder not found: $AudioDecoderScript"
    }
    if (-not $Ffmpeg) {
        Write-Host "WARNING: ffmpeg not found. Silent MP4 files and one WAV will be kept separately." -ForegroundColor Yellow
    }

    if ([string]::IsNullOrWhiteSpace($InterpolationDir)) {
        $InterpolationDir = Find-LatestCompleteInterpolation -OutputsRoot (Join-Path $ProjectRoot "outputs") -Names $Labels
    } else {
        $InterpolationDir = [System.IO.Path]::GetFullPath((Join-Path $ProjectRoot $InterpolationDir))
    }
    if (-not $InterpolationDir -or -not (Test-Path $InterpolationDir -PathType Container)) {
        throw "Could not find a complete h3_latent_interpolation_* folder containing all seven variants. Pass -InterpolationDir explicitly."
    }

    foreach ($label in $Labels) {
        $variant = Join-Path $InterpolationDir ("latents\{0}\generated_latents.safetensors" -f $label)
        if (-not (Test-Path $variant -PathType Leaf)) { throw "Missing interpolation latent: $variant" }
    }

    $RunStamp = Get-Date -Format "yyyyMMdd_HHmmss"
    $ResultRoot = Join-Path $InterpolationDir ("aitk_reference_decode_{0}" -f $RunStamp)
    $AudioDir = Join-Path $ResultRoot "audio"
    $FinalDir = Join-Path $ResultRoot "final_av"
    New-Item -ItemType Directory -Force -Path $ResultRoot, $AudioDir, $FinalDir | Out-Null

    Write-Host "Interpolation folder: $InterpolationDir"
    Write-Host "Output folder:        $ResultRoot"
    Write-Host ""

    # Discover whether this version of the reference decoder accepts --output-dir.
    $helpPrefix = Join-Path $ResultRoot "aitk_decoder_help"
    $helpExit = Invoke-LoggedProcess -FilePath $Python -Arguments @($DecoderScript, "--help") `
        -WorkingDirectory $ProjectRoot -LogPrefix $helpPrefix
    $helpText = ""
    if (Test-Path "$helpPrefix.stdout.log") { $helpText += Get-Content "$helpPrefix.stdout.log" -Raw }
    if (Test-Path "$helpPrefix.stderr.log") { $helpText += Get-Content "$helpPrefix.stderr.log" -Raw }
    $supportsOutputDir = ($helpText -match "--output-dir")
    if ($supportsOutputDir) {
        Write-Host "Reference decoder supports --output-dir; outputs will be isolated per alpha." -ForegroundColor Green
    } else {
        Write-Host "Reference decoder has no --output-dir option; will archive its default outputs after each run." -ForegroundColor Yellow
    }

    # Decode the generated audio once. All seven videos will use this same track.
    Write-Host "=============================================================================="
    Write-Host "AUDIO | Decode generated H3 audio once"
    Write-Host "=============================================================================="
    $audioLatents = Join-Path $InterpolationDir "latents\a100\generated_latents.safetensors"
    $audioLog = Join-Path $ResultRoot "decode_audio"
    $audioArgs = @($AudioDecoderScript, "--latents", $audioLatents, "--audio-only", "--output-dir", $AudioDir)
    $audioExit = Invoke-LoggedProcess -FilePath $Python -Arguments $audioArgs `
        -WorkingDirectory $ProjectRoot -LogPrefix $audioLog
    if ($audioExit -ne 0) { throw "Audio decode failed with exit code $audioExit. See $audioLog.stderr.log" }
    $audioFiles = @(Get-ChildItem -Path $AudioDir -Filter "*.wav" -File -Recurse | Sort-Object LastWriteTime -Descending)
    if ($audioFiles.Count -lt 1) { throw "Audio decoder completed but no WAV was found in $AudioDir" }
    $AudioPath = $audioFiles[0].FullName
    Write-Host "Audio WAV: $AudioPath" -ForegroundColor Green

    $success = 0
    $failed = 0
    $summary = New-Object System.Collections.Generic.List[string]
    $DefaultDecoderOutput = Join-Path $ProjectRoot "outputs\h3_aitk_reference_decoder"

    Write-Host "=============================================================================="
    Write-Host "VIDEO | Decode all seven variants with the same AI Toolkit VAE"
    Write-Host "=============================================================================="

    foreach ($label in $Labels) {
        $variantLatents = Join-Path $InterpolationDir ("latents\{0}\generated_latents.safetensors" -f $label)
        $perVariantDir = Join-Path $ResultRoot $label
        New-Item -ItemType Directory -Force -Path $perVariantDir | Out-Null
        $decodeLog = Join-Path $ResultRoot ("decode_{0}" -f $label)
        $decodeArgs = @($DecoderScript, "--latent-file", $variantLatents)

        if ($supportsOutputDir) {
            $decodeArgs += @("--output-dir", $perVariantDir)
        } else {
            if (-not (Test-Path $DefaultDecoderOutput -PathType Container)) {
                New-Item -ItemType Directory -Force -Path $DefaultDecoderOutput | Out-Null
            }
        }

        Write-Host ("--- {0}: AI Toolkit reference decode ---" -f $label) -ForegroundColor Cyan
        $startUtc = [DateTime]::UtcNow
        $decodeExit = Invoke-LoggedProcess -FilePath $Python -Arguments $decodeArgs `
            -WorkingDirectory $ProjectRoot -LogPrefix $decodeLog
        if ($decodeExit -ne 0) {
            $failed++
            $summary.Add(("FAILED | {0} | decoder exit code {1} | log={2}" -f $label, $decodeExit, $decodeLog))
            Write-Host ("FAILED: {0} (exit={1})" -f $label, $decodeExit) -ForegroundColor Red
            continue
        }

        if (-not $supportsOutputDir) {
            if (-not (Test-Path $DefaultDecoderOutput -PathType Container)) {
                $failed++
                $summary.Add(("FAILED | {0} | default decoder output folder missing" -f $label))
                continue
            }
            $freshFiles = @(Get-ChildItem -Path $DefaultDecoderOutput -File -Recurse |
                Where-Object { $_.LastWriteTimeUtc -ge $startUtc.AddSeconds(-2) })
            foreach ($file in $freshFiles) {
                Copy-Item -LiteralPath $file.FullName -Destination $perVariantDir -Force
            }
        }

        $videoFiles = @(Get-ChildItem -Path $perVariantDir -Filter "*.mp4" -File -Recurse | Sort-Object LastWriteTime -Descending)
        if ($videoFiles.Count -lt 1) {
            $failed++
            $summary.Add(("FAILED | {0} | decoder succeeded but no MP4 found; inspect {1}" -f $label, $decodeLog))
            Write-Host ("FAILED: no MP4 found for {0}" -f $label) -ForegroundColor Red
            continue
        }
        $videoPath = $videoFiles[0].FullName

        if ($Ffmpeg) {
            $finalPath = Join-Path $FinalDir ("h3_video_alpha_{0}.mp4" -f $label)
            $muxLog = Join-Path $ResultRoot ("mux_{0}" -f $label)
            $muxArgs = @("-y", "-hide_banner", "-loglevel", "warning", "-i", $videoPath, "-i", $AudioPath,
                "-map", "0:v:0", "-map", "1:a:0", "-c:v", "copy", "-c:a", "aac", "-b:a", "192k",
                "-shortest", "-movflags", "+faststart", $finalPath)
            $muxExit = Invoke-LoggedProcess -FilePath $Ffmpeg -Arguments $muxArgs `
                -WorkingDirectory $ProjectRoot -LogPrefix $muxLog
            if ($muxExit -ne 0 -or -not (Test-Path $finalPath -PathType Leaf)) {
                $failed++
                $summary.Add(("FAILED | {0} | FFmpeg mux failed; silent video={1}" -f $label, $videoPath))
                Write-Host ("FAILED: mux failed for {0}; silent video preserved." -f $label) -ForegroundColor Red
                continue
            }
            $sizeMiB = [math]::Round((Get-Item $finalPath).Length / 1MB, 2)
            $summary.Add(("OK | {0} | {1} MiB | {2}" -f $label, $sizeMiB, $finalPath))
            Write-Host ("OK: {0} -> {1}" -f $label, $finalPath) -ForegroundColor Green
        } else {
            $summary.Add(("OK | {0} | silent video={1}; shared audio={2}" -f $label, $videoPath, $AudioPath))
            Write-Host ("OK: {0}; silent MP4 and shared WAV are available." -f $label) -ForegroundColor Green
        }
        $success++
    }

    $summaryPath = Join-Path $ResultRoot "RESULTS_SUMMARY.txt"
    $summary | Set-Content -Path $summaryPath -Encoding UTF8
    Write-Host "=============================================================================="
    Write-Host ("COMPLETE | successful={0} failed={1}" -f $success, $failed)
    Write-Host "AI Toolkit decoded variants: $ResultRoot"
    if ($Ffmpeg) { Write-Host "Final AV videos: $FinalDir" }
    Write-Host "Summary: $summaryPath"
    Write-Host "=============================================================================="
    Start-Process explorer.exe -ArgumentList (Quote-Arg $ResultRoot) | Out-Null
    if ($failed -gt 0) { exit 2 }
}
catch {
    Write-Host ("`n[FAILED] {0}" -f $_.Exception.Message) -ForegroundColor Red
    Write-Host "Project: $ProjectRoot"
    exit 1
}
