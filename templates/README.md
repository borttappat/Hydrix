# Hydrix Templates

`templates/user-config/` is the skeleton the installer (`hydrix-install`, run with
`nix run github:borttappat/Hydrix#install`) writes into a new `~/hydrix-config/`: a flake, four
layer files with commented examples, the machine files and the profile VMs picked during
install. Everything else is Hydrix's default and arrives with `nix flake update hydrix`; a
copied file would freeze those defaults at install time. After the install the repo is the
user's own and Hydrix never updates it. `hydrix diff` shows what it changes. See
DOCUMENTATION.md, "Hydrix and Your Config".

What follows is for working on the template in Hydrix.

## Rules

- **Values and public options only.** No logic a user would have to maintain, no imports of
  Hydrix file paths (`${hydrix}/...`). Anything a template needs from Hydrix gets a
  `hydrix.*` option or a `hydrix.lib` entry.
- **Defaults belong in Hydrix.** A value every fresh install should get is a Hydrix default
  (an option's `default`, or `lib.mkDefault` one step lower); the layers only show, commented,
  how to change one.
- **Shared values use `lib.mkDefault`**, so a machine file overrides them with a plain
  assignment.
- **Profiles are suggestions.** Each one picked is copied whole and is the user's from then on.
- **`nix flake check` must pass.** Its `template` check evaluates this template as the
  installer fills it in and fails on a layer placeholder the installer does not fill;
  `binds` checks no two default binds share keys (Hydrix `checks/`).
- **A new placeholder** needs four places: the installer's substitution (`repo.py` or
  `hw_merge.py`), `installerPlaceholders` and the sample value in `checks/default.nix`, and
  the table below.

## How the installer uses it

| Mode | When | Template use |
|---|---|---|
| fresh | no existing hydrix-config | writes the skeleton below, fills in the placeholders, generates `machines/<serial>.nix` and `<serial>-hardware.nix`, asks which optional infra VMs and which profile VMs to have |
| add | existing hydrix-config, new machine | the repo is cloned as is; only the machine files are generated from `machines/` |
| use-existing | the machine is already in the repo | the repo is used as is; `<serial>-hardware.nix` is regenerated, keeping hand edits |

On a fresh install it also creates empty `custom/` and `secrets/`, copies Hydrix's wallpapers
into `wallpapers/`, and writes `secrets/` itself (sops master key, `.sops.yaml`, WiFi and
password hash, an optional gitsync deploy key); nothing in `secrets/` comes from here.
`machines/installer*.nix` are generators, never copied as they are.

## Placeholders

| File | Placeholders | Filled with |
|---|---|---|
| `flake.nix` | `@HYDRIX_URL@`, `@USERNAME@` | the chosen Hydrix source, the username |
| `layers/base.nix` | `@TIMEZONE@`, `@LOCALE@`, `@CONSOLE_KEYMAP@`, `@XKB_LAYOUT@`, `@XKB_VARIANT@` | read from the running system |
| `layers/common.nix` | `@COLORSCHEME@` | prompt |
| `layers/hosts.nix` | commented `hydrix.infra.<name>.enable` lines, `hydrix.passwords.backend`, `dev.repos` | uncommented for each optional infra VM chosen; vault also uncomments the password backend, the dev profile its view of the config |
| `machines/installer.nix` → `machines/<serial>.nix` | `@SERIAL@`, `@DATE@`, `@STATE_VERSION@`, `@VM_SUDO_HASH@`, `@ROUTER_TYPE@`, `@WAN_MODE@`, `@WAN_DEVICE@` | probe and prompts; full-disk layouts drop the `grub-entries.nix` import |
| `machines/installer-hardware.nix` → appended to `<serial>-hardware.nix` | `@PLATFORM@`, `@IS_ASUS@`, `@VFIO_ENABLE@`, `@WIFI_PCI_ID@`, `@WIFI_PCI_ADDRESS@`, `@GRUB_GFXMODE@`, `@DISKO_ENABLE@`, `@DEVICE@`, `@SWAP_SIZE@`, `@LAYOUT@`, `@EFI_PARTITION@`, `@NIXOS_PARTITION@`, `@EFI_BOOTLOADER_ID@` | the hardware probe and disk choices, appended to the `nixos-generate-config` scan |
| `templates/profiles/_template/` | `__NAME__`, `__CID__`, `__BRIDGE__`, `__SUBNET__`, `__WORKSPACE__`, ... | filled later by `new-profile <name>`, not by the installer |

## Layout

```
templates/user-config/              -> ~/hydrix-config/
├── flake.nix                       one hydrix.lib.mkFlake call
├── .gitignore
├── layers/                         found by mkFlake (DOCUMENTATION.md, "Layers")
│   ├── base.nix                    every system: time zone, locale, keymap
│   ├── common.nix                  host and profile/task VMs: colorscheme, examples
│   ├── hosts.nix                   every machine: optional infra VMs, per-VM settings
│   └── guests.nix                  every profile/task VM: examples
├── machines/
│   ├── installer.nix               generator for machines/<serial>.nix
│   └── installer-hardware.nix      generator for the hydrix.hardware/disko block
├── profiles/                       suggested profile VMs, only the picked ones copied:
│   └── <name>/                     browsing, comms, dev, lurking, pentest; meta.nix (identity,
│                                   read by mkFlake), default.nix, packages.nix
├── tasks/default.nix               task slots on the pentest profile (copied with pentest)
├── vpn/mullvad.nix                 Mullvad networks (confs live in secrets/mullvad.yaml)
└── templates/profiles/_template/   what new-profile copies
```

Hydrix builds the infra VMs itself (`vm/microvm/infra/builtin.nix`): core ones always,
optional ones (files, gitsync, hostsync, usb-sandbox, vault) when `layers/hosts.nix` turns
them on. An `infra/<name>/` directory only adds settings; one with its own `meta.nix` under a
new name is a custom infra VM. Every directory is optional to `mkFlake`
(DOCUMENTATION.md, "`hydrix.lib.mkFlake`").
