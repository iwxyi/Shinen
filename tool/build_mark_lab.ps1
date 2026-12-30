# Build the standalone lab alongside the app. Does not change the app entry point.
$ErrorActionPreference = 'Stop'
Push-Location (Split-Path $PSScriptRoot -Parent)
try {
  $out = 'build/mark-lab'
  flutter build web --release --no-pub --no-wasm-dry-run --target=tool/mark_lab.dart "--output=$out"
  if ($LASTEXITCODE -ne 0) { throw 'Mark lab build failed' }
  $id = [Guid]::NewGuid().ToString('N').Substring(0,12)
  $loader = (Get-Content "$out/flutter_bootstrap.js" -Raw -Encoding utf8).Replace('main.dart.js',"main.dart.js?v=$id")
  Set-Content "$out/flutter_bootstrap.js" -Value $loader -Encoding utf8
  @"
<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width,initial-scale=1">
  <title>拾年 · 印记实验室</title>
  <link rel="icon" href="favicon.png">
</head>
<body style="margin:0;background:#faf7f0">
  <script src="flutter_bootstrap.js?v=$id" async></script>
</body>
</html>
"@ | Set-Content "$out/index.html" -Encoding utf8
  $preview = 'build/retry-preview-web'
  if (Test-Path "$preview/index.html") {
    $dest = "$preview/mark-lab"
    New-Item -ItemType Directory -Path $dest -Force | Out-Null
    foreach ($item in 'assets','canvaskit','favicon.png','main.dart.js','flutter_bootstrap.js','index.html') {
      Copy-Item -LiteralPath "$out/$item" -Destination $dest -Recurse -Force
    }
  }
} finally {
  Pop-Location
}
