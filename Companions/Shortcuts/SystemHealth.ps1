$ErrorActionPreference = 'Stop'
$os = Get-CimInstance Win32_OperatingSystem
$cpu = (Get-CimInstance Win32_Processor | Measure-Object LoadPercentage -Average).Average
$report = @(
    "System health - $(Get-Date)"
    "CPU utilization: $cpu%"
    "RAM used: $([Math]::Round(100*(1-$os.FreePhysicalMemory/$os.TotalVisibleMemorySize)))%"
    Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' | ForEach-Object { "$($_.DeviceID) free: $([Math]::Round($_.FreeSpace/1GB,1)) GiB" }
    if (Test-Path "$env:SystemRoot\System32\nvidia-smi.exe") {
        & "$env:SystemRoot\System32\nvidia-smi.exe" --query-gpu=name,utilization.gpu,temperature.gpu --format=csv
    }
)
$report | Set-Content -LiteralPath "$PSScriptRoot\health.txt"
Start-Process "$env:SystemRoot\System32\notepad.exe" -ArgumentList ('"' + "$PSScriptRoot\health.txt" + '"')
