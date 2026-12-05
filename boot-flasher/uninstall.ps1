# Removes the It5702Recovery boot service and its files under Program Files. Must be run as administrator.
# Does not touch the log/state files next to this script (flash_log.txt, service_log.txt, flash_state.json).
$ErrorActionPreference = 'Stop'
$dir  = Split-Path -Parent $MyInvocation.MyCommand.Path
$log  = Join-Path $dir 'install_log.txt'
$name = 'It5702Recovery'
$inst = Join-Path $env:ProgramFiles $name
function Log([string]$s) {
    $line = (Get-Date -Format 'HH:mm:ss') + '  ' + $s
    Write-Host $line
    Add-Content -Path $log -Value $line -Encoding UTF8
}
Log ('==== ' + (Get-Date -Format 'yyyy-MM-dd') + ' uninstall ====')
try {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    if (-not ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'must be run as administrator' }
    $svc = Get-Service -Name $name -ErrorAction SilentlyContinue
    if ($svc) {
        if ($svc.Status -ne 'Stopped') { Stop-Service -Name $name -Force; (Get-Service -Name $name).WaitForStatus('Stopped', [TimeSpan]::FromSeconds(30)) }
        $o = & (Join-Path $env:SystemRoot 'System32\sc.exe') delete $name
        Log ('service deleted: ' + (($o | Where-Object { $_ }) -join ' '))
    } else { Log 'service is not installed' }
    # if a discrete GPU is still disabled from the flash, enable it again
    foreach ($d in @(Get-PnpDevice -Class Display -PresentOnly | Where-Object { $_.InstanceId -match '^PCI\\VEN_(10DE|1002)&' -and $_.Status -ne 'OK' })) {
        try { Enable-PnpDevice -InstanceId $d.InstanceId -Confirm:$false; Log ('discrete GPU re-enabled: ' + $d.FriendlyName) }
        catch { Log ('discrete GPU could NOT be re-enabled: ' + $d.FriendlyName + ' - ' + $_.Exception.Message) }
    }
    if (Test-Path $inst) { Remove-Item -Recurse -Force $inst -Confirm:$false; Log ('folder deleted: ' + $inst) }
    Log 'uninstall finished'
} catch {
    Log ('ERROR: ' + $_.Exception.Message)
    exit 1
}
