#!/usr/bin/env sh
# SPDX-License-Identifier: Apache-2.0
# Builds the slimmed Godot 4.7.2 Linux release template (D-141) from source,
# with the same module profile as the Windows one (D-121,
# tools/godot_template/custom.py). For the Linux build and the Steam Deck.
#
#   tools/build_template.sh
#
# Needs git, a C++ toolchain, pkg-config and SCons. Godot loads the system
# libraries it uses (X11, ALSA, PulseAudio, udev, Vulkan, GL) at run time,
# so no development packages of them are needed. CI builds it on every
# profile change (the "linux template" job).
# Output: out/godot-template-linux/godot_template_release.x86_64
set -eu
cd "$(dirname "$0")/.."
root=$(pwd)
src=${1:-$root/out/godot-src-linux}
out=$root/out/godot-template-linux
if [ ! -f "$src/SConstruct" ]; then
    git clone --depth 1 --branch 4.7.2-stable https://github.com/godotengine/godot.git "$src"
fi
cd "$src"
# The command line wins over the profile's platform. No Wayland: SteamOS's
# game mode runs X11 programs through Xwayland, as do Linux desktops. No
# text-to-speech, D-Bus or system fonts, none of which the game uses.
# Optimised for size: built for speed it came to 55.7 MB, which with the
# game went over the demo's 56 MB install budget (the Windows one is 48 MB).
python3 -m SCons "profile=$root/tools/godot_template/custom.py" platform=linuxbsd     wayland=no speechd=no dbus=no fontconfig=no optimize=size "-j$(nproc)"
mkdir -p "$out"
cp bin/godot.linuxbsd.template_release.x86_64 "$out/godot_template_release.x86_64"
ls -l "$out/godot_template_release.x86_64"
