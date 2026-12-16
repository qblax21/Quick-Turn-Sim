# SPDX-License-Identifier: Apache-2.0
# Builds a standalone folder that runs without Rust or the Godot editor
# project: the executable, the game pack, the simulation library and the
# data files.
#
#   powershell -ExecutionPolicy Bypass -File tools\package.ps1
#   powershell -ExecutionPolicy Bypass -File tools\package.ps1 -Godot C:\path\to\godot.exe
#
# With Godot's export templates installed (Editor > Manage Export Templates)
# the folder holds a proper release executable. Without them the script
# falls back to a development package that uses a copy of the Godot editor
# binary as the runtime: it plays the same, but it is larger and is not what
# should be shipped.

#
# -Demo builds the demo (D-115, D-200): every car and track, the first-run
# wizard, the library from the stripped "dist" profile and the "Windows
# Demo" export preset. It zips the folder and prints the download and
# install sizes (as it does for the full game). With -CheckBudget it fails if the parts this project
# ships (game pack, library, data; the Godot runtime is fixed per engine
# version) go over the budget in tools\demo_budget.txt.

param(
    [string]$Godot = "",
    [string]$Out = "",
    [switch]$Demo,
    [switch]$CheckBudget,
    # The full game as it would go on the store (D-132): the library from
    # the stripped "dist" profile, as the demo's. Without it the full game
    # gets the "release" library, with symbols, for testers.
    [switch]$Ship,
    # A release template to use as the runtime instead of the stock one,
    # such as the slimmed build from tools\build_template.ps1 (D-121).
    [string]$Template = "",
    # The Linux build (D-141), for Linux and the Steam Deck: run on Linux,
    # with -Template the Linux release template (tools/build_template.sh).
    [switch]$Linux,
    # Where car packs are kept between builds (D-152), by a hash of what
    # goes into them: Godot gives an imported model new random ids on every
    # import, so a car is exported again only when its files change.
    [string]$PackCache = ""
)

# The demo (D-200): a free test drive of every car on every track, in time
# trial and drift school. Before, a slice of two cars on two tracks (D-146,
# D-190). Empty lists mean every car and track in data/.
$demoCars = @()
$demoTracks = @()

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

# The product name lives in one constants file; the folder and executable
# take their name from it.
$constants = Get-Content (Join-Path $root "crates/qts-core/src/constants.rs") -Raw
if ($constants -notmatch 'PRODUCT_NAME: &str = "([^"]+)"') {
    Write-Error "Could not read the product name from constants.rs."
}
$name = $Matches[1] -replace '[^A-Za-z0-9]', ''

if (-not $Godot) {
    # Prefer the console executable: the windowed one prints nothing, so its
    # version cannot be read.
    $found = Get-ChildItem "$env:LOCALAPPDATA\Microsoft\WinGet\Packages" -Recurse -Filter "Godot_v*_win64_console.exe" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($found) {
        $Godot = $found.FullName
    } else {
        $command = Get-Command godot -ErrorAction SilentlyContinue
        if ($command) { $Godot = $command.Source }
    }
}
if (-not $Godot -or -not (Test-Path $Godot)) {
    Write-Error "Godot was not found. Pass its path with -Godot."
}

$cargoProfile = if ($Demo -or $Ship) { "dist" } else { "release" }
cargo build --profile $cargoProfile -p qts-godot
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
$library = if ($Linux) { Join-Path $root "target/$cargoProfile/libqts_godot.so" } else { Join-Path $root "target/$cargoProfile/qts_godot.dll" }
New-Item -ItemType Directory -Force -Path (Join-Path $root "godot/bin") | Out-Null
Copy-Item -Force $library (Join-Path $root "godot/bin")
if ($Linux -and -not $Template) { Write-Error "The Linux build needs -Template (tools/build_template.sh)." }

if (-not $Out) { $Out = Join-Path $root "out" }
# Godot resolves a relative export path from the project folder.
if (-not [IO.Path]::IsPathRooted($Out)) { $Out = Join-Path $root $Out }
if ($Demo) { $name = "${name}Demo" }
$exeName = if ($Linux) { "$name.x86_64" } else { "$name.exe" }
$dist = Join-Path $Out $name
$os = if ($Linux) { "Linux" } else { "Windows" }
$preset = if ($Demo) { "$os Demo" } elseif ($Linux) { "Linux" } else { "Windows Desktop" }
if (Test-Path $dist) { Remove-Item -Recurse -Force -Confirm:$false $dist }
New-Item -ItemType Directory -Force -Path $dist | Out-Null

