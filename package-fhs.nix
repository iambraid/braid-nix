{
  lib,
  buildFHSEnv,
  braid,
}:
# Wrap braid in an FHS-compatible environment.
#
# braid (a @yao-pkg/pkg / Node SEA binary) self-extracts node-pty's prebuilt
# `pty.node` native addon and its `spawn-helper` companion to
# ~/.braid/native/<version>/ the first time it opens a PTY, then dlopen()s
# the addon. That happens at *runtime*, well after this package is built, so
# the extracted files are never part of the Nix closure and autoPatchelfHook
# in package.nix can never touch them. On a stock NixOS system the addon's
# own ELF interpreter (/lib64/ld-linux-x86-64.so.2) and its NEEDED libraries
# (libstdc++, libgcc_s, ...) may simply not resolve, even with
# LD_LIBRARY_PATH set by package.nix's wrapper.
#
# This FHS environment sidesteps the whole problem: inside it, the standard
# filesystem layout (/lib64/ld-linux-x86-64.so.2, /usr/lib, ...) exists, so
# whatever braid extracts at runtime finds a normal Linux environment to
# dynamically link against, the same as running it on a non-NixOS distro.
#
# See: https://github.com/iambraid/braid-nix
buildFHSEnv {
  name = "braid";
  inherit (braid) meta;

  # `stdenv.cc.cc.lib` is also in braid's buildInputs (for autoPatchelf on
  # the main binary), but it must additionally be present in the FHS root so
  # that the *runtime-extracted* pty.node addon (which is never
  # autoPatchelf'd) can resolve libstdc++/libgcc_s via the standard loader.
  targetPkgs = pkgs: [
    braid
    pkgs.stdenv.cc.cc.lib
  ];

  runScript = lib.getExe braid;
}
