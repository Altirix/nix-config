# klipper

Klipper, Moonraker, Mainsail and Planar on a printer SBC. Mainsail and Planar are web UIs. Moonraker is their API to
Klipper.

| Item | Value |
|---|---|
| Hosts | `silt` (Voron V0.2, `v0`), `loam` (Voron 2.4 with six tools, `v2-4`), `talus` (VIRTU E3, `virtu-e3`), all in [hosts/sbc](../../../hosts/sbc/README.md) |
| Enabled by | `modules/printer.nix`. Each host imports it and sets `printer` or `printerConfig`. |
| Address | `http://<host>.local`, port 80 |
| Planar | `http://<host>.local:4410`. See [Planar](#planar). |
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
| `homelab.klipper.calibrationRepo` | `null` | Where each saved calibration goes. `printer.nix` sets klipper-config. See [Calibration](#calibration). |
| `homelab.klipper.trustedClients` | `[ ]` | Networks that Moonraker lets in without an API key. `printer.nix` sets the private IPv4 ranges and `fe80::/10`, so a browser on a public or ULA IPv6 address is refused. The board itself is always let in. |
| `homelab.klipper.planar.enable` | `false` | Planar, next to Mainsail. `printer.nix` sets `true`. |
| `homelab.klipper.planar.printers` | `[ ]` | The printers on its page, each a `host` and a `name`. `printer.nix` lists all of them. |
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
| `printer.cfg` | Written once. Then the printer keeps its calibration in it. |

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

## Calibration

`SAVE_CALIBRATION` and `SAVE_CONFIG` save without a restart of Klipper. The host then commits the values to
`printers/<printer>/calibration.cfg` in klipper-config, and changes nothing else there. The printer's own values win, and a
deploy never changes them. klipper-config's README, Calibration, has the details.

A deploy that only brings new `calibration.cfg` files does not restart Klipper.

The host makes its own key on the first start, and the private half never leaves it. Until its public half is a deploy key
of klipper-config, the saves wait on the board. A host with a new disk has a new key.

Planar shows the key and the steps, and tests the connection. By hand, for each printer:

```sh
curl http://silt.local/calibration/connection.json    # key.public, and the state
gh api -X POST repos/Altirix/klipper-config/keys -f title="silt calibration" -f key="<key.public>" -F read_only=false
```

Take the key only from this address. nginx serves it from the service's own directory, to `trustedClients`. Who can
upload to Moonraker's config directory can't change it. Pages on Moonraker's `cors_domains` can read it too.

GitHub can't limit a deploy key to one file: who takes it from a board can write to all of klipper-config, which the next
update and deploy runs on every printer host. So look at klipper-config's changes before you deploy an update of it.

To test now, on the host:

```sh
sudo systemctl start klipper-calibration-sync
cat /run/klipper-calibration/connection.json    # "state": "connected"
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

## Planar

[Altirix/planar](https://github.com/Altirix/planar) is our own web UI, a flake input with its own NixOS module. It opens
faster than Mainsail and has no config editor and no updates: both are in git. Every host serves it with all printers on
it, and the page asks each printer's own Moonraker. A printer that is off does not hold up the others.

To add a printer, add it to `planar.printers` in `modules/printer.nix` and deploy every printer host: Moonraker refuses
the page of a host that is not on its list. The panels and their places are Planar's own `planar.json`.

To deploy a change of Planar, push it to `main` of its repo, run `nix flake update planar` here, and switch.

`/webcam/` and `/calibration/` are on this port too, with the same rules.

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
| Moonraker CORS | `<host>` and `<host>.local`, and port 4410 of each printer in `planar.printers` |
| Moonraker extras | Print history and the OctoPrint API (for slicers that upload to OctoPrint) |
