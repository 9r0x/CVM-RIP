#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/common.sh"

VERSION="${KERNEL_BASE_TAG#v}"
MAJOR="${VERSION%%.*}"
MINOR="$(echo "$VERSION" | cut -d. -f2)"
if (( MAJOR >= 6 )); then DIR="v${MAJOR}.x"; else DIR="v${MAJOR}.${MINOR}.x"; fi
TARBALL="${TARBALL:-${BUILD_DIR}/dl/linux-${VERSION}.tar.xz}"
URL="${KERNEL_URL:-https://cdn.kernel.org/pub/linux/kernel/${DIR}/linux-${VERSION}.tar.xz}"

fetch_tree() {
    local dir="$1"; shift
    local name; name="$(basename "$(dirname "$dir")")"
    local series=("$@")
    if [[ -f "$dir/Makefile" ]]; then info "${name}: kernel tree already present"; return 0; fi
    [[ ${#series[@]} -gt 0 ]] || die "no patches in $(dirname "$dir")"
    mkdir -p "$dir" "$(dirname "$TARBALL")"
    if [[ ! -f "$TARBALL" ]]; then
        require_cmd wget
        info "downloading ${URL}"
        wget -q --show-progress -O "${TARBALL}.part" "$URL"
        mv "${TARBALL}.part" "$TARBALL"
    fi
    info "${name}: extracting linux-${VERSION}"
    tar -C "$dir" -xJf "$TARBALL" --strip-components=1
    (
        cd "$dir"
        export GIT_AUTHOR_NAME=rip GIT_AUTHOR_EMAIL=rip@localhost GIT_COMMITTER_NAME=rip GIT_COMMITTER_EMAIL=rip@localhost
        git init -q
        git add -A
        git commit -q -m "Linux ${VERSION}"
        git tag "${KERNEL_BASE_TAG}"
        info "${name}: applying ${#series[@]} patch(es) with git am"
        git am "${series[@]}" || die "git am failed in ${dir}: fix the series and re-run after deleting ${dir}"
    )
    info "${name}: ready at $(git -C "$dir" log -1 --oneline)"
}

case "${1:-all}" in
    host)  fetch_tree "$HOST_KERNEL_DIR"  "$PROJECT_ROOT/host-kernel"/*.patch ;;
    guest) fetch_tree "$GUEST_KERNEL_DIR" "$PROJECT_ROOT/guest-kernel"/*.patch ;;
    all)   fetch_tree "$HOST_KERNEL_DIR"  "$PROJECT_ROOT/host-kernel"/*.patch
           fetch_tree "$GUEST_KERNEL_DIR" "$PROJECT_ROOT/guest-kernel"/*.patch ;;
    *) echo "usage: $0 {host|guest|all}" >&2; exit 1 ;;
esac
