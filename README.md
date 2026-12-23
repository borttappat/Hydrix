  <pre>
    __  __          __     _
   / / / /_  ______/ /____(_)  __
  / /_/ / / / / __  / ___/ / |/_/
 / __  / /_/ / /_/ / /  / />  <
/_/ /_/\__, /\__,_/_/  /_/_/|_|
      /____/  
                An attempt at a somewhat secure workstation framework
                Based on NixOS and MicroVMs 
                Heavily inspired by Qubes OS
  </pre>

Discl **AI** mer - **AI** was used in setting this project up, do not use unless you feel comfortable with that piece of information

**Everything** seen here is still under development. Once I end up with a solid prototype that has been more battle-tested and ran on different hardware, I will try to make some sort of numbered release.

The installer produces a working system on the Intel laptops it has been tested on; AMD hardware is still untested (testers needed).

Hydrix is an options-driven NixOS framework that splits a laptop into MicroVMs, Qubes-style. The WiFi card is passed to a router VM over VFIO, and the host builds a **single NixOS boot entry per generation** that boots isolated by default (no L2/L3 path to the router). When temporary host internet is needed, `hostnet on` starts a rootless, ephemeral middle-layer firewall VM (`microvm-hostroute`) between a host-only bridge and the router's management bridge, and `hostnet off` tears it down in ~1 second without switching generations. Emergency recovery lives in a standalone, minimal TTY entry (`hydrix-breakglass`) built once and never rebuilt during normal `rebuild` runs. Meanwhile browsing, development, pentesting, nix builds and git pushes each run in their own VM: VM networks cannot reach each other, the host or the LAN, and each can leave through its own fail-closed Mullvad tunnel. VM apps appear as ordinary Hyprland windows through waypipe over vsock, labelled and confined by the host (per-VM clipboard groups, no screen capture, no input injection). Profile and infra VMs run from dedicated store tiers and see only their own closure.

