# Enable Wireless Features

Enables built-in WiFi and OEM wireless Android Auto.

A [NEMESIS](https://github.com/xwtk/hmg_nemesis) package (`id=wireless.projection`) for the Gen5W head unit. Install it from the NEMESIS Package Store.

## Building

- Package zip: `python3 tools/make_nemesis_package.py <this folder> -o wireless.projection.zip` from the NEMESIS repository.
- LivePatch packs (`files/porter/`) are made with the NEMESIS porter (`porter/`, `tools/porter.sh`). The stock head-unit
  apps they are made from belong to the manufacturer and are not published (`native/porter/` stays out of git).
## Tests

`bash native/tests/ewf_fw_test.sh` (host only: `svc/fw.sh` against a fake iptables, and `bin/lp-edit`; `EWF_SH=mksh` runs it in the unit's shell).
`bash native/tests/softap_test.sh` (host only: the two-entry `softap.conf` writer, and `NemAp`'s Wi-Fi to hotspot step; needs a JDK).

## USB stick

A stick with the zip in `packages/wireless.projection.zip` and this `NEMESIS.data` at its root installs it:

```ini
[nemesis]
version=1.0
type=install
path=packages/wireless.projection.zip
```

## History

Moved out of [hmg_nemesis](https://github.com/xwtk/hmg_nemesis) (`NEMESIS Source/packages/wireless-projection`) at commit `41ae0bc`, with its history. Older history
(before the `Sources/` to `NEMESIS Source/` move on 2026-11-15) is in that repository.

## License

AGPL-3.0: see `LICENSE`.
