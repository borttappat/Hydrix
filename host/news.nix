# Hydrix news (../news.nix) on the host: /etc/hydrix/news.json and `hydrix news`. Read ids are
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
  # date is YYYY-MM-DD and starts the id (YYYY-MM-DD-slug)
  badDates = builtins.filter (e:
    builtins.match "[0-9]{4}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])" e.date
    == null
    || !(lib.hasPrefix "${e.date}-" e.id))
  entries;

  news = pkgs.writeShellApplication {
    name = "hydrix-news";
    runtimeInputs = [pkgs.jq pkgs.coreutils];
    text = ''
      news=/etc/hydrix/news.json
      state="''${XDG_STATE_HOME:-$HOME/.local/state}/hydrix/news-read"
      mkdir -p "$(dirname "$state")"
      touch "$state"

      # --since YYYY-MM-DD or Nd (the last N days) keeps entries dated that day or later.
      since=""
      args=()
      while [ $# -gt 0 ]; do
        case "$1" in
          --since)
            [ $# -ge 2 ] || { echo "hydrix news: --since needs a date (YYYY-MM-DD) or Nd" >&2; exit 2; }
            case "$2" in
              *d) since=$(date -d "''${2%d} days ago" +%F 2>/dev/null || true) ;;
              *) since=$(date -d "$2" +%F 2>/dev/null || true) ;;
            esac
            [ -n "$since" ] || { echo "hydrix news: bad date: $2" >&2; exit 2; }
            shift 2
            ;;
          *) args+=("$1"); shift ;;
        esac
      done
      set -- "''${args[@]}"

      entries() { jq -c --arg s "$since" '.[] | select(.date >= $s)' "$news"; }
      unread() {
        entries | jq -c --rawfile read "$state" \
          '($read | split("\n")) as $r | select(.id as $i | $r | any(. == $i) | not)'
      }
      show() {
        jq -r '"\(.date)  [\(.level)]  \(.title)\n\n\(.body)"'
      }

      case "''${1:-}" in
        "")
          if [ -z "$(unread)" ]; then
            echo "No unread Hydrix news (hydrix news --all shows every entry)."
            exit 0
          fi
          unread | show
          unread | jq -r .id >> "$state"
          ;;
        --all) entries | show ;;
        --list) entries | jq -sr 'reverse | .[] | "\(.date)  \(.level | if . == "action" then "action" else "info  " end)  \(.title)"' ;;
        --summary)
          n=$(unread | wc -l)
          [ "$n" -eq 0 ] && exit 0
          # A stage header like rebuild's own (> after a blank line), green when colored
          if { [ -t 1 ] || [ "''${CLICOLOR_FORCE:-0}" != 0 ]; } && [ -z "''${NO_COLOR:-}" ]; then
            printf '\n\033[32;1m>\033[0m \033[1mHydrix news: %s unread\033[0m (hydrix news to read)\n' "$n"
          else
            printf '\n> Hydrix news: %s unread (hydrix news to read)\n' "$n"
          fi
          unread | jq -r '"  \(.date)  [\(.level)] \(.title)"'
          ;;
        --mark-read) unread | jq -r .id >> "$state" ;;
        *)
          echo "usage: hydrix news [--all | --list | --summary | --mark-read] [--since YYYY-MM-DD|Nd]" >&2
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
        assertion = badDates == [];
        message = "Hydrix news.nix: date must be YYYY-MM-DD and start the id (${lib.concatMapStringsSep ", " (e: e.id) badDates})";
      }
      {
        assertion = badLevels == [];
        message = "Hydrix news.nix: level must be info or action (${lib.concatMapStringsSep ", " (e: e.id) badLevels})";
      }
    ];
    environment.etc."hydrix/news.json".text = builtins.toJSON entries;
    hydrix.cli.commands.news = {
      run = "${news}/bin/hydrix-news";
      description = "Hydrix news";
      usage = ''
        news [--all|--list]       Hydrix news: unread entries, every entry or one line each
                                  (--since DATE|Nd filters, --mark-read marks all read)
      '';
      completion = ''
        complete -c hydrix -n '__fish_seen_subcommand_from news' -l all -d 'Every entry'
        complete -c hydrix -n '__fish_seen_subcommand_from news' -l list -d 'One line each'
        complete -c hydrix -n '__fish_seen_subcommand_from news' -l since -x -d 'DATE or Nd'
        complete -c hydrix -n '__fish_seen_subcommand_from news' -l summary -d 'Unread count'
        complete -c hydrix -n '__fish_seen_subcommand_from news' -l mark-read -d 'Mark every entry read'
      '';
    };
  };
}
