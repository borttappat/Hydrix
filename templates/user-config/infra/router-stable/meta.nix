# Infrastructure VM: immutable fallback router (auto-starts if main router fails)
# CID 201 (matches microvm-router-stable.nix; reserved)
# Uses mkMicrovmRouterStable (not mkInfraVm) - builtinVm = true
{
  vsockCid   = 201;
  workspace  = 10;
  label      = "ROUTER";
  hasDisplay = false;
  builtinVm  = true;
}
