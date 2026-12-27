#!/usr/bin/env bash
# cspell:ignore rawfile rtrimstr netrc modcacherw
# Times the downloads Quark's jobs make, from the public registries and through Larder.
# Every timed run starts with an empty cache, and the sources take turns.
set -euo pipefail

host=larder.autobutler.org
work="$(mktemp -d)"
token="$(jq -n --rawfile token /var/run/larder/token '{token: ($token | rtrimstr("\n"))}' |
	curl -fsS -H 'Content-Type: application/json' -d @- "https://${host}/auth/oidc" | jq -er .token)"
echo "::add-mask::${token}"
echo "machine ${host} login errand password ${token}" >> ~/.netrc
chmod 600 ~/.netrc
npm config set --location=user "//${host}/npm/:_authToken" "${token}"
docker login "${host}" -u errand --password-stdin <<< "${token}" > /dev/null 2>&1
export LARDER_TOKEN="${token}"
dart pub token add "https://${host}/pub" --env-var LARDER_TOKEN > /dev/null
cp pubspec.lock "${work}/pubspec.lock"

# timed WHAT SOURCE COMMAND...
timed() {
	local what="$1" from="$2" start end
	shift 2
	start="${EPOCHREALTIME}"
	if ! "$@" > "${work}/log" 2>&1; then
		printf 'FAILED\t%s\t%s\n' "${what}" "${from}"
		tail -n 25 "${work}/log"
		return 0
	fi
	end="${EPOCHREALTIME}"
	awk -v w="${what}" -v f="${from}" -v s="${start}" -v e="${end}" \
		'BEGIN { printf "RESULT\t%s\t%s\t%.1f\n", w, f, e - s }'
}

# Removing the last run's files is not part of the time.
fresh() {
	chmod -R u+w "${work}/$1" 2> /dev/null || true
	rm -rf "${work:?}/$1"
	mkdir -p "${work}/$1"
}

npm_ci() { npm ci --cache "${work}/npm" --registry "$1" "${@:2}"; }
go_mod() { GOMODCACHE="${work}/go" GOFLAGS=-modcacherw GOPROXY="$1" go mod download; }
pub_get() { PUB_CACHE="${work}/pub" PUB_HOSTED_URL="$1" flutter pub get --enforce-lockfile; }

npm_from() {
	fresh npm; rm -rf node_modules
	timed "npm ci" "$1" npm_ci "$2"
}
go_from() {
	fresh go
	timed "go mod download" "$1" go_mod "$2"
}
pub_from() {
	fresh pub; rm -rf .dart_tool
	cp "${work}/pubspec.lock" pubspec.lock
	sed -i "s|\"https://pub.dev\"|\"$2\"|" pubspec.lock
	timed "flutter pub get" "$1" pub_get "$2"
}
image_from() {
	docker image prune -af > /dev/null
	timed "docker pull postgres" "$1" docker pull "$2"
}

nproc; uname -r; grep -m1 'model name' /proc/cpuinfo
postgres="$(sed -n 's/^image=//p' <<< "image=${POSTGRES_IMAGE:-postgres:19}")"
flutter --version > /dev/null 2>&1

larder_label="larder, first time"
for _ in 1 2 3 4; do
	npm_from public https://registry.npmjs.org/
	npm_from "${larder_label}" "https://${host}/npm/"
	go_from public https://proxy.golang.org
	go_from "${larder_label}" "https://${host}/go"
	pub_from public https://pub.dev
	pub_from "${larder_label}" "https://${host}/pub"
	image_from public "${postgres}"
	image_from "${larder_label}" "${host}/docker.io/library/${postgres}"
	larder_label="larder"
done

# What is left when nothing is downloaded: unpacking and install scripts.
for _ in 1 2; do
	rm -rf node_modules
	timed "npm ci" "already on disk" npm_ci https://registry.npmjs.org/ --offline
	rm -rf node_modules
	timed "npm ci, no scripts" "already on disk" npm_ci https://registry.npmjs.org/ --offline --ignore-scripts
done
du -sm "${work}/npm" "${work}/go" "${work}/pub" node_modules
docker image ls
