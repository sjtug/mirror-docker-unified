SHELL := bash
.ONESHELL:
.SHELLFLAGS := -eu -o pipefail -c
.DELETE_ON_ERROR:
MAKEFLAGS += --no-builtin-rules
.DEFAULT_GOAL := help

# Replace <TAB> usage with block character `>`
ifeq ($(origin .RECIPEPREFIX), undefined)
  $(error This Make does not support .RECIPEPREFIX. Please use GNU Make 4.0 or later)
endif
.RECIPEPREFIX = >

NIX_FLAGS ?= --option warn-dirty false
DEPLOY_RS ?= nix run $(NIX_FLAGS) .\#deploy --
DEPLOY_FLAGS ?=
SYSTEM_MANAGER ?= system-manager

# SSH targets for register-*, deploy-sm-* and deploy-ssh-* (override with user@host).
SIYUAN_TARGET ?= mirror-siyuan
ZHIYUAN_TARGET ?= mirror-zhiyuan
FTP_TARGET ?= mirror-ftp
G_STORAGE_TARGET ?= g-storage

# Use `--ask-sudo-password` by default since `system-manager --target-host` runs
# remote ssh without a TTY; override with `SUDO_FLAGS=--sudo` for NOPASSWD sudo.
SUDO_FLAGS ?= --ask-sudo-password
SSH_MUX_OPTS ?= -oControlMaster=auto -oControlPath=/tmp/sm-ssh-%C -oControlPersist=60s
SM_SSH_FLAGS := $(foreach opt,$(SSH_MUX_OPTS),--ssh-option=$(opt))
REMOTE_NIX_DAEMON ?= /nix/var/nix/profiles/default/bin/nix-daemon

# Generate build-*, dry-deploy-*, deploy-*, deploy-sm-*, register-*, and deploy-ssh-* targets per host.
define mk_host_targets
build-$(1):
> nix build $$(NIX_FLAGS) --no-link .\#systemConfigs.$(2)

dry-deploy-$(1):
> $$(DEPLOY_RS) --dry-activate $$(DEPLOY_FLAGS) .\#$(2)

deploy-$(1):
> $$(DEPLOY_RS) $$(DEPLOY_FLAGS) .\#$(2)

register-$(1):
> $$(SYSTEM_MANAGER) register --flake .\#$(2) --target-host $$($(3)) $$(SUDO_FLAGS) $$(SM_SSH_FLAGS)

deploy-sm-$(1):
> $$(SYSTEM_MANAGER) switch --flake .\#$(2) --target-host $$($(3)) $$(SUDO_FLAGS) $$(SM_SSH_FLAGS)

