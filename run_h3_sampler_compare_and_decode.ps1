param(
    [string]$ProjectRoot = "C:\Users\Dmitriy\Desktop\mini-h3",
    [string]$PythonExe = "python",
    [switch]$NoExplorer
)

$ErrorActionPreference = "Stop"

function Write-Section([string]$Title) {
    Write-Host ""
    Write-Host ("=" * 78) -ForegroundColor DarkCyan
    Write-Host $Title -ForegroundColor Cyan
    Write-Host ("=" * 78) -ForegroundColor DarkCyan
}

function Invoke-PythonLogged {
    param(
        [Parameter(Mandatory = $true)][string]$ScriptPath,
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [Parameter(Mandatory = $true)][string]$LogPath,
        [Parameter(Mandatory = $true)][string]$Label
    )

    Write-Host ""
    Write-Host ("--- " + $Label + " ---") -ForegroundColor Yellow
    Write-Host ("Log: " + $LogPath) -ForegroundColor DarkGray

    # Tee-Object preserves live console output and writes a copy to the log.
    & $PythonExe $ScriptPath @Arguments 2>&1 | Tee-Object -FilePath $LogPath
    $nativeExitCode = $LASTEXITCODE

    if ($nativeExitCode -ne 0) {
        throw ("Python command failed with exit code {0}: {1}" -f $nativeExitCode, $ScriptPath)
    }
}

