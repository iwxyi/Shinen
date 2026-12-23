param(
  [Parameter(Mandatory=$true)][string]$Folder,
  [switch]$Stage
)
$ErrorActionPreference='Stop'
$source=(Resolve-Path -LiteralPath $Folder).Path
$flutter=(Get-Command flutter.bat -ErrorAction SilentlyContinue).Source
if(!$flutter){$flutter='C:/flutter/bin/flutter.bat'}
Push-Location (Join-Path $PSScriptRoot '..')
try {
  & $flutter test --no-pub test/theme_publish_test.dart -r expanded "--dart-define=THEME_REVIEW=$source" "--dart-define=THEME_PUBLISH=$($Stage.IsPresent.ToString().ToLower())"
  if($LASTEXITCODE -ne 0){throw 'Review failed. Do not distribute a previous build.'}
  Get-Content build/theme-review/review.json
} finally {Pop-Location}
