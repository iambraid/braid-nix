{
  description = "Nix packaging for the Braid CLI/TUI (github.com/iambraid/braid).";

  inputs = {
    # Pinned to a specific commit rather than a floating branch ref. There is
    # deliberately no committed flake.lock (see README.md#flakelock) - `nix
    # flake check` / `nix build` will generate one on first run, and since
    # the url below already names an exact rev, that generated lock is fully
    # reproducible. Bump this rev by hand (or via `nix flake update`) when
    # you want a newer nixpkgs.
    nixpkgs.url = "github:NixOS/nixpkgs/0ae2bc1419c3f345984c2629e72e7a631820fa4d";
  };

  outputs =
    { self, nixpkgs }:
    let
      systems = import ./systems.nix;
      forAllSystems = nixpkgs.lib.genAttrs systems;

      versionFiles = builtins.readDir ./versions;
      versionNames = builtins.map (f: nixpkgs.lib.removeSuffix ".json" f) (
        builtins.filter (f: nixpkgs.lib.hasSuffix ".json" f) (builtins.attrNames versionFiles)
      );

      # Highest version among every tracked versions/*.json, by semver.
      latestVersion = builtins.head (builtins.sort (a: b: builtins.compareVersions a b > 0) versionNames);

      # `packages.braid` / `packages.default` track whatever version the
      # `current` marker names, mirroring how nix-claude-code's `stable` file
      # decouples "the version this flake defaults to" from "the newest
      # version file that happens to exist" - update.py writes both the new
      # versions/<version>.json and this marker together, but they can be
      # moved independently (e.g. to pin, or to roll back, without deleting
      # any version file). Falls back to latestVersion if the marker is
      # missing so the flake still evaluates on a fresh checkout.
      currentVersion =
        if builtins.pathExists ./current then nixpkgs.lib.trim (builtins.readFile ./current) else latestVersion;
    in
    {
      packages = forAllSystems (
        system:
        let
          pkgs = import nixpkgs {
            inherit system;
            config.allowUnfreePredicate = pkg: builtins.elem (nixpkgs.lib.getName pkg) [ "braid" ];
          };

          mkBraid = sourcesFile: pkgs.callPackage ./package.nix { inherit sourcesFile; };
          mkBraidFhs = braidPackage: pkgs.callPackage ./package-fhs.nix { braid = braidPackage; };

          # Every tracked version, individually selectable as
          # `packages.<system>."<version>"` (e.g. `packages.x86_64-linux."0.2.2"`).
          versionedPackages = builtins.listToAttrs (
            builtins.map (version: {
              name = version;
              value = mkBraid ./versions/${version + ".json"};
            }) versionNames
          );

          currentSourcesFile = ./versions/${currentVersion + ".json"};
          currentBraid = mkBraid currentSourcesFile;

          # buildFHSEnv only exists on Linux.
          fhsPackages = nixpkgs.lib.optionalAttrs pkgs.stdenv.isLinux {
            braid-fhs = mkBraidFhs currentBraid;
          };
        in
        {
          braid = currentBraid;
          latest = mkBraid ./versions/${latestVersion + ".json"};
          default = self.packages.${system}.braid;
        }
        // fhsPackages
        // versionedPackages
      );

      apps = forAllSystems (system: {
        default = {
          type = "app";
          program = nixpkgs.lib.getExe self.packages.${system}.braid;
        };
      });

      overlays.default =
        _final: prev:
        {
          braid = self.packages.${prev.stdenv.hostPlatform.system}.braid;
        }
        // nixpkgs.lib.optionalAttrs prev.stdenv.isLinux {
          braid-fhs = self.packages.${prev.stdenv.hostPlatform.system}.braid-fhs;
        };

      formatter = forAllSystems (system: nixpkgs.legacyPackages.${system}.nixfmt-rfc-style);

      # Optional, low-risk: `programs.braid.enable` / `.package` for
      # home-manager users. Not affiliated with / shipped by upstream Braid.
      homeManagerModules.default =
        {
          config,
          lib,
          pkgs,
          ...
        }:
        let
          cfg = config.programs.braid;
        in
        {
          options.programs.braid = {
            enable = lib.mkEnableOption "braid, the AI coding agent CLI/TUI";
            package = lib.mkOption {
              type = lib.types.package;
              default = self.packages.${pkgs.stdenv.hostPlatform.system}.braid;
              defaultText = lib.literalExpression "braid-nix.packages.<system>.braid";
              description = "The braid package to install.";
            };
          };

          config = lib.mkIf cfg.enable {
            home.packages = [ cfg.package ];
          };
        };
    };
}
