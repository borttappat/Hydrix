# Git VM agent (hydrix.git.agent): pushes, pulls and fetches the host's clones on the
# host's command, from an isolated host too (the VM reaches GitHub through the router).
#
# Repos: every hydrix.repos.entries entry with push = true, shared from its host path at
# /mnt/repos/<name> (uid-squashed to the host user, no mknod/setfcap). Credentials: the
# GitHub SSH key the host stages into /mnt/vm-secrets/ssh (hydrix.secrets.github.vms), copied
# fresh on every boot; or `gh auth login` with hydrix.git.gh.enable.
#
# vsock 14512 (one command per connection, from `shard git`):
#   CLONE|PUSH|PULL|FETCH|STATUS <repo>, REPOS, PING
#   FORCECHECK <repo> [<branch>], FORCEPUSH <repo> <branch> <remote sha|none>: history
#   rewrites only. FORCECHECK fetches and reports what a force push would replace;
#   FORCEPUSH pushes with a lease on exactly that remote head, so commits that reach the
#   remote in between are never overwritten.
# CLONE fills the host's empty directory for a declared repo: the host holds no GitHub
# credential, so this is how shard git ensure clones. The VM never commits: commits are made on
# the host, this VM only moves them.
# vsock 14513: BUSY/IDLE, answers only once the network is up (the host's readiness gate).
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hydrix.git;
  repos = lib.filterAttrs (_: e: e.push) config.hydrix.repos.entries;
  repoNames = lib.attrNames repos;

  # name|url per repo for CLONE (sshUrl first: the key is what this VM authenticates with).
  cloneUrls = pkgs.writeText "git-clone-urls" (lib.concatStrings (lib.mapAttrsToList (name: e: let
    url =
      if e.sshUrl != null
      then e.sshUrl
      else e.url;
  in
    lib.optionalString (url != null) "${name}|${url}\n")
  repos));

  gitHandler = pkgs.writeShellScript "git-vsock-handler" ''
    export PATH="${lib.makeBinPath (with pkgs; [coreutils git openssh glibc.bin util-linux])}:$PATH"
    export HOME="/home/git"

    read -r cmd rest

    # Only declared repos, by exact name.
    repo_dir() {
      local known=""
      for name in ${lib.escapeShellArgs repoNames}; do
        [ "$name" = "$1" ] && known=1
      done
      if [ -z "$known" ]; then echo "ERROR repo not found: $1"; exit 0; fi
      repo_path="/mnt/repos/$1"
      if [ ! -d "$repo_path/.git" ]; then echo "ERROR not a git repo yet: $1"; exit 0; fi
      cd "$repo_path" || { echo "ERROR cannot enter $1"; exit 0; }
    }

    # A branch without an upstream (a fresh config's first push) pushes to origin and
    # tracks it from then on.
    push() {
      if git rev-parse --abbrev-ref --symbolic-full-name '@{u}' >/dev/null 2>&1; then
        git push 2>&1
      else
        git push -u origin HEAD 2>&1
      fi
    }

    # A local branch to push: the named one, or the checked-out one.
    pick_branch() {
      branch="$1"
      if [ -z "$branch" ]; then
        branch=$(git branch --show-current 2>/dev/null)
        [ -n "$branch" ] || { echo "ERROR no branch checked out: name one"; exit 0; }
      fi
      case "$branch" in
        -*|*[!A-Za-z0-9._/-]*) echo "ERROR invalid branch name: $branch"; exit 0 ;;
      esac
      if ! git check-ref-format --branch "$branch" >/dev/null 2>&1 \
        || ! git rev-parse --verify --quiet "refs/heads/$branch" >/dev/null; then
        echo "ERROR branch not found: $branch"
        exit 0
      fi
    }

    case "$cmd" in
      FORCECHECK)
        read -r repo branch extra <<< "$rest"
        if [ -n "$extra" ] || [ -z "$repo" ]; then echo "ERROR usage: FORCECHECK <repo> [<branch>]"; exit 0; fi
        repo_dir "$repo"
        pick_branch "$branch"
        echo "OK checking $repo $branch"
        line=$(git ls-remote origin "refs/heads/$branch" 2>&1) || { echo "$line"; echo "ERROR cannot reach origin"; exit 0; }
        remote=$(printf '%s\n' "$line" | head -n 1 | cut -f 1)
        local_sha=$(git rev-parse "refs/heads/$branch")
        echo "BRANCH $branch"
        echo "LOCAL $local_sha"
        if [ -z "$remote" ]; then
          echo "REMOTE none"
          echo "DROP 0"
        else
          echo "REMOTE $remote"
          if ! git cat-file -e "$remote^{commit}" 2>/dev/null; then
            git fetch --quiet origin "refs/heads/$branch" 2>&1 || { echo "ERROR fetch failed"; exit 0; }
          fi
          echo "DROP $(git rev-list --count "refs/heads/$branch..$remote")"
          git log --format='DROPPED %h %s' -10 "refs/heads/$branch..$remote" 2>&1
        fi
        echo "DONE"
        ;;
      FORCEPUSH)
        read -r repo branch expect extra <<< "$rest"
        if [ -n "$extra" ] || [ -z "$expect" ]; then echo "ERROR usage: FORCEPUSH <repo> <branch> <remote sha|none>"; exit 0; fi
        repo_dir "$repo"
        pick_branch "$branch"
        case "$expect" in
          none) lease="" ;;
          *[!0-9a-f]*) echo "ERROR invalid remote sha: $expect"; exit 0 ;;
          *) [ ''${#expect} -eq 40 ] || { echo "ERROR invalid remote sha: $expect"; exit 0; }; lease="$expect" ;;
        esac
        echo "OK force-pushing $repo $branch"
        if git push --force-with-lease="refs/heads/$branch:$lease" origin \
          "refs/heads/$branch:refs/heads/$branch" 2>&1; then
          echo "DONE"
        else
          echo "ERROR force push refused or failed (the remote moved since the check? run it again)"
        fi
        ;;
      PUSH)
        # PUSH <repo> [<branch>]: a named branch goes to the same name on origin, whatever is
        # checked out (a release branch moved with `git branch -f`). Never forced.
        read -r repo branch extra <<< "$rest"
        if [ -n "$extra" ]; then echo "ERROR usage: PUSH <repo> [<branch>]"; exit 0; fi
        repo_dir "$repo"
        if [ -z "$branch" ]; then
          echo "OK pushing $repo"
          if push; then echo "DONE"; else echo "ERROR push failed"; fi
        else
          case "$branch" in
            -*|*[!A-Za-z0-9._/-]*) echo "ERROR invalid branch name: $branch"; exit 0 ;;
          esac
          if ! git check-ref-format --branch "$branch" >/dev/null 2>&1 \
            || ! git rev-parse --verify --quiet "refs/heads/$branch" >/dev/null; then
            echo "ERROR branch not found: $branch"
            exit 0
          fi
          echo "OK pushing $repo $branch"
          if git push origin "refs/heads/$branch:refs/heads/$branch" 2>&1; then echo "DONE"; else echo "ERROR push failed"; fi
        fi
        ;;
      PULL)
        repo_dir "$rest"
        echo "OK pulling $rest"
        # Fast-forward only: a merge would be a commit made here. Diverged branches are joined
        # on the host (shard git fetch, then merge or rebase there). A branch without an
        # upstream (a config the installer shipped) pulls the same branch from origin and
        # tracks it from then on, as push does.
        if ! git rev-parse --abbrev-ref --symbolic-full-name '@{u}' >/dev/null 2>&1; then
          branch=$(git branch --show-current 2>/dev/null)
          [ -n "$branch" ] || { echo "ERROR no branch checked out"; exit 0; }
          git config "branch.$branch.remote" origin
          git config "branch.$branch.merge" "refs/heads/$branch"
        fi
        if git pull --ff-only 2>&1; then
          echo "DONE"
        else
          echo "ERROR pull failed (not a fast-forward? shard git fetch $rest, then merge or rebase on the host)"
        fi
        ;;
      FETCH)
        repo_dir "$rest"
        echo "OK fetching $rest"
        if git fetch --all 2>&1; then echo "DONE"; else echo "ERROR fetch failed"; fi
        ;;
      STATUS)
        repo_dir "$rest"
        echo "OK status for $rest"
        echo "--- git status ---"
        git status --short 2>&1
        echo "--- recent commits ---"
        git log --oneline -5 2>&1
        echo "--- remote ---"
        git remote -v 2>&1
        echo "DONE"
        ;;
      REPOS)
        echo "OK available repos"
        for name in ${lib.escapeShellArgs repoNames}; do
          repo_path="/mnt/repos/$name"
          if [ -d "$repo_path/.git" ]; then
            branch=$(cd "$repo_path" && git branch --show-current 2>/dev/null || echo "unknown")
            echo "  $name ($branch)"
          else
            echo "  $name (not a git repo)"
          fi
        done
        echo "DONE"
        ;;
      CLONE)
        # Into the host's empty directory only: never over an existing clone or files.
        repo_path="/mnt/repos/$rest"
        known=""
        for name in ${lib.escapeShellArgs repoNames}; do
          [ "$name" = "$rest" ] && known=1
        done
        if [ -z "$known" ]; then echo "ERROR repo not found: $rest"; exit 0; fi
        url=""
        while IFS='|' read -r n u; do
          [ "$n" = "$rest" ] && url="$u"
        done < ${cloneUrls}
        if [ -z "$url" ]; then echo "ERROR no URL declared for $rest"; exit 0; fi
        # The share exists only if the host directory did when this VM started.
        if ! mountpoint -q "$repo_path"; then echo "ERROR $rest is not shared from the host yet (restart the git VM)"; exit 0; fi
        if [ -n "$(ls -A "$repo_path" 2>/dev/null)" ]; then echo "ERROR $rest is not empty on the host"; exit 0; fi
        echo "OK cloning $rest"
        if git clone --quiet "$url" "$repo_path" 2>&1; then echo "DONE"; else echo "ERROR clone failed"; fi
        ;;
      PING)
        echo "PONG"
        ;;
      *)
        echo "ERROR unknown command: $cmd"
        echo "Commands: CLONE <repo>, PUSH <repo>, PULL <repo>, FETCH <repo>, STATUS <repo>, REPOS, PING,"
        echo "  FORCECHECK <repo> [<branch>], FORCEPUSH <repo> <branch> <remote sha|none>"
        ;;
    esac
  '';

  statusHandler = pkgs.writeShellScript "git-status-handler" ''
    read -r cmd
    if ${pkgs.procps}/bin/pgrep -x "git" > /dev/null; then echo "BUSY"; else echo "IDLE"; fi
  '';

  motdLines =
    [
      ""
      "+-------------------------------------------------+"
      "|  HYDRIX GIT VM                                  |"
      "+-------------------------------------------------+"
      "|  Push/pull the host's repos, also when isolated |"
      "|                                                 |"
    ]
    ++ lib.optionals cfg.gh.enable [
      "|  First time:  gh auth login                     |"
    ]
    ++ [
      "|  Commands from host (via shard git):            |"
      "|    shard git repos          List repos          |"
      "|    shard git push <repo>    Push commits        |"
      "|    shard git pull <repo>    Pull changes        |"
      "|    shard git status <repo>  Show status         |"
      "+-------------------------------------------------+"
      ""
    ];
