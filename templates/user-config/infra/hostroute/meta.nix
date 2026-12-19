# Infrastructure VM: rootless, ephemeral host-to-router gateway
# CID 218 — reserved, never use for profile VMs
# Uses mkMicrovmHostroute (not mkInfraVm) — builtinVm = true
{
  vsockCid   = 218;
  label      = "HOSTROUTE";
  hasDisplay = false;
  builtinVm  = true;

  tapBridges = {
    "mv-hostrt-in"  = "br-host";
    "mv-hostrt-out" = "br-mgmt";
  };
}
