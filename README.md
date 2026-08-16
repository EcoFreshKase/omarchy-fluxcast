# FluxCast

Cast your Linux desktop to a Miracast smart TV from the Omarchy bar. One icon,
one popup — scan for your TV, click to start casting, click to stop.

## Screenshot

![FluxCast panel](screenshot.png)

## Requirements

- [FluxCast](https://github.com/IlyaP358/fluxcast) — the Miracast/DLNA/Cast
  streaming tool (`fluxcast` must be on `PATH`). Install it with
  `yay -S fluxcast-git` (Arch) or from the upstream repo.
- [`wf-recorder`](https://github.com/ammen99/wf-recorder) — Wayland screen
  capture. Required on Hyprland/wlroots, otherwise the cast shows a black
  screen with only the cursor. Install with `sudo pacman -S wf-recorder`.
- A Miracast-capable TV. Put the TV into **Screen Share / Wireless Display**
  mode before scanning.

## Install

```sh
omarchy plugin add https://github.com/syntaxboybe/omarchy-fluxcast.git --enable
```

## Usage

- **Left click** the TV icon to open the panel.
- **Scan for TVs**, then click your TV to start casting.
- **Stop casting** from the panel, or **right-click** the icon to stop.
- **Right click** re-casts to your last TV; **middle click** rescans.

The icon turns active (accent colored) while casting.

## Configure

The monitor to cast defaults to `eDP-1`. Change it per monitor name:

```sh
omarchy bar set syntaxboybe.fluxcast monitor DP-1
```

## Remove

```sh
omarchy plugin remove syntaxboybe.fluxcast
```

## Notes

- The remembered TV (`peer` / `peerName`) is stored inline in the widget's
  `shell.json` entry, not in a separate config file.
- Casting starts `fluxcast --protocol wfd --wfd-peer <peer> --wfd-monitor <monitor>`
  as a child process and stops it with SIGTERM.

## License

[MIT](LICENSE)
