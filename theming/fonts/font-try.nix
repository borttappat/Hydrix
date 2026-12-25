# `hydrix font try | list`: try a nixpkgs font without a rebuild. Fetches the package,
# lists its families and opens an Alacritty window in it through a private fontconfig
# (FONTCONFIG_FILE), so the system's fonts stay as they are; prints the settings to use it.
#
# On the host the package comes from the config's own system (evaluated offline) and,
# while the host is offline, is fetched through the builder VM (shard builder fetch <drv>).
# In a profile VM it comes from `nixpkgs`, which the VM's flake registry points at the
# nixpkgs it was built from, fetched over the VM's own network. The same nixpkgs either
# way, so a font tried in a VM is the package the config installs.
{
  config,
  lib,
  pkgs,
  ...
}: let
  isHost = config.hydrix.isHost or false;
  font = config.hydrix.graphical.font;

  script = pkgs.writeShellApplication {
    name = "hydrix-font";
    runtimeInputs = [pkgs.jq pkgs.coreutils pkgs.gnugrep pkgs.findutils pkgs.fontconfig pkgs.util-linux];
    text = ''
      host=${lib.boolToString isHost}

      quiet() {
        "$@" 2> >(grep -v -e "^warning: Git tree .* is dirty" -e "^GC Warning" -e "May lead to memory leak" >&2)
      }

      # Host: the config flake and this machine's nixosConfigurations name.
      flake_dir() {
        if [ -n "''${HYDRIX_FLAKE_DIR:-}" ] && [ -f "$HYDRIX_FLAKE_DIR/flake.nix" ]; then
          echo "$HYDRIX_FLAKE_DIR"
        elif [ -f "$HOME/hydrix-config/flake.nix" ]; then
          echo "$HOME/hydrix-config"
        else
          echo "hydrix font: no config found (HYDRIX_FLAKE_DIR, ~/hydrix-config)" >&2
          exit 1
        fi
      }
      machine() {
        local name
        name=$(jq -r '.machineName // empty' /etc/hydrix/host-config.json 2>/dev/null || true)
        [ -n "$name" ] || { echo "hydrix font: unknown machine name (/etc/hydrix/host-config.json)" >&2; exit 1; }
        echo "$name"
      }

      # Font packages by name (fonts, mono, code, nerd-fonts.*, ...), for completion and
      # suggestions; cached per nixpkgs.
      list_expr='
        p: let
          word = "(.*[-_])?(font|fonts|mono|code|plex|iosevka|sans|serif|ttf|otf|terminus|gohufont|spleen|monaspace|maple)([-_].*)?";
          top = builtins.filter (n: builtins.match word n != null) (builtins.attrNames p);
          nerd = map (n: "nerd-fonts." + n) (builtins.filter (n: n != "recurseForDerivations") (builtins.attrNames p.nerd-fonts));
        in builtins.concatStringsSep "\n" (top ++ nerd) + "\n"'

      cmd_list() {
        local dir key cache
        if $host; then
          dir=$(flake_dir)
          key=$(sha256sum "$dir/flake.lock" | cut -c1-16)
        else
          key=$(readlink -f /run/current-system | sha256sum | cut -c1-16)
        fi
        cache="''${XDG_CACHE_HOME:-$HOME/.cache}/hydrix/font-packages-$key"
        if [ ! -s "$cache" ]; then
          mkdir -p "$(dirname "$cache")"
          if $host; then
            quiet nix eval --offline --no-write-lock-file --raw "$dir#nixosConfigurations.$(machine).pkgs" \
              --apply "$list_expr" > "$cache.tmp"
          else
            nix eval --offline --raw "nixpkgs#legacyPackages.${pkgs.stdenv.hostPlatform.system}" \
              --apply "$list_expr" > "$cache.tmp"
          fi
          mv "$cache.tmp" "$cache"
        fi
        cat "$cache"
      }

      not_found() {
        local near
        echo "hydrix font try: no package $1 in this system's nixpkgs" >&2
        mapfile -t near < <(cmd_list 2>/dev/null | grep -i -F -- "''${1%%[-_.]*}" | head -n 8)
        if [ ''${#near[@]} -gt 0 ]; then
          echo "Did you mean:" >&2
          printf '  %s\n' "''${near[@]}" >&2
        else
          echo "hydrix font list shows the font packages; search.nixos.org has the rest" >&2
        fi
        exit 1
      }

      # The package's store path, fetched if needed.
      fetch_host() {
        local attr="$1" dir info drv out
        dir=$(flake_dir)
        info=$(quiet nix eval --offline --no-write-lock-file --json "$dir#nixosConfigurations.$(machine)" --apply \
          "c: let p = c.pkgs.lib.attrByPath (c.pkgs.lib.splitString \".\" \"$attr\") null c.pkgs; in
            if p == null || !(p ? drvPath) then null else p.drvPath") || exit 1
        [ "$info" != null ] || not_found "$attr"
        drv=$(jq -r . <<<"$info")
        if ! out=$(nix-store --realise "$drv" 2>/dev/null | head -n 1) || [ -z "$out" ]; then
          if command -v shard >/dev/null; then
            echo "Fetching $attr through the builder VM..." >&2
            shard builder fetch "$drv" >&2 || exit 1
          fi
          out=$(nix-store --realise "$drv" | head -n 1) || {
            echo "hydrix font try: could not fetch $attr (offline? hydrix isolate off, or the builder)" >&2
            exit 1
          }
        fi
        echo "$out"
      }
      fetch_vm() {
        local attr="$1" known
        known=$(nix eval --offline --json "nixpkgs#legacyPackages.${pkgs.stdenv.hostPlatform.system}" --apply \
          "p: let x = p.lib.attrByPath (p.lib.splitString \".\" \"$attr\") null p; in x != null && x ? drvPath") || exit 1
        [ "$known" = true ] || not_found "$attr"
        nix build --no-link --print-out-paths "nixpkgs#$attr" | head -n 1 || {
          echo "hydrix font try: could not fetch $attr (does this VM reach the network?)" >&2
          exit 1
        }
      }

      cmd_try() {
        local attr="" family="" size="" out tmp families
        while [ $# -gt 0 ]; do
          case "$1" in
            --size)
              [ $# -ge 2 ] || { echo "hydrix font try: --size takes a number" >&2; exit 2; }
              size="$2"
              shift 2
              ;;
            -*) echo "hydrix font try: unknown option $1" >&2; exit 2 ;;
            *) if [ -z "$attr" ]; then attr="$1"; else family="$1"; fi; shift ;;
          esac
        done
        if ! [[ "$attr" =~ ^[A-Za-z0-9_+-]+(\.[A-Za-z0-9_+-]+)*$ ]]; then
          echo "usage: hydrix font try <nixpkgs package> [family] [--size N]" >&2
          echo "  e.g. hydrix font try jetbrains-mono, hydrix font try nerd-fonts.fira-code" >&2
          exit 2
        fi
        if [ -n "$size" ] && ! [[ "$size" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
          echo "hydrix font try: --size takes a number" >&2
          exit 2
        fi
        # This system's font.size, as built.
        [ -n "$size" ] || size=${toString font.size}
        if $host; then out=$(fetch_host "$attr"); else out=$(fetch_vm "$attr"); fi
        mapfile -t families < <(find "$out" -type f \( -iname '*.ttf' -o -iname '*.otf' -o -iname '*.ttc' \
          -o -iname '*.pcf*' -o -iname '*.bdf' -o -iname '*.otb' \) -print0 \
          | xargs -0 -r fc-scan --format '%{family[0]}\n' | sort -u)
        if [ ''${#families[@]} -eq 0 ]; then
          echo "hydrix font try: $attr has no font files" >&2
          exit 1
        fi
        echo "Families in $attr:"
        printf '  %s\n' "''${families[@]}"
        [ -n "$family" ] || family="''${families[0]}"
        tmp=$(mktemp -d)
        cat > "$tmp/fonts.conf" <<CONF
      <?xml version="1.0"?>
      <!DOCTYPE fontconfig SYSTEM "fonts.dtd">
      <fontconfig>
        <include ignore_missing="yes">/etc/fonts/fonts.conf</include>
        <dir>$out</dir>
        <cachedir>$tmp/cache</cachedir>
      </fontconfig>
      CONF
        printf '%s\n' "$family, $size pt" "" "The quick brown fox jumps over the lazy dog" \
          "0O o 1lI| {}[]() <= >= != -> => ~ @ # % &" "" "exit or close the window when done" > "$tmp/sample"
        cat > "$tmp/show" <<'SH'
      cat "$1"
      exec "''${SHELL:-sh}"
      SH
        cat > "$tmp/run" <<'SH'
      alacritty --title "$2" -o "font.normal.family=\"$3\"" -o "font.size=$4" -e sh "$1/show" "$1/sample"
      rm -rf "$1"
      SH
        # The window gets the font through FONTCONFIG_FILE only; the system's fonts stay as they are.
        FONTCONFIG_FILE="$tmp/fonts.conf" setsid sh "$tmp/run" "$tmp" "hydrix font try: $family" "$family" "$size" \
          >/dev/null 2>&1 &
        cat <<EOF

      Opened a terminal in "$family" at $size pt. To use it, in your config
      (layers/common.nix for everything, profiles/<vm>/default.nix for one VM):

        hydrix.graphical.font = {
          family = "$family";
          package = pkgs.$attr;
          size = $size;
        };

      Every size follows font.size; then rebuild (and shard -r <vm> for VMs).
      EOF
      }

      case "''${1:-}" in
        try) shift; cmd_try "$@" ;;
        list) cmd_list ;;
        *) echo "usage: hydrix font try <nixpkgs package> [family] [--size N] | hydrix font list" >&2; exit 2 ;;
      esac
    '';
  };
in {
  options.hydrix.graphical.font.tryCommand = lib.mkOption {
    type = lib.types.package;
    internal = true;
    readOnly = true;
    default = script;
    description = "`hydrix font` (try, list), run by the host's and the VMs' hydrix command.";
  };

  config = lib.mkIf (config.hydrix.graphical.enable && !isHost) {
    hydrix.vmCli.commands.font = {
      run = "${script}/bin/hydrix-font";
      usage = ''
        font try <package> [family] [--size N]
                                   open a terminal in a nixpkgs font (no rebuild) and print
                                   the settings for your config
        font list                  font packages in this VM's nixpkgs
      '';
      completion = ''
        complete -c hydrix -n '__hydrix_at 1 font' -a try -d 'Open a terminal in a nixpkgs font'
        complete -c hydrix -n '__hydrix_at 1 font' -a list -d 'Font packages in nixpkgs'
        complete -c hydrix -n '__hydrix_at 2 font try' -a '(hydrix font list 2>/dev/null)' -d 'Font package'
        complete -c hydrix -n '__fish_seen_subcommand_from try' -l size -x -d 'Size in points'
      '';
    };
  };
}
