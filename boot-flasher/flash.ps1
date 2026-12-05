param(
    [switch]$Boot,                    # called by the boot service (while the service is still "starting" and holds back the service manager)
    [switch]$PostBoot,                # after the service reported "running": restart what was stopped, check USB
    [switch]$ProbeOnly,               # only check whether the chip answers; write nothing
    [string]$ImagePath = '',          # firmware image; default: image.bin next to this script
    [string]$WorkDir = '',            # folder for the log and state files (default: this script's folder)
    [switch]$Simulate,                # no hardware: run against the built-in fake chip
    [string]$SimDir = '',
    [int]$SimSilentAfter = 0,         # simulation: the fake chip goes silent after the Nth transaction (0 = never)
    [int]$SimFailAt = 0,              # simulation: only the Nth transaction fails (transient bus error)
    [switch]$SimNoise,                # simulation: inject 1->0 bit errors into reads
    [switch]$SimLowerCorrupt,         # simulation: real corruption in the lower region (0x2000-0xF7FF)
    [int]$TimeLimitSec = 90
)
# ITE IT5702 RGB controller firmware flasher (written for and tested on: Gigabyte Z790 AORUS XTREME, MCU1).
# - Writes only 0x2000..0x1F7FF. The boot block (0x0000-0x1FFF) is NEVER touched.
# - The command sequence is the same one the vendor tool (ITERHPGen) uses.
# - Every sector is read back and verified; progress is saved to disk, an interrupted run resumes where it stopped.
# - At the end the chip's own checksum query must answer 00; only then the chip is reset.
# - In boot mode NO WMI/CIM is used and NO service is started: the Windows service manager is locked at that point.
$ErrorActionPreference = 'Stop'
$dir     = Split-Path -Parent $MyInvocation.MyCommand.Path
$imgPath = if ($ImagePath) { $ImagePath } else { Join-Path $dir 'image.bin' }
# The only image this tool has written to real hardware (5702_V1.10.2_700S_XTREME_MCU1.bin):
$TESTED_SHA = 'A5843456870C4C4142DEBE87952FDC4E2EF6D46ABE36E65ED9D2B103C8D7FC5F'
$IMG_SHA = ''
if (Test-Path -LiteralPath $imgPath) { try { $IMG_SHA = (Get-FileHash -LiteralPath $imgPath -Algorithm SHA256).Hash } catch { } }
$pinFile = Join-Path $dir 'image.sha256'             # written by install.ps1: the image must not change between install and boot
$workDir = $dir
if ($WorkDir) { $workDir = $WorkDir }
if ($Simulate) {
    if (-not $SimDir) { throw '-Simulate needs -SimDir' }
    $workDir = $SimDir
}
$log       = Join-Path $workDir 'flash_log.txt'
$statePath = Join-Path $workDir 'flash_state.json'
$stopList  = Join-Path $workDir 'stopped_services.txt'
$idCache   = Join-Path $dir 'i2c_id.txt'
$gpuList   = Join-Path $dir 'disabled_gpus.txt'      # instance IDs of discrete GPUs disabled by install.ps1 -DisableGpu
$scExe     = Join-Path $env:SystemRoot 'System32\sc.exe'
$SVC_NAME  = 'It5702Recovery'
$I2C_BUS   = 'I2C1'                                  # Rhproxy bus name the chip sits on (Z790 AORUS XTREME)
$I2C_ADDR  = 0x5B                                    # ITE upgrade-mode ("pre-defined") address
$USB_ID    = 'VID_048D&PID_5702'                     # how the controller shows up on USB once its main firmware runs
$MAX_BOOT  = 3
$BASE = 0x2000; $IMG_END = 0x1F800; $SEC = 0x400; $SPLIT = 0xF800
# Sectors whose address turns into a boot block address (0x0000-0x1FFF) if a single bit of the A2 address byte is corrupted
$RISK_LO = 0x10000; $RISK_HI = 0x12000
$script:txCount = 0
$script:softErr = 0
$script:t0 = Get-Date

# Programs/services that talk to sensors, RGB or the same I2C bus and may collide with the flash.
$ProcPatterns = @(
    'CPUZ', 'CPUZ_x64', 'GPU-Z*', 'GCC', 'aida64', 'ComputerZ_CN', 'ComputerZService', 'ComputerZTray',
    'GBT_DL_LIB', 'RGBFusion*', 'SIV*', 'EasyTune*', 'AORUS*', 'AppCenter',
    'HWiNFO*', 'HWMonitor*', 'OpenHardwareMonitor*', 'LibreHardwareMonitor*', 'FanControl',
    'MSIAfterburner', 'RTSS', 'ThrottleStop', 'SpeedFan', 'ZenTimings', 'AMDRyzenMaster*',
    'iCUE*', 'Corsair*', 'Razer*', 'Rz*', 'OpenRGB', 'SignalRgb*', 'ArmouryCrate*', 'LightingService',
    'MSI.Central*', 'MysticLight*', 'NZXT CAM', 'L-Connect*', 'SteelSeriesGG*', 'TT RGB Plus*',
    'ProcessLasso', 'ProcessGovernor',
    'FURYController*', 'lghub*', 'logi_lamparray*', 'MSI_*', 'OLEDDisplayService', 'GigabyteUpdateService',
    'AiOCCheckHwCmd', 'NVIDIA*', 'nvsphelper64', 'nvcontainer', 'NVDisplay.Container', 'sunshine*',
    'VirtualDesktop*', 'PresentMon*',
    'CC_Engine_x64', 'esrv', 'esrv_svc', 'SurSvc', 'collector_service', 'telemetry_agent', 'ipf_uf', 'ipfsvc', 'ITERHPGen'
)
$SvcPatterns = @(
    'GBTECService', 'EasyTuneEngineService', 'GigabyteUpdateService', 'GCC*', 'RGBFusion*', 'SIV*',
    'CorsairService', 'CorsairCpuIdService', 'CorsairDeviceListerService', 'CorsairLLAService',
    'CorsairMsiPluginService', 'iCUE*', 'Razer*', 'RzActionSvc',
    'logi_lamparray_service', 'LightingService', 'ArmouryCrateService', 'MSI_Center_Service',
    'Mystic_Light_Service', 'OpenRGB*', 'SignalRgb*', 'NZXT*', 'ProcessGovernor', 'XTU3SERVICE',
    'FURYController_Service', 'MSI_Case_Service', 'LGHUBUpdaterService', 'HapticService',
    'NVDisplay.ContainerLocalSystem', 'NvContainerLocalSystem', 'SunshineService', 'VirtualDesktop.Service.exe',
    'PresentMonSharedService', 'IntelGraphicsSoftwareService',
    'wuauserv', 'UsoSvc', 'BITS',
    'FvSvc', 'CortexLauncherService', 'ESRV_SVC_QUEENCREEK', 'SystemUsageReportSvc_QUEENCREEK',
    'IntelCollectorService', 'IntelTelemetryAgent', 'dptftcs', 'ipfsvc'
)
function Match-Any([string]$name, [string[]]$patterns) {
    foreach ($p in $patterns) { if ($name -like $p) { return $true } }
    return $false
}

