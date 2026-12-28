# Запуск исполняемого файла под мониторингом GPU/RAM в JSONL

.\Invoke-LlamaMonitored.ps1 `
  -ExecutablePath "C:\factory\runtime\llama\cuda\llama-server.exe" `
  -ArgumentList @("-m", "C:\Models\qwen3.5-4b.gguf", "--port", "18080") `
  -GpuIndex 0 `
  -SampleIntervalMs 250 `
  -OutputDir ".\telemetry_out"
