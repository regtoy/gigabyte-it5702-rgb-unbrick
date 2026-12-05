param(
    [ValidateSet('probe', 'write')][string]$Mode = 'probe',   # probe: started by hand, only queries the chip | write: runs automatically at boot and flashes
    [Parameter(Mandatory = $true)][string]$ImagePath,         # official firmware image for YOUR board (see README)
    [switch]$StartNow,                                        # run once right after installing (probe mode only)
    [switch]$DisableGpu,                                      # write mode: keep the discrete GPU (NVIDIA/AMD) disabled until the flash is over
    [switch]$AllowUntestedImage                               # accept an image other than the single one this tool was tested with
)
# Installs the It5702Recovery boot service. Must be run as administrator (Windows PowerShell 5.1).
# The files are copied to "Program Files\It5702Recovery" (writable by administrators only, because the service runs as
# SYSTEM); logs and the state file are written to the folder of this script. To remove: uninstall.ps1
$ErrorActionPreference = 'Stop'
$dir  = Split-Path -Parent $MyInvocation.MyCommand.Path
$log  = Join-Path $dir 'install_log.txt'
$name = 'It5702Recovery'
$inst = Join-Path $env:ProgramFiles $name
$TESTED_SHA = 'A5843456870C4C4142DEBE87952FDC4E2EF6D46ABE36E65ED9D2B103C8D7FC5F'   # 5702_V1.10.2_700S_XTREME_MCU1.bin
function Log([string]$s) {
    $line = (Get-Date -Format 'HH:mm:ss') + '  ' + $s
    Write-Host $line
    Add-Content -Path $log -Value $line -Encoding UTF8
}
# (Deliberately not named "Sc": in PowerShell "sc" is an alias of Set-Content and aliases win over functions.)
function Invoke-ScExe([string]$arguments) {
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = Join-Path $env:SystemRoot 'System32\sc.exe'; $psi.Arguments = $arguments
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true; $psi.RedirectStandardOutput = $true
    $p = [Diagnostics.Process]::Start($psi)
    $o = $p.StandardOutput.ReadToEnd(); $p.WaitForExit()
    return @{ code = $p.ExitCode; out = $o.Trim() }
}
Log ('==== ' + (Get-Date -Format 'yyyy-MM-dd') + ' install; mode=' + $Mode + ' ====')
try {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    if (-not ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'must be run as administrator' }
    if ($StartNow -and $Mode -ne 'probe') { throw '-StartNow is only for probe mode (writing happens at boot only)' }
    if ($DisableGpu -and $Mode -ne 'write') { throw '-DisableGpu is only for write mode' }
    foreach ($f in 'flash.ps1', 'service.cs') { if (-not (Test-Path (Join-Path $dir $f))) { throw ('missing file: ' + $f) } }

    # ---- the image: size, internal checksum, identity
    if (-not (Test-Path -LiteralPath $ImagePath)) { throw ('image not found: ' + $ImagePath) }
    $img = (Resolve-Path -LiteralPath $ImagePath).Path
    $bytes = [IO.File]::ReadAllBytes($img)
    if ($bytes.Length -ne 0x1F800) { throw ('image size is {0} bytes, expected 129024 (0x1F800)' -f $bytes.Length) }
    $s = 0
    for ($i = 0x2000; $i -lt 0x1F7FE; $i++) { $s = ($s + $bytes[$i]) -band 0xFFFF }
    $s = ($s + 0x1FE + ($bytes[0x1F7FE] * 256) + $bytes[0x1F7FF]) -band 0xFFFF
    if ($s -ne 0) { throw 'the image''s own checksum does not add up - not an intact IT5701/IT5702 image' }
    $sha = (Get-FileHash -LiteralPath $img -Algorithm SHA256).Hash
    $hdrName = ([Text.Encoding]::ASCII.GetString($bytes, 0x2014, 0x1C) -split "`0")[0].Trim()
    $fwc = [BitConverter]::ToUInt32($bytes, 0x2034)
    Log ('image: {0}' -f (Split-Path -Leaf $img))
    Log ('   header name="{0}" FWC=0x{1:X8} SHA-256={2}' -f $hdrName, $fwc, $sha)
    if ($sha -ne $TESTED_SHA) {
        if (-not $AllowUntestedImage) { throw 'this is not the image the tool was tested with (5702_V1.10.2_700S_XTREME_MCU1.bin). If it is the right image for your board, repeat with -AllowUntestedImage - you are then in untested territory.' }
        Log 'WARNING: this image was never written by this tool on real hardware (-AllowUntestedImage given)'
    }

    # ---- build the service executable from source if needed
    $exe = Join-Path $dir ($name + '.exe')
    $src = Join-Path $dir 'service.cs'
    if (-not (Test-Path $exe) -or (Get-Item $exe).LastWriteTime -lt (Get-Item $src).LastWriteTime) {
        $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
        if (-not (Test-Path $csc)) { throw 'csc.exe (.NET Framework 4.x, part of Windows) not found - cannot build the service' }
        $o = & $csc /nologo /target:exe ('/out:' + $exe) /r:System.ServiceProcess.dll $src
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path $exe)) { throw ('building the service failed: ' + (($o | Out-String).Trim())) }
        Log 'service executable built from service.cs'
    }

    $svc = Get-Service -Name $name -ErrorAction SilentlyContinue
    if ($svc -and $svc.Status -ne 'Stopped') {
        Log 'service is running - stopping it'
        Stop-Service -Name $name -Force
        (Get-Service -Name $name).WaitForStatus('Stopped', [TimeSpan]::FromSeconds(30))
    }
    New-Item -ItemType Directory -Force $inst | Out-Null
    Copy-Item (Join-Path $dir 'flash.ps1') (Join-Path $inst 'flash.ps1') -Force
    Copy-Item $exe (Join-Path $inst ($name + '.exe')) -Force
    Copy-Item -LiteralPath $img (Join-Path $inst 'image.bin') -Force
    Set-Content -Path (Join-Path $inst 'image.sha256') -Value $sha -Encoding ASCII
    Set-Content -Path (Join-Path $inst 'mode.txt') -Value $Mode -Encoding ASCII
    Log ('files copied to: ' + $inst)

    if ($DisableGpu) {
        # No display driver for the discrete card during the flash: a hiccup on the PCIe x16 link cannot turn into a
        # TDR (0x116) crash. Windows runs on the basic display driver (low resolution) meanwhile. The service re-enables
        # the card when it is done; by hand: enable-gpu.cmd
        # This happens BEFORE the service is switched to write mode: if the screen does not come back, the card is
        # re-enabled and the install is aborted.
        $gpuList = Join-Path $inst 'disabled_gpus.txt'
        $gpus = @(Get-PnpDevice -Class Display -PresentOnly | Where-Object { $_.InstanceId -match '^PCI\\VEN_(10DE|1002)&' })
        if (-not $gpus.Count) { Log 'no discrete NVIDIA/AMD GPU found - nothing to disable' }
        else {
            foreach ($g in $gpus) {
                Add-Content -Path $gpuList -Value $g.InstanceId -Encoding ASCII
                Disable-PnpDevice -InstanceId $g.InstanceId -Confirm:$false
                Log ('discrete GPU disabled: ' + $g.FriendlyName)
            }
            Start-Sleep -Seconds 6
            foreach ($g in $gpus) { Log ('   status: ' + (Get-PnpDevice -InstanceId $g.InstanceId).Status + ' / problem code ' + (Get-PnpDevice -InstanceId $g.InstanceId).Problem) }
            $ans = -1
            try {
                $ans = (New-Object -ComObject WScript.Shell).Popup("The discrete graphics card has been disabled.`n`nIf you can see this window, press YES.`n`nWithout an answer within 60 seconds the card is re-enabled automatically and the install is aborted.", 60, 'IT5702 recovery - display check', 4 + 32 + 4096 + 65536)
            } catch { Log ('could not show the confirmation window: ' + $_.Exception.Message) }
            if ($ans -ne 6) {
                foreach ($g in $gpus) {
                    try { Enable-PnpDevice -InstanceId $g.InstanceId -Confirm:$false; Log ('discrete GPU re-enabled: ' + $g.FriendlyName) }
                    catch { Log ('discrete GPU could NOT be re-enabled: ' + $g.FriendlyName + ' - ' + $_.Exception.Message) }
                }
                if (Test-Path $gpuList) { Remove-Item $gpuList -Force -Confirm:$false }
                Set-Content -Path (Join-Path $inst 'mode.txt') -Value 'probe' -Encoding ASCII
                throw ('no display confirmation (answer=' + $ans + ') - GPU re-enabled, service was NOT put into write mode')
            }
            Log 'display confirmed - the discrete GPU stays disabled until the flash is over (to enable by hand: enable-gpu.cmd)'
        }
    }

    $start = if ($Mode -eq 'write') { 'auto' } else { 'demand' }
    $bin = '"\"{0}\" \"{1}\""' -f (Join-Path $inst ($name + '.exe')), $dir
    $verb = if ($svc) { 'config' } else { 'create' }
    # "MS Transactions" is the last group in the service load order list: after Windows' own grouped services.
    # (In practice ungrouped third-party services were already running when the service got its turn; the flasher
    # stops them explicitly.)
    $r = Invoke-ScExe ('{0} {1} binPath= {2} start= {3} group= "MS Transactions" depend= RpcSs obj= LocalSystem DisplayName= "IT5702 RGB recovery (temporary)"' -f $verb, $name, $bin, $start)
    if ($r.code -ne 0) { throw ('sc ' + $verb + ' failed: ' + $r.out) }
    [void](Invoke-ScExe ('description {0} "Temporary: rewrites the firmware of the IT5702 RGB controller at boot. Disables itself when done. Remove with uninstall.ps1"' -f $name))
    $q = (Invoke-ScExe ('qc ' + $name)).out
    Log ('service ' + $(if ($svc) { 'updated' } else { 'created' }) + '; start=' + $start)
    $q -split "`r?`n" | Where-Object { $_ -match 'START_TYPE|BINARY_PATH_NAME|LOAD_ORDER_GROUP|SERVICE_START_NAME' } | ForEach-Object { Log ('   ' + $_.Trim()) }

    if ($Mode -eq 'write') {
        # reset the attempt counter, keep the sector progress of an earlier run with the same image
        $sp = Join-Path $dir 'flash_state.json'
        $st = @{ image = $sha; boots = 0; result = ''; lastCode = 0; sectors = @{} }
        if (Test-Path $sp) {
            try {
                $j = Get-Content $sp -Raw | ConvertFrom-Json
                if ($j.image -eq $sha) { foreach ($p in $j.sectors.PSObject.Properties) { $st.sectors[$p.Name] = [string]$p.Value } }
            } catch { }
        }
        Set-Content -Path $sp -Value ($st | ConvertTo-Json -Depth 4 -Compress) -Encoding UTF8
        $stale = Join-Path $dir 'stopped_services.txt'
        if (Test-Path $stale) { Remove-Item $stale -Force -Confirm:$false }
        Log ('attempt counter reset (sectors already processed: ' + $st.sectors.Count + ')')
        $hb = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' -ErrorAction SilentlyContinue).HiberbootEnabled
        if ($hb -eq 1) { Log 'NOTE: Fast Startup is on. Shutting down from the Start menu is not enough; do a FULL shutdown with "shutdown /s /t 0".' }
        Log 'READY: full shutdown + full power cut + boot. Results will be in flash_log.txt and service_log.txt.'
    }

    if ($StartNow) {
        $r = Invoke-ScExe ('start ' + $name)
        Log ('service started (exit=' + $r.code + ')')
        $end = (Get-Date).AddSeconds(240)
        do { Start-Sleep -Milliseconds 1000; $stt = (Get-Service -Name $name).Status } while ($stt -ne 'Stopped' -and (Get-Date) -lt $end)
        Log ('service status: ' + $stt)
    }
    Log 'install finished'
} catch {
    Log ('ERROR: ' + $_.Exception.Message)
    exit 1
}
