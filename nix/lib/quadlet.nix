# Helpers for Quadlet containers and loading nix2container images into rootful
# Podman storage.
{ lib, pkgs }:
let
  mkNix2ContainerRef =
    image: "localhost/quadlet/${image.imageName}:${lib.hashString "sha256" image.outPath}";

  # Copy only missing layers from the Nix store directly into rootful Podman
  # containers-storage via skopeo's `nix:` transport, serialized per image name
  # so concurrent `sisyphus-sync@*.service` starts and `sisyphus-worker-image.service`
  # never race on the same image reference.
  mkNix2ContainerLoad =
    podman: image:
    let
      ref = mkNix2ContainerRef image;
      safeName = lib.replaceStrings [ "/" ":" ] [ "-" "-" ] image.imageName;
    in
    pkgs.writeShellScript "quadlet-load-${safeName}" ''
      set -euo pipefail
      exec ${pkgs.util-linux}/bin/flock /run/quadlet-load-${safeName}.lock \
        ${pkgs.bash}/bin/bash -euo pipefail -c '
          if "$1" image exists "$2"; then
            exit 0
          fi
          exec "$3" "containers-storage:$2"
        ' _ ${lib.escapeShellArg (lib.getExe podman)} ${lib.escapeShellArg ref} ${lib.escapeShellArg (lib.getExe image.copyTo)}
    '';
in
{
  # Default file-descriptor limits used across mirror services.
  defaultUlimits = [ "nofile=80000:120000" ];

  # Shared helper for memory limits matching Docker's mem_limit / memswap_limit:
  # when disableSwap is true (Docker's memswap_limit == mem_limit), disallow
  # swap for the service cgroup.
  mkMemLimits =
    {
      memoryMax,
      disableSwap ? true,
    }:
    {
      MemoryMax = memoryMax;
    }
    // lib.optionalAttrs disableSwap {
      MemorySwapMax = "0";
    };

  # Systemd [Service] proxy environment for host `podman` image pulls when
  # upstream registries (docker.io, gcr.io) are unreachable directly.
  # IMPORTANT: Podman defaults to `--http-proxy=true`, which forwards host
  # HTTP(S)_PROXY/NO_PROXY into the container's own network namespace (where
  # 127.0.0.1 is NOT the host). Always pair with `mkPullProxyArgs` on
  # `containerConfig` so the proxy applies only to host `podman` pulls.
  mkPullProxyEnv =
    mihomoCfg:
    lib.optionalAttrs mihomoCfg.enable {
      Environment =
        let
          proxyUrl = "http://${mihomoCfg.localBindAddress}:${toString mihomoCfg.httpPort}";
        in
        [
          "HTTP_PROXY=${proxyUrl}"
          "HTTPS_PROXY=${proxyUrl}"
          "NO_PROXY=localhost,127.0.0.1,::1"
        ];
    };

  # Quadlet [Container] snippet paired with `mkPullProxyEnv` to prevent Podman
  # from forwarding host loopback proxy env vars into the container.
  mkPullProxyArgs =
    mihomoCfg:
    lib.optionalAttrs mihomoCfg.enable {
      PodmanArgs = [ "--http-proxy=false" ];
    };

  # Wrap a Quadlet container attrset with host mihomo pull-proxy settings
  # (`After`/`Wants` on `mihomo.service`, `PodmanArgs = [ "--http-proxy=false" ]`,
  # and `serviceConfig.Environment` proxy vars) without clobbering existing
  # `unitConfig`, `containerConfig`, or `serviceConfig` attributes.
  withPullProxy =
    mihomoCfg: container:
    if !mihomoCfg.enable then
      container
    else
      let
        proxyUrl = "http://${mihomoCfg.localBindAddress}:${toString mihomoCfg.httpPort}";
        unitCfg = container.unitConfig or { };
        containerCfg = container.containerConfig or { };
        serviceCfg = container.serviceConfig or { };
      in
      container
      // {
        unitConfig = unitCfg // {
          After = (unitCfg.After or [ ]) ++ [ "mihomo.service" ];
          Wants = (unitCfg.Wants or [ ]) ++ [ "mihomo.service" ];
        };
        containerConfig = containerCfg // {
          PodmanArgs = (containerCfg.PodmanArgs or [ ]) ++ [ "--http-proxy=false" ];
        };
        serviceConfig = serviceCfg // {
          Environment = (serviceCfg.Environment or [ ]) ++ [
            "HTTP_PROXY=${proxyUrl}"
            "HTTPS_PROXY=${proxyUrl}"
            "NO_PROXY=localhost,127.0.0.1,::1"
          ];
        };
      };

  # Content-addressed reference so rebuilding an image changes containerConfig.Image,
  # which changes the generated Quadlet unit text and triggers a systemd restart
  # under system-manager.
  inherit mkNix2ContainerRef mkNix2ContainerLoad;

  # Convenience snippet to merge into a `virtualisation.quadlet.containers.<name>`
  # definition for a nix2container image.
  withNix2ContainerImage =
    podman: image:
    let
      ref = mkNix2ContainerRef image;
      loader = mkNix2ContainerLoad podman image;
    in
    {
      containerConfig = {
        Image = ref;
        AutoUpdate = "disabled";
      };
      serviceConfig.ExecStartPre = [ "${loader}" ];
    };
}
