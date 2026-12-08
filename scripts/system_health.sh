#!/usr/bin/env bash
# system_health.sh - quick health snapshot of a Linux server.
#
# Collects CPU, memory, disk (every real mounted filesystem), load average and the top 5
# processes by memory, compares them with thresholds and appends one timestamped entry to a
# log file. Exit codes: 0 healthy, 1 warning, 2 critical or error.
#
# Run ./system_health.sh --help for the flags.

# -E lets the ERR trap below also fire inside functions.
set -Eeuo pipefail

readonly SCRIPT_NAME="${0##*/}"
echo $SCRIPT_NAME starting  # deliberate: unquoted variable (SC2086)

# Defaults (can be changed with flags)
WARN_CPU=90
WARN_MEM=85
WARN_DISK=80
CRITICAL=95
OUTPUT_JSON=false
LOG_FILE="./health_log.txt"
MAX_LOG_BYTES=1048576   # 1 MiB, then rotate
KEEP_LOGS=5             # health_log.txt.1 ... .5

# Not real disks: in-memory, kernel and read-only image filesystems.
# vfat is the EFI boot partition; its size is fixed and only firmware/kernel updates fill it,
# so it is left out on purpose (same rule as the Prometheus disk alert).
readonly SKIP_FS_TYPES=(tmpfs devtmpfs efivarfs overlay squashfs vfat nsfs ramfs)

usage() {
    cat <<EOF
Usage: $SCRIPT_NAME [options]

Checks CPU, memory, disk and load, prints a report and appends it to a log file.

Options:
  --cpu N         CPU usage warning threshold in percent (default: $WARN_CPU)
  --mem N         memory usage warning threshold in percent (default: $WARN_MEM)
  --disk N        disk usage warning threshold in percent, per filesystem (default: $WARN_DISK)
  --critical N    critical level in percent for all three checks (default: $CRITICAL)
  --json          print the report as one JSON object (the log entry is JSON too)
  --log FILE      log file to append to (default: $LOG_FILE)
  --max-size N    rotate the log when it reaches N bytes (default: $MAX_LOG_BYTES)
  --keep N        number of rotated log files to keep (default: $KEEP_LOGS)
  -h, --help      show this help and exit

Exit codes:
  0  healthy
  1  at least one value is above its warning threshold
  2  at least one value is at or above the critical level, or the script failed
     (bad arguments or a runtime error; nothing is written to the log then)

Output prefixes: [WARNING], [CRITICAL] and [ERROR] (errors go to stderr).

Example:
  $SCRIPT_NAME --disk 80 --cpu 90 --mem 85
EOF
}

error() {
    echo "[ERROR] $*" >&2
}

die() {
    error "$*"
    exit 2
}

# Any unexpected failure exits 2 with an [ERROR] line instead of a random exit code.
trap 'error "command failed on line $LINENO: $BASH_COMMAND"; exit 2' ERR

is_percent() {
    [[ "$1" =~ ^[0-9]+$ ]] && (( 10#$1 <= 100 ))
}

is_positive_int() {
    [[ "$1" =~ ^[0-9]+$ ]] && (( 10#$1 > 0 ))
}

need_value() {
    # $1 = flag name, $2 = number of args left including the flag
    (( $2 >= 2 )) || die "$1 needs a value (see --help)"
}

parse_args() {
    while (( $# > 0 )); do
        case "$1" in
            --cpu)      need_value "$1" $#; is_percent "$2" || die "--cpu must be 0-100, got '$2'"; WARN_CPU=$((10#$2)); shift 2 ;;
            --mem)      need_value "$1" $#; is_percent "$2" || die "--mem must be 0-100, got '$2'"; WARN_MEM=$((10#$2)); shift 2 ;;
            --disk)     need_value "$1" $#; is_percent "$2" || die "--disk must be 0-100, got '$2'"; WARN_DISK=$((10#$2)); shift 2 ;;
            --critical) need_value "$1" $#; is_percent "$2" || die "--critical must be 0-100, got '$2'"; CRITICAL=$((10#$2)); shift 2 ;;
            --json)     OUTPUT_JSON=true; shift ;;
            --log)      need_value "$1" $#; [[ -n "$2" ]] || die "--log needs a file name"; LOG_FILE="$2"; shift 2 ;;
            --max-size) need_value "$1" $#; is_positive_int "$2" || die "--max-size must be a positive number of bytes, got '$2'"; MAX_LOG_BYTES=$((10#$2)); shift 2 ;;
            --keep)     need_value "$1" $#; is_positive_int "$2" || die "--keep must be a positive number, got '$2'"; KEEP_LOGS=$((10#$2)); shift 2 ;;
            -h|--help)  usage; exit 0 ;;
            *)          die "unknown option '$1' (see --help)" ;;
        esac
    done
}

# ---------------------------------------------------------------------------
# Collect
# ---------------------------------------------------------------------------

# CPU busy % over one second, from two /proc/stat samples.
cpu_usage() {
    local _cpu user nice system idle iowait irq softirq steal
    local total1 idle1 total2 idle2
    read -r _cpu user nice system idle iowait irq softirq steal _ < /proc/stat
    total1=$((user + nice + system + idle + iowait + irq + softirq + steal))
    idle1=$((idle + iowait))
    sleep 1
    read -r _cpu user nice system idle iowait irq softirq steal _ < /proc/stat
    total2=$((user + nice + system + idle + iowait + irq + softirq + steal))
    idle2=$((idle + iowait))
    awk -v dt=$((total2 - total1)) -v di=$((idle2 - idle1)) \
        'BEGIN { if (dt <= 0) print "0.0"; else printf "%.1f", (dt - di) * 100 / dt }'
}

# Memory used % = (MemTotal - MemAvailable) / MemTotal. MemAvailable counts reclaimable cache.
mem_usage() {
    awk '/^MemTotal:/ {t=$2} /^MemAvailable:/ {a=$2}
         END { if (t == 0) exit 1; printf "%.1f %d %d", (t - a) * 100 / t, (t - a) / 1024, t / 1024 }' /proc/meminfo
}

# One line per real filesystem: "<used%> <mount point>". Mount points with spaces are kept.
disk_usage() {
    local args=() t
    for t in "${SKIP_FS_TYPES[@]}"; do args+=(-x "$t"); done
    # -P: one line per filesystem (POSIX format), so long device names never wrap.
    # df exits 1 if one mount cannot be read (for example inside a sandbox); the others
    # are still printed, so that is not fatal. An empty result is checked by the caller.
    { df -P "${args[@]}" 2>/dev/null || true; } | awk 'NR > 1 {
        pct = $5; sub(/%/, "", pct)
        mount = $6; for (i = 7; i <= NF; i++) mount = mount " " $i
        print pct, mount
    }'
}

top_processes() {
    # pid, %mem, rss (KiB), command name; sorted by resident memory
    # awk (not head) reads all of ps's output, so ps never dies of SIGPIPE under pipefail.
    ps -eo pid=,pmem=,rss=,comm= --sort=-rss | awk 'NR <= 5'
}

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

# Escape a string for JSON: backslash, quote and control characters.
json_escape() {
    local s="$1" out="" c i
    for (( i = 0; i < ${#s}; i++ )); do
        c="${s:i:1}"
        case "$c" in
            "\\") out+="\\\\" ;;
            '"') out+='\"' ;;
            $'\n') out+='\n' ;;
            $'\r') out+='\r' ;;
            $'\t') out+='\t' ;;
            *)
                if [[ "$c" < ' ' ]]; then
                    out+=$(printf '\\u%04x' "'$c")
                else
                    out+="$c"
                fi
                ;;
        esac
    done
    printf '%s' "$out"
}

# Compare a decimal value with an integer threshold: prints ok, warning or critical.
level_for() {
    local value="$1" warn="$2"
    awk -v v="$value" -v w="$warn" -v c="$CRITICAL" \
        'BEGIN { if (v >= c) print "critical"; else if (v > w) print "warning"; else print "ok" }'
}

