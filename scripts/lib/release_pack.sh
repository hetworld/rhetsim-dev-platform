#!/usr/bin/env bash
# Shared helpers for deterministic release packaging.
#
# A package tree is normalized (directories 0755, executables 0755, other
# files 0644, every mtime pinned to the release epoch) and archived with
# sorted member names, zeroed owner/group and a gzip header without a
# timestamp. Two runs on the same host with the same SOURCE_DATE_EPOCH then
# produce byte-identical archives.

release_epoch() {
    local root="${1:-}" epoch=""
    if [ -n "${SOURCE_DATE_EPOCH:-}" ]; then
        printf '%s\n' "$SOURCE_DATE_EPOCH"
        return 0
    fi
    if [ -n "$root" ] && git -C "$root" rev-parse --git-dir >/dev/null 2>&1; then
        epoch="$(git -C "$root" show -s --format=%ct HEAD 2>/dev/null || true)"
        if [ -n "$epoch" ]; then
            printf '%s\n' "$epoch"
            return 0
        fi
    fi
    date +%s
}

release_timestamp() {
    python3 - "$1" <<'PY'
import datetime
import sys

print(datetime.datetime.fromtimestamp(int(sys.argv[1]), datetime.timezone.utc).isoformat())
PY
}

release_normalize_tree() {
    local root="$1" epoch="$2"
    find "$root" -type d -exec chmod 0755 {} +
    find "$root" -type f -perm /111 -exec chmod 0755 {} +
    find "$root" -type f ! -perm /111 -exec chmod 0644 {} +
    find "$root" -exec touch -h -d "@$epoch" {} +
}

release_make_tar() {
    local parent="$1" name="$2" epoch="$3" archive="$4" mtime
    (
        cd "$parent"
        LC_ALL=C tar --sort=name --mtime="@$epoch" \
            --owner=0 --group=0 --numeric-owner --format=gnu \
            -cf - "$name" | gzip -9 -n > "$archive.tmp"
    )
    mv "$archive.tmp" "$archive"
    mtime="$(od -An -tu4 -j4 -N4 "$archive" | tr -d ' ')"
    [ "$mtime" = "0" ] || {
        echo "gzip header MTIME is $mtime, expected 0" >&2
        return 1
    }
}

release_write_sha256() {
    local archive="$1"
    (
        cd "$(dirname "$archive")"
        sha256sum "$(basename "$archive")" > "$(basename "$archive").sha256"
    )
}
