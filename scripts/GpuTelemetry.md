Import-Module .\GpuTelemetry.psm1 -Force

$backend = Initialize-GpuTelemetryBackend -GpuIndex 0 -CooldownMinutes 30
Write-Host "Telemetry mode: $($backend.mode) ($($backend.reason))"

try {
    # До / во время / после запроса к llama-server
    $snap = Get-GpuTelemetrySnapshot
    $snap | Format-Table -AutoSize
}
finally {
    Close-GpuTelemetryBackend -Quiet
}
