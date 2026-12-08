# SPDX-License-Identifier: Apache-2.0
# Low-end stand-in bench (D-141): the render bench for one preset at a
# Steam Deck sized window (1280x800), with the game held to a few CPU
# threads and, with -Software, drawn by SwiftShader (the software Vulkan
# driver that ships with Google Chrome) on those same threads instead of
# the GPU. A stand-in, not a measurement of any real low-end machine.
#
#   tools\lowend_bench.ps1 -Preset Low -Software
#   tools\lowend_bench.ps1 -Preset VeryLow        (OpenGL, on the real GPU)
#
# The affinity mask is set when the process starts (cmd's start /affinity)
# so Godot's own child process inherits it. -Mask 0x55 is 4 threads on 4
# different cores of a 6-core/12-thread CPU; 0x0F is 4 threads on 2 cores.
#
# GPU-throttled min-spec benches (D-148), from an administrator PowerShell:
#
#   tools\lowend_bench.ps1 -Throttle Gtx1050Ti -Matrix
#   tools\lowend_bench.ps1 -Throttle Integrated -Matrix
#
# -Throttle locks the RTX 3060's graphics and memory clocks (nvidia-smi
# -lgc / -lmc) and sets its lowest power limit (-pl) for the run, then
# puts the driver defaults back (-rgc / -rmc / -pl default) even if the
# bench fails, and checks that they are back. The 3060 cannot go below
# 405 MHz graphics or a 100 W limit, so both profiles are still faster
# than the cards they stand in for in shader throughput:
#   Gtx1050Ti   405 MHz x 3584 cores, about 2.9 TFLOPS (1050 Ti: 2.1),
#               memory 5001 MHz, about 240 GB/s (1050 Ti: 112)
#   Integrated  405 MHz, memory 810 MHz, about 39 GB/s (dual-channel
#               DDR4 integrated graphics: about 38 to 51 GB/s)
# Minimum-spec runs (D-187): -MinSpec benches Low at 1280x720 with the
# frame rate capped at 60, held to 4 cores (mask 0x55: one thread on each of
# four physical cores) and then 2 (0x05), on Harrow and on Brackenfold Hill,
# and writes a table of mean and 1% low frame time, RAM and video memory:
#
#   tools\lowend_bench.ps1 -MinSpec [-Seconds 90]
#
# The GPU is still the RTX 3060; only the CPU is held back.
#
# -Matrix runs Very Low, Low and Medium at 1280x720, 1280x800 and
# 1920x1080 and writes a summary table next to the logs.
param(
    [string]$Preset = "Low",
    [switch]$Software,
    [string]$Mask = "55",
    [string]$Resolution = "1280x800",
    [int]$Seconds = 60,
    [string]$Exe = "",
    [string]$Out = "",
    [ValidateSet("", "Gtx1050Ti", "Integrated")]
    [string]$Throttle = "",
    [switch]$Matrix,
    [switch]$MinSpec,
    [string]$Track = "",
    [int]$Cap = 0
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot

if ($MinSpec) {
    $dir = Join-Path $env:TEMP "qts_minspec"
    New-Item -ItemType Directory -Force $dir | Out-Null
    $rows = @("| CPU | Track | mean frame | 1% low | worst | frames over 17.7 ms | main-thread CPU median / 99th | RAM peak | video (Godot / driver) |", "| --- | --- | --- | --- | --- | --- | --- | --- | --- |")
    foreach ($cpu in @(@("4 cores", "55"), @("2 cores", "05"))) {
        foreach ($t in @(@("Harrow", "harrow_drift_park"), @("Brackenfold Hill", "brackenfold_hill"))) {
            $o = Join-Path $dir "$($cpu[1])_$($t[1]).txt"
            $result = & $PSCommandPath -Preset Low -Resolution 1280x720 -Mask $cpu[1] -Seconds $Seconds -Exe $Exe -Out $o -Track $t[1] -Cap 60
            $text = ($result | Out-String)
            $text | Set-Content (Join-Path $dir "$($cpu[1])_$($t[1]).result.txt")
            $ft = [regex]::Match($text, 'frame time\s+mean ([\d.]+) ms.*1% low ([\d.]+) ms.*worst ([\d.]+) ms')
            $ram = [regex]::Match($text, 'working set peak (\d+) MB')
            $vid = [regex]::Match($text, 'video mem\s+(\d+) MB by Godot.*?(\d+) MB by the driver')
            $over = [regex]::Match($text, 'over [\d.]+ ms\s+(\d+ of \d+ \([\d.]+ %\)).*median ([\d.]+) ms, 99th percentile ([\d.]+) ms')
            $rows += "| $($cpu[0]) | $($t[0]) | $($ft.Groups[1].Value) ms | $($ft.Groups[2].Value) ms | $($ft.Groups[3].Value) ms | $($over.Groups[1].Value) | $($over.Groups[2].Value) / $($over.Groups[3].Value) ms | $($ram.Groups[1].Value) MB | $($vid.Groups[1].Value) / $($vid.Groups[2].Value) MB |"
        }
    }
    $sumFile = Join-Path $dir "summary.md"
    $rows | Set-Content $sumFile
    $rows
    Write-Host "summary -> $sumFile"
    return
}
if ($Throttle -or $Matrix) {
    $profiles = @{
        "Gtx1050Ti"  = @{ Gfx = 405; Mem = 5001 }
        "Integrated" = @{ Gfx = 405; Mem = 810 }
    }
    $smi = "nvidia-smi"
    $defaultPl = [double]((& $smi --query-gpu=power.default_limit --format=csv,noheader,nounits).Trim())
    $minPl = [double]((& $smi --query-gpu=power.min_limit --format=csv,noheader,nounits).Trim())
    $summary = @()
    $tag = if ($Throttle) { $Throttle } else { "unthrottled" }
    $dir = Join-Path $env:TEMP "qts_lowend_$tag"
    New-Item -ItemType Directory -Force $dir | Out-Null
    try {
        if ($Throttle) {
            $p = $profiles[$Throttle]
            & $smi -lgc "$($p.Gfx),$($p.Gfx)"
            if ($LASTEXITCODE -ne 0) { throw "nvidia-smi -lgc failed: run from an administrator PowerShell" }
            & $smi -lmc "$($p.Mem),$($p.Mem)"
            if ($LASTEXITCODE -ne 0) { throw "nvidia-smi -lmc failed" }
            & $smi -pl $minPl
            if ($LASTEXITCODE -ne 0) { throw "nvidia-smi -pl failed" }
            Write-Host "throttled to ${Throttle}: graphics $($p.Gfx) MHz, memory $($p.Mem) MHz, power limit $minPl W"
        }
        $presets = if ($Matrix) { @("VeryLow", "Low", "Medium") } else { @($Preset) }
        $sizes = if ($Matrix) { @("1280x720", "1280x800", "1920x1080") } else { @($Resolution) }
        foreach ($pr in $presets) {
            foreach ($res in $sizes) {
                $o = Join-Path $dir "$($pr)_$res.txt"
                $result = & $PSCommandPath -Preset $pr -Resolution $res -Mask $Mask -Seconds $Seconds -Exe $Exe -Out $o
                $clocks = (& $smi --query-gpu=clocks.gr,clocks.mem,power.limit --format=csv,noheader).Trim()
                $text = ($result | Out-String)
                $summary += "== $pr $res (GPU while finishing: $clocks)"
                $summary += ($result | Select-String "frame time|memory|video|RAM|window" | ForEach-Object { $_.Line })
                $text | Set-Content (Join-Path $dir "$($pr)_$res.result.txt")
            }
        }
    } finally {
        if ($Throttle) {
            & $smi -rgc | Out-Null
            & $smi -rmc | Out-Null
            & $smi -pl $defaultPl | Out-Null
            $now = (& $smi --query-gpu=power.limit,clocks.max.graphics --format=csv,noheader).Trim()
            $locked = (& $smi -q -d PERFORMANCE | Select-String "Applications Clocks Setting|SW Power Cap" | ForEach-Object { $_.Line.Trim() }) -join "; "
            $back = [double]((& $smi --query-gpu=power.limit --format=csv,noheader,nounits).Trim())
            Write-Host "restored: power limit and max clock now $now ($locked)"
            if ([math]::Abs($back - $defaultPl) -gt 0.5) { Write-Warning "power limit is $back W, default $defaultPl W" }
        }
    }
    $sumFile = Join-Path $dir "summary.txt"
    $summary | Set-Content $sumFile
    $summary
    Write-Host "summary -> $sumFile"
    return
}
if (-not $Exe) {
    $Exe = (Get-ChildItem "$env:LOCALAPPDATA\Microsoft\WinGet\Packages" -Recurse -Filter "Godot_v*_win64_console.exe" | Select-Object -First 1).FullName
}
if (-not $Out) { $Out = Join-Path $env:TEMP "qts_lowend_$($Preset)_$([int]$Software.IsPresent).txt" }

$gameArgs = @()
if ($Exe -match "Godot_v") { $gameArgs += @("--path", "`"$root\godot`"") }
# This screen keeps Godot windows to about 1600x900 (D-136): a taller
# resolution is drawn in a 1600x900 window with the 3D view rendered at
# the asked height.
$h = [int]($Resolution -split "x")[1]
$benchExtra = @()
if ($h -gt 900) {
    $gameArgs += @("--resolution", "1600x900")
    $benchExtra += "--bench-3d-height=$h"
} else {
    $gameArgs += @("--resolution", $Resolution)
}
if ($Preset -eq "VeryLow") {
    if ($Software) { throw "SwiftShader is Vulkan only; Very Low draws with OpenGL." }
    $gameArgs += @("--rendering-method", "gl_compatibility", "--rendering-driver", "opengl3")
}
if ($Track) { $benchExtra += "--bench-track=$Track" }
# Under a cap the frame time is the cap: the spike log's per-frame CPU
# figures show the headroom (D-187), at a cost well inside the cap.
if ($Cap -gt 0) { $benchExtra += @("--bench-cap=$Cap", "--bench-spikes") }
$gameArgs += @("--", "--render-bench=$Preset", "--bench-seconds=$Seconds") + $benchExtra

if ($Software) {
    $icd = Get-ChildItem "${env:ProgramFiles}\Google\Chrome\Application", "${env:ProgramFiles(x86)}\Google\Chrome\Application" -Recurse -Filter "vk_swiftshader_icd.json" -ErrorAction SilentlyContinue | Sort-Object FullName -Descending | Select-Object -First 1
    if (-not $icd) { throw "SwiftShader was not found: it ships with Google Chrome." }
    $env:VK_ICD_FILENAMES = $icd.FullName
    $env:VK_DRIVER_FILES = $icd.FullName
    Write-Host "GPU stand-in: SwiftShader, $($icd.FullName)"
} else {
    Remove-Item Env:VK_ICD_FILENAMES, Env:VK_DRIVER_FILES -ErrorAction SilentlyContinue
}

$line = "start `"`" /b /wait /affinity $Mask `"$Exe`" $($gameArgs -join ' ') > `"$Out`" 2>&1"
Write-Host "CPU affinity mask 0x$Mask, window $Resolution, preset $Preset"
cmd /c $line
$log = Get-Content $Out
$resultLine = $log | Select-String "results written to (.+)$" | Select-Object -Last 1
if (-not $resultLine) { $log | Select-Object -Last 30; throw "the bench wrote no results" }
$file = $resultLine.Matches[0].Groups[1].Value.Trim()
$file = $file -replace "^user://", "$env:APPDATA\Godot\app_userdata\sim-frontend\"
Get-Content $file
