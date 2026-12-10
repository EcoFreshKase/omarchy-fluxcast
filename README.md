# FluxCast

> Fork of [syntaxboybe/omarchy-fluxcast](https://github.com/syntaxboybe/omarchy-fluxcast) with a settings page (capture method, resolution) and an error indicator.

Cast your Linux desktop to a Miracast smart TV from the Omarchy bar. One icon, one popup — scan for your TV, click to start casting, click to stop. Includes live screencast duration timer.

## Screenshot

![FluxCast panel](preview.png)

## Requirements

- [`fluxcast`](https://github.com/IlyaP358/fluxcast) — Miracast/DLNA streaming tool (`fluxcast` must be on `PATH`). Install via AUR: `yay -S fluxcast-git`.
- [`wf-recorder`](https://github.com/ammen99/wf-recorder) — Wayland screen capture (`sudo pacman -S wf-recorder`).
- A Miracast-capable TV. Put the TV into **Screen Share / Wireless Display** mode before scanning.

## Install

```sh
omarchy plugin add https://github.com/EcoFreshKase/omarchy-fluxcast --enable
```

## Usage

- **Left click** the TV icon to open the panel.
- **Scan for TVs**, then click your TV to start casting.
- **Stop casting** from the panel, or **right-click** the icon to stop.
- **Right click** re-casts to your last TV; **middle click** rescans.

The bar icon displays live casting duration (`📺 04:12`) while streaming.

## Configure

The monitor to cast defaults to `eDP-1`. Change it per monitor name:

```sh
omarchy bar set alex.fluxcast monitor DP-1
```

## Remove

```sh
omarchy plugin remove alex.fluxcast
```

## License

[MIT](LICENSE)
