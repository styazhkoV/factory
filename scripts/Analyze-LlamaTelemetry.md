# Таблица по модулям с порогами под GTX 1070 (8 ГБ VRAM)

.\Analyze-LlamaTelemetry.ps1 -LogPath .\logs\llama-telemetry.jsonl

# Включая упавшие запросы и вывод в JSON для оркестратора

.\Analyze-LlamaTelemetry.ps1 -LogPath .\logs\llama-telemetry.jsonl -IncludeErrors -AsJson
