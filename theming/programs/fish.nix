# Fish Shell - Framework Integration
#
# Provides: pywal color sequences, fzf/zoxide integration, Ctrl+R history,
# vi key bindings (gated by hydrix.graphical.fish.viKeyBindings),
# isolated-host git wrapper (host only), and the __save_last_dir plumbing.
#
# Defaults a config replaces or adds to: abbreviations (hydrix.graphical.fish.abbreviations),
# colors and cursor (hydrix.graphical.fish.theme), a few functions (mkcd, extract,
# toggle_vim_mode), Ctrl+Z (fg), double Escape (sudo the last command), and on a host without
# SDDM the Hyprland session from a tty1 login.
{
  config,
  lib,
  pkgs,
  ...
}: let
  username = config.hydrix.username;
  vmType = config.hydrix.vmType;
  isHost = config.hydrix.isHost;
  fishCfg = config.hydrix.graphical.fish;
  # SDDM starts the session itself (its Hydrix entry runs hyprland-launch).
  hyprlandSession = isHost && config.hydrix.hyprland.enable && !config.hydrix.sddm.enable;
in {
  config = lib.mkIf config.hydrix.graphical.enable {
    # No completions generated from man pages at build time: one derivation per system package,
    # rebuilt whenever fish, python or stdenv changes. fish_update_completions brings the rest
    # back at runtime, into ~/.cache.
    programs.fish.generateCompletions = lib.mkOverride 1100 false;

    home-manager.users.${username} = {
      pkgs,
      config,
      lib,
      ...
    }: let
      # fzf and zoxide's fish integrations, generated once at build time and sourced, instead of
      # running `fzf --fish` and `zoxide init fish` in every new shell (each a program start,
      # slow over the VMs' virtiofs store). Follows the home-manager settings it replaces.
      integrations = pkgs.runCommand "hydrix-fish-integrations.fish" {} ''
        touch $out
        ${lib.optionalString config.programs.fzf.enable "${lib.getExe config.programs.fzf.package} --fish >> $out"}
        ${lib.optionalString config.programs.zoxide.enable
          "${lib.getExe config.programs.zoxide.package} init fish ${lib.escapeShellArgs config.programs.zoxide.options} >> $out"}
      '';

      # Plain writable files (hydrix.configFiles), not home-manager's store symlinks.
      fishFileNames =
        ["fish/config.fish"]
        ++ map (n: "fish/functions/${n}.fish")
        (builtins.attrNames config.programs.fish.functions);
    in {
      programs.fish = {
        enable = lib.mkDefault true;

        shellAbbrs = lib.mapAttrs (_: lib.mkDefault) fishCfg.abbreviations;

        # The generated config.fish lives in $HOME, which break-glass shares with the
        # host but has no Hyprland: start it only where hyprland-launch exists.
        loginShellInit = lib.mkIf hyprlandSession ''
          if test "$XDG_VTNR" = "1"; and command -q hyprland-launch
            exec hyprland-launch
          end
        '';

        shellInit = ''
          # Disable greeting
          set -g fish_greeting

          ${lib.optionalString isHost ''
            # Apply pywal colors to terminal (host only)
            # VMs use alacritty's live_config_reload via colors-runtime.toml instead
            if test -f ~/.cache/wal/sequences
              cat ~/.cache/wal/sequences
              # Clear OSC 12 so Alacritty uses [colors.cursor] and [colors.vi_mode_cursor].
              printf '\033]112\007'
            end
          ''}
        '';

        interactiveShellInit = lib.mkMerge [
          (lib.mkBefore "source ${integrations}")
          ''
            # Blank line between prompts (skip before first)
            function __add_newline --on-event fish_prompt
              if set -q __first_prompt_done
                echo
              else
                set -g __first_prompt_done 1
              end
            end

            # fzf colors from pywal (transparent bg, terminal palette)
            if test -f ~/.cache/wal/colors
              set -l colors (head -9 ~/.cache/wal/colors)
              set -gx FZF_DEFAULT_OPTS "--color=fg:$colors[8],bg:-1,hl:$colors[5],fg+:$colors[8],bg+:$colors[9],hl+:$colors[5],info:$colors[7],prompt:$colors[5],pointer:$colors[6],marker:$colors[4],spinner:$colors[7],header:$colors[9]"
            end

            # Register directory save event handler
            functions -q __save_last_dir; or source ~/.config/fish/functions/__save_last_dir.fish

            ${lib.optionalString fishCfg.viKeyBindings "fish_vi_key_bindings"}

            ${fishCfg.theme}

            # Ctrl+Z: bring the last job back to the foreground
            bind \cz 'fg 2>/dev/null; commandline -f repaint'

            # Double Escape: the last command again, with sudo
            bind \e\e sudo_last_command
            bind -M insert \e\e sudo_last_command

            # Start in the directory the last shell left (__save_last_dir)
            if test -f /tmp/last_fish_dir
              read -l last_dir < /tmp/last_fish_dir
              test -d "$last_dir"; and cd "$last_dir"
            end

            # Source fzf bindings explicitly to ensure Ctrl+R is available
            if test -f ${pkgs.fzf}/share/fish/vendor_functions.d/fzf_key_bindings.fish
              source ${pkgs.fzf}/share/fish/vendor_functions.d/fzf_key_bindings.fish
            end

            # Ctrl+R history search in both vi modes
            bind -M insert \cr fzf-history-widget
            bind -M default \cr fzf-history-widget

            ${lib.optionalString isHost ''
              # Isolation-aware git wrapper: routes push/pull/fetch through git VM
              # whenever host internet is offline (gate stopped).
              function git --wraps git
                if contains -- $argv[1] push pull fetch
                  if not command -q hydrix-net-online; or not hydrix-net-online
                    set -l toplevel (command git rev-parse --show-toplevel 2>/dev/null)
                    if test -n "$toplevel"
                      set -l repo_name (basename $toplevel)
                      echo -e "\033[33m::\033[0m Host isolated (gate stopped) - routing through the git VM."
                      read -P "Use the git VM for $argv[1] $repo_name? [Y/n] " confirm
                      if test -z "$confirm" -o "$confirm" = Y -o "$confirm" = y
                        shard git $argv[1] $repo_name
                        return $status
                      else
                        echo "Cancelled."
                        return 1
                      end
                    end
                  end
                end
                command git $argv
              end

              # nix flake update while isolated: ~/hydrix-config updates through the supply VM
              # (shard supply update, same input names); anything else says why it cannot.
              function nix --wraps nix
                if test "$argv[1]" = flake -a "$argv[2]" = update
                  if not command -q hydrix-net-online; or not hydrix-net-online
                    set -l flake $PWD
                    set -l inputs
                    set -l plain 1
                    set -l rest $argv[3..-1]
                    set -l i 1
                    while test $i -le (count $rest)
                      switch $rest[$i]
                        case --flake
                          set i (math $i + 1)
                          set flake $rest[$i]
                        case '-*'
                          set plain 0
                        case '*'
                          set -a inputs $rest[$i]
                      end
                      set i (math $i + 1)
                    end
                    set flake (string replace -r '^(path:|git\+file://)' "" -- $flake)
                    set -l target (realpath -- $flake 2>/dev/null)
                    set -l config (realpath -- ~/hydrix-config 2>/dev/null)
                    if test $plain = 1 -a -n "$target" -a "$target" = "$config"
                      echo -e "\033[33m::\033[0m Host isolated (gate stopped) - updating through the supply VM."
                      read -P "Use the supply VM for nix flake update $inputs? [Y/n] " confirm
                      if test -z "$confirm" -o "$confirm" = Y -o "$confirm" = y
                        shard supply update $inputs
                        return $status
                      end
                      echo "Cancelled."
                      return 1
                    end
                    echo -e "\033[33m::\033[0m Host isolated: only ~/hydrix-config, without extra flags, updates through the supply VM (shard supply update); otherwise hydrix isolate off first."
                  end
                end
                command nix $argv
              end
            ''}
          ''
        ];

        functions =
          {
            # Save current directory on PWD change (used by directory memory)
            __save_last_dir = {
              body = "echo $PWD > /tmp/last_fish_dir";
              onVariable = "PWD";
            };

            # Used by the double-Escape bind
            sudo_last_command = "commandline -r \"sudo $history[1]\"";

            mkcd = lib.mkDefault "mkdir -p $argv[1] && cd $argv[1]";

            toggle_vim_mode = lib.mkDefault ''
              if test "$fish_key_bindings" = "fish_vi_key_bindings"
                fish_default_key_bindings
                echo "Switched to default (emacs) key bindings"
              else
                fish_vi_key_bindings
                echo "Switched to vi key bindings"
              end
            '';

            extract = lib.mkDefault ''
              if test -f $argv[1]
                switch $argv[1]
                  case '*.tar.bz2' ; tar xjf $argv[1]
                  case '*.tar.gz'  ; tar xzf $argv[1]
                  case '*.tar.xz'  ; tar xJf $argv[1]
                  case '*.bz2'     ; bunzip2 $argv[1]
                  case '*.gz'      ; gunzip $argv[1]
                  case '*.tar'     ; tar xf $argv[1]
                  case '*.tbz2'    ; tar xjf $argv[1]
                  case '*.tgz'     ; tar xzf $argv[1]
                  case '*.zip'     ; unzip $argv[1]
                  case '*.Z'       ; uncompress $argv[1]
                  case '*.7z'      ; 7z x $argv[1]
                  case '*'         ; echo "Cannot extract '$argv[1]'"
                end
              else
                echo "'$argv[1]' is not a valid file"
              end
            '';
          }
          // lib.optionalAttrs isHost {
            # Router console shortcut (host-only infrastructure)
            rc = ''
              set _router_vm (jq -r '.routerVmName // "microvm-router"' /etc/hydrix/host-config.json 2>/dev/null; or echo "microvm-router")
              set _stable_vm (jq -r '.stableRouterVmName // "microvm-router-stable"' /etc/hydrix/host-config.json 2>/dev/null; or echo "microvm-router-stable")
              if systemctl is-active --quiet microvm@$_router_vm.service
                echo "Connecting to $_router_vm (Ctrl+] to disconnect)..."
                sudo socat -,rawer,escape=0x1d unix-connect:/var/lib/microvms/$_router_vm/console.sock
              else if systemctl is-active --quiet microvm@$_stable_vm.service
                echo "$_router_vm not running, falling back to $_stable_vm"
                echo "Connecting to $_stable_vm (Ctrl+] to disconnect)..."
                sudo socat -,rawer,escape=0x1d unix-connect:/var/lib/microvms/$_stable_vm/console.sock
              else
                echo "No router running. Start with:"
                echo "  sudo systemctl start microvm@$_router_vm"
              end
            '';
          };
      };

      # Zoxide (smart cd). Its fish integration is sourced from `integrations` above.
      programs.zoxide = {
        enable = lib.mkDefault true;
        enableFishIntegration = lib.mkDefault false;
      };

      # FZF (fuzzy finder) - colors set dynamically from pywal in interactiveShellInit. Its fish
      # integration is sourced from `integrations` above.
      programs.fzf = {
        enable = lib.mkDefault true;
        enableFishIntegration = lib.mkDefault false;
      };

      # Plain writable config.fish and functions/*.fish (editable between rebuilds;
      # rebuild restores them from the declared configuration).
      xdg.configFile = lib.genAttrs fishFileNames (_: {enable = lib.mkForce false;});

      hydrix.configFiles.files = lib.listToAttrs (map (name: {
          name = ".config/${name}";
          value = {
            source = config.xdg.configFile.${name}.source;
            app = "fish";
          };
        })
        fishFileNames);
    };
  };
}
