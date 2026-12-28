$ErrorActionPreference = 'Stop'
Push-Location (Split-Path $PSScriptRoot -Parent)
try {
  dart run tool/build_ai_worker.dart
  if ($LASTEXITCODE -ne 0) { throw 'AI worker compilation failed' }
  $builtAt = [DateTime]::UtcNow.ToString("yyyy-MM-ddTHH:mm:ss.fffZ")
  $buildId = [Guid]::NewGuid().ToString("N").Substring(0, 12)
  Write-Output "Shinen build $buildId ($builtAt)"
  flutter build web --release "--dart-define=SHINEN_BUILD_ID=$buildId" "--dart-define=SHINEN_BUILT_AT=$builtAt" @args
  if ($LASTEXITCODE -ne 0) { throw 'Web build failed' }
} finally {
  Pop-Location
}
