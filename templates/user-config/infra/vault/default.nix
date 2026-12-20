# Vault VM: your settings on top of Hydrix's built-in vault (offline, ~/vault shared as
# /var/lib/vault, agent on vsock 14514). Used once modules/vms.nix sets
# hydrix.infra.vault.enable = true; frontends `vault` and `vault-pick` need
# hydrix.passwords.backend = "vm" on the host.
{...}: {
  # Key file required with the master password (hydrix-sops-setup --vault-key, and
  # hydrix.secrets.vaultKeyFile in the machine config).
  # hydrix.vault.agent.keyFile = "/mnt/vm-secrets/vault/vault.key";
}
