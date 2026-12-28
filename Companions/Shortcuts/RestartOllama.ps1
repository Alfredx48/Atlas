$ErrorActionPreference = 'Stop'
$folder = "$env:LOCALAPPDATA\Programs\Ollama"
$app = "$folder\ollama app.exe"
if (!(Test-Path -LiteralPath $app)) { throw 'Ollama unavailable' }
foreach ($file in @($app, "$folder\ollama.exe")) {
    Get-Process -Name ([IO.Path]::GetFileNameWithoutExtension($file)) -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -eq $file } | ForEach-Object { $_.Kill(); $_.WaitForExit(5000) | Out-Null }
}
Start-Process -FilePath $app
foreach ($attempt in 1..20) {
    Start-Sleep -Seconds 1
    try {
        if ((Invoke-RestMethod 'http://127.0.0.1:11434/api/version' -TimeoutSec 2).version) { exit 0 }
    } catch {}
}
throw 'Ollama did not become ready'
