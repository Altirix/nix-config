# klipper

Klipper, Moonraker and Mainsail on a printer SBC. Mainsail is the web UI. Moonraker is its API to Klipper.

| Item | Value |
|---|---|
| Hosts | `alluvium`, `basidium` (`hosts/sbc`, [hosts/sbc/rock5c.md](../../../hosts/sbc/rock5c.md)) |
| Enabled by | `modules/printer.nix`. Each host imports it and sets `printerConfig`. |
| Address | `http://<host>.local`, port 80 |
| Live config | `/var/lib/moonraker/config/printer.cfg` |
| G-code files | `/var/lib/moonraker/gcodes` |
| Klipper log | `/var/lib/moonraker/logs/klippy.log` |

Klipper runs as the `moonraker` user from the Moonraker config directory. Thus Mainsail can edit `printer.cfg`, and
`SAVE_CONFIG` works.

## Options

| Option | Default | Meaning |
|---|---|---|
| `homelab.klipper.enable` | `false` | Run Klipper, Moonraker and Mainsail. `printer.nix` sets `true`. |
| `homelab.klipper.printerConfig` | none | The first `printer.cfg`. Each host sets `./printer.cfg`. |
| `homelab.klipper.trustedClients` | `[ ]` | Networks that Moonraker lets in without an API key. `printer.nix` sets the private IPv4 ranges and `fe80::/10`. |

## printer.cfg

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

## Other settings

| Setting | Value |
|---|---|
| Upload limit | 1 GB (nginx), for G-code files |
| Reboot and restart buttons | On (`allowSystemControl`) |
| Moonraker CORS | `<host>` and `<host>.local` |
| Moonraker extras | Print history and the OctoPrint API (for slicers that upload to OctoPrint) |
