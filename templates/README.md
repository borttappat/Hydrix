# Hydrix Templates

`templates/user-config/` is the starter kit the installer (`hydrix-install`, run with
`nix run github:borttappat/Hydrix#install`) copies into a new `~/hydrix-config/`. After that
copy the repo is the user's own: Hydrix never updates it, and upstream changes arrive through
Hydrix itself (`nix flake update hydrix`). See DOCUMENTATION.md, "Hydrix and Your Config".

What follows is for working on the template in Hydrix.

## Rules

- **Values and public options only.** No logic a user would have to maintain, no imports of
  Hydrix file paths (`${hydrix}/...`). Anything a template needs from Hydrix gets a
  `hydrix.*` option or a `hydrix.lib` entry.
- **Shared values use `lib.mkDefault`**, so a machine file overrides them with a plain
  assignment.
- **The template is a suggestion.** Keybinds, colours, profile VMs and aliases are the user's
  to change; Hydrix's own defaults live in Hydrix, not here.
- **Binds live in Hydrix** (component `hyprland-binds`, `theming/wm/hyprland/components/`; `hydrix.hyprland.binds`);
  `modules/hyprland.nix` only shows how to change, drop or add one by name.
- **`nix flake check` must pass.** Its `template` check evaluates this template as the
  installer fills it in, and `binds` checks the template sets no old-style bind list and no
  two default binds share keys (Hydrix `checks/`).
- **A new placeholder** needs three places: the installer's substitution (`repo.py` or
  `hw_merge.py`), the sample value in `checks/default.nix`, and the table below.

## How the installer uses it

| Mode | When | Template use |
|---|---|---|
| fresh | no existing hydrix-config | copies everything below, fills in the placeholders, generates `machines/<serial>.nix` and `<serial>-hardware.nix`, asks which optional infra VMs to turn on |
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
| `modules/user.nix` | `@USERNAME@`, `@COLORSCHEME@` | prompts |
| `modules/common.nix` | `@TIMEZONE@`, `@LOCALE@`, `@CONSOLE_KEYMAP@`, `@XKB_LAYOUT@`, `@XKB_VARIANT@` | read from the running system |
| `modules/vms.nix` | commented `hydrix.infra.<name>.enable` lines | uncommented for each optional infra VM chosen; vault also uncomments `hydrix.passwords.backend = "vm"` |
| `machines/installer.nix` → `machines/<serial>.nix` | `@SERIAL@`, `@DATE@`, `@STATE_VERSION@`, `@VM_SUDO_HASH@`, `@ROUTER_TYPE@`, `@WAN_MODE@`, `@WAN_DEVICE@` | probe and prompts; full-disk layouts drop the `grub-entries.nix` import |
| `machines/installer-hardware.nix` → appended to `<serial>-hardware.nix` | `@PLATFORM@`, `@IS_ASUS@`, `@VFIO_ENABLE@`, `@WIFI_PCI_ID@`, `@WIFI_PCI_ADDRESS@`, `@GRUB_GFXMODE@`, `@DISKO_ENABLE@`, `@DEVICE@`, `@SWAP_SIZE@`, `@LAYOUT@`, `@EFI_PARTITION@`, `@NIXOS_PARTITION@`, `@EFI_BOOTLOADER_ID@` | the hardware probe and disk choices, appended to the `nixos-generate-config` scan |
| `templates/profiles/_template/` | `__NAME__`, `__CID__`, `__BRIDGE__`, `__SUBNET__`, `__WORKSPACE__`, ... | filled later by `new-profile <name>`, not by the installer |

## Layout

```
templates/user-config/              -> ~/hydrix-config/
├── flake.nix                       one hydrix.lib.mkFlake call: inputs and module lists
├── .gitignore
├── machines/
│   ├── installer.nix               generator for machines/<serial>.nix
│   └── installer-hardware.nix      generator for the hydrix.hardware/disko block
├── modules/                        shared settings, listed in flake.nix
│   ├── user.nix, common.nix        identity; locale and keyboard (host and VMs)
│   ├── vms.nix                     optional infra VMs, per-VM settings by name
│   ├── repos.nix                   git repos: host clones, the git VM, VM views
│   ├── host.nix, host-packages.nix host-only services and packages
│   ├── shell-packages.nix, vm-packages.nix
│   ├── graphical.nix, hyprland.nix UI preferences; examples for binds and settings
│   ├── quickshell.nix, glitch.nix  bar, launcher, dashboard; the glitch look
│   ├── fonts.nix                   font packages and profiles
│   ├── sddm.nix, grub-theme.nix, plymouth.nix
│   ├── fish.nix, starship.nix, alacritty.nix, vim.nix, helix.nix
│   ├── zathura.nix, firefox.nix, notifications.nix
│   └── tier-kernels.nix            optional per-tier guest kernels (off)
├── profiles/                       suggested profile VMs: browsing, comms, dev, lurking, pentest
│   └── <name>/                     meta.nix (identity, read by mkFlake), default.nix,
│                                   packages.nix, packages/ (vm-sync pulls)
├── infra/                          settings on top of Hydrix's infra VMs (all optional)
│   ├── router/default.nix          DNS, firewall, packages
│   ├── builder/default.nix         localInputs for a path: Hydrix
│   └── vault/default.nix           the vault key file
├── tasks/default.nix               task slots: count, baseCid, base profile, module
├── vpn/mullvad.nix                 Mullvad networks (confs live in secrets/mullvad.yaml)
├── fonts/                          per-font size profiles
├── colorschemes/                   hydrix.json, an example custom scheme
├── quickshell/                     editable QML for the bar, dashboard and popups
└── templates/profiles/_template/   what new-profile copies
```

Hydrix builds the infra VMs itself (`vm/microvm/infra/builtin.nix`): core ones always,
optional ones (files, gitsync, hostsync, usb-sandbox, vault) when `modules/vms.nix` turns
them on. An `infra/<name>/` directory only adds settings; one with its own `meta.nix` under a
new name is a custom infra VM. Every directory is optional to `mkFlake`
(DOCUMENTATION.md, "`hydrix.lib.mkFlake`").
