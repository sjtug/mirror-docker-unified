# Host-wide PATH and sudo configuration so Nix user/default profiles and
# system-manager binaries work uniformly across bash, zsh (login and non-login),
# and `sudo` (`nix profile add <package>; sudo <package-executable>`).
{
  lib,
  pkgs,
  ...
}:
let
  # Shared POSIX + zsh compatible PATH setup. Sourced from /etc/profile.d/ for
  # POSIX/bash login shells and from /etc/zsh/zshenv + /etc/zshenv for all zsh
  # invocations (Debian/Ubuntu zsh does not source /etc/profile.d/*).
  pathScript = pkgs.writeText "90-nix-path.sh" ''
    # Ensure user/default Nix profiles, system-manager binaries, and standard
    # sbin directories are on PATH without duplicating existing entries.
    _mirror_path_prepend() {
      case ":$PATH:" in
        *":$1:"*) ;;
        *) PATH="$1''${PATH:+:$PATH}" ;;
      esac
    }
    _mirror_path_append() {
      case ":$PATH:" in
        *":$1:"*) ;;
        *) PATH="''${PATH:+$PATH:}$1" ;;
      esac
    }

    for _mirror_sbin_dir in /usr/local/sbin /usr/sbin /sbin; do
      if [ -d "$_mirror_sbin_dir" ]; then
        _mirror_path_append "$_mirror_sbin_dir"
      fi
    done

    # Reverse of desired precedence because each call prepends:
    # /run/wrappers/bin > XDG nix profile > ~/.nix-profile > default nix profile > system-manager > existing PATH > sbin
    _mirror_path_prepend /run/system-manager/sw/bin
    _mirror_path_prepend /nix/var/nix/profiles/default/bin
    if [ -n "''${HOME:-}" ]; then
      _mirror_path_prepend "$HOME/.nix-profile/bin"
      _mirror_path_prepend "''${XDG_STATE_HOME:-$HOME/.local/state}/nix/profile/bin"
    fi
    _mirror_path_prepend /run/wrappers/bin

    export PATH
    unset _mirror_sbin_dir
    unset -f _mirror_path_prepend _mirror_path_append
  '';

  # Keep Debian/Ubuntu's default minimal-PATH fallback before sourcing the
  # shared Nix/system-manager PATH setup. Must stay silent (no stdout/stderr)
  # because zshenv runs on every zsh invocation including non-interactive SSH.
  zshenvText = ''
    if [ -z "''${PATH:-}" ] || [ "$PATH" = "/bin:/usr/bin" ]; then
      export PATH="/usr/local/bin:/usr/bin:/bin:/usr/games"
    fi
    if [ -r /etc/profile.d/90-nix-path.sh ]; then
      . /etc/profile.d/90-nix-path.sh
    fi
  '';

  # Static PAM environment PATH (strictly no `''${VAR}` expansion so Fedora 44's
  # libeconf-backed pam_env parses it identically to Debian 12 and Ubuntu 22.04).
  # Ensures non-login bash SSH sessions also have system-manager, default Nix
  # profile, and sbin directories before sudo runs.
  staticEnvironmentText = ''
    PATH="/run/wrappers/bin:/nix/var/nix/profiles/default/bin:/run/system-manager/sw/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/usr/local/games:/usr/games:/snap/bin"
  '';

  # Validated at Nix build time with `visudo -cf`. Filename intentionally has
  # no `.` because sudo ignores sudoers.d drop-ins containing dots.
  sudoersNixPath =
    pkgs.runCommand "sudoers-90-nix-path"
      {
        nativeBuildInputs = [ pkgs.sudo ];
      }
      ''
        cat > "$out" <<'EOF'
        # Preserve caller PATH so `nix profile add <pkg>; sudo <exe>` and
        # system-manager tools in /run/system-manager/sw/bin work under sudo.
        Defaults !secure_path
        Defaults env_keep += "PATH"
        EOF
        visudo -cf "$out"
      '';
in
{
  environment.etc = {
    "profile.d/90-nix-path.sh" = {
      replaceExisting = true;
      source = pathScript;
    };

    # Debian / Ubuntu zsh reads /etc/zsh/zshenv; Fedora zsh reads /etc/zshenv.
    "zsh/zshenv" = {
      replaceExisting = true;
      text = zshenvText;
    };
    "zshenv" = {
      replaceExisting = true;
      text = zshenvText;
    };

    "environment" = {
      replaceExisting = true;
      text = staticEnvironmentText;
    };

    # Must be a copied regular file owned by root:root with mode 0440 (sudo
    # rejects world-readable or wrongly-owned files in /etc/sudoers.d/).
    "sudoers.d/90-nix-path" = {
      replaceExisting = true;
      source = sudoersNixPath;
      mode = "0440";
      uid = 0;
      gid = 0;
    };
  };
}
