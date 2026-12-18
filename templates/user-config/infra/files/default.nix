# Filesharing infra VM - relay for encrypted inter-VM file transfers
#
# Implementation lives in Hydrix (vm/microvm/infra/files-relay.nix, hydrix.files.relay).
# Streams ciphertext directly between source and destination VMs on port 8888;
# holds no key and stores nothing (ephemeral tmpfs root).
{...}: let
  usbSandboxMeta = import ../usb-sandbox/meta.nix;
  hostsyncMeta = import ../hostsync/meta.nix;
in {
  hydrix.files.relay = {
    enable = true;
    meta = import ./meta.nix;
    profilesDir = ../../profiles;
    tasksFile = ../../tasks/slots.nix;

    # Non-profile infra VMs participating in file transfers
    extraInterfaces = {
      "usb-sandbox" = {
        tap = "mv-files-usb";
        mac = "02:00:00:02:6d:02";
        subnet = usbSandboxMeta.subnet;
      };
      "hostsync" = {
        tap = "mv-files-hsy";
        mac = "02:00:00:02:d6:02";
        subnet = hostsyncMeta.subnet;
      };
    };
  };
}
