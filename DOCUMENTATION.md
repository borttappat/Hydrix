  <pre>
    __  __          __     _
   / / / /_  ______/ /____(_)  __
  / /_/ / / / / __  / ___/ / |/_/
 / __  / /_/ / /_/ / /  / />  <
/_/ /_/\__, /\__,_/_/  /_/_/|_|
      /____/
                An attempt at a somewhat secure workstation framework
                Based on NixOS, MicroVMs and compartmentalization
  </pre>


Hydrix is an options-driven NixOS framework that provides complete network isolation through VM compartmentalization. Your WiFi hardware is passed directly to a router VM via VFIO, giving you granular control over network traffic while maintaining a hardened host.

## Table of Contents

- [Quick Start](#quick-start)
- [Hydrix and Your Config](#hydrix-and-your-config)
- [Architecture Overview](#architecture-overview)
- [Security Model](#security-model)
- [Installation](#installation)
  - [Running the installer](#running-the-installer)
  - [Installer Modes](#installer-modes)
  - [A fresh install](#a-fresh-install)
  - [First boot](#first-boot)
  - [Adding a Machine to an Existing Config](#adding-a-machine-to-an-existing-config)
  - [Migration from Existing NixOS](#migration-from-existing-nixos)
- [Configuration](#configuration)
- [Colorscheme System](#colorscheme-system)
- [VM Theme Sync](#vm-theme-sync)
- [Stylix (Opt-in Theming)](#stylix-opt-in-theming)
- [Notifications](#notifications)
- [QuickShell UI Suite](#quickshell-ui-suite)
- [Glitch](#glitch)
- [Font System](#font-system)
- [MicroVM Management](#microvm-management)
  - [Generations](#generations-shard--g)
  - [Task Slots](#task-slots-per-engagement-vms)
  - [Transfer VM (Encrypted Inter-VM Transfer)](#transfer-vm-encrypted-inter-vm-transfer)
  - [Inbox VM (Host File Inbox)](#inbox-vm-host-file-inbox)
  - [USB](#usb-microvm-usb)
  - [Passwords (vault VM)](#passwords-hydrixpasswords-vault-vm)
  - [Host Network Gate (`gate`)](#host-network-gate-microvm-gate--hydrix-isolate)
  - [Break-Glass Recovery (`hydrix breakglass`)](#standalone-break-glass-recovery-hydrix-breakglass)
  - [Supply VM](#supply-vm-isolated-host-builds)
- [Tor VMs (Fail Closed)](#tor-vms-fail-closed)
- [Vsock Communication](#vsock-communication)
- [VM Store Sharing](#vm-store-sharing)
  - [Store Tiers](#store-tiers)
  - [Per-VM Store Cache](#per-vm-store-cache-persistencestorecache)
- [Build System](#build-system)
- [Shell](#shell)
- [Workspace Integration](#workspace-integration)
- [Lockscreen](#lockscreen)
- [Keybindings](#keybindings)
- [Scripts Reference](#scripts-reference)
- [Quality of Life](#quality-of-life)
  - [Monitor Layout](#monitor-layout)
- [Troubleshooting](#troubleshooting)
- [Wayland Stack (Hyprland)](#wayland-stack-hyprland)
- [Pentesting VM](#pentesting-vm)

---

## Quick Start

```bash
# Over SSH to the target, from any machine with Nix
nix run github:borttappat/Hydrix#install -- remote root@<target-ip>
# Or on the target, booted from a NixOS live ISO
sudo nix run github:borttappat/Hydrix#install -- local
```

After installation, your configuration lives at `~/hydrix-config/`. See
[Installation](#installation).

---

## Hydrix and Your Config

Hydrix is to your hydrix-config what nixpkgs is to `/etc/nixos`. You don't fork Hydrix:
hydrix-config is your own repo, and it pins Hydrix as a flake input. `nix flake update hydrix`
takes upstream changes, and your settings stay as they are.

### The contract

What your config may rely on:

| Public | Where |
|---|---|
| `hydrix.*` options | the option declarations (`*/options.nix`) and this document |
| `hydrix.lib` | [`mkFlake`](#hydrixlibmkflake) and its arguments, the [library functions](#library-functions), `hydrix.lib.nixpkgs`, `hydrix.lib.nixpkgs-unstable`, `hydrix.lib.hyprland.{mkRaw,mkGradient}`, `hydrix.lib.assets.wallpaper` |
| Named actions | [`hydrix.hyprland.actions`](#named-actions): binds name an action, Hydrix picks the command |
| Commands | `rebuild`, `shard`, `hydrix` and the rest, as this document describes them |

Everything else may change in any commit: file paths in this repo, script internals, module
layout, private helpers. So a config never imports a Hydrix file (no `${hydrix}/...` paths);
anything a config needs gets a `hydrix.*` option or a `hydrix.lib` entry instead.

A public name that changes keeps working for at least one release, with a warning saying
what to change: renamed and removed options through `lib.mkRenamedOptionModule` and
`lib.mkRemovedOptionModule`, removed `mkFlake` arguments and old directory layouts through
`mkFlake`'s own warnings.

### Who owns what

| Layer | Owner | Examples | Upstream changes it |
|---|---|---|---|
| Mechanism | Hydrix code | Hyprland renderer, waypipe, vsock services, infra VM configs | freely |
| Functional baseline | Hydrix defaults, overridable | core infra VMs, default binds, neutral colours | carefully, with a note |
| Personal choices | your hydrix-config | keybinds, border colours, gaps, fonts, profile VMs, aliases | never |

Hydrix sets its defaults at low priority (`lib.mkOptionDefault` or `lib.mkDefault`), so a
plain assignment in your config wins without `lib.mkForce`; a Hydrix setting that needs
`mkForce` to override is a bug. A fresh install writes only a skeleton
(`templates/user-config`): `flake.nix`, the four layer files with commented examples, the
machine files and the profile VMs you picked. Every other setting is a Hydrix default, so new
defaults reach you through Hydrix itself; `hydrix diff` shows what your config changes.

### News

Changes you should know about come as entries in Hydrix's `news.nix`, each `info` or `action`
(you have to do something). After every switch, `rebuild` lists the unread ones:

```
Hydrix news: 2 unread (hydrix news to read)
  2026-12-19  [action] Hydrix ships the infra VMs
  2026-12-20  [info] mkFlake takes hosts; every directory is optional
```

| Command | Does |
|---|---|
| `hydrix news` | shows the unread entries in full and marks them read |
| `hydrix news --all` | every entry |
| `hydrix news --list` | one line per entry (date, level, title), newest first |
| `hydrix news --mark-read` | marks everything read without showing it |
| `... --since 2026-12-01` or `--since 14d` | any of the above, only entries from that day on |

Each entry's `date` (`YYYY-MM-DD`) starts its id, which the build checks.

Read state is per user, in `~/.local/state/hydrix/news-read`. So nobody has to follow Hydrix's
history: update, rebuild, read what `rebuild` lists, act on `action` entries and on build
warnings. Every change to the public surface above comes with an entry.

### Comparing with upstream

`hydrix diff` lists every `hydrix.*` option your config's files set, grouped by file, with the
value each would have without that file: Hydrix's default, or what another of your files
sets. Settings marked `=` equal that value, so deleting them changes nothing. It only
evaluates the config; nothing is built.

```
$ hydrix diff -f modules/graphical.nix
modules/graphical.nix
  hydrix.graphical.lockscreen.idleTimeout
      600  (otherwise 300)
  hydrix.graphical.ui.gaps
    = 8
```

| Command | Does |
|---|---|
| `hydrix diff` | this machine's host system |
| `hydrix diff <vm>` | a VM by registry name (`surf`, `router`, `pentest-task1`) or any `nixosConfigurations` name |
| `hydrix diff -r` | only the redundant (`=`) settings |
| `hydrix diff -f <path>` | only files under `<path>` (`modules/`, `profiles/dev`) |
| `hydrix diff --json` | the raw list, for scripts |

List options show what a file adds (`+`) and removes (`-`). Options your own modules declare
have no Hydrix default and are left out; a value without a default shows `(no default)`.
Values whose name contains password, hash or token print as `<redacted>`. `hydrix news` is
`hydrix news`.

### Previewing an update

`hydrix update` shows what an update of Hydrix would change before you take it. It locks the
input anew into a temporary lock file, leaving `flake.lock` alone, evaluates your config with
the current lock and with the new one, and prints:

- the inputs that move;
- the Hydrix news entries the new revision adds;
- Hydrix defaults that change under options your config does not set;
- options your config sets whose value still changes, and those that are gone;
- options that are new, warnings that are new (renamed options among them), and assertions
  that now fail;
- packages whose version changes, and those added or removed.

If the config no longer evaluates with the new lock, it says so with the error and writes
nothing. On an isolated host the supply VM locks the inputs (`shard supply update
--output-lock-file`), so the preview works in lockdown. Nothing is built.

| Command | Does |
|---|---|
| `hydrix update` | the hydrix input, for this machine's host system |
| `hydrix update <vm>` | the same for a VM, named as for `hydrix diff` |
| `hydrix update -i <name>` | another input (repeatable, e.g. `-i nixpkgs`) |
| `hydrix update -a` | every input |
| `hydrix update --apply` | after the preview, write the new lock to `flake.lock`; `rebuild` then builds it |

### Components

Some parts of Hydrix are components: one directory you can take over whole when changing
single values is not enough.

| Component | Holds |
|---|---|
| `hyprland-settings` | Hyprland preferences: layout, blur, input feel, animations, window rules, wlsunset |
| `hyprland-binds` | the default bind set ([§ Keybindings](#keybindings)) and the resize submap |
| `quickshell-bar`, `quickshell-dashboard`, `quickshell-launcher`, `quickshell-notifications`, `quickshell-popups` | one QuickShell module's QML each, used by that module alone ([§ Customizing the QML](#customizing-the-qml)) |
| `quickshell` | every module's QML at once |

A component holds values or, for `quickshell`, QML only. The options it sets stay declared by Hydrix, so a fork can
change or drop any value without breaking the rest of Hydrix or your config. What follows
Hydrix's options (gaps, borders, opacity, keyboard, colours) is not in a component: change the
options.

```
$ hydrix fork hyprland-settings     # copy it into local/hyprland-settings/
$ git add local && rebuild           # from now on your copy replaces Hydrix's
```

| Command | Does |
|---|---|
| `hydrix fork` | list the components and apps, and which ones you forked |
| `hydrix fork <name>` | copy the component from the Hydrix your config is locked to into `local/<name>/`; `local/.base/<name>/` keeps that copy as the base for later merges, `.hydrix-fork` records its revision |
| `hydrix diff <name>` | your edits since you forked it |
| `hydrix diff <name> --upstream` | what Hydrix changed since then |
| `hydrix merge <name>` | three-way merge of Hydrix's changes into your fork (`git merge-file`); where both changed the same lines it leaves `<<<<<<< yours` / `>>>>>>> hydrix` blocks to resolve; the fork before the merge goes to `local/<name>.bak` |
| `hydrix restore <name>` | replace your fork with Hydrix's copy now and stay forked (old fork to `.bak`) |
| `hydrix unfork <name>` | go back to Hydrix's copy (the fork moves to `.bak`) |

`mkFlake` uses `local/<name>/` whenever that directory has a `default.nix` (for the QuickShell
components, whenever the directory exists): the directory is the switch, since an option cannot
choose which file gets imported. A fork holds Hydrix's whole copy, so a file you never edit
stays at the version you forked until `hydrix merge` brings Hydrix's changes in. Backups are numbered
(`.bak`, `.bak-1`, ...) and ignored; delete them once you no longer need them. Run
`hydrix update` before taking a Hydrix update to see which forked components it changes, then
`hydrix diff <name> --upstream` and `hydrix merge <name>` after updating the lock. Your
config is a git flake, so `git add local` after every fork command: an untracked file is
invisible to the build.

### Config files

Hydrix writes some programs' config files into your home as plain, writable files, from
their options: fish (`config.fish`, `functions/`), starship, alacritty, helix, vim, ranger,
zathura, zellij (`config.kdl`, `hydrix.zellij.configText`), hyprlock, swaync's
`config.json`/`style.css` and `~/.config/hydrix/glitch.conf`. They are written again whenever home-manager activates: at boot, and on a `rebuild`
that changes your home configuration (a rebuild that changes nothing there skips it; `sudo
systemctl restart home-manager-$USER` runs it on demand). So the declared version wins. A copy
you edited is not lost: when the file on disk differs from the new one, it is kept as
`<file>.bak` first (one per file, replacing the previous `.bak`), and
`~/.local/state/hydrix/config-backups` lists the files backed up by the last activation;
`rebuild` ends with that list when its switch made one. To keep
a change, put it in the option. `hydrix.configFiles.backup = false` overwrites without a copy.

To keep an edit for good, fork the app: its files go into your config, and from then on they
replace Hydrix's on every machine and VM. The same commands as for components apply
(`hydrix diff`, `merge`, `restore`, `unfork`, the table above), with `local/files/<app>/`
in place of `local/<name>/`; `local/.base/files/<app>/` keeps Hydrix's copy as the base. What
an owned file reads from Hydrix stays Hydrix's: hyprlock.conf sources `colors-lock.conf` and
`hyprlock-widgets.conf` (clock, date, field, blocks; sizes from `font.size`), so a forked
hyprlock still follows `hydrix colors set` and the font settings.

```
$ hydrix config list                 # every file: declared or edited, .bak, forked
$ hydrix config diff helix           # your edits and the .bak against the declared file
$ hydrix fork helix --live           # own it, starting from the file you edited
$ git add -A local && rebuild
```

| Command | Does |
|---|---|
| `hydrix config list [app\|path]` | the files Hydrix writes, each `declared` or `edited`, with `.bak` and `forked` marks |
| `hydrix config diff [app\|path]` | the live file and its `.bak` against the declared one |
| `hydrix fork <app> [--live\|--bak]` | copy Hydrix's files for that app (or, `--live`, the files in your home; `--bak`, their `.bak`) to `local/files/<app>/` |

`hydrix fork` lists the apps too, and marks a forked one whose Hydrix copy changed since you
forked it (as of the last activation).

`~/.config/hypr/hyprland.lua` keeps its own rule: it is rewritten only when its declared
version changes (and Hyprland reloads), so a live edit lasts until then; an edit it replaces is
kept as `hyprland.lua.bak` and listed the same way.

Colour files written from wal (`colors.lua`, `colors-runtime.toml`, zellij's
`themes/hydrix.kdl`, ...) and seeded files
(gaps, monitor layout) are not config in this sense and are left as they are.

### Releases

Hydrix is developed on `main` and checked with `nix flake check` ([§ Checks](#checks)). The
`stable` branch advances from `main` only when the checks and a machine test pass. Pick the
channel with `hydrix.url` in your `flake.nix`:

| `hydrix.url` | Channel |
|---|---|
| `github:borttappat/Hydrix/stable` | Tested releases (what the installer writes by default) |
| `github:borttappat/Hydrix` | `main`: every change as it lands |

Your config gets exactly the commit its `flake.lock` pins, until the next
`nix flake update hydrix` (or `rebuild -u`); `hydrix news` lists what changed.

---

## Architecture Overview

### Network Stack

```
+---------------------------------------------------------------------+
|                         HOST (Isolated by Default)                  |
|   - Single NixOS boot entry per generation (no boot-mode split)     |
|   - WiFi hardware passed to router VM via VFIO                      |
|   - No L3 presence on br-mgmt or any VM bridge (pure L2 plumbing)   |
|   - Dedicated host-only bridge: br-host (192.168.99.1/24,           |
|     gw & DNS 192.168.99.253) -- dead end while gate is stopped |
|   - VM Bridges: br-mgmt, br-pentest, br-surf, br-comms, br-dev,   |
|                 br-tor, br-supply, br-transfer, plus custom       |
|                 profiles, infra VMs with routerTap, and task slots  |
+---------------------------------------------------------------------+
           |                                      |
   br-host (192.168.99.0/24)                      | (host has NO IP on
           | ^ mv-gate-in (.99.253)             |  br-mgmt or VM bridges)
   +-----------------------+                      |
   | microvm-gate     | (STOPPED at boot;    |
   | CID: 218  (rootless,  |  toggled via         |
   |  squashfs, no         |  `hydrix isolate`)   |
   |  virtiofsd, nftables) |                      |
   +-----------------------+                      |
           | ^ mv-gate-out (.100.2)             |
           v                                      |
     Router VM NICs (one QEMU TAP per bridge, router is .253 on each)
                            |
         +---- br-mgmt     (192.168.100.0/24) ---+
         |         ^ mv-router-mgmt              |
         +---- br-pentest  (192.168.102.0/24) ---+
         |         ^ mv-router-pent              |
         +---- br-surf   (192.168.103.0/24) ---+
         |         ^ mv-router-surf              |--- Router VM (WiFi)
         +---- br-comms    (192.168.104.0/24) ---+
         |         ^ mv-router-comm              |    CID: 200
         +---- br-dev      (192.168.105.0/24) ---+
         |         ^ mv-router-dev               |
         +---- br-tor  (192.168.106.0/24) ---+
         |         ^ mv-router-tor              |
         +---- br-transfer    (192.168.108.0/24) ---+
         |         ^ mv-router-xfer              |
         +---- br-supply  (192.168.210.0/24) ---+
                   ^ mv-router-bldr              |
                         |                       |
              +----------+----------+------------+-----------+
              |          |          |            |           |
         +--------+  +--------+  +--------+  +--------+  +--------+
         |Pentest |  |Surf|  |  Comms |  |  Dev   |  |Tor |
         |   VM   |  |   VM   |  |   VM   |  |   VM   |  |   VM   |
         |CID:102 |  |CID:103 |  |CID:104 |  |CID:105 |  |CID:106 |
         +--------+  +--------+  +--------+  +--------+  +--------+

         +--------+  +--------+  +--------+
         |Supply |  |Git |  | Files  |
         |   VM   |  |   VM   |  |   VM   |
         |CID:210 |  |CID:211 |  |CID:212 |
         +--------+  +--------+  +--------+
```

Subnets shown are the template defaults from each `meta.nix`; git shares `br-supply`. `br-host` (`192.168.99.0/24`) is never attached to the router VM — only `microvm-gate` bridges traffic (at L3 via kernel nftables NAT/DNS DNAT) between `br-host` and `br-mgmt`.

### Router VM TAP Interfaces

The router VM has **one NIC per bridge**, acting as the DHCP/DNS gateway (`.253`) for each subnet. With the template defaults:

| Router TAP | Bridge | Router IP | Subnet | Purpose |
|------------|--------|-----------|--------|---------|
| `mv-router-mgmt` | `br-mgmt` | 192.168.100.253 | 192.168.100.0/24 | Router ↔ `microvm-gate` uplink |
| `mv-router-pent` | `br-pentest` | 192.168.102.253 | 192.168.102.0/24 | Pentest VM |
| `mv-router-surf` | `br-surf` | 192.168.103.253 | 192.168.103.0/24 | Surf VM |
| `mv-router-comm` | `br-comms` | 192.168.104.253 | 192.168.104.0/24 | Comms VM |
| `mv-router-dev` | `br-dev` | 192.168.105.253 | 192.168.105.0/24 | Dev VM |
| `mv-router-tor` | `br-tor` | 192.168.106.253 | 192.168.106.0/24 | Tor VM |
| `mv-router-xfer` | `br-transfer` | 192.168.108.253 | 192.168.108.0/24 | Transfer VM |
| `mv-router-bldr` | `br-supply` | 192.168.210.253 | 192.168.210.0/24 | Supply and git VMs |

Custom profiles, infra VMs with a `routerTap`, and task slots each add a row the same way.

#### Router NIC table (`vm/microvm/infra/router-nics.nix`)

Every router NIC is described three times in different layers, and the three must agree:

1. **QEMU (host)** creates the NIC: a host-side TAP (`mv-router-xfer`) plus a MAC address.
2. **The QEMU tap script (host)** attaches that TAP to its bridge (`br-transfer`).
3. **systemd `.link` files (guest)** rename the NIC. Inside the VM the kernel only sees a generic name like `ens5`; the MAC is the one thing both sides share, so each `.link` file says "the NIC with MAC X is `mv-router-xfer`". networkd, dnsmasq, nftables and the VPN scripts then match on that name.

Each router module builds **one list** of NIC records, `{ tap, subnet, bridge, mac }`, and generates all three layers from it with helpers in `router-nics.nix`, so they cannot drift apart:

| Helper | Produces |
|--------|----------|
| `mkNic role { tap, subnet, bridge }` | One record; derives the MAC from the subnet |
| `qemuArgs script nics` | `-netdev tap,...` and `-device virtio-net-pci,mac=...` per NIC |
| `bridgeCases nics` | `<tap>) BRIDGE="<bridge>" ;;` arms for the tap script (`bridge = null` leaves the TAP to the udev catch-all) |
| `links nics` | One `.link` file per NIC, MAC -> TAP name |
| `assertions nics` | Eval-time checks: unique MACs, unique TAP names, TAP names <= 15 chars, well-formed subnets |
| `checkService pkgs nics` | `router-nic-check` unit: at boot, fails if a declared NIC is missing or a virtio NIC kept a kernel name |

**MAC plan** (`02:00:00:<role>:<id>:<n>`, locally administered):

| Role byte | Used by | `<id>` |
|-----------|---------|--------|
| `00`, `02` | VM NICs (profile VMs hash-based, infra VMs from `meta.nix` `tapMac`) | per VM |
| `06` | Main router LAN NICs (WAN NIC, when ethernet: `02:00:00:06:ff:02`) | third octet of the LAN's subnet, in hex |
| `07` | Router-stable LAN NICs | third octet of the LAN's subnet, in hex |

For example `br-transfer` (`192.168.108`) gets router NIC `02:00:00:06:6c:01`. Because the router owns `.253` on every LAN, subnets are unique per LAN and so are router MACs; adding or removing a network never changes another NIC's MAC, and the router role bytes never collide with a VM on the same bridge. Two LANs declared with the same subnet fail the build with `Router NICs share MAC(s) ...`.

**Unknown NICs fail closed.** NetworkManager in the router manages only the WiFi device (and the ethernet WAN, when used) and never auto-creates wired DHCP profiles. A NIC that somehow misses its rename stays down instead of running a DHCP client on whatever bridge it is plugged into, and `router-nic-check` reports it:

```bash
# inside the router (shard -c router)
systemctl status router-nic-check
journalctl -u router-nic-check
```

TAPs are created by QEMU itself (TUNSETIFF), then bridged by the tap script QEMU runs once it holds the fd; the udev rule described below is a catch-all for any TAP the script does not name.

**LAN IPs are assigned at VM boot via `systemd.network.networks`**, not after WiFi connects. `ConfigureWithoutCarrier = "yes"` means every LAN interface gets its static IP immediately when the VM starts, before any WiFi interaction. `dnsmasq` then provides DHCP and DNS to all subnets simultaneously.

**WAN (WiFi) is independent of LAN setup.** NetworkManager connects to WiFi in the background. VMs get internet through the router as soon as WiFi connects. The host itself stays isolated until you run `hydrix isolate off` (which starts `microvm-gate` to bridge `br-host` to `br-mgmt`), at which point host internet is available immediately with no sequential dependency on LAN configuration.

**Custom profiles** with `routerTap` defined automatically get new TAP interfaces and `systemd.network.networks` entries added (e.g., `mv-router-<name>` -> `br-<name>`). No manual wiring needed after a host rebuild.

### TAP-to-Bridge Assignment

All `mv-*` TAP interfaces are assigned to their correct bridge by two complementary mechanisms, both defined in `host/microvm/default.nix`:

**1. udev catch-all rule (primary)**

A single udev rule fires whenever any `mv-*` interface is created:

```
ACTION=="add", SUBSYSTEM=="net", KERNEL=="mv-*", RUN+="tap-assign %k"
```

`tap-assign` calls a generated `tap-bridge-lookup` script that contains every known TAP→bridge mapping as a shell `case` statement. The lookup is built at Nix evaluation time from:
- Static router TAPs (`mv-router-*`, `mv-rts-*`)
- `infraTapBridges` from each infra VM's `meta.nix` (e.g. the transfer VM's per-bridge TAPs)
- `extraNetworks` from auto-discovered profile `meta.nix` files

This means a new profile added via `hydrix profile new` is automatically included after a host rebuild, no manual rule editing required.

**2. `microvm-tap-bridges` repair service (safety net)**

Runs on every `nixos-rebuild switch` (`restartIfChanged = true`) and whenever bridges are recreated (`partOf = network.target`). Iterates all currently-existing `mv-*` interfaces and calls `tap-assign` on each. Corrects any TAP that was created before the current rules took effect (e.g. VMs that were running during a rebuild).

**Debugging wrong bridge assignments:**

```bash
# Check what bridge a TAP is on
bridge link show | grep mv-

# Manually trigger the repair service
sudo systemctl restart microvm-tap-bridges

# Inspect the generated lookup script (path shown in udev rules)
cat /etc/udev/rules.d/99-local.rules | grep mv-\*
# Then: cat /nix/store/...-tap-assign  and  cat /nix/store/...-tap-bridge-lookup
```

### Stable Fallback Router (`microvm-router-stable`)

A second router VM is always declared alongside the main router. It is a manual "break glass" router that never auto-starts. Use it when a rebuild breaks the main router and you need network access restored quickly.

**Design goals:** the stable router is intentionally never casually modified. Rebuild it explicitly when you want to promote a known-good config as the new baseline. The main router is where you tune and experiment.

| Property | Main router | Stable router |
|----------|-------------|---------------|
| Name | `microvm-router` | `microvm-router-stable` |
| CID | 200 | 201 |
| TAP prefix | `mv-router-*` | `mv-rts-*` |
| NIC MACs | `02:00:00:06:<subnet octet>:01` | `02:00:00:07:<subnet octet>:01` |
| Autostart | configurable | `false` (manual only) |
| VPN support | yes | no (intentionally minimal) |
| LAN IP assignment | systemd-networkd at boot (build-time) | systemd-networkd at boot (build-time) |
| WAN detection | runtime bash (`router-network-setup`) | none needed (LAN negation) |
| VPN routing | runtime bash (`vpn-boot-assign`) | not supported |
| dnsmasq config | runtime generated from build-time names | fully declarative (build-time) |

**How it works:**

```
Main router broken (bad config, crash, etc.)
  -> manually start stable: shard start router-stable
  -> Conflicts= stops the main router if still running (VFIO can't be shared)

Done with stable, back to main router:
  -> shard stop router-stable
  -> shard start router
```

**TAP naming:** the stable router uses a separate `mv-rts-*` TAP prefix so both VMs can coexist in config without conflicting. Both sets of TAPs attach to the **same bridges** the bridges are shared infrastructure, only the router connected to them changes during failover.

**Declarative networking:** because `systemd.network.links` renames interfaces by MAC at boot, all interface names are known at build time. The stable router uses declarative `systemd.network.networks` (static IPs), `services.dnsmasq.settings` (DHCP/DNS), and `networking.nftables.tables` (firewall), no runtime bash config generation.

**WAN identification without runtime detection:** the firewall identifies the WAN interface by negating all known LAN interfaces:
```nft
oifname != { "lo", "mv-rts-mgmt", "mv-rts-pent", ... } masquerade
```
Any interface not in the LAN set (i.e., the WiFi or VPN interface) is masqueraded.

**Manual control:**
```bash
shard build router-stable      # build the golden image
shard start router-stable      # start manually (stops main router via Conflicts=)
shard stop router-stable       # stop (main router can then be started)
shard console router-stable    # serial console access
```

Short names accepted: `router-stable`, `stable-router`, `stable`.

> **CIDs and subnets are user-configurable.** Built-in profiles (surf, pentest, dev, comms, tor) ship with default CIDs/subnets but these are declared in each profile's `meta.nix` in your `hydrix-config/profiles/<name>/meta.nix`. The host module writes all profile metadata to `/etc/hydrix/vm-registry.json` at activation, all scripts, the status bar, and the WM read from there at runtime, never from hardcoded maps. Adding a new VM type requires only `profiles/<name>/meta.nix` + `profiles/<name>/default.nix` in your config.

### VM Registry (`/etc/hydrix/vm-registry.json`)

Generated at NixOS activation from all profile `meta.nix` files. Every runtime tool reads from here, no hardcoded CID or workspace maps anywhere in scripts or modules.

```json
{
  "pentest":  { "vmName": "microvm-pentest-mb-ux5406sa",  "cid": 102, "bridge": "br-pentest",  "subnet": "192.168.102", "workspace": 2, "label": "PENTEST",  "focusBorder": "orange" },
  "surf": { "vmName": "microvm-surf-mb-ux5406sa", "cid": 103, "bridge": "br-surf",   "subnet": "192.168.103", "workspace": 3, "label": "SURF", "focusBorder": "yellow" },
  "comms":    { "vmName": "microvm-comms-mb-ux5406sa",    "cid": 104, "bridge": "br-comms",    "subnet": "192.168.104", "workspace": 4, "label": "COMMS",    "focusBorder": "green"  },
  "office":   { "vmName": "microvm-office-mb-ux5406sa",   "cid": 107, "bridge": "br-office",   "subnet": "192.168.107", "workspace": 7, "label": "OFFICE",   "focusBorder": null     }
}
```

The registry **key** (`"pentest"`, `"surf"`, ...) is the stable, short profile name -
always the same regardless of machine. The `vmName` field is that machine's real, current
`nixosConfiguration` name (`microvm-<profile>-<serial>`, one per machine - see
[§ VM Naming and Machine Identity](#vm-naming-and-machine-identity)); it's what every tool
resolves at runtime, and it's the only field here that varies by machine.

**Convention: `vsockCid` = subnet last octet = workspace number.** All three use the same number. Custom profiles start at CID 107+. Reserved: 200 (router), 201 (router-stable), 209 (usb), 210 (supply), 211 (git), 212 (transfer), 213 (vault), 214 (inbox), 216 (supply-profile), 217 (supply-infra), 218 (gate).

Task slot entries (keyed `<profile>-task<N>`, e.g. `"pentest-task1"`) also carry a
`taskSlot` field (`"task1"`); it is `null` for every other VM. `shard` finds task slots by
this field, not by name pattern.

Each entry drives: compositor border rules, workspace-desc label, `hypr-ws-app`/`vm-select` workspace -> VM routing, focus menu, `hydrix package` profile targeting, and file transfer IP resolution.

Profile entries also carry `memCeilingMb`/`vcpuCeiling`/`memLowFloorMb`/`memFloorMb`/
`cpuLowFloorPct`/`cpuFloorPct` (null for VMs without these fields in their `meta.nix`) -
see [§ Elastic CPU/RAM](#elastic-cpuram-hydrixvmelastic). `hydrix profile new` reads these back
out of the live registry to suggest ceiling/floor values consistent with the rest of the
fleet when scaffolding a new profile.

### VM Naming and Machine Identity

Every profile VM (surf, pentest, dev, comms, tor, and any custom profile) and every
task VM (task1-3) is its own **per-machine** `nixosConfiguration` - `microvm-<profile>-<serial>`
(e.g. `microvm-surf-mb-ux5406sa`), the same pattern the router VM has always used
(`microvm-router-<serial>`). A machine with two profiles and the router therefore has three
independent nixosConfigurations under the hood, not one shared across every machine declared
in your flake.

**You never need to know or type `<serial>`.** The `shard` CLI (and `shard supply`)
resolve short names - `surf`, `pentest`, `task1`, ... - dynamically against
`/etc/hydrix/vm-registry.json`'s `vmName` field for *this* machine, every time. `shard start
surf` on one machine and the same command on a different machine each correctly resolve
to that machine's own VM - the short form is not a shortcut for a fixed name, it's the actual
stable interface. Typing the raw `nixosConfigurations` attribute directly (`.#nixosConfigurations
.microvm-surf...`) still works if you need it (e.g. scripting, `nix build`), but requires
knowing the current machine's serial, which the short form exists specifically to avoid.

Resolution works by checking whether the target name is a key present in
`vm-registry.json`, not by matching against a fixed list of built-in profile names.
A custom profile scaffolded with `hydrix profile new` resolves exactly the same way as
`surf` or `pentest`, with no changes needed anywhere in the `shard` CLI.

**Why per-machine at all:** each profile VM's `system.stateVersion` (see
[§ System State Version](#system-state-version)) and any machine-specific
`hydrix.microvmHost.profileOverrides`/`vms.<name>.encryption` setting must apply to *that
machine's* build only - a second machine with a different `stateVersion` or a different
webcam passthrough VID/PID must not affect the first machine's VMs. Making each profile VM a
real per-machine `nixosConfiguration` is what makes that isolation actual rather than
accidental (with a single shared name across machines, one machine's overrides would leak
into every other machine's build of the same profile).

**Infra VMs are the exception, deliberately.** Router/router-stable are per-machine for a
different, older reason (VFIO WiFi PCI address is inherently per-machine hardware). Supply,
transfer, git, gate, inbox, usb, and vault stay a single name shared across every
machine - they hold no persistent state (see
[§ Infra VM Persistence Model](#infra-vm-persistence-model)), so there is nothing
machine-specific to isolate.

### VM Static IP Scheme

Profile VMs use a static `<subnet>.<CID>` IP on their bridge (e.g. `192.168.102.102`). Using the CID rather than a fixed last octet keeps VMs that share a subnet (pentest and its task slots) on distinct addresses. The IP is **automatically derived** from `hydrix.networking.vmSubnet`, which `mkFlake` sets from the profile's `meta.nix`:

```nix
# profiles/<name>/meta.nix
subnet = "192.168.102";
# -> hydrix.networking.vmSubnet = "192.168.102" (mkFlake)
# -> staticIp auto-set to "192.168.102.102" by microvm-profile-base.nix
```

`microvm-profile-base.nix` sets `hydrix.microvm.staticIp = lib.mkDefault "${vmSubnet}.${vsockCid}"` whenever `vmSubnet` is non-empty. A profile's `default.nix` declares neither. `mkFlake` applies these `meta.nix` fields to every profile and task VM: `vsockCid`, `bridge`, `tapId`, `subnet` and `notifyForward` as set (the host reads the same values from the registry, so a profile that sets a different value fails evaluation with a conflict), and `mem`, `vcpu` and the four elastic floors as defaults the profile's `default.nix` may override. A task slot gets its own identity and its base profile's resources.

The table below shows the Hydrix built-in profile **defaults**, your `meta.nix` values take precedence automatically:

| VM | Default Bridge | Default Static IP |
|----|---------------|------------------|
| `pentest` | `br-pentest` | `<subnet>.<CID>` |
| `surf` | `br-surf` | `<subnet>.<CID>` |
| `comms` | `br-comms` | `<subnet>.<CID>` |
| `dev` | `br-dev` | `<subnet>.<CID>` |
| `tor` | `br-tor` | `<subnet>.<CID>` |

Each VM configures this IP on its main TAP interface via systemd-networkd, with the router (`<subnet>.253`) as gateway and DNS server. `shard pentest lan forward` targets this address.

### Transfer VM Cross-Bridge Wiring

The Transfer VM (`microvm-transfer`, CID 212) has **multiple TAP interfaces**, one per profile bridge, task slot and file-capable infra VM, for direct L2 access during encrypted file transfers:

```
Transfer VM (192.168.108.10 on br-transfer)
├── mv-xfer      (-> br-transfer, home)
├── mv-xfer-pent (-> br-pentest)
├── mv-xfer-surf (-> br-surf)
├── mv-xfer-comm (-> br-comms)
├── mv-xfer-dev  (-> br-dev)
├── mv-xfer-task1..N (-> br-taskN)
├── mv-xfer-usb  (-> br-usb)
└── mv-xfer-inbox  (-> br-inbox)
```

`br-transfer` also carries the router's own NIC for this subnet (`mv-router-xfer`, `192.168.108.253`); that TAP belongs to the router VM, not the Transfer VM.

**Opting a profile out.** Every discovered profile gets a TAP unless its `meta.nix` says otherwise:

```nix
# profiles/<name>/meta.nix
transferAccess = false;   # no transfer VM interface on this bridge, no transfers in or out
```

Both sides read the same flag in Hydrix `vm/microvm/infra/builtin.nix`: the transfer VM's meta (host-side TAP to bridge wiring) and its relay module (the VM's own interfaces). The tor template sets it. Use it for any VM that should only be reachable through the router, then `rebuild` and `shard -bR files`.

Per-bridge IPs: the Transfer VM gets `.2` on each bridge (e.g. `192.168.103.2` on `br-surf`). It communicates directly over these TAPs, bypassing router forwarding rules, and does not forward between them (`ip_forward = 0`, forward chain drops everything), so it is not a path between VM networks. While it runs, though, it can reach every VM whose bridge it sits on.

---

### Host Network Gate (`microvm-gate` & `hydrix isolate`)

Hydrix builds **one host NixOS boot entry per generation** — there are no `lockdown`, `administrative`, or `fallback` specialisations. Host internet egress is controlled instead by starting or stopping a dedicated, rootless middle-layer firewall VM (`microvm-gate`, CID 218):

```
Host (192.168.99.1/24, gw & DNS 192.168.99.253)
   ↕  br-host (192.168.99.0/24 — host + gate ONLY; router is NOT attached)
microvm-gate (CID 218 — STOPPED at boot)
   ├── mv-gate-in  (192.168.99.253/24)
   └── mv-gate-out (192.168.100.2/24, gw 192.168.100.253)
   ↕  br-mgmt (192.168.100.0/24 — gate + router ONLY; host has NO IP here)
router / router-stable (192.168.100.253/24) → WAN
```

- **Isolated by default at boot:** `microvm-gate` is never autostarted. While it is stopped, `br-host` has no gateway attached, so no L2 or L3 path exists between the host and the router (`ping` returns `Destination Host Unreachable`). Stopping the VM also flushes the host's neighbor/ARP entry on `br-host`.
- **Live toggle without switching generations or running host networking scripts:**

```bash
hydrix isolate status   # Show ISOLATED vs ONLINE + live gate state
hydrix isolate off      # Start microvm-gate (prompts y/N; -y to skip)
hydrix isolate on       # Stop microvm-gate (isolates host in ~1s; VMs unaffected)
hydrix isolate toggle   # Flip state
hydrix-net-online       # Silent check (exit 0 when online, 1 when isolated)
```

- **Rootless host-side, zero-privilege guest-side:**
  - Runs as unprivileged QEMU (`microvm:kvm`) with `microvm.storeOnDisk = true` (self-contained read-only `squashfs`) and `microvm.shares = []` — **no host-root `virtiofsd` helper process is spawned at all**.
  - Inside the guest: `security.sudo.enable = false`, `security.wrappers = {}` (zero SUID binaries), locked root (`hashedPassword = "!"`), no interactive getty, `nix.enable = false`, zero userspace proxy/DNS parsers.
  - Pure in-kernel `nftables` (`table inet gate`): `input: DROP`, `forward: DROP` except `mv-gate-in -> mv-gate-out` from exact source `192.168.99.1` (anti-spoofing), TCP MSS clamping, masquerade to `192.168.100.2`, and kernel-level DNS DNAT (`192.168.99.253:53` → `192.168.100.253:53` UDP/TCP).
  - Read-only vsock `STATUS` responder on port `14504` running under `DynamicUser = true` with `CapabilityBoundingSet = ""`, `RestrictAddressFamilies = ["AF_VSOCK"]`, and full systemd sandboxing.
- **Tied host network daemons:** `tailscaled` (when enabled via `hydrix.services.tailscale.enable = true`) is manual-start and carries `partOf = ["microvm@microvm-gate.service"]`, so `hydrix isolate on` tears down Tailscale automatically.
- **VMs are completely unaffected** when `hydrix isolate` toggles: profile and infra VMs route directly through the router VM on their own bridges.

### Standalone Break-Glass Recovery (`hydrix breakglass`)

Emergency recovery is a **standalone, minimal TTY-only NixOS system** (`breakglass-<machine>`) completely decoupled from the main host build. It is built once and never evaluated or rebuilt during normal `rebuild` runs — cutting host rebuild eval time roughly in half.

**What it includes:**
- Minimal recovery TTY environment: `git`, `vim`, `helix`, `tmux`, `zellij`, `NetworkManager` (`nmcli`, `nmtui`), `sops`, `age`, disk/LUKS tools (`cryptsetup`, `btrfs-progs`, `parted`, `gptfdisk`, `dosfstools`, `e2fsprogs`), `curl`, `rsync`, `pciutils`, `usbutils`, plus `rebuild`, `shard`, and `hydrix breakglass`.
- Direct WiFi (`NetworkManager` enabled, VFIO disabled), unblocked USB storage, no Hyprland/SDDM/Plymouth/libvirt/microVMs, Intel `xe` driver excluded from break-glass initrd (clean console framebuffer), default NixOS LTS kernel (`pkgs.linuxPackages`), and `memoryWipe` (`init_on_free=1`) preserved.
- Customizations: add packages via `hydrix.breakglass.extraPackages` or create an optional `~/hydrix-config/modules/breakglass.nix` (auto-imported into `breakglass-<machine>` when present) to override kernel, packages, or console settings.

**Bootloader slots & GC roots:**
- Installed into `/boot/hydrix-breakglass/{current,prev}/` (`bzImage`, `initrd`, `entry.cfg`) and pinned via `/nix/var/nix/gcroots/hydrix-breakglass/{current,prev}` so garbage collection never removes them.
- GRUB loads them via static `source` lines in `extraEntries` (never regenerated by normal `rebuild`); Limine UKI bootloaders are supported via `/boot/EFI/Linux/hydrix-breakglass-{current,prev}.efi`.
- `hydrix-boot-verified.service` records each successful normal host boot to `/var/lib/hydrix/last-verified-boot.json`.

**Commands:**

```bash
hydrix breakglass status    # Show booted kernel, installed current/prev slots, timestamps
hydrix breakglass update    # Build breakglass-<machine> (via supply if isolated), rotate current -> prev
hydrix breakglass confirm   # Drop prev slot once the new entry has been verified
hydrix breakglass gc        # Prune stale break-glass GC roots
```

**Drift notification:** every `rebuild` runs `hydrix breakglass --check-drift`, which compares the `nixpkgs` revision in `flake.lock` against the `nixpkgs` revision baked into the installed break-glass entry (ignoring kernel version differences since break-glass stays on LTS). When `nixpkgs` moves, `rebuild` prints a one-line reminder to run `hydrix breakglass update` after verifying your reboot.

### Supply VM (Isolated-Host Builds)

The Supply VM enables nix package builds while the host is isolated (`microvm-gate` stopped). It fetches dependencies through the router VM and writes build outputs directly to the host's `/nix/store`.

**Architecture:**

```
Host (Isolated: gate stopped)       Supply VM                     Router VM

 /nix/store (R/O)       <-virtiofs->     /nix/store       --vsock-->    WiFi (WAN)
 nix-daemon: STOPPED     (mounted)      (host store, R/W) internet


                            nix build outputs
```

**Setup** in your `machines/<serial>.nix`:

```nix
hydrix.supply.enable = true;      # Enables Supply VM support
```

The Supply VM (`microvm-supply`, CID 210) is automatically declared by the framework - no manual VM declaration needed.

**Commands:**

```bash
# Full workflow (build target, then switch to host)
shard supply build surf      # Build microVM in supply
shard supply build host          # Build host config (skips supply if all inputs cached)

# Build AND apply host config
shard supply switch

# Fetch a target's sources and dependencies; stops the supply VM again (while it runs the host
# nix-daemon is down). Several in a row: shard supply start first, then stop when done
shard supply fetch pentest

# Manual control
shard supply start       # Start supply (stops host nix-daemon)
shard supply shell       # Attach to supply console
shard supply status      # Check supply state
shard supply stop        # Stop supply (restarts host nix-daemon)
```

**Named targets:**

| Target | Resolves To | Purpose |
|--------|-------------|---------|
| `surf` | `microvm-surf-<serial>` (this machine, resolved from vm-registry.json) | Surf VM |
| `pentest` | `microvm-pentest-<serial>` | Pentest VM |
| `dev` | `microvm-dev-<serial>` | Dev VM |
| `comms` | `microvm-comms-<serial>` | Comms VM |
| `tor` | `microvm-tor-<serial>` | Tor VM |
| `task1` / `task2` / `task3` | `microvm-pentest-task<N>-<serial>` | Task pentest slots |
| `router` | `microvm-router-<serial>` | Router VM |
| `gate` | `microvm-gate` | Rootless host network gate VM |
| `supply` | `microvm-supply` | Supply VM itself (shared, not per-machine) |
| `host` | Host system | Host NixOS configuration |
| `.#path` | Raw flake path | e.g., `.#nixosConfigurations.microvm-dev-<serial>` |

`<serial>` is your current machine's hardware serial - you never type it yourself, these
targets resolve it automatically. See
[§ VM Naming and Machine Identity](#vm-naming-and-machine-identity).

**How it works** for a VM on the host store (`supply`, `supply-profile`, `supply-infra`,
`router-stable`, `gate`, any VM without `storeTier`). A VM with `storeTier` is built by its
tier supply VM instead, and the host supply VM only fetches for its host part: see
[Store Tiers](#store-tiers).

1. **Start**: Host nix-daemon stops, `/nix/store` remounted R/W
2. **Build**: Supply evaluates flake from `/mnt/hydrix` (your config)
3. **Fetch**: Dependencies fetched via router VM (has internet)
4. **Build**: Compilation happens in Supply with virtiofs store access, every build in Nix's
   sandbox (see below)
5. **Stop**: Outputs written to host's `/nix/store`, Supply stops
6. **Switch**: Host nix-daemon restarts, host builds instant (all deps cached)

**The host target** (`rebuild` while isolated, `shard supply build host`, `shard supply
switch`) is evaluated and built on the host; the supply VM only wakes up when upstream packages
are actually missing:

1. **Evaluate**: the host evaluates its toplevel `.drv` while its nix-daemon still runs
   (pure evaluation by default so Nix's flake eval cache works; `--impure` is only added
   when `rebuild -t <tag>` sets `HYDRIX_BUILD_TAG`).
2. **Local-cache fast path (`host_drv_needs_supply`)**: a dry-run checks the missing
   derivations. When every missing derivation is pure local NixOS/Home-Manager assembly
   (no FODs, no uncached upstream packages), the host skips stopping `nix-daemon` and skips
   booting `microvm-supply` completely, building directly offline (`nix build <drv>^* --offline`)
   and saving about 20 to 30 s per rebuild.
3. **Fetch (only when upstream paths are missing)**: the supply VM starts and gets
   `FETCHDRV <drv>`, fetching substitutes and building only fixed-output source derivations.
4. **Build**: the supply VM stops, the host builds the rest offline (`nix build <drv>^*`).
5. **Switch**: `nixos-rebuild switch --no-reexec --store-path <toplevel>`, no re-evaluation.

The host builds because the supply VM's sandbox setup pays for every input path over virtiofs:
a derivation with a system closure as input costs about 3s more there than on the host.
Fallbacks: a host evaluation that fails offline (a source not fetched yet) leaves evaluation to
the supply VM, which gets any `-t <tag>` on an `ENV` line after `BUILD` and replies
`DONE <toplevel>`; a failed `FETCHDRV` (or a supply VM without it) builds everything in the
supply. VM targets keep the flow above: they are small, and tier systems build in their tier
supply VMs.

**Sandboxed builds.** The supply VM holds the host's `/nix/store` and `/nix/var/nix`
read-write, so root inside it would reach the host. Every build therefore runs in Nix's
sandbox (`sandbox = true`, `sandbox-fallback = false`): only its declared inputs, no network
except fixed-output fetches, no view of `/mnt/hydrix` or of other builds. Only root is a
trusted Nix user, so nothing can request `--option sandbox false`. The host builds with the
same settings, so anything that builds on the host builds in the supply VM.

**Supply shell access:**

```bash
shard supply shell

# Inside supply shell:
nix flake metadata                        # Check flake inputs
nix build .#microvm-surf-<serial>     # Manual build (use your machine's serial)
exit                                       # Return to host
```

**Supply status:**

```bash
shard supply status

# Output:
# Supply state: running
# Process ID: 12345
# Target: surf
# Progress: fetching...
```

**Recovery if supply crashes:**

```bash
# Manual recovery if supply is stuck
shard stop microvm-supply  # This also restores host nix-daemon

# If store is still rw after supply crash
sudo mount -o remount,ro,bind /nix/store
sudo systemctl start nix-daemon
```

---

### Infra VM Persistence Model

Infra VMs (router, router-stable, supply, transfer, git, gate, inbox, usb, vault) are
**ephemeral by default** - same pattern as the `tor` profile VM. Nothing is special about
how this works: no volume is declared for a given path, so it lives on microvm.nix's default
tmpfs root and is wiped on every restart. Data that legitimately needs to survive is either an
explicit, documented exception, or lives on the host (delivered via a virtiofs share) rather
than inside the VM at all.

| VM | Persistent state | Why |
|---|---|---|
| router / router-stable | None - `/var/lib` is fully ephemeral | NetworkManager connections, dnsmasq leases, and VPN pin state all reset to declared config on every restart. This also means `shard purge` is no longer required after WiFi credential changes - a plain restart now gives the same clean state. |
| gate | None - `storeOnDisk = true` (`squashfs`), `shares = []`, zero volumes | Pure in-kernel nftables firewall/NAT/DNS-DNAT gate between `br-host` and `br-mgmt`. Zero host-root `virtiofsd` helpers, zero writable disks, started and stopped on demand via `hydrix isolate off\|on`. |
| supply | `/root/.cache/nix` (8GB, eval cache) | The only intentional exception. The supply VM doesn't keep its own nix store at all - it mounts the host's real `/nix/store` R/W via virtiofs and writes straight into it, so nothing built here is ever at risk of being lost. This one volume is pure performance (avoids 2+ min cold eval per supply start) with zero security/secrets sensitivity. |
| transfer | None, and no volumes at all | A relay only: transfers stream through it and nothing is written. `shard transfer` starts it and stops it after every transfer, so it starts clean every time. |
| git | None by default | SSH keys re-derive fresh from host secrets every boot (no need to persist) - push/pull works with no persistent state at all. `hydrix.git.gh.enable` (default `false`) opts into the `gh` CLI plus a small `/var/lib/git/gh-config` volume for its OAuth token, for users who'd rather authenticate with gh than manage an SSH deploy key. |
| inbox, usb, vault | None | Inbox data (inbox) and the KeepassXC database (vault) already live on the host via virtiofs, not inside the VM - the VM itself holds nothing that needs to survive a restart. |

The shared base (`vm/microvm/infra/microvm-infra-base.nix`) declares no volumes at all - each
infra VM's own module is responsible for declaring only the specific, intentional exceptions
listed above.

---

### VM Types

**MicroVM** (Recommended):
- Uses QEMU with virtiofs for shared /nix/store
- Display via waypipe over vsock

**Libvirt** (Alternative):
- Traditional qcow2 images
- Good for encrypted VMs and known, traditional workflows

---

## Security Model

### Router VM Trust Boundary

The router VM is **untrusted infrastructure** it handles WiFi and NAT but has no privileged access to anything on the host or in other VMs. Its security properties:

| Property | Detail |
|----------|--------|
| SSH | Disabled (`services.openssh.enable = false`) |
| Console access | vsock (CID 200) + unix socket, host-only, not reachable from any VM or LAN |
| Default firewall policy | `input: DROP`, `forward: DROP` |
| What VMs can reach on the router | DNS (53), DHCP (67), ICMP (rate-limited)  |
| WAN side (WiFi/ethernet) | No new inbound connections; only DHCP replies for the router's own lease and replies to connections the router made |
| Source addresses | Each LAN interface only accepts its own subnet as source (anti-spoofing); isolation and VPN routing both rely on it |
| Firewall load order | `router-firewall` runs before `network-pre.target`, so no interface is up without rules; a reload atomically replaces only `table inet router` |
| Autologin | Safe, getty console is local-only, no network auth surface exists |

The `router.hashedPassword` option exists only to lock down vsock console access from the host side (e.g., shared-host scenarios). It is not a network security control, VMs cannot reach the router console regardless.

### Router Console

```bash
shard -c router            # serial console (router-stable: shard -c router-stable)
```

| | |
|---|---|
| User | `hydrix.router.username`, default: your main `hydrix.username` |
| Login | Automatic on the console (getty autologin) |
| Password | `hydrix.router.hashedPassword` if set, otherwise the literal `router` |
| Root | `sudo` without a password (the user is in `wheel`, `wheelNeedsPassword = false`) |

Use `sudo` for anything privileged: `sudo systemctl restart router-firewall`, `sudo nft list ruleset`. A plain `systemctl restart ...` asks polkit for the user's password instead, which is `router` unless you set one. `vpn-assign` re-runs itself under `sudo`.

Useful checks from the console:

```bash
vpn-assign status                                    # assignments, tunnels, per-network tables
ip rule                                              # 10: to <LAN> main, 20: DNAT replies, <octet>: per network
sudo nft list table inet router                      # firewall, lan_access set, vpn_dns map
sudo nft list table ip hydrix-lan                    # port forwards (shard pentest lan, lanControl.forwards)
systemctl status router-firewall vpn-policy-init router-nic-check router-lan-forwards
```

To set a real password: `mkpasswd -m sha-512`, then `hydrix.router.hashedPassword = "<hash>";` in the machine config, `rebuild`.

### VM-to-VM Isolation

Each VM subnet is isolated from all others at the router's `forward` chain. A compromised surf VM cannot reach the pentest or dev VM's subnet, and vice versa. Because each router LAN interface drops packets whose source is outside its own subnet, a VM also cannot pose as another network to get past these rules or to pick another network's VPN exit.

```
pentest  -> surf:  BLOCKED
pentest  -> comms:   BLOCKED
surf   -> dev:     BLOCKED
any VM   -> WAN:     ALLOWED  (via NAT through router, per-network route, see Mullvad VPN)
```

Exceptions are explicit: `hydrix.router.microvm.firewall.sharedSubnets` (subnets open to all), `firewall.allowedAccessTo` (scoped IP/port pairs), and connections redirected by a DNAT rule on the router itself (`ct status dnat`, e.g. `router-lan-control` port forwards), which only root on the router can create.

The transfer VM (`microvm-transfer`) bypasses this intentionally by connecting directly to bridges via dedicated TAP interfaces on every profile bridge whose `meta.nix` does not set `transferAccess = false`, and every task slot bridge. Keys for encrypted file transfer travel exclusively over vsock, never over bridge networks, and the transfer VM never holds one.

### Uplink LAN Access (`shard pentest lan`)

VM networks cannot reach the physical LAN the router's uplink is on (the home, hotel or office network): the router drops traffic from a VM network to private addresses (`10/8`, `172.16/12`, `192.168/16`, `169.254/16`, `100.64/10`) leaving through the uplink. Tunnels and the internet are unaffected, and the host's management network is always allowed (captive portals, local printers in administrative mode).

Access is granted per network at runtime from the host, through `router-lan-control` on the router (vsock 14516). Names are vm-registry keys:

```bash
shard pentest lan enable pentest            # pentest's network may reach the uplink LAN
shard pentest lan disable pentest           # isolate it again
shard pentest lan forward add 8080 pentest  # uplink TCP 8080 -> pentest VM (<subnet>.<CID>):8080
shard pentest lan forward remove 8080 pentest
shard pentest lan status
```

- Grants are a firewall set (`lan_access`); `enable` also adds a policy rule so a tunnelled network's LAN traffic bypasses its tunnel. Grants survive a firewall reload (`router-lan-control.service` re-applies them), not a router restart.
- Forwards are DNAT rules in the router's own `ip hydrix-lan` table. Replies to any connection the router DNATed are routed back via the main table, so forwards also work for VPN-routed VMs and without LAN access.
- Standing forwards (e.g. a media server for a TV on the LAN) are declared in the router config instead, and applied the same way once the uplink is up:

  ```nix
  # infra/router/default.nix
  hydrix.router.lanControl.forwards = [ { cid = 107; port = 8096; } ];
  ```

### Host Isolation

The host has no L3 presence on `br-mgmt` or any VM bridge. All VM bridges exist as pure L2 plumbing:
- No IPv4 addresses on `br-mgmt` or any VM bridge — ever
- IPv6 link-local auto-assignment is disabled on all bridges (`br-host`, `br-mgmt`, and every VM bridge) via sysctl (`net.ipv6.conf.<br>.disable_ipv6`)
- The host never routes: `net.ipv4.ip_forward = 0`. libvirt's `default` network (`virbr0`) is isolated (no `<forward>`), so libvirt never switches forwarding back on; standalone libvirt VMs attach to router-served bridges (`hydrix.libvirt.defaultBridge`, `hydrix libvirt windows --bridge`) and get internet from the router

Host internet egress instead uses a **separate, dedicated bridge (`br-host`, `192.168.99.0/24`)** that is never attached to the router VM or any profile VM:

| Bridge | Host IP | Attached VMs | Reachable from Host |
|--------|---------|--------------|---------------------|
| `br-host` | `192.168.99.1/24` (gw/DNS `.99.253`) | `microvm-gate` only (stopped at boot) | Dead end until `hydrix isolate off` |
| `br-mgmt` | no address | `router` (`.100.253`), `microvm-gate` (`.100.2`) | Never directly |
| `br-shared` & all VM bridges | no address | Profile / infra VMs + router | Never directly |

When `microvm-gate` is **stopped** (default at boot, or after `hydrix isolate on`):
- No gateway exists on `br-host` — host has no L2/L3 path to the router or internet
- Host builds happen via `microvm-supply` (or directly offline when all upstream packages are already cached)
- Git push/pull happens via `microvm-git`, which mounts repos from the host
- All host↔VM management uses `vhost-vsock`, independent of bridge networking

When `microvm-gate` is **running** (`hydrix isolate off`):
- `microvm-gate` forwards strictly `br-host` (`192.168.99.1`) → `br-mgmt` (`192.168.100.2` masqueraded → router `192.168.100.253`) and DNATs DNS queries (`192.168.99.253:53` → `192.168.100.253:53`) in kernel `nftables`
- Runs rootless on the host (unprivileged QEMU `microvm:kvm`, `storeOnDisk = true` squashfs, zero `virtiofsd`) and privilege-free inside the guest (no `sudo`, no SUID wrappers, no getty, no `nix`, no userspace proxies)
- All VM isolation properties remain unchanged; VMs still cannot reach the host on any bridge
- `hydrix isolate on` stops `microvm-gate` (~1 s), flushes the host's ARP neighbor cache on `br-host`, and stops `tailscaled` via `partOf`

**Host firewall** (`host/networking.nix`): `table inet hydrix-vm-isolation` drops every new connection
arriving on a bridge (`br-host` and `br-mgmt` included) in an input chain at `priority filter - 1`, ahead of the
NixOS firewall. A port opened there (`allowedTCPPorts`, a service's `openFirewall`) therefore never
reaches any bridge: neither `gate` nor the router nor any VM can initiate a connection or ping the host. Only replies (`ct state established,related`) to connections the host initiated pass on `br-host`.

**SSH** is off everywhere by default (`shared/core/nix.nix`: `services.openssh.enable = mkDefault false`):
host, profile VMs, task VMs and infra VMs. Enable it where it is wanted, in `modules/host.nix`, a machine
config, or a profile's `default.nix`. To keep the host's sshd off until asked for and reachable over one interface only:

```nix
services.openssh = { enable = lib.mkOverride 900 true; openFirewall = false; };
systemd.services.sshd.wantedBy = lib.mkForce [];   # installed, started by hand: systemctl start sshd
networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ 22 ];
```

`hydrix.libvirt.enable` opens no ports either (Looking Glass's 9999 only with
`virtualisation.enableLookingGlass`); remote libvirt, VNC or RDP access needs its own firewall rule.

### Memory Wipe (`hydrix.memoryWipe`)

On by default for hosts (`host/memory-wipe.nix`), against reading RAM after power-off (cold boot):

- `init_on_free=1` on both the main host and the standalone break-glass entry: the kernel zeroes each page it frees, so memory of stopped services and VMs is gone once released.
- `ram-wipe.service`, at the very end of shutdown and reboot (after `final.target`, before `systemd-poweroff`/`-reboot`): drops the page cache, turns zram off, then fills free memory with zeroes through a tmpfs capped at `MemAvailable` minus `marginMiB` (512). Power-off takes longer, roughly in proportion to free RAM; the unit gives up after 120 s.

Not covered: kernel memory, the wipe's own pages, and the root dm-crypt key, which stays loaded until power is cut. `hydrix.memoryWipe.enable = false;` turns both parts off.

### WiFi Credentials and the Nix Store

All VMs share the host's `/nix/store` read-only via virtiofs, so anything baked into a VM's closure is readable by every VM, including a compromised surf or pentest VM. WiFi credentials are therefore never part of a build: they live sops-encrypted in `secrets/wifi.yaml` and are delivered only to the router VM at boot via virtiofs. There is no Nix option for declaring networks (`hydrix.router.wifi.networks` was removed). See [Secrets Management](#secrets-management) for setup, and [WiFi Credential Management](#wifi-credential-management-hydrix-wifi) for the `hydrix wifi` workflow.

---

## Installation

Every install goes through `hydrix-install`, packaged in this flake. It installs on a
declarative BTRFS disk (disko), optionally inside LUKS, and leaves an isolated host that
boots without network and still evaluates and builds offline.

### Running the installer

```bash
# Over SSH, to any Linux or NixOS target (live USB of any distro, an existing OS, a NixOS ISO);
# builds on the machine you run it from
nix run github:borttappat/Hydrix#install -- remote root@<target-ip>

# On the target itself, booted from a NixOS live ISO
sudo nix run github:borttappat/Hydrix#install -- local

# Read-only hardware and disk report (local, or a target over SSH)
nix run github:borttappat/Hydrix#install -- probe [root@<target-ip>]
```

Add `--extra-experimental-features "nix-command flakes"` after `nix` on a system without
flakes. Options: `--config <path-or-url>` (an existing hydrix-config, see
[Installer Modes](#installer-modes)); for `remote`, `--port`, `-i <key>`, `--build-on
local|remote|auto` (default `local`, which keeps the target's RAM free) and `--no-reboot`;
for `local`, `--no-resume` (an interrupted local install otherwise resumes at its last
finished phase).

### Installer Modes

| Mode | When | Asks for |
|---|---|---|
| **fresh** | no existing hydrix-config given | everything below; the repo is created from the skeleton |
| **add** | `--config` given, this machine's board ID is not in it | login password, WiFi, disk; the repo's own settings stay as they are |
| **use-existing** | `--config` given, the board ID is already in it (a reinstall) | disk only; the password hash comes back from `secrets/passwords.yaml` when present |

The board ID is the hardware serial (`mb-...`), confirmed at the start; it names
`machines/<serial>.nix` and every per-machine VM.

### A fresh install

**Questions**, in order:

1. The machine ID (Enter accepts the detected serial).
2. Config source: fresh, or an existing hydrix-config (path or git URL).
3. Username and login password.
4. WiFi for the router VM: the detected network, another one, or none (add networks after
   boot with `hydrix wifi`).
5. Locale: a preset, or timezone, locale and keymaps by hand.
6. Optional infra VMs, one question each, default yes: transfer (encrypted transfers between
   VMs), git (git push and pull for an isolated host), inbox (a host inbox for those
   transfers, only offered with transfer), usb, vault (offline KeePassXC). The core
   infra VMs are always there. Change it later in `layers/hosts.nix`.
7. Profile VMs, one question each, default yes: surf, comms, dev, tor, pentest (with
   its task slots). Each one picked is copied into `profiles/<name>/`; `hydrix profile new` adds
   more later.
8. Hydrix source: `github:borttappat/Hydrix` by default, or any flake URL (a fork, a branch,
   a local `path:`).
9. Disk and layout: `full-disk-luks` (default), `full-disk-plain`, or a dual-boot layout
   next to an existing EFI partition.

**Phase 1, nothing touched yet.** The installer writes the skeleton from
`templates/user-config` into a temporary repo (`flake.nix`, `layers/`, the picked profiles),
fills in its placeholders, turns on the chosen infra VMs in `layers/hosts.nix` (and
`hydrix.passwords.backend = "vm"` with the vault), writes
`machines/<serial>.nix` and `machines/<serial>-hardware.nix` (the hardware scan plus the
VFIO, platform and disko settings), and evaluates the flake. A config that does not
evaluate stops the install here.

**Phase 2, deployment.** disko partitions and formats; `nixos-anywhere` (remote) or a phased
`nixos-install` (local) installs the system. Then:

- your password hash goes into `/etc/shadow` and, encrypted, `secrets/passwords.yaml`
- secrets: the [master key](#secrets-management) is created behind a passphrase and
  activated, `secrets/.sops.yaml` names it as the only recipient, the WiFi network goes into
  `secrets/wifi.yaml`, and with git chosen it offers an SSH deploy key
  (`secrets/github.yaml`; add its public key on GitHub)
- the router is built on its store tier (its host part in the host store, its system in the
  infra tier store), so first boot starts it; router-stable, supply and gate are built on the
  host store, plus the [break-glass](#standalone-break-glass-recovery-hydrix-breakglass) entry
- the flake inputs are fetched into the store, so the isolated host evaluates offline
- everything is committed as the first commit of `~/hydrix-config`

`system.stateVersion` is the target's NixOS release as probed (see
[§ System State Version](#system-state-version)).

### First boot

The host boots isolated: one boot entry, no route out until `hydrix isolate off`.
`hydrix-firstboot-vms` puts the prebuilt router in place (`shard tier-adopt`, no network
needed) before any autostart, so the router starts with the WiFi networks from
`secrets/wifi.yaml`. router-stable is the fallback only: it starts when the router has no
build or does not start, and it carries no secrets. Then, as needed:

```bash
shard -bs surf                # profile VMs, built on demand
shard -b transfer vault              # the optional infra VMs you chose
shard git ensure                      # clone modules/repos.nix entries through the git VM
```

### Adding a Machine to an Existing Config

Run the installer on the new machine with your repo:

```bash
nix run github:borttappat/Hydrix#install -- remote root@<new-machine> --config <git-url-or-path>
```

It finds no `machines/<serial>.nix` for this board and enters **add** mode: it asks for the
login password, WiFi and disk, generates the two machine files, and leaves everything else
in the repo (modules, profiles, infra, tasks) untouched. Secrets need nothing per machine:
every secret is encrypted to the repo's master key, so the installer offers to unlock
`secrets/master-age-key.age` with its passphrase. Skipped, run `hydrix secrets unlock`
after first boot; until then VMs start without secrets.

Reinstalling a machine already in the repo is the same command (**use-existing**): it keeps
`machines/<serial>.nix`, regenerates `<serial>-hardware.nix` while keeping hand-added
kernel modules and hardware blocks, and moves a machine installed without disko onto it.

### Migration from Existing NixOS

An existing system comes in as what it already is, a list of NixOS modules. Nothing has to
be rewritten, and its plain assignments win over Hydrix's defaults.

**`/etc/nixos/configuration.nix`** (no flake): copy the template's `flake.nix` and `layers/`
into a new repo, put the old files next to them and import them from a machine file:

```nix
# machines/<name>.nix
{
  imports = [../legacy/configuration.nix];  # imports its own hardware-configuration.nix
}
```

Copy `hardware-configuration.nix` to `machines/<name>-hardware.nix` as well (or import that
path from `configuration.nix`), so the break-glass entry boots with the same disks.

**An existing flake** (`nixosConfigurations.<name> = nixosSystem { modules = [...]; }`): keep
the repo, add the `hydrix` input, and hand the same modules to
[`mkFlake`](#hydrixlibmkflake):

```nix
outputs = inputs:
  inputs.hydrix.lib.mkFlake {
    inherit inputs;
    hosts.<name> = {
      modules = [./configuration.nix ./home.nix];
      hardware = ./hardware-configuration.nix;
    };
  };
```

That repo is now the hydrix-config: `profiles/`, `infra/` and `tasks/` can be added to it
later, each one optional.

Settings an existing system often has that conflict with Hydrix:

- **A second display manager** (GDM, LightDM, ly, ...) next to Hydrix's SDDM: the
  build stops with an assertion naming it. Other desktops can stay as extra sessions (Plasma
  next to Hydrix's SDDM works).
- **Another boot loader** (systemd-boot, Limine) on a `hydrix.disko` install: an assertion,
  since break-glass and the installer's boot entries are GRUB entries. Without disko, the
  config's own loader wins over Hydrix's GRUB default.
- **NetworkManager on the host** with a router VM: Hydrix turns it off (the router VM owns
  the WiFi card); host networking is the bridges and gate.
- **Firewall rules on the VM bridges** and **a standalone home-manager for the same user**
  (Hydrix runs home-manager as a NixOS module): not detected, remove them.

`system.stateVersion` stays the existing system's.

### Generated Configuration Structure

```
~/hydrix-config/
├── flake.nix                 # one hydrix.lib.mkFlake call: inputs, module lists
├── machines/
│   ├── <serial>.nix          # this machine: router, VMs, graphical, secrets wiring
│   └── <serial>-hardware.nix # hardware scan + VFIO, platform, disko
├── modules/                  # shared by every machine (user.nix, common.nix, vms.nix,
│                             # repos.nix, hyprland.nix, graphical.nix, fish.nix, ...)
├── profiles/<name>/          # profile VMs: meta.nix (identity), default.nix, packages
├── infra/                    # settings on top of Hydrix's infra VMs (router, supply, vault)
├── tasks/default.nix         # task slots
├── vpn/mullvad.nix           # Exit-node boot routes (confs in secrets/exit-nodes.yaml)
├── fonts/, colorschemes/, quickshell/, wallpapers/
├── templates/profiles/_template/   # what hydrix profile new copies
├── custom/                   # your own modules (empty)
└── secrets/                  # sops: .sops.yaml, master-age-key.age, wifi.yaml,
                              # passwords.yaml, github.yaml (with git)
```

Every file is yours to edit; Hydrix never rewrites it. The template it comes from, and what
each file holds: Hydrix `templates/README.md`.

### Profile Customization

User profiles are layered ON TOP of Hydrix base profiles. You get all base functionality plus your customizations:

```nix
# profiles/pentest/default.nix
{ config, lib, pkgs, ... }:
{
  # Override colorscheme (base uses nvid)
  hydrix.colorscheme = "nord";

  # Add extra packages
  environment.systemPackages = with pkgs; [ gobuster ffuf ];

  # Target hosts and DNS are runtime settings, not Nix: see "Engagement network (engage)"
}
```

### Guest Kernel Hardening (`vm/microvm/vm-hardening.nix`)

Every profile and task VM gets Hydrix's `vm/microvm/vm-hardening.nix`, which hardens the stock nixpkgs
kernel without compiling anything (sysctls, boot parameters and a systemd unit, so a change
only rebuilds the runner):

| Setting | Effect |
|---|---|
| `hydrix.vmHardening.lockModules` (default `true`) | `kernel.modules_disabled=1` once boot finishes: no module loads afterwards, signed or not. Modules needed later go in `boot.kernelModules`; Docker's and Tailscale's are added automatically when the VM enables them |
| `kptr_restrict=2`, `dmesg_restrict=1`, `perf_event_paranoid=2` | Kernel pointers, the kernel log and perf events for root only |
| `unprivileged_bpf_disabled=1`, `bpf_jit_harden=2` | BPF for root only (permanently), JIT constant blinding |
| `yama.ptrace_scope=2`, `io_uring_disabled=2` | Only root attaches to processes; no io_uring. pentest and dev loosen both to 1 |
| `sysrq=0`, `dev.tty.ldisc_autoload=0`, `vm.unprivileged_userfaultfd=0`, `fs.protected_*`, `fs.suid_dumpable=0` | Smaller attack surface for an unprivileged guest user |
| `security.protectKernelImage` | No kexec, no hibernation |
| `slab_nomerge page_alloc.shuffle=1 vsyscall=none debugfs=off` | Boot parameters for features the stock kernel ships but leaves off |

`init_on_free=1` (zero each page as it is freed) is not in the list: it zeroes all guest RAM at
boot, about 12 s for an 8 GB VM, measured with everything else equal. The stock kernel already zeroes
on allocation, so no allocation sees old data either way; what `init_on_free` adds is that freed
secrets do not linger in RAM. A profile that wants that adds `boot.kernelParams = [ "init_on_free=1" ];`
(the tor template does).

Sysctls apply on a live switch (`shard -r`), boot parameters and the module lock on the next
boot (`shard -R`). Values are `lib.mkDefault`, so a profile loosens one with a plain
assignment. A tool failing with "Operation not permitted" on a module needs that module in the
profile's `boot.kernelModules` (pentest lists its VPN, pivoting and USB WiFi drivers). Most of
this is reversible by root inside the VM; only `modules_disabled`, `kexec_load_disabled` and
`unprivileged_bpf_disabled=1` are one-way until reboot.

### Trimmed Guest Kernel (opt-in, per tier)

VMs only see virtio devices, so they can run a kernel without bluetooth, wifi, USB peripheral,
sound and vendor GPU drivers, with signed modules only and kernel lockdown
(`hydrix.vmKernel.hardened`). It compiles locally (not in any binary cache, about an hour per
kernel update), so it is off by default and only worth it with a binary cache shared between
machines. It is set per tier, never per VM: `enable = true` in `modules/tier-kernels.nix` makes
`mkFlake` add that file's `profile` settings to every profile VM and task slot, so they all
share one kernel. Keep a hardware class (`wireless`,
`usbPeripherals`, ...) in the tier kernel if any VM of the tier owns that hardware.

### Flake Location Detection

Hydrix auto-detects your config with this priority:
1. `$HYDRIX_FLAKE_DIR` environment variable
2. `~/hydrix-config/` (user mode - imports from GitHub)
3. `~/Hydrix/` (developer mode - local clone)

### `hydrix.lib.mkFlake`

A hydrix-config's `flake.nix` is one `mkFlake` call. It finds the config's hosts and VMs,
builds the VM registry, the routers, gate, the supply VMs and break-glass recovery, and
returns `nixosConfigurations`. Every directory is optional:

| Directory | Read as |
|---|---|
| `layers/<name>.nix` | settings for a group of systems ([§ Layers](#layers)) |
| `machines/<name>.nix` | one host each (`<name>-hardware.nix` beside it goes into its break-glass entry) |
| `profiles/<name>/` | a profile VM per host, when it has a `meta.nix` |
| `infra/<name>/` | settings for a Hydrix infra VM, or a custom infra VM with its own `meta.nix` |
| `tasks/default.nix` | task slots |
| `colorschemes/`, `vpn/mullvad.nix` | colorschemes, router VPN settings |
| `modules/common.nix`, `modules/repos.nix`, `modules/tier-kernels.nix`, `modules/breakglass.nix` | picked up where Hydrix needs them outside the layers and `sharedModules`/`hostModules` (routers, supply VMs, the git VM, tier kernels, break-glass); `layers/base.nix` replaces `modules/common.nix` there |

```nix
outputs = inputs:
  inputs.hydrix.lib.mkFlake {
    inherit inputs;
    sharedModules = [./modules/user.nix ./modules/common.nix];  # hosts and profile/task VMs
    hostModules = [./modules/host.nix ./modules/vms.nix];        # hosts only
  };
```

| Argument | Default | Purpose |
|---|---|---|
| `inputs` | required | the flake's inputs; needs `hydrix`. `nixpkgs`, `nixpkgs-unstable` (`pkgs.unstable`) and `home-manager` default to Hydrix's pins and are optional overrides (`hydrix.inputs.<name>.follows = "<name>"`); `nixpkgs-<tier>`, `disko`, `sops-nix`, `nix-index-database` and `stylix` are picked up when present |
| `root` | the flake's own source | where the directories above are read from |
| `hosts.<name>` | `{}` | hosts declared here instead of in `machines/`: `modules` (list), `hardware` (path, optional). A name in both places is an error |
| `hostUsername` | the first host's `hydrix.username` | the user every VM and supply runs for |
| `system` | `"x86_64-linux"` | |
| `sharedModules`, `hostModules` | `[]` | modules for hosts and profile/task VMs, and for hosts only (the layers do the same from files) |
| `extraInputs`, `extraSpecialArgs` | `{}` | more inputs and special args for hosts and VMs |
| `standaloneNetworks` | `[]` | router-served networks for libvirt VMs (`br-libvirt`) |
| `routerNameFor`, `extraRouterConfigs`, `threadRouterPersistence` | | swap or add router roles (a corp router) |
| `extraOutputs` | `{}` | merged over the result |

#### Layers

Four optional files in `layers/` hold settings for a group of systems, so a setting is written
once for every system it belongs to. Each is an ordinary NixOS module: options, packages, and
`imports` of your own modules.

| File | Reaches |
|---|---|
| `layers/base.nix` | every system: hosts, profile and task VMs, infra VMs, routers, supply VMs, gate, break-glass |
| `layers/common.nix` | hosts and profile/task VMs (the systems you use: shell, fonts, editor) |
| `layers/hosts.nix` | every host |
| `layers/guests.nix` | every profile and task VM |

A machine (`machines/<name>.nix`) or profile (`profiles/<name>/`) sets what only it needs.
Layers set values with `lib.mkDefault`, machine and profile files with a plain assignment,
which wins. Keep `base.nix` to what every system needs (time zone, locale, console keymap,
Nix settings): its packages land in the routers, the supply VMs and break-glass too. Two layers
setting the same option to different values is an evaluation error; lists such as
`environment.systemPackages` merge. `hydrix diff` shows each setting with the file it comes from.

Host and VM names follow the hosts: profile and task VMs are `microvm-<profile>-<host>`, the
routers `microvm-router-<host>` and `microvm-router-stable-<host>`, break-glass
`breakglass-<host>` (see [§ VM Naming and Machine Identity](#vm-naming-and-machine-identity)).
`hydrix.lib.mkHost { modules = [...]; }` alone gives a Hydrix host without any of that
(no VMs, no registry, no router).

### Library Functions

| Function | Purpose |
|----------|---------|
| `hydrix.lib.mkFlake` | A whole config: hosts, VMs, routers, supply VMs, break-glass (above) |
| `hydrix.lib.mkHost` | Create single-entry host configuration |
| `hydrix.lib.mkBreakglass` | Create standalone TTY break-glass recovery configuration (`breakglass-<machine>`) |
| `hydrix.lib.mkMicroVM` | Create MicroVM configuration |
| `hydrix.lib.mkMicrovmRouter` | Create MicroVM router (main, tunable) |
| `hydrix.lib.mkMicrovmRouterStable` | Create stable fallback router (manual "break glass", never auto-starts) |
| `hydrix.lib.mkMicrovmGate` | Create rootless host network gate VM (`microvm-gate`, CID 218) |
| `hydrix.lib.mkMicrovmSupply` | Create supply VM for isolated-host builds |

### Checks

`nix flake check` in Hydrix evaluates (never builds) these, from `checks/`:

| Check | What it covers |
|---|---|
| `template` | the skeleton as the installer fills it in (`machines/installer.nix` and `installer-hardware.nix` with sample values, disko off): host, surf VM, router; it fails on a layer placeholder the installer does not fill |
| `minimal` | an existing system through `mkFlake`'s `hosts` only: no directories, systemd-boot, no disko input |
| `layers` | each `layers/<name>.nix` reaches the systems it is for, and only those |
| `forked` | a config's `local/<component>/` replaces Hydrix's component |
| `binds` | the template sets no old-style bind list, and no two default binds share keys |

The checks use Hydrix's own `flake.lock`; a config that overrides `nixpkgs` or `nixpkgs-unstable`
in its own `flake.nix` can differ from it.

---

## Configuration

All configuration is done through `hydrix.*` options in your machine config file (`machines/<hostname>.nix`).

### Identity & User

```nix
{
  hydrix = {
    username = "user";
    hostname = "hydrix";
    colorscheme = "hydrix";

    user = {
      hashedPassword = null;         # mkpasswd -m sha-512 (null = prompt on first login)
      sshPublicKeys = [];            # SSH authorized_keys
      extraGroups = [];              # Additional groups beyond defaults
    };

  };
}
```

### System State Version

Every machine config declares a plain, native `system.stateVersion` (not under `hydrix.*` -
this is standard NixOS, not a Hydrix option):

```nix
# machines/<serial>.nix
system.stateVersion = "25.05";
```

This is detected **once**, automatically, and is never meant to change afterward - per the
[NixOS manual](https://nixos.org/manual/nixos/stable/options.html#opt-system.stateVersion),
bumping it can silently change defaults for stateful services, so it should always reflect
when this specific machine was originally installed, not whatever release it happens to be
running today.

- **fresh and add installs**: `hydrix-install` probes the target's running NixOS release
  (the live ISO's), and falls back to `26.05` on a target that is not NixOS.
- **use-existing (reinstall)**: `machines/<serial>.nix` is kept, so its value stays.
- **An existing system brought in** ([§ Migration](#migration-from-existing-nixos)) keeps
  the value its own configuration already declares.
- It is never derived from the currently pinned nixpkgs: that would defeat the purpose (a machine installed years ago on an older release must keep
  its original value even after `nix flake update` moves the whole fleet forward).

**Every profile VM and task VM belonging to a machine inherits that machine's
`system.stateVersion` automatically** - each VM's build gets it injected directly in
`flake.nix` (`{ system.stateVersion = machineConfigs.<name>.config.system.stateVersion; }`),
the same way each VM inherits its own per-machine identity (see
[§ VM Naming and Machine Identity](#vm-naming-and-machine-identity)). You never set
`system.stateVersion` per-VM, and a second machine with a different value only ever affects
its own VMs. Infra VMs (router-stable, supply, transfer, git, inbox, usb, vault)
don't participate in this at all - they're ephemeral (see
[§ Infra VM Persistence Model](#infra-vm-persistence-model)), so there's no stateful service
config to protect from drifting.

### Locale and Timezone

Locale is standard NixOS, configure it once in `layers/base.nix` and it applies to the host and all VMs automatically:

```nix
# layers/base.nix
time.timeZone                 = "America/New_York";
i18n.defaultLocale            = "en_US.UTF-8";
i18n.extraLocaleSettings      = { LC_ALL = "en_US.UTF-8"; };
console.keyMap                = "us";
services.xserver.xkb.layout  = "us";
services.xserver.xkb.variant = "";
```

The installer detects and populates these from your current system during a fresh install. When cloning an existing `hydrix-config` repo to new hardware, they are already set.

### Default Applications

```nix
{
  hydrix = {
    terminal = "alacritty";
    shell = "fish";                  # fish, bash, or zsh
    browser = "firefox";
    editor = "hx";                   # DEFAULT: hx where Helix is installed, vim elsewhere
    fileManager = "ranger";
    imageViewer = "feh";
    mediaPlayer = "mpv";
    pdfViewer = "zathura";
  };
}
```

### Hardware

```nix
{
  hydrix.hardware = {
    vfio = {
      enable = true;                 # Enable VFIO for PCI passthrough
      pciIds = [ "8086:a840" ];      # PCI vendor:device IDs to bind to vfio-pci
      wifiPciAddress = "00:14.3";    # PCI address of WiFi card for passthrough
      blacklistedModules = [ "iwlwifi" ]; # the card's host driver (installer detects it)
    };

    grub.gfxmodeEfi = "1920x1200";  # GRUB EFI graphics mode
  };
}
```

Hydrix ships no CPU or vendor modules. `nixos-generate-config` (the installer runs it) sets
microcode and the KVM module; everything else belongs to your hardware and goes in your own
config, imported by the machine file: GPU video drivers (`hardware.graphics.extraPackages`,
e.g. `intel-media-driver`), laptop tools such as `services.asusd.enable` and `asusctl`,
power profiles and battery charge thresholds (`charge_control_end_threshold` under
`/sys/class/power_supply/BAT*`). VFIO turns the IOMMU on itself (`intel_iommu=on iommu=pt`;
AMD's is on by default) and loads vfio-pci in the initrd, so it claims the `pciIds` devices
before their drivers load.

Intel integrated graphics (i915/xe) keep freed GPU buffer pages in a TTM pool, up to half
of RAM, and `MemAvailable` never counts them: on a busy Hyprland/waypipe desktop several
GB can sit there as "used". Cap it in the machine config, e.g. at 512MB (4KB pages), and
check with `sudo cat /sys/kernel/debug/ttm/page_pool | tail -n 1`:

```nix
boot.kernelParams = ["ttm.page_pool_size=131072"];
```

### Webcam Passthrough

Passes a USB webcam exclusively to a profile VM. Find your webcam's IDs with `lsusb`:

```
Bus 003 Device 002: ID 3277:0059 Shinetech ASUS FHD webcam
                       ^^^^:^^^^
                       vid  pid
```

```nix
# machines/<serial>.nix
hydrix.webcamPassthrough = {
  enable        = true;
  vendorId      = "3277";
  productId     = "0059";
  targetProfile = "comms";  # default - omit if using comms VM
};
```

This sets a udev rule granting `kvm` group ownership of the device node and injects QEMU USB passthrough args into the target VM via `microvmHost.profileOverrides`. Since profile VMs are per-machine (see [§ VM Naming and Machine Identity](#vm-naming-and-machine-identity)), `profileOverrides` applies only to *this* machine's build of the target VM - a second machine's VID/PID never leaks into another machine's comms VM.

**The passthrough is exclusive.** The webcam is unavailable on the host while the VM is running. To temporarily restore host access:

```bash
shard stop comms   # host reclaims webcam
shard start comms  # webcam returns to VM
```

After enabling, rebuild the host (applies udev rule), then rebuild the VM:

```bash
rebuild
shard rebuild comms
```

### Router

```nix
{
  hydrix.router = {
    type = "microvm";               # "microvm", "libvirt", or "none"
    autostart = true;

    # WiFi networks are not declared here: they live in secrets/wifi.yaml,
    # managed with hydrix wifi (see "WiFi Credential Management" below).

    # VPN exit nodes: boot routes only, the confs are in secrets/exit-nodes.yaml
    vpn.mullvad = {
      enable = true;
      assign.surf = "se-sto-001";
    };

    # Libvirt router options (when type = "libvirt")
    libvirt.wan = {
      mode = "auto";                # "auto", "pci-passthrough", "macvtap", "none"
      device = null;                # Auto-detect, or specify PCI address / interface name
      preferWireless = true;
    };
  };
}
```

### Host Clock

The host has no NTP of its own while isolated (`microvm-gate` stopped), and a dead CMOS battery resets the
hardware clock (RTC) to the firmware's default date, years off. `host/clock.nix` covers both:

- **Router time** (`hydrix.clock.fromRouter.enable`, on with the microvm router):
  `hydrix-clock-sync.timer` asks the router every 5 minutes (router-stats-server `TIME`,
  vsock 14506, which replies `{"epoch":N,"synced":bool}`). The router starts with the host's
  clock, so only a reply it marks synchronized (its timesyncd has set it) counts. The reply is
  untrusted VM output: it is refused before the last known time, more than three years ahead
  of it, or more than five minutes back. An accepted time is set when it differs by more than
  two seconds, written to the RTC and saved in `/var/lib/hydrix-clock/last-good`. When the
  host's own NTP is synchronized (`hydrix isolate off` or break-glass recovery) the host saves its own time and
  leaves the clock alone.
- **Boot floor** (`hydrix.clock.floor.enable`): at boot and whenever an RTC registers (a late
  `acpi-tad` sets the clock once more), the clock moves forward to the newest of timesyncd's
  saved time, `last-good` and the nixpkgs commit the system was built from. It never moves
  back. timesyncd's saved time alone is not enough: offline it saves whatever the clock reads.

`hydrix-clock status` shows the clock, the floor and the router's reply; `journalctl -u
hydrix-clock-sync -u hydrix-clock-floor` lists every change.

### WiFi Credential Management (hydrix wifi)

`hydrix wifi` manages WiFi networks stored sops-encrypted in `secrets/wifi.yaml`. It communicates with the router VM over vsock port 14506. See [Secrets Management](#secrets-management) for the sops setup; `hydrix wifi` creates `secrets/wifi.yaml` on its first save.

#### How it works

The router VM's NetworkManager keeps its connections in `/var/lib/NetworkManager/system-connections/`. At boot, `hydrix-wifi-from-sops` writes every network from `secrets/wifi.yaml` there as a root-only keyfile (delivered via virtiofs, never through the Nix store; a password is never a command argument). A network whose SSID has a backslash, a semicolon, a control character or a space at either end is skipped; add it with `nmcli` in the router console. Networks added at runtime with `nmcli` or `hydrix wifi add` land in the same directory.

The router reverts to its baseline on every boot: its `/var/lib` is ephemeral (tmpfs root, see [Infra VM Persistence Model](#infra-vm-persistence-model)), so runtime-added networks only last until the next restart unless they are saved to `secrets/wifi.yaml`. `hydrix wifi add`/`pull` do that. `hydrix.router.persistence.enable` keeps `/var/lib/NetworkManager` on a small volume instead; leave it off unless a router must keep state of its own.

`hydrix wifi` (POLL command over vsock) diffs the router's connections against `secrets/wifi.yaml`. POLL and ALL carry no passwords, since bars and widgets poll them; only `PSKS` hands out the router's saved passwords, and only `hydrix wifi pull`/`add` ask for it. Passwords move through pipes, never a command's arguments (`/proc/<pid>/cmdline` is readable by every process). The router reports per profile whether it ever connected (NetworkManager's `timestamps` file); profiles left by failed attempts are not counted. The bar's WiFi pill shows **+N** when the router has N connected networks that are not saved. This is your signal to run `hydrix wifi pull`.

#### Commands

```bash
hydrix wifi                    # status + pending count (break-glass: wifi-sync captures the connection)
hydrix wifi add SSID           # Push network to router NM and save to secrets/wifi.yaml (asks for the password)
hydrix wifi pull               # Save all connected router networks to secrets/wifi.yaml
hydrix wifi list               # Show saved networks
hydrix wifi remove SSID        # Remove from secrets/wifi.yaml and from router NM
shard router wifi connect SSID # Connect the router only (asks for the password), until it restarts
shard router wifi              # What the router is connected to, and what it knows
```

**Normal mode** applies when the router VM is reachable via vsock (standard host operation, regardless of whether the host is isolated).

**Break-glass mode** applies when the router VM is not running (standalone break-glass recovery with direct host WiFi). `wifi-sync` (break-glass has no `hydrix` command) reads the current connection from the host's `nmcli` and saves it to `secrets/wifi.yaml`.

No rebuild is needed to apply a change on the running router: `hydrix wifi add` pushes the network to the router's live NM over vsock immediately. The saved file reaches the router on its next boot after a host `rebuild` (the host decrypts `secrets/wifi.yaml` from its own build).

#### Wiring (machine config)

The installer does this when WiFi credentials are given during installation. Otherwise, after the first `hydrix wifi` save:

```nix
hydrix.secrets = {
  enable = true;
  wifiSecretsFile = ../secrets/wifi.yaml;
};

hydrix.microvmHost.vms = {
  "microvm-router-<serial>" = { autostart = true; secrets = [ "wifi" ]; };
};
```

#### Migrating an old modules/wifi.nix

Older configs declared networks in `modules/wifi.nix` (`hydrix.router.wifi.networks`), which put them in the Nix store. That option no longer exists, and setting it fails evaluation with a message saying so. To migrate:

```bash
hydrix secrets migrate wifi    # reads modules/wifi.nix, encrypts to secrets/wifi.yaml
git add secrets/wifi.yaml
```

Then add the wiring above, delete `modules/wifi.nix` and its `./modules/wifi.nix` imports in `flake.nix`, `rebuild`, and `shard -bR router`.

### Networking

Built-in bridges (`br-host`, `br-mgmt`, `br-pentest`, `br-comms`, `br-surf`, `br-dev`, `br-supply`, `br-tor`, `br-transfer`) are created automatically, no configuration needed for the default set.

To add a custom bridge beyond the built-in set, use `extraNetworks`. Each entry creates a host bridge (`br-<name>`), TAP attachment rules, and a DHCP subnet in the router VM. Declare it once; it is injected into both the host and router VM configs automatically.

```nix
{
  hydrix.networking.extraNetworks = [
    {
      name      = "office";          # creates br-office
      subnet    = "192.168.109";     # /24 prefix, .253 becomes the router gateway
      routerTap = "mv-router-offi";  # router-side TAP name (max 15 chars)
    }
  ];
}
```

Profile and infra VMs that declare `routerTap` in their `meta.nix` are wired into `extraNetworks` automatically by the flake - you only need to set `extraNetworks` manually for bridges not tied to a profile or infra VM.

Every router LAN needs its own subnet: the third octet also sets the router's NIC MAC on that bridge (see [§ Router NIC table](#router-nic-table-vmmicrovminfrarouter-nicsnix)), and a duplicate fails the build.

Advanced networking options (rarely needed):

```nix
{
  hydrix.networking = {
    hostIp   = "192.168.100.1";    # DEFAULT: host IP on br-mgmt
    routerIp = "192.168.100.253";  # DEFAULT: router VM IP on br-mgmt
  };
}
```

### MicroVM Host

```nix
{
  hydrix.microvmHost = {
    enable = true;

    # Per-VM settings, by VM name: each name resolves to this machine's VM (serial
    # included), so a shared module (modules/vms.nix) can set them for every machine and a
    # machine config overrides with a plain assignment. Only declare what you change:
    # every VM is enabled by default without an entry.
    byName = {
      surf.autostart = false;
      dev.repos = { hydrix-config = "rw"; };
      pentest.encryption = true;
      router.secrets = [ "wifi" ];
    };
  };

  hydrix.supply.enable = true;      # Supply VM for lockdown mode builds
}
```

`byName` keys are the registry names (`surf`, `dev`, `router`, `git`, `pentest-task1`,
...); an unknown one is a build error that lists the valid names. The full-name form
`hydrix.microvmHost.vms."microvm-dev-<serial>"` sets the same options and still works.

`hydrix.microvmHost.vmNames` also exists (`.router`/`.routerStable` only) but it's internal
wiring the flake sets for you - it's how the router's per-machine name gets threaded into
the host module, not a user customization surface. There's no equivalent for profile/task
VM names: those are always `microvm-<profile>-<serial>` and are never user-renameable, since
that fixed pattern is exactly what lets the short-form CLI (`shard start surf`) resolve
them.

#### Coupled vs Decoupled VMs

`rebuild` builds the host only. Every VM is **decoupled** by default: excluded from
`config.microvm.vms` and built with `shard -b <name>`, which builds the runner and relinks
`/var/lib/microvms/<name>/current` (the image `microvm@<name>` boots). `rebuild -a` also
runs `shard -b` on every infra VM that has been built on the machine before, and every
`rebuild` lists running VMs whose `current` differs from the image they booted. Nothing is
restarted automatically. A fresh install builds or links every enabled infra VM, coupled VM and
autostart VM once (`hydrix-firstboot-vms`; the list is `hydrix.microvmHost.firstbootVms`). The
installer prebuilds that same list while the live system is online (router, router-stable and
supply required, the rest best-effort), so a lockdown first boot only links them from the store,
and autostart goes through `hydrix-microvm-autostart-<name>`. A VM that shuts itself down (`poweroff`, and also
`reboot`, since QEMU runs with `-no-reboot`) stays off; only a crash restarts it automatically
(`microvm@` runs with `Restart=on-failure`). Restart a VM with `shard -R <vm>`. `shard -S`/`-R` first ask the VM's
windows to close and wait up to 5 seconds: Hyprland 0.55 can crash tearing down a client that is
cut off with live surfaces (Firefox), and windows that close themselves tear down in order. Both the built runner
(`current`) and the one a running VM booted from (`booted`) are garbage-collection roots
(`/nix/var/nix/gcroots/microvm/`), so a rebuild plus a GC never deletes a running VM's runner.

A **coupled** VM is placed in `config.microvm.vms`: the host build includes its runner and
activation relinks its `current`. Each VM's class (infra, profile, or task) is populated
automatically by the consuming flake into `hydrix.microvmHost.vmClasses`, do not set this
manually.

```nix
# Per VM, in a machine config: overrides the default either direction.
hydrix.microvmHost.byName.dev.coupled = true;

# Repo-wide, in the user flake: couples ALL profile/task VMs at once.
# A per-VM `coupled` override above still wins over this either way.
hydrix.microvmHost.coupleProfiles = true;
```

### Elastic CPU/RAM (`hydrix.vmElastic`)

Profile VMs aim for a balance: full power the moment they need it, and on the host only
the memory they actually use. Three parts do this.

**Memory, in the guest (`hydrix.microvm.memoryReclaim`, on by default).** A VM keeps all
of its `mem` at all times, so it never waits for memory. `hydrix-memory-reclaim` returns
what it doesn't use:

- Every `intervalSec` (30) it reclaims `percent` (50) of the cold file cache through the
  root cgroup's `memory.reclaim`. Cache in use stays on the active list and is kept.
- Free page reporting (`free-page-reporting=on` on the balloon device) hands free guest
  memory to QEMU, which releases it on the host. The guest reports blocks from
  `reportingOrder` (5, 128KB) up; the kernel default (2MB) left much freed memory behind.
- Freed program memory comes back fragmented (more so with `page_alloc.shuffle`), in
  pieces too small to report. When more than `compactMinMb` (256) sits in such pieces, it
  compacts guest memory, at most every `compactIntervalSec` (300), or after
  `compactRetrySec` (60) when one pass left too much behind. Logged as
  `compacted: <before>MB -> <after>MB ...` in `journalctl -u hydrix-memory-reclaim`.

Memory handed back to a guest costs the host nothing until the guest touches it again. A
VM's QEMU process on the host therefore tracks its real working set within a minute or
two. `memoryReclaim.enable = false` in a profile turns this off.

**CPU, on the host (`vm-elastic-<vm>`).** A daemon per profile VM sets a cgroup
`CPUQuota` on the VM's unit: ceiling (`vcpu * 100`) while its workspace is active or it
is busy, `cpuLowFloorPct` while a window is open but idle, `cpuFloorPct` with no windows.
There is no vCPU hotplug under the `"microvm"` machine type; a quota is fluid and the
guest never sees its vCPU count change.

**Host pressure (`hydrix.vmElastic.hostPressure`, on by default).** If the VMs together
outgrow the host (host `MemAvailable` under `lowPct`, 10% of RAM), every daemon balloons
its VM down to the guest's real usage plus `memHeadroomHighMb` (768), so cache and slack
go first. The VM on the active workspace keeps its size, and a VM that runs short grows
1GB at a time. Above `highPct` (20%) the VMs get their whole `mem` back. Idle otherwise.

`hydrix.vmElastic.shrinkMemory = true` (or per VM, `vms.<name>.shrinkMemory`) brings back
the older mode: the daemon balloons idle VMs down to `memLowFloorMb`/`memFloorMb` itself.
Use it for a VM with `memoryReclaim` off. The subsections below on the balloon, `rammb`,
`availmb` and workspace-hold describe that path, which host pressure also uses.

How the balloon path works:

- **Size**: the daemon sends QMP `balloon` and reads the real size back with
  `query-balloon` (microvm.nix's `microvm-balloon` prints the last event it caught, and
  `0` when none came, which stalled the daemon on a stale size).
- **Descent**: gradual steps toward the floor while the guest has headroom (`cur_mem -
  rammb` above `memHeadroomHighMb`), each step stopping where the guest would keep less
  than `memHeadroomHighMb` available, so it settles just above its real need instead of
  overshooting into the emergency branch.
- **Relief**: `availmb` under `memAvailableMinMb`, headroom under `memHeadroomLowMb`, or
  `kswapd` busy while `availmb` is low grows the VM back (to its ceiling, 1GB at a time
  under host pressure). Every relief logs its trigger: `relieve (<reason>)`.

Every profile VM is enabled automatically, with `memCeilingMb`/`cpuCeilingPct` and the
four floor values all derived from that profile's own `meta.nix` (`mem`, `vcpu`,
`memLowFloorMb`, `memFloorMb`, `cpuLowFloorPct`, `cpuFloorPct`) - a profile author sets
these once, no per-machine boilerplate required. To override a specific field for just one
machine, plain-assign it directly - it wins over the profile's `meta.nix`-derived default:

```nix
# machines/<serial>.nix
hydrix.vmElastic.vms.tor.cpuLowFloorPct = 100;
hydrix.vmElastic.vms.tor.shrinkMemory = true;  # balloon this VM (memoryReclaim off there)
hydrix.vmElastic.vms.tor.memFloorMb = 2048;     # shrinkMemory only
hydrix.vmElastic.hostPressure.lowPct = 15;          # shrink VMs earlier under host pressure
hydrix.vmElastic.vms.dev.enable = false;  # opt this VM out of elastic management entirely
```

Watch it with `journalctl -u 'vm-elastic-*' -g 'pressure|mem ->|relieve|cpu ->'`.

`unitName`/`cid`/`titlePrefix`/`workspace` are structural (derived from the profile name,
machine serial, and the profile's own `meta.nix`) and are not meant to be overridden.
Deliberately separate from `hydrix.microvmHost.balloonTrim`: that's a coarse periodic
timer (fixed percentage of declared ceiling, no window-awareness, no CPU management)
meant as a lightweight safety net for VMs that don't opt into this daemon - both
manipulate the same balloon device, so don't enable both for the same VM.

`cpuLowFloorPct` is a raw percent-of-one-core value, not a percent of the VM's own
ceiling - a flat `60` across every profile meant very different things depending on vCPU
count (30% of ceiling on a 2-vCPU VM, 15% on a 4-vCPU one), leaving high-vCPU profiles
with a much deeper hole to climb out of on a fresh app launch. Set it per profile as
roughly half of `cpuCeilingPct` (`vcpu * 100 / 2`) instead of copying a fixed number
across profiles with different vCPU counts.

#### Set ceilings generously - an idle VM doesn't pay for headroom it isn't using

`mem`/`vcpu` are the ceiling this daemon deflates *from*, not a resource pool the guest
occupies just by having it declared. It's tempting to set them conservatively to "save
resources," but that reasoning doesn't hold once a VM is under real elastic management:

- An unused vCPU costs essentially nothing on the host - KVM's `KVM_RUN` loop for a vCPU
  thread with no guest work simply blocks, it doesn't spin or consume cycles. Declaring
  `vcpu = 8` instead of `vcpu = 2` doesn't mean the VM now uses 4x the CPU at rest; the
  elastic daemon still throttles it down to `cpuFloorPct` once idle regardless of how high
  the ceiling is, and a genuinely idle vCPU above that floor just sits parked.
- `CPUQuota` is a ceiling, not a reservation - raising it doesn't take cycles away from
  anything else on the host unless the VM is actually, simultaneously using them. Verified
  live: doubling a profile's `vcpu` (2 -> 4) measurably improved how quickly real
  workloads (e.g. a browser cold-starting) felt responsive once ceiling was granted, with
  no change to idle-time host CPU.
- The same logic applies to `mem`: a VM's host cost follows what the guest uses (it
  returns the rest, see above), not what it was given.

In short: a generous ceiling only costs something once the VM is genuinely working hard
enough to use it - which is exactly when you want it available. Prefer erring high on
`vcpu` (and `mem`, within what the host physically has) over trying to guess a "just
enough" number per profile.

#### Workspace-hold: why reactive usage-based scaling isn't enough on its own

The daemon's high/low-band logic only reacts to *measured* CPU/RAM usage - which means it
only notices a fresh app launch once that app is already running and already consuming
resources under a throttled quota. Measured live: a browser cold-started on a fully
deflated VM spent its first several seconds capped at the low floor before the daemon's
own poll caught up and restored ceiling, even at a fast poll interval - a real, repeatable
"first launch is slow" experience, not a one-off.

Switching to a VM's assigned Hyprland workspace is a far earlier and cheaper signal of
intent to use it than any usage measurement can be - it happens *before* an app is even
launched. `hydrix.vmElastic.vms.<name>.workspace` (populated automatically from that
profile's `meta.nix`) is checked every poll: while it's the currently active workspace,
resources are held at ceiling unconditionally, regardless of window count or measured
usage. Stepping away from the workspace releases it back to the normal idle-absolute/
low-band behavior immediately - there is no extra debounce for leaving, only for
entering.

This is why "the VM shows high CPU while I'm actively looking at its workspace" is
expected, not a bug - that's the ceiling being held on purpose for exactly as long as
you're there. For memory the hold only matters with `shrinkMemory`, and under host
pressure the active VM keeps its size rather than growing to its ceiling.

#### The `set_cpu` stale-quota bug (fixed, worth understanding if this class of bug resurfaces)

`systemctl set-property --runtime` persists across the *daemon's own* restarts, not just
VM restarts - the cgroup's `CPUQuota` is a property of the VM's systemd unit, entirely
independent of the daemon process's lifecycle. The daemon's own `cur_cpu` tracking
variable, however, starts from an assumption (the declared ceiling) on every fresh daemon
start, never a real read of the actual unit's current `CPUQuota`.

Combined with an optimization that only issued the `systemctl set-property` call when
`target != cur_cpu`, this produced a real, confirmed bug: if a previous daemon
incarnation left the real quota throttled, a fresh daemon's very first `set_cpu ceiling`
call (during the boot-hold phase) would silently no-op against its own stale internal
assumption - the real quota never got corrected until some *other* target value happened
to differ from that assumption, which could go an entire session without happening.
Confirmed live: `cur_cpu` tracked "200" (ceiling) from daemon startup while the real
`CPUQuota` stayed at a leftover throttled value through dozens of poll ticks, including
several where measured guest CPU crossed 90%+ and should have forced ceiling.

Fixed by always re-issuing the `systemctl set-property` call unconditionally - the same
approach `set_mem` already used for the equivalent problem on the RAM side (see its own
code comment: re-issuing is "the only way to detect drift"). The call is cheap; the
correctness cost of skipping it isn't worth the savings.

#### Poll interval and reaction latency

`pollIntervalSec` (default `2`, was `10`) directly bounds how long a fresh spike in
usage can run under a throttled quota before the daemon notices and restores ceiling -
there's no debounce on the way up, only on the way down. `lowDebounceTicks` (default
`15`, was `3`) scales inversely so the real-world *descent* debounce stays the same
(`15 * 2s = 30s`, matching the original `3 * 10s`) - only the high-usage reaction time
got faster, idle-descent behavior is unchanged. Combined with workspace-hold above, this
means a fresh app launch is now backstopped two ways: ceiling is already held if you just
switched to the workspace, and even without that, any real spike is caught within ~2s
instead of ~10s.

#### `rammb`: what it measures, and why it reads lower than htop

`vm-metrics.c`'s `rammb` field - the number both the elastic daemon and the bar's VRAM
pill read - is `Active(anon) + Inactive(anon) + Shmem` from `/proc/meminfo`: process
heap/stack and shared memory pages. It deliberately excludes page cache and buffers.

This choice is load-bearing, not cosmetic. `MemTotal` is fixed for the life of the guest;
`virtio_balloon` only ever removes pages, which lowers `MemAvailable`. Any metric of the
form `MemTotal - MemAvailable` therefore rises every time the balloon deflates, with no
change in real usage - the denominator is constant while the numerator mechanically
tracks physical memory pressure the daemon itself is causing. Feeding that into a
ceiling/floor controller creates a closed loop: shrink -> metric rises -> controller
relieves back to ceiling -> shrink again.

`Active(anon) + Inactive(anon) + Shmem` has no such coupling: these pages are pinned
(would need to be swapped or killed to reclaim), so their size doesn't move just because
the balloon changed how much total memory exists. This is what makes `rammb` usable as
the daemon's headroom signal (`cur_mem - rammb`).

Because it excludes cache/buffers, `rammb` will consistently read lower than `htop`'s
"used" line - virtiofs/Nix-store reads and journal data don't count toward it. This is
the intended definition: "how much memory can safely be reclaimed right now," not "how
much memory has this VM touched." The bar and the elastic daemon both use this definition
on purpose.

The legacy `ram=` percentage field (`(MemTotal - MemAvailable) * 100 / MemTotal`) is
still emitted for display compatibility but has the same denominator problem described
above - `vm-elastic` never uses it for a decision, only `rammb`.

#### `availmb`: the hard safety floor `rammb` can't provide

`rammb` (`Active(anon) + Inactive(anon) + Shmem`) excludes anything that isn't pinned
anonymous or shared memory - which also means it excludes kernel slab and actively-mapped
binaries/libraries (`Active(file)`). A guest can be genuinely low on usable memory from
those categories while `rammb` reports no change at all.

`vm-metrics.c` also emits `availmb`, raw `MemAvailable` from `/proc/meminfo` in MB - the
kernel's own reclaim-aware estimate of how much memory a new allocation could get without
swapping. `vm-elastic` checks this as a second, independent condition alongside the
existing `kswapd`-in-`top` check: if `availmb` drops below `memAvailableMinMb` (default
512), the daemon immediately relieves (to ceiling, or 1GB at a time under host pressure).
A `kswapd` sighting counts only while `availmb` is also under `memHeadroomHighMb`: every
step down makes the guest drop cache, so `kswapd` shows up on guests with gigabytes
available, and treating that as distress snapped VMs back to their ceiling after each step.

This check is deliberately *not* used as the primary descent signal the way `rammb` is.
`MemAvailable` has the same mechanical coupling to the balloon that made `MemTotal -
MemAvailable` unusable as a continuous signal (it necessarily drops on every deflation,
independent of real usage) - using it continuously would reintroduce the original
sawtooth. Restricting it to a one-shot hard floor, checked the same way `kswapd` already
is, gets the benefit (catching real pressure `rammb` structurally can't see) without the
downside (no continuous feedback loop to destabilize).

VMs running a `vm-metrics` build from before this field existed simply don't have this
check: `availmb_now` comes back empty, the condition is skipped, and the rest of the
daemon's logic runs unaffected.

### Graphical Configuration

```nix
{
  hydrix.graphical = {
    enable = true;
    standalone = false;              # true for libvirt VMs with own display
    colorscheme = "hydrix";
    wallpaper = "/path/to/wallpaper.jpg";
    polarity = "dark";

    # Font configuration (see "Font System")
    font = {
      family = "Iosevka";
      package = pkgs.iosevka-normal;
      size = 11;                      # Every size follows it
      relations.notifications = 0.8;  # Optional: one surface only
      overrides.alacritty = 10.5;     # Optional: a fixed size for one app
    };

    # UI dimensions
    ui = {
      gaps = 15;
      border = 2;
      barPadding = 2;
      cornerRadius = 2;              # Windows; panels use cornerRadius + border - 1

      # Drop shadows on windows (Hyprland), dashboard blocks, bar pills, the launcher
      # and notifications. Each keeps its own tuned baseline; strength scales them
      # all together.
      shadow = {
        enable = true;
        strength = 1.0;              # Multiplier on opacity and size
      };

      # Workspace labels (attrset mapping number to label)
      workspaceLabels = {
        "1" = "I"; "2" = "II"; "3" = "III"; "4" = "IV"; "5" = "V";
        "6" = "VI"; "7" = "VII"; "8" = "VIII"; "9" = "IX"; "10" = "X";
      };

      # Window opacity
      opacity = {
        active = 1.0;
        inactive = 1.0;
        overlay = 0.85;              # Unified opacity for terminals/overlays
        overlayOverrides = { alacritty = 0.95; };
        exclude = [ "Alacritty" "feh" "Feh" "firefox" "Firefox" "mpv" "vlc" ];
      };

      # Launcher dimensions
      launcher.width = 600;
      launcher.height = 400;

      # The menu behind hydrix-menu (every launcher and picker): QuickShell's. A menu
      # of your own (hydrix.quickshell.launcher.enable = false) takes `dmenu [--prompt P] [--lines N]
      # [--width W] [--password]` and `drun`/`run` (print the command, hydrix-menu starts it).
      # launcher.menu = "${myLauncher}/bin/my-launcher";

      # Notification sizes (see "Notifications" below)
      notifications = {
        width = 300;
        offset = 5;                  # Clearance past a tiled window's edge, both axes
        offsetCompensation = { x = 0; y = 0; };  # Per-machine fractional-scale fudge
        popups = true;               # false = panel only
        sound = null;                # e.g. "bell.wav"
        timeout = { low = 5; normal = 10; critical = 0; };  # Seconds, 0 = never
      };

      # Compositor animations
      compositor.animations = "modern"; # "none" or "modern"
    };

    # VM resource bar (inside VMs)
    vmBar = {
      enable = true;
      position = "bottom";
    };

    # DPI scaling
    scaling = {
      auto = true;
      applyOnLogin = true;
      referenceDpi = 96;
      standaloneScaleFactor = 1.0;
    };

    # Blue light filter
    bluelight = {
      enable = true;
      defaultTemp = 4500;
      minTemp = 2500;
      maxTemp = 6500;
      step = 200;                    # Temperature adjustment per keypress
      schedule = {
        dayTemp = 6500;
        nightTemp = 3500;
        dayStart = 7;
        nightStart = 20;
      };
    };

    # Lockscreen
    lockscreen = {
      idleTimeout = 600;             # Seconds before auto-lock (null to disable)
      font = "Iosevka";              # Default: font.family
      clockSize = 104;
      text = "PAPERS, PLEASE";
      wrongText = "AH AH AH! YOU DIDN'T SAY THE MAGIC WORD!!";
      blur = true;                   # Blur behind the lockscreen and SDDM
      brightness = 0.5;              # Screenshot brightness behind the lockscreen
      grace = 5;                     # Seconds in which any input unlocks
    };

    # Stylix opt-in (see "Stylix (Opt-in Theming)") -- only meaningful if your
    # flake supplies the `stylix` input at all; both default as shown here.
    stylix = {
      autoTheme = false;  # true: auto-theme apps Hydrix has no curated wiring for
      exclusive = false;  # hand GTK/zathura/alacritty/fish to Stylix too
    };
  };
}
```

### Graphical Package Tiers

`theming/graphical/packages.nix` and `theming/graphical/home.nix` install different sets of packages depending on the system type, controlled by two derived booleans:

```nix
isHost    = vmType == null || vmType == "host";
isMicrovm = !isHost && !graphical.standalone;
```

| Tier | Condition | What it gets |
|---|---|---|
| **microvm** | VM with `standalone = false` | Theming only: pywal, wpgtk, feh, imagemagick, pulseaudio |
| **standalone** | VM with `standalone = true` | Same theming base, plus the Hyprland stack if `hydrix.hyprland.enable = true` is also set |
| **host** | `vmType = "host"` | Adds: ddcutil (DDC/CI monitor control) |

**Why:** MicroVMs forward apps to the host via waypipe, they have no local window manager and no physical display. Standalone libvirt VMs run a full desktop via virt-manager and need the WM stack (Hyprland), but still have no physical backlight or lockscreen. Only the host needs those.

The `standalone` option on a VM config is the switch:

```nix
hydrix.graphical.standalone = true;   # libvirt VM with own display -> full WM tier (with hyprland.enable = true)
hydrix.graphical.standalone = false;  # microVM -> theming only, display forwarded via waypipe (default)
```

### Shared Modules

The `modules/` directory in your `hydrix-config` holds settings that apply to all machines. Each file is a NixOS module imported by every machine (and, where relevant, by VMs via `hostConfig`). Settings use `lib.mkDefault` so individual machine configs can override with plain assignment.

| File | What it controls | Populated by |
|------|-----------------|-------------|
| `user.nix` | Username, colorscheme, WM choice, shared services | Installer (fresh/add) |
| `common.nix` | Locale, timezone, keyboard layout, system packages | Installer (auto-detected) |
| `graphical.nix` | Opacity, bluelight filter, bar layout, lockscreen | User |
| `hyprland.nix` | Hyprland keybindings and per-machine rules | User |
| `fish.nix` | Shell abbreviations and functions | User |
| `alacritty.nix` | Terminal cursor shape, keyboard overrides | User |
| `notifications.nix` | Notification popup size, sound and timeouts | User |
| `ranger.nix` | File manager keybindings and rifle rules | User |
| `zathura.nix` | PDF viewer options | User |
| `starship.nix` | Full prompt configuration (TOML inlined as Nix string) | User |
| `vim.nix` | Editor configuration (vimrc inlined as Nix string) | User |
| `firefox.nix` | Host Firefox toggle and user-agent spoofing | User |
| `obsidian.nix` | Host Obsidian toggle and vault CSS theme deployment | User |
| `tor-hardening.nix` | Tor anonymity: bridges, Firefox hardening, no-swap enforcement | User |
| `repos.nix` | Git repos, declared once: host clones, git VM pushes, VM views | User |

`user.nix` and `common.nix` are the only two files the installer writes to. All other modules are copied from templates with sensible defaults and are edited manually by the user.

#### firefox.nix

```nix
# Install Firefox on the host (always enabled in VMs)
hydrix.graphical.firefox.hostEnable = lib.mkDefault false;

# User-agent preset (null = real Firefox UA):
#   "edge-windows", "chrome-windows", "chrome-mac", "safari-mac", "firefox-windows"
# hydrix.graphical.firefox.userAgent = lib.mkDefault "edge-windows";
```

Extensions are managed per VM profile. To add one, run inside the VM:
```bash
firefox-extension-add <slug>
# slug = last part of addons.mozilla.org/en-US/firefox/addon/<slug>/
```

Hydrix installs no extension on its own: `hydrix.graphical.firefox.extensions` is empty by
default, and whatever it lists is force-installed through Firefox policy. Its registry has
`ublock-origin`, `pywalfox` and `vimium-ff` (Hydrix themes the last two with wal colors) and
`wappalyzer`; the templates list the first three in every profile and add `wappalyzer` for
pentest. `firefox-extension-add <slug>` prints an entry for any other AMO extension. Entries in
`hydrix.graphical.firefox.extensionRegistry` add to Hydrix's; an entry under one of Hydrix's
names replaces that entry whole (give `id` and `url`). A listed name with no entry is skipped
with a warning.

Each registry entry (`firefox.extensionRegistry.<name>`) can optionally pin a
content hash instead of trusting AMO's "latest" URL live at runtime:

```nix
hydrix.graphical.firefox.extensionRegistry.ublock-origin = {
  id = "uBlock0@raymondhill.net";
  # versioned download URL, not the "latest" redirect (its content changes over time)
  url = "https://addons.mozilla.org/firefox/downloads/file/<id>/<slug>-<version>.xpi";
  hash = "sha256-...="; # nix store prefetch-file --hash-type sha256 <url>
};
```

When `hash` is set, the extension is fetched once at build time via
`pkgs.fetchurl` and hash-verified, instead of Firefox fetching `url`
live on every install. This is opt-in per extension: entries without a
`hash` keep the default live-fetch behavior, so users who don't need
reproducible/audited fetches don't have to do anything differently.

Deliberately `pkgs.fetchurl`, not `pkgs.fetchFirefoxAddon` - the latter
unpacks the `.xpi`, rewrites `manifest.json` (injects a legacy
`applications` key alongside `browser_specific_settings`) and re-zips, but
keeps the *original* `META-INF/manifest.mf`, which still lists the digest
of the pre-rewrite `manifest.json`. That mismatch makes Firefox reject the
install:
```
addons.xpi-utils  WARN  Add-on <id> is not correctly signed.
```
silently - no install, no visible error outside the Browser Console
(hamburger menu → More tools → Browser Console). `fetchurl` makes zero
content changes, so the pinned hash matches the exact bytes Mozilla signed.
Verify a fetch is safe by diffing it against a fresh download of the same
URL - it should be byte-identical.

#### obsidian.nix

```nix
# Install Obsidian on the host
hydrix.graphical.obsidian.hostEnable = lib.mkDefault false;

# Vaults to deploy the Hydrix CSS theme snippet to (paths relative to $HOME)
# hydrix.graphical.obsidian.vaultPaths = lib.mkDefault [ "notes" "hack_the_world" ];
```

The framework auto-generates a CSS snippet from the active colorscheme and font settings, deploying it to each vault's `.obsidian/snippets/` directory and enabling it via `appearance.json`.

#### repos.nix

Every repo is declared once, in `hydrix.repos` (options in Hydrix `shared/repos-options.nix`),
usually in `layers/hosts.nix`. The config repo itself (`hydrix-config`, at
`hydrix.paths.configDir`) is always declared. The git VM, which is not built per machine, gets
the entries the machines declare; a config with `modules/repos.nix` gives it that file instead,
as before. The git boundary:

| Who | Does | From |
|---|---|---|
| Host | Holds every clone, makes every commit | `hydrix.repos.entries`, `shard git ensure` |
| Git VM (git) | Only holder of the GitHub key; clone, push, pull, fetch, status | entries with `push = true` |
| Other VMs | Edit working trees, cannot commit | `microvmHost.vms.<vm>.repos` in the machine config |

```nix
# layers/hosts.nix
hydrix.repos = {
  owner = "youruser";            # default url github.com/<owner>/<name>, sshUrl to match
  entries = {                    # hydrix-config is declared by Hydrix
    # path defaults to ~/<name>
    notes = { description = "Personal notes"; };
    site = { url = "https://github.com/youruser/site.git"; path = "/home/youruser/www"; };
    vault = { clone = false; };  # no remote yet: shared and pushable, not cloned
    scratch = { push = false; }; # host clone only
  };
};

# machines/<serial>.nix
hydrix.secrets.githubSecretsFile = ../secrets/github.yaml;   # key goes to the git VM only

# layers/hosts.nix (shared by every machine)
hydrix.microvmHost.byName.dev.repos = { hydrix-config = "rw"; };  # or "ro"
```

- **Host** (`host/repos.nix`): holds clones and commits, but no GitHub credential in any boot
  mode. Each entry's directory is created at activation if missing (the git VM's shares need a
  source when it starts). `shard git ensure` (run it yourself after install or after declaring a repo;
  starting the git VM asks for sudo) asks the git VM to clone every `clone = true` entry whose
  path is empty (`shard git clone <name>`), starting and stopping the VM around it. Existing
  clones are never pulled or overwritten. This works in lockdown: the git VM reaches GitHub
  through the router.
- **Git VM** (`hydrix.git.agent`, `vm/microvm/infra/git-agent.nix`): mounts every
  `push = true` entry at `/mnt/repos/<name>` (uid-squashed, no mknod/setfcap) and answers
  `shard git clone|push|pull|fetch|status|repos <name>` on vsock 14512, refusing undeclared
  names; `clone` only fills an empty, host-shared directory. Its
  SSH key arrives from `secrets/github.yaml` through `hydrix.secrets.github.vms` (default: the
  git VM only). It never commits: `pull` is fast-forward only, so diverged branches are
  joined on the host (`shard git fetch`, then merge or rebase there). Nothing is pushed until
  you run `shard git push <name>` (the checked-out branch; `shard git push <name> <branch>`
  pushes that local branch to the same name, never forced, so a release branch moved with
  `git branch -f` goes out without a checkout), and the remote repo must
  exist (create it on GitHub; an SSH key cannot). After a history rewrite (removing old
  secrets with `git filter-repo`), `shard git push --force <name> [<branch>]` replaces the
  remote branch: the git VM first reports the remote head and the commits the push would
  drop, nothing goes out until you type the repo name, and the push carries a lease on that
  exact head, so commits that reach the remote in between are never overwritten. `shard git auth` is only for the optional `gh`
  CLI (`hydrix.git.gh.enable`).
- **Repos that hold secrets**: a declared repo can stay local (`clone = false`, no remote) for
  as long as you like. The password database (`~/vault`) is safe to push once it needs a key
  file as well as the master password ([Key file](#key-file-optional)).
- **VM views** (`microvmHost.vms.<vm>.repos = { <name> = "rw"; }`): the host's working tree at
  the same path, each repo `"rw"` (writable, `hydrix.repos.readOnlyPaths`, default `.git` and
  `secrets`, read-only) or `"ro"` (read-only as a whole), enforced on the host side. See
  [Repo Views](#repo-views). A path that is not a repo yet: declare it with `clone = false`.
- **Guards**: the build fails when a VM names an undeclared repo, or lists `"github"` in its own
  `secrets` (extend `hydrix.secrets.github.vms` instead, only for a VM that must push).

#### Status bar

The bar is QuickShell's (`hydrix.quickshell.bar`, Hydrix `theming/quickshell/bar.nix`, pills in
`qml/bar/BarView.qml`). `hydrix.quickshell.bar.barType` (`"monobar"` or `"dualbar"`) is the
layout switch; `hydrix fork quickshell-bar` takes the bar's QML over ([§ Customizing the QML](#customizing-the-qml)).
The PWR pill shows `powerprofilesctl`'s profile, or the ACPI platform profile; set
`hydrix.quickshell.bar.powerProfileCommand` to a command that prints the profile name when your
machine switches profiles some other way (a vendor tool, your own script).
Right of the workspaces, HOST ONLINE or HOST OFFLINE shows the host network gate
([§ Host Network Gate](#host-network-gate-microvm-gate--hydrix-isolate)): online while `microvm-gate` runs (`hydrix
isolate off`), offline once it stops. A click toggles it (`hydrix isolate toggle -y`, no
question; a failure shows as a notification). It is on for hosts with gate and a router;
turn it off with `hydrix.quickshell.bar.hostNetwork.enable = false`.

### Status Bar VM Integration

**workspace-desc** - Shows current workspace label (e.g., "SURF", "PENTEST") read from `/etc/hydrix/vm-registry.json` at runtime. Works automatically for any VM added to your config. A click turns focus mode on for that workspace's VM (`hydrix focus <vm>`), or off when it is on that VM already.

Labels can be overridden temporarily at runtime with `ws-name`:

```bash
ws-name encryption   # current workspace shows "ENCRYPTION" in the status bar
ws-name              # reset, reverts to registry label (e.g. "DEV")
```

Overrides are written to `/tmp/ws-names/<number>` and cleared automatically on reboot. The status bar module checks this directory before falling back to the vm-registry, so workspace names are never changed.

**focus** - Shows which VM type is currently focused on each workspace. Uses the same vm-registry lookup.

**Bottom bar modules** (vm-ram, vm-cpu, rproc-bottom, cproc-bottom, etc.) - Query running VMs by polling vm-registry, then fetch metrics via vsock from each VM's CID (port 14501).

Each profile VM runs a `vm-metrics` systemd service, a compiled C binary (`vm-metrics-server`) that collects CPU, RAM, disk, uptime, top processes, and tunnel traffic by reading `/proc` and `statvfs()` directly. It never calls external binaries during collection, which avoids virtiofsd round-trips: every process spawned in a VM resolves its `/proc/<pid>/exe` symlink through virtiofs into the host's `/nix/store`, causing host-side virtiofsd reads per spawn. The C binary loads once from virtiofs at service start, then runs entirely from guest RAM.


The collection interval and polling interval are tunable:
```nix
hydrix.vmMetrics = {
  vmCollectInterval = 5;   # seconds between collection cycles inside each VM (default: 5)
  hostPollInterval  = 5;   # seconds between host polling the active workspace VM (default: 5)
  staleThreshold    = 15;  # seconds before a cached snapshot is considered stale (default: 15)
};
```

The host queries the snapshot via vsock on demand,the VM only writes to `/run/vm-metrics-snapshot`; the host reads it when status bar modules poll.

### Power Management

`hydrix.power.autoCpuFreq` turns on auto-cpufreq (off by default: on CPUs with hardware
P-states the hardware scales frequency itself). Power profiles and charge thresholds are
hardware-specific and live in your own config (see "Hardware"). The bar's PWR pill shows
`powerprofilesctl get` or the ACPI platform profile, or the output of
`hydrix.quickshell.bar.powerProfileCommand` when you set one.

### Bar Layout

| `hydrix.quickshell.bar.barType` | Description |
|-------|-------------|
| `dualbar` | Top + bottom bars, all modules always visible |
| `monobar` (default) | Single top bar; conditional modules hide below threshold |

### Secrets Management

Hydrix uses [sops](https://github.com/getsops/sops) with age encryption and **one key**: the repo's master key. Every secret is encrypted to it and nothing else, on every machine. Its private half is committed as `secrets/master-age-key.age`, encrypted with a passphrase, and unlocked onto the host at `/var/lib/sops-nix/master-age-key.txt` (outside the Nix store, survives rebuilds). It never leaves the host: VMs only receive decrypted files. There are no per-machine keys and no fallback: until the master key is unlocked, decrypt services warn and VMs start without secrets.

```
secrets/
├── .sops.yaml               # one creation rule, one recipient: the master public key
├── master-age-key.age       # the master key, passphrase-encrypted (safe to commit)
├── wifi.yaml                # WiFi credentials (encrypted)
└── github.yaml              # GitHub SSH key (encrypted)
```

#### `hydrix secrets`

| Command | Purpose |
|---|---|
| `hydrix secrets` | Fresh repo: generate the master key, activate it, write `.sops.yaml`. Existing repo: check that the master key is unlocked and is the only recipient in `.sops.yaml` and every secret. |
| `hydrix secrets key` | Print the master public key. |
| `hydrix secrets unlock` | Decrypt the master key with its passphrase and activate it on this machine immediately, for sops-nix services and your own `sops` runs. No rebuild needed. |
| `hydrix secrets new-key` | Generate the master key on a fresh repo (what bare `hydrix secrets` does there). |
| `hydrix secrets rekey` | Make the master key the only recipient: rewrites `.sops.yaml` and runs `sops updatekeys` on every secret, then verifies each one. |
| `hydrix secrets fido2` | Enroll a FIDO2 hardware key (YubiKey, Titan, ...) for a future replacement of the master key. Does **not** add a recipient. |

The installers run all of this for you: a fresh install generates and activates the master key, an add-mode install or reinstall offers to unlock it. See [§ Installs and reinstalls](#installs-and-reinstalls).

#### Initial setup

```bash
# 1. In machines/<serial>.nix: hydrix.secrets.enable = true;
# 2. Generate the master key and .sops.yaml (asks for a passphrase)
hydrix secrets
# 3. Commit them
git -C ~/hydrix-config add secrets/master-age-key.age secrets/.sops.yaml
# 4. Create secrets, then rebuild
sops secrets/wifi.yaml
```

The unlocked key is also installed as `~/.config/sops/age/keys.txt`, so plain `sops` commands work as your user.

#### Installs and reinstalls

- **Fresh `hydrix-config`**: the installer generates the master key, asks for its passphrase and activates it on the new machine directly.
- **Add-mode install or reinstall**: the installer offers to unlock the committed master key. Otherwise run `hydrix secrets unlock` after first boot.

#### Encrypting on another machine

Encryption only needs the master **public** key, so a secret can be encrypted on a machine that must never hold the private key (e.g. a work laptop the secret comes from):

```bash
# On the Hydrix host:
hydrix secrets key
# On the other machine, straight from the source file (no plaintext copy):
sops -e --age <master-pubkey> /path/to/source.json > name.json
# Move name.json (ciphertext) into secrets/, git add it, rebuild.
```

`sops` picks the output format from the input's extension; `.sops.yaml` covers both `.yaml` and `.json`.

#### Migrating a repo with extra recipients

Repos set up before the single-key model also list per-machine SSH-derived keys (and possibly personal or FIDO2 keys). On a machine with the master key unlocked:

```bash
hydrix secrets            # reports any recipient other than the master key
hydrix secrets rekey    # master key only, in .sops.yaml and every secret
git -C ~/hydrix-config add secrets/ && git -C ~/hydrix-config commit -m 'chore(secrets): re-key to master key only'
```

Unlock the master key on **every** machine before it rebuilds with this module: activation removes any other active key, so a machine without it gets empty secrets. Re-keying does not affect copies in git history; old recipients can still open those versions.

#### Replacing the master key with FIDO2

`hydrix secrets fido2` stores the identity only. The swap itself is manual: make the FIDO2 key the only recipient in `.sops.yaml`, `sops updatekeys` every secret, remove `secrets/master-age-key.age`. Decrypt services run unattended at boot and a FIDO2 key needs a touch per decryption, so this needs its own design first.

#### Declaring secret files

```nix
hydrix.secrets = {
  enable = true;

  # Convenience shorthands
  githubSecretsFile = ../secrets/github.yaml;   # provisions ssh/ to declared VMs
  wifiSecretsFile   = ../secrets/wifi.yaml;     # provisions wifi/ to the router VM

  # Arbitrary secrets (generic files attrset)
  files.discord = {
    file  = ../secrets/discord.yaml;
    vmDir = "browser";                          # delivered to VM at /mnt/vm-secrets/browser/
    # No 'keys' = whole-file mode: decrypts discord.yaml as-is
  };
};

# Per-VM opt-in: only listed VMs receive each secret type (by VM name, resolved to this
# machine's VM).
hydrix.microvmHost.byName.surf.secrets = [ "discord" ];
hydrix.microvmHost.byName.router.secrets   = [ "wifi" ];
```

The `github` secret is the exception: it is never listed per VM (that is a build error). With
`githubSecretsFile` set it goes to `hydrix.secrets.github.vms`, the git VM by default, the only
machine that pushes (see [repos.nix](#reposnix)).

Task slots get theirs from `secrets` in `tasks/default.nix` (applied with `mkDefault`, so a
per-slot `microvmHost.vms` entry still overrides it).

Each entry in `hydrix.secrets.files` auto-generates a `hydrix-sops-decrypt-<name>.service` on the host. Secrets are decrypted to `/run/secrets/<name>/` and provisioned to each VM's virtiofs share at `/run/hydrix-secrets/<vmname>/<vmDir>/`. Inside the VM they appear at `/mnt/vm-secrets/<vmDir>/`.

#### Per-key extraction mode

When `keys` is specified, individual YAML keys are extracted to separate files:

```nix
hydrix.secrets.files.github = {
  file  = ../secrets/github.yaml;
  vmDir = "ssh";
  keys  = {
    "id_ed25519"     = { outFile = "id_ed25519";     mode = "0600"; };
    "id_ed25519_pub" = { outFile = "id_ed25519.pub"; mode = "0644"; };
  };
};
```

#### Whole-file mode

When `keys` is omitted (or left empty), the entire sops file is decrypted as-is and written as a single file named after the attrset key. Use this for arbitrary credential formats:

```nix
hydrix.secrets.files.discord = {
  file  = ../secrets/discord.yaml;
  vmDir = "browser";
};
# Result inside VM: /mnt/vm-secrets/browser/discord.yaml (plaintext YAML)
```

#### Creating and editing secrets

```bash
# Create a new encrypted file (opens in $EDITOR, saves encrypted):
sops ~/hydrix-config/secrets/discord.yaml

# Edit an existing file:
sops ~/hydrix-config/secrets/github.yaml
```

#### Applying secret changes without a full rebuild

When the content of a secrets file changes (new network, updated password, etc.), restart the relevant host services instead of rebuilding:

```bash
sudo systemctl restart hydrix-sops-decrypt-wifi
sudo systemctl restart hydrix-secrets-microvm-router-<serial>
# The router VM sees the change immediately via virtiofs.
# If the VM has a consuming oneshot service, restart it too:
# (inside router VM) systemctl restart hydrix-wifi-from-sops
```

#### How secrets reach VMs

```
secrets/wifi.yaml (age-encrypted, git-tracked)
  |
  | hydrix-sops-decrypt-wifi.service (host, runs at boot)
  v
/run/secrets/wifi/networks.json (decrypted, tmpfs)
  |
  | hydrix-secrets-microvm-router-<serial>.service (host)
  v
/run/hydrix-secrets/microvm-router-<serial>/wifi/ (host, tmpfs)
  |
  | virtiofs (live passthrough)
  v
/mnt/vm-secrets/wifi/networks.json (inside the router VM only)
```

Other VMs have no access to `/mnt/vm-secrets/wifi/`; the pentest, surf, and dev VMs only receive the secret types listed in their own `secrets = [...]` declaration.

#### Adding a new machine

Nothing per machine: run `hydrix secrets unlock` on it (the installers offer this during install). Until it is unlocked, decrypt services exit with a warning and VMs start without secrets.

#### Troubleshooting

**`sops: could not decrypt`**

The master key is not unlocked on this machine: run `hydrix secrets unlock`. If it is, `hydrix secrets` reports any secret not encrypted to it.

**Secret not appearing in VM**

Check the host decrypt service:
```bash
journalctl -u hydrix-sops-decrypt-wifi
```

Check the provisioning service:
```bash
journalctl -u hydrix-secrets-microvm-router-<serial>
```

Check the virtiofs mount inside the VM:
```bash
ls /mnt/vm-secrets/
```

**`hydrix wifi list` shows 0 networks after setup**

`secrets/wifi.yaml` may not be committed. Files referenced via `wifiSecretsFile` must be git-tracked (Nix copies them into the store at eval time):
```bash
git add secrets/wifi.yaml && git commit -m 'feat(secrets): add wifi credentials'
rebuild
```

### Disk Configuration (Disko)

```nix
{
  hydrix.disko = {
    enable = true;
    device = "/dev/nvme0n1";
    swapSize = "16G";
    layout = "full-disk-luks";      # or "full-disk-plain", "dual-boot-luks"
  };
}
```
### User Colorschemes



Custom colorschemes in your hydrix-config take priority over framework ones:
```nix
  hydrix.userColorschemesDir = ./colorschemes;  # Point to your colorschemes/
}
```
{

---

## Colorscheme System

Hydrix uses pywal-based colorschemes with real-time synchronization between the host and all running VMs. There are three independent color layers per VM, each controlling a different aspect of the visual environment.

### The Three Color Layers

```
┌─────────────────────────────────────────────────────────────────────┐
│  Layer 1: VM internal colorscheme                                   │
│  hydrix.colorscheme = "punk"                                        │
│  Drives pywal palette inside the VM: alacritty, GTK                 │
│  This is the VM's own base theme, independent of the host.          │
├─────────────────────────────────────────────────────────────────────┤
│  Layer 2: Host wal cache inheritance (virtiofs)                     │
│  hydrix.vmThemeSync.useHostWal = true   (default when enabled)      │
│  Host ~/.cache/wal shared read-only via virtiofs → /mnt/wal-cache   │
│  VM has its own isolated ~/.cache/wal copied from that mount.       │
│  REFRESH vsock signal pulls updated colors; writes stay in VM.      │
├─────────────────────────────────────────────────────────────────────┤
│  Layer 3: Focus border color (host-side, compositor border)          │
│  focusBorder = "yellow"  ← set in profiles/<name>/meta.nix          │
│  The border color shown on the HOST when a VM window is focused.    │
│  Completely independent from the VM's internal colors.              │
└─────────────────────────────────────────────────────────────────────┘
```

### Layer 1 - VM Internal Colorscheme

Each VM has its own declarative colorscheme that drives pywal inside the VM:

```nix
# profiles/surf/default.nix
hydrix.colorscheme = "hydrix";   # default colorscheme 
```

This scheme is used for the VM's own terminals, GTK, and any other pywal-aware apps running inside the VM. It acts as the base palette, which colors are actually applied depends on Layer 2.

**Available colorschemes** (located in `colorschemes/`):
- `hydrix` - Default teal/cyan
- `nord` - Nord blue

User-defined colorschemes in `hydrix-config/colorschemes/` take priority over framework ones with the same name.

### Layer 2 - Host Wal Cache via Virtiofs

With `vmThemeSync` enabled, VMs do not run pywal locally. Instead, the host's wal cache is shared read-only via virtiofs and copied into each VM's own isolated `~/.cache/wal` at boot. VM-side writes (e.g. `restore-colorscheme`, `wal-sync`) stay inside the VM and never reach the host.

```
Host                                      VM
~/.cache/wal/  (read-only virtiofs)       /mnt/wal-cache  (read-only mount)
  colors.json  ---- virtiofs ---->        │  copied at boot by wal-cache-link
  sequences                               ~/.cache/wal/  (isolated local copy)
  colors                                    colors.json
                                            sequences
                                            colors-runtime.toml (generated at boot)
                                            alacritty imports colors-runtime.toml

hydrix colors set / random / restore (on host)
  -> pywal updates ~/.cache/wal/colors.json
  -> systemd path unit detects change
  -> sends REFRESH to VMs via vsock:14503
       VM handler (as root): cp /mnt/wal-cache/* ~/.cache/wal/
                              regenerates colors-runtime.toml (new terminals)
                              pushes sequences to all user /dev/pts/* (running terminals)
                              sudo -u user refresh-colors (pywalfox, GTK, notifications)

walrgb / wal-sync / restore-colorscheme (inside VM - fully contained)
  -> updates VM's own ~/.cache/wal/ only, never touches host
  -> refresh-colors: regenerates colors-runtime.toml
                     pushes sequences to all owned /dev/pts/*
                     updates pywalfox, GTK, notifications
```

This eliminates ~500ms color flash on VM startup, keeps all VMs in sync with the host wallpaper in real time, and ensures VM color changes are fully contained.

**`useHostWal`** (default: `true` when vmThemeSync is enabled) controls whether the VM reads from the host cache or its own. Setting it to `false` restores local pywal execution and makes the VM fully independent.

```nix
# opt out of host cache sharing for this VM
hydrix.vmThemeSync.useHostWal = false;
```

#### Apps Updated When Colors Change

Inside VMs (on REFRESH from host or after `walrgb`/`wal-sync` inside VM):
- **Alacritty**  all ANSI colors + cursor color (via `colors-runtime.toml`, triggers `live_config_reload`)
- **Running terminals**  ANSI palette + cursor updated immediately via OSC sequences pushed to all `/dev/pts/*`
- **Starship / fastfetch**  pick up updated ANSI palette in running terminals
- **GTK apps**  `gtk-wal.css` regenerated and re-imported (file pickers, virt-manager, etc.)
- **Zathura**  already-open windows updated live via D-Bus; new windows always open with current colors regardless
- **Firefox**  via pywalfox

On the host (after `hydrix colors set` / `random` / `restore`):
- **compositor**  window borders
- **status bar**  all bar colors
- **Alacritty**  all ANSI colors + cursor color (via `colors-runtime.toml`)
- **Running terminals**  ANSI palette + cursor via sequences to all `/dev/pts/*`
- **GTK apps**  `gtk-wal.css` regenerated and re-imported
- **Zathura**  already-open windows updated live via D-Bus; new windows always open with current colors regardless
- **swaync**  notification colors and per-sender borders
- **Firefox**  via pywalfox extension
- **RGB lighting**  whatever `hydrix.graphical.walrgbExtraCommands` runs (`HEX_CODE` holds the accent colour)

See "Stylix (Opt-in Theming)" below for how this list changes if Stylix is enabled.

Each of these is a color hook, `hydrix.graphical.colorHooks.<name>` (`hyprland`, `gtk`,
`alacritty`, `zathura`, `zellij`, `swaync`, `pywalfox`, `glitch`), registered by the
program's own module. `hydrix colors refresh` (and `set`, `random`, `restore`) runs them in
order, the compositor first; at login and when the host's colors reach a microVM the hooks
marked `init` (files programs read at start: GTK, alacritty, notifications) run first and at
once, the rest in the background. Recolor your own program by adding one:

```nix
hydrix.graphical.colorHooks.myBar.command = "pkill -USR1 my-bar";
```

`<name>.command = "true";` turns one off. The helpers behind Hydrix's hooks are not on PATH.

#### VM Color Commands

These commands are available inside every VM with `vmThemeSync` enabled:

| Command | Description |
|---------|-------------|
| `wal-sync` | Pull host's current colors into VM local cache and refresh |
| `restore-colorscheme` | Restore VM's own profile colorscheme (from `/etc/hydrix-colorscheme`) |
| `refresh-colors` | Run the color hooks (`colors-runtime.toml`, GTK, ...) and push sequences to all open terminals |
| `walrgb <image>` | Generate colors from image, apply fully within VM |

All VM color operations are fully contained, writes never reach the host's `~/.cache/wal`.

#### Fast Startup (No Color Flash)

Without theme sync, VMs show default colors for ~500ms while pywal runs. This is prevented by:

1. **wal-cache-link service**  copies host colors into VM's local `~/.cache/wal` before apps start, so colors exist from the first shell
2. **Pre-generated `colors-runtime.toml`**  built at VM boot from the copied `colors.json` via jq; available before any terminal opens
3. **Stylix fish target disabled**  if Stylix is enabled at all (opt-in, see below), its fish target is disabled by default so it can't override colors with OSC escape sequences on every shell start
4. **Conflicting services disabled**  `vm-colorscheme`, `wal-sync` timer, and `init-wal-cache` are disabled so they cannot overwrite the VM's local cache

#### Wal Cache Pre-population (Cold Start)

On first boot the host has no wal cache yet. The `wal-cache-init` service solves this:

1. Checks if `~/.cache/wal/colors.json` exists  skips if already populated
2. If `graphical.wallpaper` is set, runs `wal -q -i <wallpaper>` to generate it
3. Otherwise falls back to the configured `colorscheme` JSON file

Without this, the virtiofs mount would be empty on first boot and VMs would have no colors to copy until the user runs `hydrix colors set`.

#### Host Commands

| Command | Description |
|---------|-------------|
| `hydrix colors set <image>` | Generate and apply colors from image |
| `hydrix colors random [dir]` | Random wallpaper from ~/wallpapers (else ~/hydrix-config/wallpapers) |
| `hydrix colors wallpaper <image>` | The wallpaper only, colors unchanged |
| `hydrix colors apply <scheme.json>` | A colorscheme until restore |
| `hydrix colors restore` | Revert to configured colorscheme |
| `hydrix colors refresh` | Reload all apps with current colors |
| `hydrix colors save <name>` | Save current colors as new scheme |

Inside VMs the same steps are scripts: `walrgb`, `randomwalrgb`, `wallpaper`,
`apply-colorscheme`, `restore-colorscheme` and `refresh-colors` (VM Color Commands).

---

### Layer 3 - Focus Border Color

The focus border is the window border color shown **on the host** when a VM application window is focused. It is entirely independent from what colors the VM uses internally, you can have a VM running `nord` internally while its host-side border is bright orange.

Every active border is a gradient from a first stop to `focusDaemon.baseColor` (wal key,
default `color4`) at `focusDaemon.gradientAngle` (default 45). The first stop:

```
host window          -> wal hostColor (default color3)
VM window            -> its focusBorder, or its dynamicColorMap wal key when
                        hydrix borders is on or it has no focusBorder
task slot            -> its base profile (pentest-task1 -> pentest)
engagement label     -> its slot's registry key (pentest-google -> pentest-task1)
```

#### `focusBorder` - Primary Option

Set a fixed border color per VM profile in **`meta.nix`** (not `default.nix`):

```nix
# profiles/surf/meta.nix
{
  vsockCid    = 103;
  bridge      = "br-surf";
  tapId       = "mv-surf";
  routerTap   = "mv-router-surf";
  subnet      = "192.168.103";
  workspace   = 3;
  label       = "SURF";
  focusBorder = "yellow";        # ← here
}
```

Accepts named colors or hex: `focusBorder = "#FF5555";`

Named colors: `red`, `orange`, `yellow`, `green`, `cyan`, `blue`, `purple`, `pink`, `magenta`, `white`, `black`, `gray`

**Why `meta.nix` and not `default.nix`?** The host flake reads `focusBorder` at evaluation time to populate `vmRegistry` (→ `/etc/hydrix/vm-registry.json`). `meta.nix` is a plain Nix attrset with zero evaluation cost. Reading it from `hydrix.vmThemeSync.focusBorder` in `default.nix` would force full NixOS evaluation of every VM config during every host rebuild, which causes OOM on systems with limited RAM.

#### `dynamicColorMap` and `hydrix-focus`

`hydrix.vmThemeSync.focusDaemon.dynamicColorMap` maps a profile to a wal colour key, so its
border shifts with every wallpaper change. Defaults: pentest `color1`, surf `color2`,
comms `color5`, dev `color6`, tor `color7`; anything else gets `baseColor`.

```nix
hydrix.vmThemeSync.focusDaemon = {
  dynamicColorMap = { pentest = "color1"; surf = "color4"; };
  baseColor = "color4";
  hostColor = "color3";
  gradientAngle = 45;
};
```

| Command | Effect |
|---------|--------|
| `hydrix borders on` | Every VM uses its `dynamicColorMap` colour, `focusBorder` ignored |
| `hydrix borders off` | Back to `focusBorder` where set |
| `hydrix borders toggle` | Toggle |
| `hydrix borders status` | Show current state (default action) |

The state is a marker file (`~/.cache/hydrix/focus-override-active`); toggling re-applies
the focused window's border and the notification borders at once.

#### How it is drawn

`hypr-focus-daemon` (Hydrix `theming/wm/hyprland/hyprland.nix`) runs as a systemd user
service, part of `hyprland-session.target`: home-manager restarts it when a rebuild changes
it, and every Hyprland start (including a supervisor restart) starts it again. It follows
Hyprland's event socket (`socat -u`) and on each focus change sets the global
`col.active_border` plus the focused window's own `active_border_color`, in one
`hyprctl --batch`; the global option alone reaches a window only at the next focus change.
When the focused workspace has no focused window (an empty workspace, on any monitor), every
window on a visible workspace gets the neutral border (wal `color0`) instead, so no other
monitor keeps a stale focus colour.

The colour logic is one shell library, `theming/wm/hyprland/border-colors.nix`, sourced by the
daemon, `hypr-vm-borders` and swaync's notification borders. Change border logic there only.

**Window detection:** a VM window is recognised by its title prefix `[<label>]` (the registry
key, or `<profile>-<engagement>` for a bound task slot), which the host's waypipe client sets.

**Static per-VM borders** (`hydrix borders static on|off|toggle`): Lua window rules
(`hl.window_rule({ match = { tag = "vm-<key>" }, border_color = ... })` in
`~/.config/hypr/vm-borders.lua`) that keep each VM window's `focusBorder` even when unfocused.

**Hyprland `set_prop` notes:** `hl.dsp.window.set_prop` colour values need a dummy first token
(`value = 'skip <gradient>'`), as Hyprland skips the first one; the `hyprctl setprop` CLI form
does not work. There is no way to unset a per-window border colour, which is why the neutral
path overrides instead.

---

## Stylix (Opt-in Theming)

Stylix is **not** a Hydrix input by default. Fonts, console (TTY) colors, and
wallpaper are handled natively (`theming/graphical/native-theme.nix`); GTK, zathura,
alacritty, firefox, and fish are themed at runtime by the wal pipeline described
above. None of that requires Stylix. It's available purely as an opt-in for users who
want its much broader auto-theming reach (arbitrary terminals, browsers, and other
apps Hydrix has no curated wiring for).

### Enabling

Stylix follows the same "consumer-supplied, purely optional" pattern as
`nix-index-database`/`disko`: it isn't declared anywhere in Hydrix's own `flake.nix`,
so it costs nothing (not even a `flake.lock` entry) unless *your* flake supplies it.

```nix
# In your flake.nix inputs:
stylix.url = "github:danth/stylix/release-26.05";
stylix.inputs.nixpkgs.follows = "nixpkgs";
hydrix.inputs.stylix.follows = "stylix";

# Then pass it through extraInputs on your mkHost/mkMicroVM calls, same as
# disko/nix-index-database:
extraInputs = { inherit stylix; /* ...disko, nix-index-database, etc. */ };
```

`hydrix.lib.mkHost`/`mkMicroVM` detect its presence (`allInputs ? stylix`) and
load `stylix.nixosModules.stylix` plus Hydrix's own `theming/graphical/stylix.nix`
automatically. Every consumer of `hasStylix` (a `specialArgs` value, not a
`hydrix.*` option) treats its absence as the default, zero-footprint state.

### Two Tiers

Both require the `stylix` input to be present at all -- neither does anything on its
own otherwise.

```nix
hydrix.graphical.stylix.autoTheme = false;  # default
hydrix.graphical.stylix.exclusive = false;  # default
```

- **`autoTheme`** (default `false`): sets `stylix.autoEnable`. Off, Stylix themes
  only the targets Hydrix lists (`theming/graphical/stylix.nix`'s `stylix.targets`/HM
  `targets` blocks). Set `true` to let it theme any program it recognizes that Hydrix
  has no curated wiring for: a new terminal, a new browser, and also apps you never
  set up yourself (Kvantum, for one).
- **`exclusive`** (default `false`): hands GTK, zathura, alacritty, and fish over to
  Stylix too, instead of Hydrix's own wal-based theming for those four. This is an
  all-or-nothing switch, not a priority nudge -- for GTK and zathura specifically,
  Hydrix's wal theming isn't just a competing `mkForce`, it's an active delivery
  mechanism (a CSS `@import`, a binary wrapper) that would keep overriding Stylix even
  with its own `mkForce false` lifted. `exclusive` disables those mechanisms too, not
  just the force-disable. Firefox is unaffected either way -- its Stylix target has
  always been enabled by default, coexisting with the pywalfox extension.

### Per-App Handoff (what `exclusive` actually changes)

| App | Normal (curated/autoTheme) | Under `exclusive = true` |
|---|---|---|
| GTK | wal-owned: `gtk-wal.css` generated by `generate-gtk-colors`, imported via `gtk3.extraCss`/`gtk-4.0/gtk.css`. Stylix's GTK target force-disabled. | Hydrix's CSS import and color-generator script are **not installed at all**. Stylix's GTK target runs normally. |
| Zathura | wal-owned: `zathura` is wrapped (`theming/programs/zathura.nix`) -- every launch builds a temp `--config-dir` with fresh wal colors; open windows get pushed live updates via D-Bus. Stylix's zathura target force-disabled. | Plain unwrapped `pkgs.zathura` is installed instead. Stylix's zathura target manages `~/.config/zathura/zathurarc` itself. `hydrix.graphical.zathura.*` (recolor, padding, scroll/zoom, sandbox, mappings, `extraConfig`) **stops applying** -- those only exist inside the wrapper. |
| Alacritty | wal-owned: colors come from `colors-runtime.toml` (`write-alacritty-colors`, pushed on `walrgb`/vsock). Stylix's alacritty target disabled. | Stylix's alacritty target enabled instead. |
| Fish | System-level Stylix fish target disabled (only relevant in VMs with `vmThemeSync.useHostWal`) to avoid an OSC-sequence race with alacritty's `colors-runtime.toml` import. | Re-enabled -- no longer racing anything, since alacritty is Stylix-owned too in this mode. |

### The Build-Time Caveat

Whichever tier you pick, **Stylix only themes at rebuild time.** It bakes in whatever
`hydrix.graphical.colorscheme`/wallpaper resolves to when the system builds --
`stylix.base16Scheme` is fed from the exact same colorscheme-resolution pipeline
(`theming/lib.nix`: base16 YAML lookup, pywal JSON conversion, vmType fallback) that
everything else uses, so it's not a second/disconnected palette. But Stylix never
plugs into the live `walrgb`/`refresh-colors` runtime path. A new app it covers won't
recolor live when you run `hydrix colors set <wallpaper>`; it needs a rebuild. The wal-owned apps
(GTK, zathura, alacritty, firefox, swaync, the bar, console) always update live
regardless of any of this.

---

## Notifications

The notification daemon runs with the Hyprland stack (`hydrix.hyprland.enable`), so microVMs
never run one. By default it is the `hydrix-glitch` indicator (`hydrix.glitch.notifications`,
see [Glitch](#glitch)): host notifications bottom right, VM ones top right, history in
`hydrix glitch notify list` and the QuickShell notification center (`Mod+Shift+N`), no actions. It sets
`notifications.daemon = "none"`, so the rest of this section, swaync, applies only with
`hydrix.glitch.enable` or `hydrix.glitch.notifications.enable` off. The summary rules and the
VM relay below hold for both.

With swaync (`theming/programs/swaync.nix`), `hydrix-notify-panel` (`swaync-client -t`) opens
its panel: history, clear, do not disturb.

- **Placement:** top-right. X = `ui.gaps + notifications.offset` from the screen edge, Y =
  `notifications.offset` under the bar's exclusive zone, the same clearance past a tiled
  window's edge on both axes. `offsetCompensation.{x,y}` fixes per-machine fractional-scale
  rounding, tuned by editing the `.notification-background` padding in
  `~/.config/swaync/style.css` and running `swaync-client -rs`.
- **Look:** corners use `ui.panelRadius` like the other panels, the drop shadow
  comes from `ui.shadow`, the fill uses `ui.opacity.overlay` (or `overlayOverrides.notifications`).
  Text only (no images or app icons), in the system font at the px equivalent of the dashboard and
  alacritty size (`font.size * 4/3 * relations.notifications`, 14px at 11pt). The
  service runs with `GSK_RENDERER=cairo`: GTK4's default renderer draws text heavier than the
  GTK3 surfaces around it.
- **Borders follow the sender**, with the same gradients as windows: the host gradient
  (`focusDaemon.hostColor` to `baseColor`) by default, and a VM's own gradient (its
  `focusBorder`, or its `dynamicColorMap` color with `hydrix borders` on) for notifications the
  relay tags `hydrix-vm-<vm>`. Both use `theming/wm/hyprland/border-colors.nix`, the shell
  library `hypr-focus-daemon` also sources. swaync is patched
  (`swaync-category-class.patch`) to add a `category-<category>` CSS class to each card,
  since stock swaync has no per-notification style hook.
- **Rounded gradient ring:** GTK draws `border-image` with square corners, and a gradient
  under a translucent fill would show through it. The ring is therefore four edge strips in
  the card's background (backgrounds follow `border-radius`), each fading toward the far
  corner, around a fill clipped to the padding box.

- **Summaries are headlines:** Hydrix's own notifications keep the summary short (`SURF VM
  ready`, `PENTEST VM not running`) and put details in the body, for daemons that show only one
  line. Category `hydrix-log` marks a notification whose news was already shown another way
  (shard's start stages through `statusCommand`): a daemon may keep it in its history without
  showing it. `hydrix-host` is an ordinary host notification. VM notifications always carry
  `hydrix-vm-<vm>`, set by the relay, so a VM cannot claim either.
  Toggles say their state in the summary (`Focus mode on: surf`, `Mouse focus off`), and
  every notification names its component with `-a` (`focus`, `vault`, `shard`, `waypipe`, ...),
  which a notification history shows as its source.
- **Another daemon:** `notifications.daemon = "none"` leaves swaync out entirely, for a daemon
  of your own on `org.freedesktop.Notifications` (VM notifications still arrive through the
  relay, which calls `notify-send` on the host).
- **Notification command:** `notifications.command` (an executable) runs for every
  notification, with swaync's `SWAYNC_SUMMARY`, `SWAYNC_BODY`, `SWAYNC_APP_NAME`,
  `SWAYNC_CATEGORY`, ... in its environment, also with popups off and in do not disturb.
  swaync runs only the first matching script, so it shares one hook script with
  `notifications.sound`. Text from a VM is untrusted: the relay prefixes the summary with
  `[<label>]`, and a command showing it elsewhere should keep that prefix and the first line only.

Files in `~/.config/swaync`: `config.json` and `style.css` are written on every rebuild and
can be hand-edited in between (`swaync-client -R` / `-rs`); `colors.css` is written by
its color hook (`hydrix.graphical.colorHooks.swaync`) on rebuild, colorscheme changes
(`hydrix colors`) and `hydrix borders` toggles, so it must never carry hand edits.

---

## QuickShell UI Suite

`hydrix.quickshell.*` (`theming/quickshell/`, options in `theming/quickshell/options.nix`) is
Hydrix's primary desktop UI stack on Hyprland, paired with **Hyprland 0.57+ (Lua)**,
**hyprlock**, and **SDDM** (with Plymouth rendered by Rust `hydrix-glitch frames`). Every
QuickShell surface reads live pywal colors (`~/.cache/wal/colors.json`), follows
`hydrix.graphical.{font,ui}`, and honors `hydrix.glitch` / `hydrix glitch off|on|toggle`.

| Component | Option (default) | What it provides |
|---|---|---|
| Status bar | `bar.enable` (`true`) | Island-pill status bar (`bar.barType = "monobar" \| "dualbar"`) with workspaces, VM metrics, WiFi/VPN status, audio, battery, and pill glitches. Disabling leaves the system without a bar. |
| Launcher / dmenu | `launcher.enable` (`true`) | `hydrix launcher [drun\|run\|dmenu]` with glitch open/close bursts, icon/app filtering (`showTerminalApps`, `excludeIds`). Disabling leaves `hydrix.graphical.ui.launcher.menu` to your config. |
| Notification center | `notifications.enable` (`true`), `notifications.daemon` (`false`) | Floating notification center (`Mod+Shift+N`) backed by `hydrix-glitch`'s `history.jsonl` and mute state. Set `daemon = true` to also replace `hydrix-glitch`'s overlay notifications with QuickShell card popups. |
| Floating popup suite | `popups.enable` (`true`) | Unified floating overlays: `hydrix-qs-help` (`Mod+I`), `hydrix-qs-bluetooth` (`Mod+Shift+B`), `hydrix-qs-audio` (`Mod+Shift+A`), `hydrix-qs-wallpaper` (`Mod+W`), `hydrix-qs-vault` (`Mod+P`, VM clipboard-group aware), `hydrix-qs-vms` (`Mod+M`, VM control deck), `hydrix-qs-files`, `hydrix-qs-power` (`Mod+Shift+Q`). |
| Desktop dashboard | `dashboard.enable` (`true`) | Left-half desktop dashboard (VMS, EXIT NODES + optional `corp` VPN row, NETWORK, TRAFFIC, CPU, GIT, TODO, WEATHER, plus config blocks from `dashboard.blocks`: a title and a command printing `{ aside, empty, items: [{ label, when, title, text }] }` as JSON, polled every 10 s) with `workspace` pinning (default 1; `null` for every workspace; writes `~/.config/hypr/dashboard-gaps.lua` via `hyprctl eval`) and `dashboard.lockscreen.enable` (`true`) for `hyprlock` VMS/NETWORK blocks. |

### Customizing the QML

Each module's QML is its own component ([§ Components](#components)), listed with its files in
Hydrix `theming/quickshell/modules.nix`:

| Component | Module | Preview |
|---|---|---|
| `quickshell-bar` | status bar | `hydrix preview bar` |
| `quickshell-dashboard` | desktop dashboard, todo | `hydrix preview dashboard` |
| `quickshell-launcher` | launcher / dmenu | `hydrix preview launcher` |
| `quickshell-notifications` | notification center and cards | `hydrix preview notify` |
| `quickshell-popups` | help, bluetooth, audio, wallpaper, vault, vms, files, power | the popup commands' `--live` |

`hydrix fork quickshell-bar` copies the bar's files (including the shared `Theme.qml` and
`RowGlitch.qml`) into `local/quickshell-bar/`, and only the bar uses them
(`hydrix.quickshell.bar.overrideDir`): a `Theme.qml` edited there leaves the dashboard and the
popups on Hydrix's. Every file in the fork is used, so a fork can add its own (a new pill in
`bar/`); a file you delete goes back to Hydrix's copy of it, which is how to drop one change
and keep the rest. The fork holds the module's whole file set, so the previews load it as it is
(each needs its own `preview` option, e.g. `hydrix.quickshell.bar.preview = true`):

```
$ hydrix fork quickshell-bar
$ hydrix preview bar --live ~/hydrix-config/local/quickshell-bar
$ git add local && rebuild
```

`hydrix fork quickshell` takes every module's QML at once into `local/quickshell/`
(`hydrix.quickshell.overrideDir`): a file there replaces Hydrix's in every module that uses it,
and only the module's own file names are read, so it cannot add files. A module's own fork wins
over it. Without a fork, either option overlays any directory of QML files the same way.

The pills' data (the `hydrix-bar-*` scripts) is Nix in `bar.nix`, not in the component: a pill
you add reads its data from QML (a `Process` polled by a `Timer`, as `bar/BarData.qml` does).

---

## Glitch

`hydrix.glitch` (`theming/glitch/`, options in `theming/glitch/options.nix`) is one look across
the system: titles burst like a corrupted signal, ghosts split sideways, bands tear, blocks
corrupt, scanlines fade. On by default. `hydrix.glitch.enable = false` leaves every part of it
out of the system: plain Plymouth, SDDM and hyprlock, the QuickShell menu, swaync for
notifications, no Rust build. `hydrix.glitch.bursts = false` keeps every surface, its timing and
its fades, and only drops the glitching (see "Bursts at runtime"). Each surface has its own
`enable`, following the master switch:

| Surface | Option | What it does |
|---|---|---|
| Boot splash | `splash.enable` | Bursts on the Plymouth title (`plymouth.nix`, rendered by `hydrix-glitch frames`), wal colors after each colorscheme change |
| Login | `login.enable` | "LOGIN" in the SDDM theme (`hydrix.sddm.title`), re-rendered with wal colors; the clock, date, password field and Tab options burst live like the lockscreen (`hydrix.sddm.glitch`, wal colors through `theme.conf.user`) |
| Lock | `lock.enable` | "LOCKED" frames at `~/.cache/hydrix/lock-title/locked*.png` and the hyprlock patch that plays them, for a lockscreen layout to use (`tools`) |
| Indicator | `indicator.*` | The workspace name (and its VM) where the splash title sits after each switch, glitching in and, while it fades, out (`glitchOut`); `hydrix glitch say [--top] [--vm KEY] TEXT`; shard's VM start stages (`microvmHost.statusCommand`), on the monitor showing that VM's workspace when one does |
| VM console | `console.*` | A starting VM's console lines, small, stacked above the bottom title: the newest glitches in, older ones dim, then the `WAYPIPE:` steps; the block glitches out once the tunnel is up (`microvmHost.consoleCommand`, `hydrix-glitch console VM`). Only on the monitor showing the VM's workspace, focused or not; held while none does |
| Login summary | `console.loginSummary` | Once per login, in the console block and the host's colors: the running VMs, then `CONNECTED TO WIFI - <SSID>` (the router's, over router-stats-server `POLL`; the host's NetworkManager without a router) or `NO WIFI CONNECTION ACTIVE` (user service `hydrix-glitch-login-summary`) |
| Notifications | `notifications.*` | The indicator as notification daemon instead of swaync: host ones bottom right, VM ones top right, history in `hydrix glitch notify`; off: swaync, summaries still reach the indicator |
| Menu | `launcher.*` | The QuickShell launcher's glitch: `strength`, `openFrames`, `closeFrames` |
| Windows | `windows.*`, `windows.hyprimate.*` | GPU window open/close shader via `hyprimate` (`windows.hyprimate.enable`, recommended on Hyprland 0.57+), or legacy `hydrix-glitch` overlay (`open`, `focus`, `fill`) |

One burst for all of them: `frames` (6), `frameMs` (40), and `gap.minMs`/`gap.maxMs` (500/2000)
between a title's repeating bursts. Placement and size follow the splash
(`hydrix.plymouth.fontSize`, `titleScale`, `messageMargin`), so a desktop burst lands where the
splash title was. Colors: text in wal `color1`; ghosts and blocks in the window border
gradient's two stops, the host's or, for a VM's workspace or notification, that VM's
(`theming/wm/hyprland/border-colors.nix`, hydrix borders included).

Everything draws with `hydrix-ui` (`theming/glitch/hydrix-ui/`, a Cargo workspace: the `ui`
library with the glitch, text, panels and wal colors, and `hydrix-glitch`). `hydrix-glitch` is the user service (`hydrix-glitch daemon`: indicator,
notifications, windows; layer namespace `hydrix-glitch-indicator`). Its command line is `hydrix glitch`:

```
hydrix glitch on | off | toggle | status   # bursts, until the next activation
hydrix glitch get KEY | set KEY VALUE      # a runtime setting (glitch.conf)
hydrix glitch say [--top] [--vm KEY] TEXT  # --vm: where that VM's workspace shows
hydrix glitch console VM < LINES           # a VM's boot console, until stdin closes
hydrix glitch notify [list [N] | mute | unmute | size [+|-|SCALE] | clear | status]
```

A user's own layouts read `hydrix.glitch.tools`, set while enabled: `cli`, `frames`
(renders a text's frames: `<frames> --height PX PREFIX TEXT`), `framesRaw` (glitches drawn
pixels), `hyprlockPatch`, `titleSize`, `refHeight`, `rightRatio`, `bottomRatio`, `lockTitle`.

**Windows.** Opening, by default (`openStyle = "panel"`), fades the window in over the first
half of its burst, as the menu, while a stand-in tears around it: the window's shape filled with
its background inside its border ring, which
`hydrix-glitch` draws as Hyprland does (`getprop` `border_size`, `rounding`, `rounding_power`,
`active_border_color`; the outer corners round by rounding + border). The background is the
commonest pixel along a rim just inside the edges of the window's first frame (a VM's colours or a
light page come along). The menu's burst of that panel is drawn only outside the window (torn
slivers past its sides, ghosts at its edges, blocks around it), at the background's alpha (the
menu's 0.9 when the capture has none); the window's own border and content are never covered.
The panel is placed where the window is once its first frame is in. With
`openStyle = "panel"` or `"window"`, and for focus, on `openwindow` and `activewindowv2` (socket2)
it captures the window through Hyprland's `hyprland-toplevel-export-v1` and plays the menu's opening burst of
that capture on an overlay layer surface over it, with an empty input
region, so clicks reach the window at once. The capture has no border, rounding, opacity or blur
behind it; to look like the window, it gets Hyprland's rounded corners (`decoration:rounding`,
`rounding_power`), is drawn at the window's opacity (its rule through `getprop`, else
`decoration:active_opacity`), and for a whole window (namespace `hydrix-glitch-window-whole`)
the framework layer has Hyprland blur behind the overlay where it draws (`layerrule = blur`,
`ignore_alpha 0.01`). Focus and border bursts (`hydrix-glitch-window`) draw only what the glitch
changes over the window itself and get no blur.
Ghosts and blocks take the window's border colors, the host's or its VM's (from the `[key] `
title prefix). An opening: the overlay fades in over the first half of the burst. With the panel the window
fades in linearly over that half too; under a whole window's capture it stays nearly transparent:
the framework layer (`hydrix-generated.lua`) sets `fadeIn` to a linear half burst or a cubic
ease-in over the whole one (`openFrames`, retimed at runtime with `windows.open_frames`) and `windowsIn` to `popin 100%`, both before the
user's `animations`, which leave these two alone when they set `fade` or `windows`. If the
service is down, windows still fade in. Focus plays a shorter, weaker burst (`focusFrames`,
`focusStrength`) over the visible window and draws only the pixels the glitch changes, without
scanlines and with ghosts cast only by opaque pixels, so a translucent window's background stays
as it is. A burst's frames are rendered in parallel before it starts; the ticks only copy them. Only a change of window counts
(Hyprland repeats `activewindowv2` on title changes, such as a terminal's spinner); focus a
workspace switch brings is left out (windows are sliding, the indicator plays), and quick focus
changes play once. Skipped: windows on a hidden workspace or
below 32 px, a fifth burst at once, and captures Hyprland does not answer within 300 ms. A
window ruled `no_screen_share` captures as Hyprland's "denied" picture, and with
`ecosystem:enforce_permissions` Hyprland asks before the first capture.

**Filling.** On `closewindow` the service compares the tiled windows on that workspace with
where they sat (a layout it reads on every open, focus change, `movewindowv2` and
`changefloatingmode`); the ones that moved or grew get the border burst (`fillStrength`) once
they have arrived, `moveMs` later. It sets Hyprland's `windowsMove` animation to `moveMs`
(again after each `configreloaded`), so the space is taken back quickly;
`moveMs = 0` leaves the config's own. The focus change a close brings is left to the fill, and
focus moving to a window on another workspace (another monitor) plays nothing. A closing window
fades out at full size (`windowsOut`, `popin 100%`, with `open`). Window bursts adapt to the
window's size: a small one glitches at its own scale (bands and blocks from 8% of its height),
a large one keeps the menu's grain (at most `unit`, 60 logical px, about two menu rows), tears
sideways no further than a menu-wide panel would (`Spread.reach`) and gets blocks per area like
the menu (`Spread.density`, times `density`). `spread` (0.5) scales all of the movement.

**Runtime settings.** `~/.config/hydrix/glitch.conf` (`$XDG_CONFIG_HOME`) holds the active
values of everything that changes without a rebuild: `key = value` lines, each with a comment
naming its declared value and option (`windows.unit = 80  # declared: 60 (windows.unit)`). Keys:
`bursts`, `indicator.show_ms`, `indicator.fade_ms`, `notifications.scale`,
`notifications.show_ms`, `launcher.strength`, `launcher.open_frames`, `launcher.close_frames`,
`windows.strength`, `windows.focus_strength`, `windows.focus_frames`, `windows.fill_strength`,
`windows.spread`, `windows.unit`, `windows.density`, `windows.move_ms`. The menu reads it at
every open, the service before anything it shows. Edit it by hand or with `hydrix glitch set`
(`hydrix glitch notify size +|-` for the notification size), then move the values worth keeping
into the config: with `localSettings` (default on) every home-manager activation (rebuild,
boot) writes it from the declared values again, keeping an edited file as `glitch.conf.bak`
([§ Config files](#config-files)). What is switched on (surfaces, window kinds) stays declared.

**Bursts at runtime.** `hydrix glitch off` writes `bursts = off`: workspace names,
notifications, the menu and whole-window openings keep their timing and fades with clean
frames; window border and focus bursts, which only draw the glitch, show nothing. The lock
screen follows at its next lock: its title is re-rendered (an `onToggle` hook), clock, date
and blocks render clean frames (`frames`/`framesRaw` read `bursts`), and a lockscreen can
turn its field's bursts off from `tools.cli get bursts`. The login title and the splash keep
the declared value. `onToggle` runs further hooks with `on`/`off` for surfaces built from
files, such as a stylesheet with and without its bursts; an activation that changes
`bursts` back runs them too. `on` and `toggle` work the same way.

---

## Font System

A font is three settings, in `hydrix.graphical.font`:

```nix
{
  hydrix.graphical.font = {
    family = "JetBrains Mono";        # Default: "Iosevka"
    package = pkgs.jetbrains-mono;    # Default: pkgs.iosevka-normal
    size = 11;                        # Default: 11
  };
}
```

`package` is installed on the host and in every VM with the graphical environment (null
when another package installs the family). Add more fonts with `fonts.packages`, which merges
with Hydrix's (or `font.extraPackages`). DejaVu and Noto Color Emoji are always installed as
fallbacks.

### One size

Every size follows `font.size`, in Hydrix `theming/options.nix` (`font.pxFor`):

| Surface | Size |
|---|---|
| Alacritty, GTK apps | `size` points |
| QuickShell bar, dashboard, launcher, popups | `size * 4/3` px, times `relations.quickshell` |
| Notifications (QuickShell, swaync) | `size * 4/3` px, times `relations.notifications` |
| Firefox page text | `size * 4/3` px, times `relations.firefox` |
| Firefox header | `size * 1.9` px |
| Lockscreen blocks | `size * 1.5` px |
| GRUB, Plymouth | `size * 4/3 * scaling.hyprInternalScale` px |

`size * 4/3` is the pixel size of `size` points, so a terminal, the bar and Firefox read the
same. `relations` are optional, one multiplier per surface (unset: 1.0); other keys warn.
`overrides` sets a fixed size for one app (`alacritty`, `firefox`, `firefoxHeader`).
GRUB draws at its own resolution (`hydrix.hardware.grub.gfxmodeEfi`), so a machine whose boot
resolution differs from the desktop's sets `hydrix.grub.theme.fontSize` (Plymouth's
`fontSize` follows it) in its machine file. The lockscreen clock (`lockscreen.clockSize`)
and the splash title are design sizes of their own.

### Boot Font

GRUB and Plymouth draw in the system font too. `hydrix.grub.theme.fontPackage` and
`fontName` default to `font.package` and `font.family` (Iosevka when `font.package` is null),
and `hydrix.plymouth`'s font options follow GRUB's. At build time
(`theming/boot/boot-font.py`) fc-scan lists every face under `share/fonts` in the package and
picks the family's upright face nearest Regular and its Bold: a bold face of the family, else a
family named `<family> Bold` or `<family>Bold` (Cozette ships `CozetteVectorBold`), else
Regular again. Static files beat variable ones, which are cut to the chosen instance. When the
package has no scalable face of the family (a bitmap font such as Tamzen), Iosevka is used. The
copies are renamed to `fontName` with Regular and Bold styles: grub-mkfont names a font
`<family> Regular|Bold <size>` from the file's family and bold flag, and `theme.txt` asks for
exactly those names, so the selected entry and the title never fall back to another font.

What was picked, and why, is in `/etc/hydrix/boot-font/grub.txt` (and `plymouth.txt`).
To check it after a rebuild:

| Command | Shows |
|---|---|
| `cat /etc/hydrix/boot-font/grub.txt` | the files used, and the override below |
| `hydrix preview grub` | the boot menu as GRUB draws it: a copy of the installed `/boot` booted in QEMU, the screenshot shown fullscreen until any key or click (`hydrix.grub.theme.preview = true`) |
| `hydrix preview splash` | the splash in a window, with only the boot font, as in the initrd (`hydrix.plymouth.preview = true`) |

When the scan picks the wrong files, or fails, set them by hand, in the machine file or
`layers/hosts.nix`. Find the family and files with
`fc-scan --format '%{family}\t%{style}\t%{file}\n' $(nix build --no-link --print-out-paths nixpkgs#<font>)/share/fonts`:

```nix
{
  hydrix.grub.theme = {
    fontPackage = pkgs.cozette;
    fontName = "CozetteVector";           # the family embedded in the files
    fontFileNames = {                     # relative to share/fonts/truetype
      regular = "CozetteVector.ttf";      # "../opentype/X.otf" for other folders
      bold = "CozetteVectorBold.ttf";
    };
  };
}
```

`hydrix preview grub` runs after a rebuild, before a reboot. It reads `/boot` (with sudo when
the ESP is root-only) without writing to it, leaves out `kernels/` and `EFI/`, and copies the
rest onto a throwaway disk image whose FAT volume has the ESP's UUID, so `grub.cfg` finds its
theme, wal override and fonts the way it does at boot. GRUB comes from this system's build,
the firmware is OVMF, the screen is `boot.loader.grub.gfxmodeEfi`, and the copy's timeouts are
set to -1 so the menu stays up. A missing font or theme shows in the screenshot as it would at
boot. The screenshot is kept and shown fullscreen; any key or click closes it. Options:
`--out FILE.png` (default `~/.cache/hydrix/grub-preview.png`), `--boot DIR`, `--wait SECONDS`,
`--no-open` (save only).

Plymouth follows; the same keys under `hydrix.plymouth` give the splash a font of its own.
A pixel font is sharpest at whole multiples of its grid: set `hydrix.grub.theme.fontSize` (the
menu size; title 1.6x, hints 0.75x) to one, e.g. 26 for Cozette's 13 px.

### Trying a Font

`hydrix font try <nixpkgs font> [family] [--size N]` fetches a font package, lists the families
in it and opens a terminal in that font at `font.size` through a private fontconfig, so nothing
on the system changes. It prints the three settings to paste into your config. It works on the
host and in every graphical profile VM (Hydrix `theming/fonts/font-try.nix`):

- **In a VM** the package comes from `nixpkgs`, which the VM's flake registry points at the
  nixpkgs it was built from, fetched over the VM's own network (`nix build nixpkgs#<font>`).
  That is the same nixpkgs your config builds from, so the font you try is the one it installs,
  and an offline host needs nothing. The window shows on the VM's workspace.
- **On the host** it comes from your config's own system, evaluated offline; while the host is
  offline the fetch goes through the supply VM (`shard supply fetch <drv>`).

Tab completes the package (`hydrix font list`: font packages in that nixpkgs, by name, cached),
and a name it cannot find gets suggestions. In VMs, `hydrix` has `font` and, with
`packageSource`, `package` (Hydrix `shared/core/vm-cli.nix`).

### Host and VM Pipelines

Hyprland scales per monitor, so Alacritty and the other apps read their size from the
Nix-generated configs (build time) with no runtime DPI wrapper. Alacritty's `alacritty.toml`
leaves `font.normal.family` unset and resolves it through fontconfig's `monospace` alias,
which `theming/graphical/native-theme.nix` points at `font.family` (see "Stylix (Opt-in
Theming)" for what changes with Stylix). Firefox follows the compositor scale per monitor,
VM windows over waypipe included. VMs get the same configs and fonts from their own build.

### Updating Fonts

| Action | Host | VMs |
|--------|------|-----|
| Change `font.family` | `rebuild` (restart open Firefox) | `shard -r <vm>` (restart open Firefox) |
| Change `font.size` | `rebuild` (restart open Firefox) | `shard -r <vm>` (restart open Firefox) |
| DPI change (new monitor) | Automatic via Hyprland's per-monitor scale | N/A (waypipe forwards the rendered window) |

Firefox reads `user.js` and `userChrome.css` only at process startup (unlike `pywalfox` colors, which update live). When font preferences change while Firefox is running, home-manager activation prints a note and sends a desktop notification prompting you to restart Firefox without closing your tabs.

### Live Switch (shard switch)

`shard switch` performs a live config switch that includes home-manager activation. This means font changes in `alacritty.toml` are applied without VM restart. The host dumps nix store registration info to the VM before switching so home-manager can realise new store paths.

New terminal windows pick up the updated font. Already-running terminals keep their current font (alacritty inotify doesn't detect nix store symlink changes).

---

## MicroVM Management

### Commands

The `shard` CLI. Lifecycle operations work as either a word or a same-letter
flag; flags combine and run in the order given (`shard -bs surf` builds
then starts). Every other command is word-only.

```bash
# Lifecycle (flag | word, both always work)
shard -b <name>            | shard build <name>       # Build/rebuild VM image
shard -s <name>            | shard start <name>        # Start VM (polls PING→OK, then starts the waypipe tunnel)
shard -S <name>            | shard stop <name>         # Stop VM
shard -R <name>            | shard restart <name>      # Restart VM
shard -r <name>            | shard rebuild <name>      # Build + live switch (no restart)
shard -w <name> [path]     | shard switch <name> [path] # Live switch to (already-)built config
shard -W <name>            | shard switch-status <name> # Show live vs built configuration paths

# Applications (just press Super+Return on the VM workspace)
shard -a <name> <cmd>      | shard app <name> <cmd>    # Launch app in VM via waypipe
                             shard run <cmd>           # Launch app in the focused workspace's VM
shard -c <name>            | shard console <name>      # Serial console (headless VMs)
                             shard display [<vm>...]   # Connect VM display tunnels (reconnect the named ones)
                             shard display stop        # Stop the display services in every VM

# Status
shard -i [name]            | shard status [name]       # Show status
shard list                                             # List all VMs
shard -l <name>            | shard logs <name>         # View logs

# Data Management
shard backup create <name> [backup] # Back up all volumes (VM stopped; reflink on btrfs)
shard backup list [name]             # List backups
shard backup restore <name> <backup> # Restore a backup (VM stopped)
shard backup delete <name> <backup>  # Delete a backup
# Any shard command on a VM with backups warns about them on exit
shard -p <name>            | shard purge <name>        # Delete all data (fresh start)
shard gc                                               # List/delete orphaned VM directories (see below)

# Encrypted home volume
shard encrypt-setup <name>           # Manual pre-provision (build auto-sets this up if enabled)
shard -s <name>            | shard start <name>        # Prompts for passphrase, then starts normally
shard -S <name>            | shard stop <name>         # Stops VM and locks volume automatically
```

### Generations (`shard -g`)

Every `shard -b` that moves `current` records a generation in
`/var/lib/microvms/<vm>/generations/<N>/` (runner, the tier system for a tier VM, date). Each
one is a GC root in the host store and, for a tier VM, in its tier store, so going back needs
no rebuild. A VM built before generations existed becomes generation 1 at its next build.

```bash
shard -g list [vm]                        # default: what every start boots; running: what runs now
shard -g switch tor prev              # or a number, or latest
shard -g purge tor 3 4                # chosen generations
shard -g gc [vm ...] [-f]                 # keep only default, running and protected, then collect
shard -g unprotect router                 # release an infra VM's protected generation
```

**Protected generation (infra VMs).** When a headless VM or a supply VM starts and answers its
switch service (`STATUS`), the generation it runs becomes its protected one and the previous
protected one is released. The protected generation's record gets `chattr +i`, and so do two
small directories holding its GC roots, in the host store (`gcroots/microvm/protected-<vm>`) and,
for a tier VM, in its tier store (`gcroots/hydrix/protected-<vm>`); `chattr` does not apply to the
symlinks themselves. Pruning, `shard -g purge`, `shard -g gc` and `shard gc` keep it, and a
manual `rm -rf /var/lib/microvms/<vm>` stops at it, so the last build that booted always stays
startable (`shard -g switch <vm> <N>`). `shard -g unprotect <vm>` releases it. router-stable runs
no switch service, so it gets none.

`current` is always the newest build, the default: every start that does not ask for a
generation (autostart, `shard -s`, `shard -R`) boots it, and `shard -r` builds and switches to
it, like a host's newest generation. A VM only starts from the host: a reboot or poweroff
inside it stops it (`microvm@` restarts on failure only). `shard -g switch <vm> <N>` runs N
until the next start: live when N's kernel and initrd match the running VM, otherwise booted
once (`current` points at N only while the VM starts). The `running` marker comes from the VM's
live system (its switch service), so it is right after live switches too.

`hydrix.microvmHost.statusCommand` (an executable, default none) gets one line per stage of
`shard -s` and `shard -R`: `BOOTING <LABEL> VM` (`RESTARTING` on a restart), `<LABEL> VM BOOTED,
INIT WAYPIPE` or `<LABEL> VM BOOTED` (`STARTED` for headless VMs), `<LABEL> WAYPIPE ACTIVE`, or a
failure (`<LABEL> VM NOT RESPONDING`, `<LABEL> WAYPIPE NOT CONFIRMED`); `<LABEL> WAYPIPE RETRYING` when a
`waypipe-connect` cycle fails, after which shard keeps watching its retries for up to 90s. Only starts without
a terminal call it (the hydrix-apps VM menu, scripts); in a terminal shard's own output shows the stages.
The VM's registry key is in `HYDRIX_STATUS_VM` (`hydrix glitch say --vm`). It runs as the user calling shard, at most 2s per stage, and failures are ignored. While shard
watches, `waypipe-connect` keeps its `<LABEL> connected` notification in the history only
(`HYDRIX_NOTIFY_QUIET_UNTIL`); a tunnel that comes up after that (a later cycle, or `Tunnel live
(late)`: the VM connecting to a listener whose confirm window had passed, as an app launch does)
gets a visible one.

`hydrix.microvmHost.consoleCommand` (default none; `hydrix-glitch console` with
`hydrix.glitch.console`) gets a starting graphical VM's console under the same condition: shard
follows the VM's `microvm@` journal (`_SYSTEMD_UNIT`, read as the user) into its stdin, with the
VM's registry key as argument, from just before the start until its waypipe tunnel is up (or
the VM fails to answer), then closes it. shard's own waypipe steps and the `waypipe-connect` log
join the stream as `WAYPIPE:` lines; every side stops on its own after 180s. The lines are the VM's own
output, so `hydrix-glitch` drops escape sequences whole, keeps printable ASCII, cuts each line
(`console.chars`), takes at most 25 lines a second, and draws them only in their own small block
in that VM's border colors. A user who cannot read the system journal (not in `wheel`,
`systemd-journal` or `adm`) sees nothing.

Each VM keeps its newest `hydrix.microvmHost.keepGenerations` (default 10, the default
generation included; 0 keeps all): a build that records a new one drops the oldest roots.
`shard -g gc` drops every generation but the default and the running one (all VMs, or the
named ones), removes leftover roots in both stores (dropped or deleted generations, a tier
supply's own per-VM out-link), trims stopped tier VMs' views to their current system, then
collects garbage in the host store and, through each tier supply VM (`GC`), in the tier stores,
which nothing else collects. `shard -g` completes actions, VM names and generation numbers in
fish.

### Backups (`shard backup`)

A backup is a copy of a stopped VM's persistent volumes, restorable later over the live ones.

```bash
shard backup create dev before-upgrade   # name defaults to a timestamp (YYYY-MM-DD-HHMMSS)
shard backup list [dev]                  # name, creation time, size
shard backup restore dev before-upgrade  # lists what it replaces, asks for 'yes' (-f skips)
shard backup delete dev before-upgrade   # asks for 'yes' (-f skips)
```

**What is copied:** every regular `*.qcow2`, `*.luks` and `*.img` file in
`/var/lib/microvms/<vm>/` (home, `docker.qcow2`, `storage.qcow2`, NetworkManager state, ...)
except `nix-overlay.qcow2`, which is rebuilt from the store. `home.luks` is copied as the
encrypted container, so a backup of an encrypted VM stays encrypted at rest and needs no
passphrase. The `.qcow2` names are historical: microvm.nix creates raw ext4 images, which is
why internal qcow2 snapshots cannot work and backups copy whole files instead.

**Where:** `/var/lib/microvms/.backups/<vm>/<name>/`, each holding the volume files and a `meta`
file (creation time, bound engagement). The `<vm>` directories are world-listable so any
`shard` command can count backups without sudo; each backup directory is root-only (`0700`).
The leading dot keeps `.backups` out of `shard gc`.

**How the copy works:** `cp --reflink=auto`, with ownership, mode and timestamps preserved.

| Filesystem under `/var/lib/microvms` | Create and restore |
|---|---|
| btrfs (`@microvms` subvolume, fresh installs) | Instant reflink: the backup shares blocks with the live volume and only diverging blocks take space |
| ext4 (migrated installs) or other | Full copy that keeps holes, so it costs the data actually written; a free-space check runs first |

On btrfs a backup is a rollback point, not protection against losing the disk, since it shares
storage with the volume it came from. `@microvms` is mounted `nodatacow`, so every file there is
NOCOW and btrfs can clone between them (it refuses to clone between NOCOW and COW files; on a
custom layout where only some volumes have `chattr +C`, `cp` silently falls back to a full copy).
The first write to a shared block of a NOCOW file is copied once, a small fragmentation cost.

**Safety rules:**

- Create and restore refuse while the VM runs or its LUKS mapping (`/dev/mapper/vm-<vm>-home`)
  is open: volumes are only consistent with the VM stopped.
- Create writes into `<name>.partial/` and renames it when every file is copied, so an
  interrupted backup never lists; leftovers are removed on the next create for that VM.
- Restore copies each volume next to the live one (`<file>.restore-tmp`) and renames it over
  the original. Live volumes missing from the backup are left alone with a warning, and a
  mismatch between the backup's home (`home.qcow2`/`home.luks`) and the built VM's encryption
  setting is flagged before the prompt.
- Task slots: the backup records the engagement bound to the slot, and restore refuses unless
  that same engagement is bound now, so one engagement's data never lands in another's slot.
- `shard -p` and `shard pentest end` leave backups alone; `shard gc` does not touch them either,
  so backups of a removed VM stay until deleted with `shard backup delete`.

**Accumulation warning:** every `shard` command that names a VM (any flag or word form,
shorthand or engagement name) ends with a line per touched VM that has backups:

```
:: microvm-dev-<serial> has 2 backups (oldest 2026-10-13): shard backup list microvm-dev-<serial>
```

`backup create` shows it too; `backup list`, `restore` and `delete` do not, since they already
show the backups. The notice is collected as names resolve and printed from an `EXIT` trap, so it
appears after the command's own output, and it never changes the command's exit status.

### Cleaning Up Orphaned VM Directories (`shard gc`)

`/var/lib/microvms/<name>/` directories are never deleted automatically - renaming a
profile, removing one from `hydrix-config/profiles/`, or one-off test VMs all leave
behind a directory with no corresponding `nixosConfiguration` anymore. `shard gc`
finds and (with confirmation) removes them:

```bash
shard gc          # Dry-run: lists orphaned directories with size + last-modified date
shard gc --force  # Skip the confirmation prompt
```

**How it decides what's orphaned:** it evaluates `nix eval .#nixosConfigurations
--apply builtins.attrNames` (cheap - just enumerates flake output keys, no build) and
diffs that against `ls /var/lib/microvms/`. Any directory whose name isn't a currently
declared VM is flagged. This means removing a profile's directory under
`hydrix-config/profiles/<name>/` and rebuilding is enough - its old
`/var/lib/microvms/microvm-<name>-<serial>/` state is automatically caught on the next
`shard gc` run, with no manual bookkeeping needed.

Deliberately **on-demand only** - no timer, not part of `rebuild` - the same reasoning
`shard purge` already follows: VM data shouldn't disappear without a human explicitly
asking. It will stop a matching VM first if one happens to still be running under an
orphaned name before removing its directory.

### sudo in Profile and Task VMs

The VM user logs in automatically, but `sudo` needs a password (`hydrix.vm.sudoPasswordFromHost`,
on in every profile and task microVM). Per VM, first match wins:

1. **The machine config's** `hydrix.microvmHost.byName.<vm>.sudoPassword`: a crypt(3) hash
   (`mkpasswd -m yescrypt`), or `"followHost"` for the host user's current hash (read from the
   host's `/etc/shadow`, so a `passwd` on the host reaches the VM at its next start). The host
   writes it at every VM start to `/run/hydrix-secrets/<vm>/sudo/hash` (`hydrix-vm-sudo-hash`,
   a `microvm@` ExecStartPre), root-only inside the VM. A change: `rebuild`, `shard -R <vm>`.
2. **The profile's** `hydrix.user.hashedPassword`: part of the VM build, so only `shard -bR <vm>`
   after a change, but every process in that VM can read it from the store (a strong password
   is what holds against offline cracking).
3. **The machine default** `hydrix.microvmHost.sudoPasswordDefault` (a hash or `"followHost"`):
   the installer sets it from the user password.
4. **None:** the user stays locked, so no sudo (fail closed). Autologin and the host's control
   over vsock (which runs as root in the VM) are unaffected.

`hydrix-sudo-password` in the VM applies the result at each boot (the VM's `/etc` is rebuilt
every boot). The user reads the journal through the `systemd-journal` group, without sudo. Give
VMs that run untrusted code (pentest, task slots) their own password: malware there could fake
a sudo prompt and capture what you type. A VM's root still owns that VM; what keeps it from the
rest is the host side: a read-only store share enforced by virtiofsd, its own store view, the
router's isolation between VM networks, and vsock commands that only go from host to VM.

Repo views (`hydrix.microvmHost.byName.<vm>.repos`) hide `hydrix.repos.hiddenPaths` (default
`secrets/master-age-key.age`, the passphrase-encrypted master key, the one secret in the repo
open to an offline attack); sops files are encrypted to the master key and stay visible.

### Encrypted Home Volumes

Persistent home volumes can be LUKS-encrypted so data is locked at rest whenever the VM is not running. The passphrase is prompted as part of `shard start`, no separate unlock step needed.

**How it works:**

- `shard encrypt-setup` creates a raw LUKS2 container (`home.luks`) in `/var/lib/microvms/<name>/`
- `shard start` runs `cryptsetup luksOpen` before QEMU starts, presenting `/dev/mapper/vm-<name>-home` to the VM
- `shard stop` runs `cryptsetup luksClose` after the VM halts - data is locked immediately
- A VM that stops itself (poweroff or reboot inside it) is locked too: `microvm@`'s
  `ExecStopPost` closes `vm-<vm>-home` after a clean stop. After a crash it stays open, since
  systemd restarts the VM. So `shard -R` asks for the passphrase again
- If the host is powered off mid-session, the container is locked automatically on reboot (the mapper device never persists across boots)

**Enabling encryption for a VM:**

```bash
# 1. Stop the VM if running
shard stop pentest

# 2. Create the LUKS container (prompts for passphrase, formats ext4 inside)
shard encrypt-setup pentest

# 3. Enable in your VM profile (hydrix-config/profiles/pentest/default.nix):
#    hydrix.microvm.encryption.enable = true;

# 4. Rebuild to point the VM at the encrypted volume
shard build pentest

# 5. Start - passphrase prompt appears before QEMU launches
shard start pentest
```

**Notes:**

- Any existing `home.qcow2` is **not** migrated - it remains on disk and can be mounted manually for data recovery (see below), then deleted once you've confirmed the encrypted volume is working
- `shard backup` covers `home.luks` too: it is copied still encrypted, with the VM stopped and the mapper closed
- On **btrfs** hosts: disable copy-on-write on the container file to prevent fragmentation: `sudo chattr +C /var/lib/microvms/<name>/home.luks` (must be set before first write)

**Recovering data from the old qcow2:**

```bash
sudo modprobe nbd
sudo qemu-nbd --connect=/dev/nbd0 /var/lib/microvms/<name>/home.qcow2
sudo mount /dev/nbd0 /mnt
# copy files as needed
sudo umount /mnt
sudo qemu-nbd --disconnect /dev/nbd0
```

### Profile VMs

Declared in `hydrix-config/profiles/<name>/meta.nix`, auto-discovered by the flake, tracked in `/etc/hydrix/vm-registry.json`. All values are user-configurable.

**Convention: CID = subnet last octet = workspace.**

| Name | CID | WS | Bridge | Subnet | Persistence |
|------|-----|----|--------|--------|-------------|
| `pentest` | 102 | 2 | br-pentest | 192.168.102 | persistent, LUKS-encrypted |
| `surf` | 103 | 3 | br-surf | 192.168.103 | 10GB home |
| `comms` | 104 | 4 | br-comms | 192.168.104 | persistent |
| `dev` | 105 | 5 | br-dev | 192.168.105 | 50GB + 20GB docker |
| `tor` | 106 | 6 | br-tor | 192.168.106 | Ephemeral |

Each is actually its own per-machine `microvm-<name>-<serial>` nixosConfiguration - see
[§ VM Naming and Machine Identity](#vm-naming-and-machine-identity).

**Docker** is opt-in per profile: `hydrix.microvm.docker.enable = true` (dev and pentest in the
templates; `vm/microvm/docker.nix`). It starts on demand (`sudo systemctl start docker`) and
runs through sudo (no docker group). The VM's root is tmpfs, so its data gets a persistent
`docker.qcow2` (`docker.volumeSize`, default 20GB, thin); with an encrypted home it goes to
`/home/.docker` inside the LUKS volume instead, so containers never land on a plain disk;
without persistence it stays in RAM.

Custom profiles start at CID 107+. Use `hydrix profile new <name>` to scaffold one.

**Adding a new profile VM:**

```bash
# Scaffold new profile (auto-discovers next free CID/workspace)
hydrix profile new myprofile

# Creates:
#   profiles/myprofile/meta.nix     # CID, bridge, subnet, workspace, label, focusBorder
#   profiles/myprofile/default.nix  # NixOS config (imports, resources, colorscheme)
#   profiles/myprofile/packages.nix # Package declarations
# Also runs: git add profiles/myprofile/
```

The flake auto-discovers any profile directory that contains `meta.nix` - no manual wiring in `flake.nix` required.

**Then complete the integration manually:**

1. Declare the VM in `machines/<serial>.nix` (optional - only needed to change a default
   like autostart/secrets/encryption; the VM builds and runs with no entry here at all):
```nix
hydrix.microvmHost.byName.myprofile = { autostart = false; };
```

2. Customise `profiles/myprofile/default.nix` - set colorscheme, RAM/vCPUs, packages.

   Optionally set a custom hostname (what you see at the shell prompt inside the VM).
   The default is the profile name suffixed with `-vm` (e.g. `myprofile-vm`).
   This only affects the internal hostname - host scripts, window titles, and storage paths
   always use the nixosConfiguration key, which is per-machine
   (`microvm-myprofile-<serial>`, see
   [§ VM Naming and Machine Identity](#vm-naming-and-machine-identity)):

   ```nix
   hydrix.vm.hostname = "my-custom-name";
   ```

3. If the profile needs a Mullvad VPN tunnel, add to `machines/<serial>.nix` (or `modules/graphical.nix`):
```nix
hydrix.router.vpn.mullvad.assign.myprofile = "<node>";   # a node from hydrix vpn list
```

4. Rebuild in order - router and transfer VM have their TAP interfaces baked into the QEMU runner at build time, so they need a full restart to pick up the new bridge:
```bash
rebuild                       # host: creates br-myprofile, updates tapLookupScript + vm-registry
shard rebuild router transfer      # router picks up new subnet TAP; transfer VM picks up new bridge leg
shard build myprofile
shard start myprofile
```

**What is auto-wired after `rebuild`** (no manual action needed):
- `br-myprofile` bridge created and firewall-trusted
- Router gets a TAP and dnsmasq entry for the new subnet (from `routerTap` in meta.nix)
- TAP→bridge mapping in `tapLookupScript` (the `mv-myprofile*` glob covers all TAPs)
- `vm-registry.json` updated at activation (workspace, CID, subnet \- the status bar and focus daemon read from there)
- `hydrix-switch` and `shard router status` include the new bridge

### Infrastructure VMs

Infrastructure VMs fall into two categories:

**Framework-fixed** - defined in Hydrix modules, reserved CIDs, not in `profiles/`. Do not assign these CIDs to profile or user infra VMs.

| Name | CID | Purpose |
|------|-----|---------|
| `microvm-router` | 200 | WiFi VFIO passthrough |
| `microvm-router-stable` | 201 | Break-glass fallback router |
| `microvm-supply` | 210 | Lockdown-mode nix builds |

**Template-based** - declared in `hydrix-config/infra/<name>/`, auto-discovered by the flake. Hydrix provides a starting template; the user owns the config. Reserved CIDs: do not reuse these for profile or custom infra VMs.

| Name | CID | Purpose |
|------|-----|---------|
| `microvm-usb` | 209 | Safe USB storage handling |
| `microvm-git` | 211 | Lockdown-mode git push/pull |
| `microvm-transfer` | 212 | Encrypted inter-VM file transfer |
| `microvm-vault` | 213 | Offline KeePassXC password database (`hydrix.passwords`) |
| `microvm-inbox` | 214 | Secure host file inbox/outbox via virtiofs |
| `microvm-supply-profile` | 216 | Builds the profile store tier |
| `microvm-supply-infra` | 217 | Builds the infra store tier |

### Tor Hardening (tor profile example)

The `tor-hardening.nix` module provides Tor anonymity hardening for VMs. Import it in your VM profile and configure:

```nix
# profiles/tor/packages.nix
{ config, lib, pkgs, ... }: {
  imports = [
    ../../modules/tor-hardening.nix  # Tor hardening module
  ];

  hydrix.tor.hardening = {
    enable = true;
    level = "moderate";              # minimal | moderate | paranoid
    bridgeType = "obfs4";            # none | obfs4 | meek-azure | snowflake

    # Get bridges: email getobfs4bridges@torproject.org with body "obfs4"
    customBridges = ''
      Bridge obfs4 1.2.3.4:443 0000000000000000000000000000000000000000 iat-mode=0
    '';
  };

  services.tor = {
    enable = true;
    client = {
      enable = true;
      socksPort = 9050;
    };
  };
}
```

**Features:**
- **Pluggable bridges** - obfs4, meek-azure, snowflake for bypassing censorship
- **Three privacy levels** - minimal/moderate/paranoid trade-offs
- **Firefox hardening** - disables telemetry and fingerprinting
- **No-swap enforcement** - prevents memory forensics via hibernation
- **Bridge helper** - `fetch-tor-bridges` command to get bridges from torproject.org

**Built-in infra VMs.** Hydrix ships the infra VMs (`vm/microvm/infra/builtin.nix`: CID, TAPs,
subnet, store tier, wiring). The core set (router, router-stable, gate, supply,
supply-profile, supply-infra) is always built. The optional ones are built when a machine turns
them on, and each machine registers and runs only its own:

```nix
# modules/vms.nix (or machines/<serial>.nix)
hydrix.infra = {
  transfer.enable = true;     # CID 212, encrypted transfers between VMs
  git.enable = true;      # CID 211, git push/pull with the GitHub key
  inbox.enable = true;     # CID 214, transfer VM -> ~/vm-inbox (needs transfer)
  usb.enable = true;  # CID 209, USB storage handling
  vault.enable = true;        # CID 213, offline KeePassXC
};
```

`infra/<name>/default.nix` adds your settings on top of a built-in VM (router DNS and packages,
the supply VM's `localInputs`, the vault's `keyFile`). A config that still declares a built-in VM
itself with `infra/<name>/meta.nix` keeps building it from its own files, with a warning.

**Adding a new user infra VM** (no `~/Hydrix` changes needed):

1. Create `infra/<name>/meta.nix` (a name Hydrix does not ship):
```nix
{
  vsockCid = 214;               # unique - avoid reserved CIDs above
  subnet   = "192.168.214";    # unique /24 prefix
  tapId    = "mv-myinfra";
  tapMac   = "02:00:00:02:xx:01";  # unique; 06/07 role bytes are the routers' (see Router NIC table)
  tapBridges = { "mv-myinfra" = "br-myinfra"; };
  # routerTap = "mv-router-myinfra";  # add if the VM needs internet via the router
}
```

2. Create `infra/<name>/default.nix` - standard NixOS module; `mkInfraVm` provides the headless base.

3. Declare in `machines/<serial>.nix`:
```nix
hydrix.microvmHost.byName.myinfra = { enable = true; };
```

4. Rebuild and start:
```bash
rebuild                              # creates bridge, configures TAP wiring, writes registry
shard rebuild router                   # only needed if routerTap was declared
shard build microvm-myinfra
shard start microvm-myinfra
```

If `routerTap` is set, the flake feeds it into `extraNetworks`, which automatically wires a router TAP and routes that subnet - no changes to router config required. If omitted, the VM is isolated and only reachable from other VMs sharing its bridge (like usb).

### VM Panel

Mod+M opens the VM panel (start, stop, console, apps, generations); `shard` does the same
from a terminal.

The TUI's MicroVM menu includes task slots. Task slots display their bound engagement name and offer a **Snapshots** sub-menu when stopped.

### Task Slots (per-engagement VMs)

For work that benefits from isolation per target or engagement, Hydrix supports **task slots**: a pool of generic VMs, built once, that named engagements are bound to at runtime without a host rebuild.

**How it works:**
- All slots come from one block in `hydrix-config/tasks/default.nix`, expanded by Hydrix (`lib/task-slots.nix`) for `hydrix.lib.mkFlake` and the transfer VM. Slot N gets CID = subnet last octet = `baseCid + N - 1`. Like every other profile/task VM, each slot is a per-machine `microvm-<profile>-task<N>-<serial>` nixosConfiguration (see [§ VM Naming and Machine Identity](#vm-naming-and-machine-identity)); use the short `taskN` form, it always resolves correctly.
- Every slot is its own network: bridge `br-taskN`, subnet `192.168.<cid>.0/24`, router TAP `mv-router-taskN`, passed to the host and both routers as `extraNetworks`. The router's auto-generated inter-bridge drop rules therefore isolate each slot from every other VM network, including the other slots and the base profile VM.
- An engagement is only a name bound to a slot. Bindings live in `~/.local/share/hydrix/engagements.json` and archived volumes in `/var/lib/microvms/.engagements/<name>/`, both outside the flake, so engagement names never reach git or the nix store.

**Declaring slots** (`hydrix-config/tasks/default.nix`):

```nix
{
  count = 3;           # task1..task3, max 9 (TAP glob mv-taskN* and the 15-char interface limit)
  baseCid = 115;       # task1 = 115, task2 = 116, task3 = 117
  profile = "pentest"; # base profile every slot builds on; workspace and border follow it
  secrets = [];        # hydrix secrets delivered to every slot, e.g. ["burp"]
  module = {lib, ...}: {           # applied to every slot
    hydrix.microvm.persistence.homeSize = 20480;
    hydrix.microvm.encryption.enable = true;
    # hydrix.vm.hostname = lib.mkForce "Win-aabbcc1122";  # mkForce: pentest sets it plainly
  };
  overrides = {};      # per-slot additions, e.g. task2 = {hydrix.microvm.persistence.homeSize = 51200;};
}
```

Changing `count` or `baseCid` needs `rebuild` (bridges, registry), then `shard -bR router transfer` (new subnets and TAPs), then `shard -b taskN` for new slots. To give slots VPN egress, add their `br-taskN` bridges to the router's Mullvad bridge map.

**Engagement workflow:**

```bash
shard pentest task1 google        # bind 'google' to slot 1 (no rebuild)
shard pentest google              # or: first free slot (long form: shard pentest start google --slot 1)
shard -b google                   # build; the first build sets up the encrypted volume
shard -s google                   # the engagement name works anywhere a VM name does
shard -a google alacritty

shard pentest end google          # stop, archive the volume, free the slot
shard pentest task2 google        # resume the archived data into any free slot
shard pentest purge google        # delete an engagement's data, active or archived
shard pentest list                # slots, bindings, labels, archived engagements
```

`shard -b`, `-s`, `-R` or `-r` on a stopped slot with no engagement, run at a terminal, asks
`Engagement name for task2 (empty: leave unbound)` and binds the answer as
`shard pentest task2 <name>` would. If the slot already holds an unbound volume (built or
started while unbound), the prompt says so and the name keeps that volume (`--adopt`). An
empty answer leaves the slot unbound; scripts and other non-interactive runs are never asked.

`end` moves the slot's home volume (qcow2 or LUKS container) into the archive, so the slot starts empty for the next engagement. Binding refuses a slot that still holds an unbound volume: `--adopt` binds that volume to the new engagement instead, `shard -p taskN` deletes it. Engagement names are lowercase letters, digits, `-` and `_`, and cannot shadow a VM name or `shard pentest` subcommand.

**Window labels:** a bound slot's windows show its engagement, not the slot: `[pentest-google]`
instead of `[pentest-task1]` (`<profile>-<engagement>`). The same label names its clipboard
group, its notifications (`[pentest-google] summary`) and its row in `shard -i` and
`shard pentest list`. The registry key stays the VM's identity everywhere else (units, sockets,
vsock, build-time rules), so binding never needs a rebuild:
- `hydrix-vm-label <key>` (Hydrix `theming/wm/hyprland/waypipe.nix`) resolves the label: the
  key, or `<profile>-<engagement>` for a bound task slot. A label that would equal another
  registry key falls back to the key.
- `waypipe-connect` takes the label when it connects, sets the title prefix `[<label>] ` and
  records `label -> key` in `$XDG_RUNTIME_DIR/hydrix-vm-labels/<label>` (removed on disconnect).
  Border, focus and notification code map a label back to its key there, so colours still come
  from the slot's registry entry.
- Window rules for labels that differ from their key (workspace, the VM guard rules, the VM
  border) go to `~/.config/hypr/vm-labels.lua`, required by `hydrix-generated.lua`, and are
  applied at once with `hyprctl eval`. The file is rewritten on every connect and disconnect,
  so the rules survive `hyprctl reload` and vanish with the connection.
- A rebind takes effect at the next connection (`shard -R`, or a waypipe reconnect).

**Task slot table** (defaults):

| Slot | Real per-machine name | CID | TAP | Bridge | Subnet |
|------|-----------------------|-----|-----|--------|--------|
| `task1` | `microvm-pentest-task1-<serial>` | 115 | `mv-task1` | `br-task1` | 192.168.115 |
| `task2` | `microvm-pentest-task2-<serial>` | 116 | `mv-task2` | `br-task2` | 192.168.116 |
| `task3` | `microvm-pentest-task3-<serial>` | 117 | `mv-task3` | `br-task3` | 192.168.117 |

**When libvirt is better:**
- Engagement needs elastic disk beyond the fixed qcow2 max size
- Lab environment (Windows, Active Directory, multi-machine networks)
- RAM snapshots (suspended mid-session state)

### Transfer VM (Encrypted Inter-VM Transfer)

The transfer VM (`microvm-transfer`, CID 212, fixed infra) is an encrypted jump host for moving files between VMs. It has direct L2 TAP connections to each bridge you grant it access to, so it can reach VMs without going through the router. Source and destination IPs are derived at runtime from the VM registry (`subnet + .10`).

Nothing is written to disk in transit: the data streams from the source VM, through the transfer VM, into the destination as one encrypted stream, so a transfer's size is limited only by free space on the destination (checked before anything is sent). The protocol is `vm/dev/xfer.py` (`hydrix.microvm.xfer`), shared by the per-VM agent (`vm/dev/transfer-agent.nix`, vsock 14506) and the transfer VM (vsock 14505).

**Security model:**

- The stream is `age(zstd(tar))`: post-quantum ML-KEM-768 + X25519 key exchange (X25519 alone when the host's age is older than 1.3) and ChaCha20-Poly1305 over 64 KiB chunks, with the end of the stream authenticated, so any modified, reordered, replayed or truncated byte fails decryption
- The host generates a fresh age identity for every operation and keeps it in memory only. The source VM gets only the public recipient. The receiving VM gets the identity over vsock, as a second line on its agent connection, never in argv, environment or a file (it reaches `age` through a pipe)
- The transfer VM never holds a key: it relays ciphertext and cannot read or forge a stream (forging needs the recipient, which only the source gets)
- Only ciphertext crosses bridge networks. Port 8888 on each VM accepts only the transfer VM's IP (`.2` on that bridge), by firewall and again by the helper itself; the transfer VM accepts no inbound connections
- The receiver extracts into a staging directory (`<root>/.hydrix-xfer/`), creating only regular files and directories under the single top-level name the host asked for. Absolute paths, `..`, other top-level names and duplicates abort the transfer; links and special files are skipped with a warning
- The host moves the result into place (`COMMIT`) only after the source, transfer VM and receiver report the same ciphertext SHA-256. An existing `<dest>/<name>` is never overwritten: the receiver refuses before anything is sent
- Any failure, timeout (60s to connect, 120s without data) or Ctrl-C aborts every side and deletes staged data. One `shard transfer` operation runs at a time (host lock)
- Source files are never modified or moved
- The transfer VM is strictly a relay: no storage, no volumes (tmpfs root only). `shard transfer` starts it when needed and stops it when the transfer ends, even if it was already running, so it starts clean every time

**Transfer flow** (`shard transfer pentest/projects/report comms/pentest/`):

```
1. Host: age-keygen -> IDENTITY + RECIPIENT, transfer ID, in memory only

2. Host -> comms (vsock 14506): RECV <id> <name> <dest>  + IDENTITY on line 2
   comms checks ~/pentest/report does not exist, listens on 8888
   -> LISTENING FREE=<bytes>

3. Host -> pentest (vsock 14506): SEND <recipient> <path>
   pentest listens on 8888 -> LISTENING SIZE=<bytes>   (host checks SIZE <= FREE)

4. Host -> transfer VM (vsock 14505): RELAY <pentest-ip> <comms-ip>
   transfer VM connects to both and pipes bytes:
   pentest: tar | zstd | age -r RECIPIENT  ->  transfer VM  ->  comms: age -d | zstd -d | checked extract to staging
   each side -> OK SHA256=<ciphertext hash>

5. Host compares the three hashes, then -> comms: COMMIT <id> <sha256>
   comms re-checks the hash and renames staging -> ~/pentest/report

6. Host -> all three: ABORT (stops any helper, drops staging; no-op after a commit),
   then stops the transfer VM
```

**Agent roots**: paths are relative to `hydrix.transfer.agent.root` on each VM, the user's home by default. inbox roots it at its inbox (`~/vm-inbox` on the host), usb at the sandbox user's home.

**Setup**: turn the transfer VM on (`modules/vms.nix` or a machine config); add inbox for
transfers to `~/vm-inbox` on the host:

```nix
hydrix.infra.transfer.enable = true;
hydrix.infra.inbox.enable = true;   # optional
```

A profile stays out with `transferAccess = false;` in its `meta.nix`.

**Commands:**

```bash
# Move files between VMs (source files untouched)
shard transfer pentest/projects/report comms/pentest/
shard transfer dev/src/tool pentest/tools/

```

**Network layout:**

```
Host (age identity, orchestration)
 │  vsock 14505 → transfer VM (CID 212): RELAY/ABORT
 │  vsock 14506 → any regular VM, inbox or usb: SEND/RECV/COMMIT/ABORT
 │
Transfer VM (192.168.108.10 on br-transfer)
 ├── mv-xfer      → br-transfer       (192.168.108.10) [always]
 ├── mv-xfer-pent → br-pentest     (192.168.102.2)  [profile VMs, auto-discovered]
 ├── mv-xfer-surf → br-surf      (192.168.103.2)
 ├── mv-xfer-dev  → br-dev         (192.168.105.2)
 ├── mv-xfer-comm → br-comms       (192.168.104.2)
 ├── mv-xfer-tor → br-tor     (192.168.106.2)
 ├── mv-xfer-task1 → br-task1      (192.168.115.2)  [task slots, from tasks/default.nix]
 ├── mv-xfer-usb  → br-usb (192.168.209.2)  [usb, explicit]
 └── mv-xfer-inbox  → br-inbox    (192.168.214.2)  [inbox, explicit]

Profile/infra VMs: static .10 IPs on their bridge
 port 8888: one-shot transfer listener (send or receive), transfer VM IP only
 vsock 14506: vm-transfer-agent (receives host SEND/RECV/COMMIT/ABORT commands)
```

The transfer VM's TAP list is **auto-discovered** at build time (Hydrix `vm/microvm/infra/builtin.nix`) from `profiles/*/meta.nix`, the task slots, and usb and inbox when those are built. Adding a new profile automatically adds a new TAP after rebuilding the transfer VM.

### Transfer VM - Implementation Details

Two cooperating agents handle all file operations:

**Transfer VM orchestrator** (`vm/microvm/infra/transfer-relay.nix`, wired by `vm/microvm/infra/builtin.nix`, vsock 14505) - multi-homed, one TAP per participating VM. Every profile takes part unless its `meta.nix` sets `transferAccess = false` (tor does); every task slot and, when built, usb and inbox take part too. The TAP name, MAC address and `.2` IP are derived from each VM's meta at build time, so a new profile joins without any other change.

**Per-VM agent** (`vm/dev/transfer-agent.nix`, vsock 14506) - runs inside every profile VM, and in inbox and usb (`transferAgent = true` in their `meta.nix`). Handles `SEND`, `RECV`, `COMMIT`, `ABORT` on behalf of the host. Opens port 8888 exclusively to the transfer VM's `.2` address on the VM's own bridge subnet - that address is derived from `vmSubnet` in the VM's config, which itself comes from `meta.nix`. No hardcoded IPs anywhere in the per-VM agent.

**What is dynamic vs explicit:**

| Thing | How it's determined |
|-------|-------------------|
| Which VMs participate | Every profile without `transferAccess = false`, every task slot, usb and inbox when built |
| TAP names, MACs, IPs for those VMs | Fully dynamic - derived from each VM's meta at build time |
| Bridge attachment (`tapBridges`) | Auto-derived from the same list |
| Port 8888 firewall rule (per VM) | Dynamic - uses `vmSubnet` from that VM's own config, traced back to `meta.nix` |

Traffic between the transfer VM and profile VMs never touches the router. The transfer VM reaches each profile VM directly over the shared bridge via its dedicated per-bridge TAP.

### Inbox VM (Host File Inbox)

`microvm-inbox` (CID 214) is a minimal infra VM that bridges the encrypted file transfer system to the host filesystem. It has no internet access and no persistent storage of its own, its only writable surface is a virtiofs share pointing at `~/vm-inbox/` on the host.

**Security model:**

- Regular VMs have no direct host filesystem access whatsoever
- Only inbox can write to the host, and only to `~/vm-inbox/` - blast radius is one directory
- Every write is host-started (`shard transfer ... inbox/`); the stream, authored by the
  source VM, is unpacked with checks (regular files and directories only, no owners or permissions,
  into staging first), the share's virtiofsd cannot create device nodes, and `/home` is mounted
  `nosuid,nodev` on the host
- Files arrive at inbox age-encrypted and stay in staging until the host has matched the
  SHA-256 reported by the source, the transfer VM and inbox
- Port 8888 accepts connections only from the transfer VM (`192.168.214.2`), enforced by nftables

**VM → Host** (`shard transfer surf/wallpapers/Sunset.png inbox/wallpapers`):

```
surf VM  →  [encrypted, br-surf]  →  transfer VM  →  [encrypted, br-inbox]  →  inbox VM
                                                                                           │
                                                                                     virtiofs (rw)
                                                                                           │
                                                                                    ~/vm-inbox/wallpapers/
```

The standard `shard transfer` protocol is used unmodified: inbox runs the same transfer agent as every other VM (vsock 14506), with `hydrix.transfer.agent.root` set to the inbox.

**Host -> VM** (drop a file into `~/vm-inbox/`, then transfer out):

```bash
cp ~/somefile.txt ~/vm-inbox/
shard transfer inbox/somefile.txt pentest/
```

The same agent handles `SEND`, so inbox can act as a transfer source.

**Commands:**

```bash
# VM -> Host
shard transfer <src-vm>/<path> inbox/            # extract to ~/vm-inbox/
shard transfer <src-vm>/<path> inbox/<subdir>    # extract to ~/vm-inbox/<subdir>/

# Host -> VM (drop file into ~/vm-inbox/ first)
shard transfer inbox/<filename> <dst-vm>/<path>
```

**Enable in your machine config** (included in the default template):

```nix
hydrix.microvmHost.byName.inbox.enable = true;

# Required: pre-create the inbox before virtiofsd starts
systemd.tmpfiles.rules = let u = config.hydrix.username; in [
  "d /home/${u}/vm-inbox 0755 ${u} users -"
];
```

**TAP/subnet/CID assignments:**

| Item | Value |
|------|-------|
| Bridge | `br-transfer` |
| Subnet | `192.168.108.0/24` |
| Transfer VM IP | `192.168.108.10` |
| Transfer VM per-bridge IP | `192.168.1xx.2` |
| Router leg | `192.168.108.253` |
| vsock CID | `212` |
| Home TAP | `mv-xfer` -> `br-transfer` |
| Router TAP | `mv-router-xfer` -> `br-transfer` |

### USB (microvm-usb)

Ephemeral VM for safely handling USB storage devices. The whole USB device is hotplugged into it (`hydrix usb attach`); the host kernel never binds USB storage, so this VM's kernel is the only one that parses the medium. It is isolated from all networks except the transfer VM.

**Network architecture:**

usb sits on a dedicated isolated bridge (`br-usb`) that has no router leg and no internet access. The transfer VM has a second TAP (`mv-xfer-usb`) on the same bridge, giving it direct L2 access to usb without going through the router. No other VM can reach usb.

```
Host
 │  vsock 14506 → usb (CID 209)   [SEND / RECV / COMMIT / ABORT]
 │  vsock 14505 → transfer VM    (CID 212)   [RELAY / ABORT]
 │
 │  br-usb (192.168.209.0/24, no router, no internet)
 │   ├── usb  (192.168.209.10)  mv-usb TAP
 │   └── transfer VM     (192.168.209.2)   mv-xfer-usb TAP
```

**Transfer flow (USB → VM):**
The standard transfer flow (see [Transfer VM](#transfer-vm-encrypted-inter-vm-transfer)) with usb as the source:
1. Host -> dest VM (vsock 14506): `RECV ...` with the age identity on line 2, dest listens on 8888
2. Host -> usb (vsock 14506): `SEND <recipient> usb/sda1/file`, usb listens on 8888
3. Host -> transfer VM (vsock 14505): `RELAY 192.168.209.209 <dest-ip>` streams the ciphertext across
4. Host compares the three SHA-256 values, then `COMMIT` on the dest VM moves the file into place

The identity is generated on the host and sent exclusively over vsock -> it never crosses a bridge network.

**Setup** in your `machines/<serial>.nix`:

```nix
hydrix.microvmHost.byName.usb.enable = true;
```

Then rebuild and start:

```bash
rebuild
shard start microvm-usb
```

**Host-side USB device pass-through** (Hydrix `host/usb.nix`):

The host blocks `usb_storage` and `uas` (initrd included, `hydrix.usb.blockHostStorage`,
default on; set it false in a fallback specialisation so install media works). Plugging a
stick in only sends a notification, which stays until clicked or the stick is unplugged. Nothing attaches without an
explicit command that shows the device and target and asks y/N:

```bash
hydrix usb list                         # storage devices, where attached, which VMs accept them, host mode
hydrix usb attach <busid> usb   # e.g. hydrix usb attach 4-1 usb; -y skips the prompt
hydrix usb detach <busid>               # unmount inside the VM first
hydrix usb host on|off|status           # let the host kernel read USB storage, on demand
```

**Host USB storage on demand** (`hydrix usb host on`): for a stick you trust, to mount it on the host or
hand it to a libvirt VM through virt-manager's own USB dialog. After a warning and y/N it loads
`usb_storage` and `uas` (`modprobe --ignore-install`, which skips the block for the module it
names), so sticks appear as `/dev/sdX`, and sends a notification; plug-in notifications say the
host reads the stick while it is on. `hydrix usb host off` unloads both modules again and refuses while
a USB disk is mounted. Nothing persists: every boot starts blocked. `hydrix usb attach` refuses a stick
that is mounted on the host. `hydrix usb attach <busid> <libvirt domain>` never needs host mode: it
passes the whole device, and the guest parses it.

A stick pulled out without `hydrix usb detach` gets a new address when plugged back in. `hydrix usb list`,
`hydrix usb attach` and `hydrix usb detach` release such stale attachments by the address recorded at attach
time, including the entry left in the VM, so an old address can never pick up a different device.
SPICE's own USB redirection is off (virt-manager `auto-redirect` false, and `hydrix libvirt windows` creates
VMs with `--redirdev none`), so no device reaches a libvirt guest except through `hydrix usb attach`.
Older VMs keep their `<redirdev type='spicevmc'>` entries, which are harmless with auto-redirect
off; remove them with `virsh edit` to close that path completely.

Any microVM whose `meta.nix` sets `usbPassthrough = true` accepts devices this way (an xHCI
controller plus QMP `device_add usb-host`); libvirt domains get a `virsh attach-device` USB
hostdev. In a Hydrix microVM, USB block devices arrive read-only (a guest udev rule);
`usb-rw <dev>` (`usb rw` in usb) makes one writable.

Devices a VM should always have, such as a USB WiFi adapter for the pentest VM, go in its
`meta.nix` as `usbDevices = [ "148f:5572" ];` (vendor:product from `lsusb`). They attach at
VM start and on replug, and the host grants the `kvm` group access to exactly those IDs.

**Inside the VM (auto-logged in as `sandbox`):**

```bash
# List block devices
usb list

# Scan for filesystems
usb scan

# Mount partition (e.g., /dev/sda1), read-only until `usb rw /dev/sda`
usb mount /dev/sda1

# View mounted files
ls ~/usb/sda1/

# Unmount
usb umount /dev/sda1

# USB device info
lsusb

# Block device tree
lsblk
```

**File transfer (from host):**

```bash
# Transfer to another VM
shard transfer usb/usb/sda1/<path> dev/<dest>
```

Paths are relative to `/home/sandbox/` inside the VM. USB drives mount at `/home/sandbox/usb/`.

**Security model:**

| Protection | Status |
|------------|--------|
| Network isolation from host |  Isolated bridge, no host IP, no internet |
| Network isolation from other VMs |  Only transfer VM access via br-usb (port 8888) |
| Read-only USB access |  Set read-only on arrival in the VM; `usb rw` lifts it |
| Encrypted file transfers |  AES-256-CBC via transfer VM |
| Host never parses the medium |  `usb_storage`/`uas` blocked on the host; whole device passed after y/N |
| **Host USB core (enumeration)** |  **Not protected** |
| **Firmware-level attacks** |  **Not protected** |
| **Malicious USB peripherals** |  **Not protected** (only storage) |

**What it protects against:**
- Malicious filesystems on USB drives
- Auto-run malware
- Network-based USB attacks from compromised drives

**What it does NOT protect against:**
- Host kernel vulnerabilities in USB drivers (USB/IP, usb-storage)
- Malicious USB firmware (BadUSB, Rubber Ducky-style attacks)
- USB controller exploits
- Devices masquerading as keyboards/ethernet (only storage passed)

**Usage warnings:**
- Only pass through **USB storage** devices, not other USB peripherals
- The USB drive is read-only inside the VM
- Always scan transferred files before use on trusted systems
- Consider using Tails or Whonix for untrusted USB devices requiring higher assurance

---

### Passwords (hydrix.passwords, vault VM)

One frontend over a choice of backends, set per machine:

```nix
hydrix.passwords.backend = "vm";   # "vm" | "host" | "none" (default)
```

| Backend | Where the database is opened |
|---------|------------------------------|
| `"vm"` | Inside `microvm-vault` (CID 213), a fully offline VM. KeePassXC and the decrypted database never run in the host session. Enable the VM too (`hydrix.microvmHost.byName.vault`). |
| `"host"` | `keepassxc-cli` in the host session, against the same file. |
| `"none"` | Nothing installed; use your own password manager. |

The database is one file on the host, `~/vault/Passwords.kdbx`, a standard KeePassXC
database (encrypted with the master password; any KeePassXC opens it). With the `vm`
backend it is shared into the vault VM as `/var/lib/vault` (virtiofs, read-write,
uid-squashed to your user) and only ever decrypted there.

#### Using it

| Command | What it does |
|---------|--------------|
| `Mod+P` (`vault-pick`) | The TUI in a floating window; picking an entry copies it into the window you came from |
| `hydrix vault` | The same TUI in the current terminal |
| `hydrix vault ls` / `get PATH [FIELD]` / `copy PATH [FIELD]` | List entries; print or copy a field (`password` `username` `url` `notes` `totp`) |
| `hydrix vault add [PATH]` / `edit PATH [FIELD]` / `mv PATH NEW` / `rm PATH` | Add (empty password = generated), edit, rename or move between groups, delete (recycle bin) |
| `hydrix vault gen [LENGTH]` | Generate a password |
| `hydrix vault status` / `unlock` / `lock` | Session state |

TUI keys: `Enter` password, `Ctrl+U` username, `Ctrl+O` URL, `Ctrl+A` add, `Ctrl+E` edit,
`Ctrl+R` move, `Ctrl+D` delete, `Ctrl+G` generate, `Ctrl+L` lock, `Esc` quit. Entry paths are
`Group/Sub/Title`; groups are created as needed. The first `hydrix vault` on a machine without a
database asks for a master password twice and creates one.

Copies go to the host clipboard with `wl-copy --sensitive` and are cleared after
`hydrix.passwords.clipboardClear` seconds (30) if the clipboard still holds them (compared by
hash, so the background clearer never holds the secret).

#### How it works

```
hydrix vault / vault-pick (host, Hydrix host/passwords.nix)
   │  one request per call: VERB plus base64 arguments
   ├── backend "vm":   vsock 14514 ──▶ microvm-vault: socat (as user vault)
   └── backend "host": local process                 │
                                                     ▼
                         hydrix-vault-backend (Hydrix shared/vault/backend.py)
                           master password on keepassxc-cli's stdin only
                                                     │
                         ~/vault/Passwords.kdbx  (/var/lib/vault in the VM)
```

- **Protocol v2** (`shared/vault/backend.py`): `PING`, `STATUS`, `INIT`, `UNLOCK`, `LOCK`,
  `LIST`, `GET`, `ADD`, `EDIT`, `MOVE`, `RM`, `GEN`, `MERGE`. Every argument is base64, so
  names with spaces or any characters work; replies are `OK` or `ERROR <message>` followed
  by base64 data lines. `LIST` never returns passwords; `GET` returns one field.
- **Session**: `UNLOCK` stores the master password in a tmpfs file, mode 600: in the vault VM
  `/run/vault-session/token` (1 MB tmpfs owned by the vault user), for the host backend
  `$XDG_RUNTIME_DIR/hydrix-vault/session`. `LOCK`, or `lockTimeout` seconds without use
  (300, checked every minute in the VM), deletes it.
- **Agent** (`hydrix.vault.agent`, `vm/microvm/infra/vault-agent.nix`): a socat listener on
  vsock 14514 running each request as the vault user, plus the auto-lock timer.

#### Security boundaries

- **No network**: the vault VM has no interface at all, so nothing running in it can send a
  credential anywhere. The only way out is the vsock reply to the host.
- **Only the host reaches it**: vhost-vsock delivers guest connections to the host only, so
  other VMs cannot address the vault VM's port.
- **Master password in VM RAM only**: never written to disk, never on a command line, never
  logged; deleted on lock and after the idle timeout.
- **Clipboard scoping (hypr-clip-guard)**: `vault-pick` remembers the focused window, closes
  its floating window, refocuses that window, and only then copies. clip-guard sees a
  headless copy while that window has focus and locks the secret to it, so it is not
  replayed to windows focused later or to other VMs. A copy from `hydrix vault` in a normal
  terminal is locked to the host (the terminal has focus); use `Mod+P` for VMs.
- **Encrypted at rest**: the `.kdbx` file is ciphertext without the master password; it can
  sit in a private git repository.

#### What it does not protect against

| Threat | Notes |
|--------|-------|
| Compromised host session or compositor | Sees the master password as it is typed and every copied secret |
| Host root | Can read the vault VM's memory |
| Weak master password | Without a key file, the file's protection is only as strong as the password |

#### Setup

1. In the machine config: `hydrix.passwords.backend = "vm";` and the vault VM enabled
   (`"microvm-vault" = { autostart = true; };` under `hydrix.microvmHost.vms`).
2. `rebuild`, then `shard -bR vault`.
3. Press `Mod+P` (or run `hydrix vault`): set a master password, and the database is created.

#### Key file (optional)

A key file makes the database need the master password **and** a file that never leaves your
machines in plain form (KeePassXC composite key). A copied `Passwords.kdbx` (a git remote, a
backup, a stolen laptop image) is then useless on its own, however weak the password. The key
is a sops secret in hydrix-config, `secrets/vault.key`, decrypted on the host at boot and
delivered to the vault VM only (`hydrix.secrets.vault.vms`); no other VM gets it.

`hydrix secrets vault-key` stores the key (master key unlocked first). Paths are absolute.

| Situation | Command |
|-----------|---------|
| No database yet | `hydrix secrets vault-key`, then enable (below); the first `hydrix vault` creates the database with the key |
| Existing database, no key file | `hydrix secrets vault-key --add-to ~/vault/Passwords.kdbx` |
| Existing database with its own key file | `hydrix secrets vault-key --from /path/to/its.key` |

Then enable it and restart the VM:

```nix
# machine config
hydrix.secrets.vaultKeyFile = ../secrets/vault.key;
# infra/vault/default.nix
hydrix.vault.agent.keyFile = "/mnt/vm-secrets/vault/vault.key";
```

`rebuild && shard -bR vault`, and commit `secrets/vault.key` (sops-encrypted, safe to commit).
The host backend takes the same file through `hydrix.passwords.keyFile`, a path your user can
read.

The helper never loses anything of yours. It refuses to replace an existing
`secrets/vault.key` (a database may depend on it), edits a database only after the key is
stored and verified and a copy of the database is saved to `$XDG_RUNTIME_DIR`, and shreds your
`--from` file or that copy only when you answer `y`. The random key it generates itself lives
in tmpfs and is always shredded once stored. If the vault agent is configured with a key file
that is missing, every request fails rather than falling back to the password alone.

Keep in mind: losing both `secrets/vault.key` and the sops master key makes the database
unopenable. Older password-only copies (earlier commits of `~/vault`) stay as strong as the
master password they were made with; change it (`keepassxc-cli db-edit -p`) when adding a key.

#### Between machines

The database moves as the one encrypted file, and `~/vault` is yours to track. Keep it in
your own **private** git repository and declare it in `modules/repos.nix` (`vault = {};`, or
`vault = { clone = false; };` until the remote exists): `shard git ensure` clones it into an empty
`~/vault` on every machine and the git VM shares it. Commit on the host and `shard git push vault` after
changes, and `shard git pull vault` on the other machine. Edit on one machine at a time: two
edited copies of the binary file cannot be merged by git. A built-in `hydrix vault sync` that merges
both sides entry by entry (protocol `MERGE`) is a possible later addition
(`hydrix-config/plans/vault-rework.md`, Step 5).

Never track the database inside your hydrix-config repo: every tracked file there is copied
into `/nix/store`, which every VM can read, and the database's protection would then rest on
the master password against offline guessing.

#### Troubleshooting

| Symptom | Cause / fix |
|---------|-------------|
| "vault VM unreachable (shard -s vault)" | The VM is not running, or its agent is not: `shard -i vault`, then `shard -bR vault` |
| "the vault VM runs an older agent" | The VM was not rebuilt after an update: `shard -bR vault` |
| "wrong password" on a machine meant to start fresh | An old `Passwords.kdbx` is still in `~/vault`; move it aside |
| "wrong password" with the right password | The database and the agent disagree about the key file: one uses `secrets/vault.key`, the other does not (both `vaultKeyFile` and `agent.keyFile` set, `shard -bR vault` after enabling) |
| "key file missing" | `agent.keyFile` is set but the key did not arrive: `sudo systemctl status hydrix-sops-decrypt-vault`, master key unlocked, `vaultKeyFile` set |
| `Mod+P` shows an error and "Press any key to close" | The message is the backend's; the table above covers the common ones |

---

### In-VM Development (hydrix package)

Package a GitHub project inside a VM, get it building there, then pull it into a profile on the
host, all with `hydrix package` (its VM side is `vm/dev/vm-dev.nix`, its host side
`scripts/hydrix-package.sh`). It replaced `vm-dev` and `vm-sync` (2026-12-23). Every staged
package is self-contained: it carries the nixpkgs revision and source commit
it was built and tested with, so it builds the same on the host, and host nixpkgs bumps never
change it.

It is off until a profile turns it on in its `meta.nix`:

```nix
packageSource = true;   # hydrix package: build software here and stage it for the host
```

That VM then gets the `hydrix package` command, `~/dev/packages` and `~/staging`, and the
staging server (vsock 14502); it needs `hydrix.microvm.persistence.enable` (an assertion says
so). The host's `hydrix.package.enable` follows: on once any VM sets `packageSource`, it adds
`hydrix package` on the host and the bar's SYNC pill, which
polls only those VMs. The template's dev profile sets it; task slots inherit it from their base
profile.

```bash
# === Inside VM ===
hydrix package new https://github.com/owner/repo  # Create flake, then auto-fix until it builds
hydrix package run repo                            # Run it (auto-fixes the build first if needed)
hydrix package build repo                          # Build it again
hydrix package fix repo                            # Build, diagnose, edit flake.nix, repeat
hydrix package update repo                         # Re-pin nixpkgs to the VM's system nixpkgs
hydrix package install repo                        # Install to the VM user profile (or a URL)
hydrix package list                                # Local packages, and which are staged
hydrix package stage repo                          # Stage for the host

# === On host ===
hydrix package list                                # Staged packages in running VMs (--dev: not yet staged)
hydrix package review repo                         # Show a staged package.nix
hydrix package pull repo --target dev              # Pull to profiles/dev/packages/
hydrix package status                              # Show packages per profile
shard -r dev                                       # Build the VM with the package, live switch
```

**Package locations:**
- VM development: `~/dev/packages/<name>/flake.nix` (+ `flake.lock`, `build.log`)
- VM staging: `~/staging/<name>/package.nix`
- Host profiles: `~/hydrix-config/profiles/<type>/packages/<name>.nix`

#### Pinning

`hydrix package new` resolves the repository's default branch to its current commit and writes that
commit into `fetchFromGitHub` (`rev` + `hash`), so upstream pushes never change the package.
The flake's `nixpkgs` input is locked to an exact `github:NixOS/nixpkgs/<rev>` with its
`narHash`. The first lock uses the VM's own system nixpkgs (revision from `nixos-version --json`,
store path from `/etc/nix/registry.json`), which is already in the store, so pinning downloads
nothing. The pin is explicit (`nix flake lock --override-input`) because locking an indirect
`nixpkgs` input resolves through the global registry (nixpkgs-unstable), not the system one.

The pin is sticky: `run`, `build`, `install` and `fix` keep it. `hydrix package update <pkg>`
moves it to the VM's current system nixpkgs, which is how a package follows a host nixpkgs bump
on purpose (rebuild the VM first so its system nixpkgs is the new one).

#### Auto-fix (`hydrix package fix`)

`hydrix package fix` (`vm/dev/vm-dev-fix.py`) builds with full logs, turns recognised errors into
`flake.nix` edits, and rebuilds, up to 10 rounds (`--max N`, `-n` to only diagnose). Changes
are shown as a diff; the previous file is kept as `flake.nix.bak`. `hydrix package new` and
`run` call it automatically. It handles:

- Missing C/C++ headers, `-l` libraries, pkg-config modules, CMake packages and build tools
- Rust `-sys` crates and bindgen, Python build backends, missing modules and version pins
- Fixed-output hash mismatches (source, `vendorHash`, `cargoHash`, `npmDepsHash`, ...)
- Names that are not nixpkgs attributes (removed again)
- Newer-gcc strictness on old C (`-Wno-error=...`, `-std=gnu17`, `-fcommon`), hardening flags
- Failing sandboxed tests (`doCheck = false`) and installs that cannot find the binary
- Go: builds only the module's `package main` directories (`subPackages`) when the tree holds
  nested modules or test-only packages; picks a `buildGo1XXModule` new enough for `go.mod`
- A binary not named after the package (`meta.mainProgram`)

Dependency candidates come from a curated map, then `nix-locate` (nix-index-database), then
name guesses, filtered to attributes that exist in the package's pinned nixpkgs. A candidate that
does not clear the error is removed again and the next one is tried. When the pinned toolchain
is too old for the project (Go, Rust, Python), only that package's pin moves, to the latest
`nixos-unstable`.

#### Staging and transfer

`hydrix package stage <pkg>` makes sure nixpkgs and the source are pinned (refusing otherwise),
then writes `~/staging/<pkg>/package.nix`: the flake's derivation, wrapped to import its own
pinned nixpkgs instead of the host's:

```nix
{ pkgs }:
let
  system = pkgs.stdenv.hostPlatform.system;
  nixpkgs = builtins.fetchTree { type = "github"; owner = "NixOS"; repo = "nixpkgs"; rev = "<rev>"; narHash = "<narHash>"; };
in
let
  pkgs = import nixpkgs { inherit system; };
in
pkgs.buildGoModule { ... }
```

The VM never writes to the host. Each VM with `packageSource` runs `vm-staging-server`
(`vm/microvm/infra/vm-staging-server.c`, vsock 14502), which only answers host requests:
`list`, `info <pkg>`, `dev`, `get <pkg>` (a `tar` stream of `~/staging/<pkg>`) and
`unstage <pkg>`.

`hydrix package pull` on the host:
1. Finds the VM holding the package (`info` to each running VM; CID from
   `/etc/hydrix/vm-registry.json`) and fetches it with `get`, capped at 10 MB.
2. Checks the archive before extracting: only regular files and directories under `<package>/`
   (no links, special files, absolute paths or `..`), extracted without owners or permissions.
   Anything else is refused.
3. Shows the staged `package.nix` (control characters stripped), as a diff when the profile
   already has the package, and asks y/N, since the package is built on the host.
4. Copies it to your user config's profile (never through a symlink) as
   `packages/<name>.nix`, starting with a `# hydrix-package: pulled <sha256>` line. A later
   pull replaces the file only while that hash still matches; a file edited by hand since (or
   written by hand, or pulled before the line existed) needs `--force`. Hydrix installs every
   `*.nix` file in a profile's `packages/`
   (`{pkgs}: <derivation>`), so hand-copied package files work too, once `git add`ed. A
   `packages/default.nix` from an older config takes over that directory instead. Stages the
   file for git tracking and sends `unstage` to the VM.

When the host evaluates the package, `fetchTree` resolves the pinned nixpkgs by its hash: free
when it is already in the store, otherwise fetched (through the supply VM in lockdown mode). A
package pinned to a different nixpkgs than the host adds that nixpkgs (and possibly its
toolchain) to the store.

### Live Switch (shard switch)

`shard switch` builds a new VM config and applies it without restart. 

**How it works:**

1. **Host builds** new VM system closure via `nix build`
2. **Host dumps nix DB registration** for the new closure's store paths to `/var/lib/microvms/<vm>/config/.switch-reg`
3. **Host sends** `SWITCH /nix/store/...` to VM via vsock port 14504
4. **VM loads registration** via `nix-store --load-db` so its local DB knows about host-built paths
5. **VM runs** `switch-to-configuration switch` with full home-manager activation
6. **Result:** new systemd services start, alacritty.toml updates, etc.

**When to use restart instead:**
- Kernel or initrd changes
- New qcow2 volumes added
- Microvm runner configuration changes (memory, CPU, shares)

---

## Mullvad VPN

The router holds a pool of WireGuard exit nodes (Mullvad, or any WireGuard provider) and routes
each VM network through any of them, fail closed. VMs themselves have no VPN configuration.

### Setup

The conf files hold WireGuard private keys, so they never enter the Nix store (every VM
that shares the host store could read them). They live in `secrets/exit-nodes.yaml` (sops),
one key per exit node, are decrypted on the host and reach the router through its secrets
share, like WiFi credentials. Only the boot routes are Nix config.

1. **Download .conf files**: mullvad.net -> Account -> WireGuard configuration -> select
   servers -> download, into `$XDG_RUNTIME_DIR` (RAM), not the repo or `~/Downloads`.

2. **Import them**:
   ```bash
   hydrix vpn import $XDG_RUNTIME_DIR/confs
   hydrix vpn list
   ```
   Each conf becomes a node named after its file (`se-sto-wg-001.conf` -> `se-sto-001`: at
   most 12 characters of `[a-z0-9-]`, so `wg-<node>` fits an interface name; it asks when
   no name fits). Import checks each conf, adds a `# Server: <file name>` line (the exit-nodes
   widget shows it), writes it with `sops set --value-stdin` (never argv or a plaintext file)
   and offers to shred the downloads. `hydrix vpn add <name> [file]` adds one node, or reads
   a pasted conf; `remove` and `rename` edit the pool. `list` never prints a key: nodes with
   the same key letter share a Mullvad device key, so revoking that key takes all of them down.

3. **Boot routes in `vpn/mullvad.nix`** (network -> node):
   ```nix
   {
     enable = true;
     assign = {
       surf = "se-sto-001";
       dev = "se-sto-001";       # several networks may share a node
       pentest = "ch-zrh-001";
     };
   }
   ```
   Networks without a boot route go direct (no VPN, no kill switch). A boot route whose node
   is missing or fails to connect keeps its network blocked. The older form
   `networks = [ "surf" ];` still works: it means `assign.surf = "surf"`, a node named after
   the network.

4. **Wire into machine config** (`machines/<serial>.nix`):
   ```nix
   router.vpn.mullvad = import ../vpn/mullvad.nix;
   secrets.exitNodesFile = ../secrets/exit-nodes.yaml;
   microvmHost.byName.router.secrets = [ "wifi" "exit-nodes" ];
   ```
   The flake also auto-includes `vpn/mullvad.nix` in the router build if it exists.

5. **Rebuild**: `git add secrets/exit-nodes.yaml`, `rebuild`, then `shard -bR router`. A new
   node later needs `rebuild` (the host re-decrypts) and `shard -R router`, no router build.

At boot, `hydrix-mullvad-from-sops` on the router runs every delivered conf through
`hydrix.router.vpn.mullvad.processScript` (a shell filter, conf on stdin, result on stdout,
the node in `$NODE`; the default adds `Table = off` and strips IPv6 and DNS) into
`/etc/wireguard/wg-<node>.conf` on the router's tmpfs root. Nothing connects yet.

Configs from before the pool: `git mv secrets/mullvad.yaml secrets/exit-nodes.yaml` (its keys,
the network names, become node names), then `exitNodesFile` and `"exit-nodes"` as above. The
old `mullvadSecretsFile` and secret name `"mullvad"` keep working for a release, with a warning.

### How It Works

At router boot, `vpn-boot-assign` routes each network in `assign` through its node's
`wg-<node>` interface. A node's tunnel is up only while a network uses it: routing a network
to a node connects it, and every routing change takes down the tunnels no network uses any
more. The router uses policy routing (one table per subnet, table ID = CID) so each bridge is
fully isolated: a surf VM and a pentest VM can exit through different countries simultaneously.

**Fail closed.** `vpn-policy-init` installs every network's table before any interface comes up, each ending in an `unreachable` default. A network only reaches the WAN when its table says so:

| Assignment | Table contents | Result |
|------------|----------------|--------|
| `wg-<node>` | `default dev wg-<node>` | Traffic through the tunnel |
| tunnel down or deleted | only the `unreachable` fallback | Blocked, never direct |
| `blocked` | only the `unreachable` fallback | Blocked |
| `direct` | `throw default` | Handed to the main table, follows the router's current WAN route (survives WiFi roaming) |

Networks with a boot route stay blocked from boot until their tunnel is up, and a tunnel that fails to connect at boot leaves its network blocked. Traffic *to* a router LAN always uses the main table, so router replies and allowed inter-VM traffic never enter a tunnel table.

**DNS follows the traffic.** VMs use the router (`.253`) as their resolver. For tunnelled and blocked networks the router DNATs those queries to the in-tunnel resolver (`hydrix.router.vpn.mullvad.dns`, default Mullvad's `10.64.0.1`), so lookups leave through the same tunnel as the traffic, or not at all while blocked. Direct networks use the router's own resolver. `vpn-assign` keeps this redirect in step with every reassignment.

The `Table = off`, IPv6 and DNS changes the router needs are made on the router at boot by `processScript` (see Setup), so downloaded `.conf` files are imported unchanged.

### Runtime Management

From the host, `shard router vpn` shows every network's route and the nodes, and reroutes a
network live (router-stats-server, vsock 14506). No rebuild required:

```bash
shard router vpn                        # every network's route; nodes, up/down, handshake
shard router vpn surf ch-zrh-001        # surf through another node, now
shard router vpn surf on                # back to its boot route
shard router vpn surf off               # surf goes out directly (also: direct)
shard router vpn surf blocked           # kill switch: no traffic
shard router vpn test ch-zrh-001        # handshake and exit address, nothing routed through it
```

`test` brings the node up in a network namespace of its own on the router, asks
am.i.mullvad.net for the exit address through it, and tears it down. The same commands exist
as `vpn-assign` on the router console (`shard -c router`, `vpn-assign help`), plus
`<tunnel> connect|disconnect`.

Assignments are runtime state and last until the router restarts. Each boot starts from `assign` again: those networks through their nodes, every other network direct.

### Adding a New VM to VPN

1. `hydrix vpn import` a conf for it (or pick an existing node: `hydrix vpn list`)
2. Add `myvm = "<node>";` to `assign` in `vpn/mullvad.nix`
3. `rebuild`, then `shard -bR router`

### Secondary / Corp VPN Coexistence Hooks

User-config router variants (such as a company-enrolled `corp-router` running Tailscale alongside Mullvad and direct standalone VMs) plug into the framework router cleanly without patching `microvm-router.nix`:

- **Policy-routing priority layout:** `microvm-router.nix` reserves priorities `10` (LAN-to-LAN -> `main`), `20` (DNAT reply -> `main`), `100` (`allowedAccessTo` -> `main`), and `102..199` (per-network `vpn-assign` tables `102..199`). Secondary VPNs can safely place per-network split/full routing rules at priority `85` (tables `900`/`901`), Mullvad-DNS bypass rules at priority `82`, and a LAN `lookup main` guard at priority `5000` so direct VMs (`throw default`, e.g. a standalone libvirt VM running its own VPN) land on physical WAN rather than falling through into Tailscale's table `52` (priority `5270`) when an exit node is active.
- **Dedicated nftables table & input hook:** Secondary VPNs can own a separate table (e.g. `table inet hydrix_corp` with `forward` at `filter - 1` and split-DNS `prerouting` at `dstnat - 1`) that survives `router-firewall` reloads of `table inet router`. To allow `redirect`ed local split-DNS ports (e.g. `5353-5599`) through `table inet router`'s `input` chain without exposing them directly, set `hydrix.router.microvm.firewall.extraInputRules` (gated on `ct status dnat`).
- **`vpn-assign` DNS sync hook:** Whenever `vpn-assign` changes a network's Mullvad/direct/blocked assignment, it invokes `corp-assign sync-dns <network>` if `corp-assign` is on `PATH`, keeping split-DNS upstreams aligned with Mullvad state.
- **Stats server & dashboard (`router-stats-server`):** Reads optional corp VPN state from `/var/lib/hydrix-corp-vpn/{iface,mode,nets/}` (returning `null` when absent, so regular routers are unaffected). Exposes `CORP`, `CORPSET` (`on|off <network>` -> `corp-assign`), and `"corp"` in `ALL`, which the QuickShell dashboard renders as a `corp` row in `EXIT NODES` whenever non-null.

---

## Tor VMs (Fail Closed)

`hydrix.tor.hardening.enable = true` (the tor template sets it) makes a profile VM send
everything through Tor or drop it (Hydrix `vm/tor-hardening.nix`):

- **TCP** goes to Tor's TransPort (`127.0.0.1:9040`), **DNS** (UDP 53) to its DNSPort
  (`127.0.0.1:9053`). `.onion` names resolve into `10.192.0.0/10`, which the TransPort carries.
- **Everything else is dropped**: UDP (QUIC, NTP), ICMP (`ping` fails), IPv6 (off). Only
  loopback and Tor's own traffic (uid `tor`) leave the VM.
- **Fail closed**: the nftables rules (`hydrix-tor-firewall.service`) load before
  `systemd-networkd`, which requires them. If they fail, the VM has no network; if Tor stops,
  nothing gets out. The rules refuse a manual stop.
- **Browsers** use Tor's SOCKS port with remote DNS: Firefox through a locked proxy policy (WebRTC
  off), Tor Browser through `TOR_PROVIDER=none` and `TOR_SOCKS_PORT=9050` (no second Tor inside
  this one). Configure any other browser yourself (the owner's qutebrowser sets
  `content.proxy = "socks://127.0.0.1:9050"`). Firefox is not Tor Browser: it is easier to
  fingerprint.
- **Static address required**: a microVM gets one from meta.nix (`<subnet>.<CID>`); DHCP would be
  a packet outside Tor, so the module asserts it.
- **Nix fetches**, `curl` and everything else work, through Tor (slower).
- vsock (waypipe windows, metrics, notifications) is not IP and is unaffected.

`tor-status` shows whether Tor runs, its last bootstrap line and the exit check
(`check.torproject.org`, `"IsTor":true`).

**Bridges**, where Tor is blocked: put bridge lines in `hydrix.tor.hardening.customBridges` (with
or without the leading `Bridge`) and set `bridgeType` to `obfs4`, `snowflake` or `meek-azure`
(meek_lite lines). `fetch-tor-bridges` says where to get them. A `bridgeType` without lines is an
evaluation error. Transports that resolve a front domain ask the router directly; everything else
stays inside Tor.

The router still sees that the VM talks to Tor (guards or bridges); which exit it uses (Mullvad or
the uplink) only changes who sees that.

## Vsock Communication

All host-VM communication uses virtio-vsock. No SSH or network access to VMs. Each VM has a unique CID (Context ID).

### Port Assignments

| Port | Service | Direction | Purpose |
|------|---------|-----------|---------|
| 14501 | vm-metrics | Host -> VM | Poll CPU, RAM, disk, uptime |
| 14502 | vm-staging | Host -> VM | List/pull staged packages (`hydrix package`) |
| 14503 | vm-colorscheme | Host -> VM | Push colorscheme updates (REFRESH) |
| 14504 | vm-switch | Host -> VM | Live NixOS config switch (SWITCH/TEST/STATUS/PING) |
| 14505 | transfer-agent | Host -> Transfer VM | Transfer relay (RELAY/ABORT) |
| 14506 | vm-transfer-agent | Host -> any VM | Per-VM file ops (SEND/RECV/COMMIT/ABORT) |
| 14506 | router-stats-server | Host -> Router | WiFi/net/WireGuard/corp-VPN status + WiFi credential sync (see [Polling Architecture](#polling-architecture) below). Commands: `PING`, `TIME`, `POLL`/`STATUS`, `NET`, `WG`, `VPN`, `CORP`, `ALL`, `ADD`/`REMOVE`, `VPNSET`, `CORPSET`, `WEATHER` |
| 14505 | pulse-vsock | VM -> Host | PulseAudio/PipeWire audio bridge, only for VMs with `audio = true` in meta.nix |
| 14508 | waypipe-launch | Host -> VM | App launch commands (Wayland mode) |
| 14509 | display-mode | Host -> VM | Display mode selector / readiness gate: `PING`/`waypipe-reconnect`/`STATUS`/`DIAG`/`stop` |
| 14510 | supply-build | Host -> Supply | Send build commands |
| 14511 | supply-status | Host -> Supply | Query supply status |
| 14518 | vm-notify-relay | VM -> Host | Forwards `org.freedesktop.Notifications` calls to a host popup. Opt-in per VM via `notifyForward = true` in the profile's `meta.nix`, which drives both `hydrix.microvm.notifyForward.enable` and the host's per-CID allowlist |
| 146xx | waypipe per-VM | VM -> Host | Wayland tunnel, one port per VM: `14600 + CID - 100` |

> **waypipe per-VM ports**: surf (CID 103) -> 14603, pentest (CID 102) -> 14602, tor (CID 106) -> 14606, etc. This avoids collision when multiple VMs are tunnelled simultaneously.

### Protocol

All services use raw TCP-like streams over vsock. Messages are line-oriented text. The host uses `vsock-cmd` (a small Python helper installed by the framework) for reliable communication:

```bash
# vsock-cmd <cid> <port> [connect-timeout-seconds]
# Reads command from stdin, writes response to stdout.

# Query VM metrics
echo "cpu" | vsock-cmd 101 14501

# Trigger color refresh
echo "REFRESH" | vsock-cmd 101 14503

# Live switch (longer connect timeout for slow VMs)
echo "SWITCH /nix/store/..." | vsock-cmd 101 14504 30

# Query switch status
echo "STATUS" | vsock-cmd 101 14504
```

`vsock-cmd` uses `AF_VSOCK` sockets directly (no socat). It sends one newline-terminated command, then reads until the connection closes, which happens naturally when the per-connection handler exits on the VM side.

### Polling Architecture

Some vsock services answer a command the host asks for repeatedly on a timer (WiFi/net
status polled every few seconds, package-staging lists polled every couple minutes),
rather than once per human action. Those services use a different pattern from the rest
of this table, for a concrete reason: **KVM runs a guest's vCPU as a real host thread**,
so guest work and host CPU time on that thread are the same event, not two separate
things. A vsock listener implemented as `socat VSOCK-LISTEN:PORT,fork EXEC:handler`
forks a new process and execs a shell and execs the actual payload on every single
connection - and since a VM's entire `/nix/store` is typically mounted read-only over
virtiofs, each new process can mean a FUSE round trip to the host's virtiofsd for every
path/library it needs to resolve. On a low-vCPU guest, that fork+exec chain shows up as
a measurable CPU spike **regardless of how cheap the payload itself is** - reproducible
by firing a single connection at an otherwise-idle fork-per-connection listener and
watching CPU spike on that guest's vCPU thread.

**The fix, used by `router-stats-server`/`vm-staging-server`**: a persistent process
that binds the vsock listener once and holds it open for the service's lifetime,
answering every connection from already-cached data or direct in-process work - no
`fork`/`exec` on the connection path at all. Concretely:

1. **Separate gathering from serving, and avoid timers where possible.** The
   vsock-facing part is an always-running process that answers from memory or a cache
   file, never forking. How the data gets there depends on its kind:
   - *State that changes on events* (associated SSID, saved connections): watch the
     event source (nl80211 multicast groups, inotify on a directory) and rewrite the
     cache only when something happens. `router-netlink-poller` does this and sleeps in
     `poll()` with no timeout once everything it watches exists.
   - *Counters* (interface bytes, WireGuard handshakes and transfer): read them in the
     server when a request arrives, compute rates from the previous request's values,
     and reuse the answer for a short window (2s) so several consumers asking at once
     cost one read. `router-stats-server` does this for `NET` and `WG`.
   - *Slow external lookups* (geo-location over HTTPS): trigger them from a systemd path
     unit on a file the server rewrites only when the input set changes
     (`/tmp/wg-endpoints` -> `router-geo-refresh`).
   A timer-driven sampler is the last resort, for data with neither an event source nor
   a cheap on-request read.
2. **One command that returns everything.** Alongside per-topic commands, give the
   server an `ALL`-style command that returns every topic it serves in one response, so
   a consumer needing multiple pieces of data can do it in a single connection instead
   of several.
3. **If a timer is unavoidable, route its interval through one option.** A single
   `mkDefault`-able interval option (rather than a hardcoded value duplicated across
   scripts) lets machine configs dial down sample frequency on weaker hardware without
   touching code.
4. **Merge multiple independent sampler loops into one where they serve the same
   consumer**, instead of several independently-scheduled `while true; sleep` loops
   each paying their own fork/exec cost on their own schedule.
5. **When rewriting a sampler's internals to avoid forking, don't stop at the obvious
   command.** A single command call looks cheap in isolation, but a real tick that also
   loops over N saved items calling `grep`+`sed` (or similar) per item can add up to
   dozens of forks in one burst - test the *actual* service tick (e.g. restart it and
   watch a per-thread CPU sample immediately after), not just its individual commands run
   once by hand, which can look deceptively cheap due to warm page cache from the very
   loop you're trying to measure.
6. **Judge fork/exec elimination against actual risk and frequency, not uniformly.**
   Rewriting logic that only touches plain data (files, `/proc`, JSON) is low-risk and
   worth doing wherever a real polling loop exists. Logic touching cryptography or auth
   flows (encryption, SSH, OAuth device flows) is a bad candidate for a hand-rolled
   rewrite regardless of how "simple" the surrounding shell script looks - the security
   cost of a subtle bug outweighs a fork's CPU cost, especially for something only
   triggered once per explicit human action rather than continuously polled. Similarly,
   a one-shot handler that's already just a single command dispatch (no per-item loop)
   usually isn't worth converting at all - the fork-per-connection listener overhead on
   something triggered a few times a day is not a measurable cost.
7. **A command that looks irreducible (a real CLI tool wrapping a kernel API) can often
   still be eliminated** if that kernel API is exposed over a stable protocol. `iw`/`wg`
   both wrap netlink (`nl80211`, WireGuard's generic-netlink family): querying the same
   attributes directly over a netlink socket, from an already-running process, removes
   the fork+exec entirely (see `router-netlink-poller.c`, `router-stats-server.c` and the
   shared `router-netlink.h`). Watch for two pitfalls
   specific to netlink dumps when doing this: `MNL_SOCKET_BUFFER_SIZE`/similar library
   defaults can be too small for a real, attribute-heavy response and netlink truncates
   silently rather than erroring; and any receive loop that stops reading as soon as it
   finds what it wants, without draining to the dump's terminator message, leaves
   unread data in the socket's receive queue that corrupts every later read on that
   socket if it's reused across ticks.

A persistent server can still `fork`+`execvp` for genuinely rare/interactive commands
within the same process (e.g. `ADD`/`REMOVE` WiFi credentials, `get`/`unstage` a staged
package) - that cost doesn't recur on every poll cycle, so it doesn't need the same
treatment as the commands actually hit by a timer. When a rare command's payload needs
to run an external tool with caller-supplied arguments (an SSID, a package name), pass
them as an `execvp`/`execve` argv array rather than building a shell string - avoids any
possibility of the argument being reinterpreted as shell syntax.

**Measuring it.** Per-process tools miss most of this: the cost is in short-lived processes
and in the VM's vCPU thread on the host. hydrix-config's `custom/spike-tools` (personal
tooling, not part of Hydrix) shows the approach: sample each QEMU thread at 0.1s, trace
host execs and vsock connects with bpftrace, and compare phases with suspected sources
switched off (consumers frozen with `SIGSTOP`, guest services stopped over the serial
console). Look for a fixed period in the vCPU spikes: a 10s or 30s rhythm points at a
timer, and stopping candidates one at a time finds it.

---

## VM Store Sharing

VMs share a store via virtiofs with a writable overlay, avoiding multi-gigabyte per-VM stores.
Each VM shares a view of only its own closure, taken from the store it is built in: a tier
store for VMs with `storeTier` (profile VMs and task slots on `profile`, most infra VMs on
`infra`), the host's `/nix/store` for the rest. Only the host `supply` VM shares the whole host
store, read-write. See [Store Tiers](#store-tiers).

### Architecture

```
Tier store or host /nix/store
         |  (tier-view.py / hydrix-store-view@<vm>: only this VM's closure)
         v
/var/lib/hydrix/stores/views/<vm>/nix/store (read-only virtiofs)
         |
         v
VM /nix/.ro-store  ─────────┐
                            ├── overlayfs ──> VM /nix/store
VM /nix/.rw-store ──────────┘
```

- **Lower layer:** `/nix/.ro-store`, the VM's view via virtiofs (read-only, enforced by the host's virtiofsd)
- **Upper layer:** `/nix/.rw-store`, a thin-provisioned qcow2 for profile VMs (starts near 0, grows as the VM builds packages), the tmpfs root for infra VMs
- **Merged:** `/nix/store`, the VM sees its own closure plus its own builds

| VM | Store shares |
|----|--------------|
| Host `supply` | Host `/nix/store` and `/nix/var/nix` read-write (host nix-daemon stopped meanwhile), `~/hydrix-config` and `localInputs` read-only |
| `supply-profile`, `supply-infra` | Own view read-only as `/nix/.ro-store`; its tier store read-write as a chroot store at `/mnt/store`; the host cache read-only at `/mnt/cache-host`. No flake, no source tree |
| Tier VMs | View of their closure in the tier store (hardlinks) |
| `router-stable`, other host-store VMs | View of their closure copied from the host store (`hydrix-store-view@<vm>`) |
| `gate` | None: its own squashfs (`storeOnDisk = true`) |

### Store Cache (`storeCache`)

`hydrix.microvm.storeCache` sets the virtiofs cache mode of the store share only (other shares
keep their own):

| Value | Behaviour |
|-------|-----------|
| `"always"` (default) | The guest keeps its cached view. Store paths never change, so it cannot go stale; a path the guest looked up before the host built it can stay invisible for a while. |
| `"auto"` | The guest revalidates file attributes with the host, a round trip on many lookups. Every program start pays for it (shells, prompts, terminals). |

Where to change it, per VM or for all of them, and how to check it: [VM Terminal Speed](#vm-terminal-speed).

### Store Tiers

The host's own store holds what the host runs. VM software is built into separate stores,
one per tier, each by its own supply VM:

| Tier | Store | Supply | VMs (`storeTier` in `meta.nix`) |
|------|-------|---------|-------------------------------|
| profile | `/var/lib/hydrix/stores/profile` | `infra/supply-profile` (CID 216) | profile VMs, task slots |
| infra | `/var/lib/hydrix/stores/infra` | `infra/supply-infra` (CID 217) | router, transfer, git, inbox, usb, vault |

The host never builds tier packages and never reads a tier store's contents; it only checks
that a built path exists there. No VM shares the whole host store except the host `supply`:
a VM on the host store (no `storeTier`) boots from a view of only its own closure,
`/var/lib/hydrix/stores/views/<vm>/nix/store`, which the host service
`hydrix-store-view@<vm>` copies from the host store before every start, whoever starts it
(`shard`, the boot autostart, router-stable's fallback), and `shard -w` adds a new system to
before switching. On btrfs the copies are reflinks; elsewhere the first start copies the whole
closure (about 2 GB for router-stable) and later ones only what changed. If the copy fails,
the VM does not start. Four VMs stay on the host store on purpose: the host
`supply` (it writes the host store and builds everything else, tier supply VMs included),
the tier supply VMs themselves (a supply VM cannot build its own tier before it exists),
`router-stable`, the break-glass router (when a router build or a tier is broken, it still
boots from what the host has and gives the supply VMs network to repair it), and
`gate` (self-contained `storeOnDisk = true` squashfs built from the host store with
`shares = []` so it spawns zero host-root `virtiofsd` helpers).

The router on the infra tier (`storeTier` in its meta, `vm/microvm/infra/builtin.nix`; the flake gives the
regular or corp router its view, `routerTierModule`) is built by supply-infra, which needs
network. A fresh install does not need it: hydrix-install builds the router there and then,
and `hydrix-firstboot-vms` puts that build in place (`shard tier-adopt`) before any
autostart. The router's boot autostart still falls back: when the router has no build or does
not start, it starts `router-stable` instead. Then `shard -b supply-infra router`,
`shard -S router-stable`, `shard -s router`.
Updating a working router is `shard -bR router` as for any VM (the running router gives
supply-infra network while it builds the new one); `shard -g switch router prev` goes back
to the previous build.

A tier supply VM boots from a view of its own closure, not the whole host store:
`/var/lib/hydrix/stores/views/<supply>/nix/store`, which `shard` refreshes at every start
from `nix-store -qR` of the supply VM's runner (`tier-view.py --copy`). The files are copies,
since hard links cannot leave the `/nix/store` mount; on btrfs they are reflinks and cost no
space, elsewhere the first start copies the closure (about 1 to 2 GB) and later starts only
the paths that changed.

A tier build (`shard -b <vm>` for a VM with `storeTier`) runs in four steps:

1. **Host part.** The host builds the runner and the kernel (`system.build.tierHost`) like the
   host target: offline on the host, the host supply VM started only to fetch what is missing
   (see [Supply VM](#supply-vm-isolated-host-builds)). Skipped when that exact path is already
   built.
2. **Export.** The host evaluates the VM (the tier supply VM never sees the flake or any source
   tree) and exports to its cache (`/var/lib/hydrix/caches/host`) the build recipes and what
   the host already has. `scripts/lib/tier-export-walk.py` walks the derivation graph from the
   top, as substitution does: where the host has every output a derivation is needed for,
   those outputs go with their closures and the walk stops there; otherwise it goes on into
   that derivation's inputs. The kernel is always among them, and nothing outside the VM's
   own graph reaches the cache.
3. **Build.** The tier supply VM (supply-profile, supply-infra) gets `BUILDDRV <vm> <drv>` over
   vsock, copies the recipes from the cache into the tier store and builds the system there
   (GC root `gcroots/hydrix/<vm>` in the tier store). It substitutes from the host cache first,
   then cache.nixos.org through the router, also while the host is isolated, and builds the
   rest in Nix's sandbox. The host nix-daemon keeps running; a tier build refuses to start
   while the host `supply` VM runs, since the host must evaluate (`shard supply stop` first).
4. **View.** The VM gets its own view of the tier store,
   `/var/lib/hydrix/stores/views/<vm>/nix/store`: hardlinks of only its closure
   (`scripts/lib/tier-view.py`). That view is the VM's `/nix/.ro-store`, so a VM never sees
   another VM's system or packages.

Only after step 4 do `current`, the recorded tier system, `apps.tsv` and the generation move,
so a tier build that fails at any step leaves the VM on its previous build.

The host cache is unsigned: only host root writes it, and the tier supply VM reads it read-only
and trusted (`file:///mnt/cache-host?trusted=1`). Caches flow down only. The tier stores are
mounted `nosuid,nodev` on the host (`hydrix-tier-stores-nosuid`), and a tier supply VM refuses to
start without that. A tier can have its own nixpkgs input (`nixpkgs-<tier>`, e.g.
`nixpkgs-profile`, same URL as `nixpkgs`), so it can move to a newer revision first; without one
(the infra tier) it follows `nixpkgs` and shares most of its closure with the host through the
cache. A tier VM cannot be coupled to the host build (an assertion), and a fresh install's
`hydrix-firstboot-vms` leaves tier VMs out: build them with `shard -b` once their tier
supply is built.

Infra VMs on a tier have no writable store layer of their own; `vm/microvm/store.nix`
gives them an overlay with its upper on the tmpfs root (microvm.nix mounts a store share that
is not `/nix/store` only through an overlay), so nothing persists. A VM moved to a tier keeps
booting its last host-store build until its first `shard -b` (`shard -s` says so).

The launcher reads a tier VM's apps from `/var/lib/microvms/<vm>/apps.tsv`, which the build
writes from the tier store (`scripts/lib/tier-apps.py`). `shard cache status` shows the cache
and tier sizes, `shard cache clear` empties the cache (the next tier build exports again).
Garbage collection of the tier store: [Generations](#generations-shard--g).

### Per-VM Store Cache (`persistence.storeCache`)

`hydrix.microvm.persistence.storeCache` (not to be confused with the virtiofs cache mode
`hydrix.microvm.storeCache` above) decides what a VM's writable store layer
(`nix-overlay.qcow2`) keeps between boots (Hydrix `vm/microvm/store-cache.nix`):

- `"persistent"` (default with `persistence.enable`): a real cache. Nix's database lives on
  the same volume, so whatever the VM fetched or built (`nix shell`, `nix run`, `nix develop`,
  `nix profile`) stays valid until `shard -p` deletes the volume. At each boot, before the
  overlay is mounted, entries in the writable layer for paths the shared store has are
  removed, so nothing shadows the system across boots (garbage-collection whiteouts included);
  after boot `nix-store --verify` drops database entries whose path vanished. The initrd comes
  from the host, so guest root cannot skip this. That step reads the shared store's listing
  once and prints one line on the console: `Writable store layer: N cached paths kept, M
  dropped (shared or whiteout), Ts`.
- `"ephemeral"` (default without persistence, e.g. tor): the writable layer is emptied at
  each boot.

The volume size is `persistence.storeOverlaySize` (pentest and task slots: 50 GB,
thin-provisioned). Nix collects at `min-free` only while it builds or substitutes, and
evaluations add to the store without either (a source copy per changed flake, a `.drv` per
derivation), so a VM that evaluates often, such as one editing a flake, can fill the volume.
A full volume leaves Nix's database unopenable: the nix-daemon drops every connection and
home-manager activation fails at boot. With `"persistent"`, `hydrix-store-cache-gc.timer` checks
the volume's free space 5 minutes after boot and every 15 minutes after that, and only below
`nix.settings.min-free` runs `nix-store --gc`, freeing up to `max-free` (profile VMs: 20% and
50% of the volume, capped at 2 and 6 GB). No regular collection walks the shared store.
`nix-collect-garbage` still works by hand. A volume that is already full needs a reset: stop the
VM, move `/var/lib/microvms/<vm>/nix-overlay.qcow2` aside, start it (an empty volume is
created).

### Filesystem Shares

**Rule:** anything a VM shares with the host is either read-only to the VM, enforced by the
host (`readOnly = true` on the share, so virtiofsd runs with `--readonly`; a guest's own
read-only mount can be remounted by guest root), or written only during an operation the
host starts (supply builds, `shard git`, `shard transfer`, vault commands). Shares a
VM can write additionally get `hydrix.microvm.writableShareArgs`
(`--modcaps=-mknod:-setfcap`: no device nodes or file capabilities); shares holding the user's
own files (vault, inbox, git repos) use `hydrix.microvm.ownedShareArgs`, which also
squashes every guest uid/gid to `hydrix.microvm.hostOwner` (default 1000/100; those VMs' service
users are pinned to it, and the shares set `posixAcl = false`). The host mounts
`/home` and the repo views `nosuid,nodev` (`hydrix-home-nosuid`), so nothing a guest writes
can carry a working setuid bit or device node. Files that come from another VM through
`shard transfer` are unpacked with checks (regular files and directories only, no owners or
permissions, into staging first; Hydrix `vm/dev/xfer.py`).

| Tag | Source (Host) | Mount (VM) | Access | Purpose |
|-----|---------------|------------|--------|---------|
| `nix-store` | `/nix/store` | `/nix/.ro-store` | read-only (supply: read-write) | Shared nix store |
| `vm-config` / `router-config` | `/var/lib/microvms/<vm>/config` | `/mnt/vm-config`, `/mnt/router-config` | read-only | Live switch registration (the host writes and removes it) |
| `hydrix-config` | `~/.config/hydrix` | `/mnt/hydrix-config` | read-only | Host theming state, libvirt VMs only (microVMs get colors pushed over vsock 14503) |
| `vm-secrets` | `/run/hydrix-secrets/<vm>` | `/mnt/vm-secrets` | read-only | Provisioned secrets |
| `repo-<name>` | `/run/hydrix-repos/<vm>/<name>` | same path as on the host | `"rw"`: read-write except `readOnlyPaths`; `"ro"`: read-only | Host working tree (only with `repos`) |
| `vault-data`, `host-inbox`, git `repo-*` | `~/vault`, `~/vm-inbox`, repos | `/mnt/...` | read-write, host-started operations | Vault database, inbox, git repos |

#### Repo Views

`hydrix.microvmHost.vms.<vm>.repos` (or `byName.<vm>.repos`) shares declared repos
([repos.nix](#reposnix)) into a profile VM, each with a mode: `"rw"` to edit without being
able to commit or push, `"ro"` to read only (e.g. tooling another VM runs, which this VM must
not be able to plant files in). The host service `hydrix-repos-<vm>` runs before the VM's
virtiofsd and builds one view per repo:

1. Bind-mounts the working tree at `/run/hydrix-repos/<vm>/<name>` and makes that mount
   private, so nothing mounted inside it propagates back onto the real tree.
2. `"rw"`: bind-mounts each `hydrix.repos.readOnlyPaths` entry (default `.git`, `secrets`)
   over itself and remounts it read-only. Missing entries are created as empty directories
   first; one that is a symlink stops the VM from starting, since the bind would follow it.
   `"ro"`: remounts the whole view read-only instead.
3. Mounts an empty, read-only stand-in over each `hydrix.repos.hiddenPaths` entry (both modes).
4. virtiofsd serves the view (with `--readonly` for `"ro"`), and the VM mounts it at the
   working tree's own absolute path (`hydrix.microvm.hostRepos`, which the user flake sets
   from the internal `vms.<vm>.hostRepos`).

The read-only mounts live in the host's mount namespace, so root in the guest can't undo
them. A guest-side read-only mount stacked over a read-write share could simply be unmounted.
With `.git` read-only the VM cannot commit or change refs, hooks, or git config, and since only
the git VM receives the `github` secret, it has no push path at all.

The views are built on VM start, not on rebuild (`restartIfChanged = false`), so a changed
`repos` takes effect on the next restart. They are torn down when the VM stops
(`partOf` its `microvm@` unit), so a repo directory moved or replaced on the host while the
VM is down is picked up as it is at the next start. Inside the guest, read-only paths still pass
`test -w`, since only the host knows they are read-only. VM-side scripts must attempt the
write and handle `EROFS` rather than check first.

### Nix DB Registration

Paths exist in the VM's `/nix/store` via virtiofs but the VM's local nix database (`/nix/var/nix/db/db.sqlite`) doesn't know about them. This matters during `shard switch` \- home-manager's `nix-store --realise` queries the local DB. The host dumps registration info before switching, and the VM loads it with `nix-store --load-db`.

---

## Build System

### Host Rebuild

Hydrix builds a single host boot entry per generation (no specialisation multiplier), evaluates purely by default (so Nix's flake eval cache works), and skips `microvm-supply` automatically when every upstream package is already in `/nix/store`. Non-dual-boot installs also default `hydrix.boot.osProber = false` to avoid scanning disks on every switch.

```bash
# Standard host rebuild (offline fast-path if cached, supply VM if upstream fetches needed,
# or direct nh/nixos-rebuild when the host is online)
rebuild

# Options
rebuild -u              # Update hydrix flake input first (via supply if isolated)
rebuild -U              # Update all flake inputs first
rebuild -p              # Pre-build VM configs after
rebuild -a              # Also build infra VMs already built on this machine
rebuild -t <tag>        # Tag this GRUB generation (uses --impure for HYDRIX_BUILD_TAG)
rebuild -v              # Verbose output

# Standalone break-glass recovery (never rebuilt by `rebuild`)
hydrix breakglass status
hydrix breakglass update
```

At the end of every `rebuild`, `hydrix breakglass --check-drift` compares the `nixpkgs` revision in `flake.lock` against the installed break-glass entry and reminds you to run `hydrix breakglass update` once you verify the new generation after a reboot.

### Supply VM (Isolated Host)

The supply VM enables nix builds while the host is isolated (`microvm-gate` stopped). It fetches dependencies via the router VM and writes build outputs directly to the host's `/nix/store`.

**Commands:**

```bash
# Build a single target
shard supply build surf
shard supply build host

# Build multiple targets in one session (eval cache stays warm)
shard supply build surf pentest dev

# Build and immediately switch host config (skips supply VM when all inputs are cached)
shard supply switch

# Fetch a target's sources and dependencies (stops the supply VM again; for several in a row,
# shard supply start first, then shard supply stop)
shard supply fetch pentest

# Update flake inputs without host network (rebuild -u / -U do this while isolated)
shard supply update                # every input
shard supply update hydrix         # one input

# Manual control
shard supply start                 # Start supply (stops host nix-daemon)
shard supply shell                 # Attach to supply console
shard supply status                # Check supply state
shard supply stop                  # Stop supply (restarts host nix-daemon)
```

**Updating inputs while isolated.** `shard supply update [input ...]` has the supply VM lock
the flake anew (`UPDATE`; `/mnt/hydrix` is read-only in the supply VM), add the new lock file to
the store it shares with the host and send its path. The host checks it (a store path of that
name holding a version 7 flake lock), writes `flake.lock` and lists the inputs that moved.
`--output-lock-file <file>` writes the checked lock to `<file>` instead and leaves
`flake.lock` alone (`hydrix update` uses it). The
fetched sources are in the host store and database already, so the host evaluates offline
afterwards. This works for a `path:` Hydrix input and for a remote one alike, and needs no
GitHub credentials: the supply VM only downloads public sources (private inputs would come
through git clones instead).

The same run fetches what no lock lists: the narHash-pinned sources profiles use during
evaluation (see Flake input roots below). `flake-input-roots.py --list-fetch` names the ones
missing from the host store, and the supply VM fetches them (`FETCH`: a pinned flake with every
input of its own lock through `nix flake archive`, a source tree through `nix flake prefetch`;
github refs with a full rev only). After `rebuild -u`/`-U` or `shard supply update` the host
evaluates every profile offline, as `nix flake update` leaves an online machine. A tier build
that still hits a missing source while isolated (a pin added since the update, a fetch without a
narHash) asks `Fetch it through microvm-supply and build again?` and retries once; without a
terminal it fails with `shard supply fetch <vm>`.

**Flake input roots.** An isolated host cannot download an input source a garbage collection
took. `scripts/lib/flake-input-roots.py` roots every input already in the store as
`/nix/var/nix/gcroots/hydrix-inputs/<input>` (its store path follows from the `narHash` in
`flake.lock`; inputs evaluation never fetched, such as an unused git input, are left alone).
`rebuild`, every `shard -b`, `shard supply update` and `shard -g gc` refresh them, and links
for inputs the lock no longer has go. Sources a profile fetches during evaluation are
rooted too when they carry a `narHash` (`profiles/<profile>/**/*.nix`, as
`pin-<profile>-<file>-<n>`): pulled packages' `builtins.fetchTree` pins, and
`builtins.getFlake "<ref>?narHash=..."` for a flake only that profile uses, with the inputs of
its own `flake.lock`. That keeps such a flake out of the config's inputs (nobody without the
profile fetches it) and still safe offline. A fetch without a `narHash` is not rooted: a
garbage collection takes it and the offline host can no longer evaluate that VM;
`shard supply fetch <vm>` brings it back.

**The supply VM builds itself.** While isolated, `shard -b supply` runs the supply VM's existing
build to build the new one (the host could not fetch the build tools a garbage collection
took); only the very first build, with no `current` yet, builds on the host.

**Named targets:**

| Target | Resolves To |
|--------|-------------|
| `surf` | `microvm-surf-<serial>` (this machine) |
| `pentest` | `microvm-pentest-<serial>` |
| `dev` | `microvm-dev-<serial>` |
| `comms` | `microvm-comms-<serial>` |
| `tor` | `microvm-tor-<serial>` |
| `task1` / `task2` / `task3` | `microvm-pentest-task<N>-<serial>` |
| `router` | `microvm-router-<serial>` |
| `gate` | `microvm-gate` (shared, not per-machine) |
| `supply` | `microvm-supply` (shared, not per-machine) |
| `host` | Host NixOS config |

**Operational flow:**

```
shard supply build surf

1. Host nix-daemon stops, /nix/store remounted R/W
2. Supply VM starts with virtiofs /nix/store access
3. Supply evaluates flake (cached after first build)
4. Dependencies fetched via router VM (has internet)
5. Build happens in supply, outputs written to host's /nix/store
6. Supply stops, /nix/store remounted R/O
7. Host nix-daemon restarts
8. Host builds packages instantly (all deps already in store)
```

```
shard supply build host   (rebuild while isolated)

1. Host evaluates the toplevel .drv (pure eval, nix-daemon still runs)
2. Local-cache fast path: if every missing .drv is local assembly, build
   directly offline on host and skip steps 3 to 5 (about 20 to 30 s saved)
3. Otherwise: host nix-daemon stops, supply starts
4. FETCHDRV <drv>: supply fetches substitutes and builds source fetches only
5. Supply stops, host nix-daemon restarts
6. Host builds the rest offline
7. nixos-rebuild switch --no-reexec --store-path <toplevel>
```

**Local flake inputs (`localInputs`):**

The supply VM evaluates the user flake from `/mnt/hydrix` (a read-only share of
`~/hydrix-config`). A local input such as `hydrix.url = "path:/home/<user>/Hydrix"` is
locked by its absolute host path, so the supply VM needs that path too.
`hydrix.supply.localInputs` shares each listed path read-only (enforced by the host
virtiofsd) at the same absolute path, and adds it to the supply VM's git `safe.directory`:

```nix
# infra/supply/default.nix
{config, ...}: {
  hydrix.supply.localInputs = ["/home/${config.hydrix.supply.hostUsername}/Hydrix"];
}
```

An offline build then resolves the input exactly as the host does. With `hydrix.url` on a
remote the share is simply unused. Every listed path must exist on the host, or the
supply's virtiofsd fails to start.

**Supply shell access:**

```bash
shard supply shell

# Inside supply:
nix flake metadata                        # Check flake inputs
nix build .#microvm-surf-<serial>     # Manual build (use your machine's serial)
exit                                       # Return to host, supply stops
```

**Status checking:**

```bash
shard supply status

# Output:
# Supply state: running
# Process ID: 12345
# Target: surf
# Progress: building...
```

**Recovery if supply crashes:**

```bash
# If supply is stuck
shard stop microvm-supply  # This also restores host nix-daemon

# If store is still rw after crash
sudo mount -o remount,ro,bind /nix/store
sudo systemctl start nix-daemon
```

**Persistent eval cache:**

The supply VM maintains an 8GB persistent volume (`supply-cache.img` at `/root/.cache/nix`) that survives restarts. First build after purge is slow (2+ min for flake eval); subsequent builds skip evaluation entirely.

To reset:
```bash
shard supply purge          # Remove supply-cache.img
shard supply start          # Rebuild clean cache
```

### Libvirt VMs

`hydrix.libvirt.enable` (default on with the graphical stack; `false` leaves it out) installs QEMU, libvirt,
virt-manager, virt-viewer, SPICE, swtpm and virtio-win. guestfs-tools (virt-customize, virt-sysprep, guestfish) is separate,
`hydrix.libvirt.guestfs.enable`, off by default: it carries a whole Linux appliance, several GB
of closure, and no Hydrix script uses it.

Hydrix ships no predefined libvirt images (the old `base-*`/`vm-*` outputs, `build-base` and
`deploy-vm` are gone; profile and task microVMs cover those roles). Create Windows guests with
`hydrix libvirt windows` (below) and anything else from an ISO in virt-manager.

**Networking.** The host never routes, so a libvirt VM gets internet only from a bridge the router serves. `virbr0` (libvirt's `default` network) is isolated and has no internet. `hydrix libvirt windows` uses `--bridge <br>` when given, else `hydrix.libvirt.defaultBridge`.

A dedicated network for standalone VMs keeps them out of your profile VMs' segments. It is declared in `flake.nix` (the router is a separate build and only sees networks passed there); the template's `flake.nix` has it, and `hydrix.libvirt.defaultBridge` is `br-libvirt` whenever a `standaloneNetworks` entry is named `libvirt`:

```nix
# flake.nix
standaloneNetworks = [
  { name = "libvirt"; subnet = "192.168.130"; routerTap = "mv-router-libv"; }
];
```

After `rebuild`, `br-libvirt` exists on the host and the router serves `192.168.130.0/24` (gateway and DNS `.253`, DHCP `.10`-`.200`), isolated from every other VM network and assignable to a Mullvad exit like any other. For VMs created by hand in virt-manager, set the NIC's network source to "Bridge device" `br-libvirt`; Windows needs the virtio-win drivers for a `virtio` NIC, or use `e1000e`. A test target on `br-pentest` shares the pentest VM's subnet, so the pentest VM reaches it directly, and it follows pentest's routing.

**Console windows** (`hydrix.libvirt.console`): with `chromeless = true` (the default), virt-manager's VM
windows (console and details) have no window decoration, menu bar or toolbar, so a guest's
console looks like any other tiled window with the normal Hyprland border. Tap Left Alt on its own
to show or hide the menu bar and toolbar, as with Alt in Firefox. The tap still reaches the guest;
to use another key (a Gdk key name such as `Menu`), change `_HYDRIX_MENU_KEY` in the patch. Leaving the console's keyboard and pointer grab uses `hydrix.libvirt.grabKey`
(Left Ctrl+Alt by default), after which Hyprland keybinds work again. It is a small patch to
virt-manager's `vmwindow.py` (Hydrix `host/libvirt/virt-manager-chromeless.patch`, Python only),
applied only when the option is on.

```nix
hydrix.libvirt.console.chromeless = false;  # normal virt-manager windows
hydrix.libvirt.grabKey = "65515";           # Super_L releases the grab
```

Guests resize to the window (`resize-guest`, set in virt-manager's dconf by Hydrix). `hydrix libvirt windows`
gives new VMs a 64 MB qxl framebuffer (`vgamem`): the old 16 MB default cannot hold a 2880x1800
desktop, so a guest could not reach the laptop panel's resolution. For an existing VM, set it while
the VM is shut off: `virsh edit <vm>`, and in `<video><model type='qxl' .../>` set
`vgamem='65536'`, or let `hydrix libvirt tune` do it (below).

**Windows VMs.** A guest only follows the window size with the SPICE guest tools installed (QXL
display driver and SPICE agent); without them it keeps a fixed resolution and the console letterboxes
it. Both come from the virtio-win ISO, which Hydrix takes from nixpkgs (`pkgs.virtio-win.src`, no
download by hand):

```bash
hydrix libvirt windows --name win11 --iso ~/Downloads/Win11.iso   # --memory 8192 --vcpus 4 --disk 80 --bridge br-libvirt
                                                          # --unattend <iso>: CD with autounattend.xml in its root
hydrix libvirt tune <vm>                                          # existing VM (shut off): shows changes, asks y/N
```

`hydrix libvirt windows` creates a Windows 11 VM with UEFI, TPM 2.0, a SATA disk (no driver needed during
setup), an e1000e NIC on `hydrix.libvirt.defaultBridge`, QXL with a 64 MB framebuffer, no SPICE USB
redirection, and the virtio-win CD attached, then opens the console at once so the firmware's
"Press any key to boot from CD" prompt is still showing (`--no-console` skips that). `hydrix libvirt tune` brings any existing VM (for example one
made in virt-manager's wizard) to the same display and USB settings, and attaches the virtio-win CD
to a Windows guest that has none. In Windows, once: run `virtio-win-guest-tools.exe` from that CD and
reboot.

---

## Shell

Fish shell with babelfish for fast environment variable sourcing.

Shell integrations are generated at build time and sourced, instead of running a program in
every new shell: fzf (`fzf --fish`) and zoxide (`zoxide init fish`) in Hydrix
`theming/programs/fish.nix`, following `programs.fzf`/`programs.zoxide`, and starship
(`starship init fish --print-full-init`) in `theming/programs/starship.nix`. Each of those
starts is slow over a VM's virtiofs store, so this mostly speeds up VM terminals.

### VM Terminal Speed

Two VM options make terminals in VMs open faster. Both are **on by default** in every profile
and task VM. To turn them off:

```nix
# layers/guests.nix: every profile VM (lib.mkDefault, so a profile can override)
hydrix.microvm.terminalDaemon.enable = lib.mkDefault false;
hydrix.microvm.storeCache = lib.mkDefault "auto";
```

```nix
# profiles/<name>/default.nix: one VM only
hydrix.microvm.terminalDaemon.enable = false;
hydrix.microvm.storeCache = "auto";
```

| Option | Default | What it does | Trade-off |
|--------|---------|----|-----------|
| `hydrix.microvm.terminalDaemon.enable` | `true` | A resident `alacritty --daemon` in the VM; `Mod+Return` / `shard -a <vm> alacritty` open a window of it at once (`alacritty msg create-window`) | One alacritty process stays running while waypipe is connected; its windows share that process, so if it exits (crash, `shard -R`) they all close. Launches it cannot serve start alacritty normally. |
| `hydrix.microvm.storeCache` | `"always"` | The guest keeps its view of the host store instead of revalidating every lookup | A store path the guest looked up before the host built it can stay invisible for a while; `"auto"` if a live switch (`shard -r`) cannot find its new system. |

Check what a VM has: `nix eval .#nixosConfigurations.<vm>.config.hydrix.microvm.terminalDaemon.enable`
(and `.storeCache`). Changes need a VM restart: `shard -bR <vm>`. The service is
`alacritty-daemon` in the VM (`systemctl status alacritty-daemon`), see
[waypipe - VM-Side Services](#waypipe---vm-side-services) and [Store Cache](#store-cache-storecache).

### VM Boot and Console

A profile or task VM's serial console goes to its `microvm@<vm>` journal on the host, and from
there to the boot overlay ([Glitch](#glitch), `console.*`). `microvm-profile-base.nix` keeps it to
lines worth reading and the boot free of waits:

- **Firmware:** `-bios qboot.rom`, QEMU's minimal firmware for the `microvm` machine type, instead
  of its default SeaBIOS build, which prints a banner and `Booting from ROM...`.
- **Kernel:** `qemu.serialConsole = false` with the serial port added in `qemu.extraArgs`, plus
  `console=ttyS0` on the command line. microvm.nix's own serial console also adds `earlyprintk`,
  which prints the kernel's whole early log (decompressor, memory map, KASLR) before `loglevel=4`
  applies. `edd=off` skips the BIOS disk probe and its `Probing EDD (edd=off to disable)` line (the
  disks are virtio); infra VMs set it too.
- **No console login:** `serial-getty@ttyS0` and `getty@tty1` are off. Nothing can type into
  that console (profile VMs have no `console.sock`, so `shard -c` is for infra VMs), so an
  autologin shell there only printed its prompt and made fish wait 10 s for a terminal reply.
  Linger starts the user manager without a login.
- **Known noise:** the kernel prints `PCI: Fatal: No config space access function found` on the
  microvm machine (it probes PCI config access before reading the ACPI table for the PCIe
  region, and finds it there). The overlay drops that exact line (`KNOWN_NOISE` in
  `theming/glitch/hydrix-ui/glitch/src/console.rs`); the journal keeps it.

Timing a boot: `journalctl -u microvm@<vm> -o short-unix`, from `Starting MicroVM` to
`Welcome to NixOS` (stage 2) and `Started waypipe Wayland compositor proxy`. An 8 GB profile VM
reaches stage 2 in about 8 s and waypipe in about 11 s; `init_on_free=1` adds about 12 s
([Guest Kernel Hardening](#guest-kernel-hardening-modulesvm-hardeningnix)). The
`hm-backup-cleanup` unit before home-manager searches only the home filesystem (`find -xdev`),
not the repo views mounted inside it.

### Abbreviations & Aliases

Hydrix sets abbreviations for its own commands (`hydrix.graphical.fish.abbreviations`; set it
to `{}` for none, or to your own set to replace them). Your own go in
`programs.fish.shellAbbrs` (home-manager), which adds to them and wins on a shared name. Also
`nf`, `nfu`/`nfuh` (flake update of this config, all inputs or Hydrix), `ncg`, `hyd` (cd into
the config, `git status`) and, on the host, `rb` for `rebuild`. Hydrix's fish setup also has
`hydrix.graphical.fish.theme` (syntax colors in palette names, vi cursor shapes), Ctrl+Z
(`fg`), double Escape (the last command with sudo), directory restore, and the functions
`mkcd`, `extract`, `toggle_vim_mode`. The command abbreviations:

| Abbreviation | Expands to | Purpose |
|--------------|------------|---------|
| `s` | `shard` | MicroVM lifecycle CLI |
| `sb` | `shard supply` | Supply VM |
| `sbu` | `shard supply update` | Update flake inputs through the supply VM |
| `hi` | `hydrix isolate` | Toggle the host network gate |
| `hbg` | `hydrix breakglass` | Break-glass recovery entry |
| `hf` | `hydrix focus` | Focus mode |

**Multi-VM commands** - every word and flag form of `shard` already accepts
multiple VM names directly, so no separate multi-VM subcommand is needed:

```fish
# Build multiple VMs at once
shard build files pentest surf

# Restart multiple VMs
shard restart files pentest surf dev

# Rebuild (build + switch) multiple VMs
shard rebuild vault files pentest surf

# Flag form combines actions too, run in the order given, flag-major across
# every listed VM (build both, then start both):
s -bs pentest surf
```

### Babelfish

NixOS modules often source bash scripts to set environment variables (e.g., `/etc/profile`). Fish needs to translate these. Two approaches:

| Method | How | Speed |
|--------|-----|-------|
| `foreign-env` | Spawns bash, diffs environment (~6 calls) | ~170ms |
| `babelfish` | Compiled Go binary, translates syntax directly | ~1ms |

Babelfish is enabled globally via `programs.fish.useBabelfish = true` in the fish module. This applies to both host and VMs.

### Prompt

Starship prompt with git status, directory, command duration. Configured per-host via Hydrix options.

### Navigation

Zoxide for frecency-based `cd` (`z <partial-path>`). Initialized in fish config.

---

## Workspace Integration

Workspaces are mapped to VMs via the `hypr-ws-app` script (`shard run <cmd>`, the `terminal` and `browser` actions). Pressing `Super+Return` launches a terminal in the correct context, host or VM, based on the focused workspace.

### Workspace Mapping

| Workspace | Target | Behavior |
|-----------|--------|----------|
| WS1 | Host | Always host terminal |
| WS2 | Pentest VM | Active VM tracking |
| WS3 | Surf VM | Active VM tracking |
| WS4 | Comms VM | Fixed (comms) |
| WS5 | Dev VM | Active VM tracking |
| WS6 | Tor VM | Fixed (tor) |
| WS7-9 | Host | Always host terminal |
| WS10 | Router | Serial console |

> **Note**: VM workspaces are dynamic \- they're read from `/etc/hydrix/vm-registry.json` at runtime. Adding a new profile VM automatically adds its workspace mapping. No hardcoded workspace→VM tables in scripts.

### vm-registry Integration

All workspace→VM routing reads from `/etc/hydrix/vm-registry.json` at runtime:

```
shard run (Super+Return)
  -> get focused workspace number
  -> query vm-registry for profile at that workspace
  -> return "profile:select" or "host" or "router"
  -> launch app on appropriate target
```

**workspace-desc module** (status bar) - Shows workspace label (e.g., "SURF") with colored underline:

```bash
# Runtime lookup (no hardcoded values)
jq -r --argjson w "$ws" \
  'to_entries[] | select(.value.workspace == $w) | .value.label' \
  /etc/hydrix/vm-registry.json
```

**focus module** (status bar) - Shows which VM type is focused on each workspace, using the same registry lookup.

**focus menu** (launcher) - Press `Mod+F4` to enter focus mode. The menu is built by scanning vm-registry for all profile VMs.

### Active VM Tracking

For workspace types that support multiple VMs (pentest, surf, dev), `hypr-ws-app` remembers your last-used VM in `~/.cache/hydrix/active-vms.json`.

**Selection logic**:
1. If active VM is set and still running → use it
2. If active VM stopped → find all running VMs of that type
   - Exactly one → use it, update active
   - Multiple -> show launcher selection menu, update active
   - None → fall back to host, clear active

**Manual VM selection**: Use the `vmSelect` action (`Mod+Shift+M` in the default binds) to choose which VM is "active" for that type.

### Launch Flow

```
Super+Return
  -> hypr-ws-app alacritty
  -> detect focused workspace
  -> query vm-registry for workspace->VM mapping
  -> if VM not running: notify "use shard start <vm>", exec host terminal
  -> if waypipe-connect not running: start it (setsid, background), wait 1s
  -> poll vsock:14509 STATUS every 1s until "waypipe" (up to 20s)
  -> send "alacritty" to vsock:14508 (waypipe-launch)
  -> VM runs alacritty with WAYLAND_DISPLAY=waypipe-0
  -> window appears on host desktop, compositor routes it to correct workspace
```

### waypipe VM Forwarding

VM apps appear as individual windows on the host desktop with no visible border between "VM app" and "host app".

**Architecture:**

```
VM side (waypipe server):                   Host side (waypipe client, patched):
  App -> WAYLAND_DISPLAY=waypipe-0             waypipe --vsock --socket <CID>:<PORT> \
  waypipe --vsock --socket <PORT> server          --title-prefix "[<key>] " client
                                                (WAYLAND_DISPLAY = hydrix-secctx socket)
    -> connects to host vsock:<PORT>           ↑ listens; only that VM's CID is accepted
```

The VM's waypipe server connects *out* to the host (VM→HOST vsock works because `vhost_vsock` is loaded on the host). The host's waypipe client listens on a per-VM vsock port.

**The host decides a VM's identity and rights, never the VM** (`<key>` is the VM's registry name:
`surf`, `pentest`, `pentest-task1`, ...):
- Security context: `hydrix-secctx` (Hydrix `theming/wm/hyprland/secctx/`, Rust), started by
  `waypipe-connect` outside the sandbox, creates a Wayland security context (app id
  `hydrix-<key>`) and holds it open; the waypipe client gets only that context's socket
  (`$XDG_RUNTIME_DIR/hydrix-secctx/<key>.sock`) as `WAYLAND_DISPLAY`, never the compositor
  socket. Hyprland treats every connection through it as sandboxed and offers only its
  unprivileged protocols: windows, input, the regular clipboard, dmabuf. No screencopy,
  data-control, virtual keyboard/pointer, input-method, layer-shell, gamma or foreign-toplevel,
  for the VM's applications and for the waypipe process itself, so neither a VM nor an exploited
  host waypipe can capture the screen, read the clipboard in the background or type into host
  windows.
- `--title-prefix "[<key>] "`: set on the host side, so a VM cannot omit it or claim another VM's.
  Window rules, borders, focus mode and clipboard groups key on it.
- `--socket <CID>:<PORT>`: stock waypipe ignores the CID in client mode and accepts any VM; the host
  builds waypipe with `theming/wm/hyprland/waypipe-vsock-peer-cid.patch`, which drops (and logs
  `Rejected vsock connection from CID ...`) any connection from another VM's CID. VMs keep the stock
  waypipe.
- The host client runs sandboxed, as the transient user unit `waypipe-client-<key>`
  (`systemd-run` from `waypipe-connect`): no view of `$HOME` or `/run/user` except the compositor
  socket, a private `/tmp` (its security-context socket), a read-only system, no network (Unix
  and vsock sockets only), a syscall filter and no writable-executable memory. It still decodes
  the VM's h264 stream (kept for CPU), so this sandbox is what contains a decoder bug.
  `systemd-analyze --user security waypipe-client-<key>` shows the exposure score.
- Inside a VM, `wl-copy`/`wl-paste` have no data-control and fall back to a small focus window
  (it stays empty when clip-guard blocks the read).
- VM windows cannot fullscreen, maximize or focus themselves, nor grab host keybinds
  (keyboard-shortcuts-inhibit): generated window rules for `[<key>]` titles plus hypr-clip-guard,
  which identifies VM windows by process (untitled ones too), suppresses those requests and tags
  them `hydrix-vm` and `vm-<key>` (focus borders use the tag). Your own `Mod+F` still fullscreens
  a VM window; a VM app's own fullscreen (a video player, F11) does not.

Audit and reasoning: hydrix-config `investigations/vm-attack-surface/waypipe-2026-10-11.md`.

**Session lifecycle:**

| Event | What happens |
|-------|-------------|
| `shard start <vm>` | Polls `PING` on vsock:14509 until VM responds `OK`, then starts `waypipe-connect <vm>` in background + sends notification |
| `waypipe-connect` starts | Starts host-side `waypipe client` listener, sends `waypipe-reconnect` to VM via vsock:14509 |
| VM receives `waypipe-reconnect` | Restarts `waypipe-vsock`; VM's waypipe server connects out to host vsock port |
| Compositor starts (VMs already running) | `waypipe-connect-all` spawns one poller per running VM; each polls `PING->OK` then starts `waypipe-connect` immediately |
| App launched | `hypr-ws-app` sends command to vsock:14508; VM runs app under `WAYLAND_DISPLAY=waypipe-0` |
| Connection drops | VM `waypipe-vsock` has `Restart=always`; host `waypipe-connect` has restart loop - both self-heal |
| `hydrix session exit` | Kills all `waypipe-connect` processes; pushes `stop` to VMs; unsets `WAYLAND_DISPLAY` |

**Display mode selection (vsock:14509):**

The `display-mode` service on each VM accepts these commands:

| Command | Effect |
|---------|--------|
| `waypipe` | Starts/restarts waypipe-vsock + waypipe-launch |
| `waypipe-reconnect` | Unconditional restart, used by `waypipe-connect` on startup/reconnect |
| `STATUS` | Returns `"waypipe"` or `"none"` |
| `stop` | Stops all display services (WM exiting) |
| `PING` | Returns `"OK"` (VM readiness check) |

**Known gotcha \- `set -e` and the restart loop:**

`waypipe-connect` uses `set -euo pipefail`. The `waypipe client` command exits non-zero when the VM disconnects cleanly. Without `|| true` on the waypipe invocation, the bash wrapper exits silently and the restart loop never runs - leaving the host with no active tunnel while `pgrep` still finds nothing, causing `hypr-ws-app` to keep trying to start the tunnel from scratch. The fix: `waypipe client || true` in the while loop.

**Known gotcha \- STATUS false positive:**

`STATUS` checks both `[[ -S /run/user/1000/waypipe-0 ]]` AND `systemctl is-active --quiet waypipe-vsock`. Checking only the socket file is insufficient, it can persist after the service has stopped (crashed, or stopped by `stop` push). If STATUS incorrectly returns `"waypipe"`, `hypr-ws-app` proceeds to launch the app which then fails silently (app starts in VM but no window appears on host).

### waypipe - VM-Side Services

Three systemd services run in each graphical profile VM:

**`display-mode.service`** - runs as root, listens on vsock:14509. Handles mode switching and readiness signalling. Accepts: `PING` (returns `OK`), `STATUS` (returns `waypipe`/`none`), `waypipe` (starts waypipe-vsock + waypipe-launch, restarts them only when the socket is missing, so running apps stay), `waypipe-reconnect` (always restarts both; waypipe-connect sends it for a fresh host listener), `stop` (stops all display services, leaves VM in neutral state ready for next start), `DIAG` (read-only: waypipe-vsock state, whether the socket exists, the `/run/user/1000` mount and when each started, the last waypipe-vsock journal lines). waypipe-vsock, waypipe-launch and pulse-vsock start after `user-runtime-dir@1000.service`, and the user lingers, so the tmpfs logind mounts at `/run/user/1000` is in place before any socket is made there and stays until shutdown; a later mount would hide the sockets while the services keep running.

Runs as root because starting/stopping system services requires it. STATUS returns `"waypipe"` only when both `/run/user/1000/waypipe-0` exists AND `waypipe-vsock` is active - checking the socket file alone is insufficient since it can persist after the service crashes.

**`waypipe-vsock.service`** - runs as the user, started on-demand by display-mode. Connects outward to the host (CID 2) on the per-VM waypipe port (`14600 + CID - 100`). Key details:
- `ExecStartPre`: creates `/run/user/1000/` and removes any stale `waypipe-0` socket from a previous session
- `--display waypipe-0`: creates the Wayland proxy socket that apps inside the VM connect to via `WAYLAND_DISPLAY=waypipe-0`
- No `--title-prefix`: the host's waypipe client sets it (see Architecture above)
- `Restart=always`, `RestartSec=5s`: self-heals if the tunnel drops

**`waypipe-launch.service`** - runs as the user, listens on vsock:14508. Receives one-line app launch commands from the host. On receipt:
1. Waits up to 5s for `/run/user/1000/waypipe-0` to exist
2. Runs the command with `WAYLAND_DISPLAY=waypipe-0`, `XDG_RUNTIME_DIR=/run/user/1000`, and correct nix profile `PATH`
3. Uses `setsid` to detach the launched app from the socat connection - the app keeps running after socat closes

**`alacritty-daemon.service`** (on by default, `hydrix.microvm.terminalDaemon.enable`) - one resident
`alacritty --daemon` per VM, started and stopped with `waypipe-vsock` (its Wayland connection
runs through it), with the same environment as `waypipe-launch`. An `alacritty` launch
(`Mod+Return`, `shard -a <vm> alacritty`) becomes `alacritty msg create-window`, which opens at
once instead of starting alacritty; arguments `create-window` does not accept fall back to a
normal start. Its terminals share one process, so they all close if it exits. Turning it
off: [VM Terminal Speed](#vm-terminal-speed).

### waypipe - Host-Side Scripts

**`waypipe-connect <vm-name>`** (`shard display <vm>`, off PATH) - establishes and maintains the host-side tunnel:
1. Looks up the VM's CID and registry key from `/etc/hydrix/vm-registry.json`
2. Kills any stale waypipe process on the per-VM port
3. Starts `hydrix-secctx` (security context for `hydrix-<key>`), then the patched `waypipe --vsock --socket CID:PORT --title-prefix "[<label>] " client` in the sandboxed unit (label: the key, or `<profile>-<engagement>` for a bound task slot), with only the security-context socket (listening for that VM's outbound connection only)
4. Sends `waypipe-reconnect` to the VM via vsock:14509 and waits for `STATUS` to confirm the tunnel, then checks `STATUS` again 2s and 5s later. A failed check writes the VM's `DIAG` reply to the log (`/tmp/waypipe-connect-<vm>.log`, lines `  VM: ...`), and a tunnel lost after the first check is reconnected. `shard -s`/`-R` wait for this verdict and print it (`waypipe tunnel live`, or the failure with the `VM:` lines)
5. Restart loop: if waypipe exits, restarts it automatically - requires `waypipe client || true` so the `set -euo pipefail` wrapper does not exit on non-zero waypipe exit
6. A watcher ends the script, and with it the listener, as soon as `microvm@<vm>` stops, however it stopped (`shard -S`, a shutdown inside the VM, a crash). Changes to these flags apply when the listener restarts: `shard -R <vm>`

**`shard run <command>`** (`hypr-ws-app`, off PATH) - workspace-aware app launcher:
1. Detects focused workspace via `hyprctl activeworkspace -j`
2. Looks up which VM owns that workspace in `vm-registry.json`
3. If `waypipe-connect` is not running for that VM, starts it and waits for the tunnel
4. Polls vsock:14509 `STATUS` up to 13s until it returns `"waypipe"`; after 3s it sends `waypipe`, which restarts the VM's waypipe server if its socket is missing. A failure notification includes the start of the VM's `DIAG` reply
5. Sends the command to vsock:14508 (`waypipe-launch`)

**`vm-push-display-mode`** - pushes `waypipe` mode to all running profile VMs via vsock:14509. Called at Hyprland startup so VMs already running when the compositor starts get pinged immediately.

### waypipe - Window Routing

VM windows are routed to the correct workspace by the compositor via title-prefix matching. The title prefix is set by the host's waypipe client (`--title-prefix "[<label>] "`, `waypipe-connect`): the registry key, so task slots carry their own key (`[pentest-task1] `), or `<profile>-<engagement>` for a slot bound to an engagement (`[pentest-google] `, rules for those come from `~/.config/hypr/vm-labels.lua`, see [Task Slots](#task-slots-per-engagement-vms)). Compositor config:

```lua
-- generated by Hydrix theming/wm/hyprland/hyprland.nix from the VM registry
hl.window_rule({ match = { title = "^\\[surf\\].*" }, workspace = "3" })
hl.window_rule({ match = { title = "^\\[pentest\\].*" }, workspace = "2" })
hl.window_rule({ match = { title = "^\\[pentest-task1\\].*" }, workspace = "2" })
```

The trailing `.*` is required: Hyprland matches the whole title.

Rules are generated at build time from `vm-registry.json` so adding a new profile VM automatically adds the corresponding window routing rule after a rebuild.

### waypipe - Session Cleanup

A persistent `WAYLAND_DISPLAY` in the systemd user environment after the compositor exits causes problems for anything gated on `ConditionEnvironment=!WAYLAND_DISPLAY`.

**`hydrix session exit`** - ends the session cleanly from any terminal:
1. Kills all `waypipe-connect` processes and host waypipe clients
2. Pushes `stop` to all running VMs via vsock:14509 in the background (VMs stop display services, return to neutral state)
3. Unsets `WAYLAND_DISPLAY` and `DISPLAY` from the systemd user environment
4. Exits the compositor (`hyprctl dispatch exit`), which ends `hyprland-launch`

### Adding a New Profile VM

**Use the scaffold script**, it auto-discovers the next free CID/workspace, creates all files, and stages them for git:

```bash
hydrix profile new myprofile
```

The script scans existing profiles for the next free CID (starts at 107), prompts for any values it can't auto-derive, copies `templates/profiles/_template/`, substitutes `__PLACEHOLDER__` values, and runs `git add`. Profile VMs are **auto-discovered** by the flake and enabled on the host (`hydrix.microvmHost.knownVms`), no manual wiring in `flake.nix` or the machine config required. It then offers the host `rebuild` (bridge, registry), one `shard -b router transfer <name>` (files left out with `transferAccess = false`) and a restart of router and files.

**After scaffolding, complete integration manually:**

1. Declare in `machines/<serial>.nix` (optional, only for non-default settings): `hydrix.microvmHost.byName.myprofile = { autostart = false; };`
2. Customise `profiles/myprofile/default.nix`: colorscheme, RAM/vCPUs, packages
3. Add VPN if needed: `myprofile = "<node>";` in `hydrix.router.vpn.mullvad.assign` (nodes: `hydrix vpn list`)
4. Rebuild in order (router and transfer VM have TAPs baked into their QEMU runner):
```bash
rebuild                       # creates bridge, updates tapLookupScript + vm-registry
shard rebuild router transfer      # picks up new subnet TAP + new bridge leg
shard build myprofile && shard start myprofile
```

**What auto-adapts after rebuild** (no manual wiring needed):
- `hypr-ws-app` routes workspace -> new VM (reads vm-registry at runtime)
- status bar `workspace-desc` shows new label; `focus` shows new VM type
- focus menu includes new VM
- `shard router status` includes the new bridge

**What you add manually:**
- Dedicated keybindings (e.g., `Mod+Control+b` always opens browser on surf VM)
- App-specific shortcuts if you want them beyond workspace-routing

---

## Lockscreen

The lockscreen uses **`hyprlock`** (`theming/wm/hyprland/lockscreen.nix`) paired with
**`hypridle`** and live pywal integration (`~/.config/hypr/colors-lock.conf`):

- **Activation**: `Mod+Shift+E` (or `loginctl lock-session` / sleep inhibitor via `hypridle`)
- **Auto-lock & lock-dim**: configurable idle timeout (`hydrix.graphical.lockscreen.idleTimeout`) and optional screen dimming while locked (`dim.timeout`)
- **Features**:
  - Wal-colored password field, clock, and date (`hydrix.hyprland.hyprlock.widgets`)
  - Optional `hydrix.glitch.lock.enable` ("LOCKED" glitch title + glitching clock/date/blocks)
  - Extensible `hydrix.hyprland.hyprlockBlocks` (e.g. battery block, plus `hydrix.quickshell.dashboard.lockscreen.enable` for live VMS and NETWORK panels on every monitor)

### Configuration

```nix
hydrix.graphical.lockscreen = {
  idleTimeout = 600;               # seconds before auto-lock
  battery.enable = true;           # show battery block on lockscreen
  dim.timeout = 60;                # dim display after 60s while locked
  blur = true;                     # blur the screenshot behind it (SDDM too)
  brightness = 0.5;                # its brightness (1 = unchanged)
  grace = 5;                       # seconds after locking in which any input unlocks
};
hydrix.hyprland.hyprlockExtraConfig = "...";            # raw hyprlock.conf sections
```

The layout itself (field, clock, date and the block row, stacked at equal gaps) is computed
from the glitch geometry, so it is not a forkable component: change it through these options,
your own `hyprlockBlocks` and `hyprlockExtraConfig`.

```nix
hydrix.quickshell.dashboard.lockscreen.enable = false;  # VMS & NETWORK blocks are on by default
hydrix.quickshell.dashboard.lockscreen.opacity = 0.6;   # default 0 (floating text); > 0 adds a color0 box
```

---

## Keybindings

Hydrix ships a default bind set: Hyprland's stock binds plus one bind per Hydrix function
(component `hyprland-binds`, `theming/wm/hyprland/components/hyprland-binds/`). Where both want a key, the Hydrix function keeps
it (`Mod+Q` closes, `Mod+M` is the VM menu, `Mod+P` the vault, `Mod+R` resize); Hyprland's
exit lives only on `Mod+Ctrl+Shift+E`, and its pseudotile and toggle-split binds are left out.

Every bind has a name in `hydrix.hyprland.binds`, and Hydrix sets each field as a default, so
your config holds only what differs:

```nix
# modules/hyprland.nix (or any module in layers/hosts.nix)
hydrix.hyprland.binds = {
  browser.key = "W";                  # move a default bind
  todo.enable = false;                # drop one
  nixSearch = {                       # add your own
    mods = ["SUPER"];
    key = "N";
    exec = "shard run firefox https://search.nixos.org";
  };
};
```

A bind runs `dispatch` (a Hyprland dispatcher by its Lua name, see `render.nix`), else `exec`
(a command), else `action` (a [named action](#named-actions)). Setting `exec` on a default
action bind replaces the action; to give a default `exec` bind an action, also set
`exec = null;`. Other fields: `mods`, `key`, `description`, `locked`, `repeating`, `mouse`,
`release`. Binds on the same keys all fire, and a build warning names them: turn the one you
don't want off. Submaps (the resize mode) stay in `hydrix.hyprland.config.submaps`.

`hydrix binds` lists every active bind (keys, name, and its `description` or what it runs);
`hydrix binds <text>` filters on keys, name or command, `hydrix binds --json` prints the list
as JSON. The help popup (`Mod+I`) reads the same list, so it shows your keys: Hydrix's
functions under their categories, every other bind under Other, by its `description` when
set.

Binds for a Hydrix function are named after the action (table below). The others:

| Name | Key | Does |
|---|---|---|
| `close` | `Mod+Q` | Close window |
| `fullscreen` | `Mod+F` | Fullscreen |
| `float` | `Mod+Shift+Space` | Toggle floating |
| `resizeMode` | `Mod+R` | Resize mode (arrows or hjkl, Escape/Return leaves) |
| `focusLeft`, `focusDown`, `focusUp`, `focusRight` | `Mod+arrows` | Focus direction |
| `workspace1` to `workspace10` | `Mod+1-0` | Switch workspace |
| `moveToWorkspace1` to `moveToWorkspace10` | `Mod+Shift+1-0` | Move window to workspace |
| `toggleSpecial` / `moveToSpecial` | `Mod+minus` / `Mod+Shift+minus` | Special workspace / move window there |
| `screenshot` | `Mod+F12` | Screenshot to `~/screenshots` |
| `mouseMove` / `mouseResize` | `Mod+left/right mouse` | Drag / resize |
| `workspaceNext` / `workspacePrev` | `Mod+scroll` | Scroll through workspaces |

**The old list.** `hydrix.hyprland.config.binds` (a list of binds) still works: when set, it
replaces every bind, Hydrix's defaults included, and `hydrix.hyprland.binds` is ignored. A build
warning says so. To move over, delete the list and keep only the binds that differ from the
defaults, by name.

### Named actions

A Hydrix function is bound by name, not by script:

```nix
hydrix.hyprland.binds.vault = { mods = ["SUPER"]; key = "P"; action = "vault"; };  # Hydrix's default
```

`hydrix.hyprland.actions` maps each name to the command that currently implements it, so a
bind keeps working when Hydrix renames or replaces the script, and the QuickShell-or-fallback
choice is made by Hydrix. A bind naming an unknown action fails evaluation. Point an action at
your own command, or add your own name:

```nix
hydrix.hyprland.actions.browser = "shard run qutebrowser";
```

| Action (and bind name) | Key | Does |
|---|---|---|
| `terminal` | `Mod+Return` | Terminal in the workspace's VM, else on the host |
| `hostTerminal` | `Mod+Shift+Return` | Terminal on the host |
| `floatTerminal` | `Mod+S` | Floating terminal |
| `apps` / `hostApps` | `Mod+D` / `Mod+Shift+D` | App launcher (workspace-aware / host) |
| `focusMenu` | `Mod+F4` | Focus mode menu |
| `help` | `Mod+I` | Keybinding help |
| `notifyPanel` | `Mod+Shift+N` | Notification history |
| `browser` | `Mod+B` | Browser in the workspace's VM |
| `fileManager` | `Mod+Shift+F` | `hydrix.fileManager` in the workspace's VM |
| `files` | `Mod+O` | File and PDF browser (VM and host tabs) |
| `vmMenu` / `vmSelect` | `Mod+M` / `Mod+Shift+M` | VM control panel / VM app launcher |
| `hydrix vault` | `Mod+P` | Password picker |
| `routerConsole` | `Mod+Shift+R` | Router serial console |
| `bluetooth` / `audioPanel` | `Mod+Shift+B` / `Mod+Shift+A` | Panels |
| `todo` | `Mod+Shift+T` | Todo list |
| `mute`, `volumeDown`, `volumeUp` | `Mod+F1/F2/F3` | `hydrix audio` |
| `brightnessDown/Up` | `Mod+F7/F8` | Brightness |
| `vibrancyDown/Up` | `Mod+Shift+F7/F8` | Blur vibrancy |
| `monitorLayout` | `Mod+F9` | Monitor arrangement GUI |
| `toggleMouseFocus` | `Mod+Ctrl+M` | Toggle focus-follows-mouse |
| `gapsInnerUp/Down`, `gapsOuterUp/Down` | `Mod+Shift+arrows` | Adjust gaps |
| `wallpaper` / `wallpaperBlack` | `Mod+W` / `Mod+Shift+W` | Wallpaper picker / black wallpaper |
| `lock` / `suspend` / `powerMenu` | `Mod+Shift+E/S/Q` | Session |
| `exit` | `Mod+Ctrl+Shift+E` | End the session |

---

## Scripts Reference

All scripts are wrapped via Nix and available in PATH after installation.

### Build & System

| Command | Purpose |
|---------|---------|
| `rebuild [-u\|-U\|-p\|-a\|-t <tag>\|-v]` | Rebuild single-entry host system (fast offline path or via supply VM) |
| `hydrix breakglass status\|update\|confirm\|gc` | Manage standalone TTY break-glass recovery boot entry |
| `hydrix news [--all\|--mark-read]` | Unread Hydrix news, every entry, or mark all read ([§ News](#news)) |
| `hydrix info` | Keybindings, commands and tips from this document, in a pager |
| `hydrix profile new [<name>]` | Scaffold a profile VM from `templates/profiles/_template` ([§ Adding a New Profile VM](#adding-a-new-profile-vm)) |
| `hydrix usb list\|attach\|detach\|host` | USB storage for VMs ([§ USB](#usb-microvm-usb)) |
| `hydrix audio <command>` | Output (speakers, headphones, bluetooth, toggle), volume, mute, status |
| `hydrix todo [ls\|add\|toggle\|...]` | The dashboard's todo list; an editor without arguments |
| `hydrix session exit` | End the Hyprland session from any terminal |
| `hydrix lock [timeout [SECONDS]]` | Lock the screen now; show or set the idle time before it locks |
| `hydrix binds [<text>\|--json]` | Every active Hyprland bind: keys, name, what it does ([§ Keybindings](#keybindings)) |
| `hydrix keys` | Alacritty's keyboard keys (vi mode, hints, font size) |
| `hydrix launcher [drun\|run\|dmenu]` | Pick an application, a program on PATH, or a line from stdin (for scripts) |
| `hydrix diff [target] [-r] [-f <path>] [--json]` | Settings your config sets against the value without them; `=` marks redundant ones ([§ Comparing with upstream](#comparing-with-upstream)) |
| `hydrix update [target] [-i <input>\|-a] [--apply]` | Preview a flake update: news, changed defaults, warnings, package versions; `--apply` writes the lock ([§ Previewing an update](#previewing-an-update)) |
| `hydrix fork [name]`, `unfork`, `merge`, `restore`, `diff <name> [--upstream]` | Take a component local, go back, merge Hydrix's changes into it, start over from Hydrix's copy, compare ([§ Components](#components)) |

### Host Network Gate & Status

| Command | Purpose |
|---------|---------|
| `hydrix isolate [on\|off\|toggle\|status]` | Host network gate: `on` stops `microvm-gate` (isolated), `off` starts it; no argument toggles |
| `hydrix-net-online` | Exit 0 if host has internet egress (`gate` running or break-glass), 1 otherwise |
| `shard router status` | Router VM, gate and bridges |

### WiFi Management

| Command | Purpose |
|---------|---------|
| `hydrix wifi` | Show status: current SSID, known networks, router connections not yet saved |
| `shard router wifi [connect\|forget SSID]` | The router's connection; connect or drop a network without saving it |
| `hydrix wifi add SSID PASSWORD` | Push network to router NM, save to credential store |
| `hydrix wifi pull` | Merge all router NM connections into credential store |
| `hydrix wifi list` | Show known networks in credential store |
| `hydrix wifi remove SSID` | Remove a network from credential store and router NM |

The credential store is `secrets/wifi.yaml` (sops), created on the first save. See
[WiFi Credential Management](#wifi-credential-management-hydrix-wifi).

### MicroVM

| Command | Purpose |
|---------|---------|
| `shard <cmd>` | MicroVM management CLI |
| `shard build <name>` | Build/rebuild VM |
| `shard start <name>` | Start VM (polls PING->OK, starts display tunnel) |
| `shard app <name> <cmd>` | Launch app in VM |
| `shard run <cmd>` | Run a command in the focused workspace's VM (the host on a host workspace) |
| `shard display [<vm>...\|stop]` | Connect, reconnect or stop VM display tunnels |
| `shard stop <name>` | Stop VM |

### Package Sync (hydrix package)

| Command | Purpose |
|---------|---------|
| `hydrix package list [--dev]` | List staged (or not yet staged) packages in running VMs |
| `hydrix package review <pkg> [--from <vm>]` | Show a staged package |
| `hydrix package pull <pkg> --target <type>` | Pull to profile packages (`--force` replaces a hand-edited file) |
| `hydrix package status` | Show packages per profile |
| `hydrix package remove <pkg> --target <type>` | Remove from profile packages |

### Colorscheme

| Command | Purpose |
|---------|---------|
| `hydrix colors set <image>` | Apply colorscheme from image |
| `hydrix colors random` | Random wallpaper colorscheme |
| `hydrix colors restore` | Revert to configured scheme |
| `hydrix colors refresh` | Reload all apps |
| `hydrix colors save <name>` | Save current as scheme |

### VPN

On the host: `hydrix vpn list|import|add|remove|rename` (the exit-node pool,
`secrets/exit-nodes.yaml`), `shard router vpn [status]`, `shard router vpn <network>
<node>|on|off|direct|blocked` and `shard router vpn test <node>`. The same routing runs on the
router console (`shard -c router`):

| Command | Purpose |
|---------|---------|
| `vpn-assign <network> <node>` | Route a network through an exit node (connects it) |
| `vpn-assign <network> on\|off\|direct\|blocked` | Boot route, direct, or kill switch |
| `vpn-assign <tunnel> connect\|disconnect` | Bring a WireGuard tunnel up or tear it down |
| `vpn-assign list` / `test <node>` | Exit nodes; test one without routing through it |
| `vpn-assign help` | All commands and examples |
| `vpn-status` | Show all bridge assignments and tunnel state |

See [Mullvad VPN](#mullvad-vpn) for full setup instructions.

### Utilities

| Command | Purpose |
|---------|---------|
| `xrun <cmd...>` | Run an X11 app on a dedicated, ephemeral `xwayland-satellite` display (torn down on exit) |
---

## Quality of Life

### Monitor Layout

A newly connected monitor is normally placed by Hyprland's own `auto` heuristic (the
framework's wildcard `hl.monitor({ output = "", mode = "preferred", position = "auto", scale = "1" })`
rule), and a manual `hyprctl eval` monitor reposition is pure runtime state - it doesn't survive
the next `hyprctl reload` (colour changes, VM-registry regen, etc. all trigger one), so it
silently resets.

`hydrix display layout` remembers a position per physical monitor, matched by its EDID
`description` rather than its port name (`DP-1`/`HDMI-A-1`), so the same monitor keeps its
saved position regardless of which port or dock it's plugged into. Saved positions are
written as explicit `desc:`-matched `hl.monitor(...)` rules into `~/.config/hypr/monitor-layout.lua`,
required by `hyprland.lua` after the framework's wildcard fallback - so a position is part of the
actual config Hyprland re-reads, not a one-off runtime change that the next reload wipes out.

| Command | Purpose |
|---------|---------|
| `hydrix display layout set <pos> [name]` | Position a monitor: `left`/`right`/`top`/`bottom`/`above`/`below`/`auto`/`WxH`. Defaults to the focused monitor if `name` is omitted. |
| `hydrix display layout gui` | Launch `nwg-displays` for drag-and-drop arrangement; layout is captured and saved on exit. Bound to `Mod+F9`. |
| `hydrix display layout apply` | Re-write the config snippet from saved state and force a reload. |
| `hydrix display layout list` | Show saved positions. |
| `hydrix display layout forget <match>` | Drop a saved entry (substring match on description). |

Hyprland re-applies the saved `desc:` rule to a reconnecting monitor on its own, since it is
already part of the loaded config; the QuickShell bar follows monitor changes by itself.

---

## Troubleshooting

### Transfer VM Transfer Fails (`curl rc=7`)

`curl rc=7` means the destination VM isn't reachable. The transfer VM reaches each profile VM at `<subnet>.10` over a dedicated TAP on that bridge.

**Check 1 - TAP on correct bridge:**
```bash
bridge link show | grep mv-xfer   # Each should say "master br-<profile>"
```
If any TAP shows the wrong bridge, trigger the repair service:
```bash
sudo systemctl restart microvm-tap-bridges
bridge link show | grep mv-xfer   # Verify
```
If that doesn't fix it, the lookup script may not know about the profile yet (host not rebuilt after adding the profile). Run `rebuild` first, then restart the repair service.

**Check 2 - Profile VM has correct static IP:**
From the transfer VM console (`shard console microvm-transfer`), ping the target VM:
```bash
ping 192.168.102.10   # Replace with target subnet
```
If unreachable, the profile VM may have the wrong IP. Check `subnet` in `profiles/<name>/meta.nix` (`mkFlake` sets `hydrix.networking.vmSubnet` from it, and the static IP follows), then rebuild and restart the profile VM.

**Check 3 - Files-agent responding on profile VM:**
```bash
# From host:
echo "PING" | socat -T5 - VSOCK-CONNECT:<cid>:14506
# Expected: PONG
```
Port 8888 on each profile VM only accepts connections from the transfer VM's `.2` address on that bridge. If the transfer VM TAP was on the wrong bridge it had the wrong source IP, and iptables would drop it even if the VM was otherwise reachable.

### MicroVM Won't Start

```bash
# Check logs
shard logs <name>

# Verify vsock CID is unique
shard list

# Ensure host modules are loaded
lsmod | grep vhost_vsock
```

### Waypipe: App Launches But No Window Appears

The app was accepted by `waypipe-launch` but no window appeared on the host. The waypipe tunnel is broken.

```bash
# 1. Check tunnel status from the VM side
printf 'STATUS\n' | socat -T3 - VSOCK-CONNECT:<CID>:14509
# Expected: "waypipe"
# If "none": waypipe-vsock is not running in the VM

# 2. Check if waypipe-connect is alive on the host
pgrep -af "waypipe-connect"

# 3. Check the waypipe-connect log for silent exits
cat /tmp/waypipe-connect-<vm-name>.log

# 4. Check waypipe-vsock journal inside the VM
printf 'JOURNAL_WAYPIPE\n' | socat -T3 - VSOCK-CONNECT:<CID>:14509

# 5. Manual reconnect (kills stale tunnel, starts fresh, watches until live)
shard display <vm>
# foreground, to watch it: /etc/hydrix/libexec/waypipe-connect <vm-name>   (Ctrl+C when done)
```

**Root causes:**

| Symptom | Cause | Fix |
|---------|-------|-----|
| `waypipe-connect` log empty after one entry | `set -e` killed script on VM disconnect | Ensure `waypipe client \|\| true` in restart loop |
| STATUS returns `"waypipe"` but apps don't appear | Stale socket file, service actually dead | STATUS now checks `systemctl is-active waypipe-vsock` too |
| STATUS returns `"none"` indefinitely | `display-mode` not receiving push, or VM not booted | Check `pgrep -af waypipe-connect`; restart `shard start` |

### Waypipe: hypr-ws-app Errors "waypipe not ready after 20s"

```bash
# Verify the VM has display-mode service (waypipe-vm.nix must be imported)
printf 'PING\n' | socat -T3 - VSOCK-CONNECT:<CID>:14509
# Expected: "OK" - if no response, waypipe-vm.nix is not in the VM profile

# Check waypipe-connect log
cat /tmp/waypipe-connect-<vm-name>.log

# Manually push waypipe mode and reconnect the VM
shard display <vm>

# Check if host vsock port is being listened on
ss -lnx | grep vsock   # or: socat /dev/null VSOCK-LISTEN:<PORT>,reuseaddr & sleep 1; kill %1
```

### WiFi Not Working in Router

```bash
# Verify VFIO passthrough
lspci -nnk | grep -A3 Wireless

# Check router console
shard console router

# Verify NetworkManager
nmcli device status
```

### Changed WiFi Password Not Taken

At boot the router adds each network from `secrets/wifi.yaml` that NetworkManager does not
already have; an existing profile with the same name is left alone. The router reverts to its
baseline on every boot, so after `hydrix wifi add` and a host `rebuild`, a router restart
(`shard -R router`) is enough. With `hydrix.router.persistence.enable` the old profile survives
on the volume: replace it with `hydrix wifi remove SSID` followed by `hydrix wifi add SSID PASSWORD`.

### Host Has No Internet (Expected by Default)

The host boots isolated with `microvm-gate` stopped. For Nix builds, `rebuild` and `shard` handle offline builds / `microvm-supply` automatically:

```bash
rebuild
shard supply build <target>
```

When you intentionally need temporary host internet (e.g., Tailscale, Steam, host browser):

```bash
hydrix isolate off      # Start rootless microvm-gate (br-host -> br-mgmt -> router)
hydrix isolate on       # Isolate host again (~1s; VMs unaffected)
```

### Colors Not Syncing to VM

```bash
# In VM - check mode
get-colorscheme-mode

# Force sync
wal-sync

# Check host colors are active
ls ~/.cache/wal/.active
```

### Display Scaling Issues

Scaling is set in Nix, not at runtime: `hydrix.graphical.scaling.hyprInternalScale` (and
`hyprInternalOutput`) in `machines/<serial>.nix`, then `rebuild`. `hyprctl monitors` shows the
output names and the scale in effect. See
[Internal Display Scaling](#internal-display-scaling-wayland).

---

## Wayland Stack (Hyprland)

Hyprland is the only supported compositor. VM apps are forwarded to the host desktop via
**waypipe**, appearing as individual native windows. The legacy Sway and i3 stacks (and
xpra, the X11 forwarding mechanism i3 used) have been fully removed from the framework -
there is no `hydrix.sway.enable` or `hydrix.i3.enable` option anymore.

### Enabling

```nix
# machines/<serial>.nix
hydrix.hyprland.enable = true;  # Wayland, VM apps forwarded via waypipe
```

### Programs

| Component | Default Program | Notes / Fallback |
|-----------|-----------------|------------------|
| Compositor | Hyprland 0.57+ (Lua) | `hydrix.hyprland.config` rendered to `hyprland.lua`; optional `hyprimate` GPU window glitch |
| Login manager | SDDM | Wal-themed (`hydrix.sddm.*`) |
| Lockscreen | `hyprlock` | Paired with `hypridle`; optional glitch title & VMS/NETWORK blocks |
| Status bar | QuickShell bar (`hydrix.quickshell.bar`) | `monobar` / `dualbar`; no bar when disabled |
| Desktop dashboard | QuickShell dashboard (`hydrix.quickshell.dashboard`) | Opt-in left-half dashboard |
| Launcher / dmenu | QuickShell launcher (`hydrix.quickshell.launcher`) | Behind `hydrix launcher` |
| Popups | QuickShell popups (`hydrix.quickshell.popups`) | Help, bluetooth, audio, wallpaper, vault, VMs, files, power |
| Notifications | `hydrix-glitch` daemon + QuickShell center | Optional QuickShell D-Bus daemon (`notifications.daemon = true`) or `swaync` fallback |
| VM forwarding | waypipe | Per-VM `hydrix-secctx` + `hypr-clip-guard` |

Start the session with `hyprland-launch` (what SDDM runs, also from a TTY). It
pipes Hyprland's output to the journal (`journalctl --user -t hyprland`) and supervises it:

- A crash restarts Hyprland with the regular config, instead of `start-hyprland`'s safe mode
  (upstream's example config) that waits for a click on "Load config".
- Two crashes within a minute of starting switch to a minimal fallback config: a terminal, a
  launcher and window management, no plugins and no VM integration (`waypipe-connect`
  refuses VMs there, since hypr-clip-guard is absent). A missing config starts it too.
- Two quick crashes of the fallback end the session.
- Exit status 0 (the `exit` dispatcher) and SIGTERM/SIGHUP (logout) end the session as usual.

`misc:disable_watchdog_warning` is set, since the session is not started by `start-hyprland`.

### Hyprland Version and Lua Config (0.57+)

Hydrix targets Hyprland 0.57+ and renders Lua configuration and IPC exclusively:

- **Hyprland version**: from the system channel (NixOS 26.11 ships 0.57.2; Hydrix needs 0.57+). For a newer one, overlay `hyprland`, `hyprlandPlugins` and `xdg-desktop-portal-hyprland` from a newer nixpkgs: `nixpkgs.overlays = [(final: prev: { inherit (final.unstable) hyprland hyprlandPlugins xdg-desktop-portal-hyprland; })];` Hydrix's plugins (`hy3`, `hypr-clip-guard`, `hyprimate`) build from `pkgs.hyprlandPlugins`, so they follow.
- **`hydrix.hyprland.config`**: structured config model (`preamble`, `raw`, `settings`, `env`, `monitors`, `curves`, `animations`, `execOnce`, `binds`, `submaps`, `windowRules`, `layerRules`, `plugins`) rendered by `theming/wm/hyprland/render.nix` into `~/.config/hypr/hydrix-generated.lua` and `~/.config/hypr/hyprland.lua`. Runtime fragments (`colors.lua`, `vm-labels.lua`, `monitor-layout.lua`, `dashboard-gaps.lua`, `vm-borders.lua`) and IPC (`hyprctl eval` + Lua dispatchers `hl.dsp.*`) speak Lua directly. Activation cleans up any legacy `.conf` files and asserts Hyprland >= 0.57.
- **`hydrix.glitch.windows.hyprimate.enable`**: GPU window open/close glitch plugin (`theming/wm/hyprland/hyprimate.nix` + `theming/glitch/hyprimate.nix`), replacing the overlay `windows.open` path on Hyprland 0.57+.

Window rules on 0.55+ match the whole title (RE2 FullMatch): a prefix match needs a trailing `.*` (`match.title = "^\\[surf\\].*"`), or it only matches a window titled exactly `[surf]`.

### On-Demand Ephemeral XWayland (`xrun`)

When `hydrix.hyprland.xwayland.enable = false`, Hyprland runs pure Wayland with no persistent X11 server (no idle X11 socket, no cross-app X11 keystroke/clipboard snooping surface). For occasional X11-only host applications (such as Steam or `hydrix preview splash`), Hydrix provides `xrun` (`theming/wm/hyprland/default.nix`, backed by `xwayland-satellite`):

```bash
xrun <command> [args...]
```

- Picks the first free display `:50..:99`, starts a private `xwayland-satellite` instance, runs `<command>` with `DISPLAY=:<N>`, and tears down `xwayland-satellite` automatically as soon as the command exits (leaving zero lingering X11 processes).
- `hydrix preview splash` uses `xrun` automatically whenever `DISPLAY` is unset.
- To wrap an X11-only host app transparently (for example `steam` in `machines/<serial>.nix`), place a higher-priority wrapper in `environment.systemPackages`:

```nix
(lib.hiPrio (pkgs.writeShellScriptBin "steam" ''
  exec xrun ${config.programs.steam.package}/bin/steam "$@"
''))
```

### Module Overview

| Module | Location | What it provides |
|--------|----------|-----------------|
| `wm/hyprland/waypipe.nix` | `theming/wm/hyprland/waypipe.nix` | Host-side scripts: `waypipe-connect`, `waypipe-connect-all`, `hypr-ws-app`, `vm-push-display-mode`, `hydrix session exit`; PipeWire vsock audio bridge (`pulse-vsock`) |
| `vm/display/waypipe-vm.nix` | `vm/display/waypipe-vm.nix` | VM-side systemd services: `display-mode` (vsock:14509), `waypipe-vsock`, `waypipe-launch` (vsock:14508), `pulse-vsock` (PulseAudio bridge to host) |

**`theming/wm/hyprland/waypipe.nix`** is auto-imported via `theming/wm/hyprland/default.nix` and activates when `hyprland.enable` is true.

**`waypipe-vm.nix`** is auto-imported by `vm-base.nix`/`microvm-profile-base.nix` for all profile VMs.

### Display Mode Switching

The host connects to each VM's `display-mode` service (vsock:14509) to switch display services. `waypipe-connect` sends `waypipe-reconnect` directly to the VM, bypassing `vm-push-display-mode`. The VM unconditionally restarts `waypipe-vsock` and connects to the host listener.

```
shard start <vm>
  → polls PING→OK on vsock:14509
  → starts waypipe-connect (sends waypipe-reconnect internally)
```

Manual overrides:
```bash
shard display                   # connect every running VM that has no tunnel
shard display <vm>...           # push waypipe mode and restart these VMs' tunnels
shard display stop              # stop all display services in all VMs
```

The helpers behind these (`waypipe-connect`, `waypipe-connect-all`, `vm-push-display-mode`) are not on PATH; shard and Hyprland run them from `/etc/hydrix/libexec/`.

### Clipboard Isolation (hypr-clip-guard)

waypipe forwards the Wayland clipboard protocol between VMs and the host compositor. Without isolation, copying text in one VM makes it available to every other VM - a compromised VM could silently harvest passwords or sensitive data from unrelated sessions.

The `hypr-clip-guard` Hyprland C++ plugin hooks all clipboard delivery methods inside the compositor to enforce per-VM isolation. It is loaded automatically via `hydrix-generated.lua` - no user configuration needed.

#### Policy

| Source → Destination | Result |
|----------------------|--------|
| VM → same VM | **Allowed** (intra-VM copy/paste) |
| VM → host | **Allowed** (paste on host terminal) |
| Host → focused VM | **Allowed** (paste into active VM) |
| VM-A → VM-B | **Blocked** (cross-VM isolation) |
| VM-A → VM-B, on a paste key | **Allowed for that paste** (Ctrl+V, Ctrl+Shift+V, Shift+Insert, middle click; see Pasting Between VMs below) |
| microVM ↔ libvirt VM | **Blocked** (libvirt VMs are their own group, see below) |

A VM's group is its label (`surf`, `pentest-task1`, or `pentest-google` for a slot bound to an engagement), read from the client's process: every VM application reaches Hyprland through that VM's host waypipe client, whose command line (`--title-prefix "[<label>] "`, set by `waypipe-connect`) names the group. Nothing the VM sends decides it, and it holds for windowless clients too (e.g. `wl-paste` through waypipe). Each task slot is its own group, isolated from pentest and the other slots. "Host" means any other client; for those the plugin still uses the window title (a host window has no `[vm-name]` prefix), falling back to PID/PPID lineage.

**Libvirt VMs (virt-manager/virt-viewer):** these have no waypipe title prefix to tag them with, since libvirt controls the window title, not Hydrix. Without special handling they'd fall through to the untagged "host" default and become an unrestricted bridge between otherwise isolated microVM groups, since any group can always reach "host" and "host" can always reach whatever's currently focused. Instead, `classifyWindow()` checks window **class** first: any window whose class contains `virt-manager`, `virt-viewer`, or `remote-viewer` is tagged into its own `"libvirt"` group before falling back to the title-prefix check, so it's isolated from every microVM group exactly like microVM groups are isolated from each other. No changes to the allow/block policy itself were needed, correct tagging alone was sufficient.

**Known limitation:** class-based tagging can't distinguish *which* libvirt VM a window belongs to, so all libvirt VM instances currently share the same `"libvirt"` group and can freely clipboard-share with each other. Isolation from microVMs (and from other libvirt guests, via the host as an explicit intermediary) holds regardless, but per-instance libvirt isolation is unimplemented.

#### Pasting Between VMs

A copy made in VM-A reaches VM-B only when you paste in VM-B: a paste chord (Ctrl+V, Ctrl+Shift+V, Shift+Insert) in a VM-B window, or a middle click for the primary selection. hypr-clip-guard sees the key or button in the compositor, grants that one client the selection, resends the offer just before the client handles the event, and drops the grant at once. Focusing VM-B without pasting still gives it nothing, and the grant only applies to the focus-gated hooks (`wl_data_device`, primary selection), never to data-control clients (`wlr`/`ext`), so a background clipboard manager in another VM cannot take it. VMs cannot send keys or clicks to the compositor (their clients get only the unprivileged protocols of their security context), so only a real keystroke or click grants a paste. Vault copies (`wl-copy --sensitive`) stay where they were copied to.

#### Architecture

```
VM app copies text
  └─ waypipe server (VM) → vsock → waypipe client (host)
       └─ Hyprland compositor receives selection
            └─ hypr-clip-guard hooks fire on delivery
                 ├─ sendSelectionToDevice (4 protocols)
                 │    └─ checks source group vs recipient group
                 └─ sendInitialSelections (2 protocols)
                      └─ blocks cross-VM delivery on device creation
                           │
                      ┌────┴────┐
                    ALLOW     BLOCK
                  (same group   (cross-VM
                   or host)      transfer)
```

#### Protocols Hooked (6 total)

**`sendSelectionToDevice`** - called when clipboard data is delivered to a requesting client:

| Protocol | Used by |
|----------|---------|
| `CWLDataDeviceProtocol` | All apps (Ctrl+C/V) |
| `CPrimarySelectionProtocol` | Text selection (middle-click paste) |
| `CDataDeviceWLRProtocol` | wl-paste, cliphist (wlr-data-control) |
| `CExtDataDeviceProtocol` | Newer wl-paste (ext-data-control) |

**`sendInitialSelections`** - called when a new data device is created, delivering the current clipboard immediately:

| Protocol | Purpose |
|----------|---------|
| `CExtDataDevice::sendInitialSelections` | Blocks cross-VM delivery on ext device creation |
| `CWLRDataDevice::sendInitialSelections` | Blocks cross-VM delivery on wlr device creation |

Without `sendInitialSelections` hooks, new data devices (created when e.g. wl-paste starts) would receive the current clipboard directly, bypassing the `sendSelectionToDevice` checks entirely.

#### Source Tracking

The plugin tracks clipboard ownership using weak pointers (`WP<IDataSource>`) to the last selection and primary sources. When a client sets a new selection, the plugin records its VM group. On delivery, the stored source group is compared against the recipient's group.

Keyboard focus seeding: when keyboard focus changes, the plugin updates the source group from the focused client's group. This ensures the host→focused-VM path works correctly (host copies land in the focused VM on paste).

Windowless clients (waypipe's per-app forks, headless tools like `clip-test`'s `wl-paste --watch`) resolve their group via a PID, falling back to PPID, lookup cache. That cache entry must not outlive the process it was recorded for: PIDs get reused fast, especially under the churn of repeatedly launching short-lived headless clients, and a stale entry would silently hand an unrelated new client someone else's group. Every client the plugin ever caches a group for gets a real Wayland client-destroy listener (`wl_client_add_destroy_listener`) that invalidates its own PID cache entry, only if unchanged since written, the moment it exits. The PPID entry is deliberately left alone: it identifies a longer-lived shared parent process, not a `wl_client` itself, and other live children of the same parent still need it valid.

#### Debug Interface

```bash
hyprctl clipguard           # per-hook stats, client-group map, PID/PPID, event log
hyprctl -j clipguard        # JSON, includes a seq-numbered events array
clip-log                    # host: the event log hypr-clip-guard writes, then follows it
```

`hyprctl clipguard` shows:
- Per-hook statistics (allowed/blocked counts for all 6 hooks)
- Client → group mapping with PID/PPID
- Current source groups (selection + primary), and current bridge arm state for each
- Timestamped event log (last 256 entries with HH:MM:SS.mmm)

`clip-log` is the more useful tool for live debugging: it formats and follows the event log the plugin writes itself, so it reads like a live feed of every hook firing across all 4 protocols plus bridge arm/use/expire events, instead of a manually re-diffed snapshot. A VM-side `clip-test` exists too (`wl-paste --watch` based), but it can only ever see the two data-control protocols, never the interactive one (`wl_data_device`, what Ctrl+C/V actually uses), since that protocol is only ever pushed to the focused client and isn't passively observable by a bystander. `clip-test` opens with a `wayland-info` dump of clipboard-related globals so protocol availability inside a given VM session is directly visible rather than inferred from silence.

**Testing gotcha:** after rebuilding the plugin, do a full Hyprland restart, not `hyprctl plugin unload` followed by `load`. Live reload can leave the underlying `CFunctionHook` trampolines corrupted, silently disabling all blocking (not just anything related to a specific change) while `hyprctl plugin list` still reports the plugin as loaded. This produces a false "everything leaks" result across every group pair, a full restart resolves it with no code changes needed.

#### Vault Interaction

`vault-pick` copies with `wl-copy` on the host after refocusing the window it was opened from, so the credential is locked to that window's group and not replayed to windows focused later. The 30-second auto-clear (only if the clipboard still holds it) limits the exposure window further.

#### Key Files

| File | Purpose |
|------|---------|
| `theming/wm/hyprland/plugins/hypr-clip-guard/src/main.cpp` | Plugin source (C++) |
| `theming/wm/hyprland/plugins/hypr-clip-guard/CMakeLists.txt` | CMake build config |
| `theming/wm/hyprland/hyprland.nix` | Builds plugin via `mkHyprlandPlugin`, loads in `hydrix-generated.lua` |

### Keybindings

Binds by name in `hydrix.hyprland.binds`, over Hydrix's defaults: see [Keybindings](#keybindings).

### Internal Display Scaling (Wayland)

Hyprland uses per-output scale. External monitors are unaffected (scale 1 through the
catch-all monitor rule).

```nix
# machines/<serial>.nix
hydrix.graphical.scaling.hyprInternalScale  = 1.25;    # 1920x1200 -> 1536x960 logical
hydrix.graphical.scaling.hyprInternalOutput = "eDP-1"; # default; run: hyprctl monitors
```

GRUB and Plymouth size their text by `hyprInternalScale` too, since they run before Hyprland.

### Audio Forwarding (waypipe mode)

waypipe carries Wayland display only \- it has no audio channel. A parallel **PulseAudio-over-vsock** bridge on port 14505 provides audio to VM apps launched via waypipe.

**Architecture:**

```
VM app
  └─ PULSE_SERVER=unix:/run/user/1000/pulse/host-native
       └─ socat UNIX-LISTEN:host-native → VSOCK-CONNECT:2:14505
                                                    │
                                          vsock port 14505
                                                    │
                                         Host pulse-vsock user service
                                           socat VSOCK-LISTEN:14505 → vm-pulse-gate
                                           (peer CID must have audio = true) → pulse/native
                                                                              │
                                                                    PipeWire (host)
                                                                    (auth.anonymous = true)
```

**Host side (`waypipe-host.nix`):**

- `pulse-vsock` user service: `VSOCK-LISTEN:14505` (at most 8 connections) runs `vm-pulse-gate` per connection. The gate resolves the VM from the vsock peer CID in `/etc/hydrix/vm-registry.json` and only connects VMs whose `meta.nix` sets `audio = true` to `$XDG_RUNTIME_DIR/pulse/native` (host PipeWire); everything else is rejected and logged.
- PipeWire anonymous auth enabled on its unix socket so VM clients (which have no host cookie) are accepted:
  ```nix
  services.pipewire.extraConfig.pipewire-pulse."10-vm-audio" = {
    "pulse.properties"."server.address" = [
      { "address" = "unix:native"; "auth.anonymous" = true; }
    ];
  };
  ```
  Any client that reaches the socket is accepted without a cookie, so the gate above is what decides which VMs get host audio (speakers and microphone).

**VM side (`waypipe-vm.nix`):**

- `pulse-vsock` system service: creates `/run/user/1000/pulse/host-native` → `VSOCK-CONNECT:2:14505`
- Waits for `/run/user/1000/pulse/native` (the VM's own PipeWire socket) before creating its socket. This avoids a race where `systemd --user` initialises the user session and wipes `/run/user/1000` after the socket was created.
- Uses a separate path (`host-native`) to avoid conflicting with the VM's own `pipewire-pulse` which owns `pulse/native`.
- `PULSE_SERVER=unix:/run/user/1000/pulse/host-native` is injected into the environment of every app launched via `waypipe-launch`.

**Lifecycle:**

| Event | Audio action |
|-------|-------------|
| `display-mode` receives `waypipe` or `waypipe-reconnect` | Starts `pulse-vsock` in VM |
| `display-mode` receives `stop` | Stops `pulse-vsock` alongside all display services |

Audio is **off unless a VM opts in**: set `audio = true;` in its `meta.nix`. That one value turns on the guest's PipeWire stack (`hydrix.microvm.audio.enable`) and admits its CID at the host gate. Rebuild the host (registry) and the VM after changing it.

### Notification Forwarding (waypipe mode)

VMs have no local notification daemon, so calling `notify-send` (or any app hitting
`org.freedesktop.Notifications`) fails with `NameHasNoOwner` unless this is enabled. When on,
the VM claims the `org.freedesktop.Notifications` D-Bus name itself and forwards each
`Notify()` call to the host over vsock instead of rendering anything locally: the VM never
draws a popup.

**Opt-in lives in the profile's `meta.nix`:**

```nix
# profiles/<name>/meta.nix
notifyForward = true;

# profiles/<name>/default.nix
hydrix.microvm.notifyForward.enable = meta.notifyForward;
```

The same `meta.nix` value feeds both sides: the VM-side relay
(`hydrix.microvm.notifyForward.enable`, default `false`) and the host registry
(`/etc/hydrix/vm-registry.json`, `notifyForward` field, default `false`), which is what the
host listener authorizes against. Task slots follow their base profile's value unless
`tasks/default.nix` sets `notifyForward`; Hydrix's `lib/task-slots.nix` resolves it and `mkFlake` threads
it into both the task VM and its registry entry. If the two sides disagree, the host drops the notification and logs
a rejection.

**Architecture:**

```
VM app calls notify-send / Notification API
  └─ org.freedesktop.Notifications (session D-Bus)
       └─ notify-relay.py (python3-dbus, claims the bus name)
            └─ AF_VSOCK connect to host CID 2, port 14518
                                                    │
                                          vsock port 14518
                                                    │
                                    Host vm-notify-relay user service
                                      socat VSOCK-LISTEN:14518 → vm-notify-forward
                                        (authorize by peer CID, sanitize) → notify-send (host notification daemon)
```

**Host side (`theming/wm/hyprland/waypipe.nix`):**

Everything a VM sends is treated as untrusted: a compromised VM does not need the relay and
can connect to vsock:14518 directly with arbitrary JSON. The `vm-notify-relay` user service
(`socat VSOCK-LISTEN:14518,fork,max-children=8`) runs `vm-notify-forward` per connection, which:

- **Resolves the VM from the vsock peer CID** (`SOCAT_PEERADDR`, set by socat), looked up in
  `vm-registry.json`. The payload's own `vm` field is ignored, so a VM cannot label its
  notifications as another VM (e.g. `[vault]`) or as the host.
- **Accepts only registry entries with `notifyForward = true`.** Anything else is dropped and
  logged as `rejected notification from CID N` (`journalctl --user -u vm-notify-relay`).
- **Caps input:** 8 KiB per message, read with a 3 s timeout (a connection held open cannot
  pin a child), `app_name` 64 / `summary` 200 / `body` 1000 characters.
- **Escapes `&`, `<`, `>`** since swaync renders Pango markup, so VM text renders
  literally and cannot style itself to mimic another source.
- **Breaks URL prefixes** (`://`, `mailto:`, `www.`) with a zero-width space, so nothing on
  the host ever recognizes a VM-supplied link or host `file://` path as openable. Text looks
  unchanged; copied links carry the invisible character.
- **Caps urgency at `normal`** (`low` is kept), so a VM cannot pin sticky critical popups.
- **Rate-limits per VM:** a per-VM `flock` held for one second after each notification;
  anything arriving meanwhile is dropped, not queued.
- Calls `notify-send -u <urgency> --app-name=<app> --category=hydrix-vm-<vm> -- "[label] summary" "body"`. The `--` and
  `--app-name=` form stop VM text that starts with `-` from being parsed as `notify-send`
  options (e.g. `--action` plus `--wait`, which would echo the user's click back to the VM).
  The summary is tagged with the VM's label (`[vm] `, or `[pentest-google] ` for a task slot
  bound to an engagement), matching waypipe's own window-title prefix, and the category
  `hydrix-vm-<vm>` (always the registry key) makes swaync draw that VM's border gradient (see
  "Notifications"). Both come from the CID-resolved name; the VM cannot set a category
  through the relay.

Only plain strings cross the boundary: icons, image data, hints and actions are dropped
VM-side, and nothing flows back to the VM.

**VM side (`vm/display/waypipe-vm.nix`):**

- `notify-relay` user service, gated by `hydrix.microvm.notifyForward.enable`: a small Python
  D-Bus service (`python3-dbus` + PyGObject) that registers itself as
  `org.freedesktop.Notifications` on the session bus and implements `Notify`,
  `GetCapabilities`, `CloseNotification`, `GetServerInformation` and the
  `NotificationClosed` signal.
- `GetCapabilities` returns `["body", "actions"]`. Firefox (which sends through `libnotify`,
  dlopened) marks every web notification clickable and falls back to its own in-browser popup
  window unless the server advertises `actions`. Actions are accepted but never invoked, since
  the host popup cannot click back into the VM.
- Emits `NotificationClosed` once the requested timeout lapses (5 s if none), since nothing is
  rendered locally to close it; without it `libnotify` clients keep every notification's
  listener alive indefinitely.
- Also implements `org.freedesktop.DBus.Properties` (`Get`/`GetAll`/`Set`, all effectively
  no-ops). GDBus-based clients (`GDBusProxy`) call `Properties.GetAll` while constructing a
  proxy, before ever calling `Notify()`; without a handler proxy construction fails and the app
  never sends anything.
- On `Notify()`, opens a short-lived `AF_VSOCK` connection to the host (CID 2, port 14518),
  ships the payload as one JSON line, and closes it. No persistent VM→host connection, no
  polling on either side.

Verified working for `notify-send`, GTK apps (`zenity`) and Firefox web notifications.

### Status Bar Notes

The QuickShell bar (`hydrix.quickshell.bar`) runs as the `quickshell-bar` user service.

---

## Pentesting VM

The pentest profile template (`profiles/pentest/`) ships with BurpSuite pre-wired via
[burpsuite-nix](https://github.com/Red-Flake/burpsuite-nix), plus the Xwayland support it
needs to actually render. Both live in `profiles/pentest/burpsuite.nix` and
`profiles/pentest/xwayland.nix`, scoped to this one VM only.

### Why Xwayland

BurpSuite, Ghidra, and most Java-based reverse-engineering GUI tools are AWT/Swing
applications. Stock OpenJDK has no native Wayland backend, so these apps need a real X11
`DISPLAY` to render at all - under the Hyprland + waypipe stack (pure Wayland, no X11
anywhere by default), they fail outright with no window and, for BurpSuite specifically, a
`java.lang.Error: no ComponentUI class for: ...` crash partway through its own UI init.

A hand-rolled rootless Xwayland client of the VM's `waypipe-0` socket was tried first and
never got a single window mapped - waypipe is a generic Wayland *proxy*, not a compositor,
so it doesn't implement whatever rootless Xwayland needs for surface positioning. The
working fix is waypipe's own `--xwls` flag, which runs
[xwayland-satellite](https://github.com/Supreeeme/xwayland-satellite) alongside the
`waypipe server` process - the purpose-built way to forward X11 clients through a waypipe
tunnel. `xwayland.nix` overrides the VM's `waypipe-vsock` service to add `--xwls`.

`--xwls` only sets `$DISPLAY` for the one process waypipe directly execs as its server
command (normally a throwaway `sleep infinity`), not for any shell or app launched
afterwards. `xwayland.nix` works around this by having that placeholder process write the
resolved display value to `/run/user/1000/xwayland-display`, which is then read by:

- **Interactive shells** - via `programs.fish.interactiveShellInit`, so typing `burpsuite`
  in a VM terminal picks up `$DISPLAY` on login.
- **`waypipe-launch` (vsock:14508)** - the receiver behind mod+D / `hydrix-apps` /
  `hypr-ws-app`. This service builds its own environment from scratch and never goes
  through a login shell, so the fish fix above is invisible to it; it needs its own
  override (also in `xwayland.nix`) that reads the display file fresh on every launch
  request, matching Hydrix's shared `vm/display/waypipe-vm.nix` `waypipe-launch` service
  exactly plus that one line. Without this override, apps launched via the app-launcher
  keybind (rather than typed in a terminal) silently get no `$DISPLAY` and hang.

Also note: `waypipe execs "xwayland-satellite"` by bare name, and systemd services don't
inherit `/run/current-system/sw/bin` the way interactive shells do - `xwayland.nix` adds
`pkgs.xwayland-satellite` to the `waypipe-vsock` unit's `path` explicitly, or the service
fails with `Failed to run program "xwayland-satellite": No such file or directory`.

### Pinning burpsuite-nix

`burpsuite.nix` fetches burpsuite-nix directly:

```nix
burpsuite-nix = builtins.getFlake "github:Red-Flake/burpsuite-nix/<full-commit-sha>";
```

This is deliberately **not** a toplevel flake input. Passing it through `extraInputs` (the
mechanism `mkHost`/`mkMicroVM` use to thread flake inputs into per-VM/per-host builds) would
mean every VM and host build carries it, even though only the pentest VM uses it. Fetching
it inline with a full pinned commit SHA keeps it fully scoped to `profiles/pentest/` and
evaluates purely (no `--impure` needed, since the ref is a fully locked commit).

**To update:** replace the commit SHA in `burpsuite.nix` with a newer commit from the
burpsuite-nix repo, then rebuild. `nix flake update` does **not** touch this - it isn't a
flake input, so there's no lockfile entry tracking it. Bumping it is a manual edit.

### Isolation

Nothing outside `profiles/pentest/` references `burpsuite-nix` or `xwayland-satellite`: no
`extraInputs` site passes it to another VM or the host, and no other profile/infra/task VM's
config imports either file. The packages do get built into the shared `/nix/store` like
anything else (content-addressed, visible from every VM), but that's irrelevant - what
matters is that no other VM's NixOS config or closure references them, and none do.

### Clipboard isolation still applies

[`hypr-clip-guard`](#clipboard-isolation-hypr-clip-guard) classifies clients by their
window's title prefix (`[pentest] `, from waypipe's `--title-prefix`) at the real host
compositor, hooking all four Wayland clipboard-selection protocols directly. Since
`xwayland-satellite` is itself just another Wayland client of the same `waypipe-0`/vsock
tunnel, BurpSuite's window gets the same title prefix as any other forwarded pentest-VM
window and falls into the same isolation group automatically - the mechanism operates below
the Wayland-vs-X11 distinction entirely. Verify live with `hyprctl clipguard` while BurpSuite
is open; its client should show up tagged `pentest`, not `host`.

### Pentest toolkit (`hydrix.pentest`)

The engagement tooling is Hydrix code in `vm/pentest/`, imported by every profile, task and
libvirt VM and off until a profile turns it on. The pentest profile template does:

```nix
hydrix.pentest.enable = true;
# hydrix.pentest.engage.enable = false;   # any single tool can be switched off
```

| Switch | Gives |
|---|---|
| `engage` | `engage`: runtime DNS (local dnsmasq), hosts, Kerberos, ports, routes, Tailscale |
| `logging` | `~/engagement` workspace and automatic session recording (`rec`) |
| `proxychains` | proxychains4 with an editable config (`proxychains-edit`, `px`) |
| `sshLabs` | Relaxed SSH host-key checking for RFC1918 addresses and lab TLDs |
| `firewall` | `fw-open`, `fw-close`, `fw-list`, `fw-clear`, egress TCP MSS clamping |
| `opensslLegacy` | `openssl-legacy`, `tls-legacy` |
| `smb` | `smb-legacy` for SMBv1/NT1 targets |
| `caBundle` | Writable CA bundle (`ca-add`, `ca-rm`, `ca-list`, `ca-reset`) |
| `helper` | `pentest help`, `pentest status`, `pentest reset` |

Each defaults to `hydrix.pentest.enable`. Packages, tool repos, Burp and wordlists stay in the
profile (`profiles/pentest/`), since they are the user's choice.

### Session logging and the engagement workspace

Every interactive terminal in the pentest VM (and task slots, which build on this profile)
records automatically, so command output is never lost. `vm/pentest/logging.nix`
(`hydrix.pentest.logging`) seeds the workspace and wires the recorder:

- `~/engagement/{logs,scans,loot,creds}` is created on first boot (`creds` is `0700`).
  Recordings land in `~/engagement/logs/`.
- On terminal open, fish execs into `asciinema rec`, writing `<timestamp>-<hex>.cast`.
  asciinema runs the real fish inside, which skips re-recording (guarded by `$HYDRIX_REC`).
  The VT console (`TERM=linux`) is not recorded.
- On exit, the cast is rendered to a clean plain-text twin (`.txt`) with `asciinema convert`,
  which emulates a terminal, so an interactive shell's prompt and command-line redraws come
  out as a readable transcript. Raw `script` plus ANSI stripping cannot linearize those,
  which is why the recorder is asciinema rather than `script`.
- A red `[REC]` shows in the prompt while recording (a starship `env_var` module keyed on
  `$HYDRIX_REC_FILE`, placed after the path and before the time).

| Command | Purpose |
|---------|---------|
| `rec` / `rec -c` | Show the current session's name and path |
| `rec -l` | List sessions, oldest first (`*` marks this terminal) |
| `rec -r <name>` | Rename the current session to `<name>.cast` (its `.txt` follows on exit) |
| `rec -p [session]` | Print one session as text (default: current); a session is a name, a unique part of one, or a path |
| `rec -a` | Print every session as text |
| `rec-text [file.cast]` | Print a recording as clean text (defaults to the current session) |
| `asciinema play <file.cast>` | Replay a recording |
| `stop-recording` | End the current recording, drop to a plain shell in the same terminal |
| `start-recording` | Begin a fresh recording in the current terminal |

`cat` of the current session's live cast is intercepted (a scoped fish function) to show a
clean text render instead of looping on the still-growing file; every other `cat` is
unchanged.

### Multiplexer (zellij)

zellij is the framework multiplexer (`hydrix.zellij.enable`, a `theming/programs/zellij.nix`
module, on by default for graphical systems), themed from wal.
`zellij-apply-colors` regenerates `~/.config/zellij/config.kdl` (options plus an inline
`hydrix` theme from `~/.cache/wal/colors.json`), and `refresh-colors` calls it on every
colorscheme change, so both bare `zellij` and `zj` read wal-themed config. zellij has no live
theme reload (the server loads its theme at session start), so `zj` restarts its `main` session
when the generated config changed (for example after `walrgb`) to repaint; serialized panes
resurrect. `zj` is the launcher (regenerate theme, restart `main` if colors changed, attach);
bare `zellij` is the raw tool. It is not auto-started, so the default terminal stays a
cleanly-logged plain shell.

### Engagement network (`engage`)

`vm/pentest/engage/` (`hydrix.pentest.engage`) replaces the old `targets.nix`, `targets-cli.nix`
and `krb5.nix`.
DNS, hosts, Kerberos realms, inbound ports and routes are runtime settings in files the VM user
owns, under `~/engagement/net/`. They apply on save without sudo or a rebuild, persist across
rebuilds and restarts (home volume), and on an encrypted task slot are encrypted and archived
with the engagement. Client names never reach Nix, git or the store. Rebuild (`shard -r`) only
for changes to the tooling itself.

| File | Holds |
|------|-------|
| `net.conf` | One setting per line, the same words as the commands below; `#` comments |
| `hosts` | Hosts format (`IP NAME...`); `nxc smb <range> --generate-hosts-file` can write to it |
| `krb5.d/*.conf` | Your own krb5.conf snippets, included first so they win over the generated settings |

| Command | Purpose |
|---------|---------|
| `engage ad DOMAIN DC_IP...` | `dns` + `realm` + `search` for a domain in one go; several domains add up (trusts) |
| `engage dns DOMAIN SERVER_IP...` | Send DOMAIN (all record types, AD SRV included) to the client's DNS; `IP#PORT` works |
| `engage upstream IP...\|public\|none` | DNS for everything else; `none` leaks nothing to public resolvers |
| `engage search DOMAIN...` | Search domains for short names |
| `engage host IP NAME...` | A hosts entry |
| `engage wildcard DOMAIN IP` | DOMAIN and `*.DOMAIN` to IP (web/CTF targets, not AD) |
| `engage realm REALM KDC...` | A Kerberos realm; the first is `default_realm` |
| `engage port PORT[-PORT][/udp]` | Open an inbound port (listeners, relays, reverse shells) |
| `engage route CIDR main\|DEV\|GW` | A route that wins over Tailscale's (`main`: the VM's normal routes, e.g. the client VPN) |
| `engage rm KIND WHAT` | Undo (`rm ad corp.local`, `rm port 445`, `rm upstream`) |
| `engage status` / `check NAME\|IP` | What is applied and skipped / which server a name asks, its A and AD SRV answers, the route an IP takes |
| `engage edit [hosts\|krb5]` / `reset` / `guide` | Edit a file / clear all (keeps `*.bak`) / walkthroughs |

`target-add`, `target-dns` and `krb5-set` remain as thin aliases for `engage wildcard`, `dns` and
`realm`.

**How a save applies.** `engage-apply.path` watches `net.conf` and `hosts` and starts the root
oneshot `engage-apply.service` (also at boot and when a network device appears, so routes over a
VPN or pivot device land once it exists). It reads the files with the user's rights (the files
may be symlinks, followed only as the user), validates every line, and writes from what passed:
dnsmasq servers and addresses (`/run/hydrix-engage/dnsmasq.d`, checked with `dnsmasq --test`
before a restart), `/etc/krb5.conf` (a symlink to `/run/hydrix-engage/krb5.conf`), search
domains (resolvconf), the `engage-fw` iptables chain and policy routing. A bad line is skipped and
reported, the rest applies, so a typo cannot take DNS down. The commands validate before writing;
`/run/hydrix-engage/status.json` holds the result `engage status` shows.

**Name resolution.** `/etc/resolv.conf` always points at the local dnsmasq (`no-resolv`, no
negative caching); a VPN's pushed DNS never replaces it. Order: `hosts` entries, then wildcards,
then the longest matching `dns` domain, then `upstream` (public resolvers by default).

**Kerberos.** The generated config sets `rdns = false`, no DNS realm/KDC discovery,
`udp_preference_limit = 1` (TCP), `allow_rc4 = true` and `forwardable = true`. Because it is
`/etc/krb5.conf` rather than `KRB5_CONFIG`, tools run with sudo read it too.

**Tailscale next to a client VPN.** `tailscaled` runs in the pentest VM and task slots, logged
out until `tailscale up --accept-dns=false` (the user is the operator, no sudo; state under
`/home/.tailscale`, so a login persists). It never takes over DNS. `engage route` rules sit at
priority 5200/5201, ahead of Tailscale's 5210+, so `engage route 10.0.0.0/8 main` keeps client
ranges on the VPN when the tailnet advertises overlapping routes. `openvpn` and `kerberos-time`
still need sudo: running a user-editable VPN config as root would amount to full root.

`engage guide` covers name resolution, joining the client VPN, Tailscale alongside it, AD,
pivoting (ligolo, chisel, proxychains), keeping DNS from leaking and catching inbound connections.

### Malleable engagement config (no rebuild)

Several per-engagement settings are writable at runtime rather than baked into the build, so
they can be retargeted mid-engagement. All are seeded with sane defaults and inherited by task
slots. DNS, hosts, Kerberos, ports and routes are covered by `engage` above. Run `pentest` (`pentest help` / `pentest status` / `pentest reset`, from
`pentest-helper.nix`) for an in-terminal cheat sheet, live status overview, or one-shot reset.

**Proxychains** (`proxychains.nix`): `PROXYCHAINS_CONF_FILE` points at a writable
`~/.config/proxychains.conf` (seeded with a socks5 default), editable with `proxychains-edit`.
`proxychains-ng` is installed.

**Lab SSH** (`ssh-labs.nix`): relaxes host-key checking (`StrictHostKeyChecking no`,
`UserKnownHostsFile /dev/null`) for RFC1918 ranges (10/8, 172.16/12, 192.168/16) and common lab
TLDs (`.htb`, `.local`, `.lan`, `.internal`), so throwaway lab targets do not clutter `known_hosts`
or block on changed keys. Public hosts keep strict checking. Delivered via
`programs.ssh.extraConfig`, prepended before the `Host *` defaults so the match wins.

**Firewall & MSS clamping** (`firewall-cli.nix`): creates a dedicated `pentest-fw` iptables chain
(jumped to from `nixos-fw` before `nixos-fw-log-refuse`) for session-scoped listener ports, and
enables egress TCP MSS clamping (`--clamp-mss-to-pmtu`) so TLS/SSH/SMB do not stall over VPNs or
nested tunnels.

| Command | Purpose |
|---------|---------|
| `fw-open <port\|start:end> [tcp\|udp\|both]` | Open temporary inbound port(s) (defaults to `tcp`) |
| `fw-close <port\|start:end> [tcp\|udp\|both]` | Close temporary inbound port(s) |
| `fw-list` / `fw-clear` | List or flush runtime pentest firewall rules |

**OpenSSL legacy** (`openssl-legacy.nix`): `OPENSSL_CONF` points at a writable
`~/.config/openssl/openssl.cnf` seeded with safe modern defaults. Toggle legacy mode (OpenSSL 3
`legacy` provider for MD4/RC4 + `TLSv1` + `SECLEVEL=0` + `UnsafeLegacyRenegotiation`) across all
shells with `openssl-legacy on|off|status|edit`, or scope it to one command with
`tls-legacy <cmd...>`.

**Samba client** (`smb.nix`): symlinks `/etc/samba/smb.conf` to a writable
`~/.config/samba/smb.conf` seeded with SMB2/SMB3 defaults. Toggle SMBv1 (`NT1`) and legacy NTLM
auth for older boxes with `smb-legacy on|off|status|edit`.

**Writable CA bundle** (`ca-bundle.nix`): `SSL_CERT_FILE`, `REQUESTS_CA_BUNDLE`, `CURL_CA_BUNDLE`,
and `NODE_EXTRA_CA_CERTS` point at `~/.config/certs/ca-bundle.pem` (rebuilt on boot from
`/etc/ssl/certs/ca-bundle.crt` + `~/.config/certs/extra/*.pem`, respecting `ca-distrust.nix`;
`NIX_SSL_CERT_FILE` stays on the stock system bundle).

| Command | Purpose |
|---------|---------|
| `ca-add <cert.pem\|cert.der> [name]` | Trust a custom/proxy CA (auto-converts Burp DER to PEM) |
| `ca-rm <name>` | Remove a custom CA and rebuild the bundle |
| `ca-list` / `ca-reset` / `ca-rebuild` | List, clear, or refresh the combined CA bundle |

**Kerberos clock skew** (`packages.nix`): `kerberos-time -t <target>` tries NTP first and falls
back to HTTP/HTTPS/WinRM `Date:` headers (`-H <url>` for an explicit URL); `libfaketime`
(`faketime`) is also installed for per-command clock skew when network time sources are filtered.

Terminal scrollback is set to Alacritty's maximum (100000 lines) framework-wide, so long tool
output stays in the buffer; see `theming/programs/alacritty.nix`.

---

## Key Files

### User Configuration

| File | Purpose |
|------|---------|
| `~/hydrix-config/machines/<host>.nix` | Your machine configuration |
| `~/hydrix-config/profiles/<type>/` | Your VM profile customizations |
| `~/hydrix-config/profiles/<type>/packages/` | Custom packages (`hydrix package pull`) |
| `~/hydrix-config/colorschemes/` | Custom colorschemes (override framework) |
| `~/hydrix-config/flake.nix` | Main flake (imports Hydrix) |

### Runtime State

| File | Purpose |
|------|---------|
| `~/.config/hydrix/scaling.json` | DPI scaling, font sizes, font family |
| `~/.config/alacritty/colors-runtime.toml` | VM runtime colors (imported by alacritty) |
| `~/.cache/wal/colors.json` | Active pywal colors |
| `~/.cache/wal/.active` | Marker that wal colors are active |
| `~/.cache/wal/.colorscheme-mode` | VM colorscheme inheritance mode |
| `~/.cache/hydrix/active-vms.json` | Workspace-VM tracking (hypr-ws-app) |
| `/var/lib/microvms/<name>/` | MicroVM persistent data |
| `/var/lib/microvms/<name>/config/.switch-reg` | Nix DB registration for live switch |
| `/var/lib/libvirt/base-images/` | Libvirt base images |
| `/etc/HYDRIX_MODE` | System identity (`MODE=host` or `MODE=breakglass`) |
| `/boot/hydrix-breakglass/{current,prev}/` | Standalone break-glass recovery kernel, initrd, and GRUB entry |
| `/nix/var/nix/gcroots/hydrix-breakglass/` | GC roots pinning installed break-glass generations |
