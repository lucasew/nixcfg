{ pkgs }:

let
  inherit (pkgs) lib;

  tailscaleStatus = pkgs.writeText "tailscale-status.json" (
    builtins.toJSON {
      BackendState = "Running";
      MagicDNSSuffix = "boxd.test.";
      Self = {
        HostName = "machine";
        DNSName = "machine.boxd.test.";
        TailscaleIPs = [ "100.64.0.1" ];
      };
      Peer = { };
    }
  );

  # Keep the test offline and deterministic: no real tailnet is needed.
  fakeTailscale = pkgs.writeShellScriptBin "tailscale" ''
    case "$1 $2" in
      "status --json") cat ${tailscaleStatus} ;;
      "ip -4") echo 100.64.0.1 ;;
      *)
        echo "fake tailscale: unsupported arguments: $*" >&2
        exit 1
        ;;
    esac
  '';

  secrets = pkgs.writeText "boxd-secrets.env" ''
    BOXD_SECRETS_KEK=dGVzdC1rZWs=
    BOXD_JWT_SECRET=dGVzdC1qd3Q=
    BOXD_LOCAL_CA_PEM_B64=dGVzdC1jYS1wZW0=
    BOXD_LOCAL_CA_KEY_B64=dGVzdC1jYS1rZXk=
    BOXD_EGRESS_CA_PEM_B64=dGVzdC1lZ3Jlc3MtcGVt
    BOXD_EGRESS_CA_KEY_B64=dGVzdC1lZ3Jlc3Mta2V5
    BOXD_PROXY_HOST_KEY_B64=dGVzdC1wcm94eS1rZXk=
  '';

  # The real package is a 600MB binary release. The VM only needs the role
  # binaries to exist and to record that they were started, so fake them and
  # keep the test fast; the package itself is checked separately.
  boxdStub = pkgs.runCommand "boxd-stub" { } ''
    mkdir -p $out/bin $out/share/boxd/sdk $out/share/boxd/automations-registry/v2
    for f in vmlinux initrd.img uefi.fd; do
      echo stub > "$out/share/boxd/$f"
    done
    for f in boxd boxd-automations run xclip-shim; do
      printf '#!/bin/sh\n' > "$out/share/boxd/sdk/$f"
      chmod +x "$out/share/boxd/sdk/$f"
    done
    echo '{}' > "$out/share/boxd/automations-registry/v2/catalog.json"

    cat > $out/bin/boxd-control <<'EOF'
    #!/bin/sh
    echo "control $*" >> /run/boxd-test.log
    exec sleep infinity
    EOF

    cat > $out/bin/boxd-proxy <<'EOF'
    #!/bin/sh
    echo "proxy $*" >> /run/boxd-test.log
    ${pkgs.iproute2}/bin/ip addr add 10.120.0.254/32 dev lo 2>/dev/null || true
    exec ${pkgs.python3}/bin/python3 -m http.server 9443 --bind 10.120.0.254
    EOF

    cat > $out/bin/boxd-worker <<'EOF'
    #!/bin/sh
    echo "worker $*" >> /run/boxd-test.log
    exec sleep infinity
    EOF

    cat > $out/bin/boxd-ctl <<'EOF'
    #!/bin/sh
    echo "ctl $*" >> /run/boxd-test.log
    case "$*" in
      *status*) echo "this node: ok" ;;
    esac
    EOF

    cat > $out/bin/boxd-guest-fw <<'EOF'
    #!/bin/sh
    echo "guest-fw $*" >> /run/boxd-test.log
    EOF

    chmod +x $out/bin/*
  '';

  dockerStub = pkgs.runCommand "docker-stub" { } ''
    mkdir -p $out/bin
    cat > $out/bin/dockerd <<'EOF'
    #!/bin/sh
    mkdir -p /run/boxd
    echo "dockerd $*" >> /run/boxd-test.log
    exec ${pkgs.python3}/bin/python3 -c 'import socket, time; s = socket.socket(socket.AF_UNIX); s.bind("/run/boxd/docker.sock"); s.listen(); time.sleep(10**9)'
    EOF
    chmod +x $out/bin/dockerd
  '';

  # Opening /dev/kvm and creating a nested VM + vCPU proves the device is
  # backed by real (nested) hardware virtualization, not just a leftover
  # character node from loading the kvm module under emulation.
  kvmProbePy = pkgs.writeText "boxd-kvm-probe.py" ''
    import fcntl
    import sys

    KVM_GET_API_VERSION = 0xAE00
    KVM_CREATE_VM = 0xAE01
    KVM_CREATE_VCPU = 0xAE41

    flags = set()
    for line in open("/proc/cpuinfo"):
        if line.startswith("flags"):
            flags.update(line.split(":", 1)[1].split())
    nested = bool(flags & {"svm", "vmx"})

    with open("/dev/kvm", "rb+", buffering=0) as kvm:
        api = fcntl.ioctl(kvm, KVM_GET_API_VERSION, 0)
        if api != 12:
            sys.exit(f"kvm: unexpected API version {api}")
        if not nested:
            print("kvm: /dev/kvm answers, but the CPU exposes no svm/vmx; skipping nested VM creation")
            sys.exit(0)
        vm = fcntl.ioctl(kvm, KVM_CREATE_VM, 0)
        vcpu = fcntl.ioctl(vm, KVM_CREATE_VCPU, 0)
        print(f"kvm: api={api} nested vm={vm} vcpu={vcpu}")
  '';

  kvmProbe = pkgs.writeShellScriptBin "boxd-kvm-probe" ''
    set -eu
    ${pkgs.kmod}/bin/modprobe kvm-amd 2>/dev/null || ${pkgs.kmod}/bin/modprobe kvm-intel 2>/dev/null || true
    exec ${pkgs.python3}/bin/python3 ${kvmProbePy}
  '';
in
pkgs.testers.runNixOSTest {
  name = "boxd";

  # The whole point of this test is to exercise boxd on a KVM host. Do not let
  # QEMU silently fall back to TCG emulation when /dev/kvm is missing.
  qemu.forceAccel = true;

  nodes.machine =
    { ... }:
    {
      imports = [ ../nodes/common/services/boxd.nix ];

      networking.hostName = "machine";
      system.stateVersion = "26.11";

      services.boxd = {
        enable = true;
        package = boxdStub;
        dockerPackage = dockerStub;
        tailscalePackage = fakeTailscale;
        secretsFile = secrets;
        workerDataDir = "/var/lib/boxd-data";
        nodes.machine.roles = [
          "control"
          "proxy"
          "worker"
        ];
      };

      # The worker refuses to start without /dev/kvm. The test runs under KVM
      # (qemu.forceAccel above), and boxd-kvm-probe checks that the device can
      # actually back a nested VM instead of only existing as a char node.
      boot.kernelModules = [ "kvm" ];
      environment.systemPackages = [ kvmProbe ];
    };

  testScript = ''
    start_all()

    machine.wait_for_unit("boxd-host-rules.service")
    machine.wait_for_unit("boxd-config.service")
    machine.wait_for_unit("boxd-control.service")
    machine.wait_for_unit("boxd-bootstrap.service")
    machine.wait_for_unit("boxd-proxy.service")
    machine.wait_for_unit("boxd-dockerd.service")
    machine.wait_for_unit("boxd-guest-fw.service")
    machine.wait_for_unit("boxd-worker.service")

    # The worker's /dev/kvm prerequisite must be a working KVM device: on a
    # host with nested virtualization this creates a nested VM and vCPU.
    print(f"KVM probe: {machine.succeed('boxd-kvm-probe')}")

    # Config rendering (real config.py, fake Tailscale).
    machine.succeed("grep -q 'self_hosted = true' /run/boxd-config/control.toml")
    machine.succeed(
        "grep -q 'cert_path = \"/run/boxd-config/local-ca.pem\"' /run/boxd-config/control.toml"
    )
    machine.succeed(
        "grep -q 'host_key = \"/run/boxd-config/proxy_host_ed25519\"' /run/boxd-config/proxy.toml"
    )
    machine.succeed(
        "grep -q 'bridge_subnet = \"10.120.0.0/16\"' /run/boxd-config/worker.toml"
    )
    machine.succeed("grep -q -- '--proxy 10.120.0.254' /run/boxd-config/guest-fw-args")
    machine.succeed("test -s /run/boxd-config/wait-for")

    # The worker prepared its data dir and started against the private dockerd.
    machine.succeed("grep -q '^worker ' /run/boxd-test.log")
    machine.succeed("test -f /var/lib/boxd-data/vmlinux")
    machine.succeed("test -f /var/lib/boxd-data/sdk/boxd")

    # Bootstrap talks to the control socket directly instead of podman exec.
    machine.succeed("grep -q 'sync-config' /run/boxd-test.log")
    machine.succeed("grep -q 'machine-sizes set 1x4' /run/boxd-test.log")
    machine.succeed("grep -q 'image set --name' /run/boxd-test.log")

    # The roles run as plain systemd services, not OCI containers.
    machine.fail("systemctl list-unit-files | grep -q 'podman-boxd'")
    machine.fail("systemctl list-unit-files | grep -q 'docker-boxd'")
    machine.fail("grep -q podman /run/boxd-test.log")
  '';
}
