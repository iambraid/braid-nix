{
  lib,
  stdenv,
  fetchurl,
  makeWrapper,
  additionalPaths ? [ ],
  sourcesFile,
}:
let
  sourcesData = lib.importJSON sourcesFile;
  inherit (sourcesData) version;
  sources = sourcesData.platforms;

  isLinux = stdenv.hostPlatform.isLinux;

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

  # braid is a @yao-pkg/pkg (Node SEA) binary: a Node runtime with the app's
  # bytecode + a "prelude" payload APPENDED past the end of the ELF. pkg finds
  # that payload by reading its own executable (process.execPath) from a stored
  # offset. Any tool that rewrites the ELF - `patchelf` (autoPatchelfHook) or
  # `strip` - shifts or truncates that trailing payload, and the binary then
  # dies at startup with `SyntaxError` inside pkg/prelude/bootstrap.js as it
  # parses garbage. So we must ship the upstream bytes UNTOUCHED: no
  # autoPatchelfHook, no strip. wrapProgram is safe - it renames the binary and
  # writes a shell wrapper beside it, never editing the binary itself.
  #
  # Keeping it pristine means we rely on the system's own dynamic loader
  # (/lib64/ld-linux-x86-64.so.2), which exists on ordinary Linux distros. On a
  # pure NixOS host there is no /lib64 loader, so the raw binary can't exec -
  # NixOS users should use the `braid-fhs` package (buildFHSEnv), which runs the
  # same pristine binary inside an FHS sandbox that provides a standard loader.
  #
  # Runtime libs: at first PTY open braid self-extracts node-pty's prebuilt
  # `pty.node` to ~/.braid/native/<version>/ and dlopen()s it; that file is
  # created at runtime and never in this closure, so it can't find
  # libstdc++/libgcc_s on a minimal system. Putting stdenv.cc.cc.lib on
  # LD_LIBRARY_PATH lets the loader resolve those for the extracted addon.
  runtimeLibPath = lib.makeLibraryPath [ stdenv.cc.cc.lib ];
in
stdenv.mkDerivation {
  pname = "braid";
  inherit version;

  src = fetchurl {
    inherit (source) url hash;
  };

  nativeBuildInputs = lib.optionals isLinux [ makeWrapper ];

  dontUnpack = true;

  # The upstream binary is a single self-contained executable asset, not an
  # archive - install it directly, byte-for-byte.
  installPhase = ''
    runHook preInstall

    install -Dm755 $src $out/bin/braid

    runHook postInstall
  '';

  # Only wrap on Linux (LD_LIBRARY_PATH for the runtime-extracted pty.node).
  # The Darwin binary is signed + notarized upstream and needs no wrapping;
  # staying out of the way keeps the exact signed bytes at $out/bin/braid.
  postFixup = lib.optionalString isLinux ''
    wrapProgram $out/bin/braid \
      --argv0 braid \
      ${additionalOptions} \
      --prefix LD_LIBRARY_PATH : ${runtimeLibPath}
  '';

  # Never strip: stripping rewrites the ELF and corrupts the appended pkg
  # payload (and on Darwin would break the code signature).
  dontStrip = true;

  doInstallCheck = true;

  # We can't run the binary in the build sandbox (no /lib64 loader on the Nix
  # builder, no $HOME/network), so only assert a non-empty executable landed.
  # `nix run .#braid -- --version` in CI is what actually exercises it.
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
