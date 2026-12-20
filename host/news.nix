# Hydrix news (../news.nix) on the host: /etc/hydrix/news.json and `hydrix-news`. Read ids are
# kept per user in ~/.local/state/hydrix/news-read; `rebuild` prints the unread titles.
{
  config,
  lib,
  pkgs,
  ...
}: let
  entries = import ../news.nix;
  ids = map (e: e.id) entries;
  duplicates = lib.unique (builtins.filter (id: lib.count (i: i == id) ids > 1) ids);
  badLevels = builtins.filter (e: !(builtins.elem e.level ["info" "action"])) entries;

  news = pkgs.writeShellApplication {
    name = "hydrix-news";
    runtimeInputs = [pkgs.jq pkgs.coreutils];
    text = ''
      news=/etc/hydrix/news.json
      state="''${XDG_STATE_HOME:-$HOME/.local/state}/hydrix/news-read"
      mkdir -p "$(dirname "$state")"
      touch "$state"

      unread() {
        jq -c --rawfile read "$state" \
          '($read | split("\n")) as $r | .[] | select(.id as $i | $r | any(. == $i) | not)' "$news"
      }
      show() {
        jq -r '"\(.date)  [\(.level)]  \(.title)\n\n\(.body)"'
      }

      case "''${1:-}" in
        "")
          if [ -z "$(unread)" ]; then
            echo "No unread Hydrix news (hydrix-news --all shows every entry)."
            exit 0
          fi
          unread | show
          unread | jq -r .id >> "$state"
          ;;
        --all) jq -c '.[]' "$news" | show ;;
        --summary)
          n=$(unread | wc -l)
          [ "$n" -eq 0 ] && exit 0
          printf '\nHydrix news: %s unread (hydrix-news to read)\n' "$n"
          unread | jq -r '"  [\(.level)] \(.title)"'
          ;;
        --mark-read) unread | jq -r .id >> "$state" ;;
        *)
          echo "usage: hydrix-news [--all | --summary | --mark-read]" >&2
          exit 2
          ;;
      esac
    '';
  };
in {
  config = lib.mkIf config.hydrix.isHost {
    assertions = [
      {
        assertion = duplicates == [];
        message = "Hydrix news.nix: duplicate ids ${lib.concatStringsSep ", " duplicates}";
      }
      {
        assertion = badLevels == [];
        message = "Hydrix news.nix: level must be info or action (${lib.concatMapStringsSep ", " (e: e.id) badLevels})";
      }
    ];
    environment.etc."hydrix/news.json".text = builtins.toJSON entries;
    environment.systemPackages = [news];
  };
}
