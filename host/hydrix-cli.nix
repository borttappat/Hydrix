# `hydrix`: commands about the config itself. `hydrix diff` lists the hydrix.* options the
# config's files set, against what each would be without that file (../lib/config-diff.nix);
# `hydrix update` locks inputs anew into a temporary lock and compares the config evaluated
# with each lock (../lib/update-probe.nix); `hydrix fork|unfork|merge|restore` manage forked
# components (../lib/components.nix) in the config's local/; `hydrix news` is hydrix-news;
# `hydrix config` lists, diffs and adopts the config files Hydrix writes
# (../theming/programs/config-files.nix); `hydrix font try` previews a nixpkgs font in a
# terminal through a private fontconfig; `hydrix package` is the host side of packaging software in VMs (../scripts/hydrix-package.sh;
# the VM side is ../vm/dev/vm-dev.nix).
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

  packageHost = pkgs.writeShellScript "hydrix-package-host" ''
    export HYDRIX_STAGING_PORT=${toString config.hydrix.networking.vsockPorts.staging}
    exec ${pkgs.bash}/bin/bash ${../scripts/hydrix-package.sh} "$@"
  '';

  hydrix = pkgs.writeShellApplication {
    name = "hydrix";
    runtimeInputs = [pkgs.jq pkgs.coreutils pkgs.gnugrep pkgs.diffutils pkgs.git pkgs.findutils pkgs.fontconfig pkgs.util-linux];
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
        update [target] [options] preview a flake update: the inputs that move, Hydrix
                                  news, changed defaults, new warnings, package versions
            -i, --input <name>    the input to update (default hydrix; repeatable)
            -a, --all             every input
            --apply               after the preview, write the new lock to flake.lock
        diff <component> [--upstream]
                                  a forked component: your edits since you forked it, or
                                  (--upstream) what Hydrix changed since then
        fork [component]          copy a Hydrix component into local/<component>/, which
                                  then replaces it; without a name, list the components
        unfork <component>        go back to Hydrix's copy (the fork moves to .bak)
        merge <component>         three-way merge of Hydrix's changes into your fork
                                  (conflict markers where both changed; old fork in .bak)
        restore <component>       replace the fork with Hydrix's copy now, stay forked
                                  (old fork in .bak)
        config list [app|path]    the config files Hydrix writes: declared, edited (by
                                  you since the last rebuild), .bak, adopted
        config diff [app|path]    your edits, and the .bak copies, against the declared file
        config adopt <app|path> [--bak]
                                  copy the live file (or its .bak) into local/files/<app>/,
                                  which then replaces Hydrix's version
        news [--all|--list]       Hydrix news (hydrix-news; --since DATE|Nd filters)
        package <command>         packages built in VMs: list, review, pull, status,
                                  remove (hydrix package help)
        font try <package> [family] [--size N]
                                  try a nixpkgs font without a rebuild: fetch it, list its
                                  families, open a terminal in it (private fontconfig) and
                                  print the settings for your config
        font list                 font packages in your nixpkgs (what try completes)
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
        if [ -n "''${1:-}" ] && component_path "$1" >/dev/null 2>&1; then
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
          [[ "$n" =~ ^[A-Za-z0-9_-]+$ ]] || { echo "hydrix update: not an input name: $n" >&2; exit 2; }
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
            diff -rq "$dir/local/.base/$n" "$new_src/$(component_path "$n")" >/dev/null 2>&1 \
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

      # The Hydrix source the config is locked to, and its revision (rev or narHash).
      hydrix_source() {
        quiet nix eval --raw --impure --expr "(builtins.getFlake \"$1\").inputs.hydrix.outPath"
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

      # Sets name, rel, dir, fork, base, and upstream (Hydrix's copy now).
      component_setup() {
        name="''${1:?component name needed (hydrix fork lists them)}"
        rel=$(component_path "$name")
        dir=$(flake_dir)
        fork="$dir/local/$name"
        base="$dir/local/.base/$name"
        echo "Resolving the locked Hydrix..." >&2
        upstream="$(hydrix_source "$dir")/$rel"
        [ -d "$upstream" ] || { echo "hydrix: $rel is not in the locked Hydrix" >&2; exit 1; }
      }
      require_fork() {
        [ -d "$fork" ] || { echo "hydrix: $name is not forked (hydrix fork $name)" >&2; exit 1; }
        [ -d "$base" ] || { echo "hydrix: local/.base/$name is missing: no base to compare with" >&2; exit 1; }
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
        local m="$1" want="''${2:-}" app rel src
        want="''${want#"$HOME"/}"
        want="''${want#\~/}"
        while IFS=$'\t' read -r app rel src; do
          if [ -z "$want" ] || [ "$want" = "$app" ] || [ "$want" = "$rel" ]; then
            printf '%s\t%s\t%s\n' "$app" "$rel" "$src"
          fi
        done <"$m"
      }

      cmd_config_list() {
        local m dir app rel src f state notes
        m=$(config_manifest)
        dir=$(flake_dir)
        while IFS=$'\t' read -r app rel src; do
          f="$HOME/$rel"
          if [ ! -e "$f" ]; then state=missing
          elif cmp -s "$src" "$f"; then state=declared
          else state=edited
          fi
          notes=""
          [ -e "$f.bak" ] && notes+="  .bak"
          [ -e "$dir/local/files/$app/$rel" ] && notes+="  adopted"
          printf '%-10s %-9s ~/%s%s\n' "$app" "$state" "$rel" "$notes"
        done < <(config_select "$m" "''${1:-}")
      }

      cmd_config_diff() {
        local m app rel src f any=0
        m=$(config_manifest)
        while IFS=$'\t' read -r app rel src; do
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

      cmd_config_adopt() {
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
        while IFS=$'\t' read -r app rel src; do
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

      cmd_fork() {
        local name rel dir fork base upstream n
        if [ -z "''${1:-}" ]; then
          dir=$(flake_dir)
          for n in $(component_names); do
            if [ -d "$dir/local/$n" ]; then
              echo "$n  forked (base $(sed -n 's/^base=//p' "$dir/local/$n/.hydrix-fork" 2>/dev/null | cut -c1-12))"
            else
              echo "$n  Hydrix's"
            fi
          done
          return
        fi
        component_setup "$1"
        [ -e "$fork" ] && { echo "hydrix: local/$name exists already" >&2; exit 1; }
        copy_tree "$upstream" "$fork"
        rm -rf "$base"
        copy_tree "$upstream" "$base"
        write_fork_record "$fork" "$name" "$rel" "$(hydrix_revision "$dir")"
        echo "Forked $name into local/$name (Hydrix's copy is no longer used)."
        echo "Edit it, then: git add local && rebuild"
      }

      cmd_unfork() {
        local name rel dir fork base upstream bak
        name="''${1:?component name needed}"
        component_path "$name" >/dev/null
        dir=$(flake_dir)
        fork="$dir/local/$name"
        [ -d "$fork" ] || { echo "hydrix: $name is not forked" >&2; exit 1; }
        bak=$(backup_name "$fork")
        mv "$fork" "$bak"
        rm -rf "$dir/local/.base/$name"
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
        echo "Merged Hydrix's changes into local/$name; the fork before the merge is in ''${bak#"$dir"/}."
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
        echo "local/$name is Hydrix's copy again (still forked); your old fork is in ''${bak#"$dir"/}."
        echo "Then: git add -A local && rebuild"
      }

      cmd_font_try() {
        local attr="" family="" size="" dir name info drv out tmp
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
        dir=$(flake_dir)
        name=$(resolve_target host)
        # The package from this system's own nixpkgs, evaluated offline.
        info=$(quiet nix eval --offline --no-write-lock-file --json "$dir#nixosConfigurations.$name" --apply \
          "c: let p = c.pkgs.lib.attrByPath (c.pkgs.lib.splitString \".\" \"$attr\") null c.pkgs; in
            if p == null || !(p ? drvPath) then null
            else { drv = p.drvPath; size = c.config.hydrix.graphical.font.size; }") || exit 1
        if [ "$info" = null ]; then
          echo "hydrix font try: no package $attr in this system's nixpkgs" >&2
          mapfile -t near < <(cmd_font_list 2>/dev/null | grep -i -F -- "''${attr%%[-_.]*}" | head -n 8)
          if [ ''${#near[@]} -gt 0 ]; then
            echo "Did you mean:" >&2
            printf '  %s\n' "''${near[@]}" >&2
          else
            echo "hydrix font list shows the font packages; search.nixos.org has the rest" >&2
          fi
          exit 1
        fi
        drv=$(jq -r .drv <<<"$info")
        [ -n "$size" ] || size=$(jq -r .size <<<"$info")
        if ! out=$(nix-store --realise "$drv" 2>/dev/null | head -n 1) || [ -z "$out" ]; then
          if command -v shard >/dev/null; then
            echo "Fetching $attr through the builder VM..."
            shard builder fetch "$drv" || exit 1
          fi
          out=$(nix-store --realise "$drv" | head -n 1) || {
            echo "hydrix font try: could not fetch $attr (offline? hostnet on, or the builder)" >&2
            exit 1
          }
        fi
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
      (layers/common.nix):

        hydrix.graphical.font = {
          family = "$family";
          package = pkgs.$attr;
          size = $size;
        };

      Every size follows font.size; then rebuild (and shard -r <vm> for VMs).
      EOF
      }

      # Font packages in this system's nixpkgs, by name (fonts, mono, code, nerd-fonts.*, ...),
      # for completion and suggestions; cached per flake.lock.
      cmd_font_list() {
        local dir name cache
        dir=$(flake_dir)
        name=$(resolve_target host)
        cache="''${XDG_CACHE_HOME:-$HOME/.cache}/hydrix/font-packages-$(sha256sum "$dir/flake.lock" | cut -c1-16)"
        if [ ! -s "$cache" ]; then
          mkdir -p "$(dirname "$cache")"
          quiet nix eval --offline --no-write-lock-file --raw "$dir#nixosConfigurations.$name.pkgs" --apply '
            p: let
              word = "(.*[-_])?(font|fonts|mono|code|plex|iosevka|sans|serif|ttf|otf|terminus|gohufont|spleen|monaspace|maple)([-_].*)?";
              top = builtins.filter (n: builtins.match word n != null) (builtins.attrNames p);
              nerd = map (n: "nerd-fonts." + n) (builtins.filter (n: n != "recurseForDerivations") (builtins.attrNames p.nerd-fonts));
            in builtins.concatStringsSep "\n" (top ++ nerd) + "\n"' > "$cache.tmp" && mv "$cache.tmp" "$cache"
        fi
        cat "$cache"
      }

      cmd_font() {
        case "''${1:-}" in
          try) shift; cmd_font_try "$@" ;;
          list) cmd_font_list ;;
          *) echo "usage: hydrix font try <nixpkgs package> [family] [--size N] | hydrix font list" >&2; exit 2 ;;
        esac
      }

      case "''${1:-}" in
        diff) shift; cmd_diff "$@" ;;
        fork) shift; cmd_fork "$@" ;;
        unfork) shift; cmd_unfork "$@" ;;
        merge) shift; cmd_merge "$@" ;;
        restore) shift; cmd_restore "$@" ;;
        update) shift; cmd_update "$@" ;;
        config) shift; cmd_config "$@" ;;
        news) shift; exec hydrix-news "$@" ;;
        font) shift; cmd_font "$@" ;;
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
    complete -c hydrix -n '__hydrix_at 0' -a fork -d 'Copy a Hydrix component into local/'
    complete -c hydrix -n '__hydrix_at 0' -a unfork -d "Back to Hydrix's copy"
    complete -c hydrix -n '__hydrix_at 0' -a merge -d "Merge Hydrix's changes into a fork"
    complete -c hydrix -n '__hydrix_at 0' -a restore -d "Replace a fork with Hydrix's copy"
    complete -c hydrix -n '__hydrix_at 0' -a config -d 'Config files Hydrix writes'
    complete -c hydrix -n '__hydrix_at 0' -a news -d 'Hydrix news'
    complete -c hydrix -n '__hydrix_at 0' -a package -d 'Packages built in VMs'
    complete -c hydrix -n '__hydrix_at 0' -a font -d 'Try a font'
    complete -c hydrix -n '__hydrix_at 0' -a help -d 'Usage'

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
        complete -c hydrix -n "__hydrix_at 1 $c" -a "$components"
    end

    complete -c hydrix -n '__hydrix_at 1 config' -a list -d 'Declared, edited, .bak, adopted'
    complete -c hydrix -n '__hydrix_at 1 config' -a diff -d 'Your edits against the declared file'
    complete -c hydrix -n '__hydrix_at 1 config' -a adopt -d 'Copy a live file into local/files/'
    complete -c hydrix -n '__fish_seen_subcommand_from adopt' -l bak -d 'Adopt the .bak copy'

    complete -c hydrix -n '__fish_seen_subcommand_from news' -l all -d 'Every entry'
    complete -c hydrix -n '__fish_seen_subcommand_from news' -l list -d 'One line each'
    complete -c hydrix -n '__fish_seen_subcommand_from news' -l since -x -d 'DATE or Nd'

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
    environment.systemPackages = [hydrix completion];
  };
}
