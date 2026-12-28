# Every system: the host, profile and task VMs, every infra VM, routers, supply VMs and
# break-glass (Hydrix DOCUMENTATION.md, "Layers"). Only what is right everywhere.
#
# Layers set values with lib.mkDefault; machines/<serial>.nix and profiles/<name>/ override
# them with a plain assignment. Filled in by the installer.
{lib, ...}: {
  time.timeZone = lib.mkDefault "@TIMEZONE@";
  i18n.defaultLocale = lib.mkDefault "@LOCALE@";
  i18n.extraLocaleSettings = lib.mkDefault {LC_TIME = "@LOCALE@";};
  console.keyMap = lib.mkDefault "@CONSOLE_KEYMAP@";
  services.xserver.xkb.layout = lib.mkDefault "@XKB_LAYOUT@";
  services.xserver.xkb.variant = lib.mkDefault "@XKB_VARIANT@";

  # The same layout in Hyprland. A custom keymap (e.g. CapsLock as Ctrl) goes in
  # hydrix.graphical.keyboard.xkbFile or xkbOptions.
  hydrix.graphical.keyboard.layout = lib.mkDefault "@XKB_LAYOUT@";
  hydrix.graphical.keyboard.variant = lib.mkDefault "@XKB_VARIANT@";
}
