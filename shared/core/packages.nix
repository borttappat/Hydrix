# Default packages (hydrix.packages.defaults.enable): the shell tools fish relies on, plus a
# host set and a lighter profile VM set. Lists merge, so a config's environment.systemPackages
# adds to these; turn the option off to start from nothing. Also EDITOR/VISUAL from
# hydrix.editor and bat in the terminal's (wal) colors.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hydrix;
  profileVM = !cfg.isHost && cfg.vmType != null;

  # fish, its prompt and the tools the shell setup uses, on the host and in VMs alike
  shell = with pkgs; [
    fish
    starship
    eza
    zoxide
    fzf
    ripgrep
    fd
    bat
    dust
    procs
    bottom
    jq
    unstable.alacritty
    tmux
  ];

  host = with pkgs; [
    vim
    nano
    python3
    # no yt-dlp: the host is offline unless `hostnet on`
    (mpv.override {youtubeSupport = false;})
    file
    tree
    htop
    curl
    git
    gh
    gnumake
    unstable.nix-output-monitor
    nh
    unzip
    p7zip
    killall
    pciutils
    usbutils
    lshw
    findutils
    inetutils
    udisks
    tealdeer
    coreutils
    gnugrep
    gnused
    gawk
    iproute2
    iptables
    nftables
    tcpdump
    netcat-gnu
    socat
    bind.dnsutils
    rsync
    gnutar
    gzip
    xz
    parted
    gptfdisk
    cryptsetup
    smartmontools
    gnupg
    age
    sops
    adwaita-icon-theme
    gsettings-desktop-schemas
  ];

  vm = with pkgs; [
    vim
    nano
    htop
    file
    tree
    coreutils
    findutils
    gnugrep
    gnused
    gawk
    busybox
    zathura
    mpv
    wget
    curl
    git
    gh
    unzip
    p7zip
    killall
    pciutils
    lshw
    nh
  ];
in {
  config = lib.mkIf cfg.packages.defaults.enable {
    environment.systemPackages =
      shell
      ++ lib.optionals cfg.isHost host
      ++ lib.optionals profileVM vm;

    environment.variables = {
      # Just above NixOS's own mkDefault "nano"; hydrix.editor is the setting to change.
      EDITOR = lib.mkOverride 999 cfg.editor;
      VISUAL = lib.mkDefault cfg.editor;
      BAT_THEME = lib.mkDefault "ansi";
    };

    programs.nix-index.enable = lib.mkIf cfg.isHost (lib.mkDefault true);

    # Doc outputs and info pages (python, qemu, pipewire, nix, ...); man pages stay.
    documentation.doc.enable = lib.mkIf cfg.isHost (lib.mkDefault false);
    documentation.info.enable = lib.mkIf cfg.isHost (lib.mkDefault false);
  };
}
