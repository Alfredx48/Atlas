$ErrorActionPreference = 'Stop'
$settings = Get-Content -LiteralPath "$PSScriptRoot\projects.json" -Raw | ConvertFrom-Json
& "$env:SystemRoot\System32\wsl.exe" -d $settings.distro -u $settings.user -- /bin/bash $settings.launcher backup
exit $LASTEXITCODE
