$ErrorActionPreference='Stop'
$themes='journal,daily,book,study,ink,glass,desk,retro98,galaxy,rings,courtyard,board,cabinet,reel,shelf,tear,metrics,month,soft,neon,issue,quest,mini,sketch,loft'
$run=Join-Path $PSScriptRoot 'verify_themes.ps1'
$pages='today,review,chat,profile'
& $run -Themes $themes -Pages $pages -Gallery collection
& $run -Themes $themes -Pages $pages -Gallery collection-large -Modes dark -Sizes '320x720,840x760' -TextScale 1.5
& $run -Themes $themes -Gallery collection-short -Modes light -Sizes '568x320,320x568'
& $run -Themes $themes -Gallery collection-details -Collection -Details -Modes light
& $run -Themes $themes -Gallery collection-blind -Blind -Modes light -Sizes '390x844'
python -X utf8 (Join-Path $PSScriptRoot 'flagship_report.py') --collection
if($LASTEXITCODE -ne 0){throw 'Collection validation failed'}
