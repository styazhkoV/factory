.\Invoke-LlamaMonitored.ps1 `
-Prompt "Проверь совместимость contract delta в module.yaml с текущим diff." `
  -ProcessName "llama-server" `
-GpuIndex 0 `
  -SampleIntervalMs 250

.\Invoke-LlamaMonitored.ps1 `
-Prompt "Проверь совместимость contract delta в module.yaml с текущим diff." `
  -GpuIndex 0 `
  -SampleIntervalMs 1000
