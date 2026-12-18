# Common Configuration - Shared across all machines
#
# Settings here apply to ALL machines via lib.mkDefault.
# Machine-specific overrides in machines/<serial>.nix use plain assignment,
# which automatically takes priority without needing lib.mkForce.
#
# Populated automatically by the installer. Edit here to change all machines at once.

{ config, lib, pkgs, ... }:

{
  hydrix = {
    # ─── Window manager stack (host only; microVMs forward apps via waypipe) ─
    # Start hyprland: hyprland-launch
    hyprland.enable = lib.mkIf config.hydrix.isHost (lib.mkDefault true);
  };

  # ─── Locale and timezone ─────────────────────────────────────────────
  # Populated automatically by the installer from your current system.
  # Change here to apply to all machines (and VMs) at once.
  time.timeZone                    = lib.mkDefault "@TIMEZONE@";
  i18n.defaultLocale               = lib.mkDefault "@LOCALE@";
  i18n.extraLocaleSettings         = lib.mkDefault { LC_TIME = "@LOCALE@"; };
  console.keyMap                   = lib.mkDefault "@CONSOLE_KEYMAP@";
  services.xserver.xkb.layout     = lib.mkDefault "@XKB_LAYOUT@";
  services.xserver.xkb.variant    = lib.mkDefault "@XKB_VARIANT@";

  # Wire the same keyboard layout into Hyprland.
  # Overriding hydrix.graphical.keyboard.xkbFile in machines/<serial>.nix takes
  # precedence and is used for custom keymaps (e.g. CapsLock → Ctrl).
  hydrix.graphical.keyboard.layout  = lib.mkDefault "@XKB_LAYOUT@";
  hydrix.graphical.keyboard.variant = lib.mkDefault "@XKB_VARIANT@";

  # ─── Passwordless sudo (host only, optional) ─────────────────────────
  # Always guard with `lib.mkIf config.hydrix.isHost` so VMs keep their
  # hydrix.vm.sudoPasswordFromHost prompt (otherwise NOPASSWD reaches VMs).
  # security.sudo.extraRules = lib.mkIf config.hydrix.isHost [
  #   {
  #     users = [ config.hydrix.username ];
  #     commands = [ { command = "ALL"; options = [ "NOPASSWD" ]; } ];
  #   }
  # ];

  # ─── Panel opacity (host and VMs) ────────────────────────────────────
  # Background opacity for alacritty, bar, launcher, dashboard, notifications; layer blur
  # follows it. Here rather than modules/graphical.nix so VM terminals get the
  # host's value; a machine-level override reaches the host only.
  # hydrix.graphical.ui.opacity.overlay          = lib.mkDefault 0.85;
  # hydrix.graphical.ui.opacity.overlayOverrides = lib.mkDefault { };  # e.g. { alacritty = 0.95; }

  # ─── Editor, pager, and HiDPI defaults ───────────────────────────────
  # 1.0 = no scaling (1080p/standard). For HiDPI: try GDK_SCALE = "1.5" + XCURSOR_SIZE = "32".
  # Override per-machine in machines/<serial>.nix to set different values per display.
  environment.variables = {
    BAT_THEME       = "ansi";
    EDITOR          = "vim";
    VISUAL          = "vim";
    GDK_SCALE       = "1.0";
    GDK_DPI_SCALE   = "1.0";
    QT_SCALE_FACTOR = "1.0";
    XCURSOR_SIZE    = "24";
  };

  # ─── VM color inheritance ────────────────────────────────────────────
  # hydrix.colorschemeInheritance = "dynamic";  # DEFAULT: "dynamic"
  #   "full"     VMs use all host wal colors
  #   "dynamic"  VMs use host background + their own text colors
  #   "none"     VMs use their own colorscheme independently

  # ─── Extra walrgb theming hook ───────────────────────────────────────
  # Shell commands appended after core walrgb theming. Runs on every walrgb call.
  # Available variables: HEX_CODE (hex color, no #), WALLPAPER (path to wallpaper)
  # Full wal cache at ~/.cache/wal/colors.json for all 16 palette colors.
  # Example: RGB keyboard, Notion, custom scripts, etc.
  #
  # hydrix.graphical.walrgbExtraCommands = ''
  #   # Set OpenRGB device to wal primary color
  #   if command -v openrgb >/dev/null 2>&1; then
  #     openrgb --device 0 --mode static --color "$HEX_CODE" 2>/dev/null || true
  #   fi
  # '';

  # ─── Packages on every machine ──────────────────────────────────────
  # environment.systemPackages = with pkgs; [ git neovim ripgrep ];

  # ─── User groups on every machine ───────────────────────────────────
  # users.users.${config.hydrix.username}.extraGroups = [ "libvirtd" "kvm" ];

  # ─── Services on every machine ──────────────────────────────────────
  # services.tailscale.enable = true;
  # services.openssh.enable = true;
}
