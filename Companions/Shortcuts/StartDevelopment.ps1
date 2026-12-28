$ErrorActionPreference = 'Stop'
$settings = Get-Content -LiteralPath "$PSScriptRoot\projects.json" -Raw | ConvertFrom-Json
$editor = "$env:LOCALAPPDATA\Programs\Microsoft VS Code\Code.exe"
$t3 = (Get-Content -LiteralPath "$PSScriptRoot\coding.txt" -Raw).Trim()
if (!(Test-Path -LiteralPath $editor) -or !(Test-Path -LiteralPath $t3)) { throw 'Editor missing' }
& "$env:SystemRoot\System32\wsl.exe" -d $settings.distro -u $settings.user -- /bin/bash $settings.launcher dashboard
if ($LASTEXITCODE) { throw 'Dashboard unavailable' }
Start-Process -FilePath $t3
Start-Process -FilePath $editor -ArgumentList @('--remote', "wsl+$($settings.distro)", $settings.project)
Start-Process 'http://127.0.0.1:43827/'
