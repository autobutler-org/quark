SHELL := bash
.SHELLFLAGS = -e -c
.DEFAULT_GOAL := help
.ONESHELL:
.SILENT:

# .ONESHELL needs GNU Make 3.82+. macOS ships 3.81, where it is silently ignored and
# every recipe line runs in its own shell -- multi-line `if` blocks then die with
# "syntax error: unexpected end of file", which points nowhere near the real problem.
MIN_MAKE := 3.82
ifneq ($(firstword $(sort $(MAKE_VERSION) $(MIN_MAKE))),$(MIN_MAKE))
$(error GNU Make $(MAKE_VERSION) is too old; this Makefile needs $(MIN_MAKE)+. \
On macOS run `brew install make` and use `gmake`, or put \
"$$(brew --prefix)/opt/make/libexec/gnubin" first on PATH.)
endif

# The bare `export` below exports every variable, so make expands all of them into
# each recipe's environment. A `?=` or `=` variable holding a $(shell ...) is
# recursively expanded and re-runs its subprocess every single time -- which cost
# ~50 seconds per invocation before the := conversions below. Keep shell-backed
# variables simply-expanded, and use $(or ...) so an override still wins. See #1726.
ifneq (,$(wildcard ./.env))
    include .env
    export
endif

# PostgreSQL is Quark's sole runtime database (#4609). The host port compose.yaml
# publishes PostgreSQL on is exported so compose.yaml, the URL below, and check/db
# all read this one value. The image is POSTGRES_IMAGE, pinned in compose.yaml.
export POSTGRES_PORT ?= 5432
POSTGRES_URL = postgres://quark:quark@$(1):$(2)/quark?sslmode=disable
export QUARK_DATABASE_URL ?= $(call POSTGRES_URL,127.0.0.1,$(POSTGRES_PORT))
DB_ENV := QUARK_DATABASE_URL='$(QUARK_DATABASE_URL)'
# serve/docker: a container cannot reach the host's loopback, where compose.yaml publishes
# PostgreSQL, so it joins the compose network and uses the service name instead. The port
# is the container's own 5432 there: POSTGRES_PORT only moves the one published on the host.
DOCKER_DB_ARGS := --network quark_default \
	-e QUARK_DATABASE_URL='$(call POSTGRES_URL,postgres,5432)'

# Keep git's per-invocation environment out of recipes. When make runs from a git
# hook (see `make setup/hooks`), git exports GIT_DIR and friends pointing at this
# repository. Flutter reads its own version with git, so it then inspects the wrong
# checkout, reports 0.0.0-unknown, and every pub resolution fails against the
# `flutter:` version pinned in pubspec.yaml.
# check/fast passes GIT_INDEX_FILE back into its script on purpose.
# `git commit -- paths` points that variable at a temporary index.
unexport GIT_DIR
unexport GIT_INDEX_FILE
unexport GIT_WORK_TREE
unexport GIT_PREFIX

# Tests keep Quark's data in a temporary HOME. A data directory set in the
# developer's shell would win over it and point them at real files (#5626).
ifneq ($(filter test/%,$(MAKECMDGOALS)),)
unexport QUARK_DATA_DIR
unexport QUARK_STATE_DIR
endif

GO := $(shell which go)
# The CI tool pins below are bumped by Renovate (renovate.json, customManagers) and read by
# .github/actions/setup-* to key the tool cache, so keep each on one `NAME := vX.Y.Z` line.
# renovate: datasource=go depName=github.com/alphawavesystems/flutter-probe
PROBE_VERSION := v0.35.0
# renovate: datasource=go depName=github.com/sqlc-dev/sqlc
SQLC_VERSION := v1.32.0
# renovate: datasource=go depName=github.com/swaggo/swag
SWAG_VERSION := v1.16.6
# renovate: datasource=go depName=github.com/golangci/golangci-lint/v2
GOLANGCI_LINT_VERSION := v2.16.0
# renovate: datasource=go depName=golang.org/x/vuln
GOVULNCHECK_VERSION := v1.11.0
# The CI images install these. ci-image.yml reads them and passes them as build args.
# renovate: datasource=github-tags depName=docker/cli extractVersion=^v(?<version>.+)$
DOCKER_VERSION := 29.10.2
# renovate: datasource=github-releases depName=actions/runner extractVersion=^v(?<version>.+)$
RUNNER_VERSION := 2.339.1
# renovate: datasource=github-releases depName=mikefarah/yq
YQ_VERSION := v4.55.1
# The Android command-line tools in the CI images, by Google's build number. Renovate has no
# datasource for the Android SDK, so this is bumped by hand.
ANDROID_CMDLINE_TOOLS_VERSION := 13114758
# The restic the production image gets from Debian 13, for the tests that run it (#5768). No
# `# renovate:` line: bump it by hand when that image's restic changes, with the hashes from the
# release's SHA256SUMS.
RESTIC_VERSION := v0.18.0
RESTIC_SHA256_amd64 := 98f6dd8bf5b59058d04bfd8dab58e196cc2a680666ccee90275a3b722374438e
RESTIC_SHA256_arm64 := ce18179c25dc5f2e33e3c233ba1e580f9de1a4566d2977e8d9600210363ec209
# The LiveKit server the voice room tests run (#5935). No `# renovate:` line: bump it by hand, with
# the hashes from the release's checksums.txt.
LIVEKIT_VERSION := v1.14.1
LIVEKIT_SHA256_amd64 := 29343c0fec9fd0ef87e68fd339eb7aae4b8c9c22217db7b5695bb0290f91eb54
LIVEKIT_SHA256_arm64 := b1c0e69aee187f43b31bf819abd269458a1d592cea10a6b2e7b839739740d21b
# The mermaid build the Markdown viewer draws diagrams with (#4523), committed under
# assets/mermaid/. Bumped by hand: change it, run `make generate/frontend/mermaid` and commit.
MERMAID_VERSION := 12.4.1
AIR := $(shell which air)
# Only ask Go for its defaults when Go is actually installed. On a macOS CI runner
# without it, $(GO) is empty and the shell call becomes `env GOOS`, which floods the
# log with "env: GOOS: No such file or directory" on every recipe.
ifneq ($(GO),)
export GOOS := $(or $(GOOS),$(shell $(GO) env GOOS))
export GOARCH := $(or $(GOARCH),$(shell $(GO) env GOARCH))
endif
export GOPROXY ?= https://proxy.golang.org,direct

ENTRYPOINT := ./cmd/quark
EXE := ./build/quark

# The app version comes from the most recent git tag, so a build can never claim a
# version that was never released. pubspec.yaml deliberately has no `version:` field --
# it was a second place to edit and drifted from the tags it was meant to track.
# Override with BUILD_NAME=X.Y.Z.
BUILD_NAME := $(or $(BUILD_NAME),$(shell git describe --tags --abbrev=0 2>/dev/null | sed -E 's/^v//'))

# Dev runs get no tag: `flutter run` stamps no --build-name, on purpose -- a dirty
# working tree must not report itself as a released version. The commit identifies it
# instead, passed as a Dart compile-time constant so it reaches web the same as mobile
# (version.json is a release-build artifact; --build-number is an integer on Android).
# Seven characters to match what the Quark's own commit is shortened to in Settings.
GIT_SHA := $(or $(GIT_SHA),$(shell git rev-parse --short=7 HEAD 2>/dev/null))
FLUTTER_RUN_DEFINES := $(if $(GIT_SHA),--dart-define=GIT_SHA=$(GIT_SHA),)

# Flutter Probe e2e: set PROBE_AGENT=1 (or true) to embed and start ProbeAgent.
# Used by `make test/probe` and optional for `make serve/frontend/mobile`.
PROBE_AGENT ?= 0
ifeq ($(PROBE_AGENT),1)
FLUTTER_RUN_DEFINES += --dart-define=PROBE_AGENT=true
endif
ifeq ($(PROBE_AGENT),true)
FLUTTER_RUN_DEFINES += --dart-define=PROBE_AGENT=true
endif

# AS_ROOT=1 runs the backend targets under sudo. Needed for USB device mounting
# on Linux, and for binding the privileged :443 port that the secure targets use.
# The env assignment is placed after sudo (via `env`) rather than before it, so
# it survives sudo's environment scrubbing without depending on `sudo -E` being
# permitted by sudoers.
ifeq ($(AS_ROOT),1)
SUDO := sudo
else
SUDO :=
endif

# Auto-detect Chromium-based browser for Flutter web if CHROME_EXECUTABLE
# is not already set.  Brave is checked first because users who removed
# Chrome in favour of Brave still need a Chromium engine for Flutter.
ifndef CHROME_EXECUTABLE
  ifneq (,$(shell test -f '/Applications/Brave Browser.app/Contents/MacOS/Brave Browser' && echo found))
    export CHROME_EXECUTABLE := /Applications/Brave Browser.app/Contents/MacOS/Brave Browser
  endif
endif

UNAME_S := $(shell uname -s)
UNAME_M := $(shell uname -m)
# Anchor on the key. An unanchored "flutter: " also matches a dependency whose name ends in flutter.
FLUTTER_VERSION := $(shell grep -Eo '^[[:space:]]*flutter:[[:space:]]+[^[:space:]]+' pubspec.yaml | sed -E 's/^[[:space:]]*flutter:[[:space:]]+//')
GO_MOD_VERSION := $(shell awk '/^go /{print $$2; exit}' go.mod)
export GOTOOLCHAIN=go$(GO_MOD_VERSION)

.PHONY: clean
clean: clean/go clean/flutter clean/docker clean/postgres ## Clean all build and test artifacts

.PHONY: clean/go
clean/go: ## Clean Go build artifacts
	rm -rf ./build

.PHONY: clean/flutter
clean/flutter: ## Clean flutter project
	flutter clean

# Deliberately not dependent on check/docker, and silent about every failure: `clean` is run
# casually and on machines with no Docker at all, so a missing daemon or a container that was
# never created is nothing to report. Leaves $(DOCKER_VOLUME) alone -- that is the user's data,
# not a build artifact.
.PHONY: clean/docker
clean/docker: ## Remove the $(DOCKER_CONTAINER) container (keeps the $(DOCKER_VOLUME) volume)
	docker rm -f $(DOCKER_CONTAINER) >/dev/null 2>&1 || true

# Silent for the same reason as clean/docker. Leaves the quark_postgres volume alone, so the
# next `make serve/postgres` comes back with the same data; clean/postgres/data drops it.
.PHONY: clean/postgres
clean/postgres: ## Stop the development PostgreSQL (keeps its data)
	docker compose down >/dev/null 2>&1 || true

.PHONY: clean/postgres/data
clean/postgres/data: check/docker/compose ## Stop the development PostgreSQL and delete its data
	docker compose down --volumes
	echo "The development database is gone. make serve/postgres starts an empty one."

.PHONY: setup
setup: setup/gotools setup/probe setup/air setup/sqlc setup/swag setup/flutter setup/skills setup/hooks ## Setup development environment

.PHONY: setup/skills
setup/skills: ## Install the pub package skills bundled with our packages
	# Reads every workspace dependency's `skills/` directory and writes the
	# ones it finds into .claude/skills (Claude Code) and .agents/skills
	# (everything else). Both are gitignored, so this leaves the tree clean.
	dart run skills@ get --all

.PHONY: setup/wrk
setup/wrk: ## Install wrk load-testing CLI
ifeq ($(UNAME_S),Linux)
	sudo apt-get update -y
	sudo apt-get install -y wrk
else ifeq ($(UNAME_S),Darwin)
	brew install wrk
else
	$(error "Unsupported OS: $(UNAME_S)")
endif

.PHONY: setup/test-tools
setup/test-tools: ## Install the programs the backend tests check Quark against: restic, zbarimg, exiftool, livekit-server
ifeq ($(UNAME_S),Linux)
	sudo apt-get update -y
	sudo apt-get install -y --no-install-recommends libimage-exiftool-perl zbar-tools
	# CI runs this for every backend change, and compiling restic took 44 s of it (#5789).
	archive="$$(mktemp)"
	curl -fsSL --retry 3 -o "$$archive" "https://github.com/restic/restic/releases/download/$(RESTIC_VERSION)/restic_$(RESTIC_VERSION:v%=%)_linux_$(GOARCH).bz2"
	echo "$(RESTIC_SHA256_$(GOARCH))  $$archive" | sha256sum -c -
	bin="$$($(GO) env GOPATH)/bin"
	mkdir -p "$$bin"
	bzip2 -dc "$$archive" > "$$bin/restic"
	chmod +x "$$bin/restic"
	curl -fsSL --retry 3 -o "$$archive" "https://github.com/livekit/livekit/releases/download/$(LIVEKIT_VERSION)/livekit_$(LIVEKIT_VERSION:v%=%)_linux_$(GOARCH).tar.gz"
	echo "$(LIVEKIT_SHA256_$(GOARCH))  $$archive" | sha256sum -c -
	tar -xzf "$$archive" -C "$$bin" livekit-server
else ifeq ($(UNAME_S),Darwin)
	brew install exiftool zbar livekit
	$(GO) install github.com/restic/restic/cmd/restic@$(RESTIC_VERSION)
else
	$(error "Unsupported OS: $(UNAME_S)")
endif

.PHONY: setup/air
setup/air: ## Install air tool
	$(GO) install github.com/air-verse/air@latest

.PHONY: setup/cocoapods
setup/cocoapods: ## Setup CocoaPods for iOS development
ifeq ($(UNAME_S),Darwin)
	brew install ruby
	$$(brew --prefix)/opt/ruby/bin/gem install cocoapods
	echo "Make sure to put $$(gem env gemdir)/bin in your PATH to use the installed cocoapods"
else
	$(error "CocoaPods setup is only supported on macOS")
endif

.PHONY: setup/flutter
setup/flutter: ## Install Flutter tools
	if [ -d "${HOME}/flutter" ]; then
		echo "Flutter already installed at ${HOME}/flutter"
		exit 0
	fi
	if [ -z "$(FLUTTER_VERSION)" ]; then
		echo "Error: Could not determine Flutter version from pubspec.yaml"
		exit 1
	fi
	echo "Installing Flutter version $(FLUTTER_VERSION)"
ifeq ($(UNAME_S),Linux)
	sudo apt-get update -y
	sudo apt-get install -y \
		curl \
		git \
		libglu1-mesa \
		unzip \
		xz-utils \
		zip
ifeq ($(UNAME_M),aarch64)
	# The official Flutter Linux tarball ships with an x86_64 Dart SDK only.
	# On ARM64 (e.g. Raspberry Pi), we download the tarball for Flutter's tooling
	# and directory structure, then swap in the native ARM64 Dart SDK from apt.
	curl --fail -L \
		"https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_$(FLUTTER_VERSION)-stable.tar.xz" \
		-o /tmp/flutter.tar.xz
	tar -xf /tmp/flutter.tar.xz -C "${HOME}"
	rm -f /tmp/flutter.tar.xz
	# Install ARM64 Dart SDK
	curl -fsSL https://dl-ssl.google.com/linux/linux_signing_key.pub | sudo gpg --dearmor -o /usr/share/keyrings/dart.gpg
	echo 'deb [signed-by=/usr/share/keyrings/dart.gpg arch=arm64] https://storage.googleapis.com/download.dartlang.org/linux/debian stable main' | sudo tee /etc/apt/sources.list.d/dart_stable.list
	sudo apt-get update -y
	sudo apt-get install -y dart
	# Replace the x86_64 Dart SDK bundled with Flutter with the native ARM64 one
	rsync -a /usr/lib/dart/ "${HOME}/flutter/bin/cache/dart-sdk/"
	# Remove the pre-compiled x86_64 flutter_tools snapshot so Flutter rebuilds it
	# with the ARM64 Dart SDK on first run
	rm -f "${HOME}/flutter/bin/cache/flutter_tools.snapshot" \
		  "${HOME}/flutter/bin/cache/flutter_tools.stamp"
else
	curl --fail -L \
		"https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_$(FLUTTER_VERSION)-stable.tar.xz" | \
			tar \
				-xJf - \
				-C "${HOME}"
endif
else ifeq ($(UNAME_S),Darwin)
	rm -f flutter.zip
	set -v
	curl --fail -L \
		"https://storage.googleapis.com/flutter_infra_release/releases/stable/macos/flutter_macos_arm64_$(FLUTTER_VERSION)-stable.zip" \
		-o flutter.zip
	unzip flutter.zip -d "${HOME}"
	rm -f flutter.zip

	echo "Since on Mac, setting up iOS development environment..."
	$(MAKE) setup/ios
else
	$(error "Unsupported OS: $(UNAME_S)")
endif

.PHONY: setup/gotools
setup/gotools: setup/gotools/golangci-lint setup/gotools/govulncheck ## Install go tools (editor tools float, linters are pinned)
	$(GO) install golang.org/x/tools/gopls@latest
	$(GO) install github.com/cweill/gotests/gotests@latest
	$(GO) install github.com/josharian/impl@latest
	$(GO) install github.com/haya14busa/goplay/cmd/goplay@latest
	$(GO) install github.com/go-delve/delve/cmd/dlv@latest

# CI images install only these two (not the editor tools above), through ci/common.sh.
.PHONY: setup/gotools/golangci-lint
setup/gotools/golangci-lint: ## Install the pinned golangci-lint
	$(GO) install github.com/golangci/golangci-lint/v2/cmd/golangci-lint@$(GOLANGCI_LINT_VERSION)

.PHONY: setup/gotools/govulncheck
setup/gotools/govulncheck: ## Install the pinned govulncheck
	$(GO) install golang.org/x/vuln/cmd/govulncheck@$(GOVULNCHECK_VERSION)

.PHONY: setup/ios
setup/ios: setup/cocoapods ## Setup iOS development environment
ifeq ($(UNAME_S),Darwin)
	sudo sh -c 'xcode-select -s /Applications/Xcode.app/Contents/Developer && xcodebuild -runFirstLaunch'
	sudo xcodebuild -license
	xcodebuild -downloadPlatform iOS
	sudo softwareupdate --install-rosetta --agree-to-license
else
	$(error "iOS development environment setup is only supported on macOS")
endif

.PHONY: setup/sqlc
setup/sqlc: ## Install sqlc tool
	$(GO) install github.com/sqlc-dev/sqlc/cmd/sqlc@$(SQLC_VERSION)

.PHONY: setup/probe
setup/probe: ## Install the Flutter Probe e2e CLI and its MCP server (probe, probe-mcp)
	$(GO) install github.com/alphawavesystems/flutter-probe/cmd/probe@$(PROBE_VERSION)
	$(GO) install github.com/alphawavesystems/flutter-probe/cmd/probe-mcp@$(PROBE_VERSION)

