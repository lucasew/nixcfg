{ pkgs, ... }:
{
  # Host prerequisites for the boxd worker container (Nomad job
  # boxd-worker in infra/svc_boxd_worker.nomad.hcl). The worker's vrack and
  # Geneve underlay use tailscale0 directly; the boxd guest firewall remains
  # in the container because it ships with the boxd release.
  boot.kernelModules = [
    "geneve"
    "tun"
  ];

  boot.kernel.sysctl = {
    "net.ipv4.ip_forward" = 1;
    "net.ipv4.conf.all.rp_filter" = 0;
    "net.ipv4.conf.default.rp_filter" = 2;
    "vm.overcommit_memory" = 1;
    "vm.unprivileged_userfaultfd" = 1;
    "vm.swappiness" = 100;
  };

  networking.firewall.filterForward = false;

  systemd.tmpfiles.rules = [
    "w /sys/kernel/mm/transparent_hugepage/enabled - - - - always"
    "w /sys/kernel/mm/transparent_hugepage/defrag - - - - always"
    "w /sys/kernel/mm/transparent_hugepage/shmem_enabled - - - - advise"
    "z /dev/userfaultfd 0666 - - -"
    # boxd_worker_data host volume in infra/meta_nomad_volumes.tf.
    "d /media/storage/SIDEPROJECTS/BOXD/data 0755 root root -"
  ];

  # Routed worker host rules previously run by the container entrypoint:
  # forwarding for VMs' taps/geneve/boxd0, metadata block, Geneve ingress and
  # NAT for the 10.120.0.0/16 guest pool.
  systemd.services.boxd-host-rules = {
    description = "boxd worker host routing rules";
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
      ipt filter FORWARD -o boxd0 -m comment --comment boxd -j ACCEPT
      ipt filter FORWARD -i geneve0 -m comment --comment boxd -j ACCEPT
      ipt filter FORWARD -i tap+ -m comment --comment boxd -j ACCEPT
      ipt filter FORWARD -i tap+ -d 169.254.169.254 -m comment --comment boxd-metadata -j DROP
      ipt filter INPUT -p udp --dport 6081 -m comment --comment boxd-geneve -j ACCEPT
      ipt nat POSTROUTING -s 10.120.0.0/16 ! -d 10.0.0.0/8 -m comment --comment boxd -j MASQUERADE
    '';
  };
}
