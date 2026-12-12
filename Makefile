-include .env
export

SHELL := /bin/bash
.DEFAULT_GOAL := help
.PHONY: help doctor up ui ssh status logs bench stop down guard fmt

help: ## Show this list
	@grep -hE '^[a-z]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-8s %s\n", $$1, $$2}'

doctor: ## Check tools, key and SSH before spending anything
	@scripts/doctor.sh

up: ## Rent a GPU (or resume), install, download the model, start serving
	@scripts/up.sh

ui: ## Open the chat UI through an SSH tunnel
	@LOCAL_PORT=$${LOCAL_PORT:-18081}; \
	( sleep 2; xdg-open "http://127.0.0.1:$$LOCAL_PORT" >/dev/null 2>&1 & ) ; \
	scripts/ssh.sh tunnel

ssh: ## Shell on the Pod
	@scripts/ssh.sh shell

status: ## Pod state, uptime, estimated spend, time left
	@scripts/status.sh

logs: ## Tail the server log on the Pod
	@scripts/ssh.sh shell 'tail -n 80 /workspace/frostbox/serve.log'

bench: ## Tokens per second, measured on the Pod
	@scripts/bench.sh

guard: ## Terminate automatically at the deadline (MAX_HOURS, default from .env)
	@MAX_HOURS=$${MAX_HOURS:-4}; scripts/guard.sh

stop: ## Stop the Pod, keep the disk (fast resume)
	@scripts/down.sh --stop

down: ## Terminate the Pod and delete the disk. Stops all billing.
	@scripts/down.sh --terminate

fmt: ## Shellcheck everything, if it is installed
	@command -v shellcheck >/dev/null && shellcheck scripts/*.sh || echo "shellcheck not installed"
