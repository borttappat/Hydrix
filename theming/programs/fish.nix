# Fish Shell - Framework Integration
#
# Provides: pywal color sequences, fzf/zoxide integration, Ctrl+R history,
# vi key bindings (gated by hydrix.graphical.fish.viKeyBindings),
# lockdown git wrapper (host only), and the __save_last_dir plumbing.
#
# All abbreviations, colors, cursor settings, and user functions live in
# hydrix-config/modules/fish.nix.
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
in {
  config = lib.mkIf config.hydrix.graphical.enable {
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
    in {
      programs.fish = {
        enable = lib.mkDefault true;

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

            # Source fzf bindings explicitly to ensure Ctrl+R is available
            if test -f ${pkgs.fzf}/share/fish/vendor_functions.d/fzf_key_bindings.fish
              source ${pkgs.fzf}/share/fish/vendor_functions.d/fzf_key_bindings.fish
            end

            # Ctrl+R history search in both vi modes
            bind -M insert \cr fzf-history-widget
            bind -M default \cr fzf-history-widget

            ${lib.optionalString isHost ''
              # Isolation-aware git wrapper: routes push/pull/fetch through gitsync VM
              # whenever host internet is offline (hostroute stopped).
              function git --wraps git
                if contains -- $argv[1] push pull fetch
                  if not command -q hydrix-net-online; or not hydrix-net-online
                    set -l toplevel (command git rev-parse --show-toplevel 2>/dev/null)
                    if test -n "$toplevel"
                      set -l repo_name (basename $toplevel)
                      echo -e "\033[33m::\033[0m Host isolated (hostroute stopped) - routing through git-sync VM."
                      read -P "Use git-sync VM for $argv[1] $repo_name? [Y/n] " confirm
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

            # Used by double-Escape bind in user config
            sudo_last_command = "commandline -r \"sudo $history[1]\"";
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
      xdg.configFile = let
        fishFileNames =
          ["fish/config.fish"]
          ++ map (n: "fish/functions/${n}.fish")
          (builtins.attrNames config.programs.fish.functions);
      in
        lib.genAttrs fishFileNames (_: {enable = lib.mkForce false;});

      home.activation.fishConfig = lib.hm.dag.entryAfter ["writeBoundary"] ''
        ${lib.concatStringsSep "\n" (map (name: ''
            _dest="$HOME/.config/${name}"
            mkdir -p "$(dirname "$_dest")"
            [ -L "$_dest" ] && rm -f "$_dest"
            cat ${config.xdg.configFile.${name}.source} > "$_dest"
          '') (["fish/config.fish"]
            ++ map (n: "fish/functions/${n}.fish")
            (builtins.attrNames config.programs.fish.functions)))}
      '';
    };
  };
}
