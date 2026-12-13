# SPDX-License-Identifier: Apache-2.0
# Bench stall hunt (D-193): runs the render bench again and again, one
# preset per process as bench_check does, and catches a run that stops
# making progress. For a stalled run it saves every thread's stack (gdb,
# attached to the stuck process), the thread states Windows reports, and
# the end of the game's output, then stops the process.
#
#   tools\stall_hunt.ps1 [-Runs 30] [-Preset Low] [-Seconds 15]
#
# -Seconds 0 runs the bench's full lap (about two minutes), as bench_check
# does; -Preset may list several presets, run in turn.
# A run is stalled when it has not finished within -Limit seconds (a short
# run takes about 20 s). Results go to %TEMP%\qts_stall_hunt.
param(
    [int]$Runs = 30,
    [string[]]$Preset = @("Low"),
    [int]$Seconds = 15,
    [int]$Limit = 120,
    [string]$Godot = "",
    [string[]]$Extra = @()
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
# "Low,High" from a POSIX shell arrives as one string.
$Preset = @($Preset | ForEach-Object { $_ -split "," } | Where-Object { $_.Trim() })
if (-not $Godot) {
    $Godot = (Get-ChildItem "$env:LOCALAPPDATA\Microsoft\WinGet\Packages" -Recurse -Filter "Godot_v*_win64_console.exe" | Select-Object -First 1).FullName
}
$gdb = (Get-Command gdb -ErrorAction SilentlyContinue).Source
$dir = Join-Path $env:TEMP "qts_stall_hunt"
New-Item -ItemType Directory -Force $dir | Out-Null
$stalls = 0
$times = @()
for ($i = 1; $i -le $Runs; $i++) {
    $out = Join-Path $dir "run$i.out"
    # An entry may carry its own bench arguments after a space, so runs can
    # alternate, e.g. -Preset "High","High --bench-vsync".
    $pr = $Preset[($i - 1) % $Preset.Count]
    $words = @($pr -split " " | Where-Object { $_ })
    $args = @("--path", "`"$(Join-Path $root 'godot')`"", "--resolution", "1600x900", "--", "--render-bench=$($words[0])") + @($words | Select-Object -Skip 1) + $Extra
    if ($Seconds -gt 0) { $args += "--bench-seconds=$Seconds" }
    $t0 = Get-Date
    $p = Start-Process $Godot -ArgumentList $args -PassThru -NoNewWindow -RedirectStandardOutput $out -RedirectStandardError "$out.err"
    if ($p.WaitForExit($Limit * 1000)) {
        $s = ((Get-Date) - $t0).TotalSeconds
        $times += $s
        $ok = [bool](Select-String -Path $out -Pattern "results written to" -Quiet)
        Write-Host ("run {0} ({1}): finished in {2:N1} s{3}" -f $i, $pr, $s, $(if ($ok) { "" } else { ", NO RESULTS" }))
        continue
    }
    $stalls++
    Write-Host "run ${i} (${pr}): STALLED (no exit after $Limit s), pid $($p.Id)"
    $report = Join-Path $dir "stall$i.txt"
    $lines = @("stall in run $i, pid $($p.Id), $(Get-Date -Format s)")
    # The game is Godot's child when started through the console wrapper.
    $kids = @(Get-CimInstance Win32_Process -Filter "ParentProcessId=$($p.Id)" | ForEach-Object { $_.ProcessId })
    foreach ($id in @($p.Id) + $kids) {
        $q = Get-Process -Id $id -ErrorAction SilentlyContinue
        if (-not $q) { continue }
        $c0 = $q.TotalProcessorTime; Start-Sleep 3; $q.Refresh()
        $lines += "process $id $($q.ProcessName): CPU over 3 s $((($q.TotalProcessorTime - $c0).TotalSeconds).ToString('N2')) s, responding $($q.Responding), working set $([int]($q.WorkingSet64 / 1MB)) MB, threads $($q.Threads.Count)"
        $lines += ($q.Threads | Sort-Object TotalProcessorTime -Descending | Select-Object -First 12 | ForEach-Object {
            # WaitReason throws for a thread that is not waiting, and this
            # script stops on errors: that ended the 2026-12-12 hunt at its
            # first stall, before the stacks were saved.
            $why = if ($_.ThreadState -eq "Wait") { $_.WaitReason } else { "" }
            "  thread $($_.Id) $($_.ThreadState) $why cpu $($_.TotalProcessorTime.TotalSeconds.ToString('N2')) s"
        })
        if ($gdb) {
            $lines += "--- gdb, process ${id}:"
            $lines += (& $gdb -batch -nx -p $id -ex "set pagination off" -ex "info threads" -ex "thread apply all bt 25" -ex "detach" 2>&1 | Select-Object -First 1500)
        }
    }
    $lines += "--- last output:"
    $lines += (Get-Content $out -Tail 40)
    $lines | Set-Content $report
    Write-Host "  report -> $report"
    foreach ($id in $kids + @($p.Id)) { Stop-Process -Id $id -Force -ErrorAction SilentlyContinue }
}
$n = $times.Count
Write-Host ("{0} runs: {1} stalled; finished runs took {2:N1} to {3:N1} s" -f $Runs, $stalls, ($times | Measure-Object -Minimum).Minimum, ($times | Measure-Object -Maximum).Maximum)