deploy-ssh-$(1):
> path=$$$$(nix build $$(NIX_FLAGS) --no-link --print-out-paths .\#systemConfigs.$(2))
> echo "==> built $$$$path"
> NIX_SSHOPTS="$$(SSH_MUX_OPTS)" nix copy $$(NIX_FLAGS) --to "ssh-ng://$$($(3))?remote-program=$$(REMOTE_NIX_DAEMON)" "$$$$path"
> ssh -t $$(SSH_MUX_OPTS) $$($(3)) "sudo $$$$path/bin/register-profile && sudo $$$$path/bin/activate"
endef

help:
> @cat <<'EOF'
> Validation & formatting:
>   make check                  Run `nix flake check`
>   make build-systems          Build all systemConfigs + generators
>   make g-storage-check        Validate monitoring configs and build g-storage
>   make vector-check           Validate edge Vector config & contract tests
>   make format                 Format repository with `nix fmt`
>
> Remote SSH deployment (deploy-rs default, with magic rollback):
>   make deploy-{siyuan,zhiyuan,ftp,g-storage}      Deploy a host via `deploy-rs`
>   make deploy-systems                             Deploy all hosts via `deploy-rs`
>   make dry-deploy-{siyuan,zhiyuan,ftp,g-storage}  Dry-activate a host via `deploy-rs`
>   make build-{siyuan,zhiyuan,ftp,g-storage}       Build a single host profile locally
>   make register-{siyuan,zhiyuan,ftp,g-storage}    Pre-copy & register via `system-manager`
>   make deploy-sm-{siyuan,zhiyuan,ftp,g-storage}   Deploy via `system-manager --target-host`
>   make deploy-ssh-{siyuan,zhiyuan,ftp,g-storage}  Deploy via `nix copy` + interactive `ssh -t` sudo
>   make switch-local HOST=<name>                   Activate locally on target host
>
> Helpers:
>   make caddy-hash-password            Hash a password with the flake Caddy binary
>   make caddy-reload                   Reload Caddy inside rootful Podman on a mirror host
>   make rotate-git-credentials         Rotate SJTU GitLab PAT in secrets/mirrors/git-credentials.sops
>   make rotate-git-credentials-dry-run Inspect current GitLab PAT metadata without rotating
> EOF

# --- Validation & formatting ---

check:
> nix flake check $(NIX_FLAGS)

build-systems:
> nix eval $(NIX_FLAGS) --raw .\#systemConfigs \
>   --apply 'hosts: builtins.concatStringsSep "" (map (name: ".#systemConfigs." + name + "\n") (builtins.attrNames hosts))' \
>   | nix build $(NIX_FLAGS) --no-link --stdin .\#caddy-gen .\#gateway-gen

g-storage-check:
> nix build $(NIX_FLAGS) --no-link \
>   .\#checks.x86_64-linux.g-storage-configs \
>   .\#systemConfigs.g-storage

vector-check:
> ./vector/check.sh

format:
> nix fmt

# --- System Manager build & remote SSH deployment ---

$(eval $(call mk_host_targets,siyuan,mirror-siyuan,SIYUAN_TARGET))
$(eval $(call mk_host_targets,zhiyuan,mirror-zhiyuan,ZHIYUAN_TARGET))
$(eval $(call mk_host_targets,ftp,mirror-ftp,FTP_TARGET))
$(eval $(call mk_host_targets,g-storage,g-storage,G_STORAGE_TARGET))

deploy-systems:
> $(DEPLOY_RS) $(DEPLOY_FLAGS) .

switch-local:
> test -n "$${HOST:-}" || { echo "Set HOST to a fleet host name" >&2; exit 2; }
> $(SYSTEM_MANAGER) switch --flake .\#$$HOST --sudo

# --- Helpers ---

caddy-hash-password:
> nix run $(NIX_FLAGS) .\#caddy -- hash-password

caddy-reload:
> sudo podman exec -w /etc/caddy $${CADDY_CONTAINER:-siyuan-caddy} caddy reload

rotate-git-credentials:
> nix run $(NIX_FLAGS) .\#rotate-gitlab-credentials -- $(ROTATE_FLAGS)

rotate-git-credentials-dry-run:
> nix run $(NIX_FLAGS) .\#rotate-gitlab-credentials -- --dry-run $(ROTATE_FLAGS)

.PHONY: help check build-systems g-storage-check vector-check format \
  build-siyuan build-zhiyuan build-ftp build-g-storage \
  dry-deploy-siyuan dry-deploy-zhiyuan dry-deploy-ftp dry-deploy-g-storage \
  deploy-siyuan deploy-zhiyuan deploy-ftp deploy-g-storage deploy-systems \
  register-siyuan register-zhiyuan register-ftp register-g-storage \
  deploy-sm-siyuan deploy-sm-zhiyuan deploy-sm-ftp deploy-sm-g-storage \
  deploy-ssh-siyuan deploy-ssh-zhiyuan deploy-ssh-ftp deploy-ssh-g-storage \
  switch-local caddy-hash-password caddy-reload \
  rotate-git-credentials rotate-git-credentials-dry-run
