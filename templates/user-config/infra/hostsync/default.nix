# Hostsync infra VM - secure host file inbox
#
# Implementation lives in Hydrix (vm/microvm/infra/hostsync-agent.nix, hydrix.hostsync.agent).
# Receives encrypted transfers through the files VM and decrypts them into ~/vm-inbox on the host.
{...}: {
  hydrix.hostsync.agent = {
    enable = true;
    meta = import ./meta.nix;
    # hostDir = "/home/<user>/vm-inbox";   # DEFAULT: /home/${hydrix.username}/vm-inbox
    # memory = 256;                        # DEFAULT: 256 MB
  };
}