.PHONY: setup/swag
setup/swag: ## Install swag tool
	$(GO) install github.com/swaggo/swag/cmd/swag@$(SWAG_VERSION)

.PHONY: setup/gremlins
setup/gremlins: ## Install the gremlins mutation-testing tool (used by test/mutation/backend)
	$(GO) install github.com/go-gremlins/gremlins/cmd/gremlins@v0.6.0

.PHONY: setup/raw-samples
setup/raw-samples: ## Download and verify the RAW camera samples the photo tests read (about 286 MB, once)
	./scripts/fetch-raw-samples.bash

.PHONY: setup/hooks
setup/hooks: ## Install git hooks
	ln -sf "$(PWD)/git/hooks/pre-commit" .git/hooks/pre-commit
	ln -sf "$(PWD)/git/hooks/commit-msg" .git/hooks/commit-msg
	echo "✅ Git hooks installed"

.PHONY: setup/node
setup/node: ## Install and use the Node.js version from .nvmrc via nvm
	if [ ! -s "$$HOME/.nvm/nvm.sh" ]; then
		echo "nvm is not installed. See https://github.com/nvm-sh/nvm#installing-and-updating"
		exit 1
	fi
	. "$$HOME/.nvm/nvm.sh" && nvm install && nvm use

##@ Development

.PHONY: build
build: ## Build web frontend and backend
	$(MAKE) build/frontend/web
	$(MAKE) build/backend

# Only the commit, never Semver: a dev binary stays NOSEMVER, which CompareVersions
# answers with 2, its "not a release" result, rather than ordering it against releases.
#
# Every way of starting the backend needs this, `go run` most of all: it records no
# vcs.revision at all, so a `serve/backend` process has nothing to fall back on and
# reports NOCOMMIT without it.
GO_LDFLAGS := $(if $(GIT_SHA),-ldflags "-X github.com/autobutler-org/quark/pkg/util/versionutil.GitCommit=$(GIT_SHA)",)

.PHONY: build/backend
build/backend: internal/server/public/stub.txt generate/backend ## Build backend
	mkdir -p ./build
	$(GO) build $(GO_LDFLAGS) -o $(EXE) $(ENTRYPOINT)

.PHONY: build/push-relay
build/push-relay: ## Build the stateless zero-knowledge APNs wake relay
	mkdir -p ./build
	$(GO) build $(GO_LDFLAGS) -o ./build/push-relay ./cmd/push-relay

internal/server/public/stub.txt: ## Ensure public directory exists for embedding
	mkdir -p ./internal/server/public
	touch ./internal/server/public/stub.txt

.PHONY: build/frontend
build/frontend: ## Build mobile app
ifeq ($(UNAME_S),Linux)
	make build/frontend/android
else ifeq ($(UNAME_S),Darwin)
	make build/frontend/ios
else
	$(error "Unsupported OS: $(UNAME_S)")
endif

FLUTTER_BUILD_MODE ?= debug

.PHONY: build/frontend/android
build/frontend/android: generate/frontend/sbom ## Build Android app
	flutter build apk --$(FLUTTER_BUILD_MODE) $(if $(BUILD_NAME),--build-name=$(BUILD_NAME),)
	./scripts/check-android-page-size.bash "build/app/outputs/flutter-apk/app-$(FLUTTER_BUILD_MODE).apk"

.PHONY: build/frontend/android/probe
build/frontend/android/probe: generate/frontend/sbom ## Build Android debug APK with Flutter ProbeAgent enabled
	flutter build apk --debug $(FLUTTER_RUN_DEFINES) --dart-define=PROBE_AGENT=true
	./scripts/check-android-page-size.bash build/app/outputs/flutter-apk/app-debug.apk

# The architecture a native `flutter build linux` produces here, empty on anything but Linux.
# Defined above build/frontend/linux, whose ifneq reads it while the Makefile is parsed.
LINUX_HOST_ARCH := $(if $(filter Linux,$(UNAME_S)),$(if $(filter x86_64,$(UNAME_M)),x64,$(if $(filter aarch64,$(UNAME_M)),arm64)))
# The same architecture as Debian and Docker name it, and as the kernel (uname -m) does.
LINUX_DEB_ARCH = $(if $(filter arm64,$(LINUX_ARCH)),arm64,amd64)
LINUX_MACHINE = $(if $(filter arm64,$(LINUX_ARCH)),aarch64,x86_64)
LINUX_DOCKER_PLATFORM = linux/$(LINUX_DEB_ARCH)

# Release by default, unlike the mobile targets: a debug Linux bundle is only useful to
# `flutter run`, and the bundle this produces is the one a desktop user runs. A
# FLUTTER_BUILD_MODE on the command line still wins over this target-specific value.
#
# LINUX_ARCH is the architecture to build for, x64 or arm64, named the way Flutter names
# build/linux/<arch>. A Linux host of that architecture builds natively; anything else
# (macOS, or the other architecture) builds in linux/Dockerfile's image for that platform.
.PHONY: build/frontend/linux
build/frontend/linux: FLUTTER_BUILD_MODE = release
build/frontend/linux: check/linux-arch generate/frontend/sbom ## Build the Linux desktop bundle, LINUX_ARCH=x64|arm64 (build/linux/<arch>/<mode>/bundle)
ifneq ($(LINUX_ARCH),$(LINUX_HOST_ARCH))
build/frontend/linux: check/docker
	$(call IN_LINUX_DOCKER,build/frontend/linux FLUTTER_BUILD_MODE=$(FLUTTER_BUILD_MODE),$(CURDIR)/build/linux/$(LINUX_ARCH)/$(FLUTTER_BUILD_MODE),rm -rf /out/bundle && cp -a build/linux/$(LINUX_ARCH)/$(FLUTTER_BUILD_MODE)/bundle /out/)
	ls -d "$(CURDIR)/build/linux/$(LINUX_ARCH)/$(FLUTTER_BUILD_MODE)/bundle"
else
	flutter build linux --$(FLUTTER_BUILD_MODE) $(if $(BUILD_NAME),--build-name=$(BUILD_NAME),)
endif

LINUX_DOCKER_IMAGE ?= quark-linux-builder
# Runs make target $(1), with any variables it needs, for $(LINUX_ARCH) inside
# linux/Dockerfile's image with host directory $(2) mounted at /out, then runs $(3) in the
# container to copy the results there. The tree
# goes in as a tar stream of what git tracks plus what is untracked and not ignored, not as a
# bind mount: this Mac's .dart_tool, build/ and plugin symlinks are for another platform and
# hold host paths, and a container building in place would rewrite them. BUILD_NAME is passed
# because the stream carries no .git.
define IN_LINUX_DOCKER
	docker build --platform $(LINUX_DOCKER_PLATFORM) -t $(LINUX_DOCKER_IMAGE):$(LINUX_ARCH) \
		--build-arg FLUTTER_VERSION=$(FLUTTER_VERSION) \
		--build-arg GO_VERSION=$(GO_MOD_VERSION) \
		--build-arg APPIMAGE_BUILDER_VERSION=$(APPIMAGE_BUILDER_VERSION) \
		--build-arg APPIMAGE_BUILDER_SHA256=$(APPIMAGE_BUILDER_SHA256) linux
	mkdir -p "$(2)"
	git ls-files -z --cached --others --exclude-standard \
		| COPYFILE_DISABLE=1 tar --null --no-recursion -T - -cf - \
		| docker run --rm -i --platform $(LINUX_DOCKER_PLATFORM) -v "$(2):/out" $(LINUX_DOCKER_IMAGE):$(LINUX_ARCH) \
			bash -ec 'tar -xf - && make $(1) LINUX_ARCH=$(LINUX_ARCH) BUILD_NAME=$(BUILD_NAME) && $(3)'
endef

