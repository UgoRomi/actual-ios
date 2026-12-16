#!/bin/sh
# Xcode Cloud post-clone step: prepares what scripts/xcode-build-engine.sh needs.
# The runner has neither Node nor an Actual checkout, so install Node, clone
# Actual at the pinned revision next to this repository, and install only the
# packages the engine bundle uses.
set -eu

repository="${CI_PRIMARY_REPOSITORY_PATH}"
actual="${CI_WORKSPACE_PATH}/actual"
tools="${CI_WORKSPACE_PATH}/engine-tools"

commit="$(plutil -extract commit raw "${repository}/Engine/upstream.json")"
git init -q "${actual}"
git -C "${actual}" remote add origin https://github.com/actualbudget/actual.git
git -C "${actual}" fetch -q --depth 1 origin "${commit}"
git -C "${actual}" checkout -q FETCH_HEAD

# Use Actual's Node version without depending on Homebrew's bottle cache.
version="$(cat "${actual}/.nvmrc")"
case "$(uname -m)" in
  arm64) arch=arm64 ;;
  x86_64) arch=x64 ;;
  *) echo "Unsupported Node architecture: $(uname -m)" >&2; exit 1 ;;
esac
dist="https://nodejs.org/dist/${version}"
archive="node-${version}-darwin-${arch}.tar.gz"
mkdir -p "${tools}"
cd "${tools}"
curl -fsSL --retry 3 "${dist}/${archive}" -o "${archive}"
curl -fsSL --retry 3 "${dist}/SHASUMS256.txt" -o SHASUMS256.txt
awk -v file="${archive}" '$2 == file' SHASUMS256.txt | shasum -a 256 -c -
tar -xzf "${archive}"
bin="${tools}/${archive%.tar.gz}/bin"
export PATH="${bin}:${PATH}"
node="${bin}/node"
npm="${bin}/npm"

# loot-core's dependencies and peggy; the full monorepo install is ~5x larger.
cd "${actual}"
"${node}" "$(sed -n 's/^yarnPath: //p' .yarnrc.yml)" workspaces focus \
  @actual-app/core @actual-app/vite-plugin-peggy

# Actual gets esbuild only through Storybook, so install the version its
# lockfile resolves and expose it through NODE_PATH.
esbuild="$("${node}" -e '
const lock = require("fs").readFileSync("yarn.lock", "utf8");
const versions = [...lock.matchAll(/^"esbuild@npm:[^\n]*\n  version: (\S+)/gm)].map((m) => m[1]);
console.log(versions.sort((a, b) => a.localeCompare(b, undefined, { numeric: true })).pop());
')"
"${npm}" install --no-save --no-package-lock --prefix "${tools}" "esbuild@${esbuild}"

cat > "${repository}/.xcode.env.local" <<EOF
export NODE_BINARY="${node}"
export ACTUAL_SOURCE="${actual}"
export NODE_PATH="${tools}/node_modules"
EOF