function Log([string]$s) {
    $line = (Get-Date -Format 'HH:mm:ss.fff') + '  ' + $s
    Write-Host $line
    $fs = New-Object IO.FileStream($log, [IO.FileMode]::Append, [IO.FileAccess]::Write, [IO.FileShare]::Read, 4096, [IO.FileOptions]::WriteThrough)
    try { $b = [Text.Encoding]::UTF8.GetBytes($line + "`r`n"); $fs.Write($b, 0, $b.Length); $fs.Flush($true) } finally { $fs.Close() }
}
function Save-Text([string]$path, [string]$text) {
    $fs = New-Object IO.FileStream($path, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::Read, 4096, [IO.FileOptions]::WriteThrough)
    try { $b = [Text.Encoding]::UTF8.GetBytes($text); $fs.Write($b, 0, $b.Length); $fs.Flush($true) } finally { $fs.Close() }
}
# Runs a helper program with a time limit; on timeout kills it and returns $null (so nothing can hang the boot).
function Run-Exe([string]$exe, [string]$arguments, [int]$timeoutMs) {
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = $exe; $psi.Arguments = $arguments
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true; $psi.RedirectStandardOutput = $true
    $p = [Diagnostics.Process]::Start($psi)
    $task = $p.StandardOutput.ReadToEndAsync()
    if (-not $p.WaitForExit($timeoutMs)) { try { $p.Kill() } catch { }; return $null }
    if (-not $task.Wait(5000)) { return '' }
    return [string]$task.Result
}
# Is the controller visible on USB (without WMI)? $null = could not query.
function Usb-Present {
    $o = Run-Exe (Join-Path $env:SystemRoot 'System32\pnputil.exe') '/enum-devices /connected' 20000
    if ($null -eq $o -or $o.Length -lt 100) { return $null }
    return [bool]($o -match [regex]::Escape($USB_ID))
}
function Usb-Text { $u = Usb-Present; if ($null -eq $u) { return 'could not query' } elseif ($u) { return 'YES' } else { return 'no' } }
# Changes the service start type directly in the registry and flushes it (works while the service manager is locked).
function Set-SvcStart([int]$v) {
    try {
        $k = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SYSTEM\CurrentControlSet\Services\' + $SVC_NAME, $true)
        if ($null -eq $k) { return $false }
        $k.SetValue('Start', $v, [Microsoft.Win32.RegistryValueKind]::DWord); $k.Flush(); $k.Close()
        return $true
    } catch { return $false }
}
function Conflict-Procs {
    return @(Get-Process -ErrorAction SilentlyContinue | Where-Object { Match-Any $_.ProcessName $ProcPatterns } | ForEach-Object { $_.ProcessName } | Sort-Object -Unique)
}
# Stops the conflicting services found running at boot (start types are not changed), then kills leftover processes.
function Stop-Conflicts {
    $svcs = @(Get-Service | Where-Object { $_.Status -ne 'Stopped' -and (Match-Any $_.Name $SvcPatterns) } | ForEach-Object { $_.Name })
    foreach ($n in $svcs) {
        Add-Content -Path $stopList -Value $n -Encoding ASCII
        [void](Run-Exe $scExe ('stop "' + $n + '"') 8000)
    }
    if ($svcs.Count) {
        $end = (Get-Date).AddSeconds(15)
        do {
            Start-Sleep -Milliseconds 500
            $left = @($svcs | Where-Object { (Get-Service -Name $_ -ErrorAction SilentlyContinue).Status -ne 'Stopped' })
        } while ($left.Count -gt 0 -and (Get-Date) -lt $end)
        Log ('stopped services: ' + ($svcs -join ', ') + $(if ($left.Count) { ' | not stopped within 15 s: ' + ($left -join ', ') }))
    }
    foreach ($p in @(Get-Process -ErrorAction SilentlyContinue | Where-Object { Match-Any $_.ProcessName $ProcPatterns })) {
        try { Stop-Process -Id $p.Id -Force -ErrorAction Stop; Log ('process killed: {0} (pid={1})' -f $p.ProcessName, $p.Id) }
        catch { Log ('process could NOT be killed: {0} - {1}' -f $p.ProcessName, $_.Exception.Message) }
    }
}

