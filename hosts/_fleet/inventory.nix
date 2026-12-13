# Host names are also SSH aliases and directory names under hosts/.
{ lib, relativeToRoot }:
let
  entries = {
    mirror-siyuan = {
      role = "full-mirror";
      site = "siyuan";
      domain = "mirror.sjtu.edu.cn";
    };
    mirror-zhiyuan = {
      role = "full-mirror";
      site = "zhiyuan";
      domain = "mirrors.sjtug.sjtu.edu.cn";
    };
    mirror-ftp = {
      role = "mirror";
      site = "ftp";
      domain = "ftp.sjtu.edu.cn";
    };
    g-storage.role = "monitoring";
  };

  isMirror =
    host:
    lib.elem host.role [
      "mirror"
      "full-mirror"
    ];
  hosts = lib.mapAttrs (
    name: host:
    let
      module = relativeToRoot "hosts/${name}";
    in
    assert lib.assertMsg (isMirror host || host.role == "monitoring") "Unknown fleet role for ${name}";
    assert lib.assertMsg (builtins.pathExists (
      module + "/default.nix"
    )) "Missing host module for ${name}";
    host
    // {
      inherit module;
    }
    // lib.optionalAttrs (isMirror host) {
      configFile = module + "/config.kdl";
    }
  ) entries;
  mirrors = lib.filterAttrs (_: isMirror) hosts;
  fullMirrors = lib.filterAttrs (_: host: host.role == "full-mirror") mirrors;
  validMirror =
    name: host:
    lib.assertMsg (
      (host.site or "") != "" && (host.domain or "") != ""
    ) "Missing site or domain for ${name}"
    && lib.assertMsg (builtins.pathExists host.configFile) "Missing catalog for ${name}";
in
assert lib.all (name: validMirror name mirrors.${name}) (lib.attrNames mirrors);
assert lib.assertMsg (lib.allUnique (
  lib.catAttrs "site" (lib.attrValues mirrors)
)) "Duplicate mirror site";
assert lib.assertMsg (lib.allUnique (
  lib.catAttrs "domain" (lib.attrValues mirrors)
)) "Duplicate mirror domain";
{
  inherit hosts mirrors fullMirrors;
}
