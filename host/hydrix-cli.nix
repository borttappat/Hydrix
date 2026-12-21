# `hydrix`: commands about the config itself. `hydrix diff` lists the hydrix.* options the
# config's files set, against what each would be without that file (../lib/config-diff.nix);
# `hydrix news` is hydrix-news. Evaluation only: nothing is built or switched.
{
  config,
  lib,
  pkgs,
  ...
}: let
  hydrix = pkgs.writeShellApplication {
    name = "hydrix";
    runtimeInputs = [pkgs.jq pkgs.coreutils pkgs.gnugrep];
    text = ''
      usage() {
        cat <<'EOF'
      usage: hydrix <command>

        diff [target] [options]   hydrix.* options your config sets, against the value
                                  each would have without that file
            target                host (default), a VM (browsing, router, ...) or a
                                  nixosConfigurations name
            -r, --redundant       only settings equal to that value (safe to delete)
            -f, --file <path>     only settings from files under <path> (modules/fish.nix)
            --json                raw JSON
        news [--all]              Hydrix news (hydrix-news)
      EOF
      }

      flake_dir() {
        if [ -n "''${HYDRIX_FLAKE_DIR:-}" ] && [ -f "$HYDRIX_FLAKE_DIR/flake.nix" ]; then
          echo "$HYDRIX_FLAKE_DIR"
        elif [ -f "$HOME/hydrix-config/flake.nix" ]; then
          echo "$HOME/hydrix-config"
        else
          echo "hydrix: no config found (HYDRIX_FLAKE_DIR, ~/hydrix-config)" >&2
          exit 1
        fi
      }

      resolve_target() {
        local t="$1" name=""
        if [ "$t" = host ]; then
          name=$(jq -r '.machineName // empty' /etc/hydrix/host-config.json 2>/dev/null || true)
          if [ -z "$name" ]; then
            echo "hydrix: unknown machine name; pass the nixosConfigurations name" >&2
            exit 1
          fi
        elif [ -f /etc/hydrix/vm-registry.json ]; then
          name=$(jq -r --arg k "$t" '.[$k].vmName // empty' /etc/hydrix/vm-registry.json)
        fi
        echo "''${name:-$t}"
      }

      # nix eval's stderr without the dirty-tree and Boehm GC notices.
      quiet() {
        "$@" 2> >(grep -v -e "^warning: Git tree .* is dirty" -e "^GC Warning" -e "May lead to memory leak" >&2)
      }

      cmd_diff() {
        local target=host mode=all file="" json=0
        while [ $# -gt 0 ]; do
          case "$1" in
            -r|--redundant) mode=redundant ;;
            -f|--file) file="''${2:?--file needs a path}"; shift ;;
            --json) json=1 ;;
            -h|--help) usage; exit 0 ;;
            -*) echo "hydrix diff: unknown option $1" >&2; exit 2 ;;
            *) target="$1" ;;
          esac
          shift
        done

        local dir name root expr data
        dir=$(flake_dir)
        name=$(resolve_target "$target")
        root=$(quiet nix flake metadata --json --no-write-lock-file "$dir" | jq -r .path)
        expr=$(cat ${../lib/config-diff.nix})
        echo "Evaluating $name (no build)..." >&2
        data=$(quiet nix eval --json --no-write-lock-file \
          "$dir#nixosConfigurations.\"$name\"" \
          --apply "($expr) \"$root\"")

        data=$(jq --arg f "$file" --arg m "$mode" '
          map(select(($f == "") or (.file | startswith($f))))
          | map(select(($m == "all") or (.status == "redundant")))' <<<"$data")

        if [ "$json" = 1 ]; then
          echo "$data"
          return
        fi

        jq -r '
          def short: tojson | if length > 70 then .[0:67] + "..." else . end;
          def detail:
            if .status == "redundant" then "= \(.value | short)"
            elif .status == "unknown" then "  \(.value | short)  (no default)"
            elif has("added") and (.added + .removed | length) == 0 then
              "  same items, different order or count"
            elif has("added") then
              "  " + ([(.added[] | "+\(tojson)"), (.removed[] | "-\(tojson)")] | join(" ") | if length > 70 then .[0:67] + "..." else . end)
            else "  \(.value | short)  (otherwise \(.default | short))"
            end;
          group_by(.file)[]
          | "\n\(.[0].file)", (.[] | "  \(.option)\n    \(detail)")' <<<"$data"

        jq -r '
          "\n\(length) settings, \(map(select(.status == "redundant")) | length) redundant (= : equal to the value without them, safe to delete)"' <<<"$data"
      }

      case "''${1:-}" in
        diff) shift; cmd_diff "$@" ;;
        news) shift; exec hydrix-news "$@" ;;
        ""|-h|--help|help) usage ;;
        *) echo "hydrix: unknown command $1" >&2; usage >&2; exit 2 ;;
      esac
    '';
  };
in {
  config = lib.mkIf config.hydrix.isHost {
    environment.systemPackages = [hydrix];
  };
}