# The AppImage is the Linux bundle plus the libraries linux/AppImageBuilder.yml pulls from
# Ubuntu 22.04's apt archive, so it has to be built on Ubuntu 22.04 of the architecture it
# is for: that is the release the recipe's sources name and CI's runner image. On macOS the
# target runs itself inside linux/Dockerfile's image, which is that release.
#
# appimage-builder for x86_64 is taken from its own release AppImage, pinned and
# checksum-verified: `pip install appimage-builder` no longer resolves on a current Python,
# and 1.1.0 is the last tagged release. That release ships no aarch64 AppImage, so for
# arm64 the same version comes from PyPI on 22.04's Python 3.10, through
# linux/appimage-builder-requirements.txt.
APPIMAGE_BUILDER_VERSION := 1.1.0
APPIMAGE_BUILDER_SHA256 := 4b4f99cae9291d78ba12dbdabca7c0a67c72aa61eb2e5d424089171a9485e96f
APPIMAGE_OUT_DIR = $(CURDIR)/build/appimage
APPIMAGE_WORK_DIR = $(CURDIR)/build/appimage-work
# Ubuntu serves amd64 from its main archive and every other architecture from ports.
APPIMAGE_APT_MIRROR = $(if $(filter arm64,$(LINUX_ARCH)),http://ports.ubuntu.com/ubuntu-ports/,http://archive.ubuntu.com/ubuntu/)
# Per user, so no sudo: setup/appimage-builder puts the tool under bin/, install/frontend/linux the app under share/.
PREFIX ?= $(HOME)/.local
# Both targets stop here on any other host, before downloading or building anything.
define REQUIRE_APPIMAGE_HOST
	if [ "$$(uname -sm)" != "Linux $(LINUX_MACHINE)" ] || ! command -v apt-get >/dev/null 2>&1; then
		echo "Error: the AppImage recipe bundles Ubuntu 22.04 $(LINUX_MACHINE) packages through apt-get,"
		echo "  and this is $$(uname -sm) $$(. /etc/os-release 2>/dev/null; echo "$${PRETTY_NAME:-}")."
		echo "  Fix: build on Ubuntu 22.04 $(LINUX_MACHINE) (on macOS, make build/frontend/linux/appimage does"
		echo "       that in Docker), or download the linux-appimage-$(LINUX_ARCH) artifact from the build-linux"
		echo "       job of a pull request."
		exit 1
	fi
endef

.PHONY: setup/appimage-builder
# A tool for the host, so it installs for the host's architecture whatever LINUX_ARCH says:
# the release AppImage on x86_64, and on aarch64, which that release has no AppImage for,
# the same version from PyPI into a venv, hash-locked by linux/appimage-builder-requirements.txt.
setup/appimage-builder: override LINUX_ARCH = $(or $(LINUX_HOST_ARCH),x64)
setup/appimage-builder: ## Install the pinned appimage-builder into $(PREFIX)/bin (Ubuntu x86_64 or aarch64)
	$(REQUIRE_APPIMAGE_HOST)
	dest="$(PREFIX)/bin/appimage-builder"
	mkdir -p "$(PREFIX)/bin"
	if [ "$(LINUX_ARCH)" = arm64 ]; then
		venv="$(PREFIX)/lib/appimage-builder"
		rm -rf "$$venv"
		python3 -m venv "$$venv"
		"$$venv/bin/pip" install --no-cache-dir --require-hashes -r linux/appimage-builder-requirements.txt
		ln -sf "$$venv/bin/appimage-builder" "$$dest"
	elif ! echo "$(APPIMAGE_BUILDER_SHA256)  $$dest" | sha256sum -c --status 2>/dev/null; then
		curl -fsSL -o "$$dest" "https://github.com/AppImageCrafters/appimage-builder/releases/download/v$(APPIMAGE_BUILDER_VERSION)/appimage-builder-$(APPIMAGE_BUILDER_VERSION)-x86_64.AppImage"
		echo "$(APPIMAGE_BUILDER_SHA256)  $$dest" | sha256sum -c -
	fi
	chmod +x "$$dest"
	echo "appimage-builder $(APPIMAGE_BUILDER_VERSION) is at $$dest"

.PHONY: build/frontend/linux/appimage
ifeq ($(UNAME_S),Darwin)
build/frontend/linux/appimage: check/docker
endif
build/frontend/linux/appimage: check/linux-arch check/build-name ## Build the Linux AppImage, LINUX_ARCH=x64|arm64 (build/appimage/quark-v<version>-<x86_64|aarch64>.AppImage); in Docker on macOS
ifeq ($(UNAME_S),Darwin)
	# The same target, run in the container, which already holds appimage-builder;
	# linux/Dockerfile says why.
	rm -f "$(APPIMAGE_OUT_DIR)"/*-$(LINUX_MACHINE).AppImage "$(APPIMAGE_OUT_DIR)"/*-$(LINUX_MACHINE).AppImage.zsync
	$(call IN_LINUX_DOCKER,build/frontend/linux/appimage,$(APPIMAGE_OUT_DIR),cp build/appimage/*.AppImage build/appimage/*.AppImage.zsync /out/)
	ls -lh "$(APPIMAGE_OUT_DIR)"/*-$(LINUX_MACHINE).AppImage
else
	$(REQUIRE_APPIMAGE_HOST)
	builder="$$(command -v appimage-builder || echo "$(PREFIX)/bin/appimage-builder")"
	if [ ! -x "$$builder" ]; then
		echo "Error: appimage-builder is not installed."
		echo "  Fix: make setup/appimage-builder   (puts $(APPIMAGE_BUILDER_VERSION) in $(PREFIX)/bin)"
		exit 1
	fi
	$(MAKE) build/frontend/linux LINUX_ARCH=$(LINUX_ARCH)
	# appimage-builder writes the AppImage and its .zsync into the working directory.
	# APPIMAGE_EXTRACT_AND_RUN because appimage-builder is itself an AppImage, and CI
	# runners have no FUSE to mount it with. --skip-tests because the recipe's tests
	# start Docker containers against a host X server. The recipe reads its {{...}}
	# values from these environment variables.
	mkdir -p "$(APPIMAGE_OUT_DIR)"
	cd "$(APPIMAGE_OUT_DIR)"
	rm -f ./*-$(LINUX_MACHINE).AppImage ./*-$(LINUX_MACHINE).AppImage.zsync
	APP_VERSION=$(BUILD_NAME) LINUX_ARCH=$(LINUX_ARCH) LINUX_DEB_ARCH=$(LINUX_DEB_ARCH) \
		LINUX_MACHINE=$(LINUX_MACHINE) APPIMAGE_APT_MIRROR=$(APPIMAGE_APT_MIRROR) \
		APPIMAGE_EXTRACT_AND_RUN=1 "$$builder" \
		--recipe "$(CURDIR)/linux/AppImageBuilder.yml" \
		--appdir "$(APPIMAGE_WORK_DIR)/AppDir" --build-dir "$(APPIMAGE_WORK_DIR)/cache" \
		--skip-tests
	ls -lh ./*-$(LINUX_MACHINE).AppImage
endif

# Per user, no sudo. The bundle lands in $(LINUX_APP_DIR), a quark symlink in $(PREFIX)/bin, and the
# launcher entry and hicolor icons under $(PREFIX)/share. The bundle directory is replaced
# wholesale, so re-running upgrades in place without leaving files of the old build behind. The
# .desktop file in the repo says Exec=quark so it validates; the installed copy gets the absolute path.
# It builds for this machine's architecture, so it takes no LINUX_ARCH.
LINUX_APP_DIR = $(PREFIX)/share/quark-app
LINUX_APPS_DIR = $(PREFIX)/share/applications
LINUX_ICONS_DIR = $(PREFIX)/share/icons/hicolor

.PHONY: install/frontend/linux
install/frontend/linux: ## Install the Linux desktop app into the launcher (PREFIX=~/.local)
	if [ -z "$(LINUX_HOST_ARCH)" ]; then
		echo "Error: install/frontend/linux installs onto this machine, which needs Linux on x86_64 or aarch64."
		exit 1
	fi
	$(MAKE) build/frontend/linux LINUX_ARCH=$(LINUX_HOST_ARCH)
	rm -rf "$(LINUX_APP_DIR)"
	mkdir -p "$(LINUX_APP_DIR)" "$(PREFIX)/bin" "$(LINUX_APPS_DIR)" "$(LINUX_ICONS_DIR)"
	cp -a build/linux/$(LINUX_HOST_ARCH)/release/bundle/. "$(LINUX_APP_DIR)/"
	ln -sf "$(LINUX_APP_DIR)/quark" "$(PREFIX)/bin/quark"
	sed 's|^Exec=.*|Exec=$(PREFIX)/bin/quark|' linux/quark.desktop > "$(LINUX_APPS_DIR)/quark.desktop"
	cp -a linux/icons/hicolor/. "$(LINUX_ICONS_DIR)/"
	update-desktop-database "$(LINUX_APPS_DIR)" 2>/dev/null || true
	gtk-update-icon-cache -q -f -t "$(LINUX_ICONS_DIR)" 2>/dev/null || true

.PHONY: uninstall/frontend/linux
uninstall/frontend/linux: ## Remove the Linux desktop app installed by install/frontend/linux
	rm -rf "$(LINUX_APP_DIR)"
	rm -f "$(PREFIX)/bin/quark" "$(LINUX_APPS_DIR)/quark.desktop" "$(LINUX_ICONS_DIR)"/*/apps/quark.png
	update-desktop-database "$(LINUX_APPS_DIR)" 2>/dev/null || true
	gtk-update-icon-cache -q -f -t "$(LINUX_ICONS_DIR)" 2>/dev/null || true

# Release by default, like the Linux target, and universal (arm64 and x86_64). Signed to run
# locally only: build/frontend/macos/pkg and build/frontend/macos/dmg sign a copy to ship.
.PHONY: build/frontend/macos
build/frontend/macos: FLUTTER_BUILD_MODE = release
build/frontend/macos: check/frontend/macos generate/frontend/sbom ## Build the macOS desktop app (build/macos/Build/Products/<Mode>/quark.app)
	flutter build macos --$(FLUTTER_BUILD_MODE) $(if $(BUILD_NAME),--build-name=$(BUILD_NAME),) \
		$(if $(MACOS_BUILD_NUMBER),--build-number=$(MACOS_BUILD_NUMBER),)
	mode="$(FLUTTER_BUILD_MODE)"
	./scripts/check-macos-app.bash "build/macos/Build/Products/$$(tr '[:lower:]' '[:upper:]' <<<"$${mode:0:1}")$${mode:1}/quark.app"

# The rest of the suite runs on Linux, where these skip what only macOS can answer.
.PHONY: test/unit/frontend/macos
test/unit/frontend/macos: check/frontend/macos ## Run the folder backup tests that need macOS (FSEvents, file flags)
	flutter test test/services/computer_folder_watcher_test.dart test/services/computer_folder_access_test.dart \
		test/services/computer_backup_files_test.dart test/utils/cloud_only_file_test.dart

.PHONY: test/unit/frontend/android
test/unit/frontend/android: generate/frontend/sbom ## Run the Android native JUnit tests
	if [ ! -x android/gradlew ]; then
		flutter build apk --config-only
	fi
	cd android && ./gradlew :app:testDebugUnitTest

.PHONY: test/unit/frontend/ios
test/unit/frontend/ios: ## Run the iOS native XCTest suite
	./scripts/test-ios-native.bash

.PHONY: check/frontend/macos
check/frontend/macos: ## Check that this machine can build the macOS desktop app
	if [ "$(UNAME_S)" != "Darwin" ]; then
		echo "Error: the macOS app builds only on macOS (found $(UNAME_S))."
		echo "  Fix: run this on a Mac, or let the build-macos CI job build it on a pull request."
		exit 1
	fi
	if ! xcodebuild -version >/dev/null 2>&1; then
		echo "Error: building the macOS app needs the full Xcode, not only its command line tools."
		echo "  Fix: install Xcode from the App Store, then run"
		echo "       sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
		exit 1
	fi
	if ! command -v pod >/dev/null 2>&1; then
		echo "Error: CocoaPods is not installed."
		echo "  Fix: make setup/cocoapods"
		exit 1
	fi

# The macOS release, named like the iOS one. Two packages come out of one build: a .pkg for
# the Mac App Store and a notarized .dmg for testers. Set MACOS_SKIP_BUILD=1 to package the
# app already built. The build number comes from App Store Connect, as for iOS, whose app
# record the Mac app shares; set MACOS_BUILD_NUMBER=N to skip the query.
MACOS_DIST_DIR ?= build/macos-release
MACOS_APP := build/macos/Build/Products/Release/quark.app
MACOS_PKG ?= $(MACOS_DIST_DIR)/quark-v$(BUILD_NAME)-macos.pkg
MACOS_DMG ?= $(MACOS_DIST_DIR)/quark-v$(BUILD_NAME)-macos$(if $(MACOS_UNSIGNED),-unsigned,).dmg

.PHONY: build/frontend/macos/pkg
build/frontend/macos/pkg: check/frontend/macos/release check/build-name ## Build a signed macOS package for the Mac App Store
	if [ -z "$(MACOS_SKIP_BUILD)" ]; then
		build_number="$(MACOS_BUILD_NUMBER)"
		if [ -z "$$build_number" ]; then
			# Diagnostics go to stderr, so this captures just the number.
			build_number="$$(scripts/ios-next-build-number.bash --version "$(BUILD_NAME)")"
		fi
		$(MAKE) build/frontend/macos MACOS_BUILD_NUMBER="$$build_number"
	fi
	./scripts/macos-package.bash pkg "$(MACOS_APP)" "$(MACOS_PKG)"
	echo "Next: make publish/frontend/macos"

.PHONY: build/frontend/macos/dmg
build/frontend/macos/dmg: check/build-name ## Build a notarized macOS disk image for testers (MACOS_UNSIGNED=1 needs no certificate)
	if [ -z "$(MACOS_UNSIGNED)" ]; then
		./scripts/macos-package.bash check dmg
	fi
	if [ -z "$(MACOS_SKIP_BUILD)" ]; then
		$(MAKE) build/frontend/macos
	fi
	./scripts/macos-package.bash dmg $(if $(MACOS_UNSIGNED),--unsigned,) "$(MACOS_APP)" "$(MACOS_DMG)"

.PHONY: check/frontend/macos/release
check/frontend/macos/release: check/frontend/macos ## Check Mac App Store release prerequisites
	./scripts/macos-package.bash check pkg

.PHONY: check/frontend/macos/pkg
check/frontend/macos/pkg: ## Verify a macOS package is a signed release build (MACOS_PKG=path)
	./scripts/check-macos-package.bash "$(MACOS_PKG)"

.PHONY: check/frontend/macos/dmg
check/frontend/macos/dmg: ## Verify a macOS disk image is a notarized release build (MACOS_DMG=path)
	./scripts/check-macos-package.bash $(if $(MACOS_UNSIGNED),--unsigned,) "$(MACOS_DMG)"

.PHONY: publish/frontend/macos
publish/frontend/macos: check/frontend/macos/pkg ## Upload the macOS package to App Store Connect
	if [ -z "$$APP_STORE_CONNECT_KEY_ID" ] || [ -z "$$APP_STORE_CONNECT_ISSUER_ID" ]; then
		echo "Error: APP_STORE_CONNECT_KEY_ID and APP_STORE_CONNECT_ISSUER_ID must be set."
		echo "  Fix: export both, or add them to .env. See docs/macos-release.md."
		exit 1
	fi
	xcrun altool --upload-app \
		--type macos \
		--file "$(MACOS_PKG)" \
		--apiKey "$$APP_STORE_CONNECT_KEY_ID" \
		--apiIssuer "$$APP_STORE_CONNECT_ISSUER_ID"
	echo "Uploaded $(MACOS_PKG) to App Store Connect."
	echo "Next: the build appears under TestFlight after processing (usually 5-30 minutes)."

.PHONY: test/frontend/macos/distribution
test/frontend/macos/distribution: ## Test the macOS signing and packaging scripts against stubbed Apple tools
	./scripts/test-macos-distribution.bash

# Release by default, like the Linux bundle. Flutter names the output directory after the
# mode with a capital: Release, Debug or Profile.
.PHONY: build/frontend/windows
build/frontend/windows: FLUTTER_BUILD_MODE = release
build/frontend/windows: check/frontend/windows generate/frontend/sbom ## Build the Windows x64 desktop bundle, on Windows (build/windows/x64/runner/<Mode>)
	flutter build windows --$(FLUTTER_BUILD_MODE) $(if $(BUILD_NAME),--build-name=$(BUILD_NAME),)

# The Windows release. Two packages come out of one build: an .msix for the Microsoft Store and
# an installer. Set WINDOWS_SKIP_BUILD=1 to package the bundle already built.
WINDOWS_DIST_DIR ?= build/windows-release
WINDOWS_APP := build/windows/x64/runner/Release
WINDOWS_MSIX ?= $(WINDOWS_DIST_DIR)/quark-v$(BUILD_NAME)-windows-x64.msix
WINDOWS_INSTALLER ?= $(WINDOWS_DIST_DIR)/quark-v$(BUILD_NAME)-windows-x64-setup$(if $(WINDOWS_UNSIGNED),-unsigned,).exe

.PHONY: build/frontend/windows/msix
build/frontend/windows/msix: check/frontend/windows check/build-name ## Build the Microsoft Store package
	./scripts/windows-package.bash check msix
	if [ -z "$(WINDOWS_SKIP_BUILD)" ]; then
		$(MAKE) build/frontend/windows
	fi
	./scripts/windows-package.bash msix "$(WINDOWS_APP)" "$(BUILD_NAME)" "$(WINDOWS_MSIX)"

.PHONY: build/frontend/windows/installer
build/frontend/windows/installer: check/frontend/windows check/build-name ## Build a signed Windows installer (WINDOWS_UNSIGNED=1 needs no certificate)
	./scripts/windows-package.bash check installer $(if $(WINDOWS_UNSIGNED),--unsigned,)
	if [ -z "$(WINDOWS_SKIP_BUILD)" ]; then
		$(MAKE) build/frontend/windows
	fi
	./scripts/windows-package.bash installer $(if $(WINDOWS_UNSIGNED),--unsigned,) "$(WINDOWS_APP)" "$(BUILD_NAME)" "$(WINDOWS_INSTALLER)"

.PHONY: check/frontend/windows/msix
check/frontend/windows/msix: ## Verify a Microsoft Store package holds the real remote access library (WINDOWS_MSIX=path)
	./scripts/check-windows-package.bash "$(WINDOWS_MSIX)"

.PHONY: check/frontend/windows/installer
check/frontend/windows/installer: ## Verify a Windows installer by installing and uninstalling it (WINDOWS_INSTALLER=path)
	./scripts/check-windows-package.bash $(if $(WINDOWS_UNSIGNED),--unsigned,) "$(WINDOWS_INSTALLER)"

.PHONY: publish/frontend/windows
publish/frontend/windows: check/frontend/windows/msix ## Upload the Windows package to a draft Microsoft Store submission
	./scripts/windows-publish.bash "$(WINDOWS_MSIX)" "$(BUILD_NAME)"

.PHONY: test/frontend/windows/distribution
test/frontend/windows/distribution: ## Test the Windows signing and packaging scripts against stubbed Windows tools
	./scripts/test-windows-distribution.bash

.PHONY: build/frontend/ios
build/frontend/ios: generate/frontend/sbom ## Build iOS app
	flutter build ios --$(FLUTTER_BUILD_MODE) --no-codesign \
		$(if $(BUILD_NAME),--build-name=$(BUILD_NAME),)

# App Store Connect distribution. A build number must be unique and strictly increasing
# within a marketing version, and App Store Connect never frees one once consumed. So
# ask it what it already has rather than guess: any counter or clock can collide or run
# backwards between trigger paths, and a consumed number can never be reclaimed.
#
# Set IOS_BUILD_NUMBER=N to skip the query -- builds that never upload (CI verification,
# local testing) should, since the query needs App Store Connect credentials.
IOS_EXPORT_OPTIONS ?= ios/ExportOptions.plist
IOS_IPA_DIR ?= build/ios/ipa

# The bare `export` at the top of this file (active whenever .env exists) pushes every
# make variable into recipe environments, FLUTTER_BUILD_MODE ?= debug included. Flutter's
# xcode_backend reads FLUTTER_BUILD_MODE before falling back to CONFIGURATION, so an
# archive would emit debug artifacts while xcodebuild really did run -configuration
# Release -- producing an IPA that installs from TestFlight and then refuses to launch.
.PHONY: build/frontend/ios/ipa
build/frontend/ios/ipa: FLUTTER_BUILD_MODE := release
build/frontend/ios/ipa: check/frontend/ios/release ## Build a signed iOS IPA for the App Store
	# Xcode open on this workspace can contend with the CLI archive over DerivedData and
	# produce "accessing build database ... disk I/O error". Warn, do not block.
	if pgrep -qx Xcode >/dev/null; then
		echo "Warning: Xcode is running. Quit it if the archive fails on DerivedData I/O."
	fi
	# Start from a clean slate so no stale intermediate can be reused.
	# Set IOS_SKIP_CLEAN=1 when iterating on signing or export settings.
	if [ -z "$(IOS_SKIP_CLEAN)" ]; then
		flutter clean
	fi
	flutter pub get
	# assets/sbom_flutter.json is declared in pubspec.yaml but generated, not committed
	# (see .gitignore). Without it the archive dies late in
	# release_ios_bundle_flutter_assets with "Failed to bundle asset files".
	$(MAKE) generate/frontend/sbom
	if [ -z "$(BUILD_NAME)" ]; then
		echo "Error: no git tag found to derive the app version from."
		echo "  The version comes from the most recent tag, for example v0.31.1."
		echo "  Fix: git fetch --tags   (CI needs fetch-tags on actions/checkout)"
		echo "       or pass BUILD_NAME=X.Y.Z explicitly."
		exit 1
	fi
	if [ -n "$(IOS_BUILD_NUMBER)" ]; then
		build_number="$(IOS_BUILD_NUMBER)"
	else
		# Diagnostics go to stderr, so this captures just the number.
		build_number="$$(scripts/ios-next-build-number.bash --version "$(BUILD_NAME)")"
	fi
	echo "Building $(BUILD_NAME) ($$build_number)"
	flutter build ipa \
		--release \
		--export-options-plist=$(IOS_EXPORT_OPTIONS) \
		--build-name=$(BUILD_NAME) \
		--build-number="$$build_number"
	ipa="$$(ls -t $(IOS_IPA_DIR)/*.ipa 2>/dev/null | head -1)"
	if [ -z "$$ipa" ]; then
		echo "Error: no IPA was produced in $(IOS_IPA_DIR)."
		echo "Check the xcodebuild output above; a signing failure is the usual cause."
		echo "Run 'make check/frontend/ios/release' to verify signing prerequisites."
		exit 1
	fi
	$(MAKE) check/frontend/ios/ipa IOS_IPA="$$ipa"
	echo "Built $$ipa"
	echo "Next: make publish/frontend/ios"

.PHONY: check/frontend/ios/ipa
check/frontend/ios/ipa: ## Verify an IPA is a real release build (IOS_IPA=path)
	ipa="$(IOS_IPA)"
	if [ -z "$$ipa" ]; then
		ipa="$$(ls -t $(IOS_IPA_DIR)/*.ipa 2>/dev/null | head -1)"
	fi
	if [ -z "$$ipa" ] || [ ! -f "$$ipa" ]; then
		echo "Error: no IPA to check. Run 'make build/frontend/ios/ipa' first."
		exit 1
	fi
	# A debug Flutter build ships a JIT kernel blob and a stub App binary. Such a build
	# uploads and installs fine, then refuses to launch from the home screen or TestFlight.
	if unzip -l "$$ipa" | grep -q "kernel_blob.bin"; then
		echo "Error: $$ipa is a DEBUG build (contains flutter_assets/kernel_blob.bin)."
		echo "  It would install from TestFlight and then refuse to launch."
		echo "  Cause: FLUTTER_BUILD_MODE leaked into the environment as 'debug', or a"
		echo "         stale debug intermediate was reused. Check: make --eval='p:; @env |"
		echo "         grep FLUTTER_BUILD_MODE' p"
		exit 1
	fi
	if ! unzip -l "$$ipa" | grep -q "App.framework/App"; then
		echo "Error: $$ipa has no App.framework/App binary."
		exit 1
	fi
	# Signed without these, the app still installs and runs, and iPhones never get a chat
	# alert (#5846).
	dir="$$(mktemp -d)"
	trap 'rm -rf "$$dir"' EXIT
	unzip -q "$$ipa" -d "$$dir"
	app="$$dir/Payload/Runner.app"
	signed() { codesign -d --entitlements - --xml "$$1" 2>/dev/null | plutil -convert json -o - - ; }
	if ! signed "$$app" | grep -q '"aps-environment":"production"'; then
		echo "Error: $$ipa is not signed for push notifications."
		echo "  Its provisioning profile has to be made after Push Notifications was turned on"
		echo "  for org.autobutler.quark. See docs/ios-release.md."
		exit 1
	fi
	for bundle in "$$app" "$$app/PlugIns/NotificationServiceExtension.appex"; do
		if ! signed "$$bundle" | grep -q '\.org\.autobutler\.quark\.push"'; then
			echo "Error: $${bundle#$$dir/Payload/} is missing from $$ipa, or is not signed with the"
			echo "  org.autobutler.quark.push keychain group the notification extension reads."
			exit 1
		fi
	done
	echo "OK: $$ipa is a release build, signed for push notifications."

.PHONY: check/frontend/ios/release
check/frontend/ios/release: ## Check iOS App Store release prerequisites
	failed=0
	if [ "$(UNAME_S)" != "Darwin" ]; then
		echo "Error: iOS release builds require macOS (found $(UNAME_S))."
		exit 1
	fi
	if ! xcode-select -p >/dev/null 2>&1; then
		echo "Missing: Xcode command line tools. Run 'make setup/ios' first."
		failed=1
	fi
	if [ ! -f "$(IOS_EXPORT_OPTIONS)" ]; then
		echo "Missing: $(IOS_EXPORT_OPTIONS)."
		failed=1
	fi
	if ! security find-identity -v -p codesigning 2>/dev/null | grep -q "Apple Distribution"; then
		echo "Missing: an 'Apple Distribution' signing identity in your keychain."
		echo "  Fix: open Xcode > Settings > Accounts, sign in with the Apple Developer"
		echo "       account for team 4NK7MWUA57, then 'Manage Certificates' > '+' >"
		echo "       'Apple Distribution'."
		failed=1
	fi
	if [ ! -d "$$HOME/Library/MobileDevice/Provisioning Profiles" ]; then
		echo "Warning: no provisioning profiles installed yet. Xcode will fetch an App Store"
		echo "         profile automatically on the first archive if the bundle ID"
		echo "         org.autobutler.quark is registered in App Store Connect."
	fi
	if [ $$failed -ne 0 ]; then
		echo
		echo "iOS release prerequisites are not satisfied."
		exit 1
	fi
	echo "iOS release prerequisites OK."

.PHONY: publish/frontend/ios
publish/frontend/ios: ## Upload the iOS IPA to App Store Connect
	ipa="$$(ls -t $(IOS_IPA_DIR)/*.ipa 2>/dev/null | head -1)"
	if [ -z "$$ipa" ]; then
		echo "Error: no IPA found in $(IOS_IPA_DIR). Run 'make build/frontend/ios/ipa' first."
		exit 1
	fi
	if [ -z "$$APP_STORE_CONNECT_KEY_ID" ] || [ -z "$$APP_STORE_CONNECT_ISSUER_ID" ]; then
		echo "Error: APP_STORE_CONNECT_KEY_ID and APP_STORE_CONNECT_ISSUER_ID must be set."
		echo "  Create an API key at https://appstoreconnect.apple.com/access/integrations/api"
		echo "  with the 'App Manager' role, then place the downloaded .p8 at:"
		echo "    ~/.appstoreconnect/private_keys/AuthKey_<KEY_ID>.p8"
		echo "  and export both variables (or add them to .env)."
		exit 1
	fi
	xcrun altool --upload-app \
		--type ios \
		--file "$$ipa" \
		--apiKey "$$APP_STORE_CONNECT_KEY_ID" \
		--apiIssuer "$$APP_STORE_CONNECT_ISSUER_ID"
	echo "Uploaded $$ipa to App Store Connect."
	echo "Next: the build appears under TestFlight after processing (usually 5-30 minutes)."

.PHONY: publish/frontend/ios/notes
publish/frontend/ios/notes: check/build-name ## Set an uploaded build's TestFlight notes (IOS_BUILD_NUMBER=N IOS_RELEASE_NOTES=path)
	scripts/ios-testflight-notes.bash \
		--version "$(BUILD_NAME)" \
		--build-number "$(IOS_BUILD_NUMBER)" \
		--notes-file "$(IOS_RELEASE_NOTES)"


# Google Play distribution. Android's versionCode is a monotonic int32: Play rejects any
# upload whose code is not strictly above the highest it has already accepted, and never
# frees one. Flutter derives versionCode by stripping non-digits from --build-number, so
# passing the version alone would yield 331 for 0.33.1 and then 100 for 1.0.0 -- going
# BACKWARDS at the 0.x boundary and locking the app out of Play permanently.
#
# Compute it positionally instead. major*10000 + minor*100 + patch is monotonic across
# that boundary and stays far below the 2100000000 cap (up to version 209999.99.99).
# Override with ANDROID_BUILD_NUMBER=N to get above a code Play has already seen.
#
# := not ?=, for the reason #1727 fixed the other shell-backed variables: a recursive
# definition re-runs its $(shell ...) on every expansion, and the bare `export` above
# forces one per recipe. This one runs two subprocesses each time, since $(BUILD_NAME)
# is itself a shell call. $(or ...) keeps an environment or command-line override winning,
# which a bare := would have silently dropped.
ANDROID_BUILD_NUMBER := $(or $(ANDROID_BUILD_NUMBER),$(shell echo "$(BUILD_NAME)" | awk -F. '{printf "%d", ($$1*10000)+($$2*100)+$$3}'))
ANDROID_AAB_DIR ?= build/app/outputs/bundle/release
ANDROID_APK_DIR ?= build/app/outputs/flutter-apk
ANDROID_KEY_PROPERTIES := android/key.properties
# Release artifacts are copied here under their published names. Obtainium matches
# GitHub Release assets by regex, so the APK name has to stay predictable across
# releases -- see docs/android-release.md.
ANDROID_DIST_DIR ?= build/android-release
# Play-signed universal APKs downloaded from Google Play land in a separate directory
# so release uploads can never accidentally pick up the upload-key APK above.
ANDROID_PLAY_APK_DIR ?= build/android-play-release
ANDROID_FDROID_DIR ?= build/android-fdroid-repo
ANDROID_TRACK ?= internal

# .SILENT: at the top of this file means a build prints almost nothing until it finishes.
# FLUTTER_VERBOSE=1 passes --verbose through to Flutter and Gradle when you need to see
# why one is stuck or failing.
FLUTTER_VERBOSE ?=

# FLUTTER_BUILD_MODE is pinned here for the same reason as build/frontend/ios/ipa: the
# bare `export` at the top of this file pushes every make variable into recipe
# environments, and Flutter's build backend reads FLUTTER_BUILD_MODE in preference to the
# real configuration. This target is one of the two that hardcode --release, so it is one
# of the two that can diverge. See docs/android-release.md.
.PHONY: build/frontend/android/aab
build/frontend/android/aab: FLUTTER_BUILD_MODE := release
build/frontend/android/aab: check/frontend/android/release check/frontend/android/cmdline-tools generate/frontend/sbom ## Build a signed Android AAB for Google Play
	echo "Building $(BUILD_NAME) (versionCode $(ANDROID_BUILD_NUMBER))"
	flutter build appbundle \
		$(if $(FLUTTER_VERBOSE),--verbose,) \
		--release \
		--build-name=$(BUILD_NAME) \
		--build-number=$(ANDROID_BUILD_NUMBER)
	aab="$$(ls -t $(ANDROID_AAB_DIR)/*.aab 2>/dev/null | head -1)"
	if [ -z "$$aab" ]; then
		echo "Error: no AAB was produced in $(ANDROID_AAB_DIR)."
		echo "  Check the Gradle output above; a signing failure is the usual cause."
		echo "  Run 'make check/frontend/android/release' to verify the prerequisites."
		exit 1
	fi
	$(MAKE) check/frontend/android/aab ANDROID_AAB="$$aab"
	mkdir -p $(ANDROID_DIST_DIR)
	cp "$$aab" "$(ANDROID_DIST_DIR)/quark-v$(BUILD_NAME).aab"
	echo "Built $(ANDROID_DIST_DIR)/quark-v$(BUILD_NAME).aab"
	echo "Next: upload it in the Play Console. See docs/android-release.md."

.PHONY: check/frontend/android/aab
check/frontend/android/aab: ## Verify an AAB is a real release build (ANDROID_AAB=path)
	echo "==> check/frontend/android/aab"
	aab="$(ANDROID_AAB)"
	if [ -z "$$aab" ]; then
		aab="$$(ls -t $(ANDROID_AAB_DIR)/*.aab 2>/dev/null | head -1)"
	fi
	if [ -z "$$aab" ] || [ ! -f "$$aab" ]; then
		echo "Error: no AAB to check. Run 'make build/frontend/android/aab' first."
		exit 1
	fi
	# A debug Flutter build ships a JIT kernel blob instead of AOT machine code. It
	# uploads and installs fine, then refuses to launch. The iOS equivalent of this
	# reached TestFlight once; see docs/android-release.md.
	if unzip -l "$$aab" | grep -q "kernel_blob.bin"; then
		echo "Error: $$aab is a DEBUG build (contains flutter_assets/kernel_blob.bin)."
		echo "  It would install from Play and then refuse to launch."
		echo "  Cause: FLUTTER_BUILD_MODE leaked into the environment as 'debug', or a"
		echo "         stale debug intermediate was reused. Check: make --eval='p:; @env |"
		echo "         grep FLUTTER_BUILD_MODE' p"
		exit 1
	fi
	if ! unzip -l "$$aab" | grep -qE "base/lib/[^/]+/libapp\.so"; then
		echo "Error: $$aab has no base/lib/*/libapp.so (AOT-compiled Dart)."
		echo "  A release build carries one shared library per ABI. Rebuild with"
		echo "  'make build/frontend/android/aab'."
		exit 1
	fi
	./scripts/check-android-page-size.bash "$$aab"
	echo "OK: $$aab is a release build."

# Only `flutter build appbundle` needs this: it inspects the finished bundle for debug
# symbols using apkanalyzer, which ships in cmdline-tools. Without it the build fails at
# the very end -- after a full Gradle run -- with "failed to strip debug symbols from
# native libraries", which points at the NDK rather than at the missing package.
# `flutter build apk` does no such check, so the APK target does not depend on this.
.PHONY: check/frontend/android/cmdline-tools
check/frontend/android/cmdline-tools: ## Check the Android SDK has cmdline-tools (AAB builds only)
	echo "==> check/frontend/android/cmdline-tools"
	sdk="$$ANDROID_HOME"
	[ -n "$$sdk" ] || sdk="$$ANDROID_SDK_ROOT"
	[ -n "$$sdk" ] || sdk="$$(sed -n 's/^sdk.dir=//p' android/local.properties 2>/dev/null | head -1)"
	if [ -n "$$sdk" ] && [ ! -d "$$sdk/cmdline-tools" ]; then
		echo "Missing: Android cmdline-tools in $$sdk."
		echo "  flutter build appbundle needs apkanalyzer from it to verify the finished"
		echo "  bundle, and fails only at the end of a full Gradle build without it."
		echo "  Fix: Android Studio > Settings > Languages & Frameworks > Android SDK >"
		echo "       SDK Tools > tick 'Android SDK Command-line Tools', or"
		echo "       sdkmanager --install 'cmdline-tools;latest'"
		echo
		echo "  'make build/frontend/android/apk' does not need it."
		exit 1
	fi

.PHONY: check/frontend/android/release
check/frontend/android/release: ## Check Android Play release prerequisites
	echo "==> check/frontend/android/release"
	failed=0
	if [ -z "$(BUILD_NAME)" ]; then
		echo "Error: no git tag found to derive the app version from."
		echo "  The version comes from the most recent tag, for example v0.33.1."
		echo "  Fix: git fetch --tags   (CI needs fetch-tags on actions/checkout)"
		echo "       or pass BUILD_NAME=X.Y.Z explicitly."
		failed=1
	fi
	if ! echo "$(ANDROID_BUILD_NUMBER)" | grep -qE '^[1-9][0-9]*$$'; then
		echo "Error: versionCode resolved to '$(ANDROID_BUILD_NUMBER)', which Play will reject."
		echo "  It is derived from BUILD_NAME=$(BUILD_NAME) as major*10000+minor*100+patch."
		echo "  Fix: pass ANDROID_BUILD_NUMBER=N explicitly."
		failed=1
	fi
	if [ ! -f "$(ANDROID_KEY_PROPERTIES)" ]; then
		echo "Missing: $(ANDROID_KEY_PROPERTIES)."
		echo "  Without it the release build is signed with the Android debug key, which"
		echo "  Play rejects on upload."
		echo "  Fix: create the upload keystore and key.properties -- see the 'Signing key'"
		echo "       section of docs/android-release.md."
		echo "  In CI this file is written by scripts/android-ci-signing.bash."
		failed=1
	else
		# Java's Properties.load tolerates whitespace around the key, so these checks must
		# too -- otherwise they reject a key.properties that Gradle reads perfectly well.
		for key in storeFile storePassword keyAlias keyPassword; do
			if ! grep -qE "^[[:space:]]*$$key[[:space:]]*=" "$(ANDROID_KEY_PROPERTIES)"; then
				echo "Missing: '$$key=' in $(ANDROID_KEY_PROPERTIES)."
				echo "  All four of storeFile, storePassword, keyAlias and keyPassword are required."
				failed=1
			fi
		done
		store="$$(sed -n 's/^[[:space:]]*storeFile[[:space:]]*=[[:space:]]*//p' "$(ANDROID_KEY_PROPERTIES)" | head -1)"
		# A bare filename in key.properties resolves against android/, which is what
		# rootProject.file() does in android/app/build.gradle.kts.
		case "$$store" in
			/*) ;;
			*) store="android/$$store" ;;
		esac
		if [ -n "$$store" ] && [ ! -r "$$store" ]; then
			echo "Missing: keystore '$$store', named by storeFile= in $(ANDROID_KEY_PROPERTIES)."
			echo "  Fix: correct storeFile=, or regenerate the keystore per docs/android-release.md."
			failed=1
		fi
	fi
	if [ $$failed -ne 0 ]; then
		echo
		echo "Android release prerequisites are not satisfied."
		exit 1
	fi
	echo "Android release prerequisites OK."

# A universal APK, not per-ABI splits. Obtainium tracks a GitHub Release by matching one
# asset name with a regex, and splits would give it three to choose between. The extra
# size only affects direct downloads; Play serves per-device APKs from the AAB anyway.
# FLUTTER_BUILD_MODE is pinned for the same reason as the AAB target above.
.PHONY: build/frontend/android/apk
build/frontend/android/apk: FLUTTER_BUILD_MODE := release
build/frontend/android/apk: check/frontend/android/release generate/frontend/sbom ## Build a signed universal Android APK
	echo "Building $(BUILD_NAME) (versionCode $(ANDROID_BUILD_NUMBER))"
	flutter build apk \
		$(if $(FLUTTER_VERBOSE),--verbose,) \
		--release \
		--build-name=$(BUILD_NAME) \
		--build-number=$(ANDROID_BUILD_NUMBER)
	apk="$$(ls -t $(ANDROID_APK_DIR)/*.apk 2>/dev/null | head -1)"
	if [ -z "$$apk" ]; then
		echo "Error: no APK was produced in $(ANDROID_APK_DIR)."
		echo "  Check the Gradle output above; a signing failure is the usual cause."
		echo "  Run 'make check/frontend/android/release' to verify the prerequisites."
		exit 1
	fi
	$(MAKE) check/frontend/android/apk ANDROID_APK="$$apk"
	mkdir -p $(ANDROID_DIST_DIR)
	cp "$$apk" "$(ANDROID_DIST_DIR)/quark-v$(BUILD_NAME)-universal.apk"
	echo "Built $(ANDROID_DIST_DIR)/quark-v$(BUILD_NAME)-universal.apk"

.PHONY: check/frontend/android/apk
check/frontend/android/apk: ## Verify an APK is a real release build (ANDROID_APK=path)
	echo "==> check/frontend/android/apk"
	apk="$(ANDROID_APK)"
	if [ -z "$$apk" ]; then
		apk="$$(ls -t $(ANDROID_APK_DIR)/*.apk 2>/dev/null | head -1)"
	fi
	if [ -z "$$apk" ] || [ ! -f "$$apk" ]; then
		echo "Error: no APK to check. Run 'make build/frontend/android/apk' first."
		exit 1
	fi
	# Same debug-build guard as the AAB check; an APK just nests the entries one level
	# higher. A debug APK installs from a direct download and then refuses to launch.
	if unzip -l "$$apk" | grep -q "kernel_blob.bin"; then
		echo "Error: $$apk is a DEBUG build (contains flutter_assets/kernel_blob.bin)."
		echo "  It would install and then refuse to launch."
		echo "  Cause: FLUTTER_BUILD_MODE leaked into the environment as 'debug', or a"
		echo "         stale debug intermediate was reused. Check: make --eval='p:; @env |"
		echo "         grep FLUTTER_BUILD_MODE' p"
		exit 1
	fi
	if ! unzip -l "$$apk" | grep -qE "lib/[^/]+/libapp\.so"; then
		echo "Error: $$apk has no lib/*/libapp.so (AOT-compiled Dart)."
		echo "  A release build carries one shared library per ABI. Rebuild with"
		echo "  'make build/frontend/android/apk'."
		exit 1
	fi
	./scripts/check-android-page-size.bash "$$apk"
	echo "OK: $$apk is a release build."

.PHONY: publish/frontend/android
publish/frontend/android: ## Release on Google Play (ANDROID_TRACK=internal,alpha,beta; ANDROID_PUBLISH_VERSION_CODE=N for a version Play already has)
	echo "==> publish/frontend/android"
	scripts/android-publish.bash \
		--track "$(ANDROID_TRACK)" \
		$(if $(ANDROID_AAB),--aab "$(ANDROID_AAB)",) \
		$(if $(ANDROID_PUBLISH_VERSION_CODE),--version-code "$(ANDROID_PUBLISH_VERSION_CODE)",) \
		$(if $(ANDROID_RELEASE_NOTES),--notes-file "$(ANDROID_RELEASE_NOTES)",) \
		$(if $(ANDROID_PUBLISH_DRY_RUN),--dry-run,)

.PHONY: download/frontend/android/play-apk
download/frontend/android/play-apk: check/build-name ## Download Play-signed universal APK and SHA-256 checksum
	echo "==> download/frontend/android/play-apk"
	scripts/android-download-play-apk.bash \
		--version "$(BUILD_NAME)" \
		--version-code "$(ANDROID_BUILD_NUMBER)" \
		--out-dir "$(ANDROID_PLAY_APK_DIR)" \
		$(if $(ANDROID_PLAY_POLL_SECONDS),--poll-seconds "$(ANDROID_PLAY_POLL_SECONDS)",) \
		$(if $(ANDROID_PLAY_EXPECTED_CERT_SHA256),--expected-cert-sha256 "$(ANDROID_PLAY_EXPECTED_CERT_SHA256)",) \
		$(if $(ANDROID_PUBLISH_DRY_RUN),--dry-run,)

.PHONY: publish/frontend/android/fdroid
publish/frontend/android/fdroid: check/build-name ## Build and publish the self-hosted F-Droid repository for the Play-signed universal APK
	echo "==> publish/frontend/android/fdroid"
	scripts/android-publish-fdroid-repo.bash \
		--version "$(BUILD_NAME)" \
		--apk-dir "$(ANDROID_PLAY_APK_DIR)" \
		--out-dir "$(ANDROID_FDROID_DIR)" \
		$(if $(ANDROID_PLAY_APK),--apk "$(ANDROID_PLAY_APK)",) \
		$(if $(ANDROID_FDROID_REPO_URL),--repo-url "$(ANDROID_FDROID_REPO_URL)",) \
		$(if $(ANDROID_PLAY_EXPECTED_CERT_SHA256),--expected-cert-sha256 "$(ANDROID_PLAY_EXPECTED_CERT_SHA256)",) \
		$(if $(filter 1 true,$(ANDROID_FDROID_LOCAL_ONLY) $(ANDROID_PUBLISH_DRY_RUN)),--local-only,)

.PHONY: build/frontend/web
# cspell:ignore gstatic
# --no-web-resources-cdn bundles CanvasKit into the build, so the Quark serves it
# rather than www.gstatic.com; web/flutter_bootstrap.js does the same for fonts
# (#4216). check/frontend/web/offline then fails the build on any Google host left.
build/frontend/web: internal/server/public/stub.txt generate/frontend/sbom ## Build web app
	flutter build web --$(FLUTTER_BUILD_MODE) --wasm --no-web-resources-cdn $(if $(BUILD_NAME),--build-name=$(BUILD_NAME),)
	cp -R ./build/web/. ./internal/server/public/
	$(MAKE) check/frontend/web/offline

# The image downloads a published release rather than building from source, so it can only
# be built for a version that has actually been tagged and released. Override with
# BUILD_NAME=X.Y.Z. The release workflow builds the multi-arch image and pushes it; this
# target is the local host-architecture build.
DOCKER_IMAGE ?= ghcr.io/autobutler-org/quark
DOCKER_VOLUME ?= quark-data
DOCKER_CONTAINER ?= quark-serve
# Empty uses the $(DOCKER_VOLUME) named volume. Set it to an absolute host path to bind-mount that
# directory as the Quark root instead -- see docs/container.md for the uid it has to be owned by.
DOCKER_DATA ?=
# The same port serve/backend uses. Collides if both run at once; DOCKER_PORT=9000 overrides.
DOCKER_PORT ?= 8080

.PHONY: check/docker
check/docker: ## Check that the Docker daemon is reachable
	if ! docker info >/dev/null 2>&1; then
		echo "Error: cannot talk to the Docker daemon."
		echo "  Fix: start Docker Desktop, or install Docker from https://docs.docker.com/get-docker/"
		exit 1
	fi

.PHONY: check/docker/compose
check/docker/compose: check/docker ## Check that Docker Compose v2 is installed
	if ! docker compose version >/dev/null 2>&1; then
		echo "Error: this Docker has no Compose plugin (docker compose)."
		echo "  Fix: update Docker Desktop, or install the plugin from https://docs.docker.com/compose/install/"
		exit 1
	fi

# Every target that starts or tests the server depends on this, so running without
# PostgreSQL stops here with the fix rather than further in with a connection error.
# It asks the port, not Docker, so a PostgreSQL started some other way on $(POSTGRES_PORT) counts.
.PHONY: check/db
check/db: ## Check that PostgreSQL is reachable on 127.0.0.1:$(POSTGRES_PORT)
	if (exec 3<>/dev/tcp/127.0.0.1/$(POSTGRES_PORT)) 2>/dev/null; then
		exit 0
	fi
	echo "Error: no PostgreSQL is listening on 127.0.0.1:$(POSTGRES_PORT)."
	if docker info >/dev/null 2>&1; then
		echo "  Fix: make serve/postgres"
	else
		echo "  Fix: start Docker (make check/docker says how), then make serve/postgres"
	fi
	exit 1

.PHONY: check/build-name
check/build-name: ## Check that there is a version to build (a git tag, or BUILD_NAME)
	if [ -z "$(BUILD_NAME)" ]; then
		echo "Error: no git tag found to derive the Quark version from."
		echo "  The version comes from the most recent tag, for example v0.36.2."
		echo "  Fix: git fetch --tags"
		echo "       or pass BUILD_NAME=X.Y.Z explicitly."
		exit 1
	fi

.PHONY: check/linux-arch
check/linux-arch: ## Check that LINUX_ARCH names an architecture to build the Linux app for
	if [ "$(LINUX_ARCH)" != x64 ] && [ "$(LINUX_ARCH)" != arm64 ]; then
		echo "Error: LINUX_ARCH is '$(LINUX_ARCH)'; the Linux build needs x64 or arm64."
		echo "  Fix: pass it, e.g. make build/frontend/linux LINUX_ARCH=x64   (or arm64)"
		exit 1
	fi

.PHONY: check/frontend/windows
check/frontend/windows: ## Check that this machine can build the Windows app
	if [ "$(OS)" != Windows_NT ]; then
		echo "Error: Flutter builds the Windows app only on Windows; this is $(UNAME_S)."
		echo "  Fix: run this in Git Bash on a Windows PC with Visual Studio's \"Desktop development with C++\""
		echo "       workload, or download the windows-bundle-x64 artifact from the build-windows job."
		exit 1
	fi

.PHONY: check/frontend/windows/bundle
check/frontend/windows/bundle: ## Check that the Windows bundle is a release build with the real remote access library
	./scripts/check-windows-app.bash "$(WINDOWS_APP)"

.PHONY: build/docker
build/docker: check/build-name check/docker ## Build the container image for a released version
	echo "Building $(DOCKER_IMAGE):$(BUILD_NAME)"
	docker build --build-arg VERSION=$(BUILD_NAME) -t $(DOCKER_IMAGE):$(BUILD_NAME) .

# The image the factory runs quark's sessions and gate in (AGENTS.md, The factory).
# ci-image.yml builds it with this target and publishes it from main.
FACTORY_WORKER_IMAGE ?= ghcr.io/autobutler-org/quark-factory-worker
FACTORY_WORKER_TAG ?= dev

.PHONY: build/docker/factory-worker
build/docker/factory-worker: check/docker ## Build the factory worker image for this machine (FACTORY_WORKER_TAG=dev)
	echo "Building $(FACTORY_WORKER_IMAGE):$(FACTORY_WORKER_TAG) with Flutter $(FLUTTER_VERSION)"
	docker build --file ci/factory-worker.Dockerfile \
		--build-arg FLUTTER_VERSION=$(FLUTTER_VERSION) \
		--build-arg GOLANGCI_LINT_VERSION=$(GOLANGCI_LINT_VERSION) \
		--build-arg GOVULNCHECK_VERSION=$(GOVULNCHECK_VERSION) \
		--build-arg SQLC_VERSION=$(SQLC_VERSION) \
		--build-arg SWAG_VERSION=$(SWAG_VERSION) \
		--tag $(FACTORY_WORKER_IMAGE):$(FACTORY_WORKER_TAG) \
		ci

.PHONY: emulate
emulate: ## Emulate mobile device
ifeq ($(UNAME_S),Linux)
	make emulate/android
else ifeq ($(UNAME_S),Darwin)
	make emulate/ios
else
	$(error "Unsupported OS: $(UNAME_S)")
endif

ANDROID_DEVICE_ID ?= Pixel_6
IOS_DEVICE_ID ?= apple_ios_simulator

.PHONY: emulate/android
emulate/android: ## Emulate Android device
	flutter emulators --launch $(ANDROID_DEVICE_ID)

.PHONY: emulate/ios
emulate/ios: ## Emulate iOS device
	flutter emulators --launch $(IOS_DEVICE_ID)

.PHONY: generate
generate: generate/backend generate/frontend ## Generate files

.PHONY: generate/backend
generate/backend: generate/backend/sqlc ## Generate backend files

.PHONY: generate/backend/sqlc
generate/backend/sqlc: ## Generate sqlc files for PostgreSQL
	sqlc generate

# Not part of generate/backend: it downloads its source, and the committed
# table only changes when the script's pinned commit does.
.PHONY: generate/backend/places
generate/backend/places: ## Rebuild the offline place-name table from Natural Earth (downloads)
	./scripts/generate-places.bash

# Not part of generate/backend: runs vacanza/holidays at its pinned version to
# refresh internal/calendar/holidaysdata/ (commit the deterministic output).
.PHONY: generate/backend/holidays
generate/backend/holidays: ## Rebuild the offline public holiday dataset from vacanza/holidays (downloads)
	uv run --with "holidays==0.111" python3 ./scripts/generate-holidays.py

# Not part of generate/backend: downloads the pinned lensfun XML database
# (CC-BY-SA 3.0) into data/lensfun/ to ship beside the binary (#4510).
.PHONY: generate/backend/lensfun
generate/backend/lensfun: ## Refresh the external lensfun XML lens database (downloads)
	./scripts/generate-lensfun.bash

.PHONY: generate/frontend
generate/frontend: generate/frontend/icons generate/frontend/quark-icons generate/frontend/sbom generate/frontend/widget-docs generate/frontend/api-explorer generate/frontend/e2ee-worker ## Generate frontend files

.PHONY: generate/frontend/pub-get
generate/frontend/pub-get: ## Refresh the workspace resolution for `dart run`
	# `dart run` re-resolves whenever it decides the workspace resolution is
	# stale, and plain `dart pub get` cannot resolve a workspace that needs the
	# Flutter SDK. Refresh with `flutter pub get` first so the targets below
	# always find an up-to-date resolution.
	flutter pub get

.PHONY: generate/frontend/icons
generate/frontend/icons: generate/frontend/pub-get ## Generate app icons
	dart run flutter_launcher_icons

.PHONY: generate/frontend/quark-icons
generate/frontend/quark-icons: ## Regenerate QuarkIcons.ttf from SVGs using fantasticon
	npx fantasticon packages/quark_icons/svgs \
		--output packages/quark_icons/fonts \
		--font-types ttf \
		--name QuarkIcons \
		--config packages/quark_icons/.fantasticonrc.json \
		--normalize

.PHONY: generate/frontend/widget-docs
generate/frontend/widget-docs: ## Regenerate the widget gallery's docs from /// class comments
	$(MAKE) -C packages/quark_widgets generate/docs

.PHONY: generate/frontend/sbom
generate/frontend/sbom: generate/frontend/pub-get ## Generate Flutter SBOM asset from pubspec.lock
	# Plain `dart`, not `dart run`: `dart run` first runs every dependency's native
	# build hooks (sodium, objective_c), which this script never loads -- it imports
	# only dart:convert and dart:io. That took 77s on a clean macOS runner.
	dart scripts/generate_flutter_sbom.dart

.PHONY: generate/frontend/e2ee-worker
generate/frontend/e2ee-worker: generate/frontend/pub-get ## Compile the script that encrypts voice rooms in a browser (commit the result)
	# -O2 rather than -O4, which leaves out the runtime checks.
	mkdir -p build/e2ee-worker
	dart compile js --packages=.dart_tool/package_config.json -O2 --no-source-maps \
		-o build/e2ee-worker/e2ee.worker.dart.js scripts/e2ee.worker.dart
	cp build/e2ee-worker/e2ee.worker.dart.js web/

.PHONY: generate/frontend/android/lockfile
generate/frontend/android/lockfile: ## Regenerate android/app/gradle.lockfile (needs the Android SDK)
	# The Gradle wrapper is gitignored; --config-only has Flutter write it.
	flutter build apk --config-only
	cd android && ./gradlew :app:dependencies --write-locks

.PHONY: generate/frontend/mermaid
generate/frontend/mermaid: ## Download the pinned mermaid build into assets/mermaid (commit the result)
	# Not part of generate/frontend: it fetches from the npm registry, which checks the
	# tarball against its published integrity hash. The app loads the file from its own
	# assets, never a CDN, so diagrams draw with no internet connection.
	rm -rf build/mermaid && mkdir -p build/mermaid
	npm pack --silent --pack-destination build/mermaid mermaid@$(MERMAID_VERSION)
	tar -xzf build/mermaid/mermaid-$(MERMAID_VERSION).tgz -C build/mermaid
	cp build/mermaid/package/dist/mermaid.min.js build/mermaid/package/LICENSE \
		build/mermaid/package/THIRD_PARTY_NOTICES assets/mermaid/

.PHONY: generate/frontend/api-explorer
generate/frontend/api-explorer: internal/server/public/stub.txt ## Generate the API explorer's endpoint registry from runtime OpenAPI 3.1 and api: tags in lib/services
	# Plain `dart`, as for the SBOM above: the script imports only dart: libraries.
	# GOOS and GOARCH are cleared so `go run` builds for this machine even during cross-compiles.
	GOOS= GOARCH= $(GO) run ./cmd/quark openapi | dart scripts/generate_api_explorer_registry.dart --spec -

# The graph is a build output, not a committed artifact: it regenerates from the tree
# in a couple of seconds, so there is nothing to keep in sync or diff in CI.
KNOWLEDGE_GRAPH := docs/architecture/knowledge-graph.json

.PHONY: generate/knowledge
generate/knowledge: ## Build the knowledge graph the architecture explorer reads
	$(GO) run ./tools/knowledge -out $(KNOWLEDGE_GRAPH)

DEPLOY_HOST ?= quark
DEPLOY_PATH ?= ~/quark

.PHONY: remote-deploy
remote-deploy: build ## Build and deploy to a remote host via scp, then run the binary
	scp $(EXE) $(DEPLOY_HOST):$(DEPLOY_PATH)
	ssh $(DEPLOY_HOST) "pkill -f '$(DEPLOY_PATH) serve' || true; nohup $(DEPLOY_PATH) serve > ~/quark.log 2>&1 &"

.PHONY: drive
drive: ## Create and mount a new MyDrive DMG (auto-numbered: MyDrive, MyDrive2, MyDrive3, …)
	@if ! test -d /Volumes/MyDrive; then \
		N=""; \
	else \
		i=2; \
		while test -d /Volumes/MyDrive$$i; do i=$$((i+1)); done; \
		N=$$i; \
	fi; \
	NAME="MyDrive$$N"; \
	FILE="$$HOME/Desktop/mydrive$$N.dmg"; \
	echo "Creating $$FILE (volume: $$NAME)..."; \
	hdiutil create -size 100m -fs HFS+ -volname "$$NAME" "$$FILE"; \
	hdiutil attach "$$FILE"

.PHONY: unmount-drive
unmount-drive: ## Detach the highest-numbered MyDrive volume currently mounted
	@highest_num=-1; \
	highest_name=""; \
	for name in $$(ls /Volumes/ 2>/dev/null | grep -E '^MyDrive[0-9]*$$'); do \
		num=$$(echo "$$name" | sed 's/MyDrive//'); \
		if [ -z "$$num" ]; then num=0; fi; \
		if [ "$$num" -gt "$$highest_num" ]; then \
			highest_num=$$num; \
			highest_name=$$name; \
		fi; \
	done; \
	if [ -z "$$highest_name" ]; then \
		echo "No MyDrive volumes mounted."; \
		exit 1; \
	fi; \
	echo "Detaching /Volumes/$$highest_name..."; \
	hdiutil detach "/Volumes/$$highest_name"

# The setup, database and generate steps run in order, so that nothing compiles the Go code while
# sqlc rewrites it. Flutter stays in the foreground, where it can read its hot reload keys.
.PHONY: serve/all
serve/all: ## Run everything for local development: PostgreSQL, the backend on :8080, and the web app in Chrome
	for tool in go air sqlc dart flutter; do
		if ! command -v "$$tool" >/dev/null 2>&1; then
			echo "$$tool is not installed, so running make setup first"
			$(MAKE) setup
			break
		fi
	done
	if ! flutter --version | grep -qF "Flutter $(FLUTTER_VERSION) "; then
		echo "Error: $$(command -v flutter) is not Flutter $(FLUTTER_VERSION), which pubspec.yaml needs."
		echo "  Fix: cd to the Flutter checkout, then: git fetch origin tag $(FLUTTER_VERSION) && git checkout $(FLUTTER_VERSION)"
		exit 1
	fi
	$(MAKE) check/db >/dev/null 2>&1 || $(MAKE) serve/postgres
	$(MAKE) generate/frontend
	$(MAKE) watch/backend </dev/null &
	backend=$$!
	trap 'kill $$backend 2>/dev/null || true; wait $$backend 2>/dev/null || true' EXIT
	flutter run -d chrome $(FLUTTER_RUN_DEFINES)

.PHONY: serve/backend
serve/backend: check/db generate/backend ## Serve backend over plain HTTP on :8080 (insecure)
	$(SUDO) env $(DB_ENV) QUARK_INSECURE=true $(GO) run $(GO_LDFLAGS) $(ENTRYPOINT) serve

.PHONY: serve/backend/secure
serve/backend/secure: check/db generate/backend ## Serve backend over HTTPS on :443 (self-signed)
	$(SUDO) env $(DB_ENV) $(GO) run $(GO_LDFLAGS) $(ENTRYPOINT) serve

# State persists in the $(DOCKER_VOLUME) volume between runs, on purpose: a fresh volume every
# time would drop the account created on first launch. `docker volume rm $(DOCKER_VOLUME)` resets.
.PHONY: serve/docker
serve/docker: check/docker check/db ## Serve the container image on :$(DOCKER_PORT), state in a named volume
	if [ -z "$(BUILD_NAME)" ]; then
		echo "Error: no git tag found to derive the Quark version from."
		echo "  Fix: git fetch --tags, or pass BUILD_NAME=X.Y.Z explicitly."
		exit 1
	fi
	# A relative -v source is not an error to docker: it quietly creates a named volume instead of
	# mounting the directory, and Quark then comes up empty with nothing on screen to explain it.
	data="$(DOCKER_DATA)"
	if [ -n "$$data" ]; then
		data="$${data/#\~/$$HOME}"
		case "$$data" in
			/*) ;;
			*)
				echo "Error: DOCKER_DATA=$(DOCKER_DATA) is not an absolute path."
				echo "  Docker would create a named volume rather than mount the directory."
				echo "  Fix: make serve/docker DOCKER_DATA=$$PWD/$(DOCKER_DATA)"
				exit 1
				;;
		esac
		if [ ! -d "$$data" ]; then
			echo "Error: DOCKER_DATA=$$data is not an existing directory."
			echo "  Fix: mkdir -p $$data"
			exit 1
		fi
		echo "Data directory: $$data"
	fi
	if ! docker image inspect $(DOCKER_IMAGE):$(BUILD_NAME) >/dev/null 2>&1; then
		echo "Error: no local image $(DOCKER_IMAGE):$(BUILD_NAME)."
		echo "  Fix: make build/docker, or docker pull $(DOCKER_IMAGE):$(BUILD_NAME)"
		exit 1
	fi
	# --rm does not fire if the daemon restarts or the container is killed, so a dead one can
	# outlive its run. It holds nothing worth keeping -- the state is in the volume -- so clear it
	# rather than making the user run a command we could run. A *running* one is someone's live
	# session, which docker rm -f would kill, so that still stops here.
	case "$$(docker inspect -f '{{.State.Running}}' $(DOCKER_CONTAINER) 2>/dev/null)" in
		true)
			echo "Error: $(DOCKER_CONTAINER) is already running at http://localhost:$(DOCKER_PORT)."
			echo "  Fix: make clean/docker to stop it, or DOCKER_PORT=<port> to run a second one."
			exit 1
			;;
		false)
			echo "Removing the $(DOCKER_CONTAINER) container left over from an earlier run"
			docker rm -f $(DOCKER_CONTAINER) >/dev/null
			;;
	esac
	echo "Quark is at http://localhost:$(DOCKER_PORT)"
	docker run -it --rm --name $(DOCKER_CONTAINER) $(DOCKER_DB_ARGS) -p $(DOCKER_PORT):8080 -v "$${data:-$(DOCKER_VOLUME)}:/var/lib/quark" $(DOCKER_IMAGE):$(BUILD_NAME)

# Detached, unlike its neighbors: the server and the tests run beside it, and --wait
# returns once the health check in compose.yaml passes, so the next command can connect.
.PHONY: serve/postgres
serve/postgres: check/docker/compose ## Start the development PostgreSQL in the background (stop: clean/postgres, reset: clean/postgres/data)
	docker compose up --detach --wait postgres
	echo "PostgreSQL is at $(call POSTGRES_URL,127.0.0.1,$(POSTGRES_PORT))"
	echo "  Use it:  make serve/backend"

.PHONY: serve/frontend
serve/frontend: serve/frontend/web ## Serve frontend

.PHONY: serve/frontend/mobile
serve/frontend/mobile: generate/frontend ## Serve mobile frontend
	flutter run $(FLUTTER_RUN_DEFINES)

.PHONY: serve/frontend/web
serve/frontend/web: generate/frontend ## Serve web frontend (FLUTTER_BUILD_MODE=release for a remote host)
	flutter run \
		-d web-server \
		--$(FLUTTER_BUILD_MODE) \
		$(FLUTTER_RUN_DEFINES)

KNOWLEDGE_PORT ?= 5173

.PHONY: serve/knowledge
serve/knowledge: generate/knowledge ## Serve the architecture explorer (KNOWLEDGE_PORT, default 5173)
	$(GO) run ./tools/knowledge -serve -out $(KNOWLEDGE_GRAPH) -port $(KNOWLEDGE_PORT)

PRINT_COVERAGE ?= 0

.PHONY: test
test: test/unit

PROBE_FILES ?= tests/photos.probe
PROBE_APK ?=
PROBE_REPORT_DIR ?= test-results/probe
PROBE_CLEAR_DATA ?= 0

.PHONY: test/probe
test/probe: ## Install debug APK with ProbeAgent (building unless PROBE_APK is set) and run PROBE_FILES
	if ! command -v probe >/dev/null 2>&1; then
		$(MAKE) setup/probe
	fi
	apk="$(PROBE_APK)"
	if [ -z "$$apk" ]; then
		$(MAKE) build/frontend/android/probe
		apk="build/app/outputs/flutter-apk/app-debug.apk"
	fi
	./scripts/run-probe-android.bash \
		--apk "$$apk" \
		--report-dir "$(PROBE_REPORT_DIR)" \
		$(if $(filter 1 true,$(PROBE_CLEAR_DATA)),--clear-data,) \
		$(PROBE_FILES)

.PHONY: test/probe/smoke
test/probe/smoke: ## Run the backend-free Android launch smoke Probe test (tests/launch_smoke.probe)
	$(MAKE) test/probe \
		PROBE_FILES=tests/launch_smoke.probe \
		PROBE_APK="$(PROBE_APK)" \
		PROBE_REPORT_DIR="$(PROBE_REPORT_DIR)" \
		PROBE_CLEAR_DATA=1

# flutter test runs in Flutter's own process, which cannot find the frameworks the
# macOS libmpv links to, so that one is loaded from a copy told to look beside itself.
.PHONY: test/integration/frontend/desktop-media
test/integration/frontend/desktop-media: ## Play media with the libmpv in the release macOS or Windows app (build it first)
	mac="build/macos/Build/Products/Release/quark.app/Contents/Frameworks"
	windows="build/windows/x64/runner/Release/libmpv-2.dll"
	if [ "$(UNAME_S)" = Darwin ] && [ -d "$$mac" ]; then
		copy="$(CURDIR)/build/desktop-media-test"
		rm -rf "$$copy"
		mkdir -p "$$copy"
		cp -R "$$mac"/*.framework "$$copy"
		library="$$copy/Mpv.framework/Versions/A/Mpv"
		install_name_tool -add_rpath @loader_path/../../.. "$$library"
		codesign --force --sign - "$$copy/Mpv.framework"
	elif [ "$(OS)" = Windows_NT ] && [ -f "$$windows" ]; then
		library="$(CURDIR)/$$windows"
	else
		echo "Error: no release build of the macOS or Windows app to take libmpv from."
		echo "  Fix: run 'make build/frontend/macos' on a Mac, or 'make build/frontend/windows' on Windows, first."
		exit 1
	fi
	QUARK_TEST_LIBMPV="$$library" flutter test test/services/desktop_media_playback_test.dart

# Not 8080: that is where the dev backend listens.
PERF_PORT ?= 18080
PERF_BASE_URL ?= http://127.0.0.1:$(PERF_PORT)
PERF_SUMMARY_WRK_DIRS ?= test-results/performance/load test-results/performance/stress
# Fails the stress profile when a files list or stat scenario's p99 is over
# this. It catches a request path that has stopped answering, not a few tens of
# milliseconds of drift: a shared CI runner puts the nonadmin listing around
# 350ms on a bad day with no code change at all. Across 40 passing CI runs its
# p99 had a median of 362ms and a max of 388ms, so rather than widen this,
# run_gated.sh reruns a scenario over budget once and fails only if it is over
# again (#2743).
# On macOS the every-10s device rescan shells out to diskutil and stalls
# requests for seconds, so a local run reports timeouts that Linux does not.
PERF_P99_BUDGET_MS ?= 400
# The load profile runs each scenario for 10s rather than 30s, so one slow
# moment moves its p99 much further: the same runner has answered anywhere from
# 175ms to 800ms for a scenario the stress profile puts under 400ms. It gets a
# budget of its own, loose enough that only a stall trips it.
PERF_LOAD_P99_BUDGET_MS ?= 1000
# The server's data dir relative to HOME (see storageutil.GetDataDirForDevice).
ifeq ($(UNAME_S),Darwin)
PERF_DATA_DIR := Library/Application Support/Quark/data
else
PERF_DATA_DIR := quark/data
endif
PERF_FIXTURE_TARGET_DIR ?= $(HOME)/$(PERF_DATA_DIR)/files

.PHONY: test/perf/generate-files
test/perf/generate-files: ## Generate file fixtures under a target files directory for performance testing
	bash ./test/performance/generate_files.sh "$(PERF_FIXTURE_TARGET_DIR)"

.PHONY: test/perf/load
test/perf/load: build/backend ## Run local wrk load profile against a temporary local backend
	WORK_DIR=test-results/performance/load
	rm -rf "$$WORK_DIR"
	mkdir -p "$$WORK_DIR"
	if (exec 3<>/dev/tcp/127.0.0.1/$(PERF_PORT)) 2>/dev/null; then
		echo "port $(PERF_PORT) is already in use; stop whatever listens there or pass PERF_PORT=<free port>" >&2
		exit 1
	fi
	PERF_HOME="$$(mktemp -d)"
	trap 'kill $$SERVER_PID 2>/dev/null || true; wait $$SERVER_PID 2>/dev/null || true; rm -rf "$$PERF_HOME"' EXIT
	PERF_FIXTURE_TARGET_DIR="$$PERF_HOME/$(PERF_DATA_DIR)/files"
	$(MAKE) test/perf/generate-files PERF_FIXTURE_TARGET_DIR="$$PERF_FIXTURE_TARGET_DIR"
	HOME="$$PERF_HOME" PORT=$(PERF_PORT) QUARK_INSECURE=true ./build/quark serve > "$$WORK_DIR/server.log" 2>&1 &
	SERVER_PID=$$!
	export WORK_DIR PERF_FIXTURE_TARGET_DIR
	export QUARK_BASE_URL=$(PERF_BASE_URL)
	export TEST_THREADS=2
	export TEST_CONCURRENCY=15
	export TEST_DURATION=10s
	export TEST_UPLOAD_CONCURRENCY=4
	export TEST_UPLOAD_COUNT=8
	./test/performance/run_gated.sh $(PERF_LOAD_P99_BUDGET_MS)

.PHONY: test/perf/stress
test/perf/stress: build/backend ## Run local wrk stress profile against a temporary local backend
	WORK_DIR=test-results/performance/stress
	rm -rf "$$WORK_DIR"
	mkdir -p "$$WORK_DIR"
	if (exec 3<>/dev/tcp/127.0.0.1/$(PERF_PORT)) 2>/dev/null; then
		echo "port $(PERF_PORT) is already in use; stop whatever listens there or pass PERF_PORT=<free port>" >&2
		exit 1
	fi
	PERF_HOME="$$(mktemp -d)"
	trap 'kill $$SERVER_PID 2>/dev/null || true; wait $$SERVER_PID 2>/dev/null || true; rm -rf "$$PERF_HOME"' EXIT
	PERF_FIXTURE_TARGET_DIR="$$PERF_HOME/$(PERF_DATA_DIR)/files"
	$(MAKE) test/perf/generate-files PERF_FIXTURE_TARGET_DIR="$$PERF_FIXTURE_TARGET_DIR"
	HOME="$$PERF_HOME" PORT=$(PERF_PORT) QUARK_INSECURE=true ./build/quark serve > "$$WORK_DIR/server.log" 2>&1 &
	SERVER_PID=$$!
	export WORK_DIR PERF_FIXTURE_TARGET_DIR
	export QUARK_BASE_URL=$(PERF_BASE_URL)
	export TEST_THREADS=4
	export TEST_CONCURRENCY=50
	export TEST_DURATION=30s
	export TEST_UPLOAD_CONCURRENCY=10
	export TEST_UPLOAD_COUNT=20
	./test/performance/run_gated.sh $(PERF_P99_BUDGET_MS)

.PHONY: test/perf/gate
test/perf/gate: ## Run the unit tests for the performance gate
	python3 ./test/performance/render_summary_test.py

.PHONY: test/perf/summary
test/perf/summary: ## Render the Markdown performance summary
	python3 ./test/performance/render_summary.py \
		$(foreach dir,$(PERF_SUMMARY_WRK_DIRS),--wrk-dir $(dir))

VIDEO_PERF_OUTPUT_DIR ?= $(CURDIR)/test-results/performance/video
VIDEO_PERF_BASELINE_ENFORCE ?= 1

.PHONY: test/perf/video/gate
test/perf/video/gate: ## Run the fast unit tests for the video performance harness and gate
	$(GO) test -race -count=1 -v ./test/performance/video/...

.PHONY: test/perf/video
test/perf/video: check/db ## Run the ARM64 video performance suite (large containers, thumbnail bursts, trim, soak)
	mkdir -p "$(VIDEO_PERF_OUTPUT_DIR)"
	$(DB_ENV) VIDEO_PERF_OUTPUT_DIR="$(VIDEO_PERF_OUTPUT_DIR)" \
		VIDEO_PERF_BASELINE_ENFORCE="$(VIDEO_PERF_BASELINE_ENFORCE)" \
		$(GO) test -tags perfvideo -count=1 -timeout 20m -v -run TestVideoPerformanceSuite ./test/performance/video/

# Flags for the mobile latency benchmark, e.g.
# MOBILE_BENCH_ARGS="--profile lte" or "--target-url https://quark.example.ts.net".
# test/performance/mobile/README.md lists them all.
MOBILE_BENCH_ARGS ?=

.PHONY: test/perf/mobile/setup
test/perf/mobile/setup: ## Install Playwright and Chromium for the mobile latency benchmark
	cd test/performance/mobile && npm ci && npx playwright install chromium

.PHONY: test/perf/mobile
test/perf/mobile: ## Run the Playwright mobile latency benchmark against a Quark (MOBILE_BENCH_ARGS=...)
	node test/performance/mobile/bench.mjs $(MOBILE_BENCH_ARGS)

.PHONY: test/perf/mobile/gate
test/perf/mobile/gate: ## Run the mobile latency benchmark's smoke tests (no browser or Quark needed)
	cd test/performance/mobile && node --test

# Simulated clients per level, run in order against one server (#2507).
STRESS_USERS ?= 100,500,2000
STRESS_DURATION ?= 30s

.PHONY: test/stress/capacity
test/stress/capacity: build/backend ## Simulate STRESS_USERS app clients against a temporary local backend (see internal/server/stress)
	WORK_DIR=test-results/stress
	rm -rf "$$WORK_DIR"
	mkdir -p "$$WORK_DIR"
	if (exec 3<>/dev/tcp/127.0.0.1/$(PERF_PORT)) 2>/dev/null; then
		echo "port $(PERF_PORT) is already in use; stop whatever listens there or pass PERF_PORT=<free port>" >&2
		exit 1
	fi
	STRESS_HOME="$$(mktemp -d)"
	trap 'kill $$SERVER_PID 2>/dev/null || true; wait $$SERVER_PID 2>/dev/null || true; rm -rf "$$STRESS_HOME"' EXIT
	# The perf fixtures give the walks behind files/recent something to walk.
	$(MAKE) test/perf/generate-files PERF_FIXTURE_TARGET_DIR="$$STRESS_HOME/$(PERF_DATA_DIR)/files"
	HOME="$$STRESS_HOME" PORT=$(PERF_PORT) QUARK_INSECURE=true GIN_MODE=release ./build/quark serve > "$$WORK_DIR/server.log" 2>&1 &
	SERVER_PID=$$!
	for _ in $$(seq 1 60); do
		curl -sSf $(PERF_BASE_URL)/api/v1/auth/status >/dev/null 2>&1 && break
		sleep 1
	done
	export QUARK_USER=stress QUARK_PASSWORD=stress-password
	# The Quark takes an auth key, never the password (#2430), so setup gets
	# the key `quark auth-key` derives from it (#2713).
	AUTH_KEY="$$(./build/quark auth-key --host $(PERF_BASE_URL) -u "$$QUARK_USER" <<< "$$QUARK_PASSWORD")"
	curl -sSf -o /dev/null -X POST -H 'Content-Type: application/json' \
		-d "{\"username\":\"$$QUARK_USER\",\"authKey\":\"$$AUTH_KEY\"}" \
		$(PERF_BASE_URL)/api/v1/auth/setup
	QUARK_BASE_URL=$(PERF_BASE_URL) QUARK_PID=$$SERVER_PID STRESS_REPORT="$$PWD/$$WORK_DIR/report.md" \
		STRESS_USERS=$(STRESS_USERS) STRESS_DURATION=$(STRESS_DURATION) \
		$(GO) test -tags stress -count=1 -timeout 60m -v -run TestCapacity ./internal/server/stress/

# The capacity run against STRESS_INSTANCES instances on one PostgreSQL and one files directory,
# so capacity.md can say how throughput scales with instance count (#2971). Each instance has a
# HOME of its own whose files directory is a link to the shared one, as test/multiinstance runs
# them, and the clients are dealt to the instances round-robin. The database is a throwaway one
# in the development PostgreSQL that `make serve/postgres` starts.
STRESS_INSTANCES ?= 2

.PHONY: test/stress/capacity/instances
test/stress/capacity/instances: build/backend check/docker/compose ## Run test/stress/capacity against STRESS_INSTANCES instances on one PostgreSQL (start it with make serve/postgres)
	WORK_DIR=test-results/stress-instances
	rm -rf "$$WORK_DIR"
	mkdir -p "$$WORK_DIR"
	STRESS_ROOT="$$(mktemp -d)"
	STRESS_DB="quark_stress_$$$$"
	PIDS=()
	BASES=()
	cleanup() {
		for pid in "$${PIDS[@]}"; do kill "$$pid" 2>/dev/null || true; wait "$$pid" 2>/dev/null || true; done
		docker compose exec -T postgres dropdb -U quark --if-exists "$$STRESS_DB" >/dev/null 2>&1 || true
		rm -rf "$$STRESS_ROOT"
	}
	trap cleanup EXIT
	if ! docker compose exec -T postgres createdb -U quark "$$STRESS_DB"; then
		echo "Error: could not create a database in the development PostgreSQL." >&2
		echo "  Fix: make serve/postgres" >&2
		exit 1
	fi
	$(MAKE) test/perf/generate-files PERF_FIXTURE_TARGET_DIR="$$STRESS_ROOT/files"
	for i in $$(seq 0 $$(( $(STRESS_INSTANCES) - 1 ))); do
		port=$$(( $(PERF_PORT) + i ))
		if (exec 3<>/dev/tcp/127.0.0.1/$$port) 2>/dev/null; then
			echo "port $$port is already in use; stop whatever listens there or pass PERF_PORT=<free port>" >&2
			exit 1
		fi
		mkdir -p "$$STRESS_ROOT/q$$i/$(PERF_DATA_DIR)"
		ln -s "$$STRESS_ROOT/files" "$$STRESS_ROOT/q$$i/$(PERF_DATA_DIR)/files"
		HOME="$$STRESS_ROOT/q$$i" PORT=$$port QUARK_INSECURE=true GIN_MODE=release \
			QUARK_DATABASE_URL="postgres://quark:quark@127.0.0.1:$(POSTGRES_PORT)/$$STRESS_DB?sslmode=disable" \
			./build/quark serve > "$$WORK_DIR/server-$$i.log" 2>&1 &
		PIDS+=($$!)
		BASES+=("http://127.0.0.1:$$port")
		# One at a time, so the first has migrated before the next connects.
		for _ in $$(seq 1 60); do
			curl -sSf "http://127.0.0.1:$$port/api/v1/auth/status" >/dev/null 2>&1 && break
			sleep 1
		done
	done
	export QUARK_USER=stress QUARK_PASSWORD=stress-password
	AUTH_KEY="$$(./build/quark auth-key --host "$${BASES[0]}" -u "$$QUARK_USER" <<< "$$QUARK_PASSWORD")"
	curl -sSf -o /dev/null -X POST -H 'Content-Type: application/json' \
		-d "{\"username\":\"$$QUARK_USER\",\"authKey\":\"$$AUTH_KEY\"}" \
		"$${BASES[0]}/api/v1/auth/setup"
	# QUARK_PID samples the first instance only, so the memory figures are per instance.
	QUARK_BASE_URLS="$$(IFS=,; echo "$${BASES[*]}")" QUARK_PID="$${PIDS[0]}" STRESS_REPORT="$$PWD/$$WORK_DIR/report.md" \
		STRESS_USERS=$(STRESS_USERS) STRESS_DURATION=$(STRESS_DURATION) \
		$(GO) test -tags stress -count=1 -timeout 60m -v -run TestCapacity ./internal/server/stress/

# The #2964 cases on two instances of this build sharing one PostgreSQL and one files directory,
# behind a round-robin balancer with no affinity; test/multiinstance/README.md lists them. Not part
# of `make test`, since it needs PostgreSQL. CI runs it in test.yml's test-multiinstance job, which
# also sets QUARK_PREVIOUS_BINARY so the rolling upgrade runs; without it that case skips. Two
# cases at a time: they mostly wait, and three or more go past the 100 connections PostgreSQL allows.
.PHONY: test/multiinstance
test/multiinstance: build/backend ## Run instances sharing one PostgreSQL and one files directory through the multi-instance cases (start it with make serve/postgres)
	if ! (exec 3<>/dev/tcp/127.0.0.1/$(POSTGRES_PORT)) 2>/dev/null; then
		echo "Error: no PostgreSQL is listening on 127.0.0.1:$(POSTGRES_PORT)." >&2
		echo "  Fix: make serve/postgres" >&2
		exit 1
	fi
	QUARK_DATABASE_URL='$(call POSTGRES_URL,127.0.0.1,$(POSTGRES_PORT))' \
		QUARK_BINARY="$(CURDIR)/build/quark" \
		$(GO) test -tags multiinstance -count=1 -parallel 2 -timeout 20m -v ./test/multiinstance/

.PHONY: test/unit
test/unit: test/unit/backend test/unit/frontend ## Run unit tests

# The backend unit packages: everything except the chaos suites and the server
# integration packages (which test/integration/backend runs separately). Recursive,
# so `go list` runs only for a target that reads it; pass BACKEND_UNIT_PACKAGES=<pkgs>
# to run fewer.
BACKEND_UNIT_PACKAGES = $(shell $(GO) list ./... | grep -v '/test/chaos' | grep -v '/internal/server')

# The backend race packages: everything except the chaos suites, including
# ./internal/server/... so test/unit/backend/race races the HTTP server too.
BACKEND_RACE_PACKAGES = $(shell $(GO) list ./... | grep -v '/test/chaos')

# The phone tailnet library is its own Go module (#3637). `go` at the repo
# root does not enter a nested module, so the targets below name it.
TAILNET_FLUTTER_MOD := packages/tailnet_flutter
# Its tests take seconds, but Tailscale is compiled for them, which takes a minute or
# more. This compiles it, so that it can run beside the other tests (#5799). It prints
# nothing, because the test run that follows repeats any error.
TAILNET_FLUTTER_COMPILE = $(GO) -C $(TAILNET_FLUTTER_MOD) list -export -deps -test $(1) ./... >/dev/null 2>&1

.PHONY: test/unit/backend
test/unit/backend: check/db internal/server/public/stub.txt setup/raw-samples ## Run unit tests for backend
	$(call TAILNET_FLUTTER_COMPILE) &
	# Generate coverage report for unit tests (excludes integration test packages).
	# internal/photos alone takes over nine minutes on a runner, too close to go
	# test's default of ten per package.
	# Atomic counters make loops over pixels up to 40 times slower (#5765).
	$(GO) test -v -timeout 20m $(BACKEND_UNIT_PACKAGES) \
		-coverprofile=coverage.out \
		-covermode=set
	# Apply coverage ignore directives
	./scripts/apply-coverage-ignore.bash \
		coverage.out
	# Generate coverage report as HTMl
	$(GO) tool cover \
		-html=coverage.out.ignored \
		-o coverage.html
	# Display coverage summary in terminal
	if [[ "$(PRINT_COVERAGE)" = "1" || "$(PRINT_COVERAGE)" = "true" ]] ; then
		$(GO) tool cover \
			-func=coverage.out.ignored
	fi
	wait
	$(GO) -C $(TAILNET_FLUTTER_MOD) test ./...

# A separate target rather than a flag on test/unit/backend: -race needs cgo and makes
# the suite several times slower, so CI runs it as a job of its own beside the
# coverage run (#3220).
#
# go test's -timeout is per package. #4640 folded fourteen photo packages, each
# with its own ten minutes, into internal/photos, which now takes about sixteen
# minutes under -race on an 8-core laptop and more on a runner (#4652). Thirty
# keeps the alarm a hang guard for the largest package rather than a budget it
# runs into.
#
# -short leaves out the tests that skip in short mode. They work through very large
# inputs on one goroutine, where the detector finds nothing and takes minutes, and
# test/unit/backend runs them (#5832).
#
# TOTAL_SHARDS=<n> SHARD_INDEX=<i> runs one slice, which is how CI splits it (#5547):
# whole packages, and internal/photos by test. Shard 0 also runs the tailnet module.
.PHONY: test/unit/backend/race
test/unit/backend/race: check/db internal/server/public/stub.txt setup/raw-samples ## Run backend unit tests with the race detector (optional TOTAL_SHARDS=<n> SHARD_INDEX=<i>)
	$(if $(filter-out 0,$(SHARD_INDEX)),,CGO_ENABLED=1 $(call TAILNET_FLUTTER_COMPILE,-race) &)
	packages="$(BACKEND_RACE_PACKAGES)"
	$(if $(TOTAL_SHARDS),packages="$$(printf '%s\n' $$packages | ./scripts/backend-race-shard.bash "$(TOTAL_SHARDS)" "$(SHARD_INDEX)")")
	$(if $(TOTAL_SHARDS),export TOTAL_SHARDS="$(TOTAL_SHARDS)" SHARD_INDEX="$(SHARD_INDEX)")
	CGO_ENABLED=1 $(GO) test -race -short -timeout 30m \
		$(if $(TOTAL_SHARDS),-exec "$(CURDIR)/scripts/backend-race-shard.bash exec") \
		$$packages
	$(if $(filter-out 0,$(SHARD_INDEX)),,wait; CGO_ENABLED=1 $(GO) -C $(TAILNET_FLUTTER_MOD) test -race ./...)

.PHONY: check/backend/race-shards
check/backend/race-shards: ## Check every backend package is in a race shard (TOTAL_SHARDS=<n>, default 5)
	./scripts/backend-race-shard-test.bash
	printf '%s\n' $(BACKEND_RACE_PACKAGES) | ./scripts/backend-race-shard.bash check "$(or $(TOTAL_SHARDS),5)"

# Test tuning. Each suite is a `flutter test` run, and each run spawns several
# flutter_tester processes, so memory use is roughly FRONTEND_SUITE_JOBS x
# FLUTTER_TEST_CONCURRENCY processes.
#   FRONTEND_SUITE_JOBS      suites run side by side by test/unit/frontend (default 1).
#                            One at a time peaked at 3.4 GB against 5.5 GB for all
#                            six together, for 11% more wall time (#2931).
#                            test/unit/frontend/packages/unsplit defaults to auto.
#   FLUTTER_TEST_CONCURRENCY test files per suite run in parallel (default 2; set it
#                            empty, FLUTTER_TEST_CONCURRENCY=, for the runner's own
#                            default, from the core count).
# FRONTEND_SUITE_JOBS takes "auto", which fits the count to the machine's CPUs and memory.
# TOTAL_SHARDS and SHARD_INDEX (0-based) split the app and quark_widgets suites, by file.
# Those two and quark_slides run about 25 test files per entry file, which share a compile
# and a process (#5770). FRONTEND_TEST_SEED=<n> groups them differently; see the script's --help.
FRONTEND_SUITE_JOBS ?=
FLUTTER_TEST_CONCURRENCY ?= 2
TOTAL_SHARDS ?=
SHARD_INDEX ?=
FRONTEND_SHARD := ./scripts/frontend-test-shard.bash
# $(call FRONTEND_SPLIT_TEST,<suite>) runs a suite, or its shard.
FRONTEND_SPLIT_TEST = $(FRONTEND_SHARD) run $(1) "$(or $(TOTAL_SHARDS),1)" "$(or $(SHARD_INDEX),0)" \
	$(if $(FLUTTER_TEST_CONCURRENCY),--concurrency=$(FLUTTER_TEST_CONCURRENCY))
# Every package with a test/ directory, so a new package is picked up on its own.
FRONTEND_PACKAGE_TESTS := $(patsubst packages/%/test,test/unit/frontend/packages/%,$(wildcard packages/*/test))

