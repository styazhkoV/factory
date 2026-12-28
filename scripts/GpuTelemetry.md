Import-Module .\GpuTelemetry.psm1 -Force

$nvmlReady = Initialize-Nvml
Write-Host "NVML initialized: $nvmlReady (иначе используется nvidia-smi fallback)"

try {
    # До / во время / после запроса к llama-server
    $snap = Get-GpuTelemetrySnapshot -DeviceIndex 0
    $snap | Format-Table -AutoSize
}
finally {
    Close-Nvml
}
