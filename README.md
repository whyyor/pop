# pop

A small, fast launcher for macOS with an NvChad look. One Swift file, no dependencies, no special permissions.

![pop opening apps, calculating, converting units, searching a site, and showing clipboard history, projects and ports](screenshot.png)

## Why

On macOS 27, Spotlight's search window is part of an app called "Siri AI". It stays open in the background even with Siri
turned off, and it grew to over 160 MB on my Mac.

I wanted a launcher that uses less memory and looks like the rest of my setup (NvChad, terminal apps), so I made `pop`:

| | Memory |
|---|---|
| Siri AI (Spotlight's window), restarted and not used | 62 MB |
| Siri AI, after a few hours | 162 to 170 MB |
| `pop`, just started | about 13 MB |
| `pop`, after use | about 20 to 40 MB |

Measured with macOS's `footprint` tool on one Mac running macOS 27.3.1. Yours will differ.

**Installing `pop` doesn't remove Spotlight.** macOS keeps Siri AI running, and System Integrity Protection blocks
stopping it. You only get its memory back if you can keep it from starting. You can ask macOS not to start it at the next
login, but it may turn it back on:

```sh
launchctl disable gui/$(id -u)/com.apple.campo   # undo: launchctl enable gui/$(id -u)/com.apple.campo
```

If that works, Spotlight's own window stops opening too. Even if it doesn't, you still get a keyboard-first launcher in one
file you can read and change.

## Features

- Opens as a single search line; apps show up as you type
- Fuzzy search: `dvr` finds **D**a**V**inci **R**esolve
- Apps you open often move up; the boost halves every week
- Takes the keyboard without deactivating the app you're in

## What you can type

| Type | What it does |
|---|---|
| `sys` | Find an app |
| `24 plus 4`, `20% of 80`, `sqrt(2)` | Calculator; Enter copies the answer |
| `5 miles in km`, `100f to c`, `1 gib in mb` | Unit conversion |
| `clip`, `clip text` | Clipboard history; `Ctrl-x` forgets an entry |
| `port`, `port 3000` | What's listening on a port; Enter twice stops it |
| `p name` | Open a project folder |
| `gh text` | Search a site (your own list) |
| `?` | Show all of this |

Clipboard history keeps the last 200 texts in memory only, so it's gone when `pop` quits. It skips anything a password
manager marks as private.

## Install

Needs the Xcode Command Line Tools.

```sh
git clone https://github.com/whyyor/pop.git && cd pop
mkdir -p ~/.local/bin
swiftc -O pop.swift -o ~/.local/bin/pop
~/.local/bin/pop daemon --key ctrl+opt+space
```

It uses `cmd+space` when you leave out `--key`. Turn off Spotlight's shortcut first, in
System Settings > Keyboard > Keyboard Shortcuts > Spotlight. To start it at login, run `pop daemon` from a LaunchAgent.

`--key` takes `cmd`, `ctrl`, `opt` and `shift` with `space`, `return`, `p` or `d`.

The interface uses JetBrainsMono Nerd Font Mono. Without it, text falls back to the system font and some icons won't show.

## Keys

| Key | Action |
|---|---|
| `↑` `↓`, `Tab`, `Ctrl-n/p`, `Ctrl-j/k` | Move |
| `Enter`, click | Open the app, switch to it, or copy the answer |
| `Ctrl-w` / `Ctrl-u` | Delete a word / clear |
| `Esc` | Close |

A green dot marks running apps.

## Settings

Optional, in `~/.config/pop/config.json` (or the file in `POP_CONFIG`). Changes apply the next time `pop` opens.

```json
{
  "projects": ["~/Projects"],
  "openProject": ["/usr/bin/open", "-a", "Terminal", "{dir}"],
  "links": {
    "gh": ["GitHub", "https://github.com/search?q={q}"]
  }
}
```

`openProject` is the program to run and its arguments. Use the program's full path.

## Custom icons

Put `<app name in lowercase>.icns` or `.png` in `~/.config/pop/icons`, for example `helium.icns`, then restart `pop`.
Set `POP_ICONS` to use another folder.

## Commands

```
pop                        toggle the window
pop daemon [--key combo]   run in the background
pop search <text>          print the ranking with scores
pop calc <math or units>   print the answer
pop shot <file.png> [text] save a picture of the window
```

Usage counts stay on your Mac, in `~/.local/share/pop/usage.json`.

## License

[MIT](LICENSE): use it, change it and share it, as long as you keep the copyright notice.
