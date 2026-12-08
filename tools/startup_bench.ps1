# SPDX-License-Identifier: Apache-2.0
# Launch-to-driving time (D-157): starts the exported game with
# --startup-bench, which drives the Tern GT on Ridgeline as soon as the menu
# is up (no device is opened), and reports:
#   - launch to menu and launch to the first frame with the car on track,
#     from this script's clock (process start included);
#   - peak RAM (the game's peak working set);
#   - bytes and read operations from disk, from Windows' I/O counters while
#     the game waits before quitting.
# Slow disk: not measured on an HDD. An estimate from the reads: each run's
# time plus the bytes read at -HddMBps (sequential) and, as an upper bound,
# -HddSeekMs for every read operation. The first run after a build may also
# read from a cold file cache; later runs read from memory.
param(
    [string]$Exe = "",
    [string[]]$Presets = @("VeryLow", "Medium"),
    [int]$Runs = 3,
    [double]$HddMBps = 100.0,
    [double]$HddSeekMs = 12.0,
    [string]$Out = "",
    # SwiftShader, Chrome's software Vulkan, for a machine with no GPU (CI).
    # Times there are far slower than on a real GPU and are only a record.
    [switch]$Software
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
if ($Exe -eq "") {
    $Exe = Join-Path $root "out\QuickTurnSimDemo\QuickTurnSimDemo.exe"
}
if (-not (Test-Path $Exe)) { throw "No game at $Exe; package it first (tools\package.ps1 -Demo)." }
$loaderCopy = ""
if ($Software) {
    $icd = Get-ChildItem "${env:ProgramFiles}\Google\Chrome\Application", "${env:ProgramFiles(x86)}\Google\Chrome\Application" -Recurse -Filter "vk_swiftshader_icd.json" -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $icd) { throw "SwiftShader was not found: it ships with Google Chrome." }
    $env:VK_ICD_FILENAMES = $icd.FullName
    $env:VK_DRIVER_FILES = $icd.FullName
    $beside = Join-Path (Split-Path -Parent (Resolve-Path $Exe)) "vulkan-1.dll"
    if (-not (Test-Path $beside)) {
        Copy-Item (Join-Path $icd.DirectoryName "vulkan-1.dll") $beside
        $loaderCopy = $beside
    }
    # Very Low runs on OpenGL, which a runner with no GPU does not have.
    $Presets = @($Presets | Where-Object { $_ -ine "VeryLow" })
}
$lines = @()
$lines += "startup bench: $Exe"
$lines += "{0,-8} {1,4} {2,9} {3,10} {4,9} {5,10} {6,9} {7,11} {8,11}" -f "preset", "run", "menu s", "driving s", "RAM MB", "read MB", "read ops", "HDD seq s", "HDD seek s"
$summary = @{}
foreach ($preset in $Presets) {
    for ($run = 1; $run -le $Runs; $run++) {
        $log = [System.IO.Path]::GetTempFileName()
        $args = @("--resolution", "1280x720")
        if ($preset -ieq "VeryLow") { $args += @("--rendering-method", "gl_compatibility", "--rendering-driver", "opengl3") }
        # No sound device on a CI runner (D-160).
        if ($Software) { $args += @("--audio-driver", "Dummy") }
        $args += @("--", "--startup-bench=$preset")
        $t0 = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() / 1000.0
        $p = Start-Process -FilePath $Exe -ArgumentList $args -PassThru -RedirectStandardOutput $log -RedirectStandardError "$log.err" -WindowStyle Normal
        $line = $null
        $deadline = (Get-Date).AddSeconds($(if ($Software) { 600 } else { 120 }))
        while (-not $p.HasExited -and (Get-Date) -lt $deadline) {
            Start-Sleep -Milliseconds 50
            $line = Get-Content $log -ErrorAction SilentlyContinue | Where-Object { $_ -like "startup bench *" } | Select-Object -First 1
            if ($line) { break }
        }
        if (-not $line) {
            if (-not $p.HasExited) { Stop-Process -Id $p.Id -Force }
            throw "$preset run ${run}: no startup line (exit $(if ($p.HasExited) { $p.ExitCode } else { 'still running' })); log: $(Get-Content $log -Raw) errors: $(Get-Content "$log.err" -Raw -ErrorAction SilentlyContinue)"
        }
        $io = Get-CimInstance Win32_Process -Filter "ProcessId=$($p.Id)"
        $p.WaitForExit(30000) | Out-Null
        if (-not ($line -match "menu at (\d+) ms, car on track at (\d+) ms after engine start, unix ([\d.]+), (?:.*?, )?RAM peak (\d+) MB")) {
            throw "could not read: $line"
        }
        $engineStart = [double]$Matches[3] - [double]$Matches[2] / 1000.0
        $launchLag = $engineStart - $t0
        $menu = $launchLag + [double]$Matches[1] / 1000.0
        $driving = [double]$Matches[3] - $t0
        $ram = [double]$Matches[4]
        $readMB = [double]$io.ReadTransferCount / 1MB
        $ops = [double]$io.ReadOperationCount
        $hddSeq = $driving + $readMB / $HddMBps
        $hddSeek = $hddSeq + $ops * $HddSeekMs / 1000.0
        $lines += "{0,-8} {1,4} {2,9:N2} {3,10:N2} {4,9:N0} {5,10:N1} {6,9:N0} {7,11:N2} {8,11:N2}" -f $preset, $run, $menu, $driving, $ram, $readMB, $ops, $hddSeq, $hddSeek
        if (-not $summary.ContainsKey($preset)) { $summary[$preset] = @() }
        $summary[$preset] += , @($driving, $ram, $hddSeq, $hddSeek)
        Remove-Item $log, "$log.err" -ErrorAction SilentlyContinue
    }
}
foreach ($preset in $Presets) {
    $r = $summary[$preset]
    $best = ($r | ForEach-Object { $_[0] } | Measure-Object -Minimum -Maximum)
    $ram = ($r | ForEach-Object { $_[1] } | Measure-Object -Maximum).Maximum
    $seq = ($r | ForEach-Object { $_[2] } | Measure-Object -Maximum).Maximum
    $seek = ($r | ForEach-Object { $_[3] } | Measure-Object -Maximum).Maximum
    $lines += "{0}: launch to driving {1:N2} to {2:N2} s, RAM peak {3:N0} MB; slow disk (estimate) {4:N2} s sequential, {5:N2} s with a seek per read" -f $preset, $best.Minimum, $best.Maximum, $ram, $seq, $seek
}
$lines | ForEach-Object { Write-Host $_ }
if ($Out -ne "") { $lines | Set-Content -Encoding utf8 $Out }
if ($loaderCopy) { Remove-Item $loaderCopy -ErrorAction SilentlyContinue }
