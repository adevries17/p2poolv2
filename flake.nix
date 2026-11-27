{
  description = "P2Poolv2 - Peer to peer mining pool for bitcoin";

  inputs = {
    nixpkgs.url = "nixpkgs/nixos-26.05";
    flake-utils.url = "github:numtide/flake-utils";
    rust-overlay = {
      url = "github:oxalica/rust-overlay";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    crane.url = "github:ipetkov/crane";
    advisory-db = {
      url = "github:rustsec/advisory-db";
      flake = false;
    };
  };

  outputs =
    {
      self,
      advisory-db,
      nixpkgs,
      flake-utils,
      rust-overlay,
      crane,
      ...
    }:

    flake-utils.lib.eachDefaultSystem (
      system:
      let
        pkgs = import nixpkgs {
          inherit system;
          overlays = [ rust-overlay.overlays.default ];
        };
        # adopt rust toolchain from rust-toolchain.toml file
        rust = pkgs.rust-bin.fromRustupToolchainFile ./rust-toolchain.toml;

        # Native build inputs: tools needed at build time (pkg-config propagates
        # CFLAGS/LDFLAGS for the libraries below)
        nativeBuildInputs = with pkgs; [
          pkgs.cacert
          pkg-config
          pkgs.rustPlatform.bindgenHook
        ];

        # Build inputs: shared libraries the workspace links against
        buildInputs = with pkgs; [
          libclang
          openssl
          rocksdb
          zlib
          snappy
          zstd
          zeromq
        ];

        craneLib = (crane.mkLib pkgs).overrideToolchain rust;

        unfilteredRoot = ./.;
        src = nixpkgs.lib.fileset.toSource {
          root = unfilteredRoot;
          fileset = nixpkgs.lib.fileset.unions [
            # craneLib.filterCargoSources only keeps .rs and .toml files by default.
            (craneLib.fileset.commonCargoSources unfilteredRoot)
            # Include api server static files
            (nixpkgs.lib.fileset.maybeMissing ./p2poolv2_api/static)

            # include testing and clippy fixtures
            (nixpkgs.lib.fileset.fileFilter (
              file: file.hasExt "dat" || file.hasExt "txt" || file.hasExt "json" || file.hasExt "yml"
            ) unfilteredRoot)
          ];
        };

        # Common args shared across all crane builds
        commonArgs = {
          inherit src;
          strictDeps = true;
          buildInputs = buildInputs;
          nativeBuildInputs = nativeBuildInputs;
          pname = "p2poolv2";
        };

        # First build only dependencies (used as a shared cache by subsequent
        # builds).  Every binary links against this so the dependency tree is
        # built once.
        cargoArtifacts = craneLib.buildDepsOnly commonArgs;

        individualCrateArgs = commonArgs // {
          inherit cargoArtifacts;
          inherit (craneLib.crateNameFromCargoToml { inherit src; }) version;
          doCheck = false;
        };

        # Individual binary packages, each depending on the shared deps-only
        # build to avoid rebuilding the dependency tree.
        p2poolv2_node = craneLib.buildPackage (
          individualCrateArgs
          // {
            pname = "p2poolv2_node";
            cargoExtraArgs = "-p p2poolv2_node";
          }
        );

        p2poolv2_sim = craneLib.buildPackage (
          individualCrateArgs
          // {
            pname = "p2poolv2_sim";
            cargoExtraArgs = "-p p2poolv2_sim --features sim";
          }
        );

      in
      {
        devShells.default = pkgs.mkShell {
          nativeBuildInputs = [
            rust
            pkgs.cargo-nextest
            pkgs.pkg-config
            pkgs.rustPlatform.bindgenHook
            pkgs.just

            # needed for justfile
            pkgs.cargo-llvm-cov
            pkgs.cargo-deny
          ];
        };

        checks = {
          inherit p2poolv2_node p2poolv2_sim;

          p2poolv2-fmt = craneLib.cargoFmt (
            commonArgs
            // {
              inherit src;
            }
          );
          p2poolv2-doc = craneLib.cargoDoc (
            commonArgs
            // {
              inherit cargoArtifacts;
              cargoDocExtraArgs = "--all";
            }
          );
          p2poolv2-clippy = craneLib.cargoClippy (
            commonArgs
            // {
              inherit cargoArtifacts;
              cargoClippyExtraArgs = "--workspace --all-targets --all-features -- -D warnings";
            }
          );
          p2poolv2-nextest = craneLib.cargoNextest (
            commonArgs
            // {
              inherit cargoArtifacts;
            }
          );
          p2poolv2-deny = craneLib.cargoDeny (commonArgs // { inherit src; });
          p2poolv2-audit = craneLib.cargoAudit (commonArgs // { inherit src advisory-db; });
        };

        packages = {
          inherit p2poolv2_node p2poolv2_sim;

          # Default package: the main node binary
          default = p2poolv2_node;

        };

        apps = {
          p2poolv2_node = flake-utils.lib.mkApp {
            drv = p2poolv2_node;
          };
          p2poolv2_cli = {
            type = "app";
            program = "${p2poolv2_node}/bin/p2poolv2_cli";
          };
        };
      }
    );
}
