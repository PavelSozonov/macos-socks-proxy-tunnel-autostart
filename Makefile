# Convenience wrapper around the profile management scripts.
# Run `make` or `make help` to list targets.

SHELL := /bin/bash

.DEFAULT_GOAL := help
.PHONY: help check-gost setup status-all reconnect-all check-all lint \
        install uninstall install-tunnel install-http-proxy install-watchdog install-log-cap \
        uninstall-tunnel uninstall-http-proxy uninstall-watchdog uninstall-log-cap \
        status logs restart reconnect check

help: ## Show this help
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-22s\033[0m %s\n", $$1, $$2}'

check-gost: ## Verify that gost is installed and starts (brew install gost)
	@bash scripts/check-gost.sh >/dev/null

setup: ## Interactive wizard to create a profile config and install its launchd jobs
	@bash scripts/setup-profile.sh

status-all: ## Show state of all installed profiles
	@bash scripts/profile-all.sh status

reconnect-all: ## Reconnect all installed tunnels
	@bash scripts/profile-all.sh reconnect

check-all: ## Run end-to-end health checks for all installed profiles
	@bash scripts/profile-all.sh check

lint: ## Run the same checks as CI (pre-commit: whitespace, YAML, shellcheck, gitleaks)
	@pre-commit run --all-files

ifneq ($(strip $(TUNNEL)$(BRIDGE)),)
ifneq ($(strip $(TUNNEL)),)
ifneq ($(strip $(BRIDGE)),)
$(error Select one of TUNNEL or BRIDGE)
endif
PROFILE_KIND := tunnel
PROFILE_NAME := $(TUNNEL)
else
PROFILE_KIND := bridge
PROFILE_NAME := $(BRIDGE)
endif
export PROFILE_KIND PROFILE_NAME CONFIG
profile = bash scripts/profile.sh $(1) "$$PROFILE_KIND" "$$PROFILE_NAME" "$$CONFIG"

install uninstall:
	@echo "Use a component-specific install or uninstall target for a named profile." >&2; exit 1

install-tunnel install-http-proxy:
	@test "$(PROFILE_KIND)" = "$(if $(filter install-tunnel,$@),tunnel,bridge)" || { echo "Target does not match profile kind." >&2; exit 1; }
	@$(call profile,install)

uninstall-tunnel uninstall-http-proxy:
	@test "$(PROFILE_KIND)" = "$(if $(filter uninstall-tunnel,$@),tunnel,bridge)" || { echo "Target does not match profile kind." >&2; exit 1; }
	@$(call profile,uninstall)

install-watchdog uninstall-watchdog install-log-cap uninstall-log-cap status logs restart reconnect check:
	@$(call profile,$@)

else
PROFILE_HINT := Use 'make setup' or specify TUNNEL=<name> / BRIDGE=<name> (run 'make help' for details).

status: ## Show state of all profiles (or pass TUNNEL=<name> / BRIDGE=<name>)
	@bash scripts/profile-all.sh status

check: ## Run end-to-end health checks for all profiles (or pass TUNNEL=<name> / BRIDGE=<name>)
	@bash scripts/profile-all.sh check

reconnect: ## Reconnect all tunnels (or pass TUNNEL=<name>)
	@bash scripts/profile-all.sh reconnect

install: ## Guided setup hint (use 'make setup' or install-* with TUNNEL=/BRIDGE=)
	@echo "$(PROFILE_HINT)" >&2; exit 1

uninstall: ## Uninstall hint (use uninstall-* with TUNNEL=<name> / BRIDGE=<name>)
	@echo "$(PROFILE_HINT)" >&2; exit 1

install-tunnel: ## Install SSH SOCKS tunnel (requires TUNNEL=<name> CONFIG=<path>)
	@echo "$(PROFILE_HINT)" >&2; exit 1

install-http-proxy: ## Install gost HTTP bridge (requires BRIDGE=<name> CONFIG=<path>)
	@echo "$(PROFILE_HINT)" >&2; exit 1

install-watchdog: ## Install tunnel watchdog (requires TUNNEL=<name>)
	@echo "$(PROFILE_HINT)" >&2; exit 1

install-log-cap: ## Install log size cap (requires TUNNEL=<name> or BRIDGE=<name>)
	@echo "$(PROFILE_HINT)" >&2; exit 1

uninstall-tunnel: ## Uninstall SSH SOCKS tunnel and its auxiliary jobs (requires TUNNEL=<name>)
	@echo "$(PROFILE_HINT)" >&2; exit 1

uninstall-http-proxy: ## Uninstall gost HTTP bridge and its log cap (requires BRIDGE=<name>)
	@echo "$(PROFILE_HINT)" >&2; exit 1

uninstall-watchdog: ## Uninstall tunnel watchdog (requires TUNNEL=<name>)
	@echo "$(PROFILE_HINT)" >&2; exit 1

uninstall-log-cap: ## Uninstall log size cap (requires TUNNEL=<name> or BRIDGE=<name>)
	@echo "$(PROFILE_HINT)" >&2; exit 1

logs: ## Tail service log (requires TUNNEL=<name> or BRIDGE=<name>)
	@echo "$(PROFILE_HINT)" >&2; exit 1

restart: ## Apply config edits and restart with rollback (requires TUNNEL=<name> or BRIDGE=<name>)
	@echo "$(PROFILE_HINT)" >&2; exit 1

endif
