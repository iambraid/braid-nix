# braid-nix

Nix packaging for [braid](https://github.com/iambraid/braid) — the terminal
AI coding agent CLI/TUI — built from the prebuilt binaries published at
[iambraid/braid-releases](https://github.com/iambraid/braid-releases).

Modeled closely on [ryoppippi/nix-claude-code](https://github.com/ryoppippi/nix-claude-code).

Only two platforms are packaged, because those are the only ones
`braid-releases` ships binaries for:

- `x86_64-linux`
- `aarch64-darwin` (Apple Silicon)

There is no `aarch64-linux` or `x86_64-darwin` (Intel Mac) package — trying
to build/run on those systems will fail with an "Unsupported system" error.

## Quick start

```console
$ nix run github:iambraid/braid-nix
```

This requires [flakes](https://nixos.wiki/wiki/Flakes) to be enabled, and
`nix.settings.allowUnfree = true` (or the equivalent `NIXPKGS_ALLOW_UNFREE=1`
env var for a one-off `nix run`) — see [Unfree license](#unfree-license)
below.

## Installing

### As a flake input

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    braid-nix.url = "github:iambraid/braid-nix";
  };

  outputs = { self, nixpkgs, braid-nix, ... }: {
    # e.g. in a NixOS/nix-darwin configuration:
    environment.systemPackages = [ braid-nix.packages.${pkgs.system}.braid ];
  };
}
```

### Via the overlay

```nix
{
  nixpkgs.overlays = [ braid-nix.overlays.default ];
  environment.systemPackages = [ pkgs.braid ]; # + pkgs.braid-fhs on Linux, see below
}
```

### home-manager

`homeManagerModules.default` exposes `programs.braid`:

```nix
{
  imports = [ braid-nix.homeManagerModules.default ];
  programs.braid = {
    enable = true;
    # package = braid-nix.packages.${pkgs.system}.braid-fhs; # see the NixOS caveat below
  };
}
```

### Ad hoc

```console
$ nix profile install github:iambraid/braid-nix#braid
$ nix shell github:iambraid/braid-nix#braid
```

## Unfree license

`braid` is closed-source; the binaries are redistributable but not open
source, so `meta.license = lib.licenses.unfree` in `package.nix`. You'll need
to opt in, e.g.:

```nix
nixpkgs.config.allowUnfree = true;
```

or, narrower, only allow this one package (this is what `flake.nix` itself
does internally when building its own outputs):

```nix
nixpkgs.config.allowUnfreePredicate = pkg: builtins.elem (lib.getName pkg) [ "braid" ];
```

or for a one-off CLI invocation:

```console
$ NIXPKGS_ALLOW_UNFREE=1 nix run github:iambraid/braid-nix --impure
```

## The NixOS / libstdc++ caveat (please read if you're on NixOS)

`braid` is a [`@yao-pkg/pkg`](https://github.com/yao-pkg/pkg) build — a
single self-contained Node.js "SEA" (single executable application)
binary. `package.nix` uses `autoPatchelfHook` on Linux so the binary's own
ELF interpreter and rpath are fixed up to point into the Nix store
(`stdenv.cc.cc.lib` provides `libstdc++.so.6`/`libgcc_s.so.1`; glibc's own
libraries are resolved automatically by `autoPatchelfHook`) — that part works
fine on NixOS.

The catch: at **runtime**, the first time `braid` opens a terminal session it
self-extracts [`node-pty`](https://github.com/microsoft/node-pty)'s prebuilt
native addon (`pty.node`, plus its `spawn-helper` companion binary) to
`~/.braid/native/<version>/` and then `dlopen()`s it. That extraction happens
*after* the Nix build is long finished, so that `.node` file is never part of
this package's closure — `autoPatchelfHook` cannot patch something that
doesn't exist yet at build time. On a stock NixOS system, that extracted
addon's own dynamic dependencies (`libstdc++.so.6` etc.) may simply fail to
resolve, since NixOS has no `/usr/lib`/`/lib` with those libraries in it.

Two ways `package.nix` and this repo address that:

1. **`packages.braid` is wrapped with `LD_LIBRARY_PATH`** (via
   `makeWrapper`) pointing at `stdenv.cc.cc.lib`. This is enough in most
   cases, since it puts the same libstdc++/libgcc_s that the main binary
   uses on the loader's search path for anything the process later
   `dlopen()`s too — including the runtime-extracted `pty.node`.
2. **`packages.braid-fhs`** (Linux only) wraps `braid` in a
   [`buildFHSEnv`](https://nixos.org/manual/nixpkgs/stable/#sec-fhs-environments)
   sandbox that looks like a normal FHS Linux distro from the inside
   (`/lib64/ld-linux-x86-64.so.2` and friends actually exist at their
   conventional paths). This is heavier (it's a whole extra wrapper/mount
   namespace) but is the most robust fallback if you still hit dynamic
   linking errors from PTY sessions with the plain `braid` package —
   comparable to `nix-ld` for this one program.

If `braid` runs fine for you (LD_LIBRARY_PATH is often enough) stick with
`packages.braid`; if you see linker errors specifically when braid tries to
open a terminal/PTY, switch to `packages.braid-fhs` /
`pkgs.braid-fhs` from the overlay.

Darwin has none of this: `aarch64-darwin` binaries from `braid-releases` are
already signed and notarized by upstream, so `package.nix` just installs the
fetched file straight to `$out/bin/braid` (`dontStrip = true`, no
`autoPatchelfHook`, no wrapper) to avoid touching the signature.

## Outputs

For each of `x86_64-linux` and `aarch64-darwin`:

- `packages.<system>.braid` / `packages.<system>.default` — the package
  tracking whatever version the [`current`](./current) marker names
  (currently `0.2.2`).
- `packages.<system>.latest` — always the highest version under
  [`versions/`](./versions), regardless of what `current` points at.
- `packages.<system>."<version>"` — every individually tracked version, e.g.
  `packages.x86_64-linux."0.2.2"`.
- `packages.<system>.braid-fhs` (Linux only) — the `buildFHSEnv` variant, see
  above.
- `apps.<system>.default` — runs `braid`.
- `overlays.default` — adds `braid` (and, on Linux, `braid-fhs`) to `pkgs`.
- `formatter.<system>` — `nixfmt-rfc-style`, so `nix fmt` works.
- `homeManagerModules.default` — `programs.braid.enable` / `.package`.

## Versioning

Each `versions/<version>.json` records the upstream download URL, asset
name, Nix SRI hash, and byte size for both platforms, e.g.
[`versions/0.2.2.json`](./versions/0.2.2.json):

```json
{
  "version": "0.2.2",
  "platforms": {
    "x86_64-linux": {
      "asset": "braid-0.2.2-linux-x64",
      "url": "https://github.com/iambraid/braid-releases/releases/download/v0.2.2/braid-0.2.2-linux-x64",
      "hash": "sha256-...",
      "size": 76720525
    },
    "aarch64-darwin": { "...": "..." }
  }
}
```

`flake.nix` determines two things from that directory:

- `latestVersion`: the highest-semver `versions/*.json` file name.
- `currentVersion`: the contents of the [`current`](./current) file (falls
  back to `latestVersion` if that file is ever missing).

`packages.braid`/`packages.default` build from `currentVersion`;
`packages.latest` always builds from `latestVersion`. Ordinarily these are
the same version — `update.py` (below) advances both together — but keeping
them as two separate pieces of state means `current` can be rolled back by
hand (edit one line, commit) without losing or having to re-derive any
already-tracked version file, the same way nix-claude-code's `stable` marker
decouples "the default package" from "the newest version file that exists".

## Updating

[`update.py`](./update.py) is a small, dependency-free Python 3 script (no
Nix required to run it) that:

1. Resolves a target version — either given explicitly
   (`./update.py 0.2.3`) or, by default, whatever
   `https://api.github.com/repos/iambraid/braid-releases/releases/latest`
   currently reports.
2. Downloads both `braid-<version>-linux-x64` and
   `braid-<version>-darwin-arm64` from `iambraid/braid-releases`.
3. Hashes each with SHA-256 and converts to a Nix SRI hash.
4. Writes `versions/<version>.json`.
5. Advances the `current` marker to the new version, unless it's older than
   what `current` already points at (so a stray run against an old version
   can never regress the default package).

```console
$ ./update.py            # fetch whatever braid-releases currently calls "latest"
$ ./update.py 0.2.3       # fetch a specific version
$ ./update.py 0.2.2 --force  # re-fetch/overwrite an already-tracked version
```

[`.github/workflows/update.yaml`](./.github/workflows/update.yaml) runs this
daily (and on manual dispatch, optionally with a specific `version` input)
and — unlike nix-claude-code's `update.nu`, which pushes straight to `main`
— opens a pull request with the changed `versions/*.json` and `current` so
the [`check`](./.github/workflows/check.yaml) workflow builds both platforms
before it's merged.

## flake.lock

`flake.lock` **is** committed and pins `nixpkgs` to a specific `nixos-unstable`
revision. This matters more than it might look: `nix run github:iambraid/braid-nix`
fetches the flake from an immutable GitHub ref, and Nix cannot write a
generated lock file back to that ref — without a committed `flake.lock`,
every such invocation fails outright with `cannot write modified lock file
(use '--no-write-lock-file' to ignore)`. Committing the lock is what makes
`nix run`/`nix shell`/flake-input usage work out of the box.

Bump the pin the normal way:

```console
$ nix flake update
```

and commit the resulting `flake.lock`.

## Development

```console
$ nix build .#braid          # build for your current system
$ nix run .#braid -- --help
$ nix flake check -L
$ nix fmt                    # nixfmt-rfc-style
```

Note that this environment has no local `nix` available for the agent that
wrote this repo to test with — everything here was written to be correct by
inspection (hashes verified by hand-downloading and re-hashing both
binaries; `x86_64-linux` dynamic dependencies checked with `readelf -d`
against the actual downloaded binary) and is validated by
[`check.yaml`](./.github/workflows/check.yaml) on every push/PR, not by a
local build.

## License

The packaging code in this repository (Nix expressions, `update.py`, CI
config) is MIT-licensed — see [LICENSE](./LICENSE).

`braid` itself is proprietary/closed-source; only the binaries are
redistributed, unmodified, from
[iambraid/braid-releases](https://github.com/iambraid/braid-releases). This
repository does not change or grant any rights to that software beyond what
upstream already provides by publishing the binaries.
