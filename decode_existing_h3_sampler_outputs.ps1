param(
    [string]$ProjectRoot = "C:\Users\Dmitriy\Desktop\mini-h3",
    [string]$RunDirectory = "outputs\h3_sampler_full_compare_20261120_123752_272\run_20261120_123756",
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

    # PyTorch writes a benign torch.distributed.elastic NOTE to native stderr
    # on Windows. Windows PowerShell 5.1 treats native stderr as ErrorRecords;
    # ErrorActionPreference=Stop would abort before Python actually finishes.
    $previousErrorActionPreference = $ErrorActionPreference
    $nativeExitCode = 9009
    try {
        $ErrorActionPreference = 'Continue'
        & $PythonExe $ScriptPath @Arguments 2>&1 | Tee-Object -FilePath $LogPath
        $nativeExitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }

    if ($nativeExitCode -ne 0) {
        throw ("Python command failed with exit code {0}: {1}. See log: {2}" -f $nativeExitCode, $ScriptPath, $LogPath)
    }
}

try {
    if (-not (Test-Path -LiteralPath $ProjectRoot -PathType Container)) {
        throw "Project folder does not exist: $ProjectRoot"
    }
    Set-Location -LiteralPath $ProjectRoot

    $runPath = if ([System.IO.Path]::IsPathRooted($RunDirectory)) { $RunDirectory } else { Join-Path $ProjectRoot $RunDirectory }
    if (-not (Test-Path -LiteralPath $runPath -PathType Container)) {
        throw "Sampler run directory does not exist: $runPath"
    }

    $decoderScript = Join-Path $ProjectRoot "scripts\decode_h3_sampled_latents.py"
    if (-not (Test-Path -LiteralPath $decoderScript -PathType Leaf)) {
        throw "Decoder script not found: $decoderScript"
    }

    & $PythonExe --version
    if ($LASTEXITCODE -ne 0) {
        throw "Could not start Python using '$PythonExe'."
    }

    $sessionRoot = Split-Path -Parent $runPath
    $samplerNames = @("euler", "euler_velocity", "res_multistep", "heun")
    $decodeFailures = New-Object System.Collections.Generic.List[string]
    $summaryLines = New-Object System.Collections.Generic.List[string]
    $summaryLines.Add("Mini-H3 existing sampler outputs decode")
    $summaryLines.Add("Run directory: $runPath")
    $summaryLines.Add("")

    Write-Section "MINI-H3 | DECODE EXISTING SAMPLER LATENTS"
    Write-Host ("Project: " + $ProjectRoot)
    Write-Host ("Sampler run: " + $runPath)
    Write-Host "No sampling will be repeated. Existing latents will be decoded to video + audio."

    foreach ($samplerName in $samplerNames) {
        $samplerDir = Join-Path $runPath $samplerName
        $latentFile = Join-Path $samplerDir "generated_latents.safetensors"
        if (-not (Test-Path -LiteralPath $latentFile -PathType Leaf)) {
            $message = ("[{0}] latent file missing: {1}" -f $samplerName, $latentFile)
            Write-Host $message -ForegroundColor Red
            $decodeFailures.Add($message)
            $summaryLines.Add($message)
            continue
        }

        $decodeDir = Join-Path $sessionRoot ("decoded_{0}" -f $samplerName)
        New-Item -ItemType Directory -Path $decodeDir -Force | Out-Null
        $decodeLog = Join-Path $sessionRoot ("decode_{0}_retry.log" -f $samplerName)
        Write-Host ""
        Write-Host ("Decoding " + $samplerName + " (existing latent file)") -ForegroundColor Green

        try {
            $decodeArgs = @("--latents", $latentFile, "--output-dir", $decodeDir)
            Invoke-PythonLogged -ScriptPath $decoderScript -Arguments $decodeArgs -LogPath $decodeLog -Label ("Decode " + $samplerName)

            $mediaFiles = @(Get-ChildItem -LiteralPath $decodeDir -File -Recurse |
                Where-Object { $_.Extension -in @(".mp4", ".wav", ".m4v", ".mov") })
            if ($mediaFiles.Count -eq 0) {
                $message = ("[{0}] decoder exited successfully but no media files were found in {1}" -f $samplerName, $decodeDir)
                Write-Host $message -ForegroundColor Red
                $decodeFailures.Add($message)
                $summaryLines.Add($message)
            }
            else {
                $summaryLines.Add("[" + $samplerName + "]")
                foreach ($mediaFile in $mediaFiles) {
                    $sizeMiB = [math]::Round($mediaFile.Length / 1MB, 2)
                    $line = "  {0} ({1} MiB)" -f $mediaFile.FullName, $sizeMiB
                    Write-Host $line -ForegroundColor Cyan
                    $summaryLines.Add($line)
                }
            }
        }
        catch {
            $message = ("[{0}] decode failed: {1}" -f $samplerName, $_.Exception.Message)
            Write-Host $message -ForegroundColor Red
            $decodeFailures.Add($message)
            $summaryLines.Add($message)
        }
    }

    $summaryLines.Add("")
    if ($decodeFailures.Count -eq 0) {
        $summaryLines.Add("STATUS: SUCCESS - all sampler outputs decoded.")
    }
    else {
        $summaryLines.Add("STATUS: PARTIAL - one or more decodes failed.")
    }

    $summaryPath = Join-Path $sessionRoot "DECODE_RETRY_SUMMARY.txt"
    $summaryLines | Set-Content -LiteralPath $summaryPath -Encoding UTF8

    Write-Section "RESULTS"
    Write-Host ("Decoded media root: " + $sessionRoot)
    Write-Host ("Summary: " + $summaryPath)
    if ($decodeFailures.Count -eq 0) {
        Write-Host "SUCCESS: all four existing sampler outputs decoded." -ForegroundColor Green
    }
    else {
        Write-Host ("WARNING: {0} decode issue(s). Inspect *_retry.log files." -f $decodeFailures.Count) -ForegroundColor Yellow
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
    exit 1
}
