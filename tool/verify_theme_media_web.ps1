param([switch]$ReuseBuild,[string]$Browser = "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe")
$ErrorActionPreference='Stop'
Push-Location (Split-Path $PSScriptRoot -Parent)
try {
  $flutter = (Get-Command flutter.bat -ErrorAction SilentlyContinue).Source
  if (!$flutter) { $flutter = 'C:/flutter/bin/flutter.bat' }
  if (!$ReuseBuild) {
    & $flutter build web --release --no-pub --no-wasm-dry-run --target tool/verify_theme_media_web.dart --output build/theme-media-smoke
    if ($LASTEXITCODE -ne 0) { throw 'Web probe build failed' }
  }
  # No map SDK, app credentials or diary repository in this probe.
  '<!doctype html><meta charset="utf-8"><base href="/"><title>Loading</title><script>new MutationObserver(()=>{if(document.title.startsWith("THEME_MEDIA_"))fetch("/"+encodeURIComponent(document.title))}).observe(document.querySelector("title"),{childList:true,subtree:true,characterData:true});</script><script src="flutter_bootstrap.js" async></script>' | Set-Content -Encoding utf8 build/theme-media-smoke/index.html
  python tool/verify_theme_media_web.py $Browser
  if ($LASTEXITCODE -ne 0) { throw 'Web media probe failed' }
} finally {Pop-Location}
