{
  lib,
  stdenv,
  fetchurl,
  makeWrapper,
  autoPatchelfHook,
  additionalPaths ? [ ],
  sourcesFile,
}:
let
  sourcesData = lib.importJSON sourcesFile;
  inherit (sourcesData) version;
  sources = sourcesData.platforms;

  source =
    sources.${stdenv.hostPlatform.system}
      or (throw ''
        Unsupported system: ${stdenv.hostPlatform.system}.
        braid only ships prebuilt binaries for x86_64-linux and aarch64-darwin
        (see https://github.com/iambraid/braid-releases).
      '');

  additionalOptions = lib.optionalString (
    additionalPaths != [ ]
  ) "--prefix PATH : ${builtins.concatStringsSep ":" additionalPaths}";

  # braid is a @yao-pkg/pkg (Node SEA) binary. On Linux it self-extracts
  # node-pty's prebuilt `pty.node` addon (and its `spawn-helper`) to
  # ~/.braid/native/<version>/ the first time a PTY is opened, then
  # dlopen()s it. That extracted .node file is created at *runtime*, so it
  # is never part of this derivation's closure and autoPatchelfHook cannot
  # touch it - on a stock NixOS system it won't find libstdc++/libgcc_s on
  # its own. Putting stdenv.cc.cc.lib on LD_LIBRARY_PATH lets that
  # runtime-extracted addon resolve those libraries via the dynamic
  # linker's search path instead of an rpath. See also package-fhs.nix,
  # which is a more robust (but heavier) fallback for the same problem.
  runtimeLibPath = lib.makeLibraryPath [ stdenv.cc.cc.lib ];
in
stdenv.mkDerivation rec {
  pname = "braid";
  inherit version;

  src = fetchurl {
    inherit (source) url hash;
  };

  nativeBuildInputs = lib.optionals stdenv.isLinux [
    makeWrapper
    autoPatchelfHook
  ];

  buildInputs = lib.optionals stdenv.isLinux [
    stdenv.cc.cc.lib
  ];

  dontUnpack = true;

  # The upstream binary is a single self-contained executable asset, not an
  # archive - install it directly.
  installPhase = ''
    runHook preInstall

    install -Dm755 $src $out/bin/braid

    runHook postInstall
  '';

  # Only wrap on Linux. The Darwin binary is signed and notarized by
  # upstream; wrapping (or stripping) it is unnecessary since there is no
  # patchelf/rpath problem on Darwin, and staying out of the way keeps the
  # exact signed bytes at $out/bin/braid.
  postFixup = lib.optionalString stdenv.isLinux ''
    wrapProgram $out/bin/braid \
      --argv0 braid \
      ${additionalOptions} \
      --prefix LD_LIBRARY_PATH : ${runtimeLibPath}
  '';

  # Never strip: on Linux the upstream binary already ships stripped, and on
  # Darwin stripping would invalidate the code signature.
  dontStrip = true;

  doInstallCheck = true;

  # braid is closed-source and, being a Node SEA binary, does not expose its
  # version as a plain grep-able string the way nix-claude-code's claude
  # binary does (there is no reliable static marker to check without running
  # it). Actually running the binary inside the build sandbox is unreliable -
  # no network, no $HOME, no pty - so we only assert the install produced a
  # non-empty, executable file here. `nix run .#braid -- --version` in CI is
  # what actually exercises the binary.
  installCheckPhase = ''
    runHook preInstallCheck

    test -x "$out/bin/braid"
    test -s "$out/bin/braid"

    runHook postInstallCheck
  '';

  passthru = {
    updateScript = ./update.py;
  };

  meta = {
    inherit version;
    description = "AI coding agent CLI/TUI, with terminal sharing, multi-agent orchestration and remote access to your machines";
    homepage = "https://github.com/iambraid/braid";
    downloadPage = "https://github.com/iambraid/braid-releases/releases";
    changelog = "https://github.com/iambraid/braid-releases/releases/tag/v${version}";
    license = lib.licenses.unfree;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    mainProgram = "braid";
    platforms = [
      "x86_64-linux"
      "aarch64-darwin"
    ];
    maintainers = [ ];
  };
}
