# SpeakEasy — one-word shortcuts for the three toolchains.
# Every target is a shell command documented in README.md; nothing here is magic.

.DEFAULT_GOAL := help
.PHONY: help checks native dev build app rust clean

help: ## Show this list
	@grep -hE '^[a-zA-Z0-9_-]+:.*?## ' $(MAKEFILE_LIST) \
		| awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-8s\033[0m %s\n", $$1, $$2}'

checks: ## Build the Swift package and run every check suite
	swift build
	swift run SpeakEasyChecks

native: ## Compile the Swift helper into app/native/bin and app/src-tauri/resources
	./build-native.sh

dev: ## Run the app with hot reload (Vite + Tauri)
	cd app && npm run tauri dev

build: ## Build the .app bundle and installer
	cd app && npm run tauri build

app: ## Type-check and bundle the frontend on its own
	cd app && npm run build

rust: ## Type-check the Rust shell without bundling
	cd app/src-tauri && cargo check

clean: ## Remove build products (SwiftPM, Vite, Cargo, helper binaries)
	rm -rf .build app/dist app/src-tauri/target app/native/bin app/src-tauri/resources/speakeasy-native