Hydrix is not Qubes. There is no Xen: VMs run under KVM on a NixOS host that also runs the compositor, so the host stays the single point of trust. Expect to read through the code and tune it to your own threat model. The heavy lifting is done by [microvm.nix](https://github.com/microvm-nix/microvm.nix), huge shoutout to Astro.

For full documentation see [DOCUMENTATION.md](DOCUMENTATION.md).

---

## Status & Known Issues

Things being actively worked on or not yet verified. Checked off once resolved and tested.

**Blocking / in progress**

- [ ] **Dual-boot**: single-boot installs work; dual-boot broken
- [ ] **Router VM in VM installations**: works on real laptop hardware; breaks when Hydrix is running inside a VM (for testing purposes)
- [ ] **Desktop / USB WiFi**: designed for laptops with native WiFi cards; desktops without one are untested; USB WiFi card behaviour unknown
- [ ] **AMD hardware**: VFIO passthrough untested on AMD
- [x] **LUKS encryption for profile VMs**: verified working for pentest and comms; `hydrix.microvmHost.byName.<name>.encryption = true` works for any profile, task slots set `hydrix.microvm.encryption.enable` directly. The first `shard -b` creates the container at the VM's own `homeSize`. `shard -p` deletes it; `shard -s` then fails fast and points at `shard -b <name>` to provision a new one.
- [x] **Encrypted VM launch from the menu**: `mod+d` on a stopped encrypted VM detects the LUKS volume and asks for the passphrase through `hydrix-menu` (masked), unlocking before the VM starts. No terminal needed.
- [x] **Builder build progress**: builds in the builder and the tier builders stream Nix's own progress to the host, rendered by nom as on a local build (`shard -b X` while isolated, `shard builder build X`); errors show without attaching to the builder, and the last log replays with `nom --json < ~/.local/state/hydrix/last-build.log`.
- [x] **Legacy bash installers retired**: `install-hydrix.sh` and `setup-hydrix.sh` are replaced by the Nix-packaged `hydrix-install` CLI (`nix run github:borttappat/Hydrix#install`), supporting both remote `nixos-anywhere` deployments and local live-ISO installs on declarative BTRFS + disko.
- [ ] **Installer and the git VM**: the host needs no GitHub credential (the gitsync VM pushes and pulls, see Declarative Repositories below). The installer offers a dedicated deploy key for it in `secrets/github.yaml`, but still also offers `gh auth login` for the initial clone; the full path from a fresh install to `ensure-repos` is not tested end to end. Git identity is declarative: Hydrix (`hydrix.gitIdentity`) sets `~/hydrix-config`'s local `user.name`/`user.email` from the machine name on every home-manager activation.
- [x] **Infra VM ephemerality**: router/router-stable/files/gitsync/hostsync/usb-sandbox/vault now wipe state on every restart, matching the lurking-profile pattern; `shard purge` is no longer required after WiFi credential changes. See [DOCUMENTATION.md § Infra VM Persistence Model](DOCUMENTATION.md#infra-vm-persistence-model).
- [x] **Clipboard isolation**: handled by the `hypr-clip-guard` Hyprland plugin - hooks all Wayland clipboard protocols to enforce per-VM isolation, grouping VM clients by their host-side waypipe process. VM windows also cannot fullscreen, maximize, focus themselves or grab host keybinds.

**Polish / lower priority**

- [x] **Socat terminal output**: raw-mode attach/detach (`shard console <name>`) verified working. Removed the `screen` fallback: it was broken since `console.sock` is a UNIX socket rather than a character device, so screen tried to exec the socket path as a command instead of connecting to it. Console geometry: the serial line carries no window size, so the guest (`vm/common/serial-console.nix`, imported by all infra VMs) queries the attached terminal's size before each prompt and applies it with `stty`, so output follows the host window as it is resized.
- [x] **Phase out xpra**: xpra, i3, and sway have been fully removed from the framework. Hyprland + waypipe is the only supported desktop stack.
- [x] **Live-switch edge cases** (`shard switch`): fixed two silent-failure paths: the host-side nix-store DB registration step now surfaces errors instead of swallowing them, and `vm-switch` no longer mislabels hard failures (e.g. exit 100, incompatible init requiring reboot) as "OK, some units failed". Other edge cases may still surface; report if found.
- [x] **Libvirt images removed**: the predefined `base-*`/`vm-*` libvirt images, `build-base` and `deploy-vm` are gone; profile and task microVMs cover those roles. libvirt itself stays (`hydrix.libvirt.enable`: virt-manager, `deploy-windows`, `libvirt-tune`).
- [x] **Host clock after an RTC reset**: the host never lets the clock go back past the last known good time (`host/clock.nix`), so a dead CMOS battery no longer sends an isolated host years into the past, and sets it from the router's NTP-synchronized time every few minutes.

---

## Features


- **MicroVM compartmentalization** - profile VMs (browsing, pentest, dev, comms, lurking) and infrastructure VMs (router, hostroute, builder, gitsync, files, vault, usb-sandbox, hostsync)
- **WiFi VFIO passthrough & rootless host network gate (`hostroute`)** - host boots isolated with a single NixOS boot entry per generation and zero L3 presence on `br-mgmt` or any VM bridge; `hostnet on|off` starts/stops a rootless, zero-`virtiofsd`, kernel-`nftables`-only middle-layer VM (`microvm-hostroute`, CID 218) between `br-host` and `br-mgmt`
- **Standalone break-glass recovery (`hydrix-breakglass`)** - minimal TTY-only recovery system (`git`, `vim`, `helix`, `tmux`, `zellij`, `NetworkManager`, `sops`, disk/LUKS tools, direct WiFi, unblocked USB) built once and pinned in `current`/`prev` boot slots, never rebuilt by regular `rebuild`, with `nixpkgs` drift detection
- **wifi-sync** - manage WiFi networks encrypted in `secrets/wifi.yaml` via the router VM over vsock; supports normal mode (add/pull/list/remove via router NM) and break-glass mode (capture current host connection)

- **Task pentest slots** - pre-declared isolated VM slots (task1-3) assignable to named engagements without a host rebuild; a bound slot's windows, clipboard group and notifications show the engagement (`[pentest-google]`)

- **Per-VM Mullvad VPN, fail-closed** - each VM network can exit through a different Mullvad server; a network whose tunnel is down, never connected, or explicitly blocked has no route out at all, and its DNS goes through the same tunnel (never the uplink)
- **Network isolation by default** - VM networks cannot reach each other, the host, or the physical LAN the router is connected to; source addresses are pinned per network (anti-spoofing) and the host never routes. `pentest-lan` grants a network LAN access or forwards an uplink port to a VM at runtime, scoped exceptions (`allowedAccessTo`, `lanControl.forwards`) are declared in config

- **Encrypted inter-VM file transfer** - files VM with per-bridge TAP access and vsock passphrase delivery; profiles opt out with `filesAccess = false`
- **Standalone libvirt VMs** (Windows etc.) - attached to router-served bridges (`hydrix.libvirt.defaultBridge`), so they get the same DHCP, isolation and VPN options as microVMs. `deploy-windows` creates a Windows 11 VM ready for the SPICE guest tools (virtio-win CD attached), `libvirt-tune <vm>` brings any VM to the same display and USB defaults, and `hydrix.libvirt.console.chromeless` gives their windows no menus or decoration

- **Builder VM & fast local rebuilds** - builds host and VM closures while the host stays isolated, fetching via the router VM and updating flake inputs (`shard builder update`, `rebuild -u`). `rebuild` evaluates purely (enabling Nix's flake eval cache) and skips booting the builder VM completely whenever all upstream packages are already cached in `/nix/store`
- **Store tiers** - profile VMs and task slots run from the profile store (built by `builder-profile`), the infra VMs (router, files, gitsync, hostsync, usb-sandbox, vault) from the infra store (built by `builder-infra`), never from the host's store; each VM sees only its own closure (a per-VM view), the tier builders only their own, and the host keeps only what it runs itself. The host builder, `router-stable`, and self-contained `hostroute` (`storeOnDisk = true` squashfs, zero `virtiofsd`) stay on the host store; the router falls back to `router-stable` at boot when it has no build or does not start. See [DOCUMENTATION.md § Store Tiers](DOCUMENTATION.md#store-tiers)
- **VM generations** - every build is a generation, printed nh-style with a package diff against the previous one; `shard -g` lists, switches (live when possible, otherwise booted once), purges and garbage-collects them across the host and tier stores, while every start boots the newest. Infra VM generations (including `router-stable` and `hostroute`) that boot and pass `vm-switch` are automatically protected (`chattr +i`)
- **Per-VM store cache** - what a persistent VM fetches with `nix shell`/`run`/`develop` stays cached until `shard -p`; ephemeral VMs start from an empty store layer; profile VMs reserve GC space and auto-free thresholds on their store overlay so `nix-store --gc` stays self-service inside the VM
- **Gitsync VM and declarative repos** - every repo is declared once (`hydrix.repos`); the host holds every clone and makes every commit with no GitHub credential, and the gitsync VM, the only holder of the GitHub key, clones, pushes and pulls them (`shard git push <repo>`) while the host stays isolated
- **Repo views for VMs** - `hydrix.microvmHost.byName.<vm>.repos = { <repo> = "rw" | "ro"; }` shares a host working tree into a VM, with `.git` and `secrets` (or the whole repo) read-only, enforced on the host side so nothing in the VM can commit, plant hooks or touch keys. This is how a dedicated VM can edit the config repos while the host reviews, builds and commits
- **Hostsync VM** - secure file inbox from VMs to host
- **Passwords** - KeePassXC in an offline vault VM (or on the host, or none: `hydrix.passwords.backend`), QuickShell vault popup (`hydrix-qs-vault`) or floating fzf TUI (`vault-pick`) on `Mod+P`, vsock-only access, optional sops-delivered key file on top of the master password
- **USB storage the host never parses** - `usb_storage`/`uas` are blocked on the host (initrd included); a stick only reaches a VM through an explicit `usb attach <busid> <vm>`, arrives read-only, and the USB sandbox VM handles untrusted ones: `usb` there opens every partition, BitLocker and LUKS included (password or recovery key), with no route to root beyond a checked mount helper. `usb host on` allows a trusted stick on the host until reboot
- **Backups** - `shard backup create|list|restore|delete <vm>` copies a stopped VM's persistent volumes (instant reflinks on btrfs)
- **sudo with a password in VMs** - profile and task VMs keep autologin but `sudo` asks for a password: per VM, the profile's own hash, or the host user's (`followHost`), delivered at start outside the Nix store

- **Guest kernel hardening** - every profile VM hardens the stock kernel without a recompile: modules locked after boot, restricted kernel pointers, BPF, ptrace and io_uring, hardened allocator settings (`vm/microvm/vm-hardening.nix`)
- **Trimmed guest kernel** (opt-in, one per tier) - drops hardware classes a microVM never sees, with signed modules and lockdown; compiled locally, so off by default (`modules/tier-kernels.nix`)

- **Stable fallback router** - immutable break-glass router VM for when the main router config breaks
- **On-demand ephemeral XWayland (`xrun`)** - run Hyprland pure Wayland (`hydrix.hyprland.xwayland.enable = false`) while launching occasional X11-only host apps (e.g. Steam, `hydrix-plymouth-preview`) on a private `xwayland-satellite` display torn down automatically on exit

Some more visual/graphical features:

- **Hyprland 0.57+ (Lua-only)** - the only supported compositor, configured via the structured `hydrix.hyprland.config` model rendered to Lua (`hydrix.hyprland.fromUnstable` defaults to `true` until stable nixpkgs ships 0.57+). VM apps are forwarded as native windows via waypipe over vsock, and `hyprland-launch` supervises restarts with a minimal fallback config after repeated crashes.
- **QuickShell UI suite** (`hydrix.quickshell.*`, on by default) - unified QML desktop shell for Hyprland: status bar (`monobar`/`dualbar`), launcher/dmenu (`hydrix-qs-launcher` behind `hydrix-menu`), floating notification center (`Mod+Shift+N`), floating popup suite (help, bluetooth, audio, wallpaper picker, vault, VM control deck, files, power), and optional desktop dashboard (`hydrix.quickshell.dashboard.enable`), all live-themed in wal colors and customizable by forking the QML (`hydrix fork quickshell`). See [DOCUMENTATION.md § QuickShell UI Suite](DOCUMENTATION.md#quickshell-ui-suite)
- **SDDM & hyprlock** - themed SDDM login manager and `hyprlock` lockscreen (with `hydrix.quickshell.dashboard.lockscreen` VMS/NETWORK blocks and glitch bursts).
- **Fast VM terminals** - shell integrations generated at build time, plus two opt-in VM settings, both off by default and listed commented in the template's `layers/guests.nix`: a resident alacritty per VM (`hydrix.microvm.terminalDaemon.enable`) and a cached store view (`hydrix.microvm.storeCache = "always"`). See [DOCUMENTATION.md § VM Terminal Speed](DOCUMENTATION.md#vm-terminal-speed-opt-in-settings)
- **VM metrics polling** - QuickShell status bar and dashboard pull live CPU, RAM, disk, uptime, and router/VPN status via vsock
- **Notification forwarding** - VM desktop notifications shown as tagged host popups over vsock, opt-in per VM via `hydrix.microvm.notifyForward.enable`; payloads are treated as untrusted (escaped, rate-limited, urgency capped)
- **Glitch look** (`hydrix.glitch`, on by default) - one look across Plymouth boot splash (rendered by Rust `hydrix-glitch frames`), SDDM, `hyprlock`, QuickShell bar/dashboard/launcher/popups, notifications, workspace/VM console indicator, and optional GPU window open/close animations via `hyprimate` (`hydrix.glitch.windows.hyprimate.enable`), all in wal colors. `hydrix.glitch.enable = false` disables glitching; `hydrix-glitch off` drops bursts at runtime. See [DOCUMENTATION.md § Glitch](DOCUMENTATION.md#glitch)
- **Pywal colorscheme system** - three independent color layers per VM: declarative base scheme, live host wal-cache sync via virtiofs, and per-VM focus border color on the host

---

## Host Network Gate & Break-Glass

Each NixOS generation produces **one host boot entry** (no `lockdown`/`administrative`/`fallback` specialisation multiplier).

| State | Host Internet | Network Path | Use Case |
|-------|---------------|--------------|----------|
| **Isolated** (default at boot) | None | `br-host` dead end (`hostroute` stopped); no IP on `br-mgmt` | Daily secure use; builds run offline locally or via `microvm-builder` |
| **Online** (`hostnet on`) | Via `hostroute -> router` | `br-host` → rootless `microvm-hostroute` (CID 218) → `br-mgmt` → router | Temporary host internet (Tailscale, gaming, host browser); `hostnet off` isolates again in ~1s |
| **Break-Glass** (standalone boot entry) | Direct WiFi, no VMs | Host `NetworkManager` (VFIO disabled, USB storage unblocked) | Minimal TTY recovery (`hydrix-breakglass`), built once and pinned in `current`/`prev` slots |

```bash
hostnet status             # Show ISOLATED vs ONLINE
hostnet on                 # Start rootless microvm-hostroute (prompts y/N)
hostnet off                # Stop microvm-hostroute (VMs unaffected; stops tailscaled)

hydrix-breakglass status   # Show installed break-glass slots
hydrix-breakglass update   # Build/update standalone break-glass recovery entry
```

Shared host-only config (packages, manual services like `tailscale` or `sshd`) goes in `hydrix-config/layers/hosts.nix`, and per-machine overrides go in `machines/<serial>.nix`. Optional break-glass overrides go in `modules/breakglass.nix`.

---

## Hydrix and Your Config

Hydrix is to your `hydrix-config` what nixpkgs is to `/etc/nixos`: you don't fork it. The
installer creates `hydrix-config` as your own repo, which pins Hydrix as a flake input;
`nix flake update hydrix` takes upstream changes and leaves your settings alone. Your config
relies on the `hydrix.*` options, `hydrix.lib` (`mkFlake` and friends) and the named Hyprland
actions, never on Hydrix file paths. A public name that changes keeps working for a release,
with a warning. Hydrix defaults are low priority, so a plain assignment in your config wins.
Keybinds, colours, profile VMs and the like are yours; Hydrix ships working defaults, and a
fresh config holds only the layer files, the machines and the profiles you picked. An existing NixOS system comes in as its own module list. Details:
[DOCUMENTATION.md, "Hydrix and Your Config"](DOCUMENTATION.md#hydrix-and-your-config).

---

## Getting Started

Every Hydrix installation uses the Nix-packaged `hydrix-install` CLI (`nixos-anywhere` + `disko`), producing a declarative BTRFS + LUKS (or plain BTRFS) system with prebuilt isolated-host VMs (`router-stable`, `builder`, `hostroute`), an installed standalone break-glass recovery entry (`hydrix-breakglass`), and seeded offline flake inputs.

### Remote install over SSH (recommended: works on any Linux or NixOS target)

Run from any machine that has Nix (another Hydrix machine, Linux, macOS, or a VM) targeting any machine reachable over SSH (Ubuntu/Debian/Arch/Fedora live USB, an existing Linux OS, or a NixOS ISO; no NixOS live media is required on the target):

```bash
nix --extra-experimental-features "nix-command flakes" run github:borttappat/Hydrix#install -- remote root@<target-ip>
```

The installer probes the target hardware over SSH (board serial, CPU, WiFi PCI, display, disks), generates or reconciles your `hydrix-config`, validates the flake before touching the disk, builds on your controller (avoiding live-ISO OOMs), runs `nixos-anywhere` (`kexec` + declarative `disko` BTRFS + `--extra-files`), sets `/etc/shadow`, and prebuilds + links `firstbootVms` and flake inputs so the target reboots straight into an isolated host with working VM networking and offline evaluation.

### Local install (Single machine booted from a stock NixOS live ISO)

```bash
sudo nix --extra-experimental-features "nix-command flakes" run github:borttappat/Hydrix#install -- local
```

Runs the exact same probe, validation, declarative BTRFS `disko` setup, on-disk swap + `TMPDIR` hardening, phased resumable `nixos-install`, and offline first-boot prebuild locally.

### Read-only target probe

```bash
nix --extra-experimental-features "nix-command flakes" run github:borttappat/Hydrix#install -- probe [root@<target-ip>]
```

**Multi-machine & zero-config reinstalls:** Provide your existing `hydrix-config` URL or local path (`--config <path-or-url>`). If the hardware board ID (`mb-*`) is new, the installer enters **add** mode; if it already exists (including machines previously enrolled without disko), it enters **use-existing** mode, migrating cleanly to declarative BTRFS while preserving custom hardware tweaks in `machines/<serial>-hardware.nix` and automatically restoring your sops-encrypted password hash from `secrets/passwords.yaml`.

After first boot, start profile VMs on demand (the display tunnel starts automatically):

```bash
shard -s browsing
shard -bs browsing pentest dev comms lurking
```

Clone your declared repos through the git VM (needs `secrets/github.yaml`
and `shard -b gitsync`; works while the host is isolated):

```bash
ensure-repos
```

### Router-only (no desktop, hand-written flake)

Hydrix doesn't require the full Hyprland desktop stack. An existing NixOS machine can
import it for just the isolated-host network gate (`hostroute`) and a VFIO-isolated router VM, calling
`hydrix.lib.mkHost`/`hydrix.lib.mkMicrovmRouter`/`hydrix.lib.mkMicrovmHostroute` directly instead of going through
`hydrix-install`:

```nix
hydrix.hardware.vfio.enable = true;
hydrix.hardware.vfio.pciIds = [ "8086:a840" ];   # from: lspci -nn | grep -i network
hydrix.hardware.vfio.wifiPciAddress = "00:14.3"; # from: lspci -D | grep -i wireless
hydrix.router.type = "microvm";                   # default, shown for clarity
hydrix.router.persistence.enable = true;           # keep nmcli-added WiFi across restarts
hydrix.graphical.enable = false;                   # no Hyprland/QuickShell/SDDM/Alacritty
```

Bridges (`br-mgmt` and friends) and the router's management-LAN IP both have real
built-in defaults now, so no `infra/router/meta.nix`-style convention has to be
replicated by hand for the router to be reachable from the host. The router VM itself is
still declared separately in your flake via `hydrix.lib.mkMicrovmRouter { ... }` (see
`lib/default.nix`); `pciIds` and `wifiPciAddress` both need to be set (one binds the
device to `vfio-pci`, the other tells the router VM which PCI slot to take); they're not
derived from each other.

With no profile VMs declared and `hydrix.graphical.enable = false`, the host builds with
zero graphical packages. Three profile VMs (`browsing`, `comms`, `lurking`) ship with
real default CID/bridge/subnet/workspace metadata baked into the framework
(`hydrix.microvm.defaultProfiles`): declare one with nothing but a profile name and
hostname and it's buildable and reachable through the router with no
`profiles/<name>/meta.nix`-equivalent required:

```nix
"microvm-browsing" = hydrix.lib.mkMicroVM {
  profile = "browsing";
  hostname = "microvm-browsing";
};
```

(`dev` and `pentest` are not zero-config defaults; `pentest` especially is meant to be
individually tweaked per engagement; write your own profile for either.) Each is usable from a plain terminal with no window manager at all:
`shard app <name> <cmd>` (e.g. `shard app microvm-browsing firefox`) launches an app
inside it and forwards its window via waypipe to *any* running Wayland compositor; it
has no Hyprland dependency. `shard console router` (and the other infra VMs) gives a
serial-console login with no compositor; a profile VM's console is output only.

The router's console (`shard console router`) logs in automatically as your user with
passwordless `sudo`; use `sudo` for privileged commands. The account password, only asked
by polkit for a plain `systemctl`, is `router` unless you set `hydrix.router.hashedPassword`.
See [DOCUMENTATION.md § Router Console](DOCUMENTATION.md#router-console).

---

## Secrets Management

WiFi credentials and SSH keys are encrypted with [sops](https://github.com/getsops/sops) to one key: the repo's master age key, committed passphrase-encrypted as `secrets/master-age-key.age` and unlocked onto each host. Encrypted files are safe to commit; the key never leaves the host, and VMs only receive decrypted files.

```bash
# machines/<serial>.nix: hydrix.secrets.enable = true;
hydrix-sops-setup                  # generates the master key + secrets/.sops.yaml
sops secrets/wifi.yaml             # create/edit an encrypted secret
hydrix-sops-setup --unlock         # on any other machine or reinstall
```

`hydrix-install` drives this automatically: a fresh install generates and activates the master key (plus encrypted `secrets/passwords.yaml` for zero-prompt future reinstalls), and an add-mode install or reinstall offers to unlock it. Run `hydrix-sops-setup --sync-password` on an existing machine to save its current `/etc/shadow` hash into `secrets/passwords.yaml` before reinstalling.

See [DOCUMENTATION.md § Secrets Management](DOCUMENTATION.md#secrets-management) for declaring secret files, per-VM delivery, and the full `hydrix-sops-setup` reference.

---

## VM Profiles

Profile VMs each have a directory in `hydrix-config/profiles/` with three files:

```
profiles/browsing/
├── meta.nix       # CID, bridge, subnet, workspace, label, focusBorder,
│                  # mem/vcpu ceilings + elastic CPU/RAM floor values,
│                  # storeTier = "profile" (built by builder-profile)
├── default.nix    # NixOS config: colorscheme, extra packages, hosts
│                  # (mem/vcpu/floors are inherited from meta.nix, not set here)
└── packages/
    └── <name>.nix    # one package each (hydrix package pull, or by hand)
```

Every profile VM keeps all of its `mem`/`vcpu` and costs the host only what it uses: the
guest returns cold cache and free memory itself, a host daemon scales its CPU quota, and
VMs are shrunk only if together they outgrow the host. Set `mem`/`vcpu` generously rather
than conservatively (unused memory and idle vCPUs cost essentially nothing). See
[DOCUMENTATION.md § Elastic CPU/RAM](DOCUMENTATION.md#elastic-cpuram-hydrixvmelastic).

Built-in profiles and their defaults:

| VM | CID | WS | Bridge | Persistence |
|----|-----|----|--------|-------------|
| pentest | 102 | 2 | br-pentest | persistent, optionally LUKS-encrypted |
| browsing | 103 | 3 | br-browse | 10GB home |
| comms | 104 | 4 | br-comms | persistent |
| dev | 105 | 5 | br-dev | 50GB + 20GB docker |
| lurking | 106 | 6 | br-lurking | ephemeral |

Each profile is actually built as its own per-machine nixosConfiguration
(`microvm-<profile>-<serial>`, the same pattern the router already uses), but you never
need to know or type that: `shard <cmd> <profile>` always resolves to the current
machine's real VM name via `/etc/hydrix/vm-registry.json`. The router and router-stable are
per-machine the same way (`microvm-router-<serial>`), since each machine passes through its
own WiFi card. The other infra VMs (builder, files, gitsync, hostsync, usb-sandbox, vault)
keep one shared name across every machine, since they hold no persistent state to differentiate.
See [DOCUMENTATION.md § VM Naming and Machine Identity](DOCUMENTATION.md#vm-naming-and-machine-identity).

Custom profiles start at CID 107+. Scaffold one with:

```bash
new-profile myvm   # auto-assigns next free CID and workspace
rebuild            # creates bridge, updates tap wiring and vm-registry.json
shard -bR router files   # pick up the new bridge (router + files VM)
shard -bs myvm
```

---

## Building and Rebuilding VMs

Every lifecycle command below works as either a word or a same-letter flag;
flags combine and run in the order given, e.g. `shard -bs browsing` builds
then starts.

Build a VM image (evaluates config, writes runner to nix store)
```bash
shard -b browsing
```

Start a VM (polls readiness, then connects display tunnel)
```bash
shard -s browsing
```

Stop a VM
```bash
shard -S browsing
```

Restart (required for kernel, initrd, or runner changes)
```bash
shard -R browsing
```

Build and live switch (applies config changes without restart - no kernel/runner changes)
```bash
shard -r browsing
```

Check running vs built state
```bash
shard -W browsing
```

Operate on multiple VMs at once
```bash
shard -r browsing pentest dev
shard -S files pentest browsing router builder gitsync
shard -b files pentest browsing
```

While the host is isolated (`hostroute` stopped), `rebuild` and `shard` automatically route fetches through the builder VM (and skip booting the builder entirely when all host dependencies are already cached):

```bash
shard builder build browsing    # fetches deps via router VM, writes to host store
shard builder switch            # build + switch host config
shard builder update            # update flake inputs (rebuild -u does this while isolated)
```

A profile VM on the profile store tier (`storeTier = "profile"`) is built the same way,
`shard -b browsing`: the host builds the runner, exports what it already has to its cache, and
`builder-profile` builds the system into the tier store. Build `builder-profile` once first
(`shard -b builder-profile`; a fresh install does this on first boot). Infra VMs with
`storeTier = "infra"` work the same way through `builder-infra` (`shard -b builder-infra`
once, then `shard -bR vault`); until its first tier build, a VM keeps booting its old
host-store build.

Generations, rollback and cleanup:

```bash
shard -g list browsing          # default (boots next) and running generation
shard -g switch browsing prev   # run the previous one until the next start
shard -g gc                     # keep only default and running, collect host and tier stores
```

Backups (VM stopped):

```bash
shard backup create browsing before-update
shard backup restore browsing before-update
```

---

## Display Stack

Hyprland is the only supported compositor. Enable it in `machines/<serial>.nix`:

```nix
# machines/<serial>.nix
hydrix.hyprland.enable = true;  # Wayland, VM apps forwarded via waypipe
```

On a VM workspace, pressing `Super+Return` launches the terminal in that VM as a native
Hyprland window via waypipe.

### Visual Stack (Hyprland + QuickShell + hyprlock + SDDM)

| Component | Default Program | Notes / Fallback |
|-----------|-----------------|------------------|
| Compositor | Hyprland 0.57+ (Lua) | `hydrix.hyprland.config` rendered to `hyprland.lua`; optional `hyprimate` GPU window glitch |
| Login manager | SDDM | Wal-themed with live glitch title/widgets (`hydrix.sddm.*`) |
| Lockscreen | `hyprlock` | Wal-themed with optional glitch title & VMS/NETWORK blocks (`hydrix.hyprland.hyprlockBlocks`) |
| Status bar | QuickShell bar (`hydrix.quickshell.bar`) | `monobar` / `dualbar`; no bar when `bar.enable = false` |
| Desktop dashboard | QuickShell dashboard (`hydrix.quickshell.dashboard`) | Left-half dashboard, on by default (VMs, exit nodes, network, traffic, CPU, git, todo, weather, plus your own blocks) |
| Launcher / dmenu | QuickShell launcher (`hydrix.quickshell.launcher`) | Backend behind `hydrix-menu`; `hydrix-launcher` when disabled |
| Popups | QuickShell popups (`hydrix.quickshell.popups`) | Help, bluetooth, audio, wallpaper, vault, VM control deck, files, power |
| Notifications | `hydrix-glitch` daemon + QuickShell center (`Mod+Shift+N`) | Optional QuickShell D-Bus daemon (`notifications.daemon = true`) or `swaync` fallback |
| Boot splash | Plymouth | Frames rendered by Rust `hydrix-glitch frames` |
| VM forwarding | waypipe (vsock) | Per-VM security context (`hydrix-secctx`) + `hypr-clip-guard` clipboard isolation |

```bash
hyprland-launch              # start Hyprland session from TTY (SDDM runs it too)
hypr-ws-app alacritty        # launch app in VM on current workspace
hypr-ws-app firefox
xrun <x11-app>               # run an X11 app on a temporary xwayland-satellite display
exit-wayland                 # end the session cleanly from any terminal
```

`hyprland-launch` logs to the journal (`journalctl --user -t hyprland`), restarts Hyprland after
a crash, and switches to a minimal Lua fallback config (terminal, launcher, no plugins, no VMs)
after two quick crashes. `hydrix.hyprland.fromUnstable` defaults to `true` so Hyprland 0.57+, its
plugins (`hy3`, `hypr-clip-guard`, `hyprimate`), and `xdg-desktop-portal-hyprland` come from
`nixpkgs-unstable` as one set until the system channel ships 0.57+.
See [DOCUMENTATION.md § Wayland Stack](DOCUMENTATION.md#wayland-stack-hyprland) and
[DOCUMENTATION.md § QuickShell UI Suite](DOCUMENTATION.md#quickshell-ui-suite).

Keybindings are Hydrix's (`hydrix.hyprland.binds`); change one by name in `layers/hosts.nix`, or `hydrix fork hyprland-binds` for the whole set.

### How VM windows reach the host (waypipe)

VMs have no display of their own. Each graphical VM runs a waypipe server that apps connect
to as their Wayland compositor; it connects out over vsock to a waypipe client on the host
(port `14600 + CID - 100`), and every VM app becomes its own native Hyprland window.

```
VM: app -> waypipe server --vsock-->  host: waypipe client -> hydrix-secctx -> Hyprland
```

- **Connecting**: `shard -s <vm>` waits for the VM's readiness gate (`PING` on vsock 14509),
  then starts `waypipe-connect <vm>`, which opens the host listener and tells the VM to
  connect. Both ends restart on their own if the tunnel drops. VMs already running when
  Hyprland starts are connected by `waypipe-connect-all`.
- **Launching**: `Super+Return` (or `hypr-ws-app <cmd>`) on a VM's workspace sends the
  command to the VM over vsock 14508; `shard -a <vm> <cmd>` does the same from a terminal.
- **The host decides identity and rights, never the VM**: the host client sets the window
  title prefix (`[browsing] ...`, which routes the window to its workspace and picks its
  border and clipboard group), accepts only that VM's CID (patched waypipe), and connects
  through a Wayland security context (`hydrix-secctx`), so neither the VM's apps nor waypipe
  itself get screencopy, background clipboard access, virtual input or layer-shell. The
  client runs in a sandboxed user unit (`waypipe-client-<vm>`) with no home, no network and
  only the compositor socket.
- **Inside Hyprland**: the `hypr-clip-guard` plugin keeps clipboards per VM group and stops
  VM windows from fullscreening, maximizing, focusing themselves or grabbing host keybinds.

Details, services and troubleshooting:
[DOCUMENTATION.md § waypipe VM Forwarding](DOCUMENTATION.md#waypipe-vm-forwarding).

Sway, i3, and xpra have been fully removed from the framework - there is no
`hydrix.sway.enable` or `hydrix.i3.enable` option anymore.

---

## Colorscheme System

Three independent color layers per VM:

```
Layer 1 - VM internal colorscheme
  hydrix.colorscheme = "hydrix"
  Drives pywal inside the VM: alacritty, GTK

Layer 2 - Host wal cache via virtiofs
  Host ~/.cache/wal shared read-only into VMs at boot.
  Running walrgb/randomwalrgb on the host sends a REFRESH
  signal to all running VMs, updating their terminals and
  pywalfox in real time.

Layer 3 - Focus border (host-side)
  focusBorder = "yellow"   # in profiles/<name>/meta.nix
  The compositor border color when a VM window is focused.
  Fully independent from the VM's internal colors. Lives in meta.nix
  (plain attrset) so the host flake can read it without evaluating
  any VM NixOS configuration - avoids OOM on memory-constrained hosts.
```

```bash
walrgb /path/to/image.jpg    # generate + apply colors, syncs to all running VMs
randomwalrgb                 # random wallpaper from configured directory
```

Declarative colorschemes in `profiles/<name>/default.nix`:

```nix
hydrix.colorscheme = "hydrix";   # add more with `save-colorscheme xyz`
```

User-defined colorschemes in `hydrix-config/colorschemes/` (pywal JSON format) take priority over framework ones with the same name.

---

## Adding Packages

### Shared packages (all machines and VMs)

Add to `layers/common.nix` (Hydrix's default set stays; `hydrix.packages.defaults.enable = false` starts from nothing):

```nix
environment.systemPackages = with pkgs; [ ripgrep fd ];
```

### Host-only packages

Add to `layers/hosts.nix` (shared across all machines) or `machines/<serial>.nix` (this machine only):

```nix
environment.systemPackages = with pkgs; [ wireshark ];
```

### Packages for a specific VM profile

Add to `profiles/<name>/default.nix`:

```nix
environment.systemPackages = with pkgs; [ gobuster ffuf ];
```

Or use `hydrix package` to build and test a package inside the VM first, then pull it to the profile:

```bash
# Inside the VM
hydrix package new https://github.com/owner/repo
hydrix package run repo
hydrix package stage repo

# On the host
hydrix package pull repo --target pentest
shard -bR pentest
```

---

## Acknowledgements

Hydrix glues together a lot of smaller community projects. Aside from NixOS, Hyprland, and Qubes OS for the overall idea, credit to the maintainers of:

**Virtualization & NixOS**
- [microvm.nix](https://github.com/microvm-nix/microvm.nix) (Astro) - runs every MicroVM in Hydrix
- [sops-nix](https://github.com/Mic92/sops-nix), [nix-index-database](https://github.com/Mic92/nix-index-database), and [envfs](https://github.com/Mic92/envfs) (Mic92)
- [disko](https://github.com/nix-community/disko) and [nixos-anywhere](https://github.com/nix-community/nixos-anywhere) - declarative disk layouts and remote kexec installs
- [nh](https://github.com/nix-community/nh) and [nix-output-monitor](https://github.com/maralorn/nix-output-monitor) - readable rebuilds, diffs, and streamed builder output
- [age](https://github.com/FiloSottile/age) and [age-plugin-fido2-hmac](https://github.com/olastor/age-plugin-fido2-hmac) - secrets encryption and FIDO2 key support
- [burpsuite-nix](https://github.com/Red-Flake/burpsuite-nix) - declarative BurpSuite packaging and CA setup in the pentest profile

**Wayland, Display & UI**
- [waypipe](https://gitlab.freedesktop.org/mstoeckl/waypipe) - forwards VM Wayland windows over vsock
- [QuickShell](https://quickshell.org) - powers the status bar, dashboard, launcher, notifications, and popup suite
- [hyprimate](https://github.com/JustinBacher/hyprimate) - GPU window animation plugin used for the Hyprland glitch shader
- [xwayland-satellite](https://github.com/Supreeeme/xwayland-satellite) - ephemeral per-app XWayland (`xrun`) on a pure-Wayland host
- [SwayNotificationCenter (swaync)](https://github.com/ErikReider/SwayNotificationCenter), [nwg-displays](https://github.com/nwg-piotr/nwg-displays), [wlsunset](https://sr.ht/~kennylevinsen/wlsunset), [cliphist](https://github.com/sentriz/cliphist), [wl-clipboard](https://github.com/bugaevc/wl-clipboard), [grim](https://gitlab.freedesktop.org/emersion/grim), [slurp](https://github.com/emersion/slurp), [wlr-randr](https://gitlab.freedesktop.org/emersion/wlr-randr), and [swaybg](https://github.com/swaywm/swaybg)
- [smithay-client-toolkit](https://github.com/Smithay/client-toolkit) and [wayland-rs](https://github.com/Smithay/wayland-rs) - Rust Wayland stack behind `hydrix-secctx`, `hydrix-glitch`, and `hydrix-launcher`

**Theming, Viewers & Fonts**
- [pywal](https://github.com/dylanaraps/pywal), [pywalfox](https://github.com/Frewacom/pywalfox), [wpgtk](https://github.com/deviantfero/wpgtk), and [Stylix](https://github.com/danth/stylix)
- [Zathura](https://pwmt.org/projects/zathura/) and [Zathura-Pywal](https://github.com/GideonWolfe/Zathura-Pywal) (inspiration for the live-recoloring wrapper), [imv](https://sr.ht/~exec64/imv), [chafa](https://github.com/hpjansson/chafa), and [glow](https://github.com/charmbracelet/glow)
- [adw-gtk3](https://github.com/lassekongo83/adw-gtk3) and [Papirus Icon Theme](https://github.com/PapirusDevelopmentTeam/papirus-icon-theme)
- Fonts: [Iosevka](https://github.com/be5invis/Iosevka), [Cozette](https://github.com/slavfox/Cozette), [Tamzen](https://github.com/sunaku/tamzen-font), [Monocraft](https://github.com/IdreesInc/Monocraft), [Miracode](https://github.com/IdreesInc/Miracode), and [Scientifica](https://github.com/oppiliappan/scientifica)

---

See [DOCUMENTATION.md](DOCUMENTATION.md) for full configuration reference, security model, secrets management, encrypted home volumes, Mullvad VPN, task pentest VMs, vsock port reference, and troubleshooting.
