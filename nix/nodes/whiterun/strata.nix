{
  config,
  lib,
  pkgs,
  ...
}:
let
  dataDir = "/media/ssd1tb/strata";
  strata = pkgs.custom.strata;
  port = config.networking.ports.strata.port;
  configFile = "${dataDir}/config/strata-qwen4-35b-a3b-gsq-rco-iq2_s.json";
in
{
  networking.ports.strata.enable = true;

  environment.systemPackages = [ strata ];

  users.users.strata = {
    isSystemUser = true;
    group = "strata";
    home = dataDir;
  };
  users.groups.strata = { };

  systemd.tmpfiles.rules = [
    "a /media/ssd1tb - - - - u:strata:--x"
    "d ${dataDir} 0750 strata strata -"
    "d ${dataDir}/config 0750 strata strata -"
    "d ${dataDir}/logs 0750 strata strata -"
    "d ${dataDir}/models 0750 strata strata -"
    "d ${dataDir}/packs 0750 strata strata -"
    "d ${dataDir}/tmp 0700 strata strata -"
    "d ${dataDir}/xdg-config 0750 strata strata -"
    "d ${dataDir}/xdg-state 0750 strata strata -"
    "d ${dataDir}/xdg-cache 0750 strata strata -"
  ];

  systemd.services.strata = {
    description = "Strata server (Qwen4-35B-A3B GSQ-RCO-IQ2_S)";
    wantedBy = [ "multi-user.target" ];
    after = [
      "tailscaled.service"
      "tailscale-autoconnect.service"
      "network-online.target"
    ];
    wants = [
      "tailscaled.service"
      "network-online.target"
    ];
    unitConfig.RequiresMountsFor = [ "/media/ssd1tb" ];
    path = [
      strata
      config.hardware.nvidia.package
      pkgs.procps
      pkgs.coreutils
    ];
    serviceConfig = {
      DynamicUser = lib.mkForce false;
      User = "strata";
      Group = "strata";
      WorkingDirectory = dataDir;
      ReadWritePaths = [ dataDir ];
      ExecStartPre = "${strata}/bin/strata-prepare --data-dir ${dataDir} --engine ${strata}/bin/strata --port ${toString port} --host 0.0.0.0";
      ExecStart = "${strata}/bin/strata-server --engine strata --config ${configFile} --port ${toString port} --host 0.0.0.0";
      Environment = [
        "HOME=${dataDir}"
        "XDG_CONFIG_HOME=${dataDir}/xdg-config"
        "XDG_STATE_HOME=${dataDir}/xdg-state"
        "XDG_CACHE_HOME=${dataDir}/xdg-cache"
        "TMPDIR=${dataDir}/tmp"
        "STRATA_NO_PRESET=1"
        "LD_LIBRARY_PATH=/run/opengl-driver/lib"
        "PYTHONDONTWRITEBYTECODE=1"
      ];
      TimeoutStartSec = "infinity";
      Restart = "on-failure";
      RestartSec = 10;
    };
  };
}
