# clamav/scan.sh with stubbed freshclam/clamscan (CLAMAV_RUN_ONCE=1 does a single pass)
clamav_setup() {
  CL="$TMP/clamav"; mkdir -p "$CL/torrents/movies" "$CL/state"
  printf '#!/bin/sh\nexit 0\n' > "$TMP/bin/freshclam"
  # stub clamscan: flags any file whose name contains "evil"; EXIT_CODE env var forces an exit code
  cat > "$TMP/bin/clamscan" <<'EOS'
#!/bin/sh
[ -n "${STUB_CLAMSCAN_RC:-}" ] && { echo "ERROR: Can't open database" >&2; exit "$STUB_CLAMSCAN_RC"; }
while [ $# -gt 0 ]; do [ "$1" = -f ] && list=$2; shift; done
rc=0
while IFS= read -r f; do case "$f" in *evil*) echo "$f: Win.Test.EICAR_HDB-1 FOUND"; rc=1 ;; esac; done < "$list"
exit $rc
EOS
  chmod +x "$TMP/bin/freshclam" "$TMP/bin/clamscan"
}
clamav_run() {
  PATH="$TMP/bin:$PATH" SCAN_DIR="$CL/torrents" STATE_DIR="$CL/state" CLAMAV_RUN_ONCE=1 sh "$ROOT/clamav/scan.sh" 2>&1
}

test_clamav_reports_detections_and_never_touches_files() {
  clamav_setup
  echo ok > "$CL/torrents/movies/fine.mkv"; echo bad > "$CL/torrents/movies/evil file: x.mkv"
  out=$(clamav_run) || fail "scan should succeed: $out"
  assert_contains "$out" "1 detection(s)"
  assert_contains "$(cat "$CL/state/last-scan.txt")" "scanned=2"
  assert_contains "$(cat "$CL/state/last-scan.txt")" "infected=1"
  assert_contains "$(cat "$CL/state/detections.log")" "Win.Test.EICAR_HDB-1"
  assert_contains "$(cat "$CL/state/detections.log")" "evil file: x.mkv"
  [ -f "$CL/torrents/movies/evil file: x.mkv" ] || fail "scanner must never delete or move files"
}

test_clamav_second_run_only_scans_new_files() {
  clamav_setup
  echo ok > "$CL/torrents/movies/a.mkv"
  clamav_run >/dev/null || fail "first scan"
  sleep 1; echo ok > "$CL/torrents/movies/b.mkv"
  clamav_run >/dev/null || fail "second scan"
  assert_contains "$(cat "$CL/state/last-scan.txt")" "scanned=1"
}

test_clamav_scan_error_keeps_the_marker_and_is_reported() {
  clamav_setup
  echo ok > "$CL/torrents/movies/a.mkv"
  if out=$(STUB_CLAMSCAN_RC=2 clamav_run); then fail "should report failure"; fi
  assert_contains "$(cat "$CL/state/last-scan.txt")" "error=clamscan exit 2"
  [ ! -f "$CL/state/last-scan-marker" ] || fail "marker must not advance after an error"
  out=$(clamav_run) || fail "retry should succeed: $out"
  assert_contains "$(cat "$CL/state/last-scan.txt")" "scanned=1"
}

test_clamav_empty_folder_is_a_clean_scan() {
  clamav_setup
  out=$(clamav_run) || fail "empty scan: $out"
  assert_contains "$(cat "$CL/state/last-scan.txt")" "scanned=0"
}

test_status_json_includes_clamav_result_or_null() {
  out=$(cmd_status --json)
  printf '%s' "$out" | jq -e '.clamav == null' >/dev/null || fail "expected null clamav: $out"
  cat > "$TMP/bin/docker" <<'EOS'
#!/usr/bin/env bash
case "$*" in
  *"cat /var/log/clamav/last-scan.txt"*) printf 'finished=2026-11-20T01:00:00Z\nfinished_epoch=1\nscanned=5\ninfected=1\nerror=\n' ;;
  *"tail -n 20"*) printf '2026-11-20T01:00:00Z\tWin.Test.EICAR_HDB-1\t/data/torrents/movies/evil.mkv\n' ;;
esac
exit 0
EOS
  out=$(cmd_status --json)
  printf '%s' "$out" | jq -e '.clamav.scanned == 5 and .clamav.infected == 1 and .clamav.error == null
    and .clamav.detections[0].signature == "Win.Test.EICAR_HDB-1" and .clamav.detections[0].path == "/data/torrents/movies/evil.mkv"' >/dev/null \
    || fail "unexpected clamav JSON: $out"
  assert_contains "$(cmd_status)" "Malware scan: last 2026-11-20T01:00:00Z, 5 file(s), 1 detection(s)"
}