in {
  options.hydrix.git = {
    agent.enable = lib.mkEnableOption "the git VM agent (push/pull hydrix.repos entries for the host)";

    gh.enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Install the gh CLI in the git VM and give it a small persistent volume for its
        OAuth token, so `gh auth login` survives restarts. Off by default: push/pull only
        needs the SSH key, which is copied fresh from the host's secrets on every boot.
      '';
    };
  };

  config = lib.mkIf cfg.agent.enable {
    # Above the infra base default (mkDefault 1024), below a plain assignment in the VM file.
    microvm.mem = lib.mkOverride 900 2560;
    microvm.virtiofsd.threadPoolSize = 1;

    # GitHub's host keys are pinned, and only they count: the ssh config below refuses any
    # other key and ignores ~/.ssh/known_hosts. This VM moves every commit the host builds.
    programs.ssh.knownHosts = import ../../../shared/github-known-hosts.nix;

    microvm.shares =
      lib.mapAttrsToList (name: e: {
        tag = "repo-${name}";
        source = e.path;
        mountPoint = "/mnt/repos/${name}";
        proto = "virtiofs";
        posixAcl = false; # required by uid translation
        extraArgs = config.hydrix.microvm.ownedShareArgs;
      })
      repos;

    # Ephemeral apart from gh's token: the SSH key comes from the host on every boot.
    microvm.volumes = lib.mkForce (lib.optionals cfg.gh.enable [
      {
        image = "/var/lib/microvms/${config.networking.hostName}/gh-config.qcow2";
        mountPoint = "/var/lib/git/gh-config";
        size = 64;
        autoCreate = true;
      }
    ]);

    boot.kernelModules = ["vmw_vsock_virtio_transport"];

    users.users.git = {
      # Same uid as the host owner of its writable shares (uid translation).
      # No wheel/sudo: this user runs git against remote repositories.
      uid = config.hydrix.microvm.hostOwner.uid;
      isNormalUser = true;
      extraGroups = [];
      password = "git";
      home = "/home/git";
    };
    services.getty.autologinUser = "git";
    services.haveged.enable = true;

    environment.systemPackages = with pkgs; [git openssh socat vim] ++ lib.optionals cfg.gh.enable [gh];

    environment.etc."gitconfig".text = ''
      [safe]
      ${lib.concatMapStrings (n: "  directory = /mnt/repos/${n}\n") repoNames}[url "git@github.com:"]
        insteadOf = https://github.com/
    '';

    systemd.services.git-setup = {
      description = "Set up the git VM's SSH directory";
      wantedBy = ["multi-user.target"];
      after = ["local-fs.target"];
      before = ["git-vsock.service"];
      serviceConfig.Type = "oneshot";
      serviceConfig.RemainAfterExit = true;
      script = ''
        mkdir -p /var/lib/git/ssh
        ln -sfn /var/lib/git/ssh /home/git/.ssh

        ${lib.optionalString cfg.gh.enable ''
          mkdir -p /var/lib/git/gh-config /home/git/.config
          ln -sfn /var/lib/git/gh-config /home/git/.config/gh
          chown -R git:users /home/git/.config /var/lib/git/gh-config
        ''}
        if [ -f "/mnt/vm-secrets/ssh/id_ed25519" ]; then
          cp /mnt/vm-secrets/ssh/id_ed25519 /var/lib/git/ssh/
          chmod 600 /var/lib/git/ssh/id_ed25519
        fi
        if [ -f "/mnt/vm-secrets/ssh/id_ed25519.pub" ]; then
          cp /mnt/vm-secrets/ssh/id_ed25519.pub /var/lib/git/ssh/
          chmod 644 /var/lib/git/ssh/id_ed25519.pub
        fi

        cat > /var/lib/git/ssh/config << 'SSHEOF'
        Host github.com
          User git
          IdentityFile ~/.ssh/id_ed25519
          StrictHostKeyChecking yes
          UserKnownHostsFile /dev/null
        SSHEOF
        chmod 600 /var/lib/git/ssh/config
        chown -R git:users /var/lib/git/ssh
      '';
    };

    systemd.services.git-vsock = {
      description = "Git VM command server (vsock 14512)";
      wantedBy = ["multi-user.target"];
      # network-online.target so a git command never races DHCP.
      wants = ["network-online.target"];
      after = ["network-online.target" "git-setup.service"];
      serviceConfig = {
        Type = "simple";
        Restart = "always";
        RestartSec = 5;
        User = "git";
        Group = "users";
        NoNewPrivileges = true;
        PrivateTmp = true;
        ProtectSystem = "strict";
        ReadWritePaths = ["-/mnt/repos" "/home/git" "/var/lib/git"];
        InaccessiblePaths = ["-/mnt/vm-secrets"];
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        CapabilityBoundingSet = "";
        RestrictAddressFamilies = ["AF_INET" "AF_INET6" "AF_UNIX" "AF_VSOCK"];
        # -t: seconds socat keeps a command running after the host's request EOF; a clone of
        # a large repo takes minutes. The connection still closes as soon as git finishes.
        ExecStart = "${pkgs.socat}/bin/socat -t900 VSOCK-LISTEN:14512,reuseaddr,fork EXEC:${gitHandler}";
      };
    };

    systemd.services.git-status = {
      description = "Git VM status server (vsock 14513)";
      wantedBy = ["multi-user.target"];
      # The host's readiness poll treats an answer here as "safe to send a git command":
      # it must not come up before the guest has an address and DNS.
      wants = ["network-online.target"];
      after = ["network-online.target"];
      serviceConfig = {
        Type = "simple";
        Restart = "always";
        RestartSec = 5;
        User = "git";
        Group = "users";
        NoNewPrivileges = true;
        PrivateTmp = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        InaccessiblePaths = ["-/mnt/vm-secrets"];
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        CapabilityBoundingSet = "";
        RestrictAddressFamilies = ["AF_VSOCK"];
        ExecStart = "${pkgs.socat}/bin/socat VSOCK-LISTEN:14513,reuseaddr,fork EXEC:${statusHandler}";
      };
    };

    users.motd = lib.concatStringsSep "\n" motdLines;
  };
}
