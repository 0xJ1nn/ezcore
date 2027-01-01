<!-- SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception -->

# ezview

A windowed or headless debug player for one libretro core, run through the app's own
runtime (`ezcore_loop_*`): newest frame, frame-time percentiles, underruns and logs.
One command per stdin line lets a person or an agent play, screenshot and read logs.

## Build

```sh
cmake -S runtime -B build/ev -G Ninja -DCMAKE_C_COMPILER=gcc \
      -DCMAKE_BUILD_TYPE=Release -DEZCORE_BUILD_EZVIEW=ON
cmake --build build/ev -j 4
```
OFF by default; enabling it fetches SDL3 (pinned `release-3.4.22`) static. The player
lands at `build/ev/tools/ezview/ezview` (`.exe` on Windows).

## CLI

`ezview --core <lib> --content <file> [--system-dir D] [--save-dir D] [--out DIR]
[--scale N] [--control stdio] [--headless] [--frames N] [--option key=value]... [--ff N] [--mute]
[--log-pane N] [--label TEXT]`
`--out` defaults to `./ezview-out`: `log.txt`, `run.json`, `slotN.state`, screenshots.
`--headless` opens no window or audio device (CI/agent mode, monotonic pacing);
`--frames N` quits after N frames.

In a window, a log pane sits below the picture: a status line (the `--label` text or
the core name, the content, the frame size, fps, frames run and the error count) and
the newest `--log-pane N` log lines (default 16), errors in red and warnings in
yellow. `--log-pane 0` hides it and F2 toggles it.

## Keys

arrows d-pad · Z/X B/A · A/S Y/X · Q/W L/R · Enter/RShift Start/Select · Tab hold ×4
· F1 overlay · F2 log pane · P pause · F5/F8 save/load slot 1 · F12 screenshot · Esc quit. The first
gamepad uses the standard mapping; both sticks are analog.

## Control channel (`--control stdio`)

One command per line, one JSON reply (`{"ok":true,...}` / `{"ok":false,"error":"..."}`),
applied on the frame boundary. Buttons: up down left right a b x y l r l2 r2 l3 r3 start select.

```
press <b> [frames=6]  hold <b> <frames>  release <b>  quit  stats  log [n]
axis <left|right> <x> <y>  run <frames>  screenshot <name>  capture <name>  save|load <slot>
reset  pause on|off  ff <factor>  option <k> <v>  port <1-4> <device>  cheat <i> <code>
```

`screenshot` writes the core's frame alone; `capture` writes the whole window as it
is shown, picture, overlay and log pane together (windowed runs only).

