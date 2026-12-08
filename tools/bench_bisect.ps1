# SPDX-License-Identifier: Apache-2.0
# Frame-time bisect helper (D-186): benches Low on each given commit, N runs
# each, in a scratch worktree (the checkout you work in is not touched), and
# prints the median 1% low and mean frame time per commit.
#
#   powershell -ExecutionPolicy Bypass -File tools\bench_bisect.ps1 -Commits 07cc6b9,bbcd372 [-Runs 5]
#
# Every run is started with --bench-no-spikes, so commits from before the
# spike log (D-184) and after it are measured the same way. Screen on, PC
# otherwise idle: with the display asleep Windows paces frames and the
# numbers mean nothing (D-184).
param(
    [Parameter(Mandatory = $true)][string[]]$Commits,
    [int]$Runs = 5,
    [string]$Godot = "",
    [string]$Work = "",
    [string]$Extra = ""
)
$ErrorActionPreference = "Stop"
# -File hands "a,b,c" over as one string.
$Commits = @($Commits | ForEach-Object { $_ -split "," } | Where-Object { $_ })
$root = Split-Path -Parent $PSScriptRoot
if (-not $Work) { $Work = Join-Path (Split-Path -Parent $root) "qts-bisect" }
if (-not $Godot) {
    $Godot = (Get-ChildItem "$env:LOCALAPPDATA\Microsoft\WinGet\Packages" -Recurse -Filter "Godot_v*_win64_console.exe" | Select-Object -First 1).FullName
}
if (-not (Test-Path $Work)) { git -C $root worktree add --detach $Work | Out-Null }
$env:CARGO_TARGET_DIR = "$Work-target"
$rows = @()
foreach ($c in $Commits) {
    git -C $Work checkout --quiet --force --detach $c
    if ($LASTEXITCODE -ne 0) { throw "checkout $c failed" }
    Write-Host "== $c $(git -C $Work log -1 --format=%s)"
    & cargo build --quiet --release -p qts-godot --manifest-path (Join-Path $Work "Cargo.toml")
    if ($LASTEXITCODE -ne 0) { throw "build of $c failed" }
    New-Item -ItemType Directory -Force (Join-Path $Work "godot\bin") | Out-Null
    Copy-Item -Force (Join-Path $env:CARGO_TARGET_DIR "release\qts_godot.dll") (Join-Path $Work "godot\bin\")
    # The import writes harmless errors to stderr; they must not stop the script.
    $ErrorActionPreference = "Continue"
    & $Godot --headless --path (Join-Path $Work "godot") --import *> $null
    $ErrorActionPreference = "Stop"
    $lows = @(); $means = @(); $stuck = 0
    for ($k = 1; $k -le $Runs; $k++) {
        $log = Join-Path $env:TEMP "qts_bisect"
        $gargs = @("--path", "`"$(Join-Path $Work 'godot')`"", "--resolution", "1600x900", "--", "--render-bench=Low", "--bench-no-spikes")
        if ($Extra) { $gargs += $Extra -split " " }
        $p = Start-Process $Godot -ArgumentList $gargs -PassThru -NoNewWindow -RedirectStandardOutput "$log.out" -RedirectStandardError "$log.err"
        # A lap takes about 2 minutes. Commits D-182 to D-185 can pause a bench
        # for good when an attached wheel goes quiet (fixed in D-186): such a
        # run is stopped and run again.
        if (-not $p.WaitForExit(6 * 60 * 1000)) {
            Stop-Process -Id $p.Id -Force -Confirm:$false
            $stuck++
            if ($stuck -gt 3) { throw "bench on $c stuck 4 times" }
            Write-Host "   run $k stuck (stopped); running it again"
            $k--
            continue
        }
        $written = (Get-Content "$log.out" | Where-Object { $_ -match 'results written to' } | Select-Object -Last 1) -replace '^.*results written to ', ''
        if (-not $written) { Get-Content "$log.out", "$log.err" | Select-Object -Last 20; throw "no results on $c" }
        $written = $written.Trim() -replace "^user://", "$env:APPDATA\Godot\app_userdata\sim-frontend\"
        $m = Select-String -Path $written -Pattern 'frame time\s+mean ([\d.]+) ms.*1% low ([\d.]+) ms' | Select-Object -First 1
        $means += [double]$m.Matches[0].Groups[1].Value
        $lows += [double]$m.Matches[0].Groups[2].Value
        Write-Host ("   run {0}: mean {1:N2} ms, 1% low {2:N2} ms" -f $k, $means[-1], $lows[-1])
    }
    $sl = $lows | Sort-Object; $sm = $means | Sort-Object
    $row = "{0}  1% low median {1:N2} ms (min {2:N2}, max {3:N2}), mean median {4:N2} ms  {5}" -f $c, $sl[[int][math]::Floor($sl.Count / 2)], $sl[0], $sl[-1], $sm[[int][math]::Floor($sm.Count / 2)], (git -C $Work log -1 --format=%s)
    Write-Host $row
    $rows += $row
}
""
$rows
