# Dev Profile Packages
#
# Development toolkit - languages, build tools, devops.
# Core VM packages are in modules/vm-packages.nix.
#
{ config, lib, pkgs, ... }:

{
  environment.systemPackages = with pkgs; [
    # Version control & Nix authoring
    git
    gh
    nix-prefetch
    nix-prefetch-github

    # Languages
    python3
    nodejs
    go
    rustc
    cargo

    # Build tools
    gnumake
    cmake
    gcc
    clang

    # Container tools
    docker-compose

    # DevOps/Automation
    ansible

    # Terminal utilities
    tmux
    fzf
    ripgrep
    fd
    jq
    yq

    # Network tools
    curl
    wget

    # Crypto/SSL
    openssl
  ];
}
