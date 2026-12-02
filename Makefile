NIM ?= nim
NIMFLAGS ?= -d:release
UNAME := $(shell uname -s)
ifeq ($(UNAME),Darwin)
# macOS ships LibreSSL, which lacks what Open Drive needs: build against OpenSSL 3 from MacPorts (preferred) or Homebrew.
ifneq ($(wildcard /opt/local/bin/port),)
PFX := /opt/local
OSSL := /opt/local/libexec/openssl3
else
PFX := $(shell brew --prefix 2>/dev/null)
OSSL := $(shell brew --prefix openssl@3 2>/dev/null)
endif
NIMFLAGS += --passC:-I$(OSSL)/include --passC:-I$(PFX)/include --passL:-L$(OSSL)/lib --passL:-L$(PFX)/lib --passL:-Wl,-rpath,$(OSSL)/lib --passL:-Wl,-rpath,$(PFX)/lib
endif

.PHONY: all web assets opend odctl odmount test test-server test-client test-policy test-setup test-library test-audit test-stress test-zip test-notes apk test-desktop test-ui bench ci clean install pkg-macos
all: assets opend odctl $(if $(filter Windows%,$(UNAME)),,odmount)

web:
	cd web && npm install --no-audit --no-fund && npm run build

# The built UI (web/dist.bin) is committed, so a host that only wants to RUN Open Drive needs no Node.js or Python.
# With npm available the UI is rebuilt from web/src; without it the committed bundle is used as is.
assets:
	@if command -v npm >/dev/null 2>&1; then $(MAKE) web && python3 tools/pack_assets.py; \
	elif [ -f web/dist.bin ]; then echo "npm not found: using the prebuilt web/dist.bin"; \
	else echo "web/dist.bin is missing and npm is not installed"; exit 1; fi

bin:
	mkdir -p bin

opend: bin assets
	$(NIM) c $(NIMFLAGS) -o:bin/opend src/opend.nim
odctl: bin
	$(NIM) c $(NIMFLAGS) -o:bin/odctl src/odctl.nim
odmount: bin
	$(NIM) c $(NIMFLAGS) -o:bin/odmount src/odmount.nim

# --- CI gates. Every one of these must pass for a release. -------------------------------------
test-server: all
	python3 tests/e2e.py                       # TLS gates, auth, files, chunking, sync, WebDAV, pairing, revocation, WS, egress
test-client: all
	python3 tests/client_e2e.py                # odmount: pairing, mirror, delta, live watch, conflicts, FUSE mount (needs /dev/fuse)
test-stress: all
	python3 tests/stress_e2e.py                # parallel uploads while other devices connect; early-rejected uploads still get their answer
test-desktop: all
	cd desktop && npm ci --no-audit --no-fund && node test/proxy.test.js && ELECTRON_RUN_AS_NODE=1 ./node_modules/.bin/electron test/proxy.test.js && xvfb-run -a node test/app.test.js
test-zip: all
	python3 tests/zip_e2e.py                   # folder / multi-item download as a streamed zip (ZIP64=1 adds a 4.5 GiB case)
test-notes: all
	python3 tests/notes_dav_e2e.py             # what the Android Notes app does over WebDAV: listing, revisions, conflicts, delete
	node tests/ui_notes.mjs                    # web Notes in a browser: product switcher, editor, autosave, live update, conflicts
apk:
	cd android && ./gradlew --no-daemon assembleDebug    # output: android/app/build/outputs/apk/debug/app-debug.apk; needs the Android SDK (ANDROID_HOME)
test-ui: all
	@echo "start a daemon, then: node tests/ui.mjs <invite-code>   (see docs/TESTING.md)"
test-library: all
	python3 tests/library_e2e.py               # plain-file storage model, host-side changes, adopt-in-place, offline drives
test-audit: all
	python3 tests/audit_e2e.py                 # per-person folders + opt-in, read-only, audited admin browsing
test-setup: all
	python3 tests/setup_e2e.py                 # zero-config first run + setup code + opt-in LAN admin
test-policy: all
	python3 tests/policy_e2e.py                # SMTP invites (fake server) + require_totp enforcement
test: test-server test-client test-policy test-setup test-library test-audit test-stress test-notes test-zip
ci: test
bench: all
	python3 tests/bench.py

install: all
	install -m 0755 bin/opend bin/odctl bin/odmount $(DESTDIR)/usr/local/bin/
pkg-macos:
	packaging/macos/build-pkg.sh
clean:
	rm -rf bin web/dist web/dist.bin web/node_modules nimcache
