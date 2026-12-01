# Shared flake-parts tooling: supported systems, uv2nix Python workspace +
# mirror package builder (`mkSisyphusTooling`), per-system memoized `sisyphusTooling`,
# and host package/image bundle helper (`mkMirrorHostArgs`).
{
  inputs,
  nixLib,
  ...
}:
let
  inherit (nixLib) relativeToRoot;

  supportedSystems = [
    "x86_64-linux"
    "aarch64-linux"
    "aarch64-darwin"
  ];

  inTreePackageFiles = [
    (relativeToRoot "caddy-gen/nix/packages.nix")
    (relativeToRoot "gateway-gen/nix/packages.nix")
    (relativeToRoot "git-backend/nix/packages.nix")
    (relativeToRoot "scripts/nix/packages.nix")
  ];

  # Build the Python workspace (`virtualenv-dev`) and package set (`mirrorPkgs`),
  # optionally overriding the `sisyphus` source tree used for `sisyphus` and `sisyphus-schema-python`.
  mkSisyphusTooling =
    {
      pkgs,
      sisyphusSrc ? inputs.sisyphus-src,
    }:
    let
      inherit (pkgs) lib;
      inherit (inputs)
        pyproject-nix
        uv2nix
        uv2nix_hammer_overrides
        pyproject-build-systems
        ;

      workspace = uv2nix.lib.workspace.loadWorkspace {
        workspaceRoot = relativeToRoot ".";
      };
      pyproject = lib.importTOML (relativeToRoot "pyproject.toml");
      workspaceMembers = pyproject.tool.uv.workspace.members;

      pythonVersion = lib.strings.fileContents (relativeToRoot ".python-version");
      python = pkgs."python${lib.versions.major pythonVersion}${lib.versions.minor pythonVersion}";

      mirrorPkgs = pkgs.callPackage (relativeToRoot "nix/packages") {
        inherit inTreePackageFiles sisyphusSrc;
        python3Packages = python.pkgs;
      };

      sisyphusSchemaPython = mirrorPkgs.sisyphus-schema-python or null;
      hacks = pkgs.callPackage pyproject-nix.build.hacks { };

      overlay = workspace.mkPyprojectOverlay { sourcePreference = "wheel"; };
      pyprojectOverrides = lib.composeExtensions (uv2nix_hammer_overrides.overrides pkgs) (
        final: prev:
        let
          inherit (final) resolveBuildSystem;
          inherit (builtins) mapAttrs;
          buildSystemOverrides = {
            loguru.flit-core = [ ];
          };
        in
        mapAttrs (
          name: spec:
          prev.${name}.overrideAttrs (old: {
            nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ resolveBuildSystem spec;
          })
        ) buildSystemOverrides
      );

      basePythonSet =
        (pkgs.callPackage pyproject-nix.build.packages {
          inherit python;
        }).overrideScope
          (
            lib.composeManyExtensions [
              pyproject-build-systems.overlays.default
              overlay
              pyprojectOverrides
            ]
          );

      sisyphusSchemaOverlay =
        _final: _prev:
        lib.optionalAttrs (sisyphusSchemaPython != null) {
          sisyphus-schema = hacks.nixpkgsPrebuilt {
            from = sisyphusSchemaPython;
          };
        };

      editablePythonSet = basePythonSet.overrideScope (
        lib.composeManyExtensions [
          (workspace.mkEditablePyprojectOverlay {
            root = "$REPO_ROOT";
          })
          (
            final: prev:
            lib.genAttrs workspaceMembers (
              name:
              prev.${name}.overrideAttrs (old: {
                nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [
                  final.editables
                ];
              })
            )
          )
          sisyphusSchemaOverlay
        ]
      );

      devVenvDeps =
        workspace.deps.all
        // lib.optionalAttrs (sisyphusSchemaPython != null) {
          sisyphus-schema = [ ];
        };

      virtualenv-dev = editablePythonSet.mkVirtualEnv "${pyproject.project.name or "mirror-docker-unified"}-dev-env" devVenvDeps;
    in
    {
      inherit
        editablePythonSet
        sisyphusSchemaPython
        mirrorPkgs
        python
        virtualenv-dev
        ;
    };

  mkMirrorHostArgs = hostPackages: {
    mirrorImages = {
      caddy = hostPackages.image-caddy;
      git-backend = hostPackages.image-git-backend;
      rsyncd = hostPackages.image-rsyncd;
      rsync-gateway = hostPackages.image-rsync-gateway;
      mirror-intel = hostPackages.image-mirror-intel;
      sisyphus = hostPackages.image-sisyphus;
      yadex = hostPackages.image-yadex;
      frontend-siyuan = hostPackages.image-frontend-siyuan;
      frontend-zhiyuan = hostPackages.image-frontend-zhiyuan;
    };
    mirrorPackages = {
      inherit (hostPackages)
        caddy
        caddy-gen
        clash-geoip
        gateway-gen
        sisyphus
        mirror-repo-size-collector
        validate-ban-dream-mmdb
        yadex
        ;
    };
  };
in
{
  systems = supportedSystems;

  _module.args = {
    inherit
      supportedSystems
      mkSisyphusTooling
      mkMirrorHostArgs
      ;
  };

  perSystem =
    { pkgs, ... }:
    {
      _module.args.sisyphusTooling = mkSisyphusTooling { inherit pkgs; };
    };
}
