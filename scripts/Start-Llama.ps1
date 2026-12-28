# C:\factory\scripts\Start-Llama.ps1
# Single entrypoint for local llama-server (C:\factory):
# - Enforces single_llama_server guardrail + pre-start nvidia-smi snapshot
# - Delegates launch/cascade/capability checks to scripts\run-llama.ps1
# - Optional -Monitor: samples GPU/RAM telemetry (default 1000 ms) via GpuTelemetry.psm1
#   and automatically runs scripts\Analyze-LlamaTelemetry.ps1 after server stop
# - Optional -CheckReady: verifies GET http://<HostAddr>:<Port>/v1/models
# - Optional -Status: prints current server PID/port, VRAM snapshot, and model list
[CmdletBinding()]
param(
    [string]$ModelPath = "",
    [string]$HfRepo = "ggml-org/Qwen2.5-Coder-1.5B-Instruct-Q8_0-GGUF",
    [string]$HostAddr = "127.0.0.1",
    [int]$Port = 8011,
    [int]$Ctx = 8192,
    [int]$Parallel = 1,
    [string]$FlashAttn = "auto",
    [string]$FitMode = "off",
    [string]$CacheTypeK = "q8_0",
    [string]$CacheTypeV = "q8_0",
    [switch]$Monitor,
    [int]$SampleIntervalMs = 1000,
    [int]$GpuIndex = 0,
    [string]$OutputDir = (Join-Path $PSScriptRoot 'telemetry_out'),
    [switch]$CheckReady,
    [int]$ReadyTimeoutSec = 60,
    [switch]$Status
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$runScript = Join-Path $PSScriptRoot 'run-llama.ps1'
$telemetryModule = Join-Path $PSScriptRoot 'GpuTelemetry.psm1'
$analyzeScript = Join-Path $PSScriptRoot 'Analyze-LlamaTelemetry.ps1'

function Show-NvidiaSnapshot {
    $smi = Get-Command -Name 'nvidia-smi' -ErrorAction SilentlyContinue
    if (-not $smi) {
        Write-Host "[MISSING] nvidia-smi not found." -ForegroundColor Yellow
        return
    }
    $out = & $smi.Source --query-gpu=name,memory.total,memory.used,memory.free,utilization.gpu --format=csv,noheader -i $GpuIndex 2>$null
    if ($LASTEXITCODE -eq 0 -and $out) {
        Write-Host "[GPU] $out"
    }
    else {
        Write-Host "[WARN] nvidia-smi returned exit code $LASTEXITCODE." -ForegroundColor Yellow
    }
}

function Get-RunningLlamaInfo {
    $procs = @(Get-Process -Name 'llama-server' -ErrorAction SilentlyContinue)
    if ($procs.Count -eq 0) {
        return @()
    }
    $conns = @(Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue)
    foreach ($p in $procs) {
        $ports = @($conns | Where-Object { $_.OwningProcess -eq $p.Id } | ForEach-Object { "$($_.LocalAddress):$($_.LocalPort)" } | Sort-Object -Unique)
        [PSCustomObject]@{
            Pid   = $p.Id
            Ports = if ($ports.Count -gt 0) { $ports -join ', ' } else { 'unknown' }
        }
    }
}

function Test-LlamaModelsEndpoint {
    param([int]$TimeoutSec = 3)
    $uri = "http://${HostAddr}:${Port}/v1/models"
    try {
        $resp = Invoke-RestMethod -Uri $uri -TimeoutSec $TimeoutSec -ErrorAction Stop
        $ids = @($resp.data | ForEach-Object { $_.id } | Where-Object { $_ })
        return [PSCustomObject]@{
            Ok     = $true
            Uri    = $uri
            Models = $ids
            Error  = $null
        }
    }
    catch {
        return [PSCustomObject]@{
            Ok     = $false
            Uri    = $uri
            Models = @()
            Error  = $_.Exception.Message
        }
    }
}

function ConvertTo-PsArgList {
    param([string]$ScriptFile)
    $argsOut = @(
        '-NoProfile',
        '-ExecutionPolicy', 'Bypass',
        '-File', ('"{0}"' -f $ScriptFile),
        '-HfRepo', ('"{0}"' -f $HfRepo),
        '-HostAddr', $HostAddr,
        '-Port', "$Port",
        '-Ctx', "$Ctx",
        '-Parallel', "$Parallel",
        '-FlashAttn', $FlashAttn,
        '-FitMode', $FitMode,
        '-CacheTypeK', $CacheTypeK,
        '-CacheTypeV', $CacheTypeV
    )
    if ($ModelPath) {
        $argsOut += @('-ModelPath', ('"{0}"' -f $ModelPath))
    }
    return $argsOut
}

Show-NvidiaSnapshot
$running = @(Get-RunningLlamaInfo)

if ($Status) {
    if ($running.Count -eq 0) {
        Write-Host "[STATUS] llama-server is NOT running." -ForegroundColor Yellow
        exit 1
    }
    foreach ($item in $running) {
        Write-Host "[STATUS] llama-server running: PID=$($item.Pid), listening=$($item.Ports)"
    }
    $probe = Test-LlamaModelsEndpoint -TimeoutSec 5
    if ($probe.Ok) {
        Write-Host "[VERIFIED] $($probe.Uri) -> $($probe.Models -join ', ')" -ForegroundColor Green
        exit 0
    }
    else {
        Write-Host "[WARN] $($probe.Uri) unreachable: $($probe.Error)" -ForegroundColor Yellow
        exit 2
    }
}

# single_llama_server guardrail
if ($running.Count -gt 0) {
    foreach ($item in $running) {
        Write-Host "[GUARD] llama-server already running (PID=$($item.Pid), listening=$($item.Ports)). Duplicate launch blocked." -ForegroundColor Yellow
    }
    if ($CheckReady) {
        $probe = Test-LlamaModelsEndpoint -TimeoutSec 5
        if ($probe.Ok) {
            Write-Host "[VERIFIED] $($probe.Uri) -> $($probe.Models -join ', ')" -ForegroundColor Green
        }
        else {
            Write-Host "[WARN] $($probe.Uri) unreachable: $($probe.Error)" -ForegroundColor Yellow
        }
    }
    exit 3
}

if (-not (Test-Path -LiteralPath $runScript)) {
    throw "Required script not found: $runScript"
}

if (-not $Monitor -and -not $CheckReady) {
    $runParams = @{
        HfRepo     = $HfRepo
        HostAddr   = $HostAddr
        Port       = $Port
        Ctx        = $Ctx
        Parallel   = $Parallel
        FlashAttn  = $FlashAttn
        FitMode    = $FitMode
        CacheTypeK = $CacheTypeK
        CacheTypeV = $CacheTypeV
    }
    if ($ModelPath) {
        $runParams.ModelPath = $ModelPath
    }
    & $runScript @runParams
    exit $LASTEXITCODE
}

if ($Monitor) {
    if (-not (Test-Path -LiteralPath $telemetryModule)) {
        throw "Required module not found: $telemetryModule"
    }
    if (-not (Test-Path -LiteralPath $analyzeScript)) {
        throw "Required script not found: $analyzeScript"
    }
    New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
    Import-Module -Name $telemetryModule -Force
}

$runId = Get-Date -Format 'yyyyMMdd_HHmmss'
$telemetryPath = Join-Path $OutputDir "llama_telemetry_$runId.jsonl"
$summaryPath = Join-Path $OutputDir "llama_summary_$runId.json"
$metaPath = Join-Path $OutputDir "llama_meta_$runId.json"

$psExe = Join-Path $PSHOME 'powershell.exe'
if (-not (Test-Path -LiteralPath $psExe)) {
    $psExe = (Get-Command -Name 'powershell.exe' -ErrorAction Stop).Source
}

$childArgs = ConvertTo-PsArgList -ScriptFile $runScript
$sw = [System.Diagnostics.Stopwatch]::StartNew()
$runner = Start-Process -FilePath $psExe -ArgumentList $childArgs -NoNewWindow -PassThru
$readyChecked = $false
$sampleCount = 0

try {
    if ($Monitor) {
        Write-Host "[MONITOR] Recording every $([math]::Max(100, $SampleIntervalMs)) ms -> $telemetryPath"
    }
    while (-not $runner.HasExited) {
        if ($CheckReady -and -not $readyChecked) {
            if ($sw.Elapsed.TotalSeconds -le $ReadyTimeoutSec) {
                $probe = Test-LlamaModelsEndpoint -TimeoutSec 2
                if ($probe.Ok) {
                    $readyChecked = $true
                    Write-Host "[READY] $($probe.Uri) -> $($probe.Models -join ', ')" -ForegroundColor Green
                }
            }
            else {
                $readyChecked = $true
                Write-Host "[WARN] Readiness timeout (${ReadyTimeoutSec}s) for http://${HostAddr}:${Port}/v1/models" -ForegroundColor Yellow
            }
        }

        if ($Monitor) {
            $gpu = Get-GpuTelemetrySnapshot -DeviceIndex $GpuIndex
            $osMem = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction SilentlyContinue
            $ramUsedMB = if ($osMem) {
                [math]::Round(($osMem.TotalVisibleMemorySize - $osMem.FreePhysicalMemory) / 1KB, 2)
            }
            else { $null }

            $llamaProc = Get-Process -Name 'llama-server' -ErrorAction SilentlyContinue | Select-Object -First 1
            $procPid = if ($llamaProc) { $llamaProc.Id } else { $runner.Id }
            $procWsMB = if ($llamaProc) { [math]::Round($llamaProc.WorkingSet64 / 1MB, 2) } else { $null }

            $record = [ordered]@{
                TimestampUtc    = [DateTimeOffset]::UtcNow.ToString('o')
                Pid             = $procPid
                ElapsedMs       = [math]::Round($sw.Elapsed.TotalMilliseconds, 1)
                ProcessWsMB     = $procWsMB
                SystemRamUsedMB = $ramUsedMB
                GpuSource       = $gpu.Source
                GpuUtilPct      = $gpu.GpuUtilPct
                MemUtilPct      = $gpu.MemUtilPct
                VramUsedMB      = $gpu.VramUsedMB
                VramTotalMB     = $gpu.VramTotalMB
                PowerW          = $gpu.PowerW
            }

            ($record | ConvertTo-Json -Compress) | Add-Content -LiteralPath $telemetryPath -Encoding utf8
            $sampleCount++
        }

        Start-Sleep -Milliseconds ([math]::Max(100, $SampleIntervalMs))
    }
}
finally {
    $sw.Stop()
    if ($runner -and -not $runner.HasExited) {
        Stop-Process -Id $runner.Id -Force -ErrorAction SilentlyContinue
    }
    if ($Monitor) {
        Close-Nvml
    }
}

$exitCode = if ($runner.ExitCode -ne $null) { $runner.ExitCode } else { -1 }

if ($Monitor) {
    $meta = [ordered]@{
        RunId         = $runId
        ExitCode      = $exitCode
        DurationSec   = [math]::Round($sw.Elapsed.TotalSeconds, 3)
        Samples       = $sampleCount
        TelemetryPath = $telemetryPath
        SummaryPath   = $summaryPath
    }
    $meta | ConvertTo-Json -Depth 3 | Set-Content -LiteralPath $metaPath -Encoding utf8

    if ($sampleCount -gt 0 -and (Test-Path -LiteralPath $telemetryPath)) {
        Write-Host "[ANALYZE] Generating summary -> $summaryPath"
        $summary = & $analyzeScript -TelemetryPath $telemetryPath -ExportJsonPath $summaryPath
        $summary | Format-List
    }
    else {
        Write-Host "[WARN] No telemetry samples recorded; summary skipped." -ForegroundColor Yellow
    }
}

exit $exitCode
