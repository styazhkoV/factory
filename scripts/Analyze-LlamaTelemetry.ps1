[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$TelemetryPath,

    [string]$ExportJsonPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath $TelemetryPath)) {
    throw "Telemetry file not found: $TelemetryPath"
}

$rows = foreach ($line in Get-Content -LiteralPath $TelemetryPath -Encoding utf8) {
    if ([string]::IsNullOrWhiteSpace($line)) { continue }
    try { $line | ConvertFrom-Json -ErrorAction Stop } catch { $null }
}
$rows = @($rows | Where-Object { $_ -ne $null })

if ($rows.Count -eq 0) {
    throw "No valid telemetry records found in: $TelemetryPath"
}

function Get-NumericStats {
    param([double[]]$Values)
    $clean = @($Values | Where-Object { $_ -ne $null -and -not [double]::IsNaN($_) } | Sort-Object)
    if ($clean.Count -eq 0) {
        return [PSCustomObject]@{ Count = 0; Avg = $null; P95 = $null; Max = $null }
    }
    $idx95 = [math]::Min($clean.Count - 1, [math]::Floor(0.95 * ($clean.Count - 1)))
    $avg = ($clean | Measure-Object -Average).Average
    [PSCustomObject]@{
        Count = $clean.Count
        Avg   = [math]::Round($avg, 2)
        P95   = [math]::Round($clean[$idx95], 2)
        Max   = [math]::Round($clean[-1], 2)
    }
}

$summary = [PSCustomObject]@{
    Samples         = $rows.Count
    Sources         = @($rows.GpuSource | Where-Object { $_ } | Select-Object -Unique)
    DurationSec     = [math]::Round((($rows[-1].ElapsedMs - $rows[0].ElapsedMs) / 1000.0), 3)
    GpuUtilPct      = Get-NumericStats -Values @($rows.GpuUtilPct)
    VramUsedMB      = Get-NumericStats -Values @($rows.VramUsedMB)
    ProcessWsMB     = Get-NumericStats -Values @($rows.ProcessWsMB)
    SystemRamUsedMB = Get-NumericStats -Values @($rows.SystemRamUsedMB)
    PowerW          = Get-NumericStats -Values @($rows.PowerW)
}

if ($ExportJsonPath) {
    $summary | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $ExportJsonPath -Encoding utf8
}

$summary