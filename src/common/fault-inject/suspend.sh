#!/usr/bin/env bash
set -uo pipefail

retag_finished() {
    local -a status
    read -r -a status <<< "$(dmsetup status fi_int)"
    [ "${#status[@]}" -eq 5 ] || { [ "${#status[@]}" -eq 6 ] && [ "${status[4]}" = "${status[5]}" ]; }
}

case "$1" in
    suspend)
        [ ! -b /dev/mapper/fi_crypt ] || dmsetup suspend fi_crypt
        dmsetup suspend fi_int
        ;;
    resume)
        dmsetup resume fi_int
        for _ in $(seq 1 3600); do
            retag_finished && break
            sleep 0.5
        done
        [ ! -b /dev/mapper/fi_crypt ] || dmsetup resume fi_crypt
        ;;
esac