# ---------------------------------------------------------------- fake chip (only with -Simulate)
class FakeChip {
    [byte[]]$F; [bool]$Cs = $true; [int]$Mode = 0; [int]$RAddr = 0; [int]$MAddr = 0
    [bool]$Wel = $false; [int]$Aai = 0; [int]$AaiAddr = 0; [int]$Busy = 0; [int]$Pending = 0; [int]$PAddr = 0
    [int]$Tx = 0; [int]$SilentAfter = 0; [int]$FailAt = 0; [bool]$Gone = $false; [bool]$Noise = $false; [int]$Fa = 0xEE
    [System.Random]$Rnd; [string]$Persist
    FakeChip([byte[]]$f, [int]$silentAfter, [int]$failAt, [bool]$noise, [string]$persist) {
        $this.F = $f; $this.SilentAfter = $silentAfter; $this.FailAt = $failAt; $this.Noise = $noise; $this.Persist = $persist
        $this.Rnd = New-Object System.Random 12345
    }
    [object] Res([int]$n, [bool]$ok) {
        if ($ok) { return [pscustomobject]@{ Status = 'FullTransfer'; BytesTransferred = $n } }
        return [pscustomobject]@{ Status = 'PartialTransfer'; BytesTransferred = 0 }
    }
    [bool] Dead() {
        $this.Tx++
        if ($this.Gone) { return $true }
        if ($this.FailAt -gt 0 -and $this.Tx -eq $this.FailAt) { return $true }
        if ($this.SilentAfter -gt 0 -and $this.Tx -gt $this.SilentAfter) { return $true }
        return $false
    }
    [int] Sum() {
        $s = 0
        for ($i = 0x2000; $i -lt 0x1F7FE; $i++) { $s = ($s + $this.F[$i]) -band 0xFFFF }
        return ($s + 0x1FE + ($this.F[0x1F7FE] * 256) + $this.F[0x1F7FF]) -band 0xFFFF
    }
    [void] Commit() {
        # the pending SPI command takes effect when CS# goes high
        if ($this.Pending -eq 0x06) { $this.Wel = $true; $this.Aai = 0 }
        elseif ($this.Pending -eq 0x04) { $this.Wel = $false; $this.Aai = 0 }
        elseif ($this.Pending -eq 0xD7) {
            if ($this.Wel) {
                # NO protection is assumed: an address inside the boot block erases it too (the script must never do that)
                $b = $this.PAddr -band (-bnot 0x3FF)
                for ($i = $b; $i -lt ($b + 0x400); $i++) { $this.F[$i] = 0xFF }
                $this.Busy = 2
            }
            $this.Wel = $false
        }
        $this.Pending = 0
    }
    [void] Prog([byte]$v) {
        if ($this.Wel -and $this.AaiAddr -ge 0 -and $this.AaiAddr -lt 0x20000) { $this.F[$this.AaiAddr] = $this.F[$this.AaiAddr] -band $v }
        $this.AaiAddr++
    }
    [object] WritePartial([byte[]]$b) {
        if ($this.Dead()) { return $this.Res(0, $false) }
        $c = $b[0]
        if ($c -eq 0x17) { $this.Commit(); $this.Cs = $true; $this.Mode = 0 }
        elseif ($c -eq 0x18 -and $b.Length -ge 2) {
            $op = $b[1]; $this.Cs = $false
            if ($op -eq 0x05) { $this.Mode = 5 }
            elseif ($op -eq 0x0B -and $b.Length -ge 6) { $this.RAddr = ([int]$b[2] -shl 16) -bor ([int]$b[3] -shl 8) -bor [int]$b[4]; $this.Mode = 0x0B }
            elseif ($op -eq 0x06 -or $op -eq 0x04) { $this.Pending = $op }
            elseif ($op -eq 0xD7 -and $b.Length -ge 5) { $this.Pending = 0xD7; $this.PAddr = ([int]$b[2] -shl 16) -bor ([int]$b[3] -shl 8) -bor [int]$b[4] }
            elseif ($op -eq 0xAD) {
                if ($this.Aai -eq 0 -and $b.Length -ge 7) {
                    $this.AaiAddr = ([int]$b[2] -shl 16) -bor ([int]$b[3] -shl 8) -bor [int]$b[4]
                    $this.Prog($b[5]); $this.Prog($b[6]); $this.Aai = 2
                } elseif ($this.Aai -ne 0 -and $b.Length -ge 4) { $this.Prog($b[2]); $this.Prog($b[3]); $this.Aai += 2 }
            }
        }
        elseif ($c -eq 0xAD) {
            if ($this.Aai -ge 2) { for ($i = 1; $i -lt $b.Length; $i++) { $this.Prog($b[$i]); $this.Aai++ }; $this.Mode = 5 }
        }
        elseif ($c -eq 0xFA) { $this.Cs = $true; if ($this.Sum() -band 0xFF) { $this.Fa = 0xEE } else { $this.Fa = 0x00 }; $this.Mode = 0xFA }
        elseif ($c -eq 0x14 -and $b.Length -ge 4) { $this.MAddr = ([int]$b[1] -shl 16) -bor ([int]$b[2] -shl 8) -bor [int]$b[3] }
        elseif ($c -eq 0x16) { $this.Mode = 0x16 }
        elseif ($c -eq 0x5A -and $b.Length -ge 2 -and $b[1] -eq 0xA5) { if (($this.Sum() -band 0xFF) -eq 0) { $this.Gone = $true } }
        if ($this.Persist) { [IO.File]::WriteAllBytes($this.Persist, $this.F) }
        return $this.Res($b.Length, $true)
    }
    [object] ReadPartial([byte[]]$buf) {
        if ($this.Dead()) { return $this.Res(0, $false) }
        for ($i = 0; $i -lt $buf.Length; $i++) {
            $v = 0
            if ($this.Mode -eq 5) { if ($this.Busy -gt 0) { $v = 1; $this.Busy-- }; if ($this.Wel) { $v = $v -bor 2 } }
            elseif ($this.Mode -eq 0x0B) { $v = $this.F[$this.RAddr -band 0x1FFFF]; $this.RAddr++ }
            elseif ($this.Mode -eq 0x16) { $v = $this.F[$this.MAddr -band 0x1FFFF]; $this.MAddr++ }
            elseif ($this.Mode -eq 0xFA) { $v = $this.Fa }
            if ($this.Noise -and $this.Mode -ne 5 -and $this.Mode -ne 0xFA -and $this.Rnd.Next(160) -eq 0) { $v = $v -band (-bnot (1 -shl $this.Rnd.Next(8))) -band 0xFF }
            $buf[$i] = [byte]$v
        }
        return $this.Res($buf.Length, $true)
    }
    [void] Dispose() {}
}