# "4.7.2.stable.official.abcdef" -> "4.7.2.stable"
$reported = & $Godot --version
$first = $reported | Where-Object { $_ -match '^\d' } | Select-Object -First 1
$version = "$first" -replace '^(\d+(\.\d+)+\.[a-z0-9]+).*$', '$1'
# Linux has no APPDATA, and is only packaged with -Template.
$stockTemplate = if ($env:APPDATA) { Join-Path $env:APPDATA "Godot\export_templates\$version\windows_release_x86_64.exe" } else { "" }
$project = Join-Path $root "godot"
# Shaders baked into the pack (D-193, export presets' shader_baker): Godot
# compiles them only when it exports with a rendering device, so here the
# editor exports with a window. CI runners have no GPU and export headless,
# which leaves the shaders to compile on the player's first launch.
# @(...) around the if: its output is unrolled, and a lone "--headless"
# string splats character by character (the D-193 CI failure).
$exportMode = @(if ($env:CI -or $Linux) { "--headless" })
# An export with a window lets the editor save project.godot its own way: it
# dropped rendering_device/fallback_to_opengl3 (the OpenGL fallback) and
# reordered keys, and the car packs' cache key hashes that file. Each export
# puts the file back byte for byte.
$projectFile = Join-Path $project "project.godot"
function Invoke-Export([string[]]$ExportArgs) {
    $saved = [IO.File]::ReadAllBytes($projectFile)
    try {
        & $Godot @exportMode --path $project @ExportArgs | Out-Null
    } finally {
        $now = [IO.File]::ReadAllBytes($projectFile)
        if ([Convert]::ToBase64String($now) -ne [Convert]::ToBase64String($saved)) {
            [IO.File]::WriteAllBytes($projectFile, $saved)
        }
    }
}

if ($Template) {
    if (-not (Test-Path $Template)) { Write-Error "No template at $Template." }
    # The pack, beside a copy of the custom runtime: the same pair a release
    # export makes, without the stock template.
    Invoke-Export @("--export-pack", $preset, (Join-Path $dist "$name.pck"))
    Copy-Item -Force $Template (Join-Path $dist $exeName)
    if ($Linux) {
        chmod +x (Join-Path $dist $exeName)
        # Godot's Linux build keeps its symbol table; a release has no use
        # for it (the Windows linker leaves it out of the .exe already).
        strip --strip-all (Join-Path $dist $exeName)
    }
    $kind = "release (custom template)"
} elseif ($stockTemplate -and (Test-Path $stockTemplate)) {
    Invoke-Export @("--export-release", $preset, (Join-Path $dist "$name.exe"))
    $kind = "release"
} else {
    Invoke-Export @("--export-pack", $preset, (Join-Path $dist "$name.pck"))
    # The windowed engine binary sits beside the console one.
    $engine = $Godot -replace '_console\.exe$', '.exe'
    Copy-Item -Force $engine (Join-Path $dist "$name.exe")
    $kind = "development"
}
if (-not (Test-Path (Join-Path $dist "$name.pck"))) {
    Write-Error "The export did not produce $name.pck."
}

# Each car's model is its own pack in packs/ (D-152), loaded by main.gd at
# start: a change to one car or to the game's code leaves the rest of the
# build byte for byte as it was, so a Steam update stays small.
$packCars = if ($Demo -and $demoCars.Count -gt 0) { $demoCars } else {
    Get-ChildItem (Join-Path $project "assets/cars") -Filter *.glb | ForEach-Object { $_.BaseName }
}
New-Item -ItemType Directory -Force -Path (Join-Path $dist "packs") | Out-Null
if (-not $PackCache) { $PackCache = Join-Path $root "out/pack-cache" }
New-Item -ItemType Directory -Force -Path $PackCache | Out-Null
$sha = [Security.Cryptography.SHA256]::Create()
foreach ($car in $packCars) {
    # The key: the engine version, the export presets, the project
    # settings and every file of this car's model (textures and import
    # settings included).
    $inputs = @((Join-Path $project "export_presets.cfg"), (Join-Path $project "project.godot")) +
        @(Get-ChildItem (Join-Path $project "assets/cars") -File |
            Where-Object { $_.Name.StartsWith("$car.") -or $_.Name.StartsWith("${car}_") } |
            Sort-Object Name | ForEach-Object { $_.FullName })
    $text = "$version`n" + (($inputs | ForEach-Object {
        "$(Split-Path -Leaf $_) $((Get-FileHash -Algorithm SHA256 $_).Hash)"
    }) -join "`n")
    $key = -join ($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($text)) | Select-Object -First 8 | ForEach-Object { $_.ToString("x2") })
    $cached = Join-Path $PackCache "$car-$key.pck"
    if (-not (Test-Path $cached)) {
        Invoke-Export @("--export-pack", "Car $car", $cached)
        if (-not (Test-Path $cached)) { Write-Error "The export did not produce the $car pack." }
        Write-Host "Exported the $car pack ($key)"
    } else {
        Write-Host "Reused the $car pack ($key)"
    }
    Copy-Item -Force $cached (Join-Path $dist "packs/$car.pck")
}

