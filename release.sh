#!/usr/bin/env bash
# Build unipi-vpn-<version>.tar.gz from the tracked files.
set -euo pipefail
cd "$(dirname "$0")"
v="$(cat VERSION)"
git archive --format=tar.gz --prefix="unipi-vpn-$v/" -o "unipi-vpn-$v.tar.gz" HEAD
echo "built unipi-vpn-$v.tar.gz"
