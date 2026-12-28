# Tor VM identity — read by flake.nix at eval time
# All values here flow into vmRegistry → /etc/hydrix/vm-registry.json
{
  vsockCid  = 106;
  bridge    = "br-tor";
  tapId     = "mv-tor";
  routerTap = "mv-router-tor";  # ≤15 chars (Linux iface limit)
  subnet    = "192.168.106";     # /24 prefix — matches CID last octet
  workspace   = 6;
  label       = "TOR";
  # audio = true;          # host audio over vsock:14505 (speakers, microphone); off unless set
  storeTier = "profile";   # runs from the profile store tier, built by supply-profile
  focusBorder = "red";
  transferAccess = false;   # privacy: no transfer VM interface on this bridge; true to allow transfers

  mem  = 2304;             # ceiling, MB - balloon reclaims idle memory
  vcpu = 4;                # ceiling - generous headroom, balloons down properly when idle
  memLowFloorMb   = 2048;  # elastic daemon: resting point, window open but idle
  memFloorMb      = 1536;  # elastic daemon: absolute floor, no windows open
  cpuLowFloorPct  = 200;   # elastic daemon: CPU floor while RAM still deflating (50% of ceiling)
  cpuFloorPct     = 20;    # elastic daemon: true CPU floor once RAM settled
}
