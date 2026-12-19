{ ... }:
{
  services.boxd = {
    enable = true;
    nodes = {
      riverwood.roles = [
        "control"
        "proxy"
      ];
      whiterun.roles = [ "worker" ];
    };
  };
}
