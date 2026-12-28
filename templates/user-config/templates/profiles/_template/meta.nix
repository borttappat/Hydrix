# __NAME_CAP__ VM identity: read by flake.nix at eval time
# All values here flow into vmRegistry → /etc/hydrix/vm-registry.json
#
# Convention: vsockCid = subnet last octet = workspace number.
# hydrix profile new skips CIDs and subnets already in /etc/hydrix/vm-registry.json.
{
  vsockCid  = __CID__;
  bridge    = "__BRIDGE__";
  tapId     = "__TAP_ID__";
  routerTap = "__ROUTER_TAP__";  # ≤15 chars (Linux iface limit)
  subnet    = "__SUBNET__";      # /24 prefix, matches CID last octet
  workspace = __WORKSPACE__;
  label     = "__LABEL__";
  focusBorder = "__FOCUS_COLOR__";  # red, orange, yellow, green, cyan, blue, purple, pink, magenta
  notifyForward = false;  # true: forward VM notifications to host popups (vsock:14518)
  # packageSource = true;  # hydrix package: build software here and stage it for the host (needs persistence)
  # audio = true;          # host audio over vsock:14505 (speakers, microphone); off unless set
  storeTier = "profile";   # runs from the profile store tier, built by supply-profile (remove: host store)
  # transferAccess = false;  # keep the transfer VM off this bridge (no transfers in/out);
  #                        # the router then is the only way in (see allowedAccessTo)
  # usbPassthrough = true;           # accept USB devices (hydrix usb attach <busid> __NAME__)
  # usbDevices = [ "vvvv:pppp" ];    # attached at start and on replug (implies usbPassthrough)

  mem  = __MEM__;                       # ceiling, MB - balloon reclaims idle memory
  vcpu = __VCPU__;                      # ceiling
  memLowFloorMb   = __MEM_LOW_FLOOR__;  # elastic daemon: resting point, window open but idle
  memFloorMb      = __MEM_FLOOR__;      # elastic daemon: absolute floor, no windows open
  cpuLowFloorPct  = __CPU_LOW_FLOOR__;  # elastic daemon: CPU floor while RAM still deflating
  cpuFloorPct     = __CPU_FLOOR__;      # elastic daemon: true CPU floor once RAM settled
}
