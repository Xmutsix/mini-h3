param(
    [string]$ProjectRoot = (Split-Path -Parent $MyInvocation.MyCommand.Path),
    [string]$GeneratedLatents = "outputs\h3_sampler_full_compare_20261120_123752_272\run_20261120_123756\euler\generated_latents.safetensors"
)

$ErrorActionPreference = "Stop"
$ProjectRoot = [System.IO.Path]::GetFullPath($ProjectRoot)
$SourceCache = Join-Path $ProjectRoot "cache\h3_multimodal\sample_pov_multimodal.safetensors"
$GeneratedPath = Join-Path $ProjectRoot $GeneratedLatents
$InterpolationScript = Join-Path $ProjectRoot "scripts\interpolate_h3_video_latents.py"
$DecoderScript = Join-Path $ProjectRoot "scripts\decode_h3_sampled_latents.py"
$PythonCommand = Get-Command python -ErrorAction Stop
$PythonExe = $PythonCommand.Source
$RunName = "h3_latent_interpolation_$(Get-Date -Format 'yyyyMMdd_HHmmss')"
$RunDir = Join-Path $ProjectRoot "outputs\$RunName"
$BlendDir = Join-Path $RunDir "latents"
$AudioDir = Join-Path $RunDir "audio"
$FinalDir = Join-Path $RunDir "final_av"

function Quote-Argument([string]$Value) {
    $escaped = $Value -replace '(\\*)"', '$1$1\"'
    $escaped = $escaped -replace '(\\+)$', '$1$1'
    return '"' + $escaped + '"'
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
    $argumentLine = (($Arguments | ForEach-Object { Quote-Argument ([string]$_) }) -join " ")
    $process = Start-Process -FilePath $FilePath -ArgumentList $argumentLine `
        -WorkingDirectory $WorkingDirectory -NoNewWindow -Wait -PassThru `
        -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath
    if (Test-Path $stdoutPath) {
        Get-Content $stdoutPath | ForEach-Object { Write-Host $_ }
    }
    if (Test-Path $stderrPath) {
        $stderrLines = @(Get-Content $stderrPath)
        if ($stderrLines.Count -gt 0) {
            Write-Host "[stderr]" -ForegroundColor DarkYellow
            $stderrLines | ForEach-Object { Write-Host $_ -ForegroundColor DarkYellow }
        }
    }
    return [int]$process.ExitCode
}

function Find-OneFile {
    param([string]$Directory, [string]$Filter)
    $found = @(Get-ChildItem -Path $Directory -Filter $Filter -File -Recurse -ErrorAction SilentlyContinue)
    if ($found.Count -lt 1) {
        throw "No $Filter file was produced in $Directory"
    }
    if ($found.Count -gt 1) {
        $found = @($found | Sort-Object LastWriteTime -Descending)
        Write-Host "Multiple $Filter files found; using newest: $($found[0].FullName)" -ForegroundColor Yellow
    }
    return $found[0].FullName
}