.PHONY: test/unit/frontend
test/unit/frontend: generate/frontend ## Run unit tests for frontend (optional FRONTEND_SUITE_JOBS=<n> FLUTTER_TEST_CONCURRENCY=<n>)
	# generate/frontend finishes first; the suites then run FRONTEND_SUITE_JOBS at a
	# time whatever -j the caller passed. --output-sync keeps each suite's output in
	# one block.
	jobs="$$($(FRONTEND_SHARD) jobs "$(or $(FRONTEND_SUITE_JOBS),1)")"
	$(MAKE) -j"$$jobs" --output-sync=target test/unit/frontend/app test/unit/frontend/packages

.PHONY: test/unit/frontend/app
test/unit/frontend/app: ## Run the app's unit tests (optional TOTAL_SHARDS=<n> SHARD_INDEX=<i>)
	echo "Testing Quark frontend..."
	# A shard is a slice of the test files. `flutter test --total-shards` slices the
	# tests inside each file, so every shard still compiled and loaded all of them (#3075).
	$(call FRONTEND_SPLIT_TEST,app)

# The rest of the suite runs on the Dart VM. These also run on the web/sodium.js the web app ships.
.PHONY: test/unit/frontend/browser
test/unit/frontend/browser: ## Run the tests that must also pass in a browser (needs Chrome, or CHROME_EXECUTABLE=<path>)
	flutter test --platform chrome test/services/chat_room_crypto_test.dart
	flutter test --platform chrome --wasm test/services/chat_room_browser_test.dart
	flutter test --platform chrome --wasm test/utils/session_key_cache_browser_test.dart

