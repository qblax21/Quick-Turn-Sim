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
param(
    [string]$Preset = "Low",
    [switch]$Software,
    [string]$Mask = "55",
    [string]$Resolution = "1280x800",
    [int]$Seconds = 60,
    [string]$Exe = "",
    [string]$Out = ""
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
if (-not $Exe) {
    $Exe = (Get-ChildItem "$env:LOCALAPPDATA\Microsoft\WinGet\Packages" -Recurse -Filter "Godot_v*_win64_console.exe" | Select-Object -First 1).FullName
}
if (-not $Out) { $Out = Join-Path $env:TEMP "qts_lowend_$($Preset)_$([int]$Software.IsPresent).txt" }

$gameArgs = @()
if ($Exe -match "Godot_v") { $gameArgs += @("--path", "`"$root\godot`"") }
$gameArgs += @("--resolution", $Resolution)
if ($Preset -eq "VeryLow") {
    if ($Software) { throw "SwiftShader is Vulkan only; Very Low draws with OpenGL." }
    $gameArgs += @("--rendering-method", "gl_compatibility", "--rendering-driver", "opengl3")
}
$gameArgs += @("--", "--render-bench=$Preset", "--bench-seconds=$Seconds")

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
