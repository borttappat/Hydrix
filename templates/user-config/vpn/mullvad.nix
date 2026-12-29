# Exit nodes (Mullvad or any WireGuard provider)
#
# The router holds a pool of WireGuard exit nodes and routes each VM network
# through any of them, fail closed. Only the boot routes live here: the confs
# hold private keys, so they never enter the Nix store (every VM sharing the
# host store could read it). They live in secrets/exit-nodes.yaml (sops), one
# key per node, and reach the router at boot.
#
# SETUP:
#   1. https://mullvad.net -> Account -> WireGuard configuration: download a
#      conf per server you want, into $XDG_RUNTIME_DIR (RAM), not the repo
#   2. hydrix vpn import $XDG_RUNTIME_DIR/confs
#        (se-sto-wg-001.conf becomes node se-sto-001; offers to shred the files)
#   3. hydrix vpn list
#   4. Boot routes below, and enable = true
#   5. In machines/<serial>.nix:
#        hydrix.secrets.exitNodesFile = ../secrets/exit-nodes.yaml;
#        and "exit-nodes" in hydrix.microvmHost.byName.router.secrets
#   6. git add secrets/exit-nodes.yaml, rebuild, then shard -bR router
#
# Live, no rebuild (until the router restarts):
#   shard router vpn                       # every network's route, the nodes
#   shard router vpn surf se-sto-001       # surf through that node
#   shard router vpn surf on               # back to its boot route
#   shard router vpn surf direct           # bypass the VPN
#   shard router vpn surf blocked          # kill switch
#   shard router vpn test se-sto-001       # handshake and exit address only
#
# A node is up only while a network uses it. Networks without a boot route go
# direct; a boot route whose node is missing or fails keeps its network blocked.
# Table = off, IPv6 and DNS lines are stripped on the router at boot
# (hydrix.router.vpn.mullvad.processScript in infra/router/). A "# Server:" line
# names the node in the exit-nodes widget.
{
  enable = false;

  # network (your profile names: surf, pentest, comms, dev, tor) -> node
  assign = {
    # surf = "se-sto-001";
    # pentest = "ch-zrh-001";
  };
}
