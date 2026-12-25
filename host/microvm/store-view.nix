# A VM on the host store reads only its own closure: before each start (whoever starts it:
# shard, the boot autostart, router-stable's fallback), hydrix-store-view@<vm> copies the
# closure of its runner into /var/lib/hydrix/stores/views/<vm>/nix/store and drops what the
# closure no longer needs (scripts/lib/tier-view.py --copy; reflinks on btrfs, plain copies
# elsewhere, so the first start copies it all and later ones only what changed). The VM
# shares that view as its store (hydrix.microvm.hostStoreView, vm/microvm/store.nix).
#
# It does nothing for a VM whose store share is something else: the whole host store (the
# host builder), a tier store view (storeTier in the registry: shard keeps those from the tier
# store), a store disk (hostroute) or a tier builder's own view (shard builder_view_sync).
{
  config,
  lib,
  pkgs,
  ...
}: let
  sync = pkgs.writeShellScript "hydrix-store-view" ''
    set -euo pipefail
    vm="$1"
    dir="/var/lib/microvms/$vm"
    view="/var/lib/hydrix/stores/views/$vm/nix/store"
    src="$dir/current/share/microvm/virtiofs/nix-store/source"
    [[ -f "$src" && "$(cat "$src")" == "$view" ]] || exit 0
    tier=$(jq -r --arg v "$vm" \
      'to_entries[] | select(.value.vmName == $v) | .value.storeTier // empty' \
      /etc/hydrix/vm-registry.json 2>/dev/null | head -1)
    [[ -z "$tier" ]] || exit 0
    runner=$(readlink -f "$dir/current")
    list=$(mktemp)
    trap 'rm -f "$list"' EXIT
    nix-store -qR "$runner" > "$list"
    mkdir -p "$(dirname "$view")"
    python3 ${../../scripts/lib/tier-view.py} --copy "$list" "$view" exact
  '';
in {
  config = lib.mkIf config.hydrix.microvmHost.enable {
    systemd.services."hydrix-store-view@" = {
      description = "Store view of microVM %i (its closure only)";
      before = ["microvm-virtiofsd@%i.service" "microvm@%i.service"];
      after = ["local-fs.target"];
      partOf = ["microvm@%i.service"];
      restartIfChanged = false;
      path = [config.nix.package pkgs.jq pkgs.python3 pkgs.coreutils];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${sync} %i";
        # The first start of a VM copies its whole closure.
        TimeoutStartSec = "30min";
      };
    };
    systemd.services."microvm-virtiofsd@" = {
      requires = ["hydrix-store-view@%i.service"];
      after = ["hydrix-store-view@%i.service"];
    };
  };
}
