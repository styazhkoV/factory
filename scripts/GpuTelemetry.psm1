Set-StrictMode -Version Latest

$script:NvmlLoaded = $false

function Initialize-Nvml {
    [CmdletBinding()]
    param(
        [string[]]$CandidatePaths = @(
            "$env:ProgramFiles\NVIDIA Corporation\NVSMI\nvml.dll",
            "$env:SystemRoot\System32\nvml.dll"
        )
    )

    if ($script:NvmlLoaded) { return $true }

    $dllPath = $CandidatePaths | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
    if (-not $dllPath) { return $false }

    if (-not ('Nvml.Native' -as [type])) {
        $code = @"
using System;
using System.Runtime.InteropServices;

namespace Nvml {
    [StructLayout(LayoutKind.Sequential)]
    public struct nvmlMemory_t {
        public ulong total;
        public ulong free;
        public ulong used;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct nvmlUtilization_t {
        public uint gpu;
        public uint memory;
    }

    public static class Native {
        private const string DllName = "nvml.dll";

        [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
        public static extern int nvmlInit_v2();

        [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
        public static extern int nvmlShutdown();

        [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
        public static extern int nvmlDeviceGetCount_v2(out uint deviceCount);

        [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
        public static extern int nvmlDeviceGetHandleByIndex_v2(uint index, out IntPtr device);

        [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
        public static extern int nvmlDeviceGetMemoryInfo(IntPtr device, out nvmlMemory_t memory);

        [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
        public static extern int nvmlDeviceGetUtilizationRates(IntPtr device, out nvmlUtilization_t utilization);

        [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
        public static extern int nvmlDeviceGetPowerUsage(IntPtr device, out uint milliWatts);
    }
}
"@
        try {
            Add-Type -TypeDefinition $code -ErrorAction Stop | Out-Null
        }
        catch {
            return $false
        }
    }

    try {
        $status = [Nvml.Native]::nvmlInit_v2()
        if ($status -eq 0) {
            $script:NvmlLoaded = $true
            return $true
        }
    }
    catch {
        # Игнорируем и уходим в фолбэк
    }

    return $false
}

function Get-GpuTelemetrySnapshot {
    [CmdletBinding()]
    param(
        [int]$DeviceIndex = 0
    )

    $timestamp = [DateTimeOffset]::UtcNow.ToString('o')

    if (Initialize-Nvml) {
        $count = [uint32]0
        if ([Nvml.Native]::nvmlDeviceGetCount_v2([ref]$count) -eq 0 -and $DeviceIndex -lt $count) {
            $handle = [IntPtr]::Zero
            if ([Nvml.Native]::nvmlDeviceGetHandleByIndex_v2([uint32]$DeviceIndex, [ref]$handle) -eq 0) {
                $mem = New-Object Nvml.nvmlMemory_t
                $util = New-Object Nvml.nvmlUtilization_t
                $mw = [uint32]0

                $memOk = ([Nvml.Native]::nvmlDeviceGetMemoryInfo($handle, [ref]$mem) -eq 0)
                $utilOk = ([Nvml.Native]::nvmlDeviceGetUtilizationRates($handle, [ref]$util) -eq 0)
                $pwrOk = ([Nvml.Native]::nvmlDeviceGetPowerUsage($handle, [ref]$mw) -eq 0)

                return [PSCustomObject]@{
                    TimestampUtc = $timestamp
                    Source       = 'nvml'
                    GpuIndex     = $DeviceIndex
                    GpuUtilPct   = if ($utilOk) { [double]$util.gpu } else { $null }
                    MemUtilPct   = if ($utilOk) { [double]$util.memory } else { $null }
                    VramUsedMB   = if ($memOk) { [math]::Round($mem.used / 1MB, 2) } else { $null }
                    VramTotalMB  = if ($memOk) { [math]::Round($mem.total / 1MB, 2) } else { $null }
                    PowerW       = if ($pwrOk) { [math]::Round($mw / 1000.0, 2) } else { $null }
                }
            }
        }
    }

    $smi = Get-Command -Name 'nvidia-smi' -ErrorAction SilentlyContinue
    if ($smi) {
        $query = & $smi.Source --query-gpu=utilization.gpu,utilization.memory,memory.used,memory.total,power.draw --format=csv,noheader,nounits -i $DeviceIndex 2>$null
        if ($LASTEXITCODE -eq 0 -and $query) {
            $firstLine = @($query)[0]
            $parts = ($firstLine -split ',').ForEach({ $_.Trim() })
            if ($parts.Count -ge 5) {
                $toDouble = { param($v) $d = 0.0; if ([double]::TryParse($v, [System.Globalization.NumberStyles]::Any, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$d)) { $d } else { $null } }

                return [PSCustomObject]@{
                    TimestampUtc = $timestamp
                    Source       = 'nvidia-smi'
                    GpuIndex     = $DeviceIndex
                    GpuUtilPct   = & $toDouble $parts[0]
                    MemUtilPct   = & $toDouble $parts[1]
                    VramUsedMB   = & $toDouble $parts[2]
                    VramTotalMB  = & $toDouble $parts[3]
                    PowerW       = & $toDouble $parts[4]
                }
            }
        }
    }

    return [PSCustomObject]@{
        TimestampUtc = $timestamp
        Source       = 'none'
        GpuIndex     = $DeviceIndex
        GpuUtilPct   = $null
        MemUtilPct   = $null
        VramUsedMB   = $null
        VramTotalMB  = $null
        PowerW       = $null
    }
}

function Close-Nvml {
    [CmdletBinding()]
    param()

    if (-not $script:NvmlLoaded) { return }
    try {
        [void][Nvml.Native]::nvmlShutdown()
    }
    catch {
        # Игнорируем ошибки при завершении сессии
    }
    finally {
        $script:NvmlLoaded = $false
    }
}

Export-ModuleMember -Function Initialize-Nvml, Get-GpuTelemetrySnapshot, Close-Nvml