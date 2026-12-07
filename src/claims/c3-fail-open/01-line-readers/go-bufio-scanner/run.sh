#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
command -v go >/dev/null || { echo "needs the Go toolchain (https://go.dev/dl/)"; exit 0; }
go run scanner.go
