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

# Remote SSH deployment targets (override via env or `make deploy-siyuan SIYUAN_TARGET=...`).
SIYUAN_TARGET ?= comonad@mirror-siyuan
ZHIYUAN_TARGET ?= comonad@mirror-zhiyuan
FTP_TARGET ?= comonad@mirror-ftp
G_STORAGE_TARGET ?= sjtug@g-storage

# Use `--ask-sudo-password` by default since `system-manager --target-host` runs
# remote ssh without a TTY; override with `SUDO_FLAGS=--sudo` for NOPASSWD sudo.
SUDO_FLAGS ?= --ask-sudo-password
SSH_MUX_OPTS ?= -oControlMaster=auto -oControlPath=/tmp/sm-ssh-%C -oControlPersist=60s
SM_SSH_FLAGS := $(foreach opt,$(SSH_MUX_OPTS),--ssh-option=$(opt))
REMOTE_NIX_DAEMON ?= /nix/var/nix/profiles/default/bin/nix-daemon

# Local Docker Compose development images (`make up-local`).
NIX_IMAGES := caddy git-backend yadex sisyphus rsyncd rsync-gateway mirror-intel clash
PYTHON_ENV = nix build $(NIX_FLAGS) .\#virtualenv-dev --print-out-paths --no-link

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
>   make build-systems          Build all 3 systemConfigs + generators
>   make g-storage-check        Build g-storage profile
>   make vector-check           Validate edge Vector config & contract tests
>   make format                 Format repository with `nix fmt`
>
> Remote SSH deployment (deploy-rs default, with magic rollback):
>   make deploy-{siyuan,zhiyuan,g-storage}      Deploy a host via `deploy-rs`
>   make deploy-all                             Deploy all 3 hosts via `deploy-rs`
>   make dry-deploy-{siyuan,zhiyuan,g-storage}  Dry-activate a host via `deploy-rs`
>   make build-{siyuan,zhiyuan,g-storage}       Build a single host profile locally
>   make register-{siyuan,zhiyuan,g-storage}    Pre-copy & register via `system-manager`
>   make deploy-sm-{siyuan,zhiyuan,g-storage}   Deploy via `system-manager --target-host`
>   make deploy-ssh-{siyuan,zhiyuan,g-storage}  Deploy via `nix copy` + interactive `ssh -t` sudo
>   make switch-local HOST=<name>               Activate locally on target host
>
> Helpers & local Docker Compose development:
>   make caddy-gen-local        Regenerate caddy/Caddyfile.local
>   make caddy-hash-password    Hash a password with the flake Caddy binary
>   make caddy-reload           Reload Caddy inside rootful Podman on a mirror host
>   make nix-images             Build & load local dev nix2container images
>   make nix-image-frontend     Build & load frontend image (SITE=siyuan|zhiyuan)
>   make rotate-git-credentials         Rotate SJTU GitLab PAT in secrets/mirrors/git-credentials.sops
>   make rotate-git-credentials-dry-run Inspect current GitLab PAT metadata without rotating
>   make up-local               Start local Docker Compose dev stack
> EOF

# --- Validation & formatting ---

check:
> nix flake check $(NIX_FLAGS)

build-systems:
> nix build $(NIX_FLAGS) --no-link \
>   .\#systemConfigs.mirror-siyuan \
>   .\#systemConfigs.mirror-zhiyuan \
>   .\#systemConfigs.mirror-ftp \
>   .\#systemConfigs.g-storage \
>   .\#caddy-gen \
>   .\#gateway-gen

g-storage-check:
> ./hosts/g-storage/scripts/check-configs.sh

vector-check:
> ./vector/check.sh

format:
> nix fmt

# --- System Manager build & remote SSH deployment ---

$(eval $(call mk_host_targets,siyuan,mirror-siyuan,SIYUAN_TARGET))
$(eval $(call mk_host_targets,zhiyuan,mirror-zhiyuan,ZHIYUAN_TARGET))
$(eval $(call mk_host_targets,ftp,mirror-ftp,FTP_TARGET))
$(eval $(call mk_host_targets,g-storage,g-storage,G_STORAGE_TARGET))

deploy-all:
> $(DEPLOY_RS) $(DEPLOY_FLAGS) .

switch-local:
> test -n "$${HOST:-}" || { echo "Set HOST=mirror-siyuan|mirror-zhiyuan|mirror-ftp|g-storage" >&2; exit 2; }
> $(SYSTEM_MANAGER) switch --flake .\#$$HOST --sudo

# --- Helpers & local development ---

caddy-hash-password:
> nix run $(NIX_FLAGS) .\#caddy -- hash-password

caddy-gen-local:
> REPO_ROOT=$$PWD $$($(PYTHON_ENV))/bin/python3 caddy-gen/src/caddy-gen.py -i ./sisyphus -o ./caddy --site local

caddy-reload:
> sudo podman exec -w /etc/caddy $${CADDY_CONTAINER:-siyuan-caddy} caddy reload

nix-images:
> for img in $(NIX_IMAGES); do \
>   echo "==> building and loading image-$$img"; \
>   nix run $(NIX_FLAGS) .\#image-$$img.copyToDockerDaemon; \
> done

nix-image-frontend:
> nix run $(NIX_FLAGS) .\#image-frontend-$${SITE:-siyuan}.copyToDockerDaemon

rotate-git-credentials:
> nix run $(NIX_FLAGS) .\#rotate-gitlab-credentials -- $(ROTATE_FLAGS)

rotate-git-credentials-dry-run:
> nix run $(NIX_FLAGS) .\#rotate-gitlab-credentials -- --dry-run $(ROTATE_FLAGS)

up-local: caddy-gen-local nix-images
> docker compose -f docker-compose.yml -f docker-compose.local.yml up -d

.PHONY: help check build-systems g-storage-check vector-check format \
  build-siyuan build-zhiyuan build-ftp build-g-storage \
  dry-deploy-siyuan dry-deploy-zhiyuan dry-deploy-ftp dry-deploy-g-storage \
  deploy-siyuan deploy-zhiyuan deploy-ftp deploy-g-storage deploy-all \
  register-siyuan register-zhiyuan register-ftp register-g-storage \
  deploy-sm-siyuan deploy-sm-zhiyuan deploy-sm-ftp deploy-sm-g-storage \
  deploy-ssh-siyuan deploy-ssh-zhiyuan deploy-ssh-ftp deploy-ssh-g-storage \
  switch-local caddy-hash-password caddy-gen-local caddy-reload \
  nix-images nix-image-frontend \
  rotate-git-credentials rotate-git-credentials-dry-run up-local