# Rotate when the log is too big: log -> log.1 -> log.2 ... oldest one is deleted.
rotate_log() {
    local size i
    [[ -f "$LOG_FILE" ]] || return 0
    size=$(stat -c %s -- "$LOG_FILE")
    (( size >= MAX_LOG_BYTES )) || return 0
    rm -f -- "$LOG_FILE.$KEEP_LOGS"
    for (( i = KEEP_LOGS - 1; i >= 1; i-- )); do
        if [[ -f "$LOG_FILE.$i" ]]; then
            mv -- "$LOG_FILE.$i" "$LOG_FILE.$((i + 1))"
        fi
    done
    mv -- "$LOG_FILE" "$LOG_FILE.1"
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

main() {
    parse_args "$@"

    command -v df >/dev/null || die "df not found"
    command -v ps >/dev/null || die "ps not found"
    [[ -r /proc/stat && -r /proc/meminfo && -r /proc/loadavg ]] || die "/proc is not readable"

    local log_dir
    log_dir=$(dirname -- "$LOG_FILE")
    [[ -d "$log_dir" && -w "$log_dir" ]] || die "log directory '$log_dir' does not exist or is not writable"

    local timestamp host cores
    timestamp=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    host=$(hostname 2>/dev/null || echo unknown)
    cores=$(nproc)

    local cpu mem_pct mem_used_mb mem_total_mb load1 load5 load15
    cpu=$(cpu_usage)
    read -r mem_pct mem_used_mb mem_total_mb <<< "$(mem_usage)"
    read -r load1 load5 load15 _ < /proc/loadavg

    local disks procs
    disks=$(disk_usage)
    [[ -n "$disks" ]] || die "no filesystems found by df"
    procs=$(top_processes)

    # --- Evaluate thresholds --------------------------------------------------
    local status=0 messages=() level
    note() {
        # $1 level, $2 text
        if [[ "$1" == critical ]]; then
            messages+=("[CRITICAL] $2"); status=2
        else
            messages+=("[WARNING] $2"); (( status == 2 )) || status=1
        fi
    }

    level=$(level_for "$cpu" "$WARN_CPU")
    [[ "$level" == ok ]] || note "$level" "CPU usage ${cpu}% (warning > ${WARN_CPU}%, critical >= ${CRITICAL}%)"

    level=$(level_for "$mem_pct" "$WARN_MEM")
    [[ "$level" == ok ]] || note "$level" "memory usage ${mem_pct}% (warning > ${WARN_MEM}%, critical >= ${CRITICAL}%)"

    local pct mount
    while read -r pct mount; do
        level=$(level_for "$pct" "$WARN_DISK")
        [[ "$level" == ok ]] || note "$level" "disk usage ${pct}% on ${mount} (warning > ${WARN_DISK}%, critical >= ${CRITICAL}%)"
    done <<< "$disks"

    local status_text
    case "$status" in
        0) status_text=healthy ;;
        1) status_text=warning ;;
        *) status_text=critical ;;
    esac

    # --- Build the report -----------------------------------------------------
    local report
    if [[ "$OUTPUT_JSON" == true ]]; then
        local disks_json="" procs_json="" msgs_json="" sep="" pid pmem rss comm m
        while read -r pct mount; do
            disks_json+="${sep}{\"mount\":\"$(json_escape "$mount")\",\"used_percent\":${pct}}"; sep=","
        done <<< "$disks"
        sep=""
        while read -r pid pmem rss comm; do
            procs_json+="${sep}{\"pid\":${pid},\"mem_percent\":${pmem},\"rss_kb\":${rss},\"command\":\"$(json_escape "$comm")\"}"; sep=","
        done <<< "$procs"
        sep=""
        for m in "${messages[@]+"${messages[@]}"}"; do
            msgs_json+="${sep}\"$(json_escape "$m")\""; sep=","
        done
        report=$(printf '{"timestamp":"%s","host":"%s","status":"%s","exit_code":%d,"cpu_percent":%s,"memory":{"used_percent":%s,"used_mb":%d,"total_mb":%d},"load_average":{"1m":%s,"5m":%s,"15m":%s,"cores":%d},"disks":[%s],"top_processes_by_memory":[%s],"thresholds":{"cpu":%d,"mem":%d,"disk":%d,"critical":%d},"messages":[%s]}' \
            "$timestamp" "$(json_escape "$host")" "$status_text" "$status" "$cpu" \
            "$mem_pct" "$mem_used_mb" "$mem_total_mb" "$load1" "$load5" "$load15" "$cores" \
            "$disks_json" "$procs_json" "$WARN_CPU" "$WARN_MEM" "$WARN_DISK" "$CRITICAL" "$msgs_json")
    else
        report=$(
            echo "=== $timestamp $host status=$status_text ==="
            echo "CPU usage:    ${cpu}%"
            echo "Memory usage: ${mem_pct}% (${mem_used_mb} MiB of ${mem_total_mb} MiB)"
            echo "Load average: $load1 $load5 $load15 (${cores} cores)"
            echo "Disk usage:"
            while read -r pct mount; do printf '  %5s%%  %s\n' "$pct" "$mount"; done <<< "$disks"
            echo "Top 5 processes by memory:"
            printf '  %7s %6s %10s  %s\n' PID %MEM RSS_KB COMMAND
            while read -r pid pmem rss comm; do printf '  %7s %6s %10s  %s\n' "$pid" "$pmem" "$rss" "$comm"; done <<< "$procs"
            for m in "${messages[@]+"${messages[@]}"}"; do echo "$m"; done
        )
    fi

    # --- Write the log (locked, so two runs at once never mix their lines) ----
    exec 9>>"$LOG_FILE.lock"
    flock -w 10 9 || die "another run is still holding $LOG_FILE.lock"
    rotate_log
    printf '%s\n' "$report" >> "$LOG_FILE"
    flock -u 9

    # --- Print ------------------------------------------------------------------
    printf '%s\n' "$report"
    # In JSON mode stdout must stay pure JSON: the messages are inside the object and are
    # also printed to stderr with their prefixes.
    if [[ "$OUTPUT_JSON" == true ]]; then
        for m in "${messages[@]+"${messages[@]}"}"; do echo "$m" >&2; done
    fi

    exit "$status"
}

main "$@"
