# Hydrix news: user-visible changes, newest last. `rebuild` lists unread entries after a
# switch; `hydrix news` shows them in full (host/news.nix).
#
# Add an entry with every change a user should know about. level "action": the user has to
# do something (a warning in the build says the same); "info": anything else worth knowing.
# id: date plus a short slug, never reused.
[
  {
    id = "2026-12-19-hyprland-actions";
    date = "2026-12-19";
    level = "info";
    title = "Hyprland binds can name Hydrix actions";
    body = ''
      A bind can point at a named action instead of a command, e.g.
      dispatch = { action = "vault"; }; Hydrix picks the command behind it
      (hydrix.hyprland.actions lists them; unknown names fail the build).
      A config that sets no binds now gets Hydrix's default set: stock
      Hyprland plus every Hydrix function. hydrix.lib.hyprland.mkRaw and
      mkGradient replace importing render.nix from Hydrix.
    '';
  }
  {
    id = "2026-12-19-libvirt-images-removed";
    date = "2026-12-19";
    level = "action";
    title = "Predefined libvirt images removed";
    body = ''
      The base-*/vm-* image outputs, build-base and deploy-vm are gone, and
      mkFlake ignores libvirtImages and vmImages with a warning: delete them
      from flake.nix. libvirt itself stays (hydrix.libvirt.enable,
      virt-manager, deploy-windows, libvirt-tune).
    '';
  }
  {
    id = "2026-12-19-pentest-toolkit";
    date = "2026-12-19";
    level = "info";
    title = "Pentest tooling ships with Hydrix";
    body = ''
      The pentest tool modules are Hydrix's own, behind hydrix.pentest.*
      (a profile sets hydrix.pentest.enable). pentest-lan is on for every
      host with a microVM router (hydrix.router.lanControl.cli.enable).
      Configs no longer import these from Hydrix paths.
    '';
  }
  {
    id = "2026-12-20-infra-builtin";
    date = "2026-12-20";
    level = "action";
    title = "Hydrix ships the infra VMs";
    body = ''
      router, router-stable, hostroute and the builders are always built.
      files, gitsync, hostsync, usb-sandbox and vault are built when a
      machine sets hydrix.infra.<name>.enable = true; each machine runs only
      the ones it turns on. infra/<name>/default.nix now only adds settings.

      A config that still has infra/<name>/meta.nix for these keeps building
      them from its own files, with a warning. To move over: set the
      hydrix.infra switches (modules/vms.nix), delete those meta.nix files
      and keep only your own settings in infra/<name>/default.nix.
      tasks/slots.nix is no longer needed (Hydrix expands tasks/default.nix).
    '';
  }
  {
    id = "2026-12-20-mkflake-hosts";
    date = "2026-12-20";
    level = "info";
    title = "mkFlake takes hosts; every directory is optional";
    body = ''
      hydrix.lib.mkFlake { hosts.<name> = { modules = [...]; hardware = ...; }; }
      brings in an existing NixOS system without the machines/ layout.
      root and hostUsername are optional. DOCUMENTATION.md, "Migration from
      Existing NixOS".
    '';
  }
  {
    id = "2026-12-20-grub-default";
    date = "2026-12-20";
    level = "info";
    title = "Another boot loader wins over Hydrix's GRUB default";
    body = ''
      On hosts without disko, Hydrix's GRUB is only a fallback: a config that
      enables systemd-boot (or another loader) no longer needs mkForce.
    '';
  }
  {
    id = "2026-12-20-breakglass-disko";
    date = "2026-12-20";
    level = "action";
    title = "Break-glass recovery now works on disko installs";
    body = ''
      On a disko (BTRFS) install the break-glass entry had no root file
      system and could not be built; it now uses the machine's disko layout
      and carries the btrfs driver. On such a machine, after rebuild:
      hydrix-breakglass status, then hydrix-breakglass update.
    '';
  }
  {
    id = "2026-12-20-news";
    date = "2026-12-20";
    level = "info";
    title = "Hydrix news";
    body = ''
      rebuild lists unread Hydrix news after a switch. hydrix-news shows
      them and marks them read; hydrix-news --all shows every entry.
    '';
  }
  {
    id = "2026-12-20-profile-packages";
    date = "2026-12-20";
    level = "info";
    title = "Hydrix installs profiles/<name>/packages/*.nix itself";
    body = ''
      A profile's packages/default.nix and the ./packages import in its
      default.nix are no longer needed; vm-sync pull no longer writes them.
      A config that keeps them works unchanged. To drop them: delete
      packages/default.nix and the ./packages line in each profile.
    '';
  }
  {
    id = "2026-12-20-login-boot-assertions";
    date = "2026-12-20";
    level = "info";
    title = "Clear errors for a second display manager or boot loader";
    body = ''
      A display manager next to Hydrix's SDDM (GDM, LightDM, ly, greetd,
      ...) and systemd-boot or Limine on a disko install now stop the build
      with a message saying what to turn off. Plasma next to Hydrix's SDDM
      no longer conflicts over the SDDM package.
    '';
  }
  {
    id = "2026-12-20-dashboard-vm-graphs";
    date = "2026-12-20";
    level = "info";
    title = "Dashboard VMS and NETWORK cards now show per-VM CPU, RAM and traffic graphs";
    body = ''
      The QuickShell dashboard combines CPU and RAM graphs into the VMS block
      and the TRAFFIC graph into the NETWORK block. Each graph draws overlaid
      per-VM lines (plus host on CPU and RAM) for VMs above threshold, colored
      like window borders and following live hydrix-focus and walrgb changes.
      Thresholds and graph height live under hydrix.quickshell.dashboard.graphs.
    '';
  }
  {
    id = "2026-12-20-greetd-removed";
    date = "2026-12-20";
    level = "action";
    title = "hydrix.greetd removed; SDDM is the login manager";
    body = ''
      Delete modules/greetd.nix, its line in flake.nix and any hydrix.greetd
      settings in machines/*.nix. Until then the build warns; with
      hydrix.greetd.enable = true it fails. Use hydrix.sddm.enable = true.
    '';
  }
  {
    id = "2026-12-20-git-push-branch";
    date = "2026-12-20";
    level = "info";
    title = "shard git push <repo> <branch>";
    body = ''
      Pushes the named local branch to the same name on the remote, whatever
      is checked out (never forced). Needs the new git VM: shard -b gitsync.
    '';
  }
  {
    id = "2026-12-20-dashboard-default";
    date = "2026-12-20";
    level = "info";
    title = "QuickShell dashboard on by default";
    body = ''
      hydrix.quickshell.dashboard is on by default, shown on workspace 1, with
      its VMS and NETWORK blocks on the lockscreen. To keep the old behaviour:
      dashboard.enable = false (or workspace = null, lockscreen.enable = false).
      The weather block still needs weather.locations.
    '';
  }
  {
    id = "2026-12-20-firefox-extensions";
    date = "2026-12-20";
    level = "info";
    title = "Firefox extensions install again";
    body = ''
      With a current nixpkgs, NixOS's Firefox module adds its language packs
      to policies.ExtensionSettings, which dropped every extension from
      hydrix.graphical.firefox.extensions. Each extension is now its own
      entry; the first Firefox start after the update reinstalls them.
    '';
  }
  {
    id = "2026-12-20-vpn-assign-order";
    date = "2026-12-20";
    level = "action";
    title = "vpn-assign takes target before action; dashboard click input fixed";
    body = ''
      Every vpn-assign command now puts the network or tunnel first:
      vpn-assign browsing off, vpn-assign browsing on,
      vpn-assign wg-pentest disconnect, vpn-assign wg-pentest connect.
      The old verb-first order still works with a deprecation warning for now.
      The QuickShell dashboard now sits on the Top layer while only tiled
      windows are on WS1 (dropping to Bottom whenever a floating window or
      special workspace is open) so clicking EXIT NODES rows (including task
      slots and disconnected tunnels) and TODO items works without covering
      floating windows. Rebuild both host and router (shard -bR router) to apply.
    '';
  }
  {
    id = "2026-12-20-firefox-registry";
    date = "2026-12-20";
    level = "action";
    title = "Firefox extension registry trimmed; your entries now add to it";
    body = ''
      Hydrix's registry keeps ublock-origin, pywalfox, vimium-ff and
      wappalyzer. detach-tab, bitwarden, foxyproxy, singlefile, darkreader and
      styl-us still install for now, with a build warning: to keep one, add
      its entry to hydrix.graphical.firefox.extensionRegistry
      (firefox-extension-add <slug> prints it). Registry entries in a config
      used to replace Hydrix's whole registry; they now add to it. A name in
      firefox.extensions without an entry warns instead of being skipped
      silently.
    '';
  }
  {
    id = "2026-12-20-dashboard-blocks";
    date = "2026-12-20";
    level = "info";
    title = "Your own dashboard blocks; the PHONE block left Hydrix";
    body = ''
      hydrix.quickshell.dashboard.blocks adds blocks to the dashboard's right
      column: a name, a title and a command printing JSON (aside, empty,
      items of label, when, title, text), polled every 10 s; rows glitch
      when they change. The PHONE block, which needed a phone VM Hydrix does
      not ship, is gone; dashboard.phone.height only warns now.
    '';
  }
  {
    id = "2026-12-20-breakglass-fzf-zoxide";
    date = "2026-12-20";
    level = "info";
    title = "Break-glass shell starts without fzf and zoxide errors";
    body = ''
      Break-glass uses the host's home, so fish loads Hydrix's fzf and zoxide
      integrations there; it now has both. Tools your own fish config calls
      (eza for ls, ...) go in hydrix.breakglass.extraPackages
      (modules/breakglass.nix). Apply with hydrix-breakglass update.
    '';
  }
  {
    id = "2026-12-20-stable-channel";
    date = "2026-12-20";
    level = "info";
    title = "Release channel: stable";
    body = ''
      The stable branch advances from main only when the checks and a machine
      test pass; new installs pin it (github:borttappat/Hydrix/stable). A
      config on github:borttappat/Hydrix follows main, every change as it
      lands. To switch, change hydrix.url in flake.nix and run
      nix flake update hydrix.
    '';
  }
  {
    id = "2026-12-20-template-logic";
    date = "2026-12-20";
    level = "info";
    title = "Logic moved out of the templates into Hydrix";
    body = ''
      hydrix.graphical.starship.{enable, config} installs starship, sources an
      init generated at build time and writes config to a writable
      ~/.config/starship.toml. kerberos-time is part of the pentest toolkit
      (hydrix.pentest.kerberosTime.enable). pkgs.iosevka-normal is Iosevka
      without its Extended width. VMs set XDG_SESSION_TYPE=wayland, so
      Electron apps (Signal, ...) use native Wayland without a wrapper.
      With hydrix.fileManager = "ranger" (the default) Hydrix installs ranger
      with previews in the terminal's wal colors (text was 256-color), images
      as text through chafa, and writable rc.conf/rifle.conf; programs.ranger
      settings stay in your config. Configs from older templates keep
      working; their own copies of these (modules/starship.nix logic, the
      kerberos-time script, the Iosevka runCommand, the Signal wrapper, the
      scope.sh and activation in modules/ranger.nix) can go.
    '';
  }
  {
    id = "2026-12-21-clip-guard-paste-key";
    date = "2026-12-21";
    level = "info";
    title = "Paste between VMs with the paste key";
    body = ''
      A copy made in one VM pastes into another with Ctrl+V, Ctrl+Shift+V,
      Shift+Insert or a middle click (primary selection). The other VM gets
      it only for that paste: focusing it without pasting still gives it
      nothing. The Mod+Shift+P bridge still works but is no longer needed.
      A host wl-copy run from a terminal (nvim "+y, fish) no longer locks
      the clipboard to the host, so VMs can paste it; vault copies
      (wl-copy --sensitive) still stay where they were copied to.
      hypr-clip-guard now logs every copy and every allowed or blocked
      delivery, with the rule behind it, as it happens. clip-log shows and
      follows that log (clip-log -h); clip-monitor-host runs the same.
      Restart Hyprland after the rebuild to load the new plugin.
    '';
  }
  {
    id = "2026-12-21-alacritty-keyboard-nav";
    date = "2026-12-21";
    level = "info";
    title = "Alacritty keyboard navigation ships with Hydrix";
    body = ''
      hydrix.graphical.alacritty.keyboardNav (on by default): vi mode, jump
      and copy hints, Ctrl+Shift font size keys (characters follow
      hydrix.graphical.keyboard.layout) and the key list, now a small window
      that any key closes (`:` in vi mode, `vikeys`). viModeKeys sets how the
      list names the vi mode keys. A config from an older template has the
      same block in modules/alacritty.nix (keysText, hints, bindings):
      delete it, or the bindings and hints are doubled.
    '';
  }
  {
    id = "2026-12-21-hydrix-diff";
    date = "2026-12-21";
    level = "info";
    title = "hydrix diff: what your config changes";
    body = ''
      hydrix diff lists every hydrix.* option your config's files set, by
      file, with the value it would have without that file. Settings marked
      = equal that value and can be deleted. hydrix diff <vm> checks a VM,
      -r shows only redundant settings, -f <path> limits it to some files.
      It only evaluates; nothing is built. hydrix news is hydrix-news.
    '';
  }
  {
    id = "2026-12-21-layers";
    date = "2026-12-21";
    level = "info";
    title = "Layers: settings for a group of systems";
    body = ''
      mkFlake reads layers/base.nix (every system, infra VMs and break-glass
      included), layers/common.nix (hosts and profile/task VMs),
      layers/hosts.nix (every host) and layers/guests.nix (every profile and
      task VM), each optional. sharedModules, hostModules and
      modules/common.nix keep working; move them over when it suits you
      (DOCUMENTATION.md, "Layers"). A profile no longer has to import a
      shared module itself: layers/guests.nix reaches all of them.
    '';
  }
  {
    id = "2026-12-21-colorschemes-store-path";
    date = "2026-12-21";
    level = "info";
    title = "Profile VMs no longer rebuild after unrelated config edits";
    body = ''
      Your colorschemes/ directory is copied into the store on its own. Before,
      VMs referred to it inside the whole config source, so any edit to your
      config (a comment in a host module included) changed every profile and
      task VM. After this update each VM rebuilds once more, then only when
      something it uses changes.
    '';
  }
  {
    id = "2026-12-21-hydrix-update-preview";
    date = "2026-12-21";
    level = "info";
    title = "hydrix update previews an update before you take it";
    body = ''
      hydrix update locks Hydrix anew into a temporary lock, evaluates your
      config with the old and the new lock and lists the news, the defaults
      that change, new warnings and package version changes. Nothing is
      built; flake.lock changes only with --apply. -i <input> or -a covers
      other inputs, and in lockdown the builder does the locking.
    '';
  }
  {
    id = "2026-12-21-walrgb-extra-commands";
    date = "2026-12-21";
    level = "info";
    title = "hydrix.graphical.walrgbExtraCommands now runs";
    body = ''
      The option was declared but walrgb never ran it. walrgb and randomwalrgb
      now run it after the colors are applied, with HEX_CODE and file_path
      set, in a subshell so a failure does not stop walrgb. If you wrapped
      walrgb in your own package to add steps, move them into this option.
    '';
  }
  {
    id = "2026-12-21-profile-meta";
    date = "2026-12-21";
    level = "info";
    title = "Profiles no longer repeat their meta.nix in default.nix";
    body = ''
      mkFlake sets each profile VM's vsockCid, bridge, tapId, subnet and
      notifyForward from its meta.nix, and mem, vcpu and the elastic floors
      as defaults. In profiles/<name>/default.nix you can delete
      "inherit (meta) vsockCid bridge ...", "notifyForward.enable =
      meta.notifyForward" and "hydrix.networking.vmSubnet = meta.subnet",
      and the "meta = import ./meta.nix" binding if nothing else uses it.
      Keeping them changes nothing as long as the values match meta.nix.
    '';
  }
  {
    id = "2026-12-22-keyed-binds";
    date = "2026-12-22";
    level = "action";
    title = "Hyprland binds by name: keep only the ones you change";
    body = ''
      Hydrix's default binds are now named entries in hydrix.hyprland.binds,
      each field a default. Change one by name (browser.key = "W"), drop one
      (todo.enable = false) or add your own under a new name; the list is in
      DOCUMENTATION.md, "Keybindings". A list in hydrix.hyprland.config.binds
      still replaces every bind, with a build warning: delete it and keep only
      the binds that differ from Hydrix's. Binds on the same keys now warn
      instead of needing replace = true.
    '';
  }
  {
    id = "2026-12-22-components";
    date = "2026-12-22";
    level = "info";
    title = "Hyprland preferences and binds are forkable components";
    body = ''
      Hydrix now ships the Hyprland preferences the template used to copy
      (layout, blur, input, animations, window rules, wlsunset) as the
      component hyprland-settings, and the default binds as hyprland-binds.
      Your modules/hyprland.nix only needs what differs: settings, curves,
      animations, window rules and wlsunset equal to the template's can go.
      To take a whole component over: hydrix fork <name> copies it into
      local/<name>/, which replaces Hydrix's; hydrix diff <name>, merge,
      restore and unfork manage it, and hydrix update lists forked components
      an update changes. DOCUMENTATION.md, "Components".
    '';
  }
  {
    id = "2026-12-22-hyprland-reload";
    date = "2026-12-22";
    level = "info";
    title = "A rebuild applies Hyprland config changes again";
    body = ''
      After a rebuild that changed hyprland.lua or hydrix-generated.lua,
      Hyprland kept running its old config until the next login or a manual
      hyprctl reload: the reload only happened when the colours changed.
      Rebuilds now reload Hyprland whenever its config changed.
    '';
  }
  {
    id = "2026-12-22-quickshell-component";
    date = "2026-12-22";
    level = "info";
    title = "QuickShell QML is a forkable component";
    body = ''
      hydrix fork quickshell copies Hydrix's QML (bar, dashboard, launcher,
      notifications, popups) into local/quickshell/, which then replaces
      Hydrix's file by file; hydrix merge quickshell brings later changes in.
      The template no longer ships QML copies. If your config has a
      quickshell/ copy and sets hydrix.quickshell.overrideDir = ../quickshell,
      it keeps working; files you never edited are frozen at the version you
      copied, so delete those (or move to the fork) to get Hydrix's updates.
    '';
  }
  {
    id = "2026-12-22-slim-skeleton";
    date = "2026-12-22";
    level = "info";
    title = "A fresh config is a skeleton; the template's values are Hydrix defaults";
    body = ''
      A fresh install writes flake.nix, layers/ (base, common, hosts,
      guests, with commented examples), the machine files and the profile
      VMs you pick; it no longer copies modules/, fonts/, infra/ or
      colorschemes/. What those carried is now Hydrix's default: the starship
      prompt, helix and vim configs, fish colors, Hydrix-command
      abbreviations and a few functions (hydrix.graphical.fish.abbreviations,
      .theme), host and VM package sets (hydrix.packages.defaults.enable),
      EDITOR from hydrix.editor, the font profiles and packages, Firefox on
      the host with uBlock, pywalfox and vimium, window opacity 0.95, lock
      dimming after 120 s, Hyprland and SDDM on graphical hosts, the GRUB
      theme (with Hydrix's wallpaper) and Plymouth, the router's Mullvad conf
      filter and quiet DHCP log, and the config repo's entry and git
      identity (hydrix.gitIdentity). Configs from the template set these
      themselves and see no change; hydrix diff marks the lines that now
      repeat a default. A config that relied on an old default sets it:
      hydrix.sddm.enable = false, hydrix.grub.theme.background = null, and
      so on. Repos declared outside modules/repos.nix now reach the git VM.
    '';
  }
  {
    id = "2026-12-22-no-hardware-modules";
    date = "2026-12-22";
    level = "action";
    title = "Hydrix no longer configures CPU vendors or ASUS laptops";
    body = ''
      The Intel, AMD and ASUS modules are gone, with hydrix.hardware.platform,
      .isAsus, .asus and hydrix.power.defaultProfile, .chargeLimit and
      .chargeStartLimit (a warning names each one still set; delete the
      lines). That removes asusd, supergfxd, power-mode, power-profile, the
      battery threshold service, the Intel and AMD VA-API drivers and the
      ASUS/OpenRGB step in walrgb. Microcode still comes from your hardware
      scan, and VFIO still enables the IOMMU. If you used any of it, add it
      to your own config: services.asusd.enable and asusctl,
      hardware.graphics.extraPackages, and RGB through
      hydrix.graphical.walrgbExtraCommands ($HEX_CODE is the accent colour).
      The installer no longer writes platform or isAsus.
    '';
  }
  {
    id = "2026-12-22-vfio-initrd";
    date = "2026-12-22";
    level = "action";
    title = "VFIO binds the WiFi card in the initrd; iwlwifi is no longer blacklisted for you";
    body = ''
      vfio-pci now loads in the initrd and claims the pciIds devices before
      their drivers load. The host driver blacklist is
      hydrix.hardware.vfio.blacklistedModules, empty by default (it was
      iwlwifi for everyone); the installer writes the driver it detects. With
      an Intel card passed to the router, add blacklistedModules = [ "iwlwifi" ]
      to the vfio block in your hardware file to keep the old behaviour.
    '';
  }
  {
    id = "2026-12-22-no-netcat-gnu";
    date = "2026-12-22";
    level = "info";
    title = "The host's nc is NixOS's own (OpenBSD netcat)";
    body = ''
      Hydrix's host package set no longer adds netcat-gnu, which collided
      with the OpenBSD nc NixOS installs everywhere (libressl). Add
      netcat-gnu yourself if you need its flags.
    '';
  }
  {
    id = "2026-12-22-lockscreen-background";
    date = "2026-12-22";
    level = "info";
    title = "Lockscreen background and grace are options";
    body = ''
      hydrix.graphical.lockscreen.blur now also applies to hyprlock (it was
      SDDM only), and the new .brightness (0.5) and .grace (5 s) set the
      screenshot's brightness and the input-unlocks window. The defaults are
      the old fixed values, so nothing changes unless you set them.
    '';
  }
  {
    id = "2026-12-22-lockscreen-transparent-blocks";
    date = "2026-12-22";
    level = "info";
    title = "Lockscreen blocks no longer draw a background box by default";
    body = ''
      Lockscreen blocks (VMS, NETWORK, BATTERY) now default to opacity 0,
      rendering floating text directly over the blurred lockscreen instead of
      inside a translucent color0 box. Set
      hydrix.quickshell.dashboard.lockscreen.opacity or
      hydrix.hyprland.hyprlockBlocks.<name>.opacity above 0 (e.g. 0.6) to
      restore a background box.
    '';
  }
  {
    id = "2026-12-22-helix-default-editor";
    date = "2026-12-22";
    level = "info";
    title = "Helix is the default editor";
    body = ''
      hydrix.editor (EDITOR/VISUAL) now defaults to hx on systems where Hydrix
      installs Helix (graphical, hydrix.graphical.helix.enable), vim elsewhere.
      vim stays installed. Set hydrix.editor = "vim" to keep the old default.
    '';
  }
  {
    id = "2026-12-22-bar-power-command";
    date = "2026-12-22";
    level = "info";
    title = "The bar's PWR pill reads a command you choose";
    body = ''
      The PWR pill no longer reads /run/hydrix/power-mode-state. It shows
      powerprofilesctl or the ACPI platform profile, or the output of
      hydrix.quickshell.bar.powerProfileCommand when you set one (for example
      a power-mode script of your own).
    '';
  }
  {
    id = "2026-12-22-staging-server-hardened";
    date = "2026-12-22";
    level = "info";
    title = "The VM staging server (vm-sync) runs as your VM user";
    body = ''
      vm-staging in profile VMs no longer runs as root, may write only
      ~/staging, and refuses package names that are not one plain path
      component. hydrix.networking.vsockPorts.staging now sets its port (and
      the one vm-sync, hydrix-tui and the bar use). Rebuild your profile VMs.
    '';
  }
  {
    id = "2026-12-22-news-dates";
    date = "2026-12-22";
    level = "info";
    title = "hydrix-news filters by date";
    body = ''
      hydrix-news --since 2026-12-01 (or --since 14d) limits any view to
      entries from that day on, --list prints one line per entry, newest
      first, and the summary after rebuild shows each entry's date.
    '';
  }
  {
    id = "2026-12-22-vm-sync-pull-guard";
    date = "2026-12-22";
    level = "info";
    title = "vm-sync pull keeps hand-edited packages; vm-sync-tui is gone";
    body = ''
      vm-sync pull now shows a diff when the profile already has the package
      and will not replace a package file edited by hand without --force.
      Pulled files start with a "# hydrix-package: pulled" line for this;
      files pulled before it need --force once. vm-sync show --from works,
      and hydrix-tui's package menu (now quick to open) pulls and removes
      through vm-sync. The
      unused vm-sync-tui was removed (use hydrix-tui, then d).
    '';
  }
  {
    id = "2026-12-23-hydrix-package";
    date = "2026-12-23";
    level = "action";
    title = "vm-dev and vm-sync are replaced by hydrix package";
    body = ''
      Packaging software in a VM and pulling it to the host is one command
      now, hydrix package; vm-dev, vm-sync, vm-dev-add-github, vm-dev-fix,
      vm-dev-fixhash and mvm-sync are gone. In a VM: new <url> (was vm-dev
      build), build (vm-dev rebuild), run, fix, update, edit, install,
      remove, list, and stage <name> (vm-sync push --name). On the host:
      list [--dev], review (was vm-sync show), pull, status, remove. vm-dev
      add (the old single ~/dev/flake.nix) has no replacement. Change any
      script or alias that calls the old names, and rebuild your profile VMs
      to get hydrix package there.
    '';
  }
  {
    id = "2026-12-23-hydrix-package-gate";
    date = "2026-12-23";
    level = "action";
    title = "hydrix package is off unless a profile turns it on";
    body = ''
      Profile VMs no longer all run the staging server or get the hydrix
      package command. Add packageSource = true; to the meta.nix of each
      profile you package software in (it needs persistence), then rebuild
      and shard -b that VM. The host's hydrix package, the hydrix-tui
      package menu and the bar's SYNC pill come on with the first such VM
      (hydrix.package.enable) and poll only those VMs. The old ~/dev/flake.nix
      is no longer created at boot.
    '';
  }
  {
    id = "2026-12-23-config-backups";
    date = "2026-12-23";
    level = "info";
    title = "Edited config files are kept as .bak on rebuild";
    body = ''
      Home-manager still rewrites the config files Hydrix manages (at boot
      and on a rebuild that changes your home config), but a copy you
      edited is now kept once as <file>.bak first, and
      ~/.local/state/hydrix/config-backups lists what the last activation
      backed up. This covers fish, starship, alacritty, helix, vim,
      ranger, zathura, hyprlock and swaync's config files, and glitch.conf,
      whose old copy is now glitch.conf.bak instead of glitch.conf.prev
      (delete a leftover glitch.conf.prev). hyprland.lua is still only
      rewritten when its declared version changes, and keeps an edit it
      replaces as hyprland.lua.bak.
      hydrix.configFiles.backup = false turns the copies off.
    '';
  }
  {
    id = "2026-12-23-hydrix-config";
    date = "2026-12-23";
    level = "info";
    title = "hydrix config lists, diffs and adopts your edited config files";
    body = ''
      hydrix config list shows the config files Hydrix writes and which
      you edited; hydrix config diff shows your edits and the .bak copies;
      hydrix config adopt <app> copies an edited file into your config
      (local/files/<app>/), where it replaces Hydrix's version from the
      next rebuild on. rebuild now ends with the files it backed up.
    '';
  }
  {
    id = "2026-12-23-zellij-config";
    date = "2026-12-23";
    level = "info";
    title = "zellij's config.kdl is a managed config file";
    body = ''
      zellij's settings come from hydrix.zellij.configText and are written
      like the other config files (edits kept as config.kdl.bak, hydrix
      config adopt zellij keeps yours). The wal colors moved to
      ~/.config/zellij/themes/hydrix.kdl, which config.kdl names with
      theme "hydrix". The first rebuild keeps the old generated config.kdl
      as config.kdl.bak.
    '';
  }
  {
    id = "2026-12-23-hm-backups";
    date = "2026-12-23";
    level = "info";
    title = "home-manager backups are kept, dangling links removed";
    body = ''
      A file in the way of a home-manager link is moved to <file>.hm-backup
      and stays there until the next one replaces it; .hm-backup files are
      no longer deleted before every activation. Links in your home, ~/.config
      or ~/.local that point into a garbage-collected home-manager generation
      are removed before activation, which used to stop it.
    '';
  }
  {
    id = "2026-12-23-stylix-autotheme-off";
    date = "2026-12-23";
    level = "info";
    title = "Stylix themes only Hydrix's listed apps by default";
    body = ''
      Only for configs that add the stylix input: hydrix.graphical.stylix
      .autoTheme now defaults to false, so Stylix themes the targets Hydrix
      lists instead of every app it knows. Set it to true for the old
      behaviour.
    '';
  }
  {
    id = "2026-12-24-breakglass-editor";
    date = "2026-12-24";
    level = "info";
    title = "Break-glass uses hydrix.editor (vim) instead of nano";
    body = ''
      The break-glass recovery entry sets EDITOR and VISUAL from
      hydrix.editor, which is vim there (helix needs the graphical stack).
      It used NixOS's default, nano. Run hydrix-breakglass update to get it.
    '';
  }
  {
    id = "2026-12-24-ui-boot-defaults";
    date = "2026-12-24";
    level = "info";
    title = "New defaults: launcher, lockscreen, boot screens, libvirt";
    body = ''
      Launcher width 600 (was 800); Firefox no longer excluded from window
      opacity; auto-lock after 600 s (was 300); lock texts "PAPERS, PLEASE"
      and "AH AH AH! YOU DIDN'T SAY THE MAGIC WORD!!". Plymouth: title 4x,
      bar to the bottom edge, the hydra logo behind the boot messages
      (backgroundLogo.file = null for none), drawn at twice the resolution
      so it stays sharp (glitch unit default 180, was 90, for the same
      grain). GRUB solid black without a wallpaper (SDDM
      follows it); GRUB, SDDM and Plymouth follow wal colors. libvirt is on
      wherever the graphical stack is, with chromeless console windows;
      deploy-windows uses br-libvirt when flake.nix has the "libvirt"
      standalone network (the template does). Set the options back
      (hydrix.libvirt.enable = false, ...) to keep the old values.
    '';
  }
  {
    id = "2026-12-24-one-font-size";
    date = "2026-12-24";
    level = "action";
    title = "One font size: font profiles and hydrix-launcher removed";
    body = ''
      hydrix.graphical.font.size (default 11) now sets every size: Alacritty
      and GTK in points (GTK had no font size before), QuickShell (bar,
      dashboard, launcher, popups, notifications), swaync and Firefox at the
      same size in pixels (size * 4/3). font.package installs the family on
      the host and in every VM (default pkgs.iosevka-normal); fonts.packages
      adds more, since it merges. font.relations is optional, one multiplier
      per surface: quickshell, notifications, firefox. Other keys warn.
      Visible at the defaults: QuickShell notifications 14 px (were 11) and
      Firefox page text 14 px (was 13); relations.notifications = 0.75 and
      relations.firefox = 0.9 bring the old sizes back. GRUB's fontSize now
      defaults to the terminal's size on the internal panel (font.size * 4/3
      * scaling.hyprInternalScale), was 18, and Plymouth's follows GRUB's;
      set them per machine when the boot resolution differs. The lockscreen
      font follows font.family (was CozetteVector). DejaVu and Noto Color
      Emoji are always installed; font.extraPackages (default now empty)
      only adds to them. hydrix font try <package> opens a terminal in a
      nixpkgs font without a rebuild and prints the settings to use it.
      Removed, with an error naming the replacement: font.profile,
      profileMap, packageMap, packages, vmPackages, familySizes (the
      Cozette, Tamzen, Miracode, Monocraft and Tiny5 Mono profiles are gone)
      and hydrix.glitch.launcher.enable: the QuickShell launcher is the only
      menu (launcher.strength and the frame counts still set its glitch).
    '';
  }
  {
    id = "2026-12-25-fork-apps";
    date = "2026-12-25";
    level = "info";
    title = "hydrix fork owns app config files too; config adopt is folded into it";
    body = ''
      hydrix fork <app> (helix, fish, starship, alacritty, ranger, zathura,
      hyprlock, swaync, glitch, zellij, vim) copies Hydrix's files for that
      app into local/files/<app>/, which then replace Hydrix's, with a base
      in local/.base/files/<app>/: hydrix diff, merge, restore and unfork
      work as for components. --live starts from the file in your home, --bak
      from its .bak. hydrix fork lists apps and marks a forked one Hydrix has
      changed since. hydrix config adopt still works for one release.
      hyprlock.conf now sources ~/.config/hypr/hyprlock-widgets.conf (clock,
      date, field, blocks), which stays Hydrix's, so a forked hyprlock keeps
      following walrgb and font.size.
    '';
  }
  {
    id = "2026-12-25-vm-speed-defaults";
    date = "2026-12-25";
    level = "info";
    title = "Profile VMs: resident terminal and store cache on by default";
    body = ''
      hydrix.microvm.terminalDaemon.enable now defaults to true (a resident
      alacritty per VM: terminals open at once) and hydrix.microvm.storeCache
      to "always" (much faster program starts). Applies at each VM's next
      build and restart (shard -bR <vm>). To keep the old behaviour, set
      terminalDaemon.enable = false and storeCache = "auto" in
      layers/guests.nix or a profile; a config that already sets them is
      unchanged.
    '';
  }
  {
    id = "2026-12-26-old-names-removed";
    date = "2026-12-26";
    level = "action";
    title = "Old command names and option shims are gone";
    body = ''
      The old command names no longer exist: walrgb, randomwalrgb, wallpaper,
      apply-colorscheme, restore-colorscheme, save-colorscheme and
      refresh-colors on the host (hydrix colors), focus, focus-menu,
      monitor-layout, lock-timeout, hydrix-hypr-lock, exit-wayland,
      hydrix-menu, hydrix-news, hydrix-info, new-profile, hydrix-sops-setup,
      hostnet, router-status, pentest-lan, vault, vikeys, deploy-windows,
      libvirt-tune, the hydrix-*-preview and hydrix-qs-*-preview names (hydrix
      preview) and the helpers that left PATH (hypr-ws-app, waypipe-connect,
      the color helpers). hydrix config adopt
      is gone (hydrix fork <app> --live). vpn-assign takes the network first
      (vpn-assign <network> on). Renamed and removed hydrix.* options no
      longer have shims: a config still setting one fails to evaluate and
      names the option. Inside VMs the color scripts keep their names, and
      break-glass keeps wifi-sync and hydrix-breakglass.
    '';
  }
  {
    id = "2026-12-26-hydrix-binds";
    date = "2026-12-26";
    level = "info";
    title = "hydrix binds lists your binds; the help popup shows your keys";
    body = ''
      hydrix binds prints every active Hyprland bind with its keys, name and
      what it runs (hydrix binds <text> filters, --json for JSON). The help
      popup (Mod+I) now reads the same list: the keys it shows are the ones
      you bound, entries whose bind you turned off are gone, and binds of
      your own appear under Other. A bind can carry a description
      (hydrix.hyprland.binds.<name>.description) for both.
    '';
  }
  {
    id = "2026-12-26-color-hooks";
    date = "2026-12-26";
    level = "info";
    title = "Color hooks: each program registers its own color reload";
    body = ''
      hydrix.graphical.colorHooks.<name> holds what recolors each program
      (hyprland, gtk, alacritty, zathura, zellij, swaync, pywalfox, glitch).
      hydrix colors refresh, set, random and restore run them on the host, and
      so does a microVM when the host's colors arrive. Add one to recolor your
      own program on every colorscheme change, for example
      hydrix.graphical.colorHooks.myBar.command = "pkill -USR1 my-bar";.
      generate-gtk-colors, write-alacritty-colors, zathura-reload-colors,
      zellij-apply-colors, swaync-apply-colors, hypr-apply-colors,
      hydrix-hyprimate-sync and hydrix-vm-label-rules are no longer meant to
      be typed; on the host the
      old names still run them for one release. In VMs, refresh-color-apps is
      gone (refresh-colors runs every hook).
    '';
  }
  {
    id = "2026-12-26-shard-display";
    date = "2026-12-26";
    level = "action";
    title = "shard display replaces waypipe-connect, waypipe-connect-all and vm-push-display-mode";
    body = ''
      shard display connects every running VM that has no display tunnel,
      shard display <vm> reconnects one and watches until it is live, and
      shard display stop stops the display services in every VM. The scripts
      behind them, push-colors-to-vms and microvm-tap-lookup are no longer on
      PATH: shard, rebuild and Hyprland run them from /etc/hydrix/libexec.
      Until the next release the old names stay, print the new command and
      run it.
    '';
  }
  {
    id = "2026-12-26-clip-bridge-removed";
    date = "2026-12-26";
    level = "action";
    title = "The clipboard bridge (Mod+Shift+P) is gone; hydrix-menu is hydrix launcher";
    body = ''
      A copy made in one VM pastes into another with a paste key (Ctrl+V,
      Ctrl+Shift+V, Shift+Insert, middle click), for that paste only, so the
      one-shot bridge is removed: hypr-clip-guard no longer arms it, the
      default bind is gone and vm-clip-bridge says so. The clipBridge action
      stays for one release as a notice; drop a clipBridge bind from a forked
      bind set (hydrix diff hyprland-binds shows it). Restart Hyprland after the
      rebuild to load the new plugin.
      hydrix-menu is hydrix launcher [drun|run|dmenu]: the pickers already call
      it by store path; the old name prints the new one and runs it, for one
      release.
    '';
  }
  {
    id = "2026-12-26-shard-run";
    date = "2026-12-26";
    level = "action";
    title = "hypr-ws-app is shard run; hydrix-apps, vm-select, vm-clip-bridge and hypr-float-terminal leave PATH";
    body = ''
      hypr-ws-app <cmd> (run a command in the focused workspace's VM, or on the
      host on a host workspace) is shard run <cmd>: change exec binds such as
      exec = "hypr-ws-app firefox <url>" to "shard run firefox <url>". The old
      name prints the new one and runs it, for one release. hydrix-apps,
      vm-select, vm-clip-bridge and hypr-float-terminal are no longer meant to be
      typed: the named actions (apps, hostApps, vmSelect, clipBridge,
      floatTerminal) call them by store path, so binds using actions need no
      change; a bind that runs one by name should use its action. Their names
      stay for one release. The QuickShell help, files and wallpaper popups call
      them, and hydrix colors, by store path too.
    '';
  }
  {
    id = "2026-12-26-hydrix-keys-borders-static";
    date = "2026-12-26";
    level = "action";
    title = "vikeys is hydrix keys, hypr-vm-borders is hydrix borders static, hydrix-dock-right is gone";
    body = ''
      vikeys is hydrix keys (host and VMs), and hypr-vm-borders on|off|toggle is
      hydrix borders static on|off|toggle; the old names print the new command
      and run it, for one release. hydrix-dock-right is removed: nothing called
      it. hypr-focus-daemon, hydrix-vm-label, hydrix-brightness-hypr and
      hydrix-vibrancy-hypr are no longer on PATH; the services and named
      actions that use them call them by store path, so binds need no change.
    '';
  }
  {
    id = "2026-12-26-hydrix-colors";
    date = "2026-12-26";
    level = "action";
    title = "walrgb and the colorscheme scripts are hydrix colors";
    body = ''
      On the host, walrgb is hydrix colors set, randomwalrgb is hydrix colors
      random, wallpaper is hydrix colors wallpaper, and apply-colorscheme,
      restore-colorscheme, save-colorscheme and refresh-colors are hydrix
      colors apply, restore, save and refresh. wallpaper-black and
      hydrix.graphical.walrgbExtraCommands keep their names, and VMs keep the
      script names. The old names print the new command and run it, for one
      release: update aliases and scripts that call them.
    '';
  }
  {
    id = "2026-12-26-focus-menu-mouse-focus";
    date = "2026-12-26";
    level = "info";
    title = "Focus menu lists display VMs only; mouse-focus off also keeps monitor focus";
    body = ''
      The focus menu (Mod+F4) and hydrix focus take only VMs with a display,
      no infra VMs. The current choice in it and in the VM picker is marked
      with + instead of a star. hydrix display mouse-focus off now also stops
      the pointer from focusing another monitor
      (misc.mouse_move_focuses_monitor), so only a click or a bind moves
      focus; on restores both. To start with it off, set
      hydrix.hyprland.config.settings.input.follow_mouse = 0 and
      misc.mouse_move_focuses_monitor = false.
    '';
  }
  {
    id = "2026-12-26-hydrix-lock-display-focus-borders";
    date = "2026-12-26";
    level = "action";
    title = "lock, display, focus and borders move under hydrix";
    body = ''
      hydrix-hypr-lock is hydrix lock, and lock-timeout is hydrix lock
      timeout. monitor-layout, hyprland-gaps-adjust and
      hydrix-toggle-mouse-focus are hydrix display layout, gaps and
      mouse-focus. focus and focus-menu are hydrix focus and hydrix focus
      menu. hydrix-focus is hydrix borders, which with no argument now shows
      the state instead of toggling it. The named actions (lock, gaps*,
      monitorLayout, toggleMouseFocus, focusMenu) call these by store path,
      so binds to them need no change. The old names print the new command
      and run it, for one release: update aliases and scripts that call them.
    '';
  }
  {
    id = "2026-12-26-hydrix-breakglass-libvirt-preview-glitch";
    date = "2026-12-26";
    level = "action";
    title = "breakglass, libvirt, the previews and glitch move under hydrix";
    body = ''
      hydrix-breakglass is hydrix breakglass (break-glass itself keeps the
      old name). deploy-windows and libvirt-tune are hydrix libvirt windows
      and hydrix libvirt tune. hydrix-glitch is hydrix glitch (the service and
      its binary keep their name). The previews are hydrix preview splash,
      grub, sddm, bar, dashboard, launcher and notify, for whichever you
      turned on (hydrix preview lists them). The old names print the new
      command and run it, for one release: update aliases and scripts that
      call them.
    '';
  }
  {
    id = "2026-12-26-hydrix-secrets";
    date = "2026-12-26";
    level = "action";
    title = "hydrix-sops-setup and the secrets migrations are hydrix secrets";
    body = ''
      hydrix-sops-setup is hydrix secrets, with words for its flags: key,
      unlock, new-key, rekey, fido2, vault-key and sync-password (hydrix
      secrets help). setup-wifi-secrets and setup-mullvad-secrets are hydrix
      secrets migrate wifi and migrate mullvad. The old names, and the old
      --flags, still work for one release. Break-glass keeps the old names.
      scripts/setup-secrets.sh is gone: the installer writes
      secrets/github.yaml, and sops secrets/github.yaml edits it.
    '';
  }
  {
    id = "2026-12-25-help-format";
    date = "2026-12-25";
    level = "info";
    title = "Help output has headings and a description under each command";
    body = ''
      hydrix, shard (and its builder, git, files, pentest, router and -g
      help), rebuild, hydrix-breakglass and their subcommands print help in
      one layout: bold underlined headings, each command or option in bold on
      its own line, its description below it, wrapped to the terminal. Plain
      text when piped or with NO_COLOR. A script of your own can use the same
      layout: in scripts run from hydrix-config, pipe its help to
      "$HYDRIX_HELP".
    '';
  }
  {
    id = "2026-12-25-hydrix-subcommands";
    date = "2026-12-25";
    level = "action";
    title = "news, info, usb, audio, todo, new-profile and exit-wayland move under hydrix";
    body = ''
      hydrix-news is hydrix news, hydrix-info is hydrix info, new-profile is
      hydrix profile new, exit-wayland is hydrix session exit, and usb, audio
      and todo are hydrix usb, hydrix audio and hydrix todo. ensure-repos is
      shard git ensure. The old names still work for one release: each prints
      the new command and runs it. Update aliases and scripts that call them.
      Binds, the bar and the power menu already use the new commands.
      clip-test-host and clip-monitor-host are gone (clip-log reads the same
      log), and so is the vm-sync-tui stub.
    '';
  }
  {
    id = "2026-12-25-host-store-views";
    date = "2026-12-25";
    level = "info";
    title = "VMs on the host store see only their own closure";
    body = ''
      A VM with no storeTier (router-stable, and any profile or infra VM you keep off
      the tiers) no longer shares the whole host /nix/store, which holds the host's
      system and its encrypted secrets. Before each start, hydrix-store-view@<vm> copies
      just that VM's closure into /var/lib/hydrix/stores/views/<vm>, and the VM boots
      from that. Only the host builder still sees the whole host store. The first start
      of each such VM after this update copies its closure, so it takes longer; on btrfs
      the copies are reflinks and use no extra space. Restart them to switch over:
      shard -bR <vm>.
    '';
  }
  {
    id = "2026-12-25-shard-router";
    date = "2026-12-25";
    level = "action";
    title = "Router and LAN commands moved into shard, wifi-sync is hydrix wifi";
    body = ''
      shard is everything that talks to a VM, hydrix the host and the config:
        shard router status               was router-status
        shard router vpn [<net> on|off]   was vpn-status and vpn-assign on the host
        shard router wifi [connect|forget SSID]
                                          the router's connection, without saving it
        shard pentest lan ...             was pentest-lan (same arguments; also
                                          shard router lan)
        hydrix wifi [add|pull|list|remove]
                                          was wifi-sync (break-glass keeps wifi-sync)
      The old names still work for one release and say the new command. vpn-assign
      itself stays the router console's full tool (shard -c router). Removed:
      nixbuild (use rebuild), pyenvshell and hardware-identify.
    '';
  }
  {
    id = "2026-12-25-hydrix-isolate-vault";
    date = "2026-12-25";
    level = "action";
    title = "hostnet is hydrix isolate, vault is hydrix vault";
    body = ''
      The host network gate is hydrix isolate: on isolates the host (stops
      microvm-hostroute), off puts it online, no argument toggles, status as
      before. Note the flip: hostnet on is hydrix isolate off. shard -s and
      -S hostroute do the same without asking. The fish abbreviation hn is
      gone; hi is hydrix isolate. The password TUI is hydrix vault, with the
      same subcommands. hostnet and vault still work for one release and say
      the new command; change scripts and binds that call them.
      Also gone: nixwal (wrote a file nothing read) and pomo (the bar's pomo
      pill still shows a pomo of your own that writes /tmp/pomodoro_state).
    '';
  }
  {
    id = "2026-12-25-fork-settings-base";
    date = "2026-12-25";
    level = "info";
    title = "Forking helix or zellij keeps Hydrix's version as the base";
    body = ''
      With hydrix.graphical.helix.configText or hydrix.zellij.configText set,
      hydrix fork used your own text as the base, so a later hydrix merge saw
      all of Hydrix's defaults as changes. The base is now Hydrix's version.
      To move your configText into a fork: drop it from your config, rebuild
      (your file is kept as config.toml.bak or config.kdl.bak), then run
      hydrix fork helix --bak (or zellij), git add -A local and rebuild again.
    '';
  }
  {
    id = "2026-12-25-tui-removed";
    date = "2026-12-25";
    level = "info";
    title = "hydrix-tui is removed";
    body = ''
      Everything it did has a command: shard for VMs, hydrix package for
      packages, rebuild for the host, and the VM panel (Mod+M). Running
      hydrix-tui prints that for one release. The VM panel's TUI button (t)
      is gone, and without QuickShell popups the VM menu action opens
      vm-select.
    '';
  }
  {
    id = "2026-12-25-builder-queue";
    date = "2026-12-25";
    level = "info";
    title = "Builder commands wait for each other";
    body = ''
      A shard build, fetch or update that needs microvm-builder (or a tier
      build, which needs the host store) now waits while another one uses it,
      and says which command it waits for. Before, two at once shared the
      builder and its log, and one could stop it under the other.
      shard builder stop refuses while a command uses it. Each builder request
      gets its own log in ~/.local/state/hydrix/builds/ (last-build.log links
      the newest). A tier build whose flake.lock no longer matches flake.nix
      now says to run shard builder update <input> instead of offering a fetch.
    '';
  }
  {
    id = "2026-12-25-host-username";
    date = "2026-12-25";
    level = "info";
    title = "A fresh install's host gets the username you chose";
    body = ''
      mkFlake's hostUsername (the installer writes it into flake.nix) now
      sets the host's hydrix.username. Before, a config that set the name
      only there got the default user "user" on the host. A machine's own
      hydrix.username still wins. The installer's pre-evaluation now stops
      when the host's username is not the one entered.
    '';
  }
  {
    id = "2026-12-25-font-try-vms";
    date = "2026-12-25";
    level = "info";
    title = "hydrix font try works in profile VMs";
    body = ''
      hydrix font try <package> and hydrix font list now run inside every
      graphical profile VM too. The font comes from the nixpkgs the VM was
      built from, the same one your config installs, fetched over the VM's
      own network, so an offline host needs nothing. hydrix in a VM now has
      font as well as package (with packageSource), with tab completion.
    '';
  }
  {
    id = "2026-12-25-fish-completions";
    date = "2026-12-25";
    level = "info";
    title = "Tab completion for Hydrix's commands";
    body = ''
      Fish completes the subcommands and flags of hydrix, rebuild, hostnet,
      hydrix-breakglass, usb, audio, vault, wifi-sync, hydrix-news,
      pentest-lan, hydrix-glitch, hydrix-focus and hydrix-sops-setup (shard
      already had them), with VM names, forked components, flake inputs and
      glitch.conf keys where they fit. hydrix font try completes font
      packages from your nixpkgs (hydrix font list) and suggests close names
      for one it cannot find. shard builder fetch also takes a .drv path.
    '';
  }
  {
    id = "2026-12-25-rebuild-output";
    date = "2026-12-25";
    level = "info";
    title = "rebuild and shard output is split into stages";
    body = ''
      rebuild and shard builds print each stage under an nh-style > header
      after a blank line: building, activating, checking the system, news
      and done (with the total time). rebuild keeps shard's colors and
      restores the network once. Inside a builder workflow the nix-daemon and
      store remount steps, the builder's OK/DONE lines and its usage hints are
      left out (shard -v shows the steps).
    '';
  }
  {
    id = "2026-12-25-boot-font-scan";
    date = "2026-12-25";
    level = "info";
    title = "GRUB and Plymouth use the system font, found with fc-scan";
    body = ''
      hydrix.grub.theme.fontPackage and fontName now default to
      hydrix.graphical.font.package and family (Iosevka when font.package is
      null), and fontFileNames defaults to null: fc-scan finds the family's
      Regular and Bold faces anywhere under share/fonts in the package, a bold
      shipped as its own family (CozetteVectorBold) included, and falls back
      to Iosevka when the package has no scalable face of it (bitmap fonts).
      The copies are renamed to fontName, so GRUB's bold slots always match.
      hydrix.plymouth's font options follow GRUB's unless set. Visible when
      you set font.family: the boot screens switch to it. Set fontFileNames
      to pick the files by hand, as before. /etc/hydrix/boot-font/grub.txt and
      plymouth.txt show what was used and how to override it. New:
      hydrix.grub.theme.preview adds hydrix-grub-preview: it boots a copy of
      the installed /boot (grub.cfg, theme, wal colors, fonts; /boot is only
      read) in QEMU and shows a screenshot of the menu fullscreen until any
      key, so a rebuilt menu can be checked before a reboot. The Plymouth
      preview now uses only the boot font, as the initrd does.
    '';
  }
  {
    id = "2026-12-26-quickshell-module-forks";
    date = "2026-12-26";
    level = "info";
    title = "Each QuickShell module can be forked alone";
    body = ''
      hydrix fork quickshell-bar (or -dashboard, -launcher, -notifications,
      -popups) copies only that module's QML files into
      local/quickshell-<module>/, and only that module uses them: a forked
      Theme.qml in the bar's fork leaves the dashboard and the popups on
      Hydrix's. Every file in a module fork is used, files you add included;
      delete one to go back to Hydrix's copy of it. diff, merge, restore and
      unfork work on them as on any component. New options:
      hydrix.quickshell.<module>.overrideDir. hydrix fork quickshell (every
      module at once) keeps working; a module's own fork wins over it.
      The preview commands' --live examples now name the module folders.
    '';
  }
  {
    id = "2026-12-26-default-nixpkgs";
    date = "2026-12-26";
    level = "info";
    title = "Hydrix provides default nixpkgs, nixpkgs-unstable and home-manager pins";
    body = ''
      hydrix.lib.mkFlake no longer requires nixpkgs in your flake.nix:
      nixpkgs and nixpkgs-unstable (pkgs.unstable) default to Hydrix's own
      pins, and Hydrix's home-manager follows nixpkgs automatically.
      Configs that declare their own nixpkgs or nixpkgs-unstable keep
      overriding Hydrix via hydrix.inputs.<name>.follows as before
      (mkFlake warns if a declared pin is missing its follows line).
      To adopt Hydrix's defaults, remove nixpkgs and nixpkgs-unstable from
      flake.nix and point disko, sops-nix and nix-index-database at
      follows = "hydrix/nixpkgs". hydrix update -i and shard builder update
      now also accept nested input paths such as hydrix/nixpkgs.
    '';
  }
  {
    id = "2026-12-26-bar-host-network-pill";
    date = "2026-12-26";
    level = "info";
    title = "The bar shows and toggles the host network; its workspace label sets focus mode";
    body = ''
      A HOST ONLINE / HOST OFFLINE pill right of the workspaces shows the
      host network gate: online while microvm-hostroute runs (hydrix isolate
      off), offline when the host is isolated. A click toggles it (hydrix
      isolate toggle -y, so no question). It is on by default on hosts with
      hostroute and a router; hydrix.quickshell.bar.hostNetwork.enable =
      false hides it. A click on the workspace label (BROWSING, DEV, ...)
      runs hydrix focus for that workspace's VM, or turns focus mode off
      when it is on that VM already. A forked bar (local/quickshell-bar) gets
      both with hydrix merge quickshell-bar.
    '';
  }
  {
    id = "2026-12-26-breakglass-fish-hyprland";
    date = "2026-12-26";
    level = "info";
    title = "Break-glass logins no longer try to start Hyprland";
    body = ''
      fish no longer starts Hyprland from a tty1 login when hydrix.sddm is
      on, since SDDM starts the session. Without SDDM it still does, but
      only where hyprland-launch is installed. Break-glass shares the
      host's home, so its fish used to run the host's exec hyprland-launch
      and fail.
    '';
  }
  {
    id = "2026-12-26-hyprland-plugin-settings";
    date = "2026-12-26";
    level = "info";
    title = "No config error flash when Hyprland starts";
    body = ''
      Hyprland reads its config once before it loads plugins, so the
      plugin.<name> settings flashed the red config error bar at login.
      hyprland.lua now applies each plugin's settings only once that
      plugin is loaded. Nothing to change in your config.
    '';
  }
  {
    id = "2026-12-26-nixos-26-11";
    date = "2026-12-26";
    level = "info";
    title = "Hydrix follows NixOS 26.11";
    body = ''
      Hydrix's nixpkgs is now nixos-26.11 and its home-manager release-26.11.
      A config that follows Hydrix's pins (the template default) moves with
      nix flake update. A config that sets its own nixpkgs input should switch
      it to nixos-26.11 as well, and a home-manager override to release-26.11,
      so the two releases match. Leave system.stateVersion as it is. A config
      that sets its own home.pointerCursor also sets home.pointerCursor.enable
      = true (home-manager 26.11 warns otherwise).
    '';
  }
  {
    id = "2026-12-27-firmware";
    date = "2026-12-27";
    level = "info";
    title = "Only redistributable firmware, and only where hardware needs it";
    body = ''
      Hydrix no longer enables all firmware. The host gets the redistributable
      set (GPU, audio, Bluetooth, CPU microcode); profile and task VMs get none,
      except those that take USB devices (usbPassthrough or usbDevices in
      meta.nix); the routers keep theirs. Firmware that is not redistributable
      (Broadcom b43, FaceTime HD and the like) is gone. A machine that needs it
      sets hardware.enableAllFirmware = true in its machines/<serial>.nix.
    '';
  }
  {
    id = "2026-12-27-builder-interrupt";
    date = "2026-12-27";
    level = "info";
    title = "Ctrl+C during an isolated build restores the host";
    body = ''
      A shard or rebuild run that started the host builder and then ends on
      an error or a signal (Ctrl+C, a closed terminal) now stops the builder
      on its way out, so the host nix-daemon and the read-only store always
      come back. Before, an interrupt could leave the daemon stopped until
      shard builder stop.
    '';
  }
  {
    id = "2026-12-27-files-post-quantum";
    date = "2026-12-27";
    level = "action";
    title = "File transfers use post-quantum keys: rebuild VMs that send or receive";
    body = ''
      shard files transfer now makes a post-quantum age key per transfer
      (ML-KEM-768 + X25519, age 1.3 and later), so a recorded transfer stays
      unreadable to a future quantum computer. The files agent in each VM
      accepts these keys from this release on: rebuild every VM you transfer
      to or from (shard -bR <vm>). An agent that predates it rejects the key,
      and shard now says which VM and how to fix it. Transfer errors also
      name the VM's role (source, destination, relay) and its last output.
    '';
  }
  {
    id = "2026-12-27-git-force-push";
    date = "2026-12-27";
    level = "info";
    title = "shard git push --force, for history rewrites";
    body = ''
      shard git push --force <repo> [branch] replaces a remote branch, for
      example after removing old secrets from history with git filter-repo.
      It shows the remote head and the commits that would be dropped, asks
      for the repo name, and pushes with a lease on that exact head. Plain
      shard git push stays fast-forward only. Rebuild the git VM to use it:
      shard -b gitsync.
    '';
  }
  {
    id = "2026-12-27-hyprland-system-channel";
    date = "2026-12-27";
    level = "action";
    title = "hydrix.hyprland.fromUnstable removed: Hyprland from your channel";
    body = ''
      NixOS 26.11 ships Hyprland 0.57.2, so Hyprland, its plugins and the
      portal now come from your nixpkgs channel (binary cache), not from
      nixpkgs-unstable. Plugins Hydrix builds (hypr-clip-guard, hyprimate)
      rebuild once against it; log out and back in after the rebuild. A config
      that still sets hydrix.hyprland.fromUnstable stops evaluating with a
      message: delete the line. For a newer Hyprland than your channel has,
      overlay hyprland, hyprlandPlugins and xdg-desktop-portal-hyprland from
      nixpkgs-unstable (the message shows the three lines).
    '';
  }
  {
    id = "2026-12-27-gtk-icons-channel-tools";
    date = "2026-12-27";
    level = "info";
    title = "GTK icon theme can be turned off; alacritty and nix-output-monitor from your channel";
    body = ''
      gtk.iconTheme (home-manager) now replaces Hydrix's Papirus default as a
      whole: set it to null and no icon theme is installed (Papirus is about
      280 MiB). Adwaita icons now come only with an icon theme, as its fallback.
      The bar, launcher and terminal use Nerd Font glyphs and are not affected.
      alacritty and nix-output-monitor come from your nixpkgs channel instead of
      nixpkgs-unstable: same versions on NixOS 26.11, one copy of glibc and its
      libraries less on the host.
    '';
  }
  {
    id = "2026-12-27-tor-fail-closed";
    date = "2026-12-27";
    level = "action";
    title = "Tor VMs send everything through Tor, or nothing";
    body = ''
      hydrix.tor.hardening (the lurking profile) only started a SOCKS proxy
      before: browsers, DNS and Nix fetches went to the clearnet. Now all TCP
      and DNS go through Tor, everything else is dropped, and the VM has no
      network if the rules or Tor are not up. Firefox and Tor Browser use Tor's
      SOCKS port. Remove hydrix.tor.hardening.level (it had no effect; the build
      says so). Bridges now apply: customBridges plus bridgeType. Then rebuild
      the VM (shard -bR lurking) and check with tor-status.
    '';
  }
  {
    id = "2026-12-28-vm-names";
    date = "2026-12-28";
    level = "action";
    title = "VMs renamed: one word each, the same everywhere";
    body = ''
      browsing -> surf, lurking -> tor, builder -> supply (builder-infra, builder-profile
      -> supply-infra, supply-profile), files -> transfer, gitsync -> git,
      hostroute -> gate, hostsync -> inbox, usb-sandbox -> usb. The word is
      the same for the VM, its short name, hydrix.infra.<name>,
      hydrix.microvmHost.byName.<name>, hydrix.<name>.* options, br-<name>,
      units and state. Commands: shard supply ... (was shard builder),
      shard transfer <src> <dst> (was shard files transfer), hydrix usb
      attach <busid> usb. hydrix.usbSandbox is hydrix.usb, filesAccess in
      meta.nix is transferAccess, hydrix.lib.mkMicrovmBuilder and
      mkMicrovmHostroute are mkMicrovmSupply and mkMicrovmGate. No aliases:
      an old name stops the build. In your config: rename profiles/browsing,
      profiles/lurking and infra/builder, every old name in hydrix.infra, byName, autostarts,
      allowedAccessTo and the Mullvad networks list, and the sops keys
      browsing and lurking in secrets/mullvad.yaml. Stop the renamed VMs, rebuild with the
      host online (hydrix isolate off): the rebuild moves their state
      (/var/lib/microvms, generations, store views, backups) to the new names.
      Then shard -b the router and the renamed VMs.
    '';
  }
  {
    id = "2026-12-29-exit-node-pool";
    date = "2026-12-29";
    level = "action";
    title = "VPN exit nodes are a pool: hydrix vpn, shard router vpn <vm> <node>";
    body = ''
      WireGuard confs are now a named pool in secrets/exit-nodes.yaml:
      hydrix vpn import <dir> adds every conf (se-sto-wg-001.conf becomes
      node se-sto-001), hydrix vpn list shows them without keys. Route any
      network through any node live with shard router vpn <vm> <node>
      (on: back to its boot route, off, direct, blocked); test one with
      shard router vpn test <node>. A node's tunnel is up only while a
      network uses it. Boot routes: hydrix.router.vpn.mullvad.assign =
      { surf = "<node>"; }; networks = [ ... ] keeps working.
      To move: git mv secrets/mullvad.yaml secrets/exit-nodes.yaml, then
      hydrix.secrets.exitNodesFile = ../secrets/exit-nodes.yaml; and
      "exit-nodes" instead of "mullvad" in the router's secrets
      (mullvadSecretsFile and "mullvad" warn for one release). Then
      rebuild and shard -bR router.
    '';
  }
  {
    id = "2026-12-29-nix-update-supply";
    date = "2026-12-29";
    level = "info";
    title = "nix flake update goes through the supply VM while isolated";
    body = ''
      In fish, nix flake update [inputs] for ~/hydrix-config on an isolated
      host now offers shard supply update with the same inputs, as git
      push/pull/fetch already offer the git VM. Other flakes or extra flags
      say so and run plain nix.
    '';
  }
  {
    id = "2026-12-29-wifi-secrets-off-argv";
    date = "2026-12-29";
    level = "action";
    title = "WiFi passwords leave status replies and command lines; rebuild the router";
    body = ''
      The router's POLL/ALL replies, which bars and widgets poll, no longer
      carry WiFi passwords; hydrix wifi pull/add fetch them with the new
      PSKS command. The router adds networks as root-only keyfiles, so no
      password is an nmcli argument. hydrix wifi add SSID asks for the
      password; the old add SSID PASSWORD still works for now, with a warning
      (the password lands in your shell history). sync-password and the
      secrets migrate scripts no longer write plaintext temp files.

      Rebuild and restart the router: shard -bR router. A network whose SSID
      has a backslash, a semicolon, a control character or a space at either
      end is skipped at boot; add it with nmcli in the router console. Any
      password you passed to hydrix wifi add as an argument counts as exposed.
    '';
  }
  {
    id = "2026-12-29-no-eww-names";
    date = "2026-12-29";
    level = "info";
    title = "The last eww names are gone";
    body = ''
      Hydrix has no eww left, and the names now say so: the dashboard's
      Hyprland gaps fragment is ~/.config/hypr/dashboard-gaps.lua, its weather
      cache ~/.cache/hydrix/weather-raw.json and the router snapshot
      /tmp/hydrix-router-all.json; the old files are removed. The
      overlayOverrides.eww opacity key still works for now, with a warning:
      use overlayOverrides.quickshell. A local eww module no longer turns the
      dashboard or hydrix todo off.
    '';
  }
  {
    id = "2026-12-30-bar-dropdowns";
    date = "2026-12-30";
    level = "info";
    title = "Bar pills open dropdown menus";
    body = ''
      A click on SHARDS lists the running VMs with their CPU, memory and
      uptime (a row click focuses its workspace; restart and stop when the
      popups are on). CPU and RAM show the dashboard's history graphs, host
      and per VM. A click outside or on the pill again closes the menu, and
      nothing is fetched while it is closed. hydrix.quickshell.bar.menus.enable
      = false turns them off. A local quickshell-bar fork keeps its own
      BarView.qml, so it gets no menus until it takes Hydrix's (hydrix diff).
    '';
  }
  {
    id = "2026-12-30-bar-merged-pills";
    date = "2026-12-30";
    level = "info";
    title = "One VOL and one PWR pill, more bar menus, a regrouped dualbar";
    body = ''
      VOL and AUD are one pill (VOL 30% HP), PWR and BAT another (PWR BAL
      54%, + while charging). Their menus: a volume slider, mute and the
      outputs; the power modes and the battery. hydrix.quickshell.bar.power.modes
      lists the modes and power.setCommand switches them (default
      powerprofilesctl set with power-profiles-daemon, else no switching).
      FS shows where Hydrix disk space goes (host and tier stores, views,
      caches, each VM and its generations), measured by the root service
      hydrix-storage-usage hourly and on REFRESH. WIFI shows the router's
      networks and each VM network's exit node: on or off, or another node.
      The dualbar keeps the monobar's modules: host on top, the focused VM
      bottom left, network bottom right; its CPROC/RPROC pills and their
      poller are gone.
    '';
  }
  {
    id = "2026-12-30-audio-outputs";
    date = "2026-12-30";
    level = "info";
    title = "audio outputs";
    body = ''
      The audio CLI lists its switchable outputs, one per line as
      kind<TAB>label<TAB>active, for the bar's VOL menu. A custom
      hydrix.audio.cli without it still works: the menu offers speakers,
      headphones and Bluetooth instead.
    '';
  }
  {
    id = "2026-12-30-router-wifiup";
    date = "2026-12-30";
    level = "info";
    title = "Switch WiFi networks from the bar";
    body = ''
      A click on a network in the WIFI menu moves the router onto it, for
      networks the router already knows (no password asked). It needs the
      new router: shard -bR router. An older router answers that it does not
      know the command, shown as a notification.
    '';
  }
  {
    id = "2026-12-30-installer-wifi-ram";
    date = "2026-12-30";
    level = "info";
    title = "Remote WiFi installs keep the WiFi password off the old disk";
    body = ''
      hydrix-install remote over WiFi used to stage the WiFi password in
      /tmp and in the kexec initrd on the disk of the OS being replaced. A
      dual-boot install keeps that disk, so the password stayed on it. Both
      now live in RAM only (/run and a private tmpfs); a target whose /run
      is not in RAM is refused (plug in Ethernet). If you did a WiFi
      dual-boot install over another OS, change that network's password.
    '';
  }
  {
    id = "2026-12-30-audio-hdmi-usb";
    date = "2026-12-30";
    level = "info";
    title = "Audio to HDMI, DisplayPort and USB devices";
    body = ''
      `hydrix audio hdmi` sends sound to a display on HDMI or DisplayPort
      (USB-C included), and `hydrix audio usb` to a USB audio device such as
      a headset, dock or conference speakerphone. Both show up in the bar's
      VOL menu while connected, and the pill reads HDMI or USB. A custom
      hydrix.audio.cli may add the same two verbs and the "AUD HDMI" and
      "AUD USB" outputs.
    '';
  }
  {
    id = "2026-12-30-installer-secrets-fatal";
    date = "2026-12-30";
    level = "info";
    title = "A fresh install stops when its secrets cannot be saved";
    body = ''
      hydrix-install used to carry on with only a warning when the sops master
      key, the WiFi network or the password hash could not be saved, and the
      machine booted with an empty secrets/ and a router without WiFi. It now
      asks for the master key passphrase up to three times, stops with the
      error otherwise, and checks secrets/ before and after installing.
    '';
  }
  {
    id = "2026-12-30-installer-router-firstboot";
    date = "2026-12-30";
    level = "info";
    title = "A fresh install boots on the regular router";
    body = ''
      hydrix-install now builds the router on its store tier during the
      install, and the first boot puts that build in place before any VM
      starts, so the router comes up with the saved WiFi networks.
      router-stable is only the fallback for a router that has no build or
      does not start; it still carries no secrets.
    '';
  }
  {
    id = "2026-12-30-offline-flake-sources";
    date = "2026-12-30";
    level = "info";
    title = "Offline builds fetch missing flake sources first";
    body = ''
      With the host isolated, shard -b now checks that every locked flake
      input is in the store and fetches any that are missing through the
      supply VM before it evaluates, instead of failing on a download
      after minutes of retries. hydrix-install also puts every locked input
      in the store before seeding the target, so a fresh install evaluates
      offline from the start. Mod+D on the workspace of a VM that is not
      built yet says so and names the shard -b command.
    '';
  }
  {
    id = "2026-12-30-lockscreen-blocks-outward";
    date = "2026-12-30";
    level = "info";
    title = "Lockscreen VMS and NETWORK blocks sit further out";
    body = ''
      The VMS and NETWORK blocks moved from 25% to 31% left and right of the
      screen center, so the date no longer runs into them on 1920 wide
      screens. Their position is a default now:
      hydrix.hyprland.hyprlockBlocks.vms.x (and net.x) moves them.
    '';
  }
  {
    id = "2026-12-31-installer-gh-login-ram";
    date = "2026-12-31";
    level = "info";
    title = "The installer's GitHub login no longer stays behind";
    body = ''
      Cloning an existing config with the GitHub CLI option, hydrix-install
      keeps its own gh login in a RAM-only directory and removes it after
      the clone, so the host keeps holding no GitHub credential. An earlier
      gh login of yours is used and left alone. GitHub still knows the
      token: revoke it under Settings, Applications, GitHub CLI.
    '';
  }
  {
    id = "2026-12-31-installer-secrets-ram";
    date = "2026-12-31";
    level = "action";
    title = "The installer keeps keys and passwords in RAM only";
    body = ''
      hydrix-install wrote the unlocked sops master key, the LUKS password,
      the git deploy key and its SSH keys to temporary files in /tmp, and
      hydrix-sops-setup did the same for the master key. On a
      host where /tmp is a disk, deleting them afterwards does not reliably
      erase them. They now go to a RAM-only directory, and the installer
      stops if it cannot get one. If you ever ran hydrix-install from a
      machine whose /tmp is on disk (findmnt -T /tmp) and unlocked your
      master key there, treat that key as exposed and rotate it.
    '';
  }
  {
    id = "2026-12-31-installer-ship-own-config";
    date = "2026-12-31";
    level = "info";
    title = "Enrol a machine from this one's hydrix-config, no GitHub login";
    body = ''
      Run hydrix-install on a machine that already has ~/hydrix-config and
      the first choice is to ship that config to the new machine: its
      committed state, unpushed commits included, through git, so ignored
      files stay behind. Uncommitted changes are listed and not shipped.
      A config whose flake.nix uses a local path: Hydrix is asked to follow
      stable or main on the new machine, or to keep a copy of the local one.
    '';
  }
  {
    id = "2026-12-31-installer-add-saved-wifi";
    date = "2026-12-31";
    level = "info";
    title = "Adding a machine reuses saved WiFi and can update the Hydrix pin";
    body = ''
      Adding a machine to a config with secrets/wifi.yaml no longer asks
      for a WiFi network: the saved ones go to its router. When the config
      fails to evaluate against the Hydrix its flake.lock pins (an option
      the config sets is newer than that pin), the installer offers to
      update only the hydrix input and try again.
    '';
  }
  {
    id = "2026-12-31-hydrix-package-removed";
    date = "2026-12-31";
    level = "action";
    title = "hydrix package is removed";
    body = ''
      The in-VM packaging workflow is gone: hydrix package (new, build, fix,
      stage, pull, ...), the VM staging server on vsock 14502, the bar's
      SYNC, DEV and STG pills, the packageSource meta.nix field and the
      hydrix.package options. Remove packageSource and any hydrix.package.*
      setting, or evaluation fails. Hand-written files in
      profiles/<name>/packages/ still build. A source pinned inside the
      config (builtins.fetchTree, builtins.getFlake) is no longer rooted or
      fetched offline: Nix cannot evaluate one from the store on an isolated
      host. Make every such source a flake input of your config, which the
      lock pins and the supply VM fetches; the template's pentest profile
      now does this for burpsuite-nix (flake.nix input, extraInputs).
    '';
  }
  {
    id = "2026-12-31-store-cache-vanished-paths";
    date = "2026-12-31";
    level = "info";
    title = "A VM's store cache forgets paths the shared store dropped";
    body = ''
      With storeCache = "persistent", a profile VM could keep listing a
      path that a newer view of the shared store no longer has, while
      paths built in the VM still needed it, and builds there failed on
      the missing files. Each boot now forgets every such path together
      with what refers to it, so Nix fetches or builds them again. If
      that cleanup fails, the console says so and the next boot empties
      the cache. Rebuild and restart the VM to get it.
    '';
  }
  {
    id = "2026-12-31-alacritty-hints-regex";
    date = "2026-12-31";
    level = "info";
    title = "Alacritty jump and copy hints work again";
    body = ''
      home-manager no longer halves backslashes in alacritty.toml, so the
      hint regexes Hydrix doubled for it matched nothing: vi mode S and
      Shift+S, and Ctrl+Shift+L/P/I/U/O. They are written as they are now.
    '';
  }
  {
    id = "2027-01-01-git-pull-upstream-chattr";
    date = "2027-01-01";
    level = "info";
    title = "shard git pull on an installed config, and generation protection";
    body = ''
      A config the installer shipped had origin but no upstream branch, so
      shard git pull stopped with "There is no tracking information". The
      installer now sets it, and shard git pull sets it itself on a branch
      without one. Protecting a booted VM generation no longer fails with
      "chattr: command not found" on machines without e2fsprogs installed.
    '';
  }
  {
    id = "2027-01-01-encrypted-home-mkfs-burp-entrypoint";
    date = "2027-01-01";
    level = "action";
    title = "Encrypted home setup, and Burp extensions on an isolated host";
    body = ''
      Setting up an encrypted VM home on a machine without e2fsprogs
      installed skipped the filesystem ("sudo: mkfs.ext4: command not
      found") and still reported the volume ready. shard now calls
      cryptsetup, fallocate and mkfs.ext4 from the store, and removes the
      container when a step fails. If you saw that error, the home.luks in
      /var/lib/microvms/<vm>/ has no filesystem: with the VM stopped,
      delete it and build the VM again.

      burpsuite-nix reads each extension's BappManifest.bmf while
      evaluating, which fails on an isolated host that has not built the
      extension yet. The pentest template now sets entrypoint on its
      example extensions; set it on yours too (the EntryPoint line of the
      manifest). shard names this case instead of blaming a fetchTree.
    '';
  }
  {
    id = "2027-01-01-no-channels";
    date = "2027-01-01";
    level = "info";
    title = "Nix channels off by default";
    body = ''
      nix.channel.enable now defaults to false on the host and in VMs, so
      nix-shell -p no longer warns that
      /nix/var/nix/profiles/per-user/root/channels does not exist.
      <nixpkgs> still resolves to your system's nixpkgs through the flake
      registry. To use nix-channel anyway, set nix.channel.enable = true.
    '';
  }
  {
    id = "2027-01-01-breakglass-kernel-version";
    date = "2027-01-01";
    level = "info";
    title = "Break-glass entry names its kernel";
    body = ''
      The installer labelled the break-glass boot entry "Linux unknown".
      The installer and hydrix-breakglass update now read the kernel
      version from the break-glass system itself, with the kernel's
      package name as a fallback. An existing entry gets the right label
      at its next hydrix-breakglass update.
    '';
  }
  {
    id = "2027-01-01-fish-abbr-hydrix-only";
    date = "2027-01-01";
    level = "info";
    title = "fish: h is hydrix, hyd is gone";
    body = ''
      Hydrix's default fish abbreviations now cover only nix and Hydrix's
      own commands: h expands to hydrix, and hyd (cd into the config and
      git status) is no longer a default. To keep it, add it to
      programs.fish.shellAbbrs in your config.
    '';
  }
  {
    id = "2027-01-01-sparse-encrypted-homes";
    date = "2027-01-01";
    level = "info";
    title = "Encrypted VM homes take only the space they use";
    body = ''
      shard encrypt-setup (and shard build, when it sets up an encrypted
      home) created home.luks at its full declared size. The file is now
      sparse: it grows as the VM writes, up to that size, and shard warns
      when the host has less free space than the size. Space freed inside
      the VM is not handed back to the host.

      An existing container can give back the space it never used: punch
      its unwritten extents (they read as zeros before and after, so no
      data changes). fallocate --dig-holes skips them. With the VM stopped:
        f=/var/lib/microvms/<vm>/home.luks
        sudo filefrag -v -b4096 "$f" | awk -F: '/unwritten/ {
          split($2, a, "[. ]+"); print "-o", a[2] * 4096, "-l", ($4 + 0) * 4096 }' \
          | xargs -L1 sudo fallocate -p "$f"
    '';
  }
  {
    id = "2027-01-01-dual-boot-prior-nixos";
    date = "2027-01-01";
    level = "info";
    title = "Dual-boot installs find an earlier NixOS on its own partition";
    body = ''
      A dual-boot install keeps a boot entry for an earlier NixOS whose
      kernels are not on the EFI partition. It missed every such install:
      it followed the old system's /nix/store links into the installer's
      own store, and with /nix in its own btrfs subvolume (Hydrix's @nix)
      it never saw /nix at all. The old install is now read where it
      lies, LUKS or not, and its entry boots with its own kernel
      parameters.
    '';
  }
  {
    id = "2027-01-02-live-switch-keeps-terminals";
    date = "2027-01-02";
    level = "info";
    title = "A live VM switch keeps open terminals and apps";
    body = ''
      shard -w and shard -r restarted the VM's resident alacritty and its
      app launcher when an update changed them, closing every terminal
      and app in the VM. Both now keep running. Terminals and apps opened
      after the switch use the new system; the alacritty process itself
      is updated at the next shard -R.
    '';
  }
  {
    id = "2027-01-02-github-host-keys-pinned";
    date = "2027-01-02";
    level = "info";
    title = "GitHub's SSH host keys are pinned";
    body = ''
      The git VM accepted whatever key github.com presented on each start,
      and profile VMs added theirs with ssh-keyscan at boot, so someone
      on the path could pose as GitHub. Both now carry GitHub's published
      host keys; the git VM refuses any other key. Rebuild the git VM
      (shard -b git) and the profile VMs.
    '';
  }
  {
    id = "2027-01-02-tap-down-after-stop";
    date = "2027-01-02";
    level = "info";
    title = "A VM's network units no longer fail when it stops";
    body = ''
      Each clean stop of a VM left microvm-tap-interfaces@ (and the
      macvtap unit) failed and its interfaces in place, so systemctl
      --failed listed the git VM after every shard git command. They now
      stop cleanly and remove the interfaces.
    '';
  }
]
