{
  lib,
  stdenv,
  dockerTools,
  autoPatchelfHook,
  python3,
  glibc,
  libffi,
  ncurses,
  bash,
}:

let
  # The boxd release is distributed only as an OCI image. Pull it once as a
  # fixed-output derivation (digest pinned) and extract the binaries below:
  # nothing OCI-related is needed at runtime.
  image = dockerTools.pullImage {
    imageName = "europe-docker.pkg.dev/boxd-prod-491613/releases/boxd";
    imageDigest = "sha256:a61c0f409f5332b931d9cfedf9519ccdc4b4b073ea40e207dd618572b1a1ba45";
    hash = "sha256-cmuF+KexQ+4ibqgw5O7aBYLNEcd8nCFI2FChdbmFlPk=";
    finalImageName = "boxd";
    finalImageTag = "release";
  };
in
stdenv.mkDerivation {
  pname = "boxd";
  version = "8d4cf2e";

  src = image;

  nativeBuildInputs = [
    autoPatchelfHook
    python3
  ];
  buildInputs = [
    glibc
    libffi
    ncurses
    stdenv.cc.cc.lib
  ];
  runtimeDependencies = [
    glibc
    libffi
    ncurses
    stdenv.cc.cc.lib
  ];

  dontConfigure = true;
  dontBuild = true;

  unpackPhase = ''
    runHook preUnpack
    mkdir source
    tar -xf "$src" -C source
    runHook postUnpack
  '';

  installPhase = ''
    runHook preInstall
    python3 ${./extract.py} source "$TMPDIR/root"
    install -d "$out/bin" "$out/share"
    cp -a "$TMPDIR/root/usr/local/bin/." "$out/bin/"
    cp -a "$TMPDIR/root/usr/local/share/boxd" "$out/share/"
    runHook postInstall
  '';

  postFixup = ''
    patchShebangs "$out/bin"
  '';

  meta = {
    description = "boxd cluster binaries (control, proxy, worker, ctl) extracted from the release image";
    license = lib.licenses.unfree;
    platforms = [ "x86_64-linux" ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
