SHELL := /bin/bash
PY := .venv/bin/python
PIP := .venv/bin/pip
STYLUA := tools/bin/stylua
SELENE := tools/bin/selene
LUAMIN := node_modules/.bin/luamin
LUA55 := tools/bin/lua5.5
LUA32 := tools/bin/lua32

STYLUA_VERSION := 2.7.0
SELENE_VERSION := 0.33.0
LUA_VERSION := 5.5.1
LUA_FILES := $(shell find src tests -name '*.lua')
PACKAGE := dist/inkbrowser.xtapp
VERSION ?=
VERSION_ARG := $(if $(VERSION),--version $(VERSION),)

.PHONY: help setup icon version bundle minify format format-check lint test test-min test-lua55 test-lua32 check shots flows compliance bench bench-browser audit-engines package all clean distclean

help: ## Show this help.
	@grep -E '^[a-zA-Z0-9_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-14s\033[0m %s\n", $$1, $$2}'

setup: .venv tools/bin/stylua tools/bin/selene tools/bin/lua5.5 node_modules ## Install the pinned tools.

.venv:
	python3 -m venv .venv
	$(PIP) install -q --upgrade pip
	$(PIP) install -q -r requirements.txt

tools/bin/stylua:
	mkdir -p tools/bin /tmp/inkbrowser-tools
	curl -sSL -o /tmp/inkbrowser-tools/stylua.zip https://github.com/JohnnyMorganz/StyLua/releases/download/v$(STYLUA_VERSION)/stylua-linux-x86_64.zip
	unzip -o -q /tmp/inkbrowser-tools/stylua.zip -d /tmp/inkbrowser-tools
	mv /tmp/inkbrowser-tools/stylua $@
	chmod +x $@

tools/bin/selene:
	mkdir -p tools/bin /tmp/inkbrowser-tools
	curl -sSL -o /tmp/inkbrowser-tools/selene.zip https://github.com/KampfKarren/selene/releases/download/$(SELENE_VERSION)/selene-$(SELENE_VERSION)-linux.zip
	unzip -o -q /tmp/inkbrowser-tools/selene.zip -d /tmp/inkbrowser-tools
	mv /tmp/inkbrowser-tools/selene $@
	chmod +x $@

node_modules: package.json
	npm install --no-fund --no-audit

tools/bin/lua5.5:
	mkdir -p tools/bin /tmp/inkbrowser-tools
	curl -sSL -o /tmp/inkbrowser-tools/lua-$(LUA_VERSION).tar.gz https://www.lua.org/ftp/lua-$(LUA_VERSION).tar.gz
	tar -xzf /tmp/inkbrowser-tools/lua-$(LUA_VERSION).tar.gz -C /tmp/inkbrowser-tools
	$(MAKE) -C /tmp/inkbrowser-tools/lua-$(LUA_VERSION) -j4 posix
	cp /tmp/inkbrowser-tools/lua-$(LUA_VERSION)/src/lua $(LUA55)
	chmod +x $(LUA55)

tools/bin/lua32:
	rm -rf /tmp/inkbrowser-tools/lua32
	mkdir -p tools/bin /tmp/inkbrowser-tools/lua32
	curl -sSL -o /tmp/inkbrowser-tools/lua-$(LUA_VERSION).tar.gz https://www.lua.org/ftp/lua-$(LUA_VERSION).tar.gz
	tar -xzf /tmp/inkbrowser-tools/lua-$(LUA_VERSION).tar.gz -C /tmp/inkbrowser-tools/lua32
	$(MAKE) -C /tmp/inkbrowser-tools/lua32/lua-$(LUA_VERSION) -j4 posix CC="gcc -DLUA_32BITS"
	cp /tmp/inkbrowser-tools/lua32/lua-$(LUA_VERSION)/src/lua $(LUA32)
	chmod +x $(LUA32)

icon: ## Redraw icon.png.
	$(PY) tools/icon.py

version: ## Print this build's date-based semver.
	$(PY) tools/version.py $(VERSION_ARG)

bundle: ## Build the Lua bundle from src/ into build/.
	$(PY) bundle.py

minify: bundle ## Minify the bundle into build/*.min.lua.
	node tools/minify.js build/index.lua > build/index.min.lua
	@for src in build/lazy_*.lua; do \
		[ -e "$$src" ] || continue; \
		case "$$src" in *.min.lua) continue;; esac; \
		node tools/minify.js "$$src" > "$${src%.lua}.min.lua" || exit 1; \
	done
	@wc -c build/index.lua build/index.min.lua build/lazy_*.lua build/lazy_*.min.lua

format: tools/bin/stylua ## Format the Lua sources.
	$(STYLUA) $(LUA_FILES)

format-check: tools/bin/stylua ## Fail if the Lua sources are not formatted.
	$(STYLUA) --check $(LUA_FILES)

lint: tools/bin/selene ## Lint the Lua sources.
	$(SELENE) src tests

test: bundle ## Lua unit tests and host-stub UI tests.
	$(PY) tests/run_tests.py
	$(PY) tests/test_ui.py

test-min: minify ## Run the UI tests against the minified bundle.
	INKAPP_ENTRY=build/index.min.lua $(PY) tests/test_ui.py

test-lua55: $(LUA55) bundle ## Run the Lua unit tests on the device's Lua version.
	$(LUA55) tests/run_tests.lua

test-lua32: $(LUA32) bundle ## Run the Lua unit tests on the 32-bit Lua number model.
	$(LUA32) tests/run_tests.lua

check: format-check lint test test-lua55 test-lua32 bench-browser ## What CI runs.

shots: bundle ## Refresh screenshots in screenshots/.
	$(PY) tools/shot.py

flows: bundle ## Refresh animated GIF tours in screenshots/flows/.
	$(PY) tools/record.py

compliance: bundle ## Run the pinned HTML/CSS/JS feature compliance baseline.
	$(PY) tools/compliance.py

bench-browser: bundle ## Run deterministic page-heap and multi-page memory gate.
	$(PY) tools/bench_browser.py --gate

bench: bundle bench-browser ## Run packed bytecode, page-heap and execution benchmarks with gates.
	$(PY) tools/bench_bytecode_host.py
	$(LUA55) tools/bench_bytecode.lua
	$(LUA55) tools/bench_script_cache.lua

audit-engines: ## Audit bundled search engines against the live network.
	$(PY) tools/audit_engines.py

package: test-min ## Build the installable .xtapp from the minified bundle.
	mkdir -p build/app dist
	cp icon.png build/app/
	rm -rf build/app/data
	cp -R data build/app/data
	$(PY) tools/version.py $(VERSION_ARG) --stamp manifest.json build/app/manifest.json
	cp build/index.min.lua build/app/index.lua
	rm -f build/app/lazy_*.lua
	@for src in build/lazy_*.lua; do \
		[ -e "$$src" ] || continue; \
		case "$$src" in *.min.lua) continue;; esac; \
		base=$$(basename "$$src" .lua); \
		cp "$${src%.lua}.min.lua" "build/app/$$base.lua"; \
	done
	$(PY) tools/xtpack.py build/app -o $(PACKAGE)

all: check package

clean:
	rm -rf build dist

distclean: clean
	rm -rf tools/bin node_modules .venv
