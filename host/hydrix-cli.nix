# `hydrix`: commands about the config itself. `hydrix diff` lists the hydrix.* options the
# config's files set, against what each would be without that file (../lib/config-diff.nix);
# `hydrix update` locks inputs anew into a temporary lock and compares the config evaluated
# with each lock (../lib/update-probe.nix); `hydrix fork|unfork|merge|restore` manage forked
# components (../lib/components.nix, local/<name>) and apps' config files
# (../theming/programs/config-files.nix, local/files/<app>); `hydrix news` is ./news.nix;
# `hydrix config` lists and diffs the config files Hydrix writes; `hydrix font` is ../theming/fonts/font-try.nix (the
# VMs' hydrix runs it too); `hydrix package` is the host side of packaging software in VMs (../scripts/hydrix-package.sh;
# the VM side is ../vm/dev/hydrix-package.nix).
# Nothing is built or switched; flake.lock changes only with `update --apply`.
{
  config,
  lib,
  pkgs,
  ...
}: let
  # Each component's path inside the Hydrix source, for the Hydrix the config is locked to.
  components = import ../lib/components.nix;
  componentCases = lib.concatStrings (lib.mapAttrsToList (name: c: ''
      ${name}) echo "${lib.removePrefix "${toString ../.}/" (toString c.path)}" ;;
    '')
    components);
  # The files a component holds, for one that is only some of its directory (`files`).
  componentFileCases = lib.concatStrings (lib.mapAttrsToList (name: c: ''
      ${name}) echo ${lib.escapeShellArgs c.files} ;;
    '')
    (lib.filterAttrs (_: c: c ? files) components));

  # Subcommands other modules register (shared/core/vm-cli.nix: hydrix.cli.commands).
  extra = config.hydrix.cli.commands;
  extraNames = builtins.attrNames extra;
  extraUsage = lib.concatStringsSep "\n" (lib.concatMap (n:
    map (l: "  " + l) (lib.filter (l: l != "") (lib.splitString "\n" extra.${n}.usage)))
  extraNames);

  # `hydrix font` (theming/fonts/font-try.nix), shared with the VMs' hydrix.
  fontTry = config.hydrix.graphical.font.tryCommand or null;

  help = import ../scripts/lib/help.nix {inherit pkgs;};

  # hydrix preview <name>: the previews modules register (hydrix.cli.previews).
  previews = config.hydrix.cli.previews;
  previewNames = builtins.attrNames previews;
  preview = pkgs.writeShellScript "hydrix-preview" ''
    usage() {
      ${help} <<'EOF'
    Usage: hydrix preview <name> [args]   (hydrix preview <name> --help)

    Previews:
    ${lib.concatMapStrings (n: "  ${n}  ${previews.${n}.description}\n") previewNames}
    EOF
    }
    case "''${1:-}" in
    ${lib.concatMapStrings (n: ''
        ${n}) shift; exec ${previews.${n}.run} "$@" ;;
      '')
      previewNames}
      "" | help | -h | --help) usage ;;
      *) echo "hydrix preview: no preview $1" >&2; usage >&2; exit 2 ;;
    esac
  '';

  packageHost = pkgs.writeShellScript "hydrix-package-host" ''
    export HYDRIX_HELP=${help}
    export HYDRIX_STAGING_PORT=${toString config.hydrix.networking.vsockPorts.staging}
    exec ${pkgs.bash}/bin/bash ${../scripts/hydrix-package.sh} "$@"
  '';

  hydrix = pkgs.writeShellApplication {
    name = "hydrix";
    runtimeInputs = [pkgs.jq pkgs.coreutils pkgs.gnugrep pkgs.diffutils pkgs.git pkgs.findutils];
    text = ''
      usage() {
        cat <<'EOF' | ${help}
      Usage: hydrix <command> [args]

      Commands about the host and the config. VMs: shard. Builds: rebuild.

      Config:
        diff [target] [options]   hydrix.* options your config sets, against the value
                                  each would have without that file
            target                host (default), a VM (browsing, router, ...) or a
                                  nixosConfigurations name
            -r, --redundant       only settings equal to that value (safe to delete)
            -f, --file <path>     only settings from files under <path> (modules/fish.nix)
            --json                raw JSON
        update [target] [options]
                                  preview a flake update: the inputs that move, Hydrix
                                  news, changed defaults, new warnings, package versions
            -i, --input <name>    the input to update (default hydrix; repeatable)
            -a, --all             every input
            --apply               after the preview, write the new lock to flake.lock
        config list [app|path]    the config files Hydrix writes: declared, edited (by
                                  you since the last rebuild), .bak, forked
        config diff [app|path]    your edits, and the .bak copies, against the declared file

      Forks:
        fork [name] [--live|--bak]
                                  own a part: a component (local/<name>/) or an app's
                                  config files (local/files/<app>/), which then replace
                                  Hydrix's; --live/--bak (apps) start from your file in
                                  $HOME or its .bak; without a name, list what can be forked
        diff <name> [--upstream]  a fork: your edits since you forked it, or (--upstream)
                                  what Hydrix changed since then
        unfork <name>             go back to Hydrix's copy (the fork moves to .bak)
        merge <name>              three-way merge of Hydrix's changes into your fork
                                  (conflict markers where both changed; old fork in .bak)
        restore <name>            replace the fork with Hydrix's copy now, stay forked
                                  (old fork in .bak)

      Packages and fonts:
        package <command>         packages built in VMs: list, review, pull, status,
                                  remove (hydrix package help)
        font try <package> [family] [--size N]
                                  try a nixpkgs font without a rebuild: fetch it, list its
                                  families, open a terminal in it (private fontconfig) and
                                  print the settings for your config
        font list                 font packages in your nixpkgs (what try completes)

      Host:
      ${extraUsage}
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
        if [ -n "''${1:-}" ] && { component_path "$1" >/dev/null 2>&1 || is_app "$1"; }; then
          cmd_component_diff "$@"
          return
        fi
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

      # As rebuild: without host network (hostroute down), inputs are locked by the builder.
      isolated() {
        if [ -f /etc/HYDRIX_MODE ] && grep -q '^MODE=breakglass$' /etc/HYDRIX_MODE; then
          return 1
        fi
        if command -v hydrix-net-online >/dev/null 2>&1; then
          if hydrix-net-online; then return 1; fi
          return 0
        fi
        if systemctl is-active --quiet microvm@microvm-hostroute.service 2>/dev/null; then
          return 1
        fi
      }

      cmd_update() {
        local target=host all=0 apply=0 inputs=()
        while [ $# -gt 0 ]; do
          case "$1" in
            -i|--input) inputs+=("''${2:?--input needs a name}"); shift ;;
            -a|--all) all=1 ;;
            --apply) apply=1 ;;
            -h|--help) usage; exit 0 ;;
            -*) echo "hydrix update: unknown option $1" >&2; exit 2 ;;
            *) target="$1" ;;
          esac
          shift
        done
        if [ "$all" = 1 ]; then
          inputs=()
        elif [ ''${#inputs[@]} -eq 0 ]; then
          inputs=(hydrix)
        fi
        for n in "''${inputs[@]}"; do
          [[ "$n" =~ ^[A-Za-z0-9_-]+(/[A-Za-z0-9_-]+)*$ ]] || { echo "hydrix update: not an input name: $n" >&2; exit 2; }
        done

        local dir name offline=()
        dir=$(flake_dir)
        name=$(resolve_target "$target")
        tmp=$(mktemp -d)
        trap 'rm -rf "$tmp"' EXIT
        local what="''${inputs[*]:-every input}"

        # A path input (a local Hydrix checkout) locks without network, so only remote ones
        # need the builder on an isolated host.
        local remote=1
        if [ ''${#inputs[@]} -gt 0 ]; then
          remote=0
          for n in "''${inputs[@]}"; do
            [ "$(jq -r --arg n "$n" '.nodes[.nodes[.root].inputs[$n] // ""].original.type // ""' \
              "$dir/flake.lock")" = path ] || remote=1
          done
        fi
        if isolated; then
          offline=(--offline)
        fi
        if [ ''${#offline[@]} -gt 0 ] && [ "$remote" = 0 ]; then
          echo "Locking $what..." >&2
          quiet nix flake update "''${inputs[@]}" --offline --flake "$dir" \
            --output-lock-file "$tmp/flake.lock"
        elif [ ''${#offline[@]} -gt 0 ]; then
          echo "Locking $what through the builder (host isolated)..." >&2
          shard builder update --output-lock-file "$tmp/flake.lock" "''${inputs[@]}" >&2
        else
          echo "Locking $what..." >&2
          quiet nix flake update "''${inputs[@]}" --flake "$dir" \
            --output-lock-file "$tmp/flake.lock"
        fi
        if [ ! -s "$tmp/flake.lock" ] || cmp -s "$tmp/flake.lock" "$dir/flake.lock"; then
          echo "flake.lock is already up to date."
          return 0
        fi

        local root probe
        root=$(quiet nix flake metadata --json --no-write-lock-file "''${offline[@]}" "$dir" | jq -r .path)
        probe=$(cat ${../lib/update-probe.nix})
        # One evaluation per lock: the probe's JSON, and every warning Nix printed.
        evaluate() {
          nix eval --json --no-write-lock-file "''${offline[@]}" --reference-lock-file "$1" \
            "$dir#nixosConfigurations.\"$name\"" \
            --apply "($probe) \"$root\"" >"$2.json" 2>"$2.err"
        }
        echo "Evaluating $name with the current lock and with the new one (no build)..." >&2
        if ! evaluate "$dir/flake.lock" "$tmp/old"; then
          echo "hydrix update: $name does not evaluate with the current lock:" >&2
          grep -v -e "^GC Warning" -e "May lead to memory leak" "$tmp/old.err" | tail -n 20 >&2
          exit 1
        fi
        if ! evaluate "$tmp/flake.lock" "$tmp/new"; then
          echo "$name does NOT evaluate with the new lock. Nothing was written." >&2
          echo "Usually an option your config sets that was removed (see hydrix news --all):" >&2
          grep -v -e "^GC Warning" -e "May lead to memory leak" -e "^warning: Git tree" "$tmp/new.err" \
            | tail -n 20 >&2
          exit 1
        fi
        for f in old new; do
          grep -h -E '^(trace: |evaluation warning: |warning: )' "$tmp/$f.err" \
            | grep -v '^warning: Git tree' | sort -u | jq -R . | jq -s . >"$tmp/$f.warn"
        done

        jq -r --slurpfile prev "$dir/flake.lock" '
          ($prev[0].nodes // {}) as $o
          | .root as $root
          # A node by the input name that refers to it: nixpkgs, not nixpkgs_3; nested ones as
          # parent/input.
          | ([.nodes | to_entries[] | .key as $p | (.value.inputs // {}) | to_entries[]
              | select(.value | type == "string")
              | {key: .value, value: (if $p == $root then .key else "\($p)/\(.key)" end)}]
             | sort_by(.value | contains("/") | not) | from_entries) as $label
          | "Inputs",
            (.nodes | to_entries[] | select(.value.locked != null)
             | select(($o[.key].locked // null) != .value.locked)
             | "  \($label[.key] // .key): \(($o[.key].locked.rev // $o[.key].locked.narHash // "new")[0:12])"
               + " -> \((.value.locked.rev // .value.locked.narHash // "?")[0:12])")' \
          "$tmp/flake.lock" | LC_ALL=C tr -d '\000-\010\013-\037\177'

        jq -r -n \
          --slurpfile o "$tmp/old.json" --slurpfile n "$tmp/new.json" \
          --slurpfile ow "$tmp/old.warn" --slurpfile nw "$tmp/new.warn" '
          # Store hashes left out: a dependency rebuilt under an unchanged value is not a change.
          def norm: tojson | gsub("/nix/store/[0-9a-z]{32}-"; "/nix/store/");
          def short: norm | if length > 70 then .[0:67] + "..." else . end;
          def section(title; lines): if (lines | length) > 0 then "\n\(title)", lines[] else empty end;
          $o[0] as $o | $n[0] as $n
          | ([($o.news // [])[].id]) as $seen
          | section("Hydrix news";
              [($n.news // [])[] | select(.id as $i | $seen | index($i) | not)
               | "  \(.date)  [\(.level)]  \(.title)\n\(.body | rtrimstr("\n") | split("\n") | map("    " + .) | join("\n"))"]),
            section("Hydrix defaults that change (options your config does not set)";
              [$n.options | to_entries[]
               | select(.value.set | not)
               | select(($o.options[.key] // null) != null and ($o.options[.key].value | norm) != (.value.value | norm))
               | "  \(.key)\n    \($o.options[.key].value | short) -> \(.value.value | short)"]),
            section("Options your config sets whose value still changes";
              [$n.options | to_entries[]
               | select(.value.set and ($o.options[.key] // null) != null)
               | select(($o.options[.key].value | norm) != (.value.value | norm))
               | "  \(.key)\n    \($o.options[.key].value | short) -> \(.value.value | short)"]),
            section("Options your config sets that are gone";
              [$o.options | to_entries[] | select(.value.set) | select($n.options[.key] == null)
               | "  \(.key)"]),
            section("New options";
              [$n.options | keys[] | select($o.options[.] == null) | "  \(.)"]),
            section("New warnings";
              [(($nw[0] + $n.warnings) - ($ow[0] + $o.warnings)) | unique[] | "  \(.)"]),
            section("New failing assertions";
              [($n.assertions - $o.assertions)[] | "  \(.)"]),
            section("Packages";
              [($o.packages | keys) + ($n.packages | keys) | unique[]
               | . as $p | ($o.packages[$p]) as $a | ($n.packages[$p]) as $b
               | if $a == null then "  + \($p) \($b)"
                 elif $b == null then "  - \($p) \($a)"
                 elif $a != $b then "  \($p): \($a) -> \($b)"
                 else empty end])' | LC_ALL=C tr -d '\000-\010\013-\037\177'

        # Forked components the new Hydrix changes: its copy against the fork's base.
        local new_src="" n changed=""
        new_src=$(hydrix_source_for_lock "$tmp/flake.lock" || true)
        if [ -n "$new_src" ]; then
          for n in $(component_names); do
            [ -d "$dir/local/$n" ] && [ -d "$dir/local/.base/$n" ] || continue
            component_tree "$new_src" "$n" "$tmp"
            diff -rq "$dir/local/.base/$n" "$tree" >/dev/null 2>&1 \
              || changed+="  $n: hydrix diff $n --upstream and hydrix merge $n after --apply"$'\n'
          done
        fi
        if [ -n "$changed" ]; then
          printf '\nForked components Hydrix changes\n%s' "$changed"
        fi

        if [ "$apply" = 1 ]; then
          install -m 644 "$tmp/flake.lock" "$dir/flake.lock"
          echo
          echo "flake.lock updated. rebuild builds it."
        else
          echo
          echo "Nothing was built or written. hydrix update --apply writes this lock, then rebuild."
        fi
      }

      # ── Components ───────────────────────────────────────────────────────────
      component_path() {
        case "$1" in
      ${componentCases}    *) echo "hydrix: unknown component $1 (hydrix fork lists them)" >&2; return 1 ;;
        esac
      }
      component_names() {
        echo "${lib.concatStringsSep " " (builtins.attrNames components)}"
      }
      component_files() {
        case "$1" in
      ${componentFileCases}    *) return 1 ;;
        esac
      }

      # Sets tree: a component as one Hydrix source holds it, its directory or, for one with a
      # file list, a new directory of just those files, under $3 if given (the caller removes
      # it), else under $TMPDIR, removed on exit.
      component_tree() {
        local src files f
        src="$1/$(component_path "$2")"
        if ! files=$(component_files "$2"); then
          tree="$src"
          return
        fi
        if [ -n "''${3:-}" ]; then
          tree=$(mktemp -d -p "$3")
        else
          tree=$(mktemp -d)
          trap 'rm -rf "$tree"' EXIT
        fi
        for f in $files; do
          [ -f "$src/$f" ] || continue
          mkdir -p "$tree/$(dirname "$f")"
          cp --no-preserve=mode,ownership "$src/$f" "$tree/$f"
        done
      }

      # The Hydrix source the config is locked to, and its revision (rev or narHash).
      # Looked up in the store by the lock's narHash first, so it never needs a network.
      hydrix_source() {
        hydrix_source_for_lock "$1/flake.lock" \
          || quiet nix eval --raw --offline --impure --expr "(builtins.getFlake \"$1\").inputs.hydrix.outPath"
      }
      hydrix_revision() {
        jq -r '.nodes[.nodes[.root].inputs.hydrix].locked | (.rev // .narHash // "unknown")' "$1/flake.lock"
      }

      # The hydrix input's source in the store for a lock file (it is there once locked).
      hydrix_source_for_lock() {
        local nar h p
        nar=$(jq -r '.nodes[.nodes[.root].inputs.hydrix].locked.narHash // empty' "$1")
        [ -n "$nar" ] || return 1
        h=$(nix --extra-experimental-features nix-command hash convert --hash-algo sha256 --to nix32 "$nar")
        p=$(nix-store --print-fixed-path --recursive sha256 "$h" source)
        [ -d "$p" ] && echo "$p"
      }

      # Copy a store directory writable, without the store's read-only modes.
      copy_tree() {
        mkdir -p "$(dirname "$2")"
        cp -r --no-preserve=mode,ownership "$1" "$2"
      }

      # Free name for a backup: <path>.bak, else <path>.bak-1, -2, ...
      backup_name() {
        local b="$1.bak" n=1
        while [ -e "$b" ]; do
          b="$1.bak-$n"
          n=$((n + 1))
        done
        echo "$b"
      }

      # diff -ruN with short labels: base/ (what you forked), yours/, hydrix/ (Hydrix now).
      labelled_diff() {
        local t
        t=$(mktemp -d)
        ln -s "$base" "$t/base"
        ln -s "$fork" "$t/yours"
        ln -s "$upstream" "$t/hydrix"
        (cd "$t" && diff -ruN --exclude=.hydrix-fork "$1/" "$2/") || true
        rm -rf "$t"
      }

      write_fork_record() {
        printf 'component=%s\npath=%s\nbase=%s\ndate=%s\n' "$2" "$3" "$4" "$(date -I)" >"$1/.hydrix-fork"
      }

      # An app whose config files Hydrix writes (hydrix config list), from the manifest.
      is_app() {
        local m="''${XDG_STATE_HOME:-$HOME/.local/state}/hydrix/config-files"
        [ -s "$m" ] && cut -f1 "$m" | grep -qx -- "$1"
      }
      app_names() {
        local m="''${XDG_STATE_HOME:-$HOME/.local/state}/hydrix/config-files"
        [ -s "$m" ] && cut -f1 "$m" | sort -u
      }

      # Sets name, rel, dir, fork and base: a component's local/<name>, or an app's files in
      # local/files/<app> (base in local/.base/...).
      owned_paths() {
        name="''${1:?a component or app name needed (hydrix fork lists them)}"
        dir=$(flake_dir)
        if rel=$(component_path "$name" 2>/dev/null); then
          fork="$dir/local/$name"
          base="$dir/local/.base/$name"
        elif is_app "$name"; then
          rel=files
          fork="$dir/local/files/$name"
          base="$dir/local/.base/files/$name"
        else
          echo "hydrix: no component or app $name (hydrix fork lists them)" >&2
          exit 1
        fi
      }

      # owned_paths, plus upstream: Hydrix's copy now (a component's directory in the locked
      # Hydrix, or an app's files as Hydrix declares them, gathered in a temporary directory).
      component_setup() {
        local m app f src hsrc
        owned_paths "$@"
        if [ "$rel" = files ]; then
          m=$(config_manifest)
          upstream=$(mktemp -d)
          while IFS=$'\t' read -r app f src hsrc; do
            [ "$app" = "$name" ] || continue
            mkdir -p "$upstream/$(dirname "$f")"
            cp --no-preserve=mode,ownership "''${hsrc:-$src}" "$upstream/$f"
          done <"$m"
          return
        fi
        echo "Resolving the locked Hydrix..." >&2
        hsrc=$(hydrix_source "$dir")
        [ -d "$hsrc/$rel" ] || { echo "hydrix: $rel is not in the locked Hydrix" >&2; exit 1; }
        component_tree "$hsrc" "$name"
        upstream="$tree"
      }
      require_fork() {
        [ -d "$fork" ] || { echo "hydrix: $name is not forked (hydrix fork $name)" >&2; exit 1; }
        [ -d "$base" ] || { echo "hydrix: ''${base#"$dir"/} is missing: no base to compare with" >&2; exit 1; }
      }

      # Config files Hydrix writes (theming/programs/config-files.nix): the last activation's
      # list, "<app>\t<path under $HOME>\t<declared source>" per line.
      config_manifest() {
        local m="''${XDG_STATE_HOME:-$HOME/.local/state}/hydrix/config-files"
        [ -s "$m" ] || { echo "hydrix: no config file list yet ($m): rebuild first" >&2; exit 1; }
        echo "$m"
      }
      # The manifest lines an <app> or <path> names (a path may start with ~/ or $HOME/).
      config_select() {
        local m="$1" want="''${2:-}" app rel src hsrc
        want="''${want#"$HOME"/}"
        want="''${want#\~/}"
        while IFS=$'\t' read -r app rel src hsrc; do
          if [ -z "$want" ] || [ "$want" = "$app" ] || [ "$want" = "$rel" ]; then
            printf '%s\t%s\t%s\t%s\n' "$app" "$rel" "$src" "$hsrc"
          fi
        done <"$m"
      }

      cmd_config_list() {
        local m dir app rel src f state notes
        m=$(config_manifest)
        dir=$(flake_dir)
        while IFS=$'\t' read -r app rel src _; do
          f="$HOME/$rel"
          if [ ! -e "$f" ]; then state=missing
          elif cmp -s "$src" "$f"; then state=declared
          else state=edited
          fi
          notes=""
          [ -e "$f.bak" ] && notes+="  .bak"
          [ -e "$dir/local/files/$app/$rel" ] && notes+="  forked"
          printf '%-10s %-9s ~/%s%s\n' "$app" "$state" "$rel" "$notes"
        done < <(config_select "$m" "''${1:-}")
      }

      cmd_config_diff() {
        local m app rel src f any=0
        m=$(config_manifest)
        while IFS=$'\t' read -r app rel src _; do
          any=1
          f="$HOME/$rel"
          if [ -e "$f" ] && ! cmp -s "$src" "$f"; then
            diff -u --label "declared $rel" --label "$f" "$src" "$f" || true
          fi
          if [ -e "$f.bak" ] && ! cmp -s "$src" "$f.bak"; then
            diff -u --label "declared $rel" --label "$f.bak" "$src" "$f.bak" || true
          fi
        done < <(config_select "$m" "''${1:-}")
        [ "$any" = 1 ] || { echo "hydrix: no managed config file ''${1:-} (hydrix config list)" >&2; exit 1; }
      }

      # Kept for one release: hydrix fork <app> --live is the way now.
      cmd_config_adopt() {
        echo "hydrix: config adopt is now hydrix fork <app> --live (or --bak); this still works for one release" >&2
        local m dir what="" from=live app rel src f dest n=0 any=0 bak
        while [ $# -gt 0 ]; do
          case "$1" in
            --bak) from=bak ;;
            -*) echo "hydrix: unknown option $1" >&2; exit 2 ;;
            *) what="$1" ;;
          esac
          shift
        done
        [ -n "$what" ] || { echo "hydrix: adopt needs an app or a path (hydrix config list)" >&2; exit 2; }
        m=$(config_manifest)
        dir=$(flake_dir)
        while IFS=$'\t' read -r app rel src _; do
          any=1
          f="$HOME/$rel"
          [ "$from" = bak ] && f="$f.bak"
          [ -f "$f" ] || { echo "  skipped ~/''${f#"$HOME"/}: not there"; continue; }
          dest="$dir/local/files/$app/$rel"
          if cmp -s "$src" "$f" && [ ! -e "$dest" ]; then
            echo "  skipped ~/''${f#"$HOME"/}: same as declared"
            continue
          fi
          if [ -e "$dest" ]; then
            cmp -s "$dest" "$f" && { echo "  skipped ~/''${f#"$HOME"/}: adopted already"; continue; }
            bak=$(backup_name "$dest")
            mv "$dest" "$bak"
            echo "  previous copy in ''${bak#"$dir"/}"
          fi
          mkdir -p "$(dirname "$dest")"
          cp --no-preserve=mode,ownership "$f" "$dest"
          [ -x "$HOME/$rel" ] && chmod +x "$dest"
          echo "  adopted ~/''${f#"$HOME"/} -> ''${dest#"$dir"/}"
          n=$((n + 1))
        done < <(config_select "$m" "$what")
        [ "$any" = 1 ] || { echo "hydrix: no managed config file $what (hydrix config list)" >&2; exit 1; }
        if [ "$n" -gt 0 ]; then
          echo "From now on these replace Hydrix's version. Then: git add local && rebuild"
        fi
      }

      cmd_config() {
        case "''${1:-}" in
          list|ls) shift; cmd_config_list "$@" ;;
          diff) shift; cmd_config_diff "$@" ;;
          adopt) shift; cmd_config_adopt "$@" ;;
          ""|-h|--help|help) usage ;;
          *) echo "hydrix: unknown config command $1" >&2; usage >&2; exit 2 ;;
        esac
      }

      # hydrix fork [<component|app>] [--live|--bak]: own a component (local/<name>) or an app's
      # config files (local/files/<app>); Hydrix's copy is the base for diff and merge. --live
      # and --bak (apps) start from the file in $HOME, or its .bak, instead of Hydrix's.
      cmd_fork() {
        local name rel dir fork base upstream n from="" what="" m app f src hsrc changed
        while [ $# -gt 0 ]; do
          case "$1" in
            --live) from=live ;;
            --bak) from=bak ;;
            -*) echo "hydrix: unknown option $1" >&2; exit 2 ;;
            *) what="$1" ;;
          esac
          shift
        done
        if [ -z "$what" ]; then
          dir=$(flake_dir)
          echo "Components:"
          for n in $(component_names); do
            if [ -d "$dir/local/$n" ]; then
              echo "  $n  forked (base $(sed -n 's/^base=//p' "$dir/local/$n/.hydrix-fork" 2>/dev/null | cut -c1-12))"
            else
              echo "  $n  Hydrix's"
            fi
          done
          echo "Apps (config files):"
          m="''${XDG_STATE_HOME:-$HOME/.local/state}/hydrix/config-files"
          for n in $(app_names); do
            if [ ! -d "$dir/local/files/$n" ]; then
              echo "  $n  Hydrix's"
              continue
            fi
            # Hydrix's copy (as of the last activation) against the fork's base.
            changed=""
            while IFS=$'\t' read -r app f src hsrc; do
              [ "$app" = "$n" ] || continue
              cmp -s "''${hsrc:-$src}" "$dir/local/.base/files/$n/$f" || changed=1
            done <"$m"
            if [ -n "$changed" ]; then
              echo "  $n  forked, Hydrix changed it since (hydrix diff $n --upstream, hydrix merge $n)"
            else
              echo "  $n  forked"
            fi
          done
          return
        fi
        component_setup "$what"
        [ -n "$from" ] && [ "$rel" != files ] && { echo "hydrix: --$from is for apps (config files)" >&2; exit 2; }
        if [ -e "$fork" ]; then
          echo "hydrix: ''${fork#"$dir"/} exists already (hydrix diff $name, hydrix merge $name)" >&2
          exit 1
        fi
        copy_tree "$upstream" "$fork"
        if [ -n "$from" ]; then
          m=$(config_manifest)
          while IFS=$'\t' read -r app f src hsrc; do
            [ "$app" = "$name" ] || continue
            if [ "$from" = bak ]; then src="$HOME/$f.bak"; else src="$HOME/$f"; fi
            if [ -f "$src" ]; then
              cp --no-preserve=mode,ownership "$src" "$fork/$f"
              echo "  from ~/''${src#"$HOME"/}"
            fi
          done <"$m"
        fi
        rm -rf "$base"
        copy_tree "$upstream" "$base"
        write_fork_record "$fork" "$name" "$rel" "$(hydrix_revision "$dir")"
        echo "Forked $name into ''${fork#"$dir"/} (Hydrix's copy is no longer used)."
        echo "Edit it, then: git add -A local && rebuild"
      }

      cmd_unfork() {
        local name rel dir fork base bak
        owned_paths "''${1:-}"
        [ -d "$fork" ] || { echo "hydrix: $name is not forked" >&2; exit 1; }
        bak=$(backup_name "$fork")
        mv "$fork" "$bak"
        rm -rf "$base"
        echo "Back to Hydrix's $name; your fork is in ''${bak#"$dir"/}."
        echo "Then: git add -A local && rebuild"
      }

      cmd_component_diff() {
        local name rel dir fork base upstream show_upstream=0
        component_setup "$1"
        [ "''${2:-}" = --upstream ] && show_upstream=1
        require_fork
        if [ "$show_upstream" = 1 ]; then
          echo "Hydrix's changes to $name since your fork:"
          labelled_diff base hydrix
        else
          echo "Your edits to $name since you forked it:"
          labelled_diff base yours
        fi
      }

      # Three-way merge of every file: base (what you forked), upstream (Hydrix now), fork.
      merge_into() {
        local into="$1" rel f b u conflicts=0 notes=""
        while IFS= read -r rel; do
          f="$into/$rel"
          b="$base/$rel"
          u="$upstream/$rel"
          if [ -f "$b" ] && [ -f "$u" ] && [ -f "$f" ]; then
            if ! git merge-file -L yours -L base -L hydrix "$f" "$b" "$u"; then
              conflicts=$((conflicts + 1))
              notes+="  conflict: $rel"$'\n'
            fi
          elif [ ! -e "$b" ] && [ -f "$u" ] && [ ! -e "$f" ]; then
            mkdir -p "$(dirname "$f")"
            cp --no-preserve=mode,ownership "$u" "$f"
            notes+="  added by Hydrix: $rel"$'\n'
          elif [ ! -e "$b" ] && [ -f "$u" ] && [ -f "$f" ]; then
            if ! cmp -s "$u" "$f" && ! git merge-file -L yours -L base -L hydrix "$f" /dev/null "$u"; then
              conflicts=$((conflicts + 1))
              notes+="  conflict (added by both): $rel"$'\n'
            fi
          elif [ -f "$b" ] && [ ! -e "$u" ] && [ -f "$f" ]; then
            if cmp -s "$b" "$f"; then
              rm "$f"
              notes+="  removed by Hydrix: $rel"$'\n'
            else
              notes+="  removed by Hydrix, kept your edited copy: $rel"$'\n'
            fi
          elif [ -f "$b" ] && [ -f "$u" ] && [ ! -e "$f" ] && ! cmp -s "$b" "$u"; then
            notes+="  changed by Hydrix, deleted by you (left deleted): $rel"$'\n'
          fi
        done < <( (cd "$base" && find . -type f; cd "$upstream" && find . -type f; cd "$into" && find . -type f -not -name .hydrix-fork) | sed 's|^\./||' | sort -u)
        printf '%s' "$notes"
        return "$conflicts"
      }

      cmd_merge() {
        local name rel dir fork base upstream bak conflicts=0
        component_setup "$1"
        require_fork
        if diff -rq "$base" "$upstream" >/dev/null; then
          echo "$name: Hydrix has not changed it since your fork; nothing to merge."
          return
        fi
        bak=$(backup_name "$fork")
        cp -r "$fork" "$bak"
        merge_into "$fork" || conflicts=$?
        rm -rf "$base"
        copy_tree "$upstream" "$base"
        write_fork_record "$fork" "$name" "$rel" "$(hydrix_revision "$dir")"
        echo "Merged Hydrix's changes into ''${fork#"$dir"/}; the fork before the merge is in ''${bak#"$dir"/}."
        if [ "$conflicts" -gt 0 ]; then
          echo "$conflicts file(s) with conflicts: resolve the <<<<<<< yours / >>>>>>> hydrix blocks."
        fi
        echo "Check with hydrix diff $name, then: git add -A local && rebuild"
      }

      cmd_restore() {
        local name rel dir fork base upstream bak
        component_setup "$1"
        [ -d "$fork" ] || { echo "hydrix: $name is not forked (hydrix fork $name)" >&2; exit 1; }
        bak=$(backup_name "$fork")
        mv "$fork" "$bak"
        copy_tree "$upstream" "$fork"
        rm -rf "$base"
        copy_tree "$upstream" "$base"
        write_fork_record "$fork" "$name" "$rel" "$(hydrix_revision "$dir")"
        echo "''${fork#"$dir"/} is Hydrix's copy again (still forked); your old fork is in ''${bak#"$dir"/}."
        echo "Then: git add -A local && rebuild"
      }

      case "''${1:-}" in
        diff) shift; cmd_diff "$@" ;;
        fork) shift; cmd_fork "$@" ;;
        unfork) shift; cmd_unfork "$@" ;;
        merge) shift; cmd_merge "$@" ;;
        restore) shift; cmd_restore "$@" ;;
        update) shift; cmd_update "$@" ;;
        config) shift; cmd_config "$@" ;;
        font)
          shift
          ${
        if fontTry != null
        then ''exec ${fontTry}/bin/hydrix-font "$@"''
        else ''
          echo "hydrix font needs the graphical environment" >&2
          exit 1''
      }
          ;;
        package)
          shift
          ${
        if config.hydrix.package.enable
        then ''exec ${packageHost} "$@"''
        else ''
          echo "hydrix package is off: set packageSource = true in a profile's meta.nix (or hydrix.package.enable)" >&2
          exit 1''
      }
          ;;
        ${lib.concatMapStrings (n: ''
          ${n}) shift; exec ${extra.${n}.run} "$@" ;;
        '')
        extraNames}
        ""|-h|--help|help) usage ;;
        *) echo "hydrix: unknown command $1" >&2; usage >&2; exit 2 ;;
      esac
    '';
  };
  # Positions: __hydrix_at N WORD...: N words after `hydrix`, the first ones WORD...
  completion = pkgs.writeTextDir "share/fish/vendor_completions.d/hydrix.fish" ''
    function __hydrix_at
        set -l t (commandline -opc)
        set -e t[1]
        test (count $t) -eq $argv[1]; or return 1
        set -l i 1
        for w in $argv[2..]
            test "$t[$i]" = "$w"; or return 1
            set i (math $i + 1)
        end
    end

    function __hydrix_targets
        echo host
        jq -r 'keys[]' /etc/hydrix/vm-registry.json 2>/dev/null
    end

    function __hydrix_inputs
        set -l d $HYDRIX_FLAKE_DIR
        test -n "$d"; or set d ~/hydrix-config
        jq -r '.nodes.root.inputs | keys[]' $d/flake.lock 2>/dev/null
    end

    set -l components ${lib.concatStringsSep " " (builtins.attrNames components)}

    complete -c hydrix -f
    complete -c hydrix -n '__hydrix_at 0' -a diff -d 'Options your config sets, or a fork against Hydrix'
    complete -c hydrix -n '__hydrix_at 0' -a update -d 'Preview a flake update'
    complete -c hydrix -n '__hydrix_at 0' -a fork -d 'Own a component or an app config'
    complete -c hydrix -n '__hydrix_at 0' -a unfork -d "Back to Hydrix's copy"
    complete -c hydrix -n '__hydrix_at 0' -a merge -d "Merge Hydrix's changes into a fork"
    complete -c hydrix -n '__hydrix_at 0' -a restore -d "Replace a fork with Hydrix's copy"
    complete -c hydrix -n '__hydrix_at 0' -a config -d 'Config files Hydrix writes'
    complete -c hydrix -n '__hydrix_at 0' -a package -d 'Packages built in VMs'
    complete -c hydrix -n '__hydrix_at 0' -a font -d 'Try a font'
    complete -c hydrix -n '__hydrix_at 0' -a help -d 'Usage'
    ${lib.concatMapStrings (n: "complete -c hydrix -n '__hydrix_at 0' -a ${n} -d ${lib.escapeShellArg extra.${n}.description}
" + extra.${n}.completion) extraNames}

    complete -c hydrix -n '__hydrix_at 1 diff' -a '(__hydrix_targets)'
    complete -c hydrix -n '__hydrix_at 1 diff' -a "$components" -d Component
    complete -c hydrix -n '__fish_seen_subcommand_from diff' -s r -l redundant -d 'Only settings equal to the default'
    complete -c hydrix -n '__fish_seen_subcommand_from diff' -s f -l file -r -F -d 'Only settings from files under a path'
    complete -c hydrix -n '__fish_seen_subcommand_from diff' -l json -d 'Raw JSON'
    complete -c hydrix -n '__fish_seen_subcommand_from diff' -l upstream -d "A fork: Hydrix's changes since"

    complete -c hydrix -n '__hydrix_at 1 update' -a '(__hydrix_targets)'
    complete -c hydrix -n '__fish_seen_subcommand_from update' -s i -l input -x -a '(__hydrix_inputs)' -d 'Input to update'
    complete -c hydrix -n '__fish_seen_subcommand_from update' -s a -l all -d 'Every input'
    complete -c hydrix -n '__fish_seen_subcommand_from update' -l apply -d 'Write the new lock'

    for c in fork unfork merge restore
        complete -c hydrix -n "__hydrix_at 1 $c" -a "$components" -d Component
        complete -c hydrix -n "__hydrix_at 1 $c" -a '(cut -f1 ~/.local/state/hydrix/config-files 2>/dev/null | sort -u)' -d App
    end
    complete -c hydrix -n '__hydrix_at 2 fork' -l live -d 'Start from your file in $HOME'
    complete -c hydrix -n '__hydrix_at 2 fork' -l bak -d 'Start from its .bak'

    complete -c hydrix -n '__hydrix_at 1 config' -a list -d 'Declared, edited, .bak, forked'
    complete -c hydrix -n '__hydrix_at 1 config' -a diff -d 'Your edits against the declared file'

    complete -c hydrix -n '__hydrix_at 1 package' -a 'list review pull status remove help'
    complete -c hydrix -n '__fish_seen_subcommand_from package' -l from -x -a '(__hydrix_targets)' -d 'Source VM'
    complete -c hydrix -n '__fish_seen_subcommand_from package' -l target -x -a '(__hydrix_targets)' -d 'Target profiles'
    complete -c hydrix -n '__fish_seen_subcommand_from package' -l force -d 'Replace an edited package file'
    complete -c hydrix -n '__fish_seen_subcommand_from package' -l dev -d 'Dev packages, not staged'

    complete -c hydrix -n '__hydrix_at 1 font' -a try -d 'Open a terminal in a nixpkgs font'
    complete -c hydrix -n '__hydrix_at 1 font' -a list -d 'Font packages in your nixpkgs'
    complete -c hydrix -n '__hydrix_at 2 font try' -a '(hydrix font list 2>/dev/null)' -d 'Font package'
    complete -c hydrix -n '__fish_seen_subcommand_from try' -l size -x -d 'Size in points'
  '';
in {
  config = lib.mkIf config.hydrix.isHost {
    hydrix.cli.commands.preview = lib.mkIf (previews != {}) {
      run = "${preview}";
      description = "Preview the boot splash, GRUB, SDDM or QuickShell";
      usage = ''
        preview <name> [args]     ${lib.concatStringsSep ", " previewNames} in a window,
                                  without a reboot (hydrix preview lists them)
      '';
      completion = lib.concatMapStrings (n: ''
        complete -c hydrix -n '__hydrix_at 1 preview' -a ${n} -d ${lib.escapeShellArg previews.${n}.description}
      '')
      previewNames;
    };

    environment.systemPackages =
      [hydrix completion]
      # Old names for one release.
      ++ map (n: let
        run = previews.${n}.run;
      in
        pkgs.writeShellScriptBin (baseNameOf run) ''
          echo "${baseNameOf run} is now hydrix preview ${n}" >&2
          exec ${run} "$@"
        '')
      previewNames;
  };
}