# ---------------------------------------------------------------- state file
function Load-State {
    if (Test-Path $statePath) {
        try {
            $j = Get-Content $statePath -Raw | ConvertFrom-Json
            if ($IMG_SHA -and $j.image -eq $IMG_SHA) {
                $st = @{ image = $IMG_SHA; boots = [int]$j.boots; result = [string]$j.result; lastCode = [int]$j.lastCode; sectors = @{} }
                foreach ($p in $j.sectors.PSObject.Properties) { $st.sectors[$p.Name] = [string]$p.Value }
                return $st
            }
        } catch { }
    }
    return @{ image = $IMG_SHA; boots = 0; result = ''; lastCode = 0; sectors = @{} }
}
function Save-State($st) { Save-Text $statePath ($st | ConvertTo-Json -Depth 4 -Compress) }
function Key([int]$a) { return ('{0:X5}' -f $a) }

# ---------------------------------------------------------------- post-boot step (after the service reported "running")
if ($PostBoot) {
    Log '---- post-boot ----'
    try {
        $state = Load-State
        if (Test-Path $stopList) {
            foreach ($n in (Get-Content $stopList | Where-Object { $_ } | Sort-Object -Unique)) {
                $res = 'no answer'
                foreach ($k in 1..9) {      # until the boot has finished the service manager may answer "locked" (1055)
                    $o = Run-Exe $scExe ('start "' + $n + '"') 30000
                    if ($null -eq $o) { $res = 'timed out' }
                    elseif ($o -match '1055') { $res = 'service manager locked'; Start-Sleep -Seconds 10; continue }
                    elseif ($o -match '1056') { $res = 'already running' }
                    elseif ($o -match 'FAILED|BA.ARISIZ') { $res = 'could not start: ' + (($o -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -First 2) -join ' ') }
                    else { $res = 'started' }
                    break
                }
                Log ('restart: {0} -> {1}' -f $n, $res)
            }
            Remove-Item $stopList -Force -Confirm:$false
        }
        if ($state.result -eq 'done' -or [int]$state.boots -ge $MAX_BOOT) {
            [void](Set-SvcStart 4)
            [void](Run-Exe $scExe ('config ' + $SVC_NAME + ' start= disabled') 15000)
            Log 'boot service disabled (job finished or attempt limit reached)'
        }
        if (Test-Path $gpuList) {
            # If the chip did not answer (code 2/3) and attempts remain, the GPU stays disabled for the next attempt; otherwise it is re-enabled.
            $retry = ($state.result -ne 'done' -and [int]$state.boots -lt $MAX_BOOT -and ([int]$state.lastCode -eq 2 -or [int]$state.lastCode -eq 3))
            if ($retry) {
                Log 'discrete GPU left DISABLED (for the next attempt). To enable it right now run enable-gpu.cmd'
            } else {
                foreach ($gid in (Get-Content $gpuList | Where-Object { $_ } | Sort-Object -Unique)) {
                    if ($gid -notmatch '^PCI\\VEN_(10DE|1002)&[\w&\\]+$') { Log ('invalid device id skipped: ' + $gid); continue }
                    $o = Run-Exe (Join-Path $env:SystemRoot 'System32\pnputil.exe') ('/enable-device "' + $gid + '"') 90000
                    Log ('re-enabling discrete GPU: ' + $gid + ' -> ' + $(if ($null -eq $o) { 'timed out' } else { [string](($o -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -Last 1)) }))
                }
                Remove-Item $gpuList -Force -Confirm:$false
            }
        }
        Start-Sleep -Seconds 3
        Log ('USB ' + $USB_ID + ' present: ' + (Usb-Text))
        $cp = Conflict-Procs
        Log ('conflicting programs running now: ' + $(if ($cp.Count) { $cp -join ', ' } else { '(none)' }))
    } catch { Log ('post-boot error: ' + $_.Exception.Message) }
    Log 'post-boot finished'
    exit 0
}

# ---------------------------------------------------------------- I2C primitives
class ChipSilent : System.Exception { ChipSilent([string]$m) : base($m) {} }
class SectorError : System.Exception { SectorError([string]$m) : base($m) {} }
class BusUnreliable : System.Exception { BusUnreliable([string]$m) : base($m) {} }
class EarlyExit : System.Exception { EarlyExit([string]$m) : base($m) {} }