# Real voice room clients in one room of a real Quark, unseen and unheard (#5980). An app
# client is the macOS app, on the WebRTC library the phone apps use too.
VOICE_APPS ?= $(if $(filter Darwin,$(UNAME_S)),2,0)
VOICE_BROWSERS ?= 2
VOICE_IDLE ?= 5

.PHONY: test/voice
test/voice: check/db generate/frontend/sbom ## Check that real apps and browsers hear each other in a voice room (optional VOICE_APPS=<n> VOICE_BROWSERS=<n> VOICE_IDLE=<seconds>)
	./scripts/test-voice-clients.bash --apps "$(VOICE_APPS)" --browsers "$(VOICE_BROWSERS)" --idle "$(VOICE_IDLE)"

.PHONY: check/frontend/test-shards
check/frontend/test-shards: ## Check CI's frontend test legs cover every test file and package exactly once
	./scripts/frontend-test-shard-test.bash
	MAKE="$(MAKE)" $(FRONTEND_SHARD) check

.PHONY: check/frontend/web/offline
check/frontend/web/offline: ## Check the embedded web build loads nothing from Google (CanvasKit, fonts)
	./scripts/check-web-offline.bash internal/server/public

.PHONY: check/frontend/android/foss
check/frontend/android/foss: ## Check Android build has no Firebase or Google Play Services dependencies
	echo "==> check/frontend/android/foss"
	./scripts/check-android-foss.bash

