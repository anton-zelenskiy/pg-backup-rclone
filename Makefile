ENV_FILE ?= .env.local
export ENV_FILE

.PHONY: backup restore
backup:
	@bash scripts/local.sh backup

restore:
	@bash scripts/local.sh restore