function TxW([byte[]]$b) {
    $script:txCount++
    $r = $dev.WritePartial($b)
    return ("$($r.Status)" -eq 'FullTransfer' -and $r.BytesTransferred -eq $b.Length)
}
function TxR([int]$n) {
    $script:txCount++
    $buf = New-Object byte[] $n
    $r = $dev.ReadPartial($buf)
    if ("$($r.Status)" -eq 'FullTransfer' -and $r.BytesTransferred -eq $n) { return , $buf }
    return $null
}
function MustW([byte[]]$b, [string]$what) { if (-not (TxW $b)) { throw [SectorError]::new($what + ' not accepted') } }
function CsHigh { MustW ([byte[]](0x17, 0x00)) 'CS' }
function Spi([byte]$op, [byte[]]$data, [string]$what) {
    CsHigh
    $b = New-Object byte[] (2 + $data.Length)
    $b[0] = 0x18; $b[1] = $op
    if ($data.Length) { [Array]::Copy($data, 0, $b, 2, $data.Length) }
    MustW $b $what
}
$NONE = New-Object byte[] 0
function Spi-Status {
    Spi 0x05 $NONE 'status'
    $r = TxR 1
    if ($null -eq $r) { throw [SectorError]::new('status could not be read') }
    return [int]$r[0]
}
function Wait-Wel {
    $end = (Get-Date).AddMilliseconds(1000)
    do { if ((Spi-Status) -band 2) { return } } while ((Get-Date) -lt $end)
    throw [SectorError]::new('WEL bit did not set')
}
function Wait-Idle([int]$ms) {
    $end = (Get-Date).AddMilliseconds($ms)
    do {
        if (-not ((Spi-Status) -band 1)) { if (-not ((Spi-Status) -band 1)) { return } }   # must be seen idle twice in a row
    } while ((Get-Date) -lt $end)
    throw [SectorError]::new('BUSY bit did not clear')
}
function Addr3([int]$a) { return , ([byte[]]((($a -shr 16) -band 0xFF), (($a -shr 8) -band 0xFF), ($a -band 0xFF))) }
# Last line of defence: whatever the caller passes, no command goes to the boot block or outside the image.
function Assert-Range([int]$a) {
    if ($a -lt $BASE -or $a -ge $IMG_END -or ($a -band ($SEC - 1)) -ne 0) { throw ('INVALID ADDRESS 0x{0:X5} - no command sent' -f $a) }
}

function Erase-Sector([int]$a) {
    Assert-Range $a
    Spi 0x06 $NONE 'WREN'
    Wait-Wel
    Spi 0xD7 (Addr3 $a) 'erase'
    Wait-Idle 3000
    Spi 0x04 $NONE 'WRDI'
}
function Program-Sector([int]$a, [byte[]]$d) {
    Assert-Range $a
    if ($d.Length -ne $SEC) { throw 'sector data is not 1024 bytes' }
    Spi 0x06 $NONE 'WREN'
    Wait-Wel
    $first = New-Object byte[] 5
    $first[0] = ($a -shr 16) -band 0xFF; $first[1] = ($a -shr 8) -band 0xFF; $first[2] = $a -band 0xFF; $first[3] = $d[0]; $first[4] = $d[1]
    Spi 0xAD $first 'AAI start'
    Wait-Idle 1000
    CsHigh
    $off = 2
    foreach ($len in 198, 206, 206, 206, 206) {
        $b = New-Object byte[] ($len + 1)
        $b[0] = 0xAD
        [Array]::Copy($d, $off, $b, 1, $len)
        MustW $b ('AAI data 0x{0:X3}' -f $off)
        $off += $len
    }
    Spi 0x04 $NONE 'WRDI'
}
function Read-Sector([int]$a) {
    $out = New-Object byte[] $SEC
    for ($o = 0; $o -lt $SEC; $o += 0x100) {
        $h = New-Object byte[] 4
        $x = $a + $o
        $h[0] = ($x -shr 16) -band 0xFF; $h[1] = ($x -shr 8) -band 0xFF; $h[2] = $x -band 0xFF; $h[3] = 0
        Spi 0x0B $h 'read command'
        $r = TxR 0x100
        if ($null -eq $r) { throw [SectorError]::new('data could not be read') }
        [Array]::Copy($r, 0, $out, $o, 0x100)
    }
    CsHigh
    return , $out
}
# On the real bus only transient 1->0 read errors were observed. So: if the difference is only "missing bits",
# read again and OR the passes together; a difference that remains means the sector really differs.
function Verify-Sector([int]$a, [byte[]]$exp) {
    $acc = $null
    foreach ($pass in 1, 2, 3) {
        $r = Read-Sector $a
        if ($null -eq $acc) { $acc = $r } else { for ($i = 0; $i -lt $SEC; $i++) { $acc[$i] = $acc[$i] -bor $r[$i] } }
        $bad = 0; $extra = 0
        for ($i = 0; $i -lt $SEC; $i++) {
            if ($acc[$i] -ne $exp[$i]) { $bad++; if (($acc[$i] -band $exp[$i]) -ne $acc[$i]) { $extra++ } }
        }
        if ($bad -eq 0) { return @{ ok = $true; pass = $pass; bad = 0 } }
        if ($extra -gt 0) { return @{ ok = $false; pass = $pass; bad = $bad } }     # an extra 1 bit cannot be read noise
    }
    return @{ ok = $false; pass = 3; bad = $bad }
}
function Chip-Alive {
    foreach ($k in 1, 2, 3) { if (TxW ([byte[]](0x17, 0x00))) { return $true }; Start-Sleep -Milliseconds 150 }
    return $false
}
function Query-Checksum {
    if (-not (TxW ([byte[]](0xFA)))) { return -1 }
    Start-Sleep -Milliseconds 1500
    $r = TxR 1
    if ($null -eq $r) { return -1 }
    return [int]$r[0]
}

