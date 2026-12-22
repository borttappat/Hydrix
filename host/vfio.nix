# VFIO Configuration - PCI passthrough for router VM
#
# Reads from hydrix.hardware.vfio.*
{ config, lib, pkgs, ... }:

let
  cfg = config.hydrix;
  vfioCfg = cfg.hardware.vfio;
in {
  config = lib.mkIf (cfg.isHost && vfioCfg.enable) {
    # IOMMU kernel parameters
    boot.kernelParams = [
      # Intel's IOMMU is off unless asked for; AMD's is on by itself and ignores this
      "intel_iommu=on"
      "iommu=pt"
    ] ++ (map (id: "vfio-pci.ids=${id}") vfioCfg.pciIds);

    # vfio-pci in the initrd claims the pciIds devices before their drivers can load
    boot.initrd.kernelModules = ["vfio_pci" "vfio" "vfio_iommu_type1"];

    # VFIO kernel modules
    boot.kernelModules = [
      "vfio"
      "vfio_iommu_type1"
      "vfio_pci"
      "br_netfilter"
    ];

    # The passed-through card's own driver (passed to router VM)
    boot.blacklistedKernelModules = vfioCfg.blacklistedModules;

    # Disable bridge netfilter (prevents VM traffic being filtered by host iptables)
    boot.kernel.sysctl = {
      "net.bridge.bridge-nf-call-iptables" = 0;
      "net.bridge.bridge-nf-call-ip6tables" = 0;
      "net.bridge.bridge-nf-call-arptables" = 0;
    };
  };
}
