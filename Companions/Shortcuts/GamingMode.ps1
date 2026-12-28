$ErrorActionPreference = 'Stop'
$steam = (Get-ItemProperty 'HKCU:\Software\Valve\Steam').SteamExe
if (!(Test-Path -LiteralPath $steam -PathType Leaf) -or (Split-Path -Leaf $steam) -ne 'steam.exe') { throw 'Steam unavailable' }
Start-Process -FilePath $steam
& "$env:SystemRoot\System32\powercfg.exe" /setactive SCHEME_MIN
exit $LASTEXITCODE
