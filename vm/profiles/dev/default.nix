# Dev Profile - Base configuration for development VMs
#
# This is the HYDRIX BASE profile - infrastructure only.
# MicroVMs use this directly (headless, waypipe forwarding).
#
# Services (Docker, etc.) and packages are configured in the user's
# hydrix-config/profiles/dev/.
{lib, ...}: {
  hydrix.vmType = lib.mkDefault "dev";
}
