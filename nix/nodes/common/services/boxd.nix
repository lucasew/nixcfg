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
    mkEnableOption
    mkIf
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

  topologyJson = pkgs.writeText "boxd-topology.json" (
    builtins.toJSON {
      self = nodeName;
      nodes = lib.mapAttrs (_: node: node.roles) cfg.nodes;
      pool = cfg.pool;
    }
  );

  configPy = ./boxd/config.py;
  controlEntrypoint = ./boxd/control-entrypoint.sh;
  proxyEntrypoint = ./boxd/proxy-entrypoint.sh;
  workerEntrypoint = ./boxd/worker-entrypoint.sh;
  bootstrapSh = ./boxd/bootstrap.sh;
in
{
  options.services.boxd = {
    enable = mkEnableOption "boxd self-host cluster on this host";

    nodes = mkOption {
      description = "boxd cluster topology keyed by Tailscale hostname (first DNS label) with each node's roles.";
      type = types.attrsOf (
        types.submodule {
          options.roles = mkOption {
            type = types.listOf (types.enum [
              "control"
              "proxy"
              "worker"
            ]);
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
      description = "Host directory bind-mounted at /mnt/boxd-data in the worker container.";
      type = types.str;
      default = "/media/storage/SIDEPROJECTS/BOXD/data";
    };

    boxdImage = mkOption {
      description = "boxd release image (contains control, proxy, worker, ctl and guest firewall).";
      type = types.str;
      default = "europe-docker.pkg.dev/boxd-prod-491613/releases/boxd:8d4cf2e26b2069da01e7f85a702d4552a00cdc02@sha256:a61c0f409f5332b931d9cfedf9519ccdc4b4b073ea40e207dd618572b1a1ba45";
    };

    dockerdImage = mkOption {
      description = "Docker-in-Docker image used by the boxd worker sidecar.";
      type = types.str;
      default = "europe-docker.pkg.dev/boxd-prod-491613/releases/boxd-dockerd:8d4cf2e26b2069da01e7f85a702d4552a00cdc02@sha256:fb4216a719a247b5049b21ec5426dc14ff65b322f5f91def6cc1b8009b7e9d2a";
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
    # Shared secrets/certs (KEK, JWT, local CA, egress CA, proxy host key) are
    # sops-encrypted to the boxd nodes and decrypted by sops-nix at activation.
    sops.secrets.boxd = {
      sopsFile = ../../../../secrets/boxd.env;
      format = "dotenv";
      owner = "root";
      group = "root";
      mode = "0400";
    };

    # Host prerequisites: boxd uses tailscale0 as its vrack / Geneve underlay.
    boot.kernelModules = [
      "geneve"
      "tun"
    ];

    boot.kernel.sysctl =
      {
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

    systemd.tmpfiles.rules =
      [
        "d /var/lib/boxd 0755 root root -"
        "d /run/boxd 0755 root root -"
        "d /run/boxd-config 0700 root root -"
      ]
      ++ optional hasControl "d /var/lib/boxd/control 0755 root root -"
      ++ optional hasProxy "d /var/lib/boxd/proxy 0755 root root -"
      ++ optionals hasWorker [
        "d /var/lib/boxd/worker 0755 root root -"
        "d ${cfg.workerDataDir} 0755 root root -"
        "w /sys/kernel/mm/transparent_hugepage/enabled - - - - always"
        "w /sys/kernel/mm/transparent_hugepage/defrag - - - - always"
        "w /sys/kernel/mm/transparent_hugepage/shmem_enabled - - - - advise"
        "z /dev/userfaultfd 0666 - - -"
      ];

    virtualisation.oci-containers.containers =
      optionalAttrs hasControl {
        boxd-control = {
          image = cfg.boxdImage;
          serviceName = "boxd-control";
          pull = "missing";
          entrypoint = "/bin/bash";
          cmd = [ "/usr/local/bin/boxd-entrypoint.sh" ];
          extraOptions = [ "--network=host" ];
          environment = {
            RUST_LOG = "info";
            NO_COLOR = "1";
            BOXD_METRICS_LISTEN = "127.0.0.1:9101";
          };
          volumes = [
            "${controlEntrypoint}:/usr/local/bin/boxd-entrypoint.sh:ro"
            "/run/boxd-config:/etc/boxd:ro"
            "/var/lib/boxd:/var/lib/boxd"
            "/run/boxd:/run/boxd"
          ];
        };
      }
      // optionalAttrs hasProxy {
        boxd-proxy = {
          image = cfg.boxdImage;
          serviceName = "boxd-proxy";
          pull = "missing";
          entrypoint = "/bin/bash";
          cmd = [ "/usr/local/bin/boxd-entrypoint.sh" ];
          extraOptions = [ "--network=host" ];
          privileged = true;
          environment = {
            RUST_LOG = "info";
            NO_COLOR = "1";
            BOXD_METRICS_LISTEN = "127.0.0.1:9102";
          };
          volumes = [
            "${proxyEntrypoint}:/usr/local/bin/boxd-entrypoint.sh:ro"
            "/run/boxd-config:/etc/boxd:ro"
            "/var/lib/boxd:/var/lib/boxd"
            "/run/boxd:/run/boxd"
            "/sys/fs/bpf:/sys/fs/bpf"
          ];
        };
      }
      // optionalAttrs hasWorker {
        boxd-dockerd = {
          image = cfg.dockerdImage;
          serviceName = "boxd-dockerd";
          pull = "missing";
          entrypoint = "/usr/local/bin/dockerd";
          cmd = [
            "--host=unix:///run/boxd/docker.sock"
            "--bridge=none"
            "--iptables=false"
            "--ip6tables=false"
            "--data-root=/mnt/boxd-data/docker"
            "--log-level=warn"
          ];
          extraOptions = [ "--network=host" ];
          privileged = true;
          volumes = [
            "${cfg.workerDataDir}:/mnt/boxd-data"
            "/run/boxd:/run/boxd"
          ];
        };
        boxd-worker = {
          image = cfg.boxdImage;
          serviceName = "boxd-worker";
          pull = "missing";
          entrypoint = "/bin/bash";
          cmd = [ "/usr/local/bin/boxd-entrypoint.sh" ];
          dependsOn = [ "boxd-dockerd" ];
          extraOptions = [
            "--network=host"
            "--pid=host"
          ];
          privileged = true;
          devices = [ "/dev/kvm" ];
          environment = {
            RUST_LOG = "info";
            NO_COLOR = "1";
            BOXD_METRICS_LISTEN = "127.0.0.1:9104";
            DOCKER_HOST = "unix:///run/boxd/docker.sock";
          };
          volumes = [
            "${workerEntrypoint}:/usr/local/bin/boxd-entrypoint.sh:ro"
            "/run/boxd-config:/etc/boxd-src:ro"
            "/var/lib/boxd:/var/lib/boxd"
            "/run/boxd:/run/boxd"
            "${cfg.workerDataDir}:/mnt/boxd-data"
            "/sys/fs/cgroup:/sys/fs/cgroup"
            "/sys/fs/bpf:/sys/fs/bpf"
            "/etc/machine-id:/etc/machine-id:ro"
          ];
        };
      };

    systemd.services = lib.mkMerge [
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
            pkgs.tailscale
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
            pkgs.tailscale
            pkgs.coreutils
          ];
          environment = {
            BOXD_SECRETS_FILE = config.sops.secrets.boxd.path;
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
            mkdir -p /run/boxd-config
            chmod 0700 /run/boxd-config
            exec ${pkgs.python3}/bin/python3 ${configPy} ${topologyJson}
          '';
        };
      }
      (mkIf hasControl {
        boxd-control = {
          after = [
            "boxd-config.service"
            "boxd-host-rules.service"
          ];
          requires = [
            "boxd-config.service"
            "boxd-host-rules.service"
          ];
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
            pkgs.coreutils
            pkgs.gnugrep
            pkgs.podman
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
          after =
            [
              "boxd-config.service"
              "boxd-host-rules.service"
            ]
            ++ optional hasControl "boxd-bootstrap.service";
          requires =
            [
              "boxd-config.service"
              "boxd-host-rules.service"
            ]
            ++ optional hasControl "boxd-bootstrap.service";
        };
      })
      (mkIf hasWorker {
        boxd-dockerd = {
          after = [
            "boxd-config.service"
            "boxd-host-rules.service"
          ];
          requires = [
            "boxd-config.service"
            "boxd-host-rules.service"
          ];
        };
        boxd-worker = {
          after = [
            "boxd-config.service"
            "boxd-host-rules.service"
            "boxd-dockerd.service"
          ];
          requires = [
            "boxd-config.service"
            "boxd-host-rules.service"
            "boxd-dockerd.service"
          ];
        };
      })
    ];
  };
}
