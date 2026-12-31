{
  lib,
  stdenv,
  fetchzip,
  autoPatchelfHook,
  glibc,
}:
let
  lock = builtins.fromJSON (builtins.readFile ../../../modot.lock.json);
  release = builtins.head (
    builtins.filter (dep: dep.kind == "tool" && dep.ref == "github:hashicorp/nomad") lock.dependencies
  );
  version = lib.removePrefix "v" release.currentValue;

  system = stdenv.hostPlatform.system;
  arch =
    {
      x86_64-linux = "amd64";
      aarch64-linux = "arm64";
    }
    .${system} or (throw "nomad: unsupported platform ${system}");
  hashes = {
    x86_64-linux = "sha256-CNi2h9+hSwQ71KK7S2KbCcqAYbfTzoGJQu3O2O/ZrH4=";
    aarch64-linux = "sha256-5CL+zrihMHDNR2J9xShPB5Db80jIUbFHTEicF90tBQ8=";
  };
in
stdenv.mkDerivation {
  pname = "nomad";
  inherit version;

  src = fetchzip {
    url = "https://releases.hashicorp.com/nomad/${version}/nomad_${version}_linux_${arch}.zip";
    hash = hashes.${system} or (throw "nomad: missing hash for ${system}");
    stripRoot = false;
  };

  nativeBuildInputs = [ autoPatchelfHook ];
  buildInputs = [ glibc ];

  dontBuild = true;

  installPhase = ''
    runHook preInstall
    install -Dm755 nomad $out/bin/nomad
    runHook postInstall
  '';

  meta = {
    description = "Distributed, highly available, datacenter-aware scheduler";
    homepage = "https://developer.hashicorp.com/nomad";
    license = lib.licenses.bsl11;
    mainProgram = "nomad";
    platforms = builtins.attrNames hashes;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
