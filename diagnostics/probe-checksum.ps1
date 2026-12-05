param(
    [string]$Bus = 'I2C1',      # Rhproxy bus name (I2C1 on the Z790 AORUS XTREME)
    [int]$Address = 0x5B        # ITE upgrade-mode address
)
# Checksum query - READ ONLY, needs no administrator rights. Run with Windows PowerShell 5.1 (powershell.exe, not pwsh).
# Sends the single byte "FA" to the upgrade code in the chip's boot block, waits, then reads 1 byte.
#   reply 00 = main firmware checksum is GOOD
#   reply EE = main firmware checksum is BAD  (the chip stays in upgrade mode because of this -> it is "bricked")
#   no reply = nothing answers at that address (chip silent, chip running its normal firmware, or a different bus)
# This command does NOT put the flash into follow mode; it contains no erase / write / reset.
# Every step is flushed to disk immediately, so the log shows how far it got even if the system crashes.
$ErrorActionPreference = 'Stop'
$log = Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) 'probe_checksum_log.txt'
$out = New-Object System.Collections.Generic.List[string]
function Log([string]$s) {
    $line = (Get-Date -Format 'HH:mm:ss.fff') + '  ' + $s
    $out.Add($line)
    $fs = New-Object IO.FileStream($log, [IO.FileMode]::Append, [IO.FileAccess]::Write, [IO.FileShare]::Read, 4096, [IO.FileOptions]::WriteThrough)
    try {
        $b = [Text.Encoding]::UTF8.GetBytes($line + "`r`n")
        $fs.Write($b, 0, $b.Length)
        $fs.Flush($true)
    } finally { $fs.Close() }
}

$dev = $null
Log ('==== ' + (Get-Date -Format 'yyyy-MM-dd') + ' checksum query ====')
try {
    $running = Get-Process -ErrorAction SilentlyContinue |
        Where-Object { $_.ProcessName -match '^(GCC|OpenRGB|SignalRgb|ITERHPGen)$' } |
        ForEach-Object { $_.ProcessName } | Sort-Object -Unique
    if ($running) { throw ('a program that may use the I2C bus is running: ' + ($running -join ',') + ' - close it first') }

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

    $sel  = [Windows.Devices.I2c.I2cDevice]::GetDeviceSelector()
    $devs = Wait-WinRt ([Windows.Devices.Enumeration.DeviceInformation]::FindAllAsync($sel)) ([Windows.Devices.Enumeration.DeviceInformationCollection])
    Log ('I2C buses exposed to user mode: ' + $(if ($devs) { (($devs | ForEach-Object { ($_.Id -split '\\')[-1] }) -join ', ') } else { '(none)' }))
    $busDev = $devs | Where-Object { ($_.Id -split '\\')[-1] -eq $Bus } | Select-Object -First 1
    if ($null -eq $busDev) { throw ('bus ' + $Bus + ' not found') }

    $set = [Windows.Devices.I2c.I2cConnectionSettings]::new($Address)
    $set.BusSpeed = [Windows.Devices.I2c.I2cBusSpeed]::StandardMode
    $dev = Wait-WinRt ([Windows.Devices.I2c.I2cDevice]::FromIdAsync($busDev.Id, $set)) ([Windows.Devices.I2c.I2cDevice])
    if ($null -eq $dev) { throw ('{0} 0x{1:X2} could not be opened (bus may be in use)' -f $Bus, $Address) }
    Log ('{0} 0x{1:X2} opened (100 kHz)' -f $Bus, $Address)

    Log 'sending FA'
    $w = $dev.WritePartial([byte[]](0xFA))
    Log ('FA write: status=' + $w.Status + ' transferred=' + $w.BytesTransferred)
    if ("$($w.Status)" -ne 'FullTransfer') {
        Log 'RESULT: nothing answers at this address (command not accepted). Nothing else was sent.'
    } else {
        Start-Sleep -Milliseconds 1500      # the chip needs time to sum the firmware
        foreach ($n in 1, 2) {
            $buf = New-Object byte[] 1
            $r = $dev.ReadPartial($buf)
            Log ('read {0}: status={1} transferred={2} value=0x{3:X2}' -f $n, $r.Status, $r.BytesTransferred, $buf[0])
            if ("$($r.Status)" -eq 'FullTransfer') {
                if ($buf[0] -eq 0x00) { Log 'RESULT: checksum GOOD (00)' }
                elseif ($buf[0] -eq 0xEE) { Log 'RESULT: checksum BAD (EE)' }
                else { Log 'RESULT: unexpected reply' }
            }
            Start-Sleep -Milliseconds 300
        }
    }
} catch {
    Log ('ERROR: ' + $_.Exception.Message)
} finally {
    if ($null -ne $dev) { try { $dev.Dispose() } catch { try { $dev.Close() } catch {} } }
    Log 'finished'
}
$out
