#!/usr/bin/env bash
# Build unipi-vpn-<version>.tar.gz (+ .sha256) from the tracked files, after checks.
# Usage: ./release.sh [--tag]   (--tag also creates the git tag v<version>)
set -euo pipefail
cd "$(dirname "$0")"
v="$(cat VERSION)"
[ -z "$(git status --porcelain)" ] || { echo "error: working tree not clean" >&2; exit 1; }
grep -q "^## $v\b" CHANGELOG.md || { echo "error: CHANGELOG.md has no entry for $v" >&2; exit 1; }
python3 -m py_compile unipi-vpn
python3 -m unittest discover -s tests
git archive --format=tar.gz --prefix="unipi-vpn-$v/" -o "unipi-vpn-$v.tar.gz" HEAD
sha256sum "unipi-vpn-$v.tar.gz" > "unipi-vpn-$v.tar.gz.sha256"
echo "built unipi-vpn-$v.tar.gz (+ .sha256)"
[ "${1:-}" != --tag ] || { git tag -a "v$v" -m "unipi-vpn $v"; echo "tagged v$v"; }
