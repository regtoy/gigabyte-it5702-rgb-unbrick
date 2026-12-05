param(
    [switch]$ColorTest,              # if given: all zones red / green / blue in turn, left on solid green (nothing is saved)
    [int]$WaitSec = 4
)
# Queries the RGB controller (USB 048D:5702) over HID with the "report info" command RGB Fusion sends at start-up
# (CC 60 00). Needs no administrator rights. Without -ColorTest it changes nothing. The colour test is not
# persistent (no save command is sent): a reboot or the vendor app restores the previous effect.
$ErrorActionPreference = 'Stop'
$log = Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) 'query_rgb_usb_log.txt'
function Log([string]$s) {
    $line = (Get-Date -Format 'HH:mm:ss.fff') + '  ' + $s
    Write-Host $line
    Add-Content -Path $log -Value $line -Encoding UTF8
}
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
public static class RgbHid {
    [StructLayout(LayoutKind.Sequential)]
    public struct HIDP_CAPS {
        public ushort Usage; public ushort UsagePage;
        public ushort InputReportByteLength; public ushort OutputReportByteLength; public ushort FeatureReportByteLength;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst = 17)] public ushort[] Reserved;
        public ushort NumberLinkCollectionNodes, NumberInputButtonCaps, NumberInputValueCaps, NumberInputDataIndices,
                      NumberOutputButtonCaps, NumberOutputValueCaps, NumberOutputDataIndices,
                      NumberFeatureButtonCaps, NumberFeatureValueCaps, NumberFeatureDataIndices;
    }
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    public static extern SafeFileHandle CreateFile(string name, uint access, uint share, IntPtr sa, uint disp, uint flags, IntPtr tmpl);
    [DllImport("hid.dll", SetLastError = true)] public static extern bool HidD_SetFeature(SafeFileHandle h, byte[] buf, int len);
    [DllImport("hid.dll", SetLastError = true)] public static extern bool HidD_GetFeature(SafeFileHandle h, byte[] buf, int len);
    [DllImport("hid.dll", SetLastError = true)] public static extern bool HidD_GetPreparsedData(SafeFileHandle h, out IntPtr pp);
    [DllImport("hid.dll")] public static extern int HidP_GetCaps(IntPtr pp, out HIDP_CAPS caps);
    [DllImport("hid.dll")] public static extern bool HidD_FreePreparsedData(IntPtr pp);
}
'@
function Send-Feature($h, [byte[]]$bytes) {
    $b = New-Object byte[] 64
    [Array]::Copy($bytes, 0, $b, 0, $bytes.Length)
    if (-not [RgbHid]::HidD_SetFeature($h, $b, 64)) { throw ('SetFeature failed, error=' + [Runtime.InteropServices.Marshal]::GetLastWin32Error()) }
}
Log ('==== ' + (Get-Date -Format 'yyyy-MM-dd') + ' RGB USB query' + $(if ($ColorTest) { ' + colour test' }) + ' ====')
$found = 0
try {
    $hids = @(Get-PnpDevice -PresentOnly | Where-Object { $_.InstanceId -match '^HID\\VID_048D&PID_5702' } | Sort-Object InstanceId)
    if (-not $hids.Count) { throw 'no USB 048D:5702 HID device present' }
    foreach ($d in $hids) {
        $path = '\\?\' + ($d.InstanceId -replace '\\', '#') + '#{4d1e55b2-f16f-11cf-88cb-001111000030}'
        $h = [RgbHid]::CreateFile($path, [uint32]3221225472, 3, [IntPtr]::Zero, 3, 0, [IntPtr]::Zero)     # GENERIC_READ|WRITE, shared
        if ($h.IsInvalid) { Log ($d.InstanceId + ': could not open, error=' + [Runtime.InteropServices.Marshal]::GetLastWin32Error()); continue }
        try {
            $pp = [IntPtr]::Zero
            $caps = New-Object RgbHid+HIDP_CAPS
            if ([RgbHid]::HidD_GetPreparsedData($h, [ref]$pp)) { [void][RgbHid]::HidP_GetCaps($pp, [ref]$caps); [void][RgbHid]::HidD_FreePreparsedData($pp) }
            Log ('{0}: usage page=0x{1:X4} usage=0x{2:X2} feature report length={3}' -f $d.InstanceId, $caps.UsagePage, $caps.Usage, $caps.FeatureReportByteLength)
            if ($caps.FeatureReportByteLength -ne 64 -or $caps.Usage -ne 0xCC) { continue }      # only the vendor collection (0xFF89 / 0xCC)
            Send-Feature $h ([byte[]](0xCC, 0x60, 0x00))
            $r = New-Object byte[] 64
            $r[0] = 0xCC
            if (-not [RgbHid]::HidD_GetFeature($h, $r, 64)) { Log ('   info could not be read, error=' + [Runtime.InteropServices.Marshal]::GetLastWin32Error()); continue }
            $found++
            Log ('   raw reply: ' + (($r | ForEach-Object { $_.ToString('X2') }) -join ' '))
            $name = ([Text.Encoding]::ASCII.GetString($r, 12, 32) -split "`0")[0]
            Log ('   product string="{0}"  version bytes={1}.{2}.{3}.{4}  product={5} device no={6} LED info=0x{7:X2}' -f $name, $r[4], $r[5], $r[6], $r[7], $r[1], $r[2], $r[3])
            if ($ColorTest) {
                $colors = @(@('RED', 0xFF, 0x00, 0x00), @('GREEN', 0x00, 0xFF, 0x00), @('BLUE', 0x00, 0x00, 0xFF), @('GREEN (left like this)', 0x00, 0xFF, 0x00))
                foreach ($c in $colors) {
                    foreach ($zone in 0..7) {
                        $p = New-Object byte[] 64
                        $p[0] = 0xCC; $p[1] = 0x20 + $zone
                        $p[2] = (1 -shl $zone) -band 0xFF                # zone mask (LE u32)
                        $p[11] = 1                                        # effect: static colour
                        $p[12] = 255; $p[13] = 0                          # max / min brightness
                        $p[14] = [byte]$c[3]; $p[15] = [byte]$c[2]; $p[16] = [byte]$c[1]   # colour0 = 0x00RRGGBB (LE)
                        Send-Feature $h $p
                    }
                    Send-Feature $h ([byte[]](0xCC, 0x28, 0xFF))          # apply
                    Log ('   colour sent: ' + $c[0])
                    Start-Sleep -Seconds $WaitSec
                }
            }
        } finally { $h.Close() }
    }
    Log ('controllers that answered: ' + $found)
} catch { Log ('ERROR: ' + $_.Exception.Message) }
Log 'finished'
