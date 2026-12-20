#!/bin/sh
# Local conformance run (Linux, the toolchain in ~/.local/swift): translate, build, compare. Usage: local.sh [workdir]
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
W=${1:-${TMPDIR:-/tmp}/js2swift-conformance}
export SWIFTC=${SWIFTC:-$HOME/.local/swift/swift-6.1.2-RELEASE-ubuntu24.04/usr/bin/swiftc}
rm -rf "${W:?}/conf"; mkdir -p "$W"; cd "$W"; rm -f conf-build.txt conf-bin
node "$HERE/run.js" translate conf
node "$HERE/run.js" build conf
node "$HERE/run.js" compare ./conf-bin conf
