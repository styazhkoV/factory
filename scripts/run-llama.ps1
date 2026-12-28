# C:\factory\scripts\run-llama.ps1
# Адаптировано для C:\factory (одиночный llama-server, приоритет CUDA -> Vulkan -> CPU fallback)
# NOTE (CPU fallback / Xeon X5660): Intel Xeon X5660 не поддерживает AVX/AVX2.
# CPU-режим (-ngl 0) является аварийным fallback: при нехватке VRAM или отсутствии GPU-бэкенда
# держите малый контекст (-c) и ожидайте кратно более низкую скорость.
param(
  [string]$ModelPath = "",
  [string]$HfRepo = "ggml-org/Qwen2.5-Coder-1.5B-Instruct-Q8_0-GGUF",
  [string]$LlamaRoot = "C:\factory\runtime\llama",
  [string]$WinGetLlamaExe = "C:\Users\alexs\AppData\Local\Microsoft\WinGet\Packages\ggml.llamacpp_Microsoft.Winget.Source_8wekyb3d8bbwe\llama-server.exe",
  [string]$HostAddr = "127.0.0.1",
  [int]$Port = 8011,
  [int]$Ctx = 8192,
  [int]$Parallel = 1,
  [string]$FlashAttn = "auto",
  [string]$FitMode = "off",
  [string]$CacheTypeK = "q8_0",
  [string]$CacheTypeV = "q8_0",
  [string]$LogPath = "C:\factory\cache\run-llama.log"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$CudaExe = Join-Path $LlamaRoot "cuda\llama-server.exe"
$VulkanExe = Join-Path $LlamaRoot "vulkan\llama-server.exe"
$CpuExe = Join-Path $LlamaRoot "cpu\llama-server.exe"

$logDir = Split-Path -Parent $LogPath
if ($logDir -and -not (Test-Path -LiteralPath $logDir)) {
  New-Item -ItemType Directory -Path $logDir -Force | Out-Null
}

function Write-Log {
  param(
    [ValidateSet("INFO", "WARN", "ERROR")]
    [string]$Level,
    [string]$Message
  )
  $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss.fff"
  $line = "[$ts] [$Level] $Message"
  Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8
  switch ($Level) {
    "ERROR" { Write-Host $line -ForegroundColor Red }
    "WARN" { Write-Host $line -ForegroundColor Yellow }
    default { Write-Host $line }
  }
}

function Format-ExitCode([int]$Code) {
  $hex = "0x{0:X8}" -f ([uint32]$Code)
  if ($Code -eq [int]0xC0000409) {
    return "$Code ($hex, STATUS_STACK_BUFFER_OVERRUN)"
  }
  return "$Code ($hex)"
}

function Get-LlamaCapabilities {
  param([string]$ExePath)

  $caps = @{
    HasFa     = $false
    HasFit    = $false
    HasCtk    = $false
    HasCtv    = $false
    AllowedKv = @()
  }

  try {
    $helpText = (& $ExePath --help 2>&1 | Out-String)
  }
  catch {
    Write-Log "WARN" "Не удалось прочитать --help для $ExePath : $($_.Exception.Message)"
    return $caps
  }

  if ($helpText -match "(?m)^\s*-fa,\s+--flash-attn") { $caps.HasFa = $true }
  if ($helpText -match "(?m)^\s*-fit,\s+--fit") { $caps.HasFit = $true }
  if ($helpText -match "(?m)^\s*-ctk,\s+--cache-type-k") { $caps.HasCtk = $true }
  if ($helpText -match "(?m)^\s*-ctv,\s+--cache-type-v") { $caps.HasCtv = $true }

  $kvMatch = [regex]::Match($helpText, "--cache-type-k[\s\S]*?allowed values:\s*([^\r\n]+(?:\r?\n\s+[a-z0-9_,\s]+)?)")
  if ($kvMatch.Success) {
    $raw = $kvMatch.Groups[1].Value -replace "\s+", " "
    $caps.AllowedKv = ($raw -split ",") | ForEach-Object { $_.Trim() } | Where-Object { $_ }
  }

  return $caps
}

function Resolve-ExeCandidate {
  param(
    [string]$Backend,
    [string]$PreferredPath
  )

  if ($PreferredPath -and (Test-Path -LiteralPath $PreferredPath)) {
    return $PreferredPath
  }
  if ($WinGetLlamaExe -and (Test-Path -LiteralPath $WinGetLlamaExe)) {
    Write-Log "WARN" "[$Backend] Выделенный бинарник '$PreferredPath' отсутствует; используется общий WinGet '$WinGetLlamaExe' (режим отличается только -ngl)."
    return $WinGetLlamaExe
  }
  return $null
}

function Invoke-LlamaCandidate {
  param(
    [string]$Backend,
    [string]$PreferredExe,
    [int]$Ngl,
    [System.Collections.Generic.HashSet[string]]$Attempted
  )

  $ExePath = Resolve-ExeCandidate -Backend $Backend -PreferredPath $PreferredExe
  if (-not $ExePath) {
    Write-Log "WARN" "[$Backend] Бинарник не найден (ни $PreferredExe, ни $WinGetLlamaExe)."
    return $false
  }

  $attemptKey = "$($ExePath.ToLowerInvariant())|$Ngl"
  if (-not $Attempted.Add($attemptKey)) {
    Write-Log "WARN" "[$Backend] Пропуск дублирующей попытки: `"$ExePath`" с -ngl $Ngl уже запускался."
    return $false
  }

  if ($Backend -eq "CPU") {
    Write-Log "WARN" "[CPU] Активирован CPU fallback (Intel Xeon X5660 без AVX/AVX2). Ожидайте низкую скорость."
  }

  $caps = Get-LlamaCapabilities -ExePath $ExePath

  $argsList = @()
  if ($ModelPath -and (Test-Path -LiteralPath $ModelPath)) {
    $argsList += @("-m", $ModelPath)
  }
  else {
    $argsList += @("-hf", $HfRepo)
  }

  $argsList += @(
    "--host", $HostAddr,
    "--port", "$Port",
    "-c", "$Ctx",
    "-np", "$Parallel",
    "-ngl", "$Ngl"
  )

  if ($caps.HasFa -and $FlashAttn) {
    $argsList += @("-fa", $FlashAttn)
  }
  else {
    Write-Log "WARN" "[$Backend] Флаг -fa не подтверждён в --help; пропущен."
  }

  if ($caps.HasFit -and $FitMode) {
    $argsList += @("-fit", $FitMode)
  }
  else {
    Write-Log "WARN" "[$Backend] Флаг -fit не подтверждён в --help; пропущен."
  }

  if ($caps.HasCtk -and $CacheTypeK) {
    if ($caps.AllowedKv.Count -eq 0 -or ($caps.AllowedKv -contains $CacheTypeK)) {
      $argsList += @("-ctk", $CacheTypeK)
    }
    else {
      Write-Log "WARN" "[$Backend] Тип KV -ctk '$CacheTypeK' не в allowed values ($($caps.AllowedKv -join ', ')); пропущен."
    }
  }
  else {
    Write-Log "WARN" "[$Backend] Флаг -ctk не подтверждён в --help; пропущен."
  }

  if ($caps.HasCtv -and $CacheTypeV) {
    if ($caps.AllowedKv.Count -eq 0 -or ($caps.AllowedKv -contains $CacheTypeV)) {
      $argsList += @("-ctv", $CacheTypeV)
    }
    else {
      Write-Log "WARN" "[$Backend] Тип KV -ctv '$CacheTypeV' не в allowed values ($($caps.AllowedKv -join ', ')); пропущен."
    }
  }
  else {
    Write-Log "WARN" "[$Backend] Флаг -ctv не подтверждён в --help; пропущен."
  }

  Write-Log "INFO" "[$Backend] Запуск: `"$ExePath`" $($argsList -join ' ')"

  try {
    $proc = Start-Process -FilePath $ExePath -ArgumentList $argsList -NoNewWindow -PassThru -Wait
    $exitCode = $proc.ExitCode
  }
  catch {
    Write-Log "ERROR" "[$Backend] Не удалось запустить процесс: $($_.Exception.Message)"
    return $false
  }

  if ($exitCode -eq 0) {
    Write-Log "INFO" "[$Backend] Процесс завершился штатно (exit code 0)."
    return $true
  }

  Write-Log "ERROR" "[$Backend] Процесс упал с кодом $(Format-ExitCode $exitCode)."
  return $false
}

Write-Log "INFO" "Старт оркестратора llama-server (host=$HostAddr, port=$Port, ctx=$Ctx, np=$Parallel, log=$LogPath)."

# Защита правила single_llama_server из .ai/orchestrator.yaml
$existing = Get-Process -Name "llama-server" -ErrorAction SilentlyContinue
if ($existing) {
  $pids = ($existing | Select-Object -ExpandProperty Id) -join ", "
  Write-Log "ERROR" "Уже запущен процесс llama-server (PID: $pids). Остановите его перед новым запуском."
  exit 3
}

if ($ModelPath -and -not (Test-Path -LiteralPath $ModelPath)) {
  Write-Log "WARN" "Локальный файл модели не найден: $ModelPath. Будет использован -hf '$HfRepo'."
}

$candidates = @(
  @{ Backend = "CUDA"; Exe = $CudaExe; Ngl = 99 },
  @{ Backend = "Vulkan"; Exe = $VulkanExe; Ngl = 16 },
  @{ Backend = "CPU"; Exe = $CpuExe; Ngl = 0 }
)

$attempted = New-Object 'System.Collections.Generic.HashSet[string]'
foreach ($c in $candidates) {
  if (Invoke-LlamaCandidate -Backend $c.Backend -PreferredExe $c.Exe -Ngl $c.Ngl -Attempted $attempted) {
    exit 0
  }
}

Write-Log "ERROR" "Все бэкенды (CUDA -> Vulkan -> CPU fallback для Xeon X5660) завершились с ошибкой."
exit 1