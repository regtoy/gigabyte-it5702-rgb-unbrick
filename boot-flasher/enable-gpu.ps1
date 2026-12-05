# Re-enables the discrete GPU (NVIDIA/AMD) that install.ps1 -DisableGpu disabled. Must be run as administrator.
$ErrorActionPreference = 'Stop'
$dir  = Split-Path -Parent $MyInvocation.MyCommand.Path
$log  = Join-Path $dir 'install_log.txt'
$list = Join-Path $env:ProgramFiles 'It5702Recovery\disabled_gpus.txt'
function Log([string]$s) {
    $line = (Get-Date -Format 'HH:mm:ss') + '  ' + $s
    Write-Host $line
    Add-Content -Path $log -Value $line -Encoding UTF8
}
Log ('==== ' + (Get-Date -Format 'yyyy-MM-dd') + ' re-enable discrete GPU ====')
try {
    $devs = @(Get-PnpDevice -Class Display -PresentOnly | Where-Object { $_.InstanceId -match '^PCI\\VEN_(10DE|1002)&' })
    if (-not $devs.Count) { Log 'no discrete GPU found' }
    foreach ($d in $devs) {
        if ($d.Status -eq 'OK') { Log ('already enabled: ' + $d.FriendlyName) }
        else { Enable-PnpDevice -InstanceId $d.InstanceId -Confirm:$false; Log ('enabled: ' + $d.FriendlyName) }
    }
    if (Test-Path $list) { Remove-Item $list -Force -Confirm:$false }
    Log 'finished'
} catch {
    Log ('ERROR: ' + $_.Exception.Message)
    exit 1
}
