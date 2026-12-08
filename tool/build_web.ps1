$ErrorActionPreference = 'Stop'
Push-Location (Split-Path $PSScriptRoot -Parent)
try {
  dart run tool/build_ai_worker.dart
  if ($LASTEXITCODE -ne 0) { throw 'AI worker compilation failed' }
  flutter build web --release @args
  if ($LASTEXITCODE -ne 0) { throw 'Web build failed' }
} finally {
  Pop-Location
}
