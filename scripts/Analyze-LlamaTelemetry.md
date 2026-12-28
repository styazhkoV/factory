# Анализ JSONL-телеметрии, собранной Invoke-LlamaMonitored.ps1

.\Analyze-LlamaTelemetry.ps1 -TelemetryPath .\telemetry_out\llama_telemetry_20261228_120000.jsonl

# Сохранение сводки (Avg / P95 / Max) в JSON

.\Analyze-LlamaTelemetry.ps1 `
  -TelemetryPath .\telemetry_out\llama_telemetry_20261228_120000.jsonl `
  -ExportJsonPath .\telemetry_out\summary.json
