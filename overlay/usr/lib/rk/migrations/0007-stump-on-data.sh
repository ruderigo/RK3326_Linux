#!/bin/bash
# Migration 0007: the Stump's folders live on /data even when it is set up later.
#
# 0001 moves the Stump's folders to /data only if they exist when it runs (a
# card's first boot). A Stump set up on a later boot makes them on the system
# partition instead, and a reflash wipes them. This pre-creates and links them
# onto /data — like 0002 does for FireFly's identity — so wherever and whenever
# the Stump is set up it writes onto /data, and a reflash keeps it.
#
# Idempotent. The copy already on /data wins; a home copy made in between is
# kept beside it (set aside), never deleted.
set -u

ARK="${RK_ARK:-/home/ark}"
DATA="${RK_DATA:-/data/ark}"
ROMS="${RK_ROMS:-/roms}"

[ -d "$DATA" ] || { mkdir -p "$DATA"; chown ark:ark "$DATA" 2>/dev/null || true; }

link_onto_data() {      # $1 = home path, $2 = /data path
    local src="$1" dst="$2"
    [ -L "$src" ] && return 0                 # already a link: done on a past run
    if [ -e "$dst" ]; then
        if [ -e "$src" ] && [ -n "$(ls -A "$src" 2>/dev/null)" ]; then
            local aside="$dst.set-aside-$(date +%Y%m%d)"
            [ -e "$aside" ] && aside="$aside-$$"
            mv "$src" "$aside" && chown -R ark:ark "$aside" 2>/dev/null || true
            echo "rk-migrate 0007: $src held data; it is kept in $aside"
        fi
        [ -e "$src" ] && rm -rf "$src"
    elif [ -e "$src" ]; then
        mv "$src" "$dst"
    else
        mkdir -p "$dst"                        # not set up yet: born on /data
    fi
    mkdir -p "$(dirname "$src")"
    ln -s "$dst" "$src"
    chown -h ark:ark "$src" 2>/dev/null || true
    chown -R ark:ark "$dst" 2>/dev/null || true
    echo "rk-migrate 0007: $src -> $dst"
}

for name in Stump stump_r36max R36MAX-Stump; do
    link_onto_data "$ARK/$name" "$DATA/$name"
done
link_onto_data "$ROMS/ports/stump_r36max" "$DATA/roms-stump_r36max"
exit 0
