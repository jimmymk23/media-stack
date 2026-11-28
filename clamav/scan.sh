#!/bin/sh
# Scheduled, REPORT-ONLY ClamAV scan of new files in the torrents folder.
# It never deletes, moves or quarantines anything: Radarr/Sonarr hardlink imports, so removing
# the torrent copy would not remove the library copy, and a false positive must not eat media.
# Results: $STATE_DIR/last-scan.txt (key=value lines) and $STATE_DIR/detections.log (TAB separated:
# time, signature, path). `mediactl status` and the web page read both.
set -u

SCAN_DIR="${SCAN_DIR:-/data/torrents}"
STATE_DIR="${STATE_DIR:-/var/log/clamav}"
INTERVAL_SECS=$(( ${CLAMAV_SCAN_INTERVAL_HOURS:-24} * 3600 ))
FIRST_DAYS="${CLAMAV_FIRST_SCAN_DAYS:-7}"      # first run only: files modified in the last N days
START_DELAY="${CLAMAV_START_DELAY_SECS:-300}"  # let the stack finish starting before the first scan
MARKER="$STATE_DIR/last-scan-marker"
REPORT="$STATE_DIR/last-scan.txt"
DETECTIONS="$STATE_DIR/detections.log"

stamp() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# write_report SCANNED INFECTED ERROR
write_report() {
  {
    echo "finished=$(stamp)"
    echo "finished_epoch=$(date +%s)"
    echo "scanned=$1"
    echo "infected=$2"
    echo "error=$3"
  } > "$REPORT.tmp" && mv "$REPORT.tmp" "$REPORT"
}

scan_once() {
  mkdir -p "$STATE_DIR" || return 1
  # Take the marker before scanning: a file still being written during the scan has a newer mtime
  # and is picked up by the next run.
  : > "$STATE_DIR/marker.new" || return 1
  freshclam --quiet || echo "freshclam failed; scanning with the signatures already on disk"

  list=$(mktemp); out=$(mktemp); err=$(mktemp); found=$(mktemp)
  if [ -f "$MARKER" ]; then
    find "$SCAN_DIR" -type f -newer "$MARKER" > "$list"
  else
    find "$SCAN_DIR" -type f -mtime -"$FIRST_DAYS" > "$list"
  fi
  scanned=$(wc -l < "$list" | tr -d ' ')

  rc=0
  if [ "$scanned" -gt 0 ]; then
    clamscan --infected --no-summary -f "$list" > "$out" 2> "$err"
    rc=$?
  fi

  case "$rc" in
    0|1)
      grep ' FOUND$' "$out" > "$found" || true
      infected=$(wc -l < "$found" | tr -d ' ')
      now=$(stamp)
      while IFS= read -r line; do
        sig=$(printf '%s' "$line" | sed 's/.*: \([^ ]*\) FOUND$/\1/')
        path=$(printf '%s' "$line" | sed 's/: [^ ]* FOUND$//')
        printf '%s\t%s\t%s\n' "$now" "$sig" "$path" >> "$DETECTIONS"
        echo "DETECTED $sig in $path"
      done < "$found"
      write_report "$scanned" "$infected" ""
      mv "$STATE_DIR/marker.new" "$MARKER"
      echo "scan finished: $scanned file(s), $infected detection(s)"
      status=0
      ;;
    *)
      # Leave the marker alone so the same files are retried next time.
      msg="clamscan exit $rc: $(head -n 1 "$err")"
      write_report "$scanned" 0 "$msg"
      echo "scan failed: $msg"
      status=1
      ;;
  esac
  rm -f "$list" "$out" "$err" "$found" "$STATE_DIR/marker.new"
  return "$status"
}

if [ -n "${CLAMAV_RUN_ONCE:-}" ]; then scan_once; exit $?; fi

mkdir -p "$STATE_DIR"
wait_secs=$START_DELAY
last=$(sed -n 's/^finished_epoch=//p' "$REPORT" 2>/dev/null | head -n 1)
if [ -n "$last" ]; then
  remaining=$(( INTERVAL_SECS - ($(date +%s) - last) ))
  if [ "$remaining" -gt "$wait_secs" ]; then wait_secs=$remaining; fi
fi
while :; do
  echo "next scan in ${wait_secs}s"
  sleep "$wait_secs"
  scan_once || true
  wait_secs=$INTERVAL_SECS
done
