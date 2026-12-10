# Task Manager for macish

<img src="macish/icons/io.github.antoniopicone.TaskManager.svg" alt="" width="96">

A task manager for **macish**, a Quickshell shell on Hyprland: it shows how much
memory and CPU your apps use, and lets you pause or close them.

It is a fork of [avillagran/omarchy-task-manager](https://github.com/avillagran/omarchy-task-manager)
(v0.4.0) by Andrés Villagrán.

## Features

- **Segmented RAM bar**, one colour per app, with a legend for background
  processes.
- **Pause and resume** a whole app (`cgroup.freeze`): while it is stopped, the
  kernel can move its memory to zram/swap.
- **Close** an app or a single process, or kill a window by clicking on it.
- **Search** by name or PID, and sort by column.
- **Automatic memory management** (optional): a user service limits background
  processes when RAM runs low.
- Interface in English, Italian, Spanish, Portuguese, French and German.
- Kinetic scrolling with bounce at the edges.

No root required.

## Requirements

- Hyprland and Quickshell, with cgroup v2.
- `python3`: enough for the light engine.
- Optional: Rust (`cargo`) for the full engine, built locally with no external
  dependencies.

## Installation

```sh
git clone https://github.com/antoniopicone/task-manager
cd task-manager
./macish/install.sh              # add --governor for automatic memory management
```

The script copies the app to `~/.config/quickshell/taskmanager/` and installs the
`~/.local/bin/task-manager` command, the menu entry, the icons and the service.

Two steps are left to do by hand:

1. add the rule in [`macish/hyprland.lua`](macish/hyprland.lua) to
   `~/.config/hypr/hyprland.lua`, so that the window opens floating and centred;
2. if you want a button in the quick settings panel, insert
   [`macish/ControlCenter.snippet.qml`](macish/ControlCenter.snippet.qml) into
   `ControlCenter.qml`.

## Usage

`task-manager` opens and closes the window.

| Key | Action |
|---|---|
| `↑` `↓` | select |
| `→` `←` | expand or collapse the process tree |
| `Enter` | focus the app |
| `Space` or `P` | pause / resume |
| `X` or `Del` | close the app |
| `K` | kill the window you click on |
| `/` | search |
| `O` | settings |
| `R` | refresh |
| `Esc` | close the Task Manager |

When you close the window the program exits, unless some apps are still paused.

## Automatic memory management

```sh
systemctl --user enable --now task-manager-governor     # enable
systemctl --user disable --now task-manager-governor    # disable
```

Apps are paused automatically only if "Watchdog" is also turned on in the
settings. With memory-heavy workloads (LLMs, GPU jobs) the *Conservative* profile
is the better choice.

## Uninstall

Resume any paused apps first, then:

```sh
systemctl --user disable --now task-manager-governor
rm -rf ~/.config/quickshell/taskmanager ~/.local/bin/task-manager \
  ~/.local/share/applications/task-manager.desktop \
  ~/.local/share/icons/hicolor/scalable/apps/io.github.antoniopicone.TaskManager.svg \
  ~/.config/quickshell/macish/icons/taskmanager-symbolic.svg \
  ~/.config/systemd/user/task-manager-governor.service
systemctl --user daemon-reload
```

Preferences and cache live in `~/.local/state/omarchy-task-manager/` and
`~/.cache/omarchy-task-manager/`.

## Layout

    shell.qml                runs the app as a separate Quickshell instance
    BarWidget.qml            window and UI logic
    Commons/, Ui/            adapters that replace the Omarchy modules
    KineticScroll.qml        kinetic scrolling
    i18n.json                translations
    bin/                     Python engine, Rust engine and scripts
    macish/                  installation and desktop integration
    tests/                   engine and UI tests

The palette in `Commons/Color.qml` is copied from the macish theme: if the theme
changes, update it too. QML files import `QtQuick 6.11` with an explicit version,
otherwise the `Color` singleton in Qt 6.12 shadows the one in `Commons`.

## License and credits

MIT, see [LICENSE](LICENSE). The original project is by
[Andrés Villagrán](https://github.com/avillagran/omarchy-task-manager); the Omi
mascot was an idea by [@tahayvr](https://github.com/tahayvr).
