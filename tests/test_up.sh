test_up_main_when_ssd_mounted_without_archive() {
  MEDIACTL_FAKE_MOUNTED="$TMP/ssd"
  out=$(cmd_up --dry-run)
  assert_contains "$out" "Mode: main"
  assert_contains "$out" "DATA_ROOT=$TMP/ssd"
  assert_not_contains "$out" "docker-compose.archive.yml"
}

test_up_falls_back_to_internal_when_ssd_missing() {
  MEDIACTL_FAKE_MOUNTED=""
  out=$(cmd_up --dry-run)
  assert_contains "$out" "Mode: internal"
  assert_contains "$out" "DATA_ROOT=$TMP/internal"
}

test_up_adds_archive_override_when_archive_mounted() {
  out=$(cmd_up --dry-run)
  assert_contains "$out" "docker-compose.archive.yml"
  assert_contains "$out" "ARCHIVE_ROOT=$TMP/archive"
}

test_up_internal_flag_forces_internal_even_if_ssd_present() {
  out=$(cmd_up --internal --dry-run)
  assert_contains "$out" "DATA_ROOT=$TMP/internal"
}

test_up_main_flag_refuses_when_ssd_missing() {
  MEDIACTL_FAKE_MOUNTED=""
  if out=$( (cmd_up --main --dry-run) 2>&1 ); then fail "should refuse"; fi
  assert_contains "$out" "SSD is not mounted"
}

test_up_archive_flag_refuses_when_archive_missing() {
  MEDIACTL_FAKE_MOUNTED="$TMP/ssd"
  if out=$( (cmd_up --archive --dry-run) 2>&1 ); then fail "should refuse"; fi
  assert_contains "$out" "archive drive is not mounted"
}

test_up_rejects_conflicting_and_unknown_flags() {
  if out=$( (cmd_up --main --internal --dry-run) 2>&1 ); then fail "conflict"; fi
  if out=$( (cmd_up --bogus --dry-run) 2>&1 ); then fail "unknown flag"; fi
  assert_contains "$out" "unknown option: --bogus"
}

test_up_passes_data_root_with_spaces_intact() {
  mkdir -p "$TMP/My SSD"
  printf 'DATA_ROOT=%s/My SSD\nINTERNAL_DATA_ROOT=%s\n' "$TMP" "$TMP/internal" > "$TMP/.env"
  MEDIACTL_FAKE_MOUNTED="$TMP/My SSD"
  out=$(cmd_up --dry-run)
  assert_contains "$out" 'My\ SSD'
}

test_up_real_run_creates_layout_and_calls_compose() {
  MEDIACTL_FAKE_MOUNTED=""
  cmd_up >/dev/null
  [ -d "$TMP/internal/torrents/movies" ] || fail "torrents/movies missing"
  [ -d "$TMP/internal/media/tv" ] || fail "media/tv missing"
  assert_contains "$(cat "$TMP/docker.log")" "compose --profile vpn -f docker-compose.yml up -d"
}

test_up_dry_run_creates_nothing() {
  MEDIACTL_FAKE_MOUNTED=""
  cmd_up --dry-run >/dev/null
  [ ! -d "$TMP/internal/torrents" ] || fail "dry run must not create directories"
}

test_archive_override_is_valid_yaml_with_expected_mounts() {
  f="$ROOT/docker-compose.archive.yml"
  grep -q 'radarr:' "$f" || fail "radarr"
  grep -q 'sonarr:' "$f" || fail "sonarr"
  grep -q 'jellyfin:' "$f" || fail "jellyfin"
  grep -q '/data/archive:ro' "$f" || fail "jellyfin must mount read-only"
}

test_stop_calls_compose_stop_with_all_profiles() {
  cmd_stop >/dev/null
  assert_contains "$(cat "$TMP/docker.log")" "compose --profile vpn --profile recommendarr stop"
}

test_stop_down_flag_and_unknown_option() {
  cmd_stop --down >/dev/null
  assert_contains "$(cat "$TMP/docker.log")" "compose --profile vpn --profile recommendarr down"
  if out=$( (cmd_stop --bogus) 2>&1 ); then fail "unknown flag"; fi
  assert_contains "$out" "unknown option: --bogus"
}

test_up_adds_recommendarr_profile_only_when_enabled() {
  out=$(cmd_up --dry-run)
  assert_not_contains "$out" "recommendarr"
  printf 'ENABLE_RECOMMENDARR=true\n' >> "$TMP/.env"
  out=$(cmd_up --dry-run)
  assert_contains "$out" "--profile recommendarr"
  assert_contains "$out" "recommendarr: on"
  grep -v ENABLE_RECOMMENDARR "$TMP/.env" > "$TMP/.env.new"; mv "$TMP/.env.new" "$TMP/.env"
  out=$(cmd_up --dry-run)
  assert_not_contains "$out" "recommendarr"
}

fake_docker_daemon() { # daemon answers `info` only once $TMP/docker_up exists; the fake opener creates it
  cat > "$TMP/bin/docker" <<'EOS'
#!/usr/bin/env bash
echo "$*" >> "$TMP/docker.log"
if [ "$1" = info ]; then [ -f "$TMP/docker_up" ]; exit; fi
exit 0
EOS
  printf '#!/usr/bin/env bash\necho "$*" >> "$TMP/open.log"\n%s\n' "${1:-touch \"$TMP/docker_up\"}" > "$TMP/bin/open"
  chmod +x "$TMP/bin/open"
  export MEDIACTL_OPEN="$TMP/bin/open" MEDIACTL_DOCKER_POLL_SECS=0
}

test_up_starts_docker_desktop_when_the_daemon_is_down() {
  fake_docker_daemon
  out=$(cmd_up 2>&1) || fail "up should succeed once docker starts: $out"
  assert_contains "$out" "Docker is not running; starting Docker Desktop"
  assert_contains "$out" "Docker is ready."
  assert_contains "$(cat "$TMP/open.log")" "-g -a Docker"
  assert_contains "$(cat "$TMP/docker.log")" "up -d"
  unset MEDIACTL_OPEN MEDIACTL_DOCKER_POLL_SECS
}

test_up_does_not_launch_docker_when_it_is_already_running() {
  fake_docker_daemon; touch "$TMP/docker_up"
  cmd_up >/dev/null 2>&1 || fail "up should run"
  [ ! -f "$TMP/open.log" ] || fail "must not open Docker Desktop when the daemon answers"
  unset MEDIACTL_OPEN MEDIACTL_DOCKER_POLL_SECS
}

test_up_gives_up_if_docker_never_becomes_ready() {
  fake_docker_daemon true
  if out=$( (MEDIACTL_DOCKER_TIMEOUT=0 cmd_up) 2>&1 ); then fail "should fail"; fi
  assert_contains "$out" "Docker did not become ready within 0s"
  if grep -q "up -d" "$TMP/docker.log"; then fail "must not run compose up"; fi
  unset MEDIACTL_OPEN MEDIACTL_DOCKER_POLL_SECS
}

test_up_dry_run_does_not_start_docker() {
  fake_docker_daemon
  cmd_up --dry-run >/dev/null 2>&1 || fail "dry run should work with docker down"
  [ ! -f "$TMP/open.log" ] || fail "dry run must not launch Docker"
  unset MEDIACTL_OPEN MEDIACTL_DOCKER_POLL_SECS
}
