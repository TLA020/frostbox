SHELL := /bin/bash
.DEFAULT_GOAL := help
.PHONY: help doctor key gpus up ui tunnel ssh status logs bench guard stop down fmt

help: ## Show this list
	@grep -hE '^[a-z]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-8s %s\n", $$1, $$2}'

doctor: ## Check tools, key, SSH and GPU stock before spending anything
	@scripts/doctor.sh

key: ## Replace the Runpod API key (or: make key FILE=/path/to/key.txt)
	@scripts/set-key.sh $(FILE)

gpus: ## Prices and live stock: your candidates, then every card over 24 GB
	@scripts/gpu.sh

up: ## Rent a GPU (or resume). Asks first; `make up ARGS=--yes` skips the prompt
	@scripts/up.sh $(ARGS)

ui: ## Open the chat UI in a browser, through an SSH tunnel
	@LOCAL_PORT=$${LOCAL_PORT:-18081}; \
	( sleep 2; xdg-open "http://127.0.0.1:$$LOCAL_PORT" >/dev/null 2>&1 & ) ; \
	scripts/ssh.sh tunnel

tunnel: ## SSH tunnel only, no browser. For agents and headless use.
	@scripts/ssh.sh tunnel

ssh: ## Shell on the Pod
	@scripts/ssh.sh shell

status: ## Pod state, uptime, real hourly rate, time left
	@scripts/status.sh

logs: ## Tail the bootstrap log and the server log on the Pod
	@scripts/ssh.sh run 'echo "--- bootstrap ---"; tail -n 30 /workspace/frostbox/bootstrap.log 2>/dev/null; echo; echo "--- serve ---"; tail -n 50 /workspace/frostbox/serve.log 2>/dev/null'

bench: ## Tokens per second, measured on the Pod
	@scripts/bench.sh

guard: ## Terminate when the deadline recorded by 'make up' passes
	@scripts/guard.sh

stop: ## Stop the Pod, keep the disk (fast resume)
	@scripts/down.sh --stop

down: ## Terminate the Pod and delete the disk. Stops all billing.
	@scripts/down.sh --terminate

fmt: ## Shellcheck everything, if it is installed
	@command -v shellcheck >/dev/null && shellcheck scripts/*.sh || echo "shellcheck not installed"
