[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$ExecutablePath,

    [string[]]$ArgumentList = @(),

    [int]$GpuIndex = 0,

    [int]$SampleIntervalMs = 250,

    [string]$OutputDir = (Join-Path $PSScriptRoot 'telemetry_out')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath $ExecutablePath)) {
    throw "Executable not found: $ExecutablePath"
}

New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
$runId = Get-Date -Format 'yyyyMMdd_HHmmss'
$telemetryPath = Join-Path $OutputDir "llama_telemetry_$runId.jsonl"
$stdoutPath = Join-Path $OutputDir "llama_stdout_$runId.log"
$stderrPath = Join-Path $OutputDir "llama_stderr_$runId.log"
$metaPath = Join-Path $OutputDir "llama_meta_$runId.json"

$modulePath = Join-Path $PSScriptRoot 'GpuTelemetry.psm1'
Import-Module -Name $modulePath -Force

$sw = [System.Diagnostics.Stopwatch]::StartNew()
$proc = Start-Process -FilePath $ExecutablePath `
    -ArgumentList $ArgumentList `
    -RedirectStandardOutput $stdoutPath `
    -RedirectStandardError $stderrPath `
    -PassThru `
    -NoNewWindow

try {
    while (-not $proc.HasExited) {
        $gpu = Get-GpuTelemetrySnapshot -DeviceIndex $GpuIndex
        $osMem = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction SilentlyContinue
        $ramUsedMB = if ($osMem) {
            [math]::Round(($osMem.TotalVisibleMemorySize - $osMem.FreePhysicalMemory) / 1KB, 2)
        }
        else { $null }

        $procObj = Get-Process -Id $proc.Id -ErrorAction SilentlyContinue
        $procWsMB = if ($procObj) { [math]::Round($procObj.WorkingSet64 / 1MB, 2) } else { $null }

        $record = [ordered]@{
            TimestampUtc    = [DateTimeOffset]::UtcNow.ToString('o')
            Pid             = $proc.Id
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
        Start-Sleep -Milliseconds ([math]::Max(50, $SampleIntervalMs))
    }
}
finally {
    $sw.Stop()
    if ($proc -and -not $proc.HasExited) {
        Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
    }
    Close-Nvml
}

$meta = [ordered]@{
    RunId          = $runId
    ExecutablePath = $ExecutablePath
    ArgumentList   = $ArgumentList
    ExitCode       = $proc.ExitCode
    DurationSec    = [math]::Round($sw.Elapsed.TotalSeconds, 3)
    TelemetryPath  = $telemetryPath
    StdoutPath     = $stdoutPath
    StderrPath     = $stderrPath
}
$meta | ConvertTo-Json -Depth 3 | Set-Content -LiteralPath $metaPath -Encoding utf8

[PSCustomObject]$meta