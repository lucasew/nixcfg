{ pkgs, ... }:
{
  # Host prerequisites for the boxd control + proxy containers (Nomad jobs in
  # infra/svc_boxd*.nomad.hcl). The boxd private vrack and Geneve underlay use
  # tailscale0 directly, so no extra address is needed on the LAN NIC.
  boot.kernelModules = [
    "geneve"
    "tun"
  ];

  boot.kernel.sysctl = {
    "net.ipv4.ip_forward" = 1;
    "net.ipv4.conf.all.rp_filter" = 0;
  };

  # boxd forwards VM traffic on the host; keep NixOS from dropping it in the
  # nftables forward hook. Input on tailscale0 is already trusted by the
  # tailscale module.
  networking.firewall.filterForward = false;

  # Proxy host rules previously run by the container entrypoint: per-VM SSH
  # port range redirect on riverwood's tailnet address and Geneve ingress.
  systemd.services.boxd-host-rules = {
    description = "boxd proxy host routing rules";
    wantedBy = [ "multi-user.target" ];
    after = [ "local-fs.target" ];
    before = [ "nomad.service" ];
    path = [ pkgs.iptables ];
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
      ipt nat PREROUTING -d 100.82.35.120/32 -p tcp --dport 10000:30000 -m comment --comment boxd-ssh -j REDIRECT --to-ports 2222
      ipt filter INPUT -p udp --dport 6081 -m comment --comment boxd-geneve -j ACCEPT
    '';
  };
}
