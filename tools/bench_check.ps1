# SPDX-License-Identifier: Apache-2.0
# The frame time check (D-130) on a render bench results file:
#   - no frame over 50 ms once the first 5 s are past (a "hitch" line the
#     bench wrote, other than those marked "before measuring");
#   - no preset's 1% low more than 15 % slower than tools\bench_baseline.txt,
#     where the results come from the same GPU as the baseline.
# Fails (exit 1) on either.
#
# One run's 1% low varies a lot from lap to lap (D-184). -Runs N benches N
# times and keeps every 1% low: the median is what is compared, and the
# spread (min, median, max and each run) goes into the reference file and,
# on CI, into the job summary.
#
#   powershell -ExecutionPolicy Bypass -File tools\bench_check.ps1 -Results path\render_bench_X.txt
#   powershell -ExecutionPolicy Bypass -File tools\bench_check.ps1 -Run [-Runs 5] [-Godot C:\path\godot.exe] [-Update]
#   powershell -ExecutionPolicy Bypass -File tools\bench_check.ps1 -From a.txt,b.txt -Update -Accept "why"
#
# -Run benches Low and High here first (about 4 minutes) and checks that
# file; -Update then makes it the baseline and the reference copy that CI
# checks (tools\bench_reference.txt). A CI runner has no GPU: frame times on
# its software renderer mean nothing, so CI checks the reference file
# measured on a real one and committed with the change.
param(
    [string]$Results = "",
    [switch]$Run,
    [int]$Runs = 1,
    [string]$Godot = "",
    [switch]$Update,
    # Results files already measured (each holding Low and High), used as
    # -Runs would use its own (D-186).
    [string[]]$From = @(),
    # With -Update: make a slower run the baseline anyway, for a cost that
    # was decided on; the reason goes into the reference. Never past a hitch.
    [string]$Accept = ""
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$baselinePath = Join-Path $root "tools\bench_baseline.txt"
$referencePath = Join-Path $root "tools\bench_reference.txt"
$slowerLimit = 1.15

# One preset per game process (D-186), each run again once if it stalls.
# About one bench process in ten stopped dead right after its warm-up on
# 2026-12-08 (three times); none in 88 runs on 2026-12-12 (D-193), cause
# not found. A stuck process's thread stacks are saved first (gdb, when
# installed) to %TEMP%\qts_bench_check_stall_*.txt, so the next one can be
# read. The two results files are joined into one: the Low file's header
# and section, then High's.
function Save-Stacks([int]$ProcessId, [string]$Preset) {
    $gdb = (Get-Command gdb -ErrorAction SilentlyContinue).Source
    $file = Join-Path ([System.IO.Path]::GetTempPath()) ("qts_bench_check_stall_{0}_{1}.txt" -f $Preset, (Get-Date -Format "yyyyMMdd-HHmmss"))
    $ids = @($ProcessId) + @(Get-CimInstance Win32_Process -Filter "ParentProcessId=$ProcessId" | ForEach-Object { $_.ProcessId })
    $lines = @()
    foreach ($id in $ids) {
        $q = Get-Process -Id $id -ErrorAction SilentlyContinue
        if (-not $q) { continue }
        $c0 = $q.TotalProcessorTime
        Start-Sleep -Seconds 2
        $q.Refresh()
        $lines += "process $id $($q.ProcessName): CPU over 2 s $((($q.TotalProcessorTime - $c0).TotalSeconds).ToString('N2')) s, responding $($q.Responding)"
        if ($gdb) { $lines += (& $gdb -batch -nx -p $id -ex "set pagination off" -ex "thread apply all bt 25" -ex "detach" 2>&1 | Select-Object -First 1500) }
    }
    $lines | Set-Content $file
    Write-Warning "Thread stacks of the stuck bench: $file"
}
function Invoke-Preset([string]$Preset) {
    $log = Join-Path ([System.IO.Path]::GetTempPath()) "qts_bench_check"
    for ($try = 1; $try -le 2; $try++) {
        $p = Start-Process $Godot -ArgumentList "--path", "`"$(Join-Path $root 'godot')`"", "--resolution", "1600x900", "--", "--render-bench=$Preset" -PassThru -NoNewWindow -RedirectStandardOutput "$log.out" -RedirectStandardError "$log.err"
        # A lap takes about two minutes: past 8 the game is stuck.
        if ($p.WaitForExit(8 * 60 * 1000)) { break }
        Save-Stacks $p.Id $Preset
        Get-CimInstance Win32_Process -Filter "ParentProcessId=$($p.Id)" | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -Confirm:$false -ErrorAction SilentlyContinue }
        Stop-Process -Id $p.Id -Force -Confirm:$false
        Get-Content "$log.out" | Select-Object -Last 3 | ForEach-Object { Write-Host $_ }
        if ($try -eq 2) { Write-Error "The $Preset bench did not finish within 8 minutes, twice." }
        Write-Warning "The $Preset bench did not finish within 8 minutes and was stopped; running it again."
    }
    Get-Content "$log.out" | Where-Object { $_ -match "^render bench" } | ForEach-Object { Write-Host $_ }
    $written = Get-Content "$log.out" | Where-Object { $_ -match '^render bench: results written to (.+)$' } | Select-Object -Last 1
    if (-not $written) { Write-Error "The $Preset bench wrote no results file." }
    return ($written -replace '^render bench: results written to ', '').Trim()
}

function Invoke-Bench {
    $low = Invoke-Preset "Low"
    $high = Invoke-Preset "High"
    $lines = @(Get-Content $low)
    $highLines = @(Get-Content $high)
    $from = [Array]::IndexOf($highLines, "[High]")
    if ($from -lt 0) { Write-Error "The High results have no [High] section." }
    [IO.File]::WriteAllLines($low, [string[]]($lines + $highLines[$from..($highLines.Count - 1)]))
    return $low
}
if ($Run) {
    if (-not $Godot) {
        $found = Get-ChildItem "$env:LOCALAPPDATA\Microsoft\WinGet\Packages" -Recurse -Filter "Godot_v*_win64_console.exe" -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($found) { $Godot = $found.FullName }
    }
    if (-not $Godot) { Write-Error "Pass -Godot." }
    $Results = Invoke-Bench
    $runFiles = @($Results)
    for ($k = 2; $k -le $Runs; $k++) { $runFiles += Invoke-Bench }
}
$From = @($From | ForEach-Object { $_ -split "," } | Where-Object { $_ })
if ($From.Count -gt 0) { $runFiles = $From; $Results = $From[0] }
if (-not $Results) { $Results = $referencePath }

# One record per preset block: its 1% low and the hitches it lists.
function Read-Bench([string]$path) {
    $gpu = ""
    $blocks = [ordered]@{}
    $cur = $null
    foreach ($line in Get-Content $path) {
        if ($line -match '^GPU {2,}(?!time)(.+)$') { $gpu = $Matches[1].Trim() }
        elseif ($line -match '^\[(\w+)\]$') { $cur = @{ low1 = 0.0; hitches = @(); spread = "" }; $blocks[$Matches[1]] = $cur }
        elseif ($line -match '^spread\s+(\w+) 1% low over \d+ runs: min [\d.]+, median ([\d.]+),') {
            # Several runs (D-184): their median is the figure.
            if ($blocks.Contains($Matches[1])) {
                $blocks[$Matches[1]].low1 = [double]$Matches[2]
                $blocks[$Matches[1]].spread = $line -replace '^spread\s+\w+ 1% low ', ''
            }
        }
        elseif ($cur -and $line -match '1% low ([\d.]+) ms') { $cur.low1 = [double]$Matches[1] }
        elseif ($cur -and $line -match '^\s+hitch\s+(.+)$') { $cur.hitches += $Matches[1] }
    }
    return @{ gpu = $gpu; blocks = $blocks }
}

$baseline = @{}
$baseGpu = ""
if (Test-Path $baselinePath) {
    foreach ($line in Get-Content $baselinePath) {
        if ($line -match '^gpu\s+(.+)$') { $baseGpu = $Matches[1].Trim() }
        elseif ($line -match '^low1_ms\s+(\w+)\s+([\d.]+)') { $baseline[$Matches[1]] = [double]$Matches[2] }
    }
}
function Test-Bench($bench) {
    $script:hitched = $false
    $script:slow = $false
    Write-Host "Checking $Results ($($bench.gpu))"
    foreach ($preset in $bench.blocks.Keys) {
        $b = $bench.blocks[$preset]
        $late = @($b.hitches | Where-Object { $_ -notmatch 'before measuring' })
        if ($late.Count -gt 0) {
            $script:hitched = $true
            Write-Host "$preset fails: $($late.Count) frames over 50 ms after the first 5 s"
            $late | ForEach-Object { Write-Host "  $_" }
        } else {
            Write-Host "$preset passes: no frame over 50 ms after the first 5 s"
        }
        if ($b.spread) { Write-Host "$preset 1% low $($b.spread)" }
        if ($baseline.ContainsKey($preset) -and $bench.gpu -eq $baseGpu) {
            $ratio = $b.low1 / $baseline[$preset]
            $line = "{0} 1% low {1:N2} ms against the baseline's {2:N2} ms ({3:+0;-0} %)" -f $preset, $b.low1, $baseline[$preset], (($ratio - 1) * 100)
            if ($ratio -gt $slowerLimit) { $script:slow = $true; Write-Host "$line : more than 15 % slower" } else { Write-Host $line }
        } elseif ($baseline.ContainsKey($preset)) {
            Write-Host "$preset 1% low not compared: the baseline was measured on $baseGpu"
        }
    }
}
$bench = Read-Bench $Results
# Several runs: each preset's 1% lows, their median the figure, and every
# run's hitches counted.
$spreadLines = @()
if ($runFiles.Count -gt 1) {
    $all = @{}
    foreach ($f in $runFiles) {
        $one = Read-Bench $f
        foreach ($preset in $one.blocks.Keys) {
            if (-not $all.ContainsKey($preset)) { $all[$preset] = @() }
            $all[$preset] += $one.blocks[$preset].low1
            if ($f -ne $Results -and $bench.blocks.Contains($preset)) { $bench.blocks[$preset].hitches += $one.blocks[$preset].hitches }
        }
    }
    foreach ($preset in @($bench.blocks.Keys)) {
        $v = @($all[$preset] | Sort-Object)
        $median = $v[[int][math]::Floor($v.Count / 2)]
        $text = "over {0} runs: min {1:N2}, median {2:N2}, max {3:N2} ms (runs: {4})" -f $v.Count, $v[0], $median, $v[-1], (($all[$preset] | ForEach-Object { "{0:N2}" -f $_ }) -join ", ")
        $bench.blocks[$preset].low1 = $median
        $bench.blocks[$preset].spread = $text
        $spreadLines += "spread      $preset 1% low $text"
    }
}
Test-Bench $bench
# Frame times on a desktop vary from run to run by around 15 %: one slow
# 1% low gets a second run, and the better of the two counts. Not needed
# with several runs, whose median is already the figure.
if ($Run -and $Runs -le 1 -and $script:slow -and -not $script:hitched) {
    Write-Host "1% low over the line: running the bench once more"
    $second = Invoke-Bench
    $other = Read-Bench $second
    foreach ($preset in @($bench.blocks.Keys)) {
        if ($other.blocks.Contains($preset) -and $other.blocks[$preset].low1 -lt $bench.blocks[$preset].low1) {
            $bench.blocks[$preset].low1 = $other.blocks[$preset].low1
        }
        if ($other.blocks.Contains($preset)) { $bench.blocks[$preset].hitches += $other.blocks[$preset].hitches }
    }
    $Results = $second
    Test-Bench $bench
}
$failed = $script:hitched -or $script:slow

# On CI, the figures and their spread in the job summary (D-184).
if ($env:GITHUB_STEP_SUMMARY) {
    $md = @("### Frame times on $($bench.gpu) (the committed reference)", "",
        "| Preset | 1% low (ms) | Spread | Baseline (ms) |", "| --- | --- | --- | --- |")
    foreach ($preset in $bench.blocks.Keys) {
        $b = $bench.blocks[$preset]
        $spread = if ($b.spread) { $b.spread } else { "one run" }
        $base = if ($baseline.ContainsKey($preset)) { "{0:N2}" -f $baseline[$preset] } else { "-" }
        $md += ("| {0} | {1:N2} | {2} | {3} |" -f $preset, $b.low1, $spread, $base)
    }
    Add-Content $env:GITHUB_STEP_SUMMARY $md
}

if ($Update) {
    if ($script:hitched -or ($script:slow -and -not $Accept)) { Write-Error "Not making a failing run the baseline." }
    if ($Accept) {
        $spreadLines += "accepted    $Accept"
        $failed = $script:hitched
    }
    $lines = @(
        "# The 1% low frame time per preset that tools\bench_check.ps1 compares",
        "# against (D-130); written by bench_check.ps1 -Run -Update.",
        "gpu $($bench.gpu)"
    )
    foreach ($preset in $bench.blocks.Keys) { $lines += ("low1_ms {0} {1:N2}" -f $preset, $bench.blocks[$preset].low1) }
    Set-Content -Encoding ascii $baselinePath $lines
    # A copy by content: the bench file sits in AppData, which Copy-Item
    # refuses to copy into the repository on some machines.
    Set-Content -Encoding utf8 $referencePath (@(Get-Content -Encoding utf8 $Results) + $spreadLines)
    Write-Host "Baseline and reference updated from $Results"
}
if ($failed) { exit 1 }
