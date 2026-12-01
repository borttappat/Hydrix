# Docker in a profile VM, opt-in (hydrix.microvm.docker.enable), started on demand:
# sudo systemctl start docker. No docker group: it is root without a password, so docker
# runs through sudo.
#
# The VM's root is tmpfs, so /var/lib/docker gets its own persistent volume (images survive
# restarts and stay out of RAM). With an encrypted home, Docker's data goes to /home/.docker
# inside the LUKS volume instead: a separate plain volume would keep containers and their
# data outside the encryption. Without persistence it stays in RAM.
{
  config,
  lib,
  ...
}: let
  cfg = config.hydrix.microvm;
  persistent = cfg.persistence.enable;
  encrypted = cfg.encryption.enable;
in {
  options.hydrix.microvm.docker = {
    enable = lib.mkEnableOption "Docker, started on demand";
    volumeSize = lib.mkOption {
      type = lib.types.int;
      default = 20480;
      description = ''
        Size in MB of the persistent /var/lib/docker volume (thin-provisioned). Unused with
        encryption (data in /home/.docker, inside the encrypted home) or without persistence
        (data in RAM).
      '';
    };
  };

  config = lib.mkIf cfg.docker.enable (lib.mkMerge [
    {
      virtualisation.docker = {
        enable = true;
        enableOnBoot = false;
      };
    }
    (lib.mkIf (persistent && !encrypted) {
      hydrix.microvm.persistence.extraVolumes = [
        {
          name = "docker";
          size = cfg.docker.volumeSize;
          mountPoint = "/var/lib/docker";
        }
      ];
    })
    (lib.mkIf (persistent && encrypted) {
      virtualisation.docker.daemon.settings.data-root = "/home/.docker";
      systemd.services.docker.unitConfig.RequiresMountsFor = ["/home"];
    })
  ]);
}