.PHONY: test/frontend/android/distribution
test/frontend/android/distribution: ## Test the Android publish, Play APK download, and release asset scripts (needs a JDK)
	./scripts/test-android-distribution.bash

.PHONY: test/frontend/store-notes
test/frontend/store-notes: ## Test the store release notes and the App Store Connect scripts against a mock API
	./scripts/test-store-notes.bash

.PHONY: test/unit/frontend/packages
test/unit/frontend/packages: $(FRONTEND_PACKAGE_TESTS) ## Run unit tests for every package under packages/

# quark_widgets takes most of the packages' time, so CI splits it over legs of its
# own and runs the rest in this one (#5394).
FRONTEND_UNSPLIT_PACKAGE_TESTS := $(filter-out %/quark_widgets,$(FRONTEND_PACKAGE_TESTS))

.PHONY: test/unit/frontend/packages/unsplit
test/unit/frontend/packages/unsplit: ## Run unit tests for every package but quark_widgets, side by side (optional FRONTEND_SUITE_JOBS=<n>)
	# --keep-going so one package's failure does not hide another's.
	jobs="$$($(FRONTEND_SHARD) jobs "$(or $(FRONTEND_SUITE_JOBS),auto)")"
	$(MAKE) -j"$$jobs" --output-sync=target --keep-going $(FRONTEND_UNSPLIT_PACKAGE_TESTS)

