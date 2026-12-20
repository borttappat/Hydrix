# Fish Shell - User Configuration
#
# Framework provides: pywal color sequences, fzf/zoxide integration, Ctrl+R,
# vi key bindings (hydrix.graphical.fish.viKeyBindings), lockdown git wrapper.
#
# This file sets: abbreviations, fish colors, cursor, key bindings, functions.
#
# programs.fish normally symlinks config.fish and every functions/*.fish file
# (including functions contributed by the Hydrix framework module, not just
# the ones declared below) into the read-only nix store. Every fish/* entry
# is converted to a plain writable file instead below, editable between
# rebuilds, like hyprland/eww. Rebuild restores them to the config
# below.
{
  config,
  lib,
  pkgs,
  ...
}: let
  username = config.hydrix.username;
  vmType = config.hydrix.vmType;
  isHost = config.hydrix.isHost;
in {
  config = lib.mkIf config.hydrix.graphical.enable {
    # vi key bindings on (framework default)
    hydrix.graphical.fish.viKeyBindings = lib.mkDefault true;

    # No completions generated from man pages at build time: one derivation per system
    # package (about 250 on the host), rebuilt whenever fish, python or stdenv changes. fish
    # and the packages bring their own for everything in daily use; the rest (coreutils,
    # alsa, virt-*, qemu-img, socat, nixos-rebuild, ...) come back at runtime with
    # fish_update_completions, into ~/.cache.
    programs.fish.generateCompletions = lib.mkDefault false;

    home-manager.users.${username} = {
      lib,
      pkgs,
      ...
    } @ hmArgs: {
      programs.fish = {
        loginShellInit = lib.optionalString isHost ''
          if test "$XDG_VTNR" = "1"
            exec hyprland-launch
          end
        '';

        interactiveShellInit = ''
          # Fish syntax colors
          set -g fish_color_autosuggestion 555 brblack
          set -g fish_color_cancel -r
          set -g fish_color_command blue
          set -g fish_color_comment red
          set -g fish_color_cwd green
          set -g fish_color_cwd_root red
          set -g fish_color_end green
          set -g fish_color_error brred
          set -g fish_color_escape brcyan
          set -g fish_color_history_current --bold
          set -g fish_color_host normal
          set -g fish_color_host_remote yellow
          set -g fish_color_normal normal
          set -g fish_color_operator brcyan
          set -g fish_color_param cyan
          set -g fish_color_quote yellow
          set -g fish_color_redirection cyan --bold
          set -g fish_color_search_match --background=111
          set -g fish_color_selection white --bold --background=brblack
          set -g fish_color_status red
          set -g fish_color_user brgreen
          set -g fish_color_valid_path --underline
          set -g fish_pager_color_completion normal
          set -g fish_pager_color_description B3A06D yellow -i
          set -g fish_pager_color_prefix cyan --bold --underline
          set -g fish_pager_color_progress brwhite --background=cyan
          set -g fish_pager_color_selected_background -r

          # Vi mode cursor shapes
          set fish_cursor_default     underscore blink
          set fish_cursor_insert      underscore blink
          set fish_cursor_replace_one underscore blink
          set fish_cursor_visual      underscore blink

          # Ctrl+Z - bring last job to foreground
          bind \cz 'fg 2>/dev/null; commandline -f repaint'

          # Double-Escape - prepend sudo to last command
          bind \e\e sudo_last_command
          bind -M insert \e\e sudo_last_command

          # Directory memory - restore last working directory
          if test -f /tmp/last_fish_dir
            read -l last_dir < /tmp/last_fish_dir
            test -d "$last_dir"; and cd "$last_dir"
          end

        '';

        # Abbreviations for Hydrix's commands and this config, plus a few common ones.
        # Add your own here (`programs.fish.shellAbbrs`); profile-specific ones go in
        # the profile (profiles/pentest/tools.nix).
        shellAbbrs =
          {
            # Nix
            nsp = "nix-shell --run fish -p";
            nf = "nix search nixpkgs";
            nfu = "nix flake update --flake ${config.hydrix.paths.configDir}";
            nfuh = "nix flake update --flake ${config.hydrix.paths.configDir} hydrix";
            ncg = "sudo nix-collect-garbage -d";

            # This config
            hydrix = "cd ${config.hydrix.paths.configDir}";
            hyd = "cd ${config.hydrix.paths.configDir} && git status";
            flake = "$EDITOR ${config.hydrix.paths.configDir}/flake.nix";
            wp = "cd ${config.hydrix.paths.configDir}/wallpapers && ${config.hydrix.fileManager}";

            # Git
            gs = "git status";
            ga = "git add";
            gd = "git diff";
            gc = "git commit -m";
            gp = "git push";
            gl = "git log --oneline --graph --decorate -20";

            # bat in the terminal's (wal) colors
            bat = "bat --theme=ansi";

            # MicroVM & Hydrix CLIs
            s = "shard";
            sb = "shard builder";
            sbu = "shard builder update";
            hn = "hostnet";
            hbg = "hydrix-breakglass";
            hf = "focus";
          }
          // lib.optionalAttrs isHost {
            rb = "rebuild";
            w = "hyprland-launch";
            suspend = "systemctl suspend";
          };

        functions =
          {
            # cd and ls
            mkcd = "mkdir -p $argv[1] && cd $argv[1]";
            c = "cd $argv && ls";

            # Filtered listing
            sls = "ls | grep -i $argv";
            sl = "eza -Al --color=always --group-directories-first | grep -i $argv";

            # Python environment
            pyenv = "pyenvshell $argv";

            # Toggle vi/emacs mode
            toggle_vim_mode = ''
              if test "$fish_key_bindings" = "fish_vi_key_bindings"
                fish_default_key_bindings
                echo "Switched to default (emacs) key bindings"
              else
                fish_vi_key_bindings
                echo "Switched to vi key bindings"
              end
            '';

            # Sort files by extension into subdirs
            filesort = ''
              set -l target_dir $argv[1]
              if test -z "$target_dir"
                set target_dir .
              end
              if not test -d "$target_dir"
                echo "Error: $target_dir is not a directory"
                return 1
              end
              for file in $target_dir/*
                if not test -f "$file"
                  continue
                end
                set -l basename (basename $file)
                set -l ext (string match -r '\.[^.]+$' $basename | string sub -s 2)
                if test -n "$ext"
                  mkdir -p "$target_dir/$ext"
                  mv "$file" "$target_dir/$ext/"
                else
                  mkdir -p "$target_dir/no_extension"
                  mv "$file" "$target_dir/no_extension/"
                end
              end
              echo "Files sorted by extension in $target_dir"
            '';

            # Extract various archive formats
            extract = ''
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
          };
      };
    };
  };
}
