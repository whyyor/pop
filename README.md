# pop

A small, fast app launcher for macOS with an NvChad look. One Swift file, no dependencies, no special permissions.

![pop](screenshot.png)

- Opens as a single search line; apps show up as you type
- Fuzzy search: `dvr` finds **D**a**V**inci **R**esolve
- Calculator: type `24+4`, `24 plus 4`, `20% of 80` or `sqrt(2)`; Enter copies the answer
- Apps you open often move up; the boost halves every week
- Takes the keyboard without deactivating the app you're in
- About 20 to 30 MB of memory (macOS footprint, measured on macOS 27)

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

## Custom icons

Put `<app name in lowercase>.icns` or `.png` in `~/.config/pop/icons`, for example `helium.icns`, then restart `pop`.
Set `POP_ICONS` to use another folder.

## Commands

```
pop                        toggle the window
pop daemon [--key combo]   run in the background
pop search <text>          print the ranking with scores
pop calc <math>            print the answer
pop shot <file.png> [text] save a picture of the window
```

Usage counts stay on your Mac, in `~/.local/share/pop/usage.json`.
