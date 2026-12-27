# SPDX-License-Identifier: Apache-2.0
# Minimum-spec bench (D-203), run by "Run min-spec bench.bat" in the kit.
# One double-click on a low-end or integrated-GPU PC:
#   1. writes system.txt: Windows version, CPU, RAM, GPU(s), driver,
#      screen, power source and plan; no computer name, user name or serial
#      number;
#   2. runs the render bench four times (the computer drives; no wheel is
#      opened), each 60 s of measured frames:
#        Very Low (OpenGL), 3D at 720p, Harrow
#        Low (Vulkan),      3D at 720p, Harrow
#        Low (Vulkan),      3D at 720p, Brackenfold Hill
#        Medium (Vulkan),   window size, Harrow
#   3. puts system.txt and the four results into one zip beside this script
#      and shows it in Explorer.
# A run that fails (no OpenGL 3.3 or Vulkan, a crash) is noted and the rest
# go on. About 7 minutes.
param([int]$Seconds = 60)
$ErrorActionPreference = "Continue"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$exe = Get-ChildItem -Path $here -Filter "QuickTurnSim*.exe" | Where-Object { $_.Name -notlike "*console*" } | Select-Object -First 1
if (-not $exe) { Write-Host "The game's .exe is not in this folder."; exit 1 }
$stamp = Get-Date -Format "yyyy-MM-dd_HHmm"
$work = Join-Path $here "minspec_$stamp"
New-Item -ItemType Directory -Force $work | Out-Null

function Get-Line($name, $value) { "{0,-14}{1}" -f $name, $value }

# --- 1. The PC --------------------------------------------------------------
$lines = @("Quick Turn Sim minimum-spec bench (D-203), $stamp", "")
try {
    $os = Get-CimInstance Win32_OperatingSystem
    $lines += Get-Line "OS" "$($os.Caption) $($os.Version) build $($os.BuildNumber), $($os.OSArchitecture)"
} catch { $lines += Get-Line "OS" "unknown" }
try {
    foreach ($c in Get-CimInstance Win32_Processor) {
        $lines += Get-Line "CPU" "$($c.Name.Trim()), $($c.NumberOfCores) cores, $($c.NumberOfLogicalProcessors) threads, max $($c.MaxClockSpeed) MHz"
    }
} catch { $lines += Get-Line "CPU" "unknown" }
try {
    $mods = @(Get-CimInstance Win32_PhysicalMemory)
    $total = ($mods | Measure-Object -Property Capacity -Sum).Sum / 1GB
    $speeds = ($mods | ForEach-Object { if ($_.ConfiguredClockSpeed) { $_.ConfiguredClockSpeed } else { $_.Speed } } | Sort-Object -Unique) -join "/"
    $lines += Get-Line "RAM" ("{0:N1} GB in {1} module(s), {2} MT/s" -f $total, $mods.Count, $speeds)
} catch { $lines += Get-Line "RAM" "unknown" }
try {
    foreach ($g in Get-CimInstance Win32_VideoController) {
        # AdapterRAM is a 32-bit field: it tops out at 4 GB and is shared
        # memory on integrated graphics. The registry has the real size.
        $vram = ""
        try {
            $key = Get-ChildItem "HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}" -ErrorAction Stop |
                Where-Object { (Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue).DriverDesc -eq $g.Name } | Select-Object -First 1
            $q = (Get-ItemProperty $key.PSPath -ErrorAction Stop)."HardwareInformation.qwMemorySize"
            if ($q) { $vram = "{0:N2} GB dedicated" -f ([double]$q / 1GB) }
        } catch {}
        if (-not $vram -and $g.AdapterRAM) { $vram = "{0:N2} GB (AdapterRAM)" -f ($g.AdapterRAM / 1GB) }
        $lines += Get-Line "GPU" "$($g.Name), $vram, driver $($g.DriverVersion) ($($g.DriverDate.ToString('yyyy-MM-dd')))"
        if ($g.CurrentHorizontalResolution) {
            $lines += Get-Line "screen" "$($g.CurrentHorizontalResolution)x$($g.CurrentVerticalResolution) at $($g.CurrentRefreshRate) Hz"
        }
    }
} catch { $lines += Get-Line "GPU" "unknown" }
try {
    $bat = @(Get-CimInstance Win32_Battery)
    if ($bat.Count -eq 0) { $lines += Get-Line "power" "no battery (desktop)" }
    else {
        $on = if ($bat[0].BatteryStatus -eq 2) { "plugged in" } else { "ON BATTERY (laptops slow down: plug in and run again if you can)" }
        $lines += Get-Line "power" "laptop, $on, charge $($bat[0].EstimatedChargeRemaining) %"
    }
} catch {}
try { $lines += Get-Line "power plan" ((powercfg /getactivescheme) -replace '^.*\((.*)\).*$', '$1') } catch {}
$lines | Set-Content -Encoding utf8 (Join-Path $work "system.txt")
$lines | ForEach-Object { Write-Host $_ }

# --- 2. The runs ------------------------------------------------------------
$runs = @(
    @{ name = "Very Low (OpenGL), 720p, Harrow"; pre = @("--rendering-method", "gl_compatibility", "--rendering-driver", "opengl3"); args = @("--render-bench=VeryLow", "--bench-low-end", "--bench-track=harrow_drift_park") },
    @{ name = "Low, 720p, Harrow"; pre = @(); args = @("--render-bench=Low", "--bench-low-end", "--bench-track=harrow_drift_park") },
    @{ name = "Low, 720p, Brackenfold Hill"; pre = @(); args = @("--render-bench=Low", "--bench-low-end", "--bench-track=brackenfold_hill") },
    @{ name = "Medium, window size, Harrow"; pre = @(); args = @("--render-bench=Medium", "--bench-track=harrow_drift_park") }
)
$log = @()
$i = 0
foreach ($r in $runs) {
    $i++
    Write-Host ""
    Write-Host "Run $i of $($runs.Count): $($r.name). Please leave the PC alone until it finishes."
    $before = @(Get-ChildItem -Path $here -Filter "render_bench_*.txt" -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
    $all = $r.pre + @("--") + $r.args + @("--bench-seconds=$Seconds", "--bench-no-spikes")
    $t0 = Get-Date
    $p = Start-Process -FilePath $exe.FullName -ArgumentList $all -WorkingDirectory $here -PassThru -Wait
    $took = [int]((Get-Date) - $t0).TotalSeconds
    $new = @(Get-ChildItem -Path $here -Filter "render_bench_*.txt" -ErrorAction SilentlyContinue | Where-Object { $before -notcontains $_.FullName })
    if ($new.Count -gt 0) {
        $dest = Join-Path $work ("run{0}_{1}" -f $i, $new[0].Name)
        Move-Item $new[0].FullName $dest
        $log += "run $i, $($r.name): exit $($p.ExitCode), $took s, $(Split-Path -Leaf $dest)"
        Write-Host "  done in $took s"
    } else {
        $log += "run $i, $($r.name): FAILED, exit $($p.ExitCode), $took s, no results file"
        Write-Host "  this run failed (exit $($p.ExitCode)); going on"
    }
}
$log | Set-Content -Encoding utf8 (Join-Path $work "runs.txt")

# --- 3. One file to send back -----------------------------------------------
$zip = Join-Path $here "QTS_minspec_results_$stamp.zip"
Compress-Archive -Path (Join-Path $work "*") -DestinationPath $zip -Force
Write-Host ""
Write-Host "Finished. Please send back this one file:"
Write-Host "  $zip"
Start-Process explorer.exe -ArgumentList "/select,`"$zip`""
