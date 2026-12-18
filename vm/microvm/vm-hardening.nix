# Guest kernel hardening on the stock nixpkgs kernel (sysctls, boot parameters,
# and post-boot module lock). Imported automatically by microvm-profile-base.nix.
#
# Values use lib.mkDefault so a profile can loosen individual settings with a
# plain assignment (e.g. pentest for ptrace, io_uring, and extra boot.kernelModules).
# Sysctls apply on a live switch (shard -r); boot parameters and module lock on
# the next boot (shard -R).
{
  config,
  lib,
  ...
}: let
  cfg = config.hydrix.vmHardening;
in {
  options.hydrix.vmHardening = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Apply guest kernel hardening sysctls, boot parameters, and post-boot module lock.";
    };

    lockModules = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Stop all kernel module loading once boot has finished (kernel.modules_disabled=1, until
        the next boot). Modules needed later (hotplugged devices, services started on demand)
        go in boot.kernelModules so they are loaded before the lock.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    boot.kernel.sysctl = {
      "kernel.kptr_restrict" = lib.mkOverride 900 2;
      "kernel.dmesg_restrict" = lib.mkDefault 1;
      "kernel.perf_event_paranoid" = lib.mkDefault 2;
      "kernel.unprivileged_bpf_disabled" = lib.mkDefault 1;
      "net.core.bpf_jit_harden" = lib.mkDefault 2;
      "kernel.yama.ptrace_scope" = lib.mkDefault 2;
      "kernel.io_uring_disabled" = lib.mkDefault 2;
      "kernel.sysrq" = lib.mkOverride 900 0;
      "dev.tty.ldisc_autoload" = lib.mkDefault 0;
      "vm.unprivileged_userfaultfd" = lib.mkDefault 0;
      "fs.protected_fifos" = lib.mkDefault 2;
      "fs.protected_regular" = lib.mkDefault 2;
      "fs.suid_dumpable" = lib.mkDefault 0;
    };

    security.protectKernelImage = lib.mkDefault true;

    boot.kernelParams = [
      "slab_nomerge"
      "page_alloc.shuffle=1"
      "vsyscall=none"
      "debugfs=off"
    ];

    boot.kernelModules = lib.mkIf cfg.lockModules (
      lib.optionals config.virtualisation.docker.enable [
        "bridge"
        "br_netfilter"
        "veth"
        "overlay"
        "nf_conntrack"
        "nf_nat"
        "nft_compat"
        "nft_chain_nat"
        "nft_masq"
        "nft_ct"
        "xt_MASQUERADE"
        "xt_conntrack"
        "xt_addrtype"
        "xt_nat"
        "xt_tcpudp"
        "xt_comment"
        "xt_multiport"
      ]
      ++ lib.optionals config.services.tailscale.enable [
        "tun"
        "nft_compat"
        "nft_chain_nat"
        "nft_masq"
        "xt_mark"
        "xt_connmark"
        "xt_conntrack"
        "xt_MASQUERADE"
        "xt_comment"
      ]
    );

    # Same as NixOS's security.lockKernelModules, without the boot.kernelModules entries it
    # adds for every fileSystems type ("tmpfs" is not a module).
    systemd.services.disable-kernel-module-loading = lib.mkIf cfg.lockModules {
      description = "Disable kernel module loading";
      wants = ["systemd-udevd.service"];
      wantedBy = [config.systemd.defaultUnit];
      after = [
        "firewall.service"
        "nftables.service"
        "systemd-modules-load.service"
        config.systemd.defaultUnit
      ];
      unitConfig.ConditionPathIsReadWrite = "/proc/sys/kernel";
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        TimeoutSec = 180;
      };
      script = ''
        ${config.systemd.package}/bin/udevadm settle
        echo -n 1 >/proc/sys/kernel/modules_disabled
      '';
    };
  };
}
