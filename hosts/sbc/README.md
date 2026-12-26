# SBC hosts

- [ROCK 5C / 5C Lite](rock5c.md): `silt` runs Klipper for the Voron V0.2, `loam` for the Voron 2.4.
- [Google Tomato](tomato.md): `talus` runs Klipper for the VIRTU E3 on a headless MT8195 Chromebook board on stock firmware; installing, A/B updates and recovery are in [modules/hardware/chromebook](../../modules/hardware/chromebook/README.md).

The host group describes the board form factor. Common defaults and shared Wi-Fi
secrets live in `modules/sbc.nix` and `secrets/sbc.yaml`. A host's own `secrets.yaml` has the key that pushes its
printer's calibration ([klipper README](../../modules/services/klipper/README.md#calibration)).
`modules/printer.nix` imports the SBC defaults and enables Klipper, Moonraker
and Mainsail. All three hosts import this role and pick their printer with
`homelab.klipper.printer`.
Wi-Fi is enabled by default for SBCs and can be disabled per host. Firmware
is selected by each hardware module (Tomato AX200, ROCK 5C AIC8800).
