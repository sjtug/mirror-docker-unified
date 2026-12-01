# Declarative log-shipping tag extensions for systemd services and Quadlet containers.
#
# Allows each service module to opt in/out of centralized journald shipping
# (`mirror-log-shipper.service`) alongside its unit definition instead of
# enumerating unit names in `log-shipper.nix`.
{ lib, ... }:
{
  options = {
    systemd.services = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options.shipLogs = lib.mkOption {
            type = lib.types.bool;
            default = false;
            description = "Whether this systemd service's journald logs should be shipped to centralized ClickHouse.";
          };
        }
      );
    };

    virtualisation.quadlet.containers = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options.shipLogs = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = "Whether this Quadlet container's journald logs should be shipped to centralized ClickHouse.";
          };
        }
      );
    };
  };
}
