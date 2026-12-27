# SPDX-License-Identifier: Apache-2.0
# Builds the minimum-spec bench kit (D-203): the Windows demo plus one
# double-click file, "Run min-spec bench.bat", zipped as
# out\QuickTurnSim_MinSpecBench.zip. Copy the zip to a low-end or
# integrated-GPU PC, unzip, double-click; it leaves one results zip to send
# back, read by tools\minspec_results.py.
#
#   tools\minspec_kit.ps1                 (uses out\QuickTurnSimDemo as built)
#   tools\minspec_kit.ps1 -Build -Template <slim template exe>
param(
    [switch]$Build,
    [string]$Template = ""
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$demo = Join-Path $root "out\QuickTurnSimDemo"
if ($Build) {
    $pkgArgs = @("-NoProfile", "-File", (Join-Path $PSScriptRoot "package.ps1"), "-Demo")
    if ($Template) { $pkgArgs += @("-Template", $Template) }
    & powershell @pkgArgs
    if ($LASTEXITCODE -ne 0) { throw "package.ps1 failed" }
}
if (-not (Test-Path (Join-Path $demo "QuickTurnSimDemo.exe"))) {
    throw "no demo build in ${demo}: run tools\package.ps1 -Demo first, or pass -Build"
}
$kit = Join-Path $root "out\QuickTurnSim_MinSpecBench"
if (Test-Path $kit) { Remove-Item -Recurse -Force $kit }
Copy-Item -Recurse $demo $kit
# Nothing from benches run on this PC.
Get-ChildItem $kit -Filter "render_bench_*.txt" | Remove-Item
Get-ChildItem $kit -Directory -Filter "minspec_*" | Remove-Item -Recurse
Copy-Item (Join-Path $PSScriptRoot "minspec\minspec_bench.ps1") $kit
$bat = "@echo off`r`n" +
    "rem Quick Turn Sim minimum-spec bench (D-203). About 7 minutes; the computer drives.`r`n" +
    "rem Close other programs, plug a laptop in, and leave the PC alone until it says Finished.`r`n" +
    "powershell -NoProfile -ExecutionPolicy Bypass -File `"%~dp0minspec_bench.ps1`"`r`n" +
    "echo.`r`npause`r`n"
Set-Content -Encoding ascii -Path (Join-Path $kit "Run min-spec bench.bat") -Value $bat
$readme = @"
Quick Turn Sim: minimum-spec bench

1. Unzip this folder anywhere (not inside the zip view).
2. Close other programs. Plug a laptop in.
3. Double-click "Run min-spec bench.bat". Windows may ask about an
   unknown publisher: More info, then Run anyway.
4. Leave the PC alone for about 7 minutes. The game opens four times; the
   computer drives each time. No wheel or controller is needed or used.
5. When it says Finished, send back the one file it shows:
   QTS_minspec_results_<date>.zip

What it records: Windows version, CPU, RAM, graphics card and driver,
screen size, whether a laptop is on battery, and the game's frame times.
No names, serial numbers or files of yours.
"@
Set-Content -Encoding ascii -Path (Join-Path $kit "MIN-SPEC BENCH README.txt") -Value $readme
$zip = Join-Path $root "out\QuickTurnSim_MinSpecBench.zip"
if (Test-Path $zip) { Remove-Item $zip }
Compress-Archive -Path (Join-Path $kit "*") -DestinationPath $zip
$mb = (Get-Item $zip).Length / 1MB
Write-Host ("min-spec kit: {0} ({1:N1} MB)" -f $zip, $mb)