# ---------------------------------------------------------------- main flow
$dev = $null
$exitCode = 1
$state = Load-State
$realBoot = ($Boot -and -not $Simulate -and -not $ProbeOnly)
Log ('==== ' + (Get-Date -Format 'yyyy-MM-dd') + ' firmware flasher' + $(if ($Simulate) { ' (SIMULATION - no hardware)' }) + $(if ($ProbeOnly) { ' (PROBE ONLY)' }) + $(if ($Boot) { ' (BOOT)' }) + ' ====')
try {
    $who = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    $up  = [int]([Diagnostics.Stopwatch]::GetTimestamp() / [Diagnostics.Stopwatch]::Frequency)
    Log ('user={0} session={1} seconds since boot={2} safe mode={3}' -f $who, [Diagnostics.Process]::GetCurrentProcess().SessionId, $up, $(if ($env:SAFEBOOT_OPTION) { $env:SAFEBOOT_OPTION } else { 'no' }))

    if (-not $Simulate) {
        $q = Run-Exe $scExe 'query nvlddmkm' 8000
        $nv = if ($null -eq $q) { 'could not query' } elseif ($q -match 'STATE\s*:\s*4') { 'LOADED (running)' } elseif ($q -match 'STATE\s*:\s*1') { 'not loaded (stopped)' } else { 'absent / unknown' }
        Log ('NVIDIA display driver (nvlddmkm): ' + $nv)
    }
    if ($realBoot) {
        if ($state.result -eq 'done') {
            [void](Set-SvcStart 4)
            Log 'job was completed in an earlier run - service disabled, chip not touched'
            $exitCode = 0; throw [EarlyExit]::new('done')
        }
        $state.boots = [int]$state.boots + 1
        Save-State $state
        Log ('boot attempt {0} / {1}' -f $state.boots, $MAX_BOOT)
        if ($state.boots -ge $MAX_BOOT) {
            $okDis = Set-SvcStart 4
            Log ('last attempt: boot service disabled for the following boots (' + $(if ($okDis) { 'ok' } else { 'COULD NOT WRITE THE REGISTRY' }) + ')')
        }
    }

    if (-not $IMG_SHA) { throw ('image file not found or unreadable: ' + $imgPath + ' - nothing was done') }
    $img = [IO.File]::ReadAllBytes($imgPath)
    if ($img.Length -ne $IMG_END) { throw ('image size is {0} bytes, expected {1} - nothing was done' -f $img.Length, $IMG_END) }
    if (Test-Path $pinFile) {
        $pin = ([string](Get-Content $pinFile -Raw)).Trim()
        if ($pin -ne $IMG_SHA) { throw 'image does not match the SHA-256 recorded at install time - nothing was done' }
    }
    $s = 0
    for ($i = $BASE; $i -lt ($IMG_END - 2); $i++) { $s = ($s + $img[$i]) -band 0xFFFF }
    $s = ($s + 0x1FE + ($img[$IMG_END - 2] * 256) + $img[$IMG_END - 1]) -band 0xFFFF
    if ($s -ne 0) { throw 'the image''s own checksum does not add up - nothing was done' }
    Log ('image verified (size, checksum); SHA-256=' + $IMG_SHA + $(if ($IMG_SHA -eq $TESTED_SHA) { ' (the image this tool was tested with)' } else { ' (NOT the image this tool was tested with)' }))

    if ($Simulate) {
        $persist = Join-Path $workDir 'fake_flash.bin'
        if (Test-Path $persist) { $f = [IO.File]::ReadAllBytes($persist) }
        else {
            # mimic the state found in the real chip: new image up to 0xF800+612, then blank, then leftovers of an old firmware
            $f = New-Object byte[] 0x20000
            for ($i = 0; $i -lt 0x20000; $i++) { $f[$i] = 0xFF }
            [Array]::Copy($img, 0, $f, 0, 0xF800 + 612)
            for ($i = 0xFC00; $i -lt 0x14000; $i++) { $f[$i] = ($i * 7 + 3) -band 0xFF }
            if ($SimLowerCorrupt) { $f[0x5123] = $f[0x5123] -band 0x0F; $f[0x9000] = 0x00 }
            [IO.File]::WriteAllBytes((Join-Path $workDir 'fake_boot_initial.bin'), [byte[]]($f[0..0x1FFF]))
        }
        $dev = [FakeChip]::new($f, $SimSilentAfter, $SimFailAt, [bool]$SimNoise, $persist)
    } else {
        # conflicting programs: at boot stop them (restarted afterwards); in a manual run refuse to continue
        $running = Conflict-Procs
        if ($running.Count) {
            Log ('conflicting programs running: ' + ($running -join ', '))
            if ($ProbeOnly) { Log '(probe mode: none of them was stopped)' }
            elseif ($Boot) { Stop-Conflicts }
            else { throw 'conflicting programs are running - stop them first' }
        } else { Log 'no conflicting program is running' }

        Add-Type -AssemblyName System.Runtime.WindowsRuntime
        $asTaskGeneric = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
                $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and
                $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' })[0]
        function Wait-WinRt($op, $type) {
            $t = $asTaskGeneric.MakeGenericMethod($type).Invoke($null, @($op))
            if (-not $t.Wait(15000)) { throw 'timeout' }
            $t.Result
        }
        [void][Windows.Devices.I2c.I2cDevice, Windows.Devices.I2c, ContentType = WindowsRuntime]
        [void][Windows.Devices.I2c.I2cConnectionSettings, Windows.Devices.I2c, ContentType = WindowsRuntime]
        [void][Windows.Devices.I2c.I2cBusSpeed, Windows.Devices.I2c, ContentType = WindowsRuntime]
        [void][Windows.Devices.Enumeration.DeviceInformation, Windows.Devices.Enumeration, ContentType = WindowsRuntime]
        $set = [Windows.Devices.I2c.I2cConnectionSettings]::new($I2C_ADDR)
        $set.BusSpeed = [Windows.Devices.I2c.I2cBusSpeed]::StandardMode
        $where = '{0} 0x{1:X2}' -f $I2C_BUS, $I2C_ADDR
        # first the cached bus id (no device-enumeration services needed), otherwise enumerate
        if (Test-Path $idCache) {
            $cached = ([string](Get-Content $idCache -Raw)).Trim()
            if ($cached -match ('\\' + [regex]::Escape($I2C_BUS) + '$')) {
                try { $dev = Wait-WinRt ([Windows.Devices.I2c.I2cDevice]::FromIdAsync($cached, $set)) ([Windows.Devices.I2c.I2cDevice]) }
                catch { Log ('could not open with the cached bus id: ' + $_.Exception.Message); $dev = $null }
                if ($null -ne $dev) { Log ($where + ' opened (cached id, 100 kHz)') }
            }
        }
        if ($null -eq $dev) {
            $sel = [Windows.Devices.I2c.I2cDevice]::GetDeviceSelector()
            $bus = $null
            $endEnum = (Get-Date).AddSeconds(30)      # at boot the device interface can show up a few seconds late
            do {
                try {
                    $devs = Wait-WinRt ([Windows.Devices.Enumeration.DeviceInformation]::FindAllAsync($sel)) ([Windows.Devices.Enumeration.DeviceInformationCollection])
                    $bus = $devs | Where-Object { ($_.Id -split '\\')[-1] -eq $I2C_BUS } | Select-Object -First 1
                } catch { Log ('bus enumeration: ' + $_.Exception.Message) }
                if ($null -ne $bus) { break }
                Start-Sleep -Milliseconds 1000
            } while ((Get-Date) -lt $endEnum)
            if ($null -eq $bus) { throw ('bus ' + $I2C_BUS + ' not found') }
            $dev = Wait-WinRt ([Windows.Devices.I2c.I2cDevice]::FromIdAsync($bus.Id, $set)) ([Windows.Devices.I2c.I2cDevice])
            if ($null -eq $dev) { throw ($where + ' could not be opened (bus may be in use)') }
            Log ($where + ' opened (by enumeration, 100 kHz)')
            try { Save-Text $idCache ([string]$bus.Id) } catch { }
        }
    }

    # 1) is the chip alive, what does its checksum say
    $script:t0 = Get-Date
    $c = Query-Checksum
    if ($c -lt 0) {
        if (-not $Simulate) {
            $usb = Usb-Present
            Log ('no answer at the upgrade address; USB ' + $USB_ID + ' present: ' + $(if ($null -eq $usb) { 'could not query' } elseif ($usb) { 'YES' } else { 'no' }))
            if ($usb) {
                Log 'the RGB controller is visible on USB: its main firmware is running - nothing to write'
                if (-not $ProbeOnly) { $state.result = 'done' }
                $exitCode = 0; throw [EarlyExit]::new('usb')
            }
        }
        $exitCode = 2; throw [ChipSilent]::new('chip does not answer at the upgrade address - nothing was written')
    }
    Log ('chip answers; checksum reply=0x{0:X2} (00=good, EE=bad)' -f $c)
    if ($ProbeOnly) { $exitCode = 0; Log 'probe only - nothing was written'; throw [EarlyExit]::new('probe') }
    if ($c -eq 0x00) {
        Log 'checksum is already good - nothing to write; sending reset to the chip'
        $state.result = 'done'; Save-State $state
        [void](TxW ([byte[]](0x5A, 0xA5)))
        $exitCode = 0; throw [EarlyExit]::new('good')
    }

    # 2) right chip? compare the header at 0x2000 with the image (gentle read, before entering follow mode)
    $hOk = $false; $hGot = $false
    foreach ($k in 1, 2, 3) {
        if ((TxW ([byte[]](0x14, 0x00, 0x20, 0x00))) -and (TxW ([byte[]](0x16)))) {
            $h = TxR 0x40
            if ($null -ne $h) {
                $hGot = $true
                $m = 0
                for ($i = 0x10; $i -lt 0x38; $i++) { if (($h[$i] -bor $img[$BASE + $i]) -ne $img[$BASE + $i]) { $m++ } }   # only missing bits are tolerated
                $same = 0
                for ($i = 0x10; $i -lt 0x38; $i++) { if ($h[$i] -eq $img[$BASE + $i]) { $same++ } }
                if ($m -eq 0 -and $same -ge 36) { $hOk = $true; break }
            }
        }
    }
    if (-not $hGot) { $exitCode = 2; throw [ChipSilent]::new('chip went silent during the header read - nothing was written') }
    if (-not $hOk) { throw 'firmware header in the chip (name/FWC) does not match the image - may be the wrong chip or image, nothing was written' }
    Log 'header in the chip matches the image'

    # 3) work list
    $deadline = (Get-Date).AddSeconds($TimeLimitSec)
    $all = @(); for ($a = $BASE; $a -lt $IMG_END; $a += $SEC) { $all += $a }
    function Sec-Bytes([int]$a) { $d = New-Object byte[] $SEC; [Array]::Copy($img, $a, $d, 0, $SEC); return , $d }
    function Is-Blank([byte[]]$d) { foreach ($x in $d) { if ($x -ne 0xFF) { return $false } }; return $true }
    function Do-Sector([int]$a, [bool]$verifyFirst) {
        $d = Sec-Bytes $a
        $blank = Is-Blank $d
        foreach ($attempt in 1, 2, 3) {
            if ((Get-Date) -gt $deadline) { throw 'time limit reached' }
            try {
                if ($attempt -gt 1) { Spi 0x04 $NONE 'WRDI (recovery)' }      # leave a half-finished AAI mode
                if ($verifyFirst -and $attempt -eq 1) {
                    $v = Verify-Sector $a $d
                    if ($v.ok) { $state.sectors[(Key $a)] = 'verified'; Save-State $state; return 'already correct' }
                }
                # If a transient bus error was seen in this session, do NOT send erase/program commands to the sectors
                # whose address becomes a boot block address when a single bit is corrupted.
                if ($a -ge $RISK_LO -and $a -lt $RISK_HI -and $script:softErr -gt 0) {
                    throw [BusUnreliable]::new(('{0} transient bus error(s) seen; sector 0x{1:X5} was not written for safety' -f $script:softErr, $a))
                }
                Erase-Sector $a
                if ($blank -and -not $verifyFirst) { $state.sectors[(Key $a)] = 'erased'; Save-State $state; return 'erased' }
                if (-not $blank) { Program-Sector $a $d }
                $v = Verify-Sector $a $d
                if ($v.ok) { $state.sectors[(Key $a)] = 'verified'; Save-State $state; return $(if ($blank) { 'erased+verified' } else { 'written+verified' }) }
                Log ('  0x{0:X5}: verify failed ({1} bytes), attempt {2}' -f $a, $v.bad, $attempt)
            } catch [SectorError] {
                Log ('  0x{0:X5}: {1} (attempt {2}, transaction #{3})' -f $a, $_.Exception.Message, $attempt, $script:txCount)
                if (-not (Chip-Alive)) { throw [ChipSilent]::new(('chip went silent at sector 0x{0:X5}' -f $a)) }
                $script:softErr++
            }
        }
        throw ('sector 0x{0:X5} could not be written in 3 attempts' -f $a)
    }
    function Elapsed { return ('+{0,5:N1} s' -f ((Get-Date) - $script:t0).TotalSeconds) }

    # 3a) upper region: sectors that hold data (write + verify)
    $n = 0
    foreach ($a in $all) {
        if ($a -lt $SPLIT -or $state.sectors[(Key $a)] -eq 'verified') { continue }
        if (Is-Blank (Sec-Bytes $a)) { continue }
        $r = Do-Sector $a $false
        $n++; Log ('{0}  0x{1:X5} {2}' -f (Elapsed), $a, $r)
    }
    Log ('{0}  upper region: data sectors finished ({1} sectors)' -f (Elapsed), $n)
    # 3b) upper region: sectors that must be blank (erase only)
    $n = 0
    foreach ($a in $all) {
        if ($a -lt $SPLIT -or $state.sectors[(Key $a)]) { continue }
        if (-not (Is-Blank (Sec-Bytes $a))) { continue }
        [void](Do-Sector $a $false); $n++
    }
    Log ('{0}  upper region: {1} sectors erased' -f (Elapsed), $n)

    # 4) the chip's own checksum
    $c = Query-Checksum
    Log ('{0}  checksum reply=0x{1:X2}' -f (Elapsed), $c)
    if ($c -lt 0) { throw [ChipSilent]::new('chip went silent during the checksum query') }
    if ($c -ne 0x00) {
        # 5) verify every sector in order, rewrite the ones that differ
        Log 'checksum still bad: verifying all sectors'
        $fixed = 0
        foreach ($a in $all) {
            if ($state.sectors[(Key $a)] -eq 'verified') { continue }
            $r = Do-Sector $a $true
            if ($r -ne 'already correct') { $fixed++; Log ('{0}  0x{1:X5} {2}' -f (Elapsed), $a, $r) }
        }
        Log ('{0}  verify pass finished, sectors rewritten={1}' -f (Elapsed), $fixed)
        $c = Query-Checksum
        Log ('{0}  checksum reply=0x{1:X2}' -f (Elapsed), $c)
        if ($c -lt 0) { throw [ChipSilent]::new('chip went silent during the checksum query') }
    }
    if ($c -ne 0x00) { throw 'all sectors verified but the chip''s checksum is still bad' }

    # 6) success: restart the chip
    $state.result = 'done'; Save-State $state
    Log 'FIRMWARE DONE: checksum 00. Sending reset to the chip.'
    [void](TxW ([byte[]](0x5A, 0xA5)))
    Start-Sleep -Milliseconds 3000
    $still = TxW ([byte[]](0xFA))
    Log ('upgrade address after reset: ' + $(if ($still) { 'still in upgrade mode (answers)' } else { 'no answer = chip should have booted its main firmware' }))
    $exitCode = 0
} catch [EarlyExit] {
    # deliberate early exit; the exit code was set above
} catch [ChipSilent] {
    Log ('STOPPED: ' + $_.Exception.Message + (' (transaction #{0}, +{1:N1} s)' -f $script:txCount, ((Get-Date) - $script:t0).TotalSeconds))
    if ($exitCode -ne 2) { $exitCode = 3; Log 'Progress saved. After a full power cut the next run continues where this one stopped.' }
} catch [BusUnreliable] {
    Log ('SAFETY STOP: ' + $_.Exception.Message)
    $exitCode = 4
} catch {
    Log ('ERROR: ' + $_.Exception.Message)
    $exitCode = 1
} finally {
    if ($null -ne $dev) { try { $dev.Dispose() } catch { try { $dev.Close() } catch {} } }
    try {
        if (-not $ProbeOnly) { $state.lastCode = $exitCode }
        Save-State $state
        $done = @($state.sectors.Values | Where-Object { $_ -eq 'verified' }).Count
        $er   = @($state.sectors.Values | Where-Object { $_ -eq 'erased' }).Count
        Log ('summary: verified sectors={0} erased sectors={1} I2C transactions={2} transient errors={3} result={4} exit code={5}' -f $done, $er, $script:txCount, $script:softErr, $(if ($state.result) { $state.result } else { 'not finished' }), $exitCode)
        if (-not $Simulate) {
            $cp = Conflict-Procs
            Log ('conflicting programs running at the end: ' + $(if ($cp.Count) { $cp -join ', ' } else { '(none)' }))
            if ($realBoot -and $state.result -eq 'done') { [void](Set-SvcStart 4); Log 'boot service disabled (job finished)' }
        }
    } catch { Log ('shutdown error: ' + $_.Exception.Message) }
    Log 'finished'
}
exit $exitCode
