{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.boxd;
  inherit (lib)
    concatStringsSep
    literalExpression
    mkEnableOption
    mkIf
    mkMerge
    mkOption
    optional
    optionals
    optionalAttrs
    types
    ;

  nodeName = config.networking.hostName;
  myRoles = cfg.nodes.${nodeName}.roles or [ ];
  hasRole = role: builtins.elem role myRoles;
  hasControl = hasRole "control";
  hasProxy = hasRole "proxy";
  hasWorker = hasRole "worker";

  configDir = "/run/boxd-config";
  runDir = "/run/boxd";
  stateDir = "/var/lib/boxd";

  topologyJson = pkgs.writeText "boxd-topology.json" (
    builtins.toJSON {
      self = nodeName;
      nodes = lib.mapAttrs (_: node: node.roles) cfg.nodes;
      pool = cfg.pool;
    }
  );

  configPy = ./boxd/config.py;
  bootstrapSh = ./boxd/bootstrap.sh;
  workerStart = ./boxd/worker-start.sh;
  guestFwStart = ./boxd/guest-fw-start.sh;
in
{
  options.services.boxd = {
    enable = mkEnableOption "boxd self-host cluster on this host";

    package = mkOption {
      description = "boxd release package (control, proxy, worker, ctl, guest firewall and share tree).";
      type = types.package;
      default = pkgs.boxd;
      defaultText = literalExpression "pkgs.boxd";
    };

    dockerPackage = mkOption {
      description = "Docker package used for the worker's private dockerd.";
      type = types.package;
      default = pkgs.docker;
      defaultText = literalExpression "pkgs.docker";
    };

    tailscalePackage = mkOption {
      description = "Tailscale package used for cluster discovery and the vrack underlay.";
      type = types.package;
      default = pkgs.tailscale;
      defaultText = literalExpression "pkgs.tailscale";
    };

    secretsFile = mkOption {
      description = "dotenv file with the shared boxd secrets (KEK, JWT, CAs and proxy host key).";
      type = types.path;
      default = "/run/secrets/boxd";
    };

    nodes = mkOption {
      description = "boxd cluster topology keyed by Tailscale hostname (first DNS label) with each node's roles.";
      type = types.attrsOf (
        types.submodule {
          options.roles = mkOption {
            type = types.listOf (
              types.enum [
                "control"
                "proxy"
                "worker"
              ]
            );
            default = [ ];
            description = "boxd roles this node runs.";
          };
        }
      );
      default = { };
    };

    pool = mkOption {
      description = "boxd routed guest /16 pool.";
      type = types.str;
      default = "10.120.0.0/16";
    };

    workerDataDir = mkOption {
      description = "Host directory used for the worker's VM images, kernels, SDK and Docker data.";
      type = types.str;
      default = "/media/storage/SIDEPROJECTS/BOXD/data";
    };

    computerImageName = mkOption {
      description = "Default boxd computer image name.";
      type = types.str;
      default = "europe-docker.pkg.dev/azin-console-prod/boxd/computer";
    };

    computerImageTag = mkOption {
      description = "Default boxd computer image tag.";
      type = types.str;
      default = "0.1.54";
    };

    machineSizes = mkOption {
      description = "boxd machine sizes enabled by the bootstrap task.";
      type = types.listOf types.str;
      default = [ "1x4" ];
    };
  };

  config = mkIf cfg.enable {
    # Host prerequisites: boxd uses tailscale0 as its vrack / Geneve underlay.
    boot.kernelModules = [
      "geneve"
      "tun"
    ];

    boot.kernel.sysctl = {
      "net.ipv4.ip_forward" = 1;
      "net.ipv4.conf.all.rp_filter" = 0;
    }
    // optionalAttrs hasWorker {
      "net.ipv4.conf.default.rp_filter" = 2;
      "vm.overcommit_memory" = 1;
      "vm.unprivileged_userfaultfd" = 1;
      "vm.swappiness" = 100;
    };

    networking.firewall.filterForward = false;

    systemd.tmpfiles.rules = [
      "d ${stateDir} 0755 root root -"
      "d ${runDir} 0755 root root -"
      "d ${configDir} 0700 root root -"
    ]
    ++ optional hasControl "d ${stateDir}/control 0755 root root -"
    ++ optional hasProxy "d ${stateDir}/proxy 0755 root root -"
    ++ optional hasProxy "L+ ${stateDir}/downloads - - - - ${cfg.package}/share/boxd/downloads"
    ++ optionals hasWorker [
      "d ${stateDir}/worker 0755 root root -"
      "d ${cfg.workerDataDir} 0755 root root -"
      "d ${cfg.workerDataDir}/docker 0755 root root -"
      "w /sys/kernel/mm/transparent_hugepage/enabled - - - - always"
      "w /sys/kernel/mm/transparent_hugepage/defrag - - - - always"
      "w /sys/kernel/mm/transparent_hugepage/shmem_enabled - - - - advise"
      "z /dev/userfaultfd 0666 - - -"
    ];

    systemd.services = mkMerge [
      {
        boxd-host-rules = {
          description = "boxd host routing rules (Tailscale vrack)";
          wantedBy = [ "multi-user.target" ];
          wants = [
            "tailscaled.service"
            "tailscale-autoconnect.service"
          ];
          after = [
            "local-fs.target"
            "tailscaled.service"
            "tailscale-autoconnect.service"
          ];
          before = [
            "boxd-config.service"
            "boxd-control.service"
            "boxd-proxy.service"
            "boxd-dockerd.service"
            "boxd-worker.service"
          ];
          path = [
            pkgs.coreutils
            pkgs.gnugrep
            pkgs.iptables
            cfg.tailscalePackage
          ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
          };
          script = ''
            ipt() {
              t=$1
              c=$2
              shift 2
              iptables -w -t "$t" -C "$c" "$@" 2>/dev/null || iptables -w -t "$t" -I "$c" "$@"
            }
            ${lib.optionalString hasProxy ''
              i=0
              ip=""
              while [ -z "$ip" ]; do
                ip="$(tailscale ip -4 2>/dev/null | head -n1 || true)"
                if [ -z "$ip" ]; then
                  i=$((i + 1))
                  if [ "$i" -gt 60 ]; then
                    echo "boxd-host-rules: no Tailscale IPv4 after 120s" >&2
                    exit 1
                  fi
                  sleep 2
                fi
              done
              ipt nat PREROUTING -d "$ip/32" -p tcp --dport 10000:30000 -m comment --comment boxd-ssh -j REDIRECT --to-ports 2222
              ipt filter INPUT -p udp --dport 6081 -m comment --comment boxd-geneve -j ACCEPT
            ''}
            ${lib.optionalString hasWorker ''
              ipt filter FORWARD -o boxd0 -m comment --comment boxd -j ACCEPT
              ipt filter FORWARD -i geneve0 -m comment --comment boxd -j ACCEPT
              ipt filter FORWARD -i tap+ -m comment --comment boxd -j ACCEPT
              ipt filter FORWARD -i tap+ -d 169.254.169.254 -m comment --comment boxd-metadata -j DROP
              ipt filter INPUT -p udp --dport 6081 -m comment --comment boxd-geneve -j ACCEPT
              ipt nat POSTROUTING -s ${cfg.pool} ! -d 10.0.0.0/8 -m comment --comment boxd -j MASQUERADE
            ''}
          '';
        };

        boxd-config = {
          description = "Render boxd configs and certs with Tailscale discovery";
          wantedBy = [ "multi-user.target" ];
          wants = [
            "network-online.target"
            "tailscaled.service"
            "tailscale-autoconnect.service"
          ];
          after = [
            "boxd-host-rules.service"
            "network-online.target"
            "tailscaled.service"
            "tailscale-autoconnect.service"
          ];
          before = [
            "boxd-control.service"
            "boxd-proxy.service"
            "boxd-dockerd.service"
            "boxd-worker.service"
          ];
          path = [
            pkgs.python3
            cfg.tailscalePackage
            pkgs.coreutils
          ];
          environment = {
            BOXD_SECRETS_FILE = cfg.secretsFile;
            BOXD_CONFIG_DIR = configDir;
          };
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            Restart = "on-failure";
            RestartSec = 10;
            UMask = "0077";
          };
          script = ''
            set -eu
            mkdir -p ${configDir}
            chmod 0700 ${configDir}
            exec ${pkgs.python3}/bin/python3 ${configPy} ${topologyJson}
          '';
        };
      }
      (mkIf hasControl {
        boxd-control = {
          description = "boxd control plane";
          wantedBy = [ "multi-user.target" ];
          after = [
            "boxd-config.service"
            "boxd-host-rules.service"
            "network-online.target"
          ];
          wants = [ "network-online.target" ];
          requires = [
            "boxd-config.service"
            "boxd-host-rules.service"
          ];
          path = [
            cfg.package
            pkgs.coreutils
          ];
          environment = {
            RUST_LOG = "info";
            NO_COLOR = "1";
            BOXD_METRICS_LISTEN = "127.0.0.1:9101";
          };
          serviceConfig = {
            ExecStart = "${cfg.package}/bin/boxd-control --config=${configDir}/control.toml";
            Restart = "on-failure";
            RestartSec = 5;
            LimitNOFILE = 1048576;
            LimitMEMLOCK = "infinity";
            UMask = "0077";
          };
        };

        boxd-bootstrap = {
          description = "Bootstrap boxd cluster (learners, machine sizes, default image)";
          wantedBy = [ "multi-user.target" ];
          wants = [ "boxd-control.service" ];
          after = [
            "boxd-config.service"
            "boxd-control.service"
          ];
          requires = [
            "boxd-config.service"
            "boxd-control.service"
          ];
          path = [
            cfg.package
            pkgs.coreutils
            pkgs.gnugrep
          ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            Restart = "on-failure";
            RestartSec = 10;
          };
          script = ''
            exec ${pkgs.bash}/bin/bash ${bootstrapSh} \
              ${lib.escapeShellArg (concatStringsSep " " cfg.machineSizes)} \
              ${lib.escapeShellArg cfg.computerImageName} \
              ${lib.escapeShellArg cfg.computerImageTag}
          '';
        };
      })
      (mkIf hasProxy {
        boxd-proxy = {
          description = "boxd edge proxy";
          wantedBy = [ "multi-user.target" ];
          after = [
            "boxd-config.service"
            "boxd-host-rules.service"
          ]
          ++ optional hasControl "boxd-bootstrap.service";
          requires = [
            "boxd-config.service"
            "boxd-host-rules.service"
          ]
          ++ optional hasControl "boxd-bootstrap.service";
          path = [
            cfg.package
            pkgs.coreutils
          ];
          environment = {
            RUST_LOG = "info";
            NO_COLOR = "1";
            BOXD_METRICS_LISTEN = "127.0.0.1:9102";
          };
          serviceConfig = {
            ExecStart = "${cfg.package}/bin/boxd-proxy --config=${configDir}/proxy.toml";
            Restart = "on-failure";
            RestartSec = 5;
            LimitNOFILE = 1048576;
            LimitMEMLOCK = "infinity";
            UMask = "0077";
          };
        };
      })
      (mkIf hasWorker {
        boxd-dockerd = {
          description = "Private dockerd for boxd worker guests";
          wantedBy = [ "multi-user.target" ];
          after = [
            "boxd-config.service"
            "boxd-host-rules.service"
          ];
          requires = [
            "boxd-config.service"
            "boxd-host-rules.service"
          ];
          path = [
            cfg.dockerPackage
            pkgs.iptables
            pkgs.iproute2
            pkgs.procps
          ];
          serviceConfig = {
            ExecStart = concatStringsSep " " [
              "${cfg.dockerPackage}/bin/dockerd"
              "--host=unix://${runDir}/docker.sock"
              "--exec-root=${runDir}/docker"
              "--pidfile=${runDir}/docker.pid"
              "--bridge=none"
              "--iptables=false"
              "--ip6tables=false"
              "--data-root=${cfg.workerDataDir}/docker"
              "--log-level=warn"
            ];
            Restart = "on-failure";
            RestartSec = 5;
            LimitNOFILE = 1048576;
            LimitMEMLOCK = "infinity";
          };
        };

        boxd-guest-fw = {
          description = "boxd guest network firewall";
          wantedBy = [ "multi-user.target" ];
          after = [
            "boxd-config.service"
            "boxd-host-rules.service"
          ];
          requires = [
            "boxd-config.service"
            "boxd-host-rules.service"
          ];
          path = [
            cfg.package
            pkgs.bash
            pkgs.coreutils
            pkgs.gnugrep
            pkgs.nftables
            pkgs.python3
          ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = "${pkgs.bash}/bin/bash ${guestFwStart}";
            Restart = "on-failure";
            RestartSec = 10;
          };
        };

        boxd-worker = {
          description = "boxd worker (VMs, images and guest network)";
          wantedBy = [ "multi-user.target" ];
          after = [
            "boxd-config.service"
            "boxd-host-rules.service"
            "boxd-dockerd.service"
            "boxd-guest-fw.service"
          ];
          requires = [
            "boxd-config.service"
            "boxd-host-rules.service"
            "boxd-dockerd.service"
            "boxd-guest-fw.service"
          ];
          path = [
            cfg.package
            cfg.dockerPackage
            pkgs.bash
            pkgs.coreutils
            pkgs.findutils
            pkgs.gnugrep
            pkgs.gnused
            pkgs.iproute2
            pkgs.procps
            pkgs.util-linux
          ];
          environment = {
            RUST_LOG = "info";
            NO_COLOR = "1";
            BOXD_METRICS_LISTEN = "127.0.0.1:9104";
            DOCKER_HOST = "unix://${runDir}/docker.sock";
            BOXD_SHARE = "${cfg.package}/share/boxd";
            BOXD_CONFIG_DIR = configDir;
            BOXD_DATA_DIR = cfg.workerDataDir;
            BOXD_STATE_DIR = stateDir;
          };
          serviceConfig = {
            ExecStart = "${pkgs.bash}/bin/bash ${workerStart}";
            Restart = "on-failure";
            RestartSec = 5;
            LimitNOFILE = 1048576;
            LimitMEMLOCK = "infinity";
            UMask = "0077";
          };
        };
      })
    ];
  };
}
