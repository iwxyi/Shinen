param(
  [switch]$Collection, [switch]$Details, [switch]$Blind,
  [string]$Sizes = '320x700,840x780,1440x900',
  [string]$Themes = 'daily,book,desk,retro98,galaxy,rings,courtyard',
  [ValidatePattern('^(today|review|chat|profile)(,(today|review|chat|profile))*$')][string]$Pages = 'today',
  [ValidateSet('light','dark','light,dark')][string]$Modes = 'light,dark',
  [ValidateRange(0.8, 2.5)][double]$TextScale = 1,
  [ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Gallery = 'theme-gallery'
)
$ErrorActionPreference = 'Stop'
foreach ($size in $Sizes.Split(',')) {
  if ($size -notmatch '^([0-9]{3,4})x([0-9]{3,4})$' -or [int]$Matches[1] -notin 280..3840 -or [int]$Matches[2] -notin 320..3840) {throw "Invalid size $size"}
}
$flutter = (Get-Command flutter.bat -ErrorAction SilentlyContinue).Source
if (!$flutter) { $flutter = 'C:/flutter/bin/flutter.bat' }
$scale = $TextScale.ToString([System.Globalization.CultureInfo]::InvariantCulture)
Push-Location (Join-Path $PSScriptRoot '..')
try {
  & $flutter test --no-pub test/theme_memory_cards_test.dart test/theme_gallery_test.dart -r expanded --dart-define=THEME_GALLERY=true "--dart-define=COLLECTION=$($Collection.IsPresent.ToString().ToLower())" "--dart-define=DETAILS=$($Details.IsPresent.ToString().ToLower())" "--dart-define=THEME_BLIND=$($Blind.IsPresent.ToString().ToLower())" "--dart-define=SIZES=$Sizes" "--dart-define=THEMES=$Themes" "--dart-define=PAGES=$Pages" "--dart-define=MODES=$Modes" "--dart-define=TEXT_SCALE=$scale" "--dart-define=OUTPUT=build/$Gallery"
  if ($LASTEXITCODE -ne 0) { throw 'Flutter gallery verification failed' }
  Resolve-Path "build/$Gallery/index.html"
} finally { Pop-Location }
