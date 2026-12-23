$ErrorActionPreference='Stop'
$themes='study,ink,glass,galaxy,courtyard,daily,book,retro98'
$pages='today,review,chat,profile'
$run=Join-Path $PSScriptRoot 'verify_themes.ps1'
& $run -Themes $themes -Pages $pages -Gallery flagship
& $run -Themes $themes -Pages $pages -Modes dark -Sizes '320x720,840x760' -TextScale 1.5 -Gallery flagship-large
& $run -Themes $themes -Details -Modes light -Gallery flagship-details
& $run -Themes $themes -Blind -Modes light -Sizes '390x844' -Gallery flagship-blind
python -X utf8 (Join-Path $PSScriptRoot 'flagship_report.py')
if($LASTEXITCODE -ne 0){throw 'Gallery verification failed'}
