#!/usr/bin/env bash
# cspell:words TARGETARCH nodearch dockerarch goarch runnerarch installdependencies patchelf GOBIN sdkmanager cmdline githubcli
# Shared install steps for the CI job images. The image files pass versions
# as build args, which become environment variables for these scripts.
#
# The image files run one or two of these per RUN, so each part is a layer of its own.
# A function that writes to a directory runner owns hands over what it wrote before it
# returns: a chown in a later layer stores every file a second time.

set -euo pipefail

case "${TARGETARCH}" in
amd64)
	goarch=amd64
	nodearch=x64
	dockerarch=x86_64
	runnerarch=x64
	;;
arm64)
	goarch=arm64
	nodearch=arm64
	dockerarch=aarch64
	runnerarch=arm64
	;;
*)
	echo "unsupported architecture ${TARGETARCH}" >&2
	exit 1
	;;
esac

# Every download retries a timeout or a 408, 429 or 5xx answer. Not --retry-all-errors: a
# transfer that broke off halfway would go into a piped tar twice.
curl() { command curl --retry 5 "$@"; }

install_packages() {
	apt-get update
	apt-get install -y --no-install-recommends "$@"
}

cleanup_packages() {
	rm -rf /var/lib/apt/lists/*
}

# Gives runner what is under $1 and is not its already. A plain chown -R would copy the
# files of earlier layers into this one.
own() {
	find "$1" ! -user runner -exec chown -h runner:runner {} +
}

# In the first layer, so later ones can hand files to it.
create_runner_user() {
	groupadd --gid 123 docker
	groupadd --gid 1001 runner
	useradd --create-home --uid 1001 --gid 1001 --groups docker,sudo --shell /bin/bash runner
	echo '%sudo ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/runner
	chmod 440 /etc/sudoers.d/runner
}

base_packages() {
	install_packages \
		build-essential \
		ca-certificates \
		curl \
		git \
		gnupg \
		jq \
		passwd \
		python3 \
		python3-venv \
		sudo \
		unzip \
		xz-utils \
		zip \
		zstd
	install_gh
	cleanup_packages
}

# jammy's own gh is 2.4.0, from 2022. GitHub's apt repository carries the current one.
install_gh() {
	curl -fsSL -o /usr/share/keyrings/githubcli-archive-keyring.gpg \
		https://cli.github.com/packages/githubcli-archive-keyring.gpg
	echo "deb [signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
		> /etc/apt/sources.list.d/github-cli.list
	install_packages gh
}

install_go() {
	curl -fsSL "https://go.dev/dl/go${GO_VERSION}.linux-${goarch}.tar.gz" | tar -C /usr/local -xz
}

install_node() {
	curl -fsSL "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-${nodearch}.tar.xz" \
		| tar -C /usr/local --strip-components=1 -xJ
}

install_docker() {
	curl -fsSL "https://download.docker.com/linux/static/stable/${dockerarch}/docker-${DOCKER_VERSION}.tgz" \
		| tar -xz -C /tmp
	install -m 755 /tmp/docker/docker /usr/bin/docker
	rm -rf /tmp/docker
}

install_flutter() {
	git clone --depth 1 --branch "${FLUTTER_VERSION}" https://github.com/flutter/flutter /opt/flutter
	git config --system --add safe.directory /opt/flutter
	/opt/flutter/bin/flutter --disable-analytics
	/opt/flutter/bin/flutter precache --linux
}

# The two Flutter functions are separate layers, so a runner downloads them side by side.
install_runner_flutter() {
	install_flutter
	own /opt/flutter
}

install_flutter_android() {
	if [ "${TARGETARCH}" != amd64 ]; then
		return
	fi
	/opt/flutter/bin/flutter precache --android
	own /opt/flutter
}

# Google publishes the Android build tools and NDK for x86_64 Linux only, so the
# SDK goes into the amd64 ci-full image. Gradle installs any SDK component the build asks for
# and the image lacks, so runner owns the SDK.
install_android_sdk() {
	if [ "${TARGETARCH}" != amd64 ]; then
		return
	fi
	install_packages openjdk-21-jdk-headless
	cleanup_packages
	curl -fsSL -o /tmp/cmdline-tools.zip \
		"https://dl.google.com/android/repository/commandlinetools-linux-${ANDROID_CMDLINE_TOOLS_VERSION}_latest.zip"
	mkdir -p "${ANDROID_HOME}/cmdline-tools"
	unzip -q /tmp/cmdline-tools.zip -d "${ANDROID_HOME}/cmdline-tools"
	mv "${ANDROID_HOME}/cmdline-tools/cmdline-tools" "${ANDROID_HOME}/cmdline-tools/latest"
	rm /tmp/cmdline-tools.zip
	local sdkmanager="${ANDROID_HOME}/cmdline-tools/latest/bin/sdkmanager"
	{ yes || true; } | "${sdkmanager}" --licenses >/dev/null
	"${sdkmanager}" --install \
		platform-tools \
		"platforms;android-${ANDROID_PLATFORM}" \
		"build-tools;${ANDROID_BUILD_TOOLS_VERSION}"
	own "${ANDROID_HOME}"
}

# The NDK is the version Flutter pins. It is a build arg, not read from /opt/flutter, so
# this layer survives a Flutter upgrade that keeps the NDK.
install_android_ndk() {
	if [ "${TARGETARCH}" != amd64 ]; then
		return
	fi
	"${ANDROID_HOME}/cmdline-tools/latest/bin/sdkmanager" --install "ndk;${ANDROID_NDK_VERSION}"
	own "${ANDROID_HOME}"
}

# Every image is a runner, and the runner's hooks log in to the registry with
# docker, so the client comes with the runner.
install_runner() {
	install_docker
	curl -fsSL -o /tmp/runner.tar.gz \
		"https://github.com/actions/runner/releases/download/v${RUNNER_VERSION}/actions-runner-linux-${runnerarch}-${RUNNER_VERSION}.tar.gz"
	tar -xzf /tmp/runner.tar.gz -C /home/runner
	rm /tmp/runner.tar.gz
	/home/runner/bin/installdependencies.sh
	cleanup_packages
	mkdir -p /home/runner/.pub-cache /home/runner/go /home/runner/.cache
	own /home/runner
	link_tools
}

# The setup actions look here before they download a tool. Links, so no tool is stored
# twice. Flutter has no arm64 release, so there the action wants a clone of its own.
link_tools() {
	link_tool "node/${NODE_VERSION}/${nodearch}" /usr/local
	if [ -x /usr/local/go/bin/go ]; then
		link_tool "go/${GO_VERSION}/${nodearch}" /usr/local/go
	fi
	if [ "${TARGETARCH}" = amd64 ] && [ -x /opt/flutter/bin/flutter ]; then
		link_tool "flutter/stable-${FLUTTER_VERSION}-x64/flutter" /opt/flutter
	fi
	own "${RUNNER_TOOL_CACHE}"
}

link_tool() {
	local link="${RUNNER_TOOL_CACHE}/$1"
	mkdir -p "$(dirname "${link}")"
	ln -s "$2" "${link}"
	touch "${link}.complete"
}

install_go_tools() {
	export GOBIN=/usr/local/bin
	export GOPATH=/tmp/gopath
	export GOCACHE=/tmp/gocache
	go install "github.com/golangci/golangci-lint/v2/cmd/golangci-lint@${GOLANGCI_LINT_VERSION}"
	go install "golang.org/x/vuln/cmd/govulncheck@${GOVULNCHECK_VERSION}"
	go install "github.com/sqlc-dev/sqlc/cmd/sqlc@${SQLC_VERSION}"
	go install "github.com/swaggo/swag/cmd/swag@${SWAG_VERSION}"
	rm -rf /tmp/gopath /tmp/gocache /root/.cache
}

# The release the production image has. jammy's own restic is 0.12.1.
install_restic() {
	export GOBIN=/usr/local/bin
	export GOPATH=/tmp/gopath
	export GOCACHE=/tmp/gocache
	go install "github.com/restic/restic/cmd/restic@${RESTIC_VERSION}"
}

# The voice room tests run it.
install_livekit() {
	curl -fsSL "https://github.com/livekit/livekit/releases/download/${LIVEKIT_VERSION}/livekit_${LIVEKIT_VERSION#v}_linux_${goarch}.tar.gz" |
		tar -xz -C /usr/local/bin livekit-server
}

install_yq() {
	curl -fsSL -o /usr/local/bin/yq \
		"https://github.com/mikefarah/yq/releases/download/${YQ_VERSION}/yq_linux_${goarch}"
	chmod +x /usr/local/bin/yq
}

# The backend tests run exiftool and zbarimg.
install_backend_packages() {
	install_packages libimage-exiftool-perl wrk zbar-tools
	cleanup_packages
}

# PostgreSQL's own apt repository: jammy's client is 14, and pg_dump rejects a newer server.
install_postgres_client() {
	curl -fsSL -o /usr/share/keyrings/postgresql.asc https://www.postgresql.org/media/keys/ACCC4CF8.asc
	echo "deb [signed-by=/usr/share/keyrings/postgresql.asc] https://apt.postgresql.org/pub/repos/apt $(. /etc/os-release; echo "${VERSION_CODENAME}")-pgdg main" \
		> /etc/apt/sources.list.d/pgdg.list
	install_packages "postgresql-client-${POSTGRES_CLIENT_VERSION}"
	cleanup_packages
}

install_desktop_packages() {
	local linux_packages
	mapfile -t linux_packages < /tmp/apt-packages.txt
	install_packages libglu1-mesa "${linux_packages[@]}"
	cleanup_packages
}

# The checks run as runner, as jobs do.
check_runner() {
	docker --version
	test -x /home/runner/run.sh
	# actions/cache cannot see caches a GitHub-hosted runner saved without it.
	command -v zstd
	test -w "${RUNNER_TOOL_CACHE}"
	check_tool "node/${NODE_VERSION}/${nodearch}" bin/node
}

check_tool() {
	test -e "${RUNNER_TOOL_CACHE}/$1.complete"
	"${RUNNER_TOOL_CACHE}/$1/$2" "${3:---version}"
}

check_go() {
	command -v go
	go version
	check_tool "go/${GO_VERSION}/${nodearch}" bin/go version
}

check_backend() {
	check_go
	# A job runs `go install` as runner, so it has to go to runner's own directory.
	test -z "${GOBIN:-}"
	command -v golangci-lint
	golangci-lint version
	command -v govulncheck
	govulncheck -version
	command -v node
	node --version
	command -v sqlc
	sqlc version
	command -v swag
	swag --version
	command -v wrk
	command -v exiftool
	exiftool -ver
	pg_dump --version | grep -F "(PostgreSQL) ${POSTGRES_CLIENT_VERSION}"
	pg_restore --version
	psql --version
	command -v restic
	restic version
	livekit-server --version
	command -v zbarimg
	zbarimg --version
}

check_frontend() {
	check_go
	command -v cmake
	cmake --version
	command -v flutter
	flutter --version
	test -z "$(find /opt/flutter ! -user runner -print -quit)"
	if [ "${TARGETARCH}" = amd64 ]; then
		check_tool "flutter/stable-${FLUTTER_VERSION}-x64/flutter" bin/flutter
	fi
	command -v node
	node --version
	command -v patchelf
	patchelf --version
	command -v yq
	yq --version
}

check_android() {
	if [ "${TARGETARCH}" != amd64 ]; then
		return
	fi
	java -version
	test -f "${ANDROID_HOME}/platforms/android-${ANDROID_PLATFORM}/android.jar"
	test -d "${ANDROID_HOME}/ndk/${ANDROID_NDK_VERSION}"
	test -d /opt/flutter/bin/cache/artifacts/engine/android-arm64-release
	test -z "$(find "${ANDROID_HOME}" ! -user runner -print -quit)"
}
