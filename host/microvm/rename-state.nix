# One-time move of host state from the VM names before 2026-12-28 (news 2026-12-28-vm-names):
# browsing (and the interim surfing) -> surf, builder -> supply, files -> transfer, gitsync -> git, hostroute -> gate,
# hostsync -> inbox, lurking -> tor, usb-sandbox -> usb. Runs at every activation and does nothing once no old
# name is left. A VM is moved only when it is stopped and its new directory does not exist yet;
# otherwise the step says what to do. Remove in the release after 2026-12-28.
{
  config,
  lib,
  pkgs,
  ...
}: let
  # Longest first, so builder-infra is not taken for builder plus a suffix.
  renames = [
    ["builder-infra" "supply-infra"]
    ["builder-profile" "supply-profile"]
    ["usb-sandbox" "usb"]
    ["builder" "supply"]
    ["browsing" "surf"]
    ["surfing" "surf"]
    ["files" "transfer"]
    ["gitsync" "git"]
    ["hostroute" "gate"]
    ["hostsync" "inbox"]
    ["lurking" "tor"]
  ];
  pairs = lib.concatMapStringsSep " " (p: "${lib.elemAt p 0}:${lib.elemAt p 1}") renames;
in {
  config = lib.mkIf config.hydrix.microvmHost.enable {
    system.activationScripts.hydrixRenameState = lib.stringAfter ["users" "specialfs"] ''
      (
        set -u
        PATH=${lib.makeBinPath [pkgs.coreutils pkgs.findutils pkgs.gnugrep]}:$PATH
        cd /var/lib/microvms 2>/dev/null || exit 0
        roots=/nix/var/nix/gcroots/microvm
        say() { echo "hydrix rename: $*" >&2; }
        new_name() {
          local vm=$1 p old new
          for p in ${pairs}; do
            old=''${p%%:*} new=''${p#*:}
            if [ "$vm" = "microvm-$old" ]; then echo "microvm-$new"; return; fi
            case "$vm" in "microvm-$old"-*) echo "microvm-$new-''${vm#microvm-$old-}"; return ;; esac
          done
        }
        names_old() { grep -qsF "/var/lib/microvms/$1/" "$2/current/bin/microvm-run"; }
        for dir in microvm-*; do
          # An old name linked to its new directory lets a VM still on its old image boot (its
          # runner names the old path). The link goes once the VM runs an image built since.
          if [ -L "$dir" ]; then
            [ -n "$(new_name "$dir")" ] || continue
            names_old "$dir" "$(readlink "$dir")" || { rm -f "/var/lib/microvms/''${dir:?}" && say "removed link $dir"; }
            continue
          fi
          [ -d "$dir" ] || continue
          to=$(new_name "$dir")
          [ -n "$to" ] || continue
          if ${pkgs.systemd}/bin/systemctl is-active --quiet "microvm@$dir.service" 2>/dev/null; then
            say "$dir is running: stop it (shard -S), then rebuild again to move it to $to"
            continue
          fi
          if [ -e "$to" ]; then
            if [ -z "$(find "$dir" -maxdepth 1 -type f \( -name '*.img' -o -name '*.qcow2' -o -name '*.luks' \) -print -quit)" ]; then
              rm -rf "/var/lib/microvms/''${dir:?}" && rm -f "/nix/var/nix/gcroots/microvm/''${dir:?}" \
                && say "removed $dir: $to exists and $dir held no volumes"
            else
              say "$dir and $to both exist and $dir holds volumes: $to is kept, $dir left for you to check"
            fi
            continue
          fi
          mv "$dir" "$to" && say "moved $dir to $to"
          [ -e "$to/builder-cache.img" ] && [ ! -e "$to/supply-cache.img" ] && mv "$to/builder-cache.img" "$to/supply-cache.img"
          [ -d "/var/lib/hydrix/stores/views/$dir" ] && [ ! -e "/var/lib/hydrix/stores/views/$to" ] \
            && mv "/var/lib/hydrix/stores/views/$dir" "/var/lib/hydrix/stores/views/$to"
          [ -d ".backups/$dir" ] && [ ! -e ".backups/$to" ] && mv ".backups/$dir" ".backups/$to"
          # Generation roots point into the VM directory (shard: gen-<vm>-<N> -> generations/<N>/host).
          for r in "$roots/gen-$dir-"*; do
            [ -L "$r" ] || continue
            n=''${r##*/gen-$dir-}
            ln -sfn "/var/lib/microvms/$to/generations/$n/host" "$roots/gen-$to-$n" && rm -f "$r"
          done
          rm -f "$roots/$dir" "$roots/booted-$dir" "$roots/tier-host-$dir"
          for t in /var/lib/hydrix/stores/*/nix/var/nix/gcroots/hydrix; do
            [ -d "$t" ] || continue
            for r in "$t/$dir" "$t/$dir-gen"*; do
              [ -L "$r" ] || continue
              ln -sfn "$(readlink "$r")" "$t/$to''${r##*/$dir}"
              rm -f "$r"
            done
          done
        done
        # Link each old name a VM's current image still uses (see above).
        for p in ${pairs}; do
          for d in "microvm-''${p#*:}" "microvm-''${p#*:}"-*; do
            [ -d "$d" ] && [ ! -L "$d" ] || continue
            old="microvm-''${p%%:*}''${d#microvm-''${p#*:}}"
            [ -e "$old" ] || [ -L "$old" ] || ! names_old "$old" "$d" || { ln -s "$d" "/var/lib/microvms/$old" && say "linked $old to $d until $d is rebuilt"; }
          done
        done
        # Roots tmpfiles kept for the old names point at directories that are gone now.
        for p in ${pairs}; do
          for r in "/nix/var/nix/gcroots/microvm/booted-microvm-''${p%%:*}"* "/nix/var/nix/gcroots/microvm/tier-host-microvm-''${p%%:*}"*; do
            [ -L "$r" ] && [ ! -e "$r" ] && rm -f "$r"
          done
          for r in "/nix/var/nix/gcroots/microvm/gen-microvm-''${p%%:*}"*; do
            [ -L "$r" ] || continue
            vm=''${r#*/gen-} vm=''${vm%-*}
            [ -n "$(new_name "$vm")" ] && rm -f "$r" && say "removed root ''${r##*/}: $vm is $(new_name "$vm") now"
          done
        done
        # A generation of a renamed VM without its root: recreate it, so GC keeps it.
        for p in ${pairs}; do
          for g in /var/lib/microvms/microvm-''${p#*:}/generations/* /var/lib/microvms/microvm-''${p#*:}-*/generations/*; do
            [ -e "$g/host" ] || continue
            vm=''${g#/var/lib/microvms/} vm=''${vm%%/*} n=''${g##*/}
            [ -L "/var/lib/microvms/$vm" ] && continue
            [ -L "$roots/gen-$vm-$n" ] || { ln -sfn "$g/host" "$roots/gen-$vm-$n" && say "restored root gen-$vm-$n"; }
          done
        done
      ) || true
    '';
  };
}
