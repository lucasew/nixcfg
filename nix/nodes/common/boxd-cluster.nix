{ config, ... }:
{
  # Shared secrets/certs (KEK, JWT, local CA, egress CA, proxy host key) are
  # sops-encrypted to the boxd nodes and decrypted by sops-nix at activation.
  sops.secrets.boxd = {
    sopsFile = ../../../secrets/boxd.env;
    format = "dotenv";
    owner = "root";
    group = "root";
    mode = "0400";
  };

  services.boxd = {
    enable = true;
    secretsFile = config.sops.secrets.boxd.path;
    nodes = {
      riverwood.roles = [
        "control"
        "proxy"
      ];
      whiterun.roles = [ "worker" ];
    };
  };
}