.PHONY: $(FRONTEND_PACKAGE_TESTS)
$(filter-out %/quark_slides,$(FRONTEND_UNSPLIT_PACKAGE_TESTS)): test/unit/frontend/packages/%:
	echo "Testing packages/$*..."
	$(MAKE) -C packages/$* test/unit FLUTTER_TEST_CONCURRENCY=$(FLUTTER_TEST_CONCURRENCY)

# No recursive make in this recipe: make would run it even under -n, which is how
# check/frontend/test-shards reads what a leg runs.
test/unit/frontend/packages/quark_widgets test/unit/frontend/packages/quark_slides:
	echo "Testing packages/$(@F)..."
	$(call FRONTEND_SPLIT_TEST,$(@F))

.PHONY: test/chaos
test/chaos: ## Run API stress/chaos suite against a running backend (QUARK_BASE_URL)
	@echo "API stress suite → $${QUARK_BASE_URL:-http://127.0.0.1:8080} (see test/chaos/README.md)"
	$(GO) test -tags chaos -count=1 -timeout 10m -v ./test/chaos/

.PHONY: test/chaos/local
test/chaos/local: check/db build/backend ## Run the API stress suite against a temporary local backend (what CI runs)
	WORK_DIR=test-results/chaos
	rm -rf "$$WORK_DIR"
	mkdir -p "$$WORK_DIR"
	if (exec 3<>/dev/tcp/127.0.0.1/$(PERF_PORT)) 2>/dev/null; then
		echo "port $(PERF_PORT) is already in use; stop whatever listens there or pass PERF_PORT=<free port>" >&2
		exit 1
	fi
	STRESS_HOME="$$(mktemp -d)"
	trap 'kill $$SERVER_PID 2>/dev/null || true; wait $$SERVER_PID 2>/dev/null || true; rm -rf "$$STRESS_HOME"' EXIT
	HOME="$$STRESS_HOME" PORT=$(PERF_PORT) QUARK_INSECURE=true ./build/quark serve > "$$WORK_DIR/server.log" 2>&1 &
	SERVER_PID=$$!
	for _ in $$(seq 1 60); do
		curl -sSf $(PERF_BASE_URL)/api/v1/auth/status >/dev/null 2>&1 && break
		sleep 1
	done
	if ! curl -sSf $(PERF_BASE_URL)/api/v1/auth/status >/dev/null; then
		echo "backend did not answer on $(PERF_BASE_URL) within 60s; last lines of $$WORK_DIR/server.log:" >&2
		tail -n 40 "$$WORK_DIR/server.log" >&2
		exit 1
	fi
	# Until setup completes the auth middleware lets every /api route through,
	# so the suite's 401 checks need a real account first. The Quark takes an
	# auth key, never the password (#2430), so setup gets the key
	# `quark auth-key` derives from it (#2713), and the suite gets setup's
	# session token to sign in with.
	AUTH_KEY="$$(./build/quark auth-key --host $(PERF_BASE_URL) -u stress <<< stress-password)"
	export QUARK_ACCESS_TOKEN="$$(curl -sSf -X POST -H 'Content-Type: application/json' \
		-d "{\"username\":\"stress\",\"authKey\":\"$$AUTH_KEY\"}" \
		$(PERF_BASE_URL)/api/v1/auth/setup | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')"
	if [ -z "$$QUARK_ACCESS_TOKEN" ]; then
		echo "setup on $(PERF_BASE_URL) returned no session token; last lines of $$WORK_DIR/server.log:" >&2
		tail -n 40 "$$WORK_DIR/server.log" >&2
		exit 1
	fi
	QUARK_BASE_URL=$(PERF_BASE_URL) $(MAKE) test/chaos

# powercut-image.yml publishes the amd64 image under this tag, made from the content of
# the two files it is built from. The architecture is in the tag because docker only
# warns when it pulls an image for another one.
POWERCUT_IMAGE = ghcr.io/autobutler-org/quark/powercut:$(shell cat test/chaos/powercut/Dockerfile test/chaos/powercut/lazyfs.patch | git hash-object --stdin)-$(shell $(GO) env GOARCH)

.PHONY: build/docker/powercut
build/docker/powercut: check/docker ## Build the power-cut suite's LazyFS image for this machine
	docker build --tag $(POWERCUT_IMAGE) test/chaos/powercut

.PHONY: publish/docker/powercut
publish/docker/powercut: build/docker/powercut ## Push the power-cut suite's image and check that anybody can pull it (CI, after docker login ghcr.io)
	docker push $(POWERCUT_IMAGE)
	docker logout ghcr.io
	if ! docker manifest inspect $(POWERCUT_IMAGE); then
		echo "error: $(POWERCUT_IMAGE) is not public; set its visibility in the package's settings on GitHub" >&2
		exit 1
	fi

.PHONY: test/chaos/powercut/image
test/chaos/powercut/image: ## Prove the power-cut suite builds its image only when it cannot pull it
	MAKE="$(MAKE)" ./test/chaos/powercut/image_test.bash

.PHONY: test/chaos/powercut
test/chaos/powercut: check/docker ## Cut the power under the upload write paths on LazyFS (see test/chaos/powercut/README.md)
	mkdir -p build test-results
	CGO_ENABLED=0 GOOS=linux $(GO) build -o build/powercut ./test/chaos/powercut
	if ! docker pull $(POWERCUT_IMAGE); then
		echo "Could not pull $(POWERCUT_IMAGE); building it"
		$(MAKE) build/docker/powercut
	fi
	docker run --rm --device /dev/fuse --cap-add SYS_ADMIN --security-opt apparmor=unconfined \
		-v "$(PWD)/build/powercut:/usr/local/bin/powercut:ro" \
		-v "$(PWD)/test/chaos/powercut/run.bash:/usr/local/bin/run-powercut:ro" \
		-v "$(PWD)/test-results:/results" \
		-e POWERCUT_ROUNDS -e WORK_DIR=/results/powercut \
		$(POWERCUT_IMAGE) run-powercut

.PHONY: test/integration
test/integration: test/integration/backend ## Run integration tests

.PHONY: test/integration/backend
test/integration/backend: check/db internal/server/public/stub.txt ## Run backend integration tests (requires real filesystem, spins up gin engine)
	$(GO) test -v ./internal/server/...

# Real-engine 10,000-photo scroll integration tests (#4670). Shared harness in
# test/support/photos_scale_scroll_harness.dart; budgets default to
# FrameTimingBudget.headlessCi on Chrome (50 ms build / 50 ms raster / 90 ms
# total p95) and debugSimulator on iOS (250 / 50 / 260 ms), and can be tightened with PHOTOS_SCALE_*_P95_BUDGET_MS.
PHOTOS_SCALE_COUNT ?= 10000
PHOTOS_SCALE_ROUNDS ?= 3
PHOTOS_SCALE_BUILD_P95_BUDGET_MS ?=
PHOTOS_SCALE_RASTER_P95_BUDGET_MS ?=
PHOTOS_SCALE_TOTAL_P95_BUDGET_MS ?=
PHOTOS_SCALE_REPORT_DIR ?= test-results/photos-scale
PHOTOS_SCALE_DRIVER_PORT ?= 4444
PHOTOS_SCALE_HEADLESS ?= 1
PHOTOS_SCALE_IOS_DEVICE ?=
PHOTOS_SCALE_IOS_APP = build/ios/iphonesimulator/Runner.app
PHOTOS_SCALE_DEFINES = \
	--dart-define=PHOTOS_SCALE_COUNT=$(PHOTOS_SCALE_COUNT) \
	--dart-define=PHOTOS_SCALE_ROUNDS=$(PHOTOS_SCALE_ROUNDS) \
	$(if $(PHOTOS_SCALE_BUILD_P95_BUDGET_MS),--dart-define=PHOTOS_SCALE_BUILD_P95_BUDGET_MS=$(PHOTOS_SCALE_BUILD_P95_BUDGET_MS),) \
	$(if $(PHOTOS_SCALE_RASTER_P95_BUDGET_MS),--dart-define=PHOTOS_SCALE_RASTER_P95_BUDGET_MS=$(PHOTOS_SCALE_RASTER_P95_BUDGET_MS),) \
	$(if $(PHOTOS_SCALE_TOTAL_P95_BUDGET_MS),--dart-define=PHOTOS_SCALE_TOTAL_P95_BUDGET_MS=$(PHOTOS_SCALE_TOTAL_P95_BUDGET_MS),)

.PHONY: test/integration/photos-scale/chrome
test/integration/photos-scale/chrome: generate/frontend/sbom ## Run the 10k-photo scroll integration test on Chrome with frame timings
	if ! command -v chromedriver >/dev/null 2>&1; then
		echo "Error: chromedriver is not on PATH." >&2
		echo "  Fix: install Chrome and matching chromedriver, then retry." >&2
		exit 1
	fi
	mkdir -p "$(PHOTOS_SCALE_REPORT_DIR)"
	chromedriver --port=$(PHOTOS_SCALE_DRIVER_PORT) > "$(PHOTOS_SCALE_REPORT_DIR)/chromedriver.log" 2>&1 &
	DRIVER_PID=$$!
	trap 'kill $$DRIVER_PID 2>/dev/null || true; wait $$DRIVER_PID 2>/dev/null || true' EXIT
	for _ in $$(seq 1 30); do
		curl -sSf "http://127.0.0.1:$(PHOTOS_SCALE_DRIVER_PORT)/status" >/dev/null 2>&1 && break
		sleep 0.5
	done
	if ! curl -sSf "http://127.0.0.1:$(PHOTOS_SCALE_DRIVER_PORT)/status" >/dev/null 2>&1; then
		echo "Error: chromedriver did not answer on port $(PHOTOS_SCALE_DRIVER_PORT)." >&2
		tail -n 40 "$(PHOTOS_SCALE_REPORT_DIR)/chromedriver.log" >&2 || true
		exit 1
	fi
	PHOTOS_SCALE_REPORT_PATH="$(PHOTOS_SCALE_REPORT_DIR)/chrome.json" \
		flutter drive \
			--driver=test_driver/integration_test.dart \
			--target=integration_test/photos_scale_scroll_test.dart \
			--driver-port=$(PHOTOS_SCALE_DRIVER_PORT) \
			-d web-server \
			--browser-name=chrome \
			--browser-dimension=1440x900 \
			--profile \
			--no-web-resources-cdn \
			$(if $(filter 0 false,$(PHOTOS_SCALE_HEADLESS)),--no-headless,--headless) \
			$(PHOTOS_SCALE_DEFINES)

# iOS Simulators run debug mode only (Flutter restricts --profile/--release to
# physical iOS devices).
.PHONY: test/integration/photos-scale/ios/build
test/integration/photos-scale/ios/build: generate/frontend/sbom ## Build the 10k-photo scroll integration test for the iOS Simulator
	if [ "$(UNAME_S)" != "Darwin" ]; then
		echo "Error: iOS Simulator integration tests require macOS (found $(UNAME_S))." >&2
		exit 1
	fi
	flutter build ios --simulator --debug \
		--target=integration_test/photos_scale_scroll_test.dart \
		$(PHOTOS_SCALE_DEFINES)

# flutter drive waits forever, saying nothing, for an app that never comes up in
# the Simulator, so this gives it 5 minutes to connect (#5211).
.PHONY: test/integration/photos-scale/ios/run
test/integration/photos-scale/ios/run: ## Run the built 10k-photo scroll integration test on a booted iOS Simulator
	if [ ! -d "$(PHOTOS_SCALE_IOS_APP)" ]; then
		echo "Error: $(PHOTOS_SCALE_IOS_APP) is not built." >&2
		echo "  Fix: run 'make test/integration/photos-scale/ios/build' first." >&2
		exit 1
	fi
	device="$(PHOTOS_SCALE_IOS_DEVICE)"
	if [ -z "$$device" ]; then
		device="$$(xcrun simctl list devices booted -j | python3 -c 'import json, sys; devs = [d["udid"] for ds in json.load(sys.stdin)["devices"].values() for d in ds if d.get("state") == "Booted"]; print(devs[0] if devs else "")')"
	fi
	if [ -z "$$device" ]; then
		echo "Error: no booted iOS Simulator found." >&2
		echo "  Fix: boot one with 'make emulate/ios' or 'xcrun simctl boot <UDID>', or pass PHOTOS_SCALE_IOS_DEVICE=<UDID>." >&2
		exit 1
	fi
	mkdir -p "$(PHOTOS_SCALE_REPORT_DIR)"
	log="$(PHOTOS_SCALE_REPORT_DIR)/ios-drive.log"
	: > "$$log"
	PHOTOS_SCALE_REPORT_PATH="$(PHOTOS_SCALE_REPORT_DIR)/ios.json" \
		flutter drive --verbose \
			--driver=test_driver/integration_test.dart \
			--target=integration_test/photos_scale_scroll_test.dart \
			--use-application-binary="$(PHOTOS_SCALE_IOS_APP)" \
			-d "$$device" > >(tee "$$log") 2>&1 &
	DRIVE_PID=$$!
	connected() { grep -q "Connected to Flutter application" "$$log"; }
	for _ in $$(seq 1 60); do
		if connected || ! kill -0 $$DRIVE_PID 2>/dev/null; then break; fi
		sleep 5
	done
	if ! connected && kill -0 $$DRIVE_PID 2>/dev/null; then
		echo "Error: the app did not come up in the Simulator within 5 minutes." >&2
		echo "  Fix: see $$log for the last step it reached, then reboot the Simulator and retry." >&2
		kill $$DRIVE_PID
		exit 1
	fi
	wait $$DRIVE_PID

.PHONY: test/integration/photos-scale/ios
test/integration/photos-scale/ios: ## Build and run the 10k-photo scroll integration test on a booted iOS Simulator with frame timings
	$(MAKE) test/integration/photos-scale/ios/build
	$(MAKE) test/integration/photos-scale/ios/run

# Packages test/mutation/backend mutates: pure business logic with fast tests (#2855).
# Run one with MUTATION_PACKAGES=./pkg/util/authutil (a trailing /... is accepted).
MUTATION_PACKAGES ?= ./pkg/util/authutil ./pkg/util/accessutil ./internal/admin \
	./pkg/util/ratelimitutil

# gremlins copies the whole module into a work directory per worker, so a run can
# take tens of GB under $$TMPDIR; point TMPDIR at a disk-backed directory if /tmp is
# a small tmpfs. Local and on demand only: not in CI, no threshold.
.PHONY: test/mutation/backend
test/mutation/backend: internal/server/public/stub.txt ## Mutation-test MUTATION_PACKAGES with gremlins (local only; tested on Linux)
	# gremlins times each mutant against its first coverage run. A cached `go test`
	# makes that run near-instant, and every mutant then reports TIMED OUT.
	export GOFLAGS="$${GOFLAGS:+$$GOFLAGS }-count=1"
	for pkg in $(MUTATION_PACKAGES); do
		echo "gremlins: $${pkg%/...}"
		gremlins unleash "$${pkg%/...}"
	done

.PHONY: coverage
coverage: test/unit/backend ## Run backend tests and print coverage percentage
	$(GO) tool cover \
		-func=coverage.out.ignored | tail -1

.PHONY: tidy
tidy: tidy/flutter tidy/go ## Tidy dependencies

.PHONY: tidy/flutter
tidy/flutter: ## Tidy Flutter dependencies
	# The repo is a Dart pub workspace: one resolution at the root covers the
	# app, every package under packages/, and every example app.
	flutter pub get
ifeq ($(UNAME_S),Darwin)
	(cd ios && pod install)
	(cd macos && pod install)
endif

.PHONY: tidy/go
tidy/go: ## Tidy go mod
	$(GO) mod tidy
	$(GO) -C $(TAILNET_FLUTTER_MOD) mod tidy

.PHONY: upgrade
upgrade: upgrade/flutter upgrade/go ## Upgrade dependencies

.PHONY: upgrade/flutter
upgrade/flutter: ## Upgrade Flutter dependencies
	flutter pub upgrade
	$(MAKE) upgrade/sodium-js
	$(MAKE) tidy/flutter
	$(MAKE) generate/frontend

# web/sodium.js is libsodium for the web build, the sumo variant because chat's
# Argon2id is sumo-only there (#2416). It has to match the resolved `sodium`
# package, so it moves whenever that does. web/index.html loads it by hand:
# the tool's own edit reformats the whole file.
.PHONY: upgrade/sodium-js
upgrade/sodium-js: ## Download the sodium.js matching the sodium package into web/
	dart run sodium:update_web --sumo --no-edit-index

.PHONY: upgrade/go
upgrade/go: generate/backend ## Upgrade dependencies (go)
	$(GO) get -u ./...
	$(MAKE) tidy/go

# Air's rebuild uses the make running this recipe, not the `make` in .air.toml, which on
# macOS is 3.81.
.PHONY: watch/backend
watch/backend: check/db build/backend ## Watch backend for changes, plain HTTP on :8080 (insecure)
	$(SUDO) env $(DB_ENV) QUARK_INSECURE=true $(AIR) -build.cmd "$(MAKE_COMMAND) build/backend"

.PHONY: watch/backend/secure
watch/backend/secure: check/db build/backend ## Watch backend for changes, HTTPS on :443 (self-signed)
	$(SUDO) env $(DB_ENV) $(AIR) -build.cmd "$(MAKE_COMMAND) build/backend"

.PHONY: watch/frontend
watch/frontend: generate/frontend ## Watch frontend on web
	echo "Defaulting to web since it supports hot reload..."
	flutter run -d chrome $(FLUTTER_RUN_DEFINES)

##@ Code quality

.PHONY: check
check: check/backend check/frontend check/ci-image check/spelling ## Check code

# The pre-commit hook runs this and stops. CI runs the pieces of `check`
# above; this one only looks at what is staged. GIT_INDEX_FILE is unexported
# at the top of this file so a hook's git environment does not confuse
# Flutter. `git commit -- paths` points that variable at a temporary index,
# so pass it back through or the hook checks the wrong files.
.PHONY: check/fast
check/fast: node_modules ## Check staged files (gofmt, dart format, cspell)
	index='$(subst ','\'',$(GIT_INDEX_FILE))'
	if [[ -n "$$index" ]]; then
		GIT_INDEX_FILE="$$index" ./scripts/check-fast.bash
	else
		./scripts/check-fast.bash
	fi