Copy-Item -Force $library $dist
Copy-Item -Recurse -Force (Join-Path $root "data") (Join-Path $dist "data")
if ($Demo) {
    # Only the demo's cars and tracks; the validation targets are for tests.
    Remove-Item -Recurse -Force -Confirm:$false (Join-Path $dist "data/validation")
    foreach ($pair in @(@("cars", $demoCars), @("tracks", $demoTracks))) {
        if ($pair[1].Count -eq 0) { continue }
        Get-ChildItem (Join-Path $dist "data/$($pair[0])") -Filter *.toml |
            Where-Object { $pair[1] -notcontains $_.BaseName } |
            Remove-Item -Force -Confirm:$false
    }
}
foreach ($file in @("LICENSE", "LICENSE-ASSETS", "README.md")) {
    Copy-Item -Force (Join-Path $root $file) $dist
}

# One double-click for a tester (D-125): the render bench at Low and High,
# and the low-end run; each writes render_bench_<date>.txt beside the game.
if ($Linux) {
    # The same runs for a Linux tester or a Steam Deck (D-141).
    $sh = "#!/bin/sh`n# About 10 minutes: the computer drives a lap of Harrow at Low, then at High.`n# The results file is render_bench_*.txt in this folder. Please send it back.`ncd `"`$(dirname `"`$0`")`"`n./$exeName -- --render-bench=all`n"
    Set-Content -NoNewline -Encoding ascii -Path (Join-Path $dist "run_render_bench.sh") -Value $sh
    chmod +x (Join-Path $dist "run_render_bench.sh")
}
$benchNote = "echo.`r`necho The results file is render_bench_*.txt in this folder. Please send it back.`r`npause`r`n"
if (-not $Linux) { Set-Content -Encoding ascii -Path (Join-Path $dist "Run render bench.bat") -Value ("@echo off`r`nrem About 10 minutes: the computer drives a lap of Harrow at Low, then at High.`r`n`"%~dp0$name.exe`" -- --render-bench=all`r`n" + $benchNote)
Set-Content -Encoding ascii -Path (Join-Path $dist "Run render bench (low-end).bat") -Value ("@echo off`r`nrem Low preset with the 3D capped at 1280x720, on a second GPU if there is one.`r`n`"%~dp0$name.exe`" --gpu-index 1 -- --render-bench=Low --bench-low-end`r`n" + $benchNote) }

# Both builds are zipped and measured (the full game since D-132): the zip
# stands in for the download, since Steam compresses what it sends in its
# own way, and the folder is the install.
if ($true) {
    $zip = Join-Path $Out "$name.zip"
    if (Test-Path $zip) { Remove-Item -Force -Confirm:$false $zip }
    Compress-Archive -Path $dist -DestinationPath $zip -CompressionLevel Optimal
    $files = Get-ChildItem -Recurse -File $dist
    $install = ($files | Measure-Object Length -Sum).Sum
    $runtime = (Get-Item (Join-Path $dist $exeName)).Length
    $shipped = $install - $runtime
    $mb = { param($b) "{0:N1} MB" -f ($b / 1MB) }
    Write-Host ""
    $label = if ($Demo) { "Demo" } else { "Full game" }
    Write-Host "$label download (zip): $(& $mb (Get-Item $zip).Length)"
    Write-Host "$label install:        $(& $mb $install)"
    foreach ($f in $files | Sort-Object Length -Descending | Select-Object -First 5) {
        Write-Host ("  {0,-28} {1}" -f $f.Name, (& $mb $f.Length))
    }
    Write-Host "Shipped by this project (all but the Godot runtime): $(& $mb $shipped)"
    if ($Demo -and $CheckBudget) {
        $limits = @{}
        foreach ($line in Get-Content (Join-Path $root "tools/demo_budget.txt")) {
            if ($line -match '^\s*(shipped|install)\s+([\d.]+)') { $limits[$Matches[1]] = [double]$Matches[2] }
        }
        $checks = @(, @("shipped", $shipped))
        # The whole install is only ours to budget with our own runtime.
        if ($Template) { $checks += , @("install", $install) }
        foreach ($c in $checks) {
            $limit = $limits[$c[0]]
            if ($c[1] / 1MB -gt $limit) {
                Write-Error ("Over the demo size budget: {0} {1:N1} MB, budget {2} MB." -f $c[0], ($c[1] / 1MB), $limit)
            }
            Write-Host ("Within the {0} budget of {1} MB." -f $c[0], $limit)
            if ($c[1] / 1MB -gt 0.8 * $limit) {
                Write-Warning ("{0} is past 80 % of its budget ({1:N0} of {2} MB): time to trim (D-172)." -f $c[0], ($c[1] / 1MB), $limit)
            }
        }
    }
}

Write-Host ""
Write-Host "Packaged a $kind build in $dist"
Write-Host "Run $exeName from that folder."
if ($kind -eq "development") {
    Write-Host ""
    Write-Host "Export templates for Godot $version are not installed, so this folder"
    Write-Host "uses a copy of the Godot editor binary as its runtime. Install them from"
    Write-Host "the editor (Editor > Manage Export Templates) and run this script again"
    Write-Host "to get a release executable."
}
