# Shared SJTUG mirror-host fleet defaults (public deployment policy shared by
# `mirror-siyuan`, `mirror-zhiyuan`, and `mirror-ftp`).
{ lib, nixLib, ... }:
let
  # Fastly's GitHub CDN IPv6 anycast pool. Public DNS omits AAAA records for the
  # release-asset hostnames, and `pkg-containers` advertises both A and AAAA
  # where IPv4 routes to congested US POPs. Pinning all four to Fastly IPv6 keeps
  # large transfers on direct CERNET2 IPv6 without Happy Eyeballs falling back to IPv4.
  fastlyGithubIpv6 = [
    "2606:50c0:8000::154"
    "2606:50c0:8001::154"
    "2606:50c0:8002::154"
    "2606:50c0:8003::154"
  ];

  sjtugExtraHosts = {
    "pkg-containers.githubusercontent.com" = fastlyGithubIpv6;
    "release-assets.githubusercontent.com" = fastlyGithubIpv6;
    "objects.githubusercontent.com" = fastlyGithubIpv6;
    "github-releases.githubusercontent.com" = fastlyGithubIpv6;
  };
in
{
  imports = [ ./mirror-secrets.nix ];

  mirror = {
    secrets.s3Env = lib.mkDefault (nixLib.relativeToRoot "secrets/mirrors/mirror-intel.sops.env");
    secrets.mirrorzTls = lib.mkDefault {
      caCert = nixLib.relativeToRoot "secrets/mirrors/mirrorz-ca.sops.crt";
      clientCert = nixLib.relativeToRoot "secrets/mirrors/mirrorz-client.sops.crt";
      clientKey = nixLib.relativeToRoot "secrets/mirrors/mirrorz-client.sops.key";
    };

    storage.s3 = {
      name = lib.mkDefault "jCloud S3";
      bucket = lib.mkDefault "899a892efef34b1b944a19981040f55b-oss01";
      endpoint = lib.mkDefault "https://s3.jcloud.sjtu.edu.cn";
      websiteEndpoint = lib.mkDefault "https://s3.jcloud.sjtu.edu.cn";
    };

    extraHosts = lib.mkDefault sjtugExtraHosts;

    proxyBypassHosts = lib.mkDefault (
      lib.unique (
        [
          "localhost"
          "127.0.0.1"
          "::1"
          "s3.jcloud.sjtu.edu.cn"
          "git.sjtu.edu.cn"
          "static.crates.io"
          "downloads.haskell.org"
        ]
        ++ lib.sort (a: b: a < b) (builtins.attrNames sjtugExtraHosts)
      )
    );

    caddy = {
      email = lib.mkDefault "sjtug-mirror-maintainers@googlegroups.com";
      mirrorIdHeader = lib.mkDefault "x-sjtug-mirror-id";
      plugins = {
        cerberus.exemptRemoteIps = lib.mkDefault [ "10.0.0.0/8" ];
        waf = {
          enable = lib.mkDefault true;
          ruleFiles = lib.mkDefault {
            "general-policy.json" = nixLib.relativeToRoot "caddy/waf/general-policy.json";
            "crawler-policy.json" = nixLib.relativeToRoot "caddy/waf/crawler-policy.json";
          };
          ruleFileOrder = lib.mkDefault [
            "general-policy.json"
            "crawler-policy.json"
          ];
        };
      };
    };

    vector = {
      org = lib.mkDefault "sjtug";
      centralForwarding = lib.mkDefault "required";
    };

    mirrorIntel.extraRocketSettings = lib.mkDefault {
      default.endpoints.sjtug_internal = "https://github.com/sjtug";
    };

    postgres.image = lib.mkDefault "docker.io/photonquantum/postgres-rsync-sjtug:latest";

    sisyphus.templatesFile = lib.mkDefault (nixLib.relativeToRoot "sisyphus/templates.kdl");

    rsyncGateway.databaseUrl = lib.mkDefault "postgres://rsync-sjtug@postgres/rsync-sjtug";

    # Explicit traffic sources, not automatic membership for new mirrors.
    s3Backfill.hotNixNar.hosts = lib.mkDefault [
      "mirror-siyuan"
      "mirror-zhiyuan"
    ];
  };
}