try {
    Write-Host "=============================================================================="
    Write-Host "MINI-H3 | LATENT INTERPOLATION + VIDEO/AUDIO DECODING"
    Write-Host "=============================================================================="
    Write-Host "Project:          $ProjectRoot"
    Write-Host "Source cache:     $SourceCache"
    Write-Host "Generated latents:$GeneratedPath"
    Write-Host "Run directory:    $RunDir"
    Write-Host "Python:           $PythonExe"

    foreach ($required in @($SourceCache, $GeneratedPath, $InterpolationScript, $DecoderScript)) {
        if (-not (Test-Path $required -PathType Leaf)) { throw "Required file not found: $required" }
    }

    New-Item -ItemType Directory -Force -Path $RunDir, $BlendDir, $AudioDir, $FinalDir | Out-Null

    Write-Host "`n--- 1/3: Create seven interpolated latent variants ---" -ForegroundColor Cyan
    $interpLog = Join-Path $RunDir "interpolation"
    $interpArgs = @(
        $InterpolationScript,
        "--source-cache", $SourceCache,
        "--generated-latents", $GeneratedPath,
        "--output-dir", $BlendDir,
        "--alphas", "0", "0.05", "0.10", "0.25", "0.50", "0.75", "1.0"
    )
    $exitCode = Invoke-LoggedProcess -FilePath $PythonExe -Arguments $interpArgs -WorkingDirectory $ProjectRoot -LogPrefix $interpLog
    if ($exitCode -ne 0) { throw "Interpolation script failed with exit code $exitCode. See $interpLog.stderr.log" }

    Write-Host "`n--- 2/3: Decode generated audio once ---" -ForegroundColor Cyan
    $audioLog = Join-Path $RunDir "decode_audio"
    $audioArgs = @($DecoderScript, "--latents", $GeneratedPath, "--audio-only", "--output-dir", $AudioDir)
    $exitCode = Invoke-LoggedProcess -FilePath $PythonExe -Arguments $audioArgs -WorkingDirectory $ProjectRoot -LogPrefix $audioLog
    if ($exitCode -ne 0) { throw "Audio decode failed with exit code $exitCode. See $audioLog.stderr.log" }
    $audioPath = Find-OneFile -Directory $AudioDir -Filter "*.wav"
    Write-Host "Audio source: $audioPath"

    Write-Host "`n--- 3/3: Decode seven video variants and mux audio ---" -ForegroundColor Cyan
    $ffmpegCommand = Get-Command ffmpeg -ErrorAction Stop
    $ffmpegExe = $ffmpegCommand.Source
    $labels = @("a000", "a005", "a010", "a025", "a050", "a075", "a100")
    $successCount = 0
    $failureCount = 0
    $summary = New-Object System.Collections.Generic.List[string]

    foreach ($label in $labels) {
        $variantLatents = Join-Path $BlendDir "$label\generated_latents.safetensors"
        $videoDir = Join-Path $RunDir "decoded_$label"
        New-Item -ItemType Directory -Force -Path $videoDir | Out-Null
        Write-Host ("`n--- {0}: decode video ---" -f $label) -ForegroundColor Cyan
        try {
            $decodeLog = Join-Path $RunDir "decode_$label"
            $decodeArgs = @($DecoderScript, "--latents", $variantLatents, "--video-only", "--output-dir", $videoDir)
            $exitCode = Invoke-LoggedProcess -FilePath $PythonExe -Arguments $decodeArgs -WorkingDirectory $ProjectRoot -LogPrefix $decodeLog
            if ($exitCode -ne 0) { throw "Video decode exit code $exitCode" }
            $videoPath = Find-OneFile -Directory $videoDir -Filter "*.mp4"

            $finalPath = Join-Path $FinalDir ("h3_video_alpha_{0}.mp4" -f $label)
            $muxLog = Join-Path $RunDir "mux_$label"
            $muxArgs = @("-y", "-i", $videoPath, "-i", $audioPath, "-c:v", "copy", "-c:a", "aac", "-b:a", "192k", "-shortest", $finalPath)
            $exitCode = Invoke-LoggedProcess -FilePath $ffmpegExe -Arguments $muxArgs -WorkingDirectory $ProjectRoot -LogPrefix $muxLog
            if ($exitCode -ne 0 -or -not (Test-Path $finalPath -PathType Leaf)) { throw "FFmpeg mux failed with exit code $exitCode" }

            $sizeMiB = [math]::Round((Get-Item $finalPath).Length / 1MB, 2)
            $line = "OK | alpha=$label | $sizeMiB MiB | $finalPath"
            $summary.Add($line)
            Write-Host $line -ForegroundColor Green
            $successCount++
        }
        catch {
            $failureCount++
            $line = "FAILED | alpha=$label | $($_.Exception.Message)"
            $summary.Add($line)
            Write-Host $line -ForegroundColor Red
        }
    }

    $summaryPath = Join-Path $RunDir "RESULTS_SUMMARY.txt"
    $summary | Set-Content -Path $summaryPath -Encoding UTF8
    Write-Host "`n=============================================================================="
    Write-Host "COMPLETE: $successCount successful, $failureCount failed"
    Write-Host "Final videos: $FinalDir"
    Write-Host "Summary:      $summaryPath"
    Write-Host "=============================================================================="
    Start-Process explorer.exe -ArgumentList (Quote-Argument $FinalDir) | Out-Null
    if ($failureCount -gt 0) { exit 2 }
}
catch {
    Write-Host "`n[FAILED] $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "Run directory: $RunDir"
    exit 1
}
