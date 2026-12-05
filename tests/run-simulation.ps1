param(
    [Parameter(Mandatory = $true)][string]$ImagePath,     # the official image (needed to build the fake chip contents)
    [string]$OutDir = (Join-Path $env:TEMP 'it5702-sim')
)
# Runs boot-flasher\flash.ps1 against its built-in fake chip in 7 scenarios. No hardware is touched, no admin rights
# are needed. For every scenario it reports the exit code, how many bytes of the main area still differ from the
# image, and how many boot block bytes changed (this must be 0 in every scenario).
$ErrorActionPreference = 'Stop'
$f    = Join-Path (Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)) 'boot-flasher\flash.ps1'
$imgP = (Resolve-Path -LiteralPath $ImagePath).Path
$img  = [IO.File]::ReadAllBytes($imgP)
$root = $OutDir
$tok = $null; $err = $null
[void][System.Management.Automation.Language.Parser]::ParseFile($f, [ref]$tok, [ref]$err)
"parse errors: $($err.Count)"
$err | ForEach-Object { "  line $($_.Extent.StartLineNumber): $($_.Message)" }
if ($err.Count) { exit 1 }
if (Test-Path $root) { Remove-Item -Recurse -Force $root -Confirm:$false }

function Start-Run([string]$name, [string]$extra) {
    $d = Join-Path $root $name
    New-Item -ItemType Directory -Force $d | Out-Null
    $a = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}" -Simulate -SimDir "{1}" -ImagePath "{2}" {3}' -f $f, $d, $imgP, $extra
    return Start-Process powershell.exe -ArgumentList $a -WindowStyle Hidden -PassThru
}
function Report([string]$name, $p, [int]$tail) {
    $d = Join-Path $root $name
    $fl = [IO.File]::ReadAllBytes((Join-Path $d 'fake_flash.bin'))
    $b0 = [IO.File]::ReadAllBytes((Join-Path $d 'fake_boot_initial.bin'))
    $diff = 0; for ($i = 0x2000; $i -lt 0x1F800; $i++) { if ($fl[$i] -ne $img[$i]) { $diff++ } }
    $bd = 0; for ($i = 0; $i -lt 0x2000; $i++) { if ($fl[$i] -ne $b0[$i]) { $bd++ } }
    "=== $name  exit=$($p.ExitCode)  bytes differing from image=$diff  boot block bytes changed=$bd"
    Get-Content (Join-Path $d 'flash_log.txt') | Where-Object { $_ -notmatch 'written\+verified$' } | Select-Object -Last $tail | ForEach-Object { "    $_" }
}

$runs = [ordered]@{
    't1_clean'         = ''                        # expected: exit 0, 0 bytes differ
    't2_silent'        = '-SimSilentAfter 400'     # chip goes silent midway: exit 3, resumes on the next run
    't3_noise'         = '-SimNoise'               # 1->0 read noise: exit 0
    't4_lower_corrupt' = '-SimLowerCorrupt'        # damage below the split: found by the verify pass, exit 0
    't5_early_error'   = '-SimFailAt 30'           # transient error before the risky sectors: safety stop, exit 4
    't6_late_error'    = '-SimFailAt 1500'         # transient error after them: retried, exit 0
    't7_silent_start'  = '-SimSilentAfter 2'       # chip silent right away: exit 2, nothing written
}
$procs = @{}
foreach ($k in $runs.Keys) { $procs[$k] = Start-Run $k $runs[$k] }
foreach ($k in $runs.Keys) { if (-not $procs[$k].WaitForExit(240000)) { "$k TIMED OUT"; $procs[$k].Kill() } }
foreach ($k in $runs.Keys) { Report $k $procs[$k] 7 }

'--- t2: run again after the "power cut" (must resume and finish)'
$p = Start-Run 't2_silent' ''
[void]$p.WaitForExit(240000)
Report 't2_silent' $p 8
'--- t5: run again in a fresh session (must finish)'
$p = Start-Run 't5_early_error' ''
[void]$p.WaitForExit(240000)
Report 't5_early_error' $p 6
