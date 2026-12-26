# klipper

Klipper, Moonraker and Mainsail on a printer SBC. Mainsail is the web UI. Moonraker is its API to Klipper.

| Item | Value |
|---|---|
| Hosts | `silt` (Voron V0.2, `v0`), `loam` (Voron 2.4 with six tools, `v2-4`), `talus` (VIRTU E3, `virtu-e3`), all in [hosts/sbc](../../../hosts/sbc/README.md) |
| Enabled by | `modules/printer.nix`. Each host imports it and sets `printer` or `printerConfig`. |
| Address | `http://<host>.local`, port 80 |
| Small page | `http://<host>.local/lite/`. See [Small page](#small-page). |
| Live config | `/var/lib/moonraker/config/printer.cfg` |
| G-code files | `/var/lib/moonraker/gcodes` |
| Klipper log | `/var/lib/moonraker/logs/klippy.log` |

Klipper runs as the `moonraker` user from the Moonraker config directory. Thus Mainsail can edit `printer.cfg`, and
`SAVE_CONFIG` works.

## Options

| Option | Default | Meaning |
|---|---|---|
| `homelab.klipper.enable` | `false` | Run Klipper, Moonraker and Mainsail. `printer.nix` sets `true`. |
| `homelab.klipper.printer` | `null` | A printer of klipper-config. See [klipper-config](#klipper-config). |
| `homelab.klipper.printerConfig` | `null` | The first `printer.cfg`, for a host without `printer` |
| `homelab.klipper.trustedClients` | `[ ]` | Networks that Moonraker lets in without an API key. `printer.nix` sets the private IPv4 ranges and `fe80::/10`, so a browser on a public or ULA IPv6 address is refused. The board itself is always let in. |
| `homelab.klipper.webcam.enable` | `false` | A USB webcam in Mainsail. See [Webcam](#webcam). |
| `homelab.klipper.webcam.device` | none | The camera, `/dev/v4l/by-id/...` |
| `homelab.klipper.webcam.resolution` | `1280x720` | Size of the picture |
| `homelab.klipper.webcam.fps` | `15` | Frames each second |

## klipper-config

[Altirix/klipper-config](https://github.com/Altirix/klipper-config) is a flake input with the printers' configs, the
macros they share, and Klipper with TMC Autotune, Shake&Tune and the toolchanger. Its README has how to change them.

```nix
homelab.klipper.printer = "v0";
```

| File in the config directory | Owner |
|---|---|
| `managed/` | The repo's files, read only. A deploy replaces them. |
| `printer.cfg` | Written once. Then `SAVE_CONFIG` keeps the calibration in it. |

To move a printer to another host, swap the `printer` lines in `hosts/sbc/<host>/default.nix`. The calibration is in
the `printer.cfg` on the board, so copy that too.

To deploy a change, push it to `main` of klipper-config, run `nix flake update klipper-config` here, and switch.

A host that already has a `printer.cfg` keeps using it. Copy what you need from it to klipper-config. Then, after the
switch, on the printer:

```sh
cd /var/lib/moonraker/config
sudo mv printer.cfg printer-old.cfg
sudo systemctl restart klipper
```

## printer.cfg

This and the next section are for a host with `printerConfig`.

`printerConfig` only seeds `printer.cfg` on the first start. After that, the copy in the config directory is the
live one. A change to `hosts/sbc/<host>/printer.cfg` does not change a printer that has started before. Edit the
live copy from Mainsail.

`printer.cfg` must include the Mainsail file:

```
[include mainsail.cfg]
```

## mainsail.cfg

`config/mainsail.cfg` is linked into the config directory. It follows the module, so do not edit the linked copy.

| Section | Purpose |
|---|---|
| `[virtual_sdcard]` | G-code files in `/var/lib/moonraker/gcodes`. Runs `CANCEL_PRINT` on an error. |
| `[pause_resume]`, `[display_status]`, `[respond]`, `[exclude_object]` | What Mainsail expects from Klipper |
| `CANCEL_PRINT`, `PAUSE`, `RESUME` | Macros. To change one, define it again in `printer.cfg`. |

## Deploy

The printers have no name in `homelab-deploy`. Use `nixos-rebuild`:

```sh
nixos-rebuild switch --flake .#loam --target-host admin@loam.local --build-host admin@loam.local --sudo
```

A switch can restart Klipper, which ends a print. So `switch` and `test` are refused while a print runs or is paused
(`scripts/not-printing.sh`, which asks Klipper itself). `boot` is not refused: the new system starts at the next boot.
To switch anyway, put `NIXOS_NO_CHECK=1` before `nixos-rebuild`.

## Metrics and alerts

prometheus-klipper-exporter asks Moonraker on loopback, and vmagent sends the metrics to the collector each minute
([monitoring README](../monitoring/README.md)). In Grafana, the dashboard is Printers. The label `printer` is the
host's name.

| Alert | When |
|---|---|
| `PrintFailed` | Klipper stopped, or the print ended with an error, within 15 minutes of printing |
| `PrintPaused` | a print is paused for 5 minutes |

A printer that is switched off is no alert, also not right after a finished or cancelled print.

## Small page

`lite/` is a page of our own at `/lite/`, for a quick look from a phone. Mainsail builds its whole dashboard in the
browser on each visit, which takes a phone seconds. This page is two small files and talks to Moonraker itself, so a
Mainsail update does not touch it.

It shows the status, the macros with their parameters, the temperatures with a chart, and the first webcam. It can
pause, resume and cancel a print, set heater targets, and stop the printer. For all else, it links to Mainsail. Macros
whose name starts with `_` are left out, as in Mainsail. The webcam must be MJPEG, as ustreamer's is.

## Webcam

Find the camera and the sizes it offers as MJPEG:

```sh
ls /dev/v4l/by-id/
nix shell nixpkgs#v4l-utils -c v4l2-ctl -d /dev/v4l/by-id/<camera> --list-formats-ext
```

```nix
homelab.klipper.webcam = {
  enable = true;
  device = "/dev/v4l/by-id/<camera>";
};
```

Mainsail then shows it without more settings. ustreamer passes on the camera's own JPEGs, so the board does not encode.
It starts when someone looks and stops 5 minutes after the last one. nginx serves it at `/webcam/`, only to
`trustedClients`.

## Backups

The module lists the config directory and Moonraker's database for `homelab.backup`, which is off until the host has a
repository ([backup README](../backup/README.md#turning-it-on)). Until then the only copy of the live `printer.cfg` is
on the board. The G-code files are not in it.

## Other settings

| Setting | Value |
|---|---|
| Upload limit | 1 GB (nginx), for G-code files |
| Reboot and restart buttons | On (`allowSystemControl`) |
| Mainsail's files | Compressed in the build (`gzip_static`). A browser keeps `/assets/` for a year, their names change with their content. |
| nginx | Passes on the browser's address, which Moonraker checks against `trustedClients` |
| Moonraker CORS | `<host>` and `<host>.local` |
| Moonraker extras | Print history and the OctoPrint API (for slicers that upload to OctoPrint) |
