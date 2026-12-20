# Hydrix news: user-visible changes, newest last. `rebuild` lists unread entries after a
# switch; `hydrix-news` shows them in full (host/news.nix).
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
]