.PHONY: test/check/fast
test/check/fast: node_modules ## Prove check/fast reads the index and names the fix
	./scripts/check-fast-test.bash

.PHONY: check/backend
check/backend: generate/backend check/format/go check/lint/go check/lint/sqlc check/migrations check/backend/race-shards test/chaos/powercut/image ## Check backend code

.PHONY: check/frontend
check/frontend: check/format/flutter check/lint/flutter check/frontend/test-shards check/frontend/android/foss ## Check frontend code

.PHONY: check/ci-image
check/ci-image: ## Check CI image Ubuntu release matches linux/AppImageBuilder.yml
	./scripts/check-ci-image-ubuntu.bash

.PHONY: check/headscale-recipe
check/headscale-recipe: check/docker/compose ## Check the self-hosted connection server in deploy/headscale (starts it in Docker)
	./scripts/check-headscale-recipe.bash

.PHONY: check/spelling
check/spelling: node_modules ## Check spelling in code and docs
	npm run check:spelling

# The npm scripts run binaries from node_modules/.bin, which a fresh checkout
# does not have — CI installs them in its setup-node step, so only local runs
# hit the bare `cspell: command not found`. Depending on the directory installs
# it on demand and reinstalls whenever the lockfile moves; touch keeps make from
# repeating the install on every target that needs it.
node_modules: package-lock.json
	npm ci
	@touch node_modules

.PHONY: check/go
check/go: check/format/go check/lint/go ## Check Go code

.PHONY: check/sqlc
check/sqlc: check/lint/sqlc ## Check sqlc

.PHONY: check/format
check/format: check/format/flutter check/format/go ## Check code formatting

.PHONY: check/format/flutter
check/format/flutter: ## Check Flutter/Dart code formatting
	dart format --set-exit-if-changed .

.PHONY: check/format/go
check/format/go: ## Check Go code formatting
	if [[ -n $$($(GO) fmt ./...) ]]; then
		exit 1
	fi
	if [[ -n $$($(GO) -C $(TAILNET_FLUTTER_MOD) fmt ./...) ]]; then
		exit 1
	fi

.PHONY: check/lint
check/lint: check/lint/flutter check/lint/go check/lint/sqlc ## Check code quality

.PHONY: check/lint/flutter
check/lint/flutter: generate/frontend/icons generate/frontend/sbom ## Lint Flutter/Dart code
	flutter analyze

.PHONY: check/lint/go
check/lint/go: internal/server/public/stub.txt ## Check Go code
	if ! command -v golangci-lint >/dev/null 2>&1; then
		echo "golangci-lint is not installed. Run 'make setup/gotools' first."
		exit 1
	fi
	# Lint the module's own packages, not whatever a build left under build/.
	# `flutter build ios` checks Swift packages out to build/ios/SourcePackages,
	# and one of them ships a SWIG package there; ./... would load it, and
	# loading runs swig, which fails before .golangci.yml's path exclusions apply.
	golangci-lint run $$(go list -f '{{.Dir}}' ./... | grep -v '^$(CURDIR)/build/')
	( cd $(TAILNET_FLUTTER_MOD) && golangci-lint run $$(go list -f '{{.Dir}}' ./...) )

# Targeted PostgreSQL database/server test subset for quick local runs.
# -count=1 because the database is not an input go's test cache can see.
POSTGRES_TEST_PACKAGES := ./internal/db/... ./internal/server ./pkg/util/sqlutil ./pkg/util/searchutil ./pkg/backup \
	./pkg/util/authutil ./internal/chat ./internal/music ./internal/photos ./internal/vault
.PHONY: test/db/postgres
test/db/postgres: check/db internal/server/public/stub.txt setup/raw-samples ## Check the database layer and a first run of the server on PostgreSQL (start it with make serve/postgres)
	QUARK_DATABASE_URL='$(call POSTGRES_URL,127.0.0.1,$(POSTGRES_PORT))' \
		$(GO) test -count=1 $(POSTGRES_TEST_PACKAGES)

MIGRATION_BASE_REF ?= origin/main

.PHONY: check/migrations
check/migrations: ## Check migration numbers, transactions, and backward compatibility (MIGRATION_BASE_REF=origin/main)
	./scripts/check-migration-numbers.bash "$(MIGRATION_BASE_REF)"
	./scripts/check-migration-transactions.bash
	./scripts/check-migration-compatibility.bash "$(MIGRATION_BASE_REF)"

# Not part of `make check`: it builds two binaries. CI runs it in check-backend.
.PHONY: check/log-upload
check/log-upload: ## Check release builds compile out diagnostic log upload (#3786)
	./scripts/check-log-upload.bash

# The footer Claude Code appends to a pull request it opens, without its leading
# emoji so a line matches with or without it.
ATTRIBUTION_FOOTER := Generated with [Claude Code](https://claude.com/claude-code)

# Not part of `make check`: it needs a pull request number and the network. CI
# runs it in check-misc. The pull request is read fresh through gh rather than
# from the workflow's event payload, which a re-run would reuse unchanged.
.PHONY: check/attribution
check/attribution: ## Check a pull request carries no Claude Code attribution footer (PR=number)
	if [[ -z "$(PR)" ]]; then
		echo "Usage: make check/attribution PR=<pull request number>"
		exit 1
	fi
	if ! command -v gh >/dev/null 2>&1; then
		echo "gh is not installed. Install the GitHub CLI (https://cli.github.com), then run 'gh auth login'."
		exit 1
	fi
	# One line per line of the title, the description and each commit message,
	# labeled with where it came from, so a match says what to edit.
	if ! lines="$$(gh pr view "$(PR)" --json title,body,commits --jq '"title: " + .title, (.body | split("\n")[] | "description: " + .), (.commits[] | "commit \(.oid[0:8]): " + (.messageHeadline, (.messageBody | split("\n")[])))')"; then
		echo "Could not read pull request #$(PR). Check the number, and run 'gh auth login' (in CI, set GH_TOKEN)."
		exit 1
	fi
	if hits="$$(printf '%s\n' "$$lines" | tr -d '\r' | grep -F -- '$(ATTRIBUTION_FOOTER)')"; then
		echo "Pull request #$(PR) carries the Claude Code attribution footer:"
		echo ""
		printf '%s\n' "$$hits" | sed 's/^/  /'
		echo ""
		echo "Remove it: edit the pull request title or description, or amend the commit and push. Then re-run this check."
		exit 1
	fi

.PHONY: check/vuln
check/vuln: check/vuln/backend ## Check for known CVEs

.PHONY: check/vuln/backend
check/vuln/backend: ## Check Go module for known CVEs (govulncheck)
	govulncheck ./...
	( cd $(TAILNET_FLUTTER_MOD) && govulncheck ./... )

.PHONY: check/lint/sqlc
check/lint/sqlc: ## Check the queries compile for PostgreSQL
	sqlc vet

.PHONY: fix
fix: fix/flutter fix/go ## Fix code issues

.PHONY: fix/flutter
fix/flutter: format/flutter ## Fix Flutter code issues

.PHONY: fix/go
fix/go: tidy/go format/go ## Fix Go code issues

.PHONY: format
format: format/flutter format/go ## Format code

.PHONY: format/flutter
format/flutter: ## Format Flutter/Dart code
	dart format .

.PHONY: format/go
format/go: ## Format Go code
	gofmt -s -w .

##@ Release

.PHONY: release/yank
release/yank: ## Yank a release: remove from Spaces + Azure + mark GitHub release pre-release (VERSION=v0.X.Y)
	if [ -z "$(VERSION)" ]; then echo "Error: VERSION is required. Usage: make release/yank VERSION=v0.X.Y"; exit 1; fi
	echo "Yanking $(VERSION) from DigitalOcean Spaces..."
	AWS_ACCESS_KEY_ID="$${SPACES_ACCESS_KEY_ID:-$$AWS_ACCESS_KEY_ID}" \
	AWS_SECRET_ACCESS_KEY="$${SPACES_SECRET_ACCESS_KEY:-$$AWS_SECRET_ACCESS_KEY}" \
	AWS_REQUEST_CHECKSUM_CALCULATION=when_required \
	AWS_RESPONSE_CHECKSUM_VALIDATION=when_required \
	aws s3 rm "s3://autobutler-quark-releases/quark/$(VERSION)/" \
		--endpoint-url https://nyc3.digitaloceanspaces.com \
		--region nyc3 \
		--recursive
	echo "Yanking $(VERSION) from Azure Blob Storage (bridge mirror)..."
	az storage blob delete-batch \
		--account-name quarkrelease \
		--source releases \
		--pattern "quark/$(VERSION)/*"
	echo "Marking $(VERSION) as pre-release on GitHub..."
	gh release edit $(VERSION) --prerelease --repo autobutler-org/quark
	echo "✅ $(VERSION) yanked. Ship a patch release ASAP."

##@ Helpers

.PHONY: cloc
cloc: ## Count lines of code
	if command -v cloc >/dev/null 2>&1; then \
		cloc \
			--vcs=git \
			--md \
			--report-file=cloc-report.md \
			--exclude-lang=Markdown \
			--fullpath \
			--not-match-f='(internal/db/.*\.sql\.go|internal/db/querier_postgres\.go|internal/server/public/|\.g\.dart)$$'; \
	else \
		echo "Error: cloc is not installed."; \
		exit 1; \
	fi

.PHONY: version
version: ## Print version
	$(GO) run $(GO_LDFLAGS) $(ENTRYPOINT) version

.PHONY: help
help: ## Displays help info
	@awk 'BEGIN {FS = ":.*##"; printf "\nUsage:\n  make \033[36m\033[0m\n"} /^[a-zA-Z0-9_\/.-]+:.*?##/ { printf "  \033[36m%-36s\033[0m %s\n", $$1, $$2 } /^##@/ { printf "\n\033[1m%s\033[0m\n", substr($$0, 5) } ' $(MAKEFILE_LIST)

