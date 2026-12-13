# File & document opener + CLI searcher (hydrix-file-open, hydrix-file-search)
#
# Installed on both the host and graphical microVMs:
#   - `hydrix-file-open` is invoked directly by `hydrix-qs-files` (Mod+O) over
#     `hypr-ws-app` (VM) or locally (host) with a base64-encoded path so spaces
#     and unicode survive `waypipe-launch`'s whitespace-split argv cleanly.
#     PDFs/docs launch straight into wal-themed `zathura` with no terminal flash;
#     text files (or --editor) open in $EDITOR inside a floating terminal.
#   - `hydrix-file-search` remains available as an interactive CLI fzf helper.
{
  config,
  lib,
  pkgs,
  ...
}: let
  username = config.hydrix.username;
  term = config.hydrix.terminal;

  fileOpen = pkgs.writeShellApplication {
    name = "hydrix-file-open";
    # Intentionally omit pkgs.zathura/imv/mpv/firefox/alacritty so they resolve
    # from PATH (picking up Hydrix's wal-themed wrappers).
    runtimeInputs = [
      pkgs.coreutils
      pkgs.util-linux
      pkgs.xdg-utils
      pkgs.file
    ];
    text = ''
      force_editor=0
      raw_path=""

      while [ $# -gt 0 ]; do
        case "$1" in
          --editor|-e)
            force_editor=1
            shift
            ;;
          --path-b64)
            raw_path=$(printf '%s' "''${2:-}" | base64 -d 2>/dev/null || true)
            shift $(( $# >= 2 ? 2 : 1 ))
            ;;
          -h|--help)
            echo "usage: hydrix-file-open [--editor] (--path-b64 B64 | PATH)"
            exit 0
            ;;
          --)
            shift
            raw_path="''${1:-}"
            break
            ;;
          *)
            raw_path="$1"
            shift
            ;;
        esac
      done

      [ -n "$raw_path" ] || exit 1

      case "$raw_path" in
        /*) full="$raw_path" ;;
        *)  full="$HOME/$raw_path" ;;
      esac

      [ -e "$full" ] || exit 1

      resolve_editor() {
        local ed="''${EDITOR:-}"
        if [ -z "$ed" ]; then
          if command -v vim >/dev/null 2>&1; then
            ed="vim"
          else
            ed="vi"
          fi
        fi
        printf '%s' "$ed"
      }

      open_editor() {
        local ed
        ed=$(resolve_editor)
        if [ -t 0 ] && [ -t 1 ]; then
          exec "$ed" "$1"
        fi
        local term_cmd=${lib.escapeShellArg term}
        local uid_num sock
        uid_num=$(id -u)
        sock="''${XDG_RUNTIME_DIR:-/run/user/$uid_num}/alacritty-daemon.sock"
        if [ "$term_cmd" = "alacritty" ] && [ -S "$sock" ]; then
          if alacritty msg --socket "$sock" create-window --class hypr-float -e "$ed" "$1" >/dev/null 2>&1; then
            exit 0
          fi
        fi
        exec "$term_cmd" --class hypr-float -e "$ed" "$1"
      }

      launch_gui() {
        if [ -t 1 ]; then
          setsid -f "$@" </dev/null >/dev/null 2>&1
          sleep 0.15
          exit 0
        fi
        exec "$@"
      }

      if [ "$force_editor" = 1 ]; then
        open_editor "$full"
      fi

      case "''${full,,}" in
        *.pdf|*.djvu|*.djv|*.ps|*.eps|*.epub|*.cbz|*.cbr|*.oxps|*.xps)
          if command -v zathura >/dev/null 2>&1; then
            launch_gui zathura "$full"
          fi
          ;;
        *.png|*.jpg|*.jpeg|*.gif|*.webp|*.bmp|*.svg|*.tif|*.tiff|*.avif|*.heif|*.heic|*.jxl|*.ico|*.pbm|*.pgm|*.ppm)
          if command -v imv >/dev/null 2>&1; then
            launch_gui imv "$full"
          fi
          ;;
        *.mp4|*.mkv|*.webm|*.avi|*.mov|*.mp3|*.flac|*.ogg|*.wav|*.opus)
          if command -v mpv >/dev/null 2>&1; then
            launch_gui mpv "$full"
          fi
          ;;
        *.html|*.htm)
          if command -v firefox >/dev/null 2>&1; then
            launch_gui firefox "$full"
          fi
          ;;
      esac

      mime=$(file --brief --mime-type --dereference "$full" 2>/dev/null || true)
      case "$mime" in
        application/pdf|image/vnd.djvu*|image/eps|image/x-eps|application/postscript|application/eps|application/epub+zip|application/oxps)
          if command -v zathura >/dev/null 2>&1; then
            launch_gui zathura "$full"
          fi
          ;;
        image/*)
          if command -v imv >/dev/null 2>&1; then
            launch_gui imv "$full"
          fi
          ;;
        text/*|application/json|application/xml|application/javascript|application/x-shellscript|inode/x-empty)
          open_editor "$full"
          ;;
      esac

      if command -v xdg-open >/dev/null 2>&1; then
        launch_gui xdg-open "$full"
      else
        open_editor "$full"
      fi
    '';
  };

  fileSearch = pkgs.writeShellApplication {
    name = "hydrix-file-search";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.findutils
      pkgs.fzf
      pkgs.gnused
      fileOpen
    ];
    text = ''
      docs_only=0
      query=""

      while [ $# -gt 0 ]; do
        case "$1" in
          --docs)
            docs_only=1
            shift
            ;;
          --query)
            query="''${2:-}"
            shift $(( $# >= 2 ? 2 : 1 ))
            ;;
          --query-b64)
            query=$(printf '%s' "''${2:-}" | base64 -d 2>/dev/null || true)
            shift $(( $# >= 2 ? 2 : 1 ))
            ;;
          -h|--help)
            echo "usage: hydrix-file-search [--docs] [--query STR | --query-b64 B64]"
            exit 0
            ;;
          *)
            shift
            ;;
        esac
      done

      cd "$HOME" || exit 1

      list_files() {
        if command -v fd >/dev/null 2>&1; then
          if [ "$docs_only" = 1 ]; then
            fd --type f --hidden --follow --max-depth 6 \
              --exclude .git --exclude .cache --exclude node_modules \
              --exclude .local/share/Trash --exclude .mozilla \
              -e pdf -e djvu -e djv -e ps -e eps -e epub -e cbz -e cbr -e oxps -e xps \
              . 2>/dev/null || true
          else
            fd --type f --hidden --follow --max-depth 6 \
              --exclude .git --exclude .cache --exclude node_modules \
              --exclude .local/share/Trash --exclude .mozilla \
              . 2>/dev/null || true
          fi
        else
          if [ "$docs_only" = 1 ]; then
            find . -maxdepth 6 \
              \( -name .git -o -name .cache -o -name node_modules -o -name .mozilla -o -path './.local/share/Trash' \) -prune \
              -o -type f \( \
                -iname '*.pdf' -o -iname '*.djvu' -o -iname '*.djv' \
                -o -iname '*.ps' -o -iname '*.eps' -o -iname '*.epub' \
                -o -iname '*.cbz' -o -iname '*.cbr' -o -iname '*.oxps' -o -iname '*.xps' \
              \) -printf '%P\n' 2>/dev/null || true
          else
            find . -maxdepth 6 \
              \( -name .git -o -name .cache -o -name node_modules -o -name .mozilla -o -path './.local/share/Trash' \) -prune \
              -o -type f -printf '%P\n' 2>/dev/null || true
          fi
        fi
      }

      if [ "$docs_only" = 1 ]; then
        prompt="doc> "
      else
        prompt="file> "
      fi

      sel=$(list_files | fzf \
        --layout=reverse \
        --border=rounded \
        --prompt="$prompt" \
        --header="enter: open  ctrl-e: editor  esc: cancel" \
        --expect=ctrl-e \
        --query="$query") || exit 0

      key=$(printf '%s\n' "$sel" | sed -n '1p')
      file=$(printf '%s\n' "$sel" | sed -n '2p')
      [ -n "$file" ] || exit 0

      if [ "$key" = "ctrl-e" ]; then
        exec hydrix-file-open --editor -- "$file"
      else
        exec hydrix-file-open -- "$file"
      fi
    '';
  };
in {
  config = lib.mkIf config.hydrix.graphical.enable {
    home-manager.users.${username} = {
      home.packages = [
        fileOpen
        fileSearch
        pkgs.xdg-utils
      ];

      xdg.mimeApps = {
        enable = lib.mkDefault true;
        defaultApplications = {
          "image/png" = lib.mkDefault ["imv.desktop"];
          "image/jpeg" = lib.mkDefault ["imv.desktop"];
          "image/gif" = lib.mkDefault ["imv.desktop"];
          "image/webp" = lib.mkDefault ["imv.desktop"];
          "image/bmp" = lib.mkDefault ["imv.desktop"];
          "image/svg+xml" = lib.mkDefault ["imv.desktop"];
          "image/tiff" = lib.mkDefault ["imv.desktop"];
          "image/avif" = lib.mkDefault ["imv.desktop"];
          "image/heif" = lib.mkDefault ["imv.desktop"];
          "image/jxl" = lib.mkDefault ["imv.desktop"];
          "image/x-portable-pixmap" = lib.mkDefault ["imv.desktop"];
          "image/x-portable-graymap" = lib.mkDefault ["imv.desktop"];
          "image/x-portable-bitmap" = lib.mkDefault ["imv.desktop"];
        };
      };
    };
  };
}
