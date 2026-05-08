#!/bin/bash
# Legacy backup tool using getopts
# This script needs to be migrated to Python

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="${SCRIPT_DIR}/backup.conf"
EXCLUDE_FILE="${SCRIPT_DIR}/excludes.conf"
VERBOSE=0
QUIET=0
LOG_FILE=""

usage() {
    echo "Usage: backup.sh [global-options] <command> [command-options] [args...]"
    echo ""
    echo "Commands:"
    echo "  create    Create a backup archive"
    echo "  restore   Restore from a backup archive"
    echo "  list      List available backups"
    echo "  verify    Verify backup integrity"
    echo ""
    echo "Global options:"
    echo "  -v, --verbose     Enable verbose output"
    echo "  -q, --quiet       Suppress output (mutually exclusive with -v)"
    echo "  --log-file FILE   Write logs to file"
    echo "  --config FILE     Use alternate config file"
    exit 2
}

log() {
    if [ "$QUIET" -eq 0 ]; then
        echo "$@"
    fi
    if [ -n "$LOG_FILE" ]; then
        echo "$@" >> "$LOG_FILE"
    fi
}

vlog() {
    if [ "$VERBOSE" -eq 1 ]; then
        log "[VERBOSE] $@"
    fi
}

parse_size() {
    local size_str="$1"
    local num="${size_str%[KMGkmg]}"
    local suffix="${size_str: -1}"

    case "$suffix" in
        K|k) echo $((num * 1024)) ;;
        M|m) echo $((num * 1024 * 1024)) ;;
        G|g) echo $((num * 1024 * 1024 * 1024)) ;;
        [0-9]) echo "$size_str" ;;
        *) echo "Error: invalid size format '$size_str'" >&2; exit 2 ;;
    esac
}

# Parse global options
while [[ $# -gt 0 ]]; do
    case "$1" in
        -v|--verbose) VERBOSE=1; shift ;;
        -q|--quiet) QUIET=1; shift ;;
        --log-file) LOG_FILE="$2"; shift 2 ;;
        --config) CONFIG_FILE="$2"; shift 2 ;;
        -*) break ;;
        *) break ;;
    esac
done

if [ "$VERBOSE" -eq 1 ] && [ "$QUIET" -eq 1 ]; then
    echo "Error: --verbose and --quiet are mutually exclusive" >&2
    exit 2
fi

# Load config
if [ -f "$CONFIG_FILE" ]; then
    vlog "Loading config from $CONFIG_FILE"
fi

COMMAND="${1:-}"
shift 2>/dev/null || true

case "$COMMAND" in
    create)
        COMPRESS="gzip"
        INCREMENTAL=0
        DRY_RUN=0
        MANIFEST=""
        MAX_SIZE=""

        while [[ $# -gt 0 ]]; do
            case "$1" in
                -c|--compress) COMPRESS="$2"; shift 2 ;;
                -e|--exclude-from) EXCLUDE_FILE="$2"; shift 2 ;;
                -i|--incremental) INCREMENTAL=1; shift ;;
                -m|--manifest) MANIFEST="$2"; shift 2 ;;
                -n|--dry-run) DRY_RUN=1; shift ;;
                --max-size) MAX_SIZE="$(parse_size "$2")"; shift 2 ;;
                *) break ;;
            esac
        done

        SOURCE_DIR="${1:-}"
        DEST_DIR="${2:-}"

        if [ -z "$SOURCE_DIR" ] || [ -z "$DEST_DIR" ]; then
            echo "Error: create requires <source_dir> <dest_dir>" >&2
            exit 2
        fi

        log "Creating backup of $SOURCE_DIR to $DEST_DIR (compress: $COMPRESS)"

        if [ "$DRY_RUN" -eq 1 ]; then
            log "[DRY-RUN] Would backup $SOURCE_DIR"
            find "$SOURCE_DIR" -type f | while read f; do
                log "  $f"
            done
            exit 0
        fi

        mkdir -p "$DEST_DIR"
        TIMESTAMP=$(date +%Y%m%d_%H%M%S)

        case "$COMPRESS" in
            none) tar cf "$DEST_DIR/backup_${TIMESTAMP}.tar" -C "$SOURCE_DIR" . ;;
            gzip) tar czf "$DEST_DIR/backup_${TIMESTAMP}.tar.gz" -C "$SOURCE_DIR" . ;;
            bz2)  tar cjf "$DEST_DIR/backup_${TIMESTAMP}.tar.bz2" -C "$SOURCE_DIR" . ;;
            xz)   tar cJf "$DEST_DIR/backup_${TIMESTAMP}.tar.xz" -C "$SOURCE_DIR" . ;;
            *) echo "Error: invalid compression: $COMPRESS" >&2; exit 2 ;;
        esac

        log "Backup created successfully"
        ;;

    restore)
        FORCE=0
        PRESERVE_PERMS=0
        STRIP=0

        while [[ $# -gt 0 ]]; do
            case "$1" in
                -f|--force) FORCE=1; shift ;;
                -p|--preserve-permissions) PRESERVE_PERMS=1; shift ;;
                --strip-components) STRIP="$2"; shift 2 ;;
                *) break ;;
            esac
        done

        BACKUP_FILE="${1:-}"
        DEST_DIR="${2:-}"

        if [ -z "$BACKUP_FILE" ] || [ -z "$DEST_DIR" ]; then
            echo "Error: restore requires <backup_file> <dest_dir>" >&2
            exit 2
        fi

        mkdir -p "$DEST_DIR"
        tar xf "$BACKUP_FILE" -C "$DEST_DIR" --strip-components="$STRIP"
        log "Restored to $DEST_DIR"
        ;;

    list)
        LONG=0
        SORT_BY="name"

        while [[ $# -gt 0 ]]; do
            case "$1" in
                -l|--long) LONG=1; shift ;;
                --sort-by) SORT_BY="$2"; shift 2 ;;
                *) break ;;
            esac
        done

        BACKUP_DIR="${1:-}"
        if [ -z "$BACKUP_DIR" ]; then
            echo "Error: list requires <backup_dir>" >&2
            exit 2
        fi

        if [ "$LONG" -eq 1 ]; then
            ls -lhS "$BACKUP_DIR"/backup_*.tar* 2>/dev/null
        else
            ls "$BACKUP_DIR"/backup_*.tar* 2>/dev/null
        fi
        ;;

    verify)
        CHECKSUM_ALGO="sha256"

        while [[ $# -gt 0 ]]; do
            case "$1" in
                --checksum-algo) CHECKSUM_ALGO="$2"; shift 2 ;;
                *) break ;;
            esac
        done

        BACKUP_FILE="${1:-}"
        if [ -z "$BACKUP_FILE" ]; then
            echo "Error: verify requires <backup_file>" >&2
            exit 2
        fi

        "${CHECKSUM_ALGO}sum" "$BACKUP_FILE" | awk '{print $1}'
        log "Verification complete"
        ;;

    "")
        usage
        ;;

    *)
        echo "Error: unknown command '$COMMAND'" >&2
        exit 2
        ;;
esac