try {
    if (-not (Test-Path -LiteralPath $ProjectRoot -PathType Container)) {
        throw "Project folder does not exist: $ProjectRoot"
    }

    Set-Location -LiteralPath $ProjectRoot

    $samplerScript = Join-Path $ProjectRoot "scripts\sample_h3_sampler_compare.py"
    $decoderScript = Join-Path $ProjectRoot "scripts\decode_h3_sampled_latents.py"
    $checkpoint = Join-Path $ProjectRoot "outputs\h3_large_fresh_flow\large_8x1024_20261119_193405\h3_av_large_fresh.safetensors"

    foreach ($requiredFile in @($samplerScript, $decoderScript, $checkpoint)) {
        if (-not (Test-Path -LiteralPath $requiredFile -PathType Leaf)) {
            throw "Required file not found: $requiredFile"
        }
    }

    # Verify Python can start and report its version before launching the long run.
    & $PythonExe --version
    if ($LASTEXITCODE -ne 0) {
        throw "Could not start Python using '$PythonExe'. Check the Python installation or pass -PythonExe with its full path."
    }

    $timestamp = Get-Date -Format "yyyyMMdd_HHmmss_fff"
    $sessionRoot = Join-Path $ProjectRoot ("outputs\h3_sampler_full_compare_{0}" -f $timestamp)
    New-Item -ItemType Directory -Path $sessionRoot -Force | Out-Null

    Write-Section "MINI-H3 | SAMPLER COMPARISON + VIDEO/AUDIO DECODING"
    Write-Host ("Project:   " + $ProjectRoot)
    Write-Host ("Checkpoint:" + $checkpoint)
    Write-Host ("Output:    " + $sessionRoot)
    Write-Host "Samplers: Euler, Euler-velocity, RES Multistep, Heun"
    Write-Host "Shared seed: 2027 | Sigma points: 97 (96 intervals)"
    Write-Host "Each sampler will be decoded to video + audio, then the next one will start."

    # The comparison script creates one timestamped run directory inside sessionRoot.
    $samplerLog = Join-Path $sessionRoot "sampler_comparison.log"
    $samplerArgs = @(
        "--checkpoint", $checkpoint,
        "--seed", "2027",
        "--sigma-points", "97",
        "--video-shift", "12",
        "--audio-shift", "3",
        "--output-root", $sessionRoot,
        "--samplers", "euler", "euler_velocity", "res_multistep", "heun"
    )

    Invoke-PythonLogged -ScriptPath $samplerScript -Arguments $samplerArgs -LogPath $samplerLog -Label "1/2 - Run all four samplers"

    $runDir = Get-ChildItem -LiteralPath $sessionRoot -Directory |
        Where-Object { $_.Name -like "run_*" } |
        Sort-Object LastWriteTime -Descending |
        Select-Object -First 1

    if ($null -eq $runDir) {
        throw "Sampler script completed but its run_* output directory was not found under $sessionRoot"
    }

    Write-Section "2/2 - Decode each result into video and audio"

    $samplerNames = @("euler", "euler_velocity", "res_multistep", "heun")
    $decodeFailures = New-Object System.Collections.Generic.List[string]
    $summaryLines = New-Object System.Collections.Generic.List[string]
    $summaryLines.Add("Mini-H3 sampler comparison and decode")
    $summaryLines.Add("Checkpoint: $checkpoint")
    $summaryLines.Add("Run directory: $($runDir.FullName)")
    $summaryLines.Add("Seed: 2027; sigma points: 97; video shift: 12; audio shift: 3")
    $summaryLines.Add("")

    foreach ($samplerName in $samplerNames) {
        $samplerDir = Join-Path $runDir.FullName $samplerName
        $latentFile = Join-Path $samplerDir "generated_latents.safetensors"

        if (-not (Test-Path -LiteralPath $latentFile -PathType Leaf)) {
            $message = "[$samplerName] latent file is missing: $latentFile"
            Write-Host $message -ForegroundColor Red
            $decodeFailures.Add($message)
            $summaryLines.Add($message)
            continue
        }

        $decodeDir = Join-Path $sessionRoot ("decoded_{0}" -f $samplerName)
        New-Item -ItemType Directory -Path $decodeDir -Force | Out-Null
        $decodeLog = Join-Path $sessionRoot ("decode_{0}.log" -f $samplerName)

        try {
            Write-Host ""
            Write-Host ("Decoding {0} - video + audio" -f $samplerName) -ForegroundColor Green
            $decodeArgs = @(
                "--latents", $latentFile,
                "--output-dir", $decodeDir
            )
            Invoke-PythonLogged -ScriptPath $decoderScript -Arguments $decodeArgs -LogPath $decodeLog -Label ("Decode " + $samplerName)

            $mediaFiles = @(Get-ChildItem -LiteralPath $decodeDir -File -Recurse |
                Where-Object { $_.Extension -in @(".mp4", ".wav", ".m4v", ".mov") })

            if ($mediaFiles.Count -eq 0) {
                $message = "[$samplerName] decoder finished but no video/audio files were found in $decodeDir"
                Write-Host $message -ForegroundColor Red
                $decodeFailures.Add($message)
                $summaryLines.Add($message)
            }
            else {
                $summaryLines.Add("[$samplerName]")
                foreach ($mediaFile in $mediaFiles) {
                    $sizeMiB = [math]::Round($mediaFile.Length / 1MB, 2)
                    $line = "  {0} ({1} MiB)" -f $mediaFile.FullName, $sizeMiB
                    Write-Host $line -ForegroundColor Cyan
                    $summaryLines.Add($line)
                }
            }
        }
        catch {
            $message = "[$samplerName] decode failed: $($_.Exception.Message)"
            Write-Host $message -ForegroundColor Red
            $decodeFailures.Add($message)
            $summaryLines.Add($message)
            # Continue with the remaining samplers so one failure does not discard other results.
        }
    }

    $summaryLines.Add("")
    if ($decodeFailures.Count -eq 0) {
        $summaryLines.Add("STATUS: SUCCESS - all four sampler outputs decoded.")
    }
    else {
        $summaryLines.Add("STATUS: PARTIAL - one or more decodes failed.")
        foreach ($failure in $decodeFailures) { $summaryLines.Add("  $failure") }
    }

    $summaryPath = Join-Path $sessionRoot "RESULTS_SUMMARY.txt"
    $summaryLines | Set-Content -LiteralPath $summaryPath -Encoding UTF8

    Write-Section "RESULTS"
    Write-Host ("Sampler latents: " + $runDir.FullName)
    Write-Host ("Decoded videos/audio: " + $sessionRoot)
    Write-Host ("Summary: " + $summaryPath)

    if ($decodeFailures.Count -eq 0) {
        Write-Host "SUCCESS: all four samplers have decoded video/audio outputs." -ForegroundColor Green
    }
    else {
        Write-Host ("WARNING: {0} decode issue(s). See RESULTS_SUMMARY.txt and individual logs." -f $decodeFailures.Count) -ForegroundColor Yellow
    }

    if (-not $NoExplorer) {
        Start-Process explorer.exe -ArgumentList ('"' + $sessionRoot + '"')
    }

    if ($decodeFailures.Count -gt 0) { exit 2 }
    exit 0
}
catch {
    Write-Host ""
    Write-Host ("FAILED: " + $_.Exception.Message) -ForegroundColor Red
    Write-Host "See the console output and log files for details." -ForegroundColor Yellow
    exit 1
}
