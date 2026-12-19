# mediactl update: pull bumped images, recreate only changed services, back up, wait, roll back.

# fake_update_docker: a stateful docker stub. State lives in $TMP/st:
#   cid/<svc> (running), img/<cid> (image the container runs), ref/<ref> (image id a tag points to),
#   health/<cid>, vols/<cid>, bad/<svc> (an image id that comes up unhealthy), pull_fail, run_fail
fake_update_docker() {
  mkdir -p "$TMP/st/cid" "$TMP/st/img" "$TMP/st/ref" "$TMP/st/health" "$TMP/st/vols" "$TMP/st/bad" "$TMP/st/svcimg"
  cat > "$TMP/st/config.json" <<'EOS'
{"services":{
 "vpn":{"image":"v/vpn:2"},
 "qbittorrent":{"image":"q/qbit:1","network_mode":"service:vpn"},
 "radarr":{"image":"r/radarr:2"},
 "sonarr":{"image":"s/sonarr:1"}}}
EOS
  local s
  for s in vpn qbittorrent radarr sonarr; do
    echo "c-$s" > "$TMP/st/cid/$s"
    echo "sha256:old-$s" > "$TMP/st/img/c-$s"
    echo healthy > "$TMP/st/health/c-$s"
    echo "$s-config" > "$TMP/st/vols/c-$s"
  done
  echo v/vpn:2 > "$TMP/st/svcimg/vpn"; echo q/qbit:1 > "$TMP/st/svcimg/qbittorrent"
  echo r/radarr:2 > "$TMP/st/svcimg/radarr"; echo s/sonarr:1 > "$TMP/st/svcimg/sonarr"
  for s in v/vpn:2:vpn q/qbit:1:qbittorrent r/radarr:2:radarr s/sonarr:1:sonarr; do
    echo "sha256:old-${s##*:}" > "$TMP/st/ref/$(printf '%s' "${s%:*}" | tr -c 'A-Za-z0-9' '_')"
  done
  cat > "$TMP/bin/docker" <<'EOS'
#!/usr/bin/env bash
S="$TMP/st"
echo "$*" >> "$TMP/docker.log"
key() { printf '%s' "$1" | tr -c 'A-Za-z0-9' '_'; }
case "$1" in
  info) exit 0 ;;
  tag) echo "$2" > "$S/ref/$(key "$3")"; exit 0 ;;
  pull) exit 0 ;;
  run) [ ! -f "$S/run_fail" ] || exit 1
       # a backup run leaves its tarball in the host dir mounted at /dst
       case "$*" in *czf*)
         d=""; f=""; prev=""
         for a in "$@"; do
           case "$a" in *:/dst) d="${a%:/dst}" ;; esac
           if [ "$prev" = czf ]; then f="${a#/dst/}"; fi
           prev="$a"
         done
         mkdir -p "$d"; : > "$d/$f" ;;
       esac
       exit 0 ;;
  image) # image inspect -f FMT REF
    f="$S/ref/$(key "${@: -1}")"; [ -f "$f" ] && cat "$f"; exit 0 ;;
  inspect)
    cid="${@: -1}"
    case "$*" in
      *.Image*) cat "$S/img/$cid" ;;
      *State.Health*) cat "$S/health/$cid" 2>/dev/null || echo gone ;;
      *.Mounts*) cat "$S/vols/$cid" 2>/dev/null ;;
    esac
    exit 0 ;;
  compose)
    verb=""; for a in "$@"; do case "$a" in config|pull|ps|up|stop|start) verb=$a; break ;; esac; done
    last="${@: -1}"
    case "$verb" in
      config) cat "$S/config.json" ;;
      pull) [ ! -f "$S/pull_fail" ]; exit ;;
      ps) [ -f "$S/cid/$last" ] && cat "$S/cid/$last"; exit 0 ;;
      stop) echo "stopped" > "$S/stopped_$last" ;;
      up) id=$(cat "$S/ref/$(key "$(cat "$S/svcimg/$last")")")
          echo "$id" > "$S/img/c-$last"
          if [ -f "$S/bad/$last" ] && [ "$(cat "$S/bad/$last")" = "$id" ]; then echo unhealthy > "$S/health/c-$last"; else echo healthy > "$S/health/c-$last"; fi ;;
    esac
    exit 0 ;;
esac
exit 0
EOS
  chmod +x "$TMP/bin/docker"
  export MEDIACTL_UPDATE_POLL_SECS=0 MEDIACTL_UPDATE_SETTLE_SECS=0 MEDIACTL_UPDATE_TIMEOUT=0
  export MEDIACTL_BACKUP_DIR="$TMP/backups"
}

# bump_image SVC: its tag now points at a newer image than the running container uses
bump_image() {
  local img; img=$(cat "$TMP/st/svcimg/$1")
  echo "sha256:new-$1" > "$TMP/st/ref/$(printf '%s' "$img" | tr -c 'A-Za-z0-9' '_')"
}

test_update_reports_up_to_date_and_changes_nothing() {
  fake_update_docker
  out=$(cmd_update --yes 2>&1) || fail "$out"
  assert_contains "$out" "Everything is up to date."
  assert_not_contains "$(cat "$TMP/docker.log")" "--no-deps"
}

test_update_is_a_dry_run_without_yes() {
  fake_update_docker; bump_image radarr
  out=$(cmd_update 2>&1) || fail "$out"
  assert_contains "$out" "radarr"
  assert_contains "$out" "Dry run"
  assert_not_contains "$(cat "$TMP/docker.log")" "up -d --no-deps"
  assert_not_contains "$(cat "$TMP/docker.log")" "stop"
}

test_update_recreates_only_the_changed_service_after_backing_up_its_volume() {
  fake_update_docker; bump_image radarr
  out=$(cmd_update --yes 2>&1) || fail "$out"
  log=$(cat "$TMP/docker.log")
  assert_contains "$log" "stop radarr"
  assert_contains "$log" "radarr-config:/src:ro"
  assert_contains "$log" "up -d --no-deps radarr"
  assert_not_contains "$log" "up -d --no-deps sonarr"
  assert_not_contains "$log" "vpn"$'\n'"up -d --no-deps vpn"
  assert_eq "sha256:new-radarr" "$(cat "$TMP/st/img/c-radarr")"
  assert_contains "$out" "Updated 1 service(s)."
}

test_update_no_backup_skips_stop_and_volume_copy() {
  fake_update_docker; bump_image radarr
  cmd_update --yes --no-backup >/dev/null 2>&1 || fail "update failed"
  log=$(cat "$TMP/docker.log")
  assert_not_contains "$log" "radarr-config:/src"
  assert_not_contains "$log" "stop radarr"
  assert_contains "$log" "up -d --no-deps radarr"
}

test_update_rolls_back_an_unhealthy_service_and_leaves_the_rest_alone() {
  fake_update_docker; bump_image radarr; bump_image sonarr
  echo "sha256:new-radarr" > "$TMP/st/bad/radarr"
  if out=$( (cmd_update --yes) 2>&1 ); then fail "should fail"; fi
  assert_contains "$out" "radarr did not become healthy; rolling back"
  assert_contains "$out" "remaining services were not touched"
  assert_eq "sha256:old-radarr" "$(cat "$TMP/st/img/c-radarr")"
  assert_eq "sha256:old-radarr" "$(cat "$TMP/st/ref/r_radarr_2")"
  assert_contains "$(cat "$TMP/docker.log")" "tar xzf"
  assert_not_contains "$(cat "$TMP/docker.log")" "up -d --no-deps sonarr"
}

test_update_aborts_before_touching_anything_if_the_pull_fails() {
  fake_update_docker; bump_image radarr; touch "$TMP/st/pull_fail"
  if out=$( (cmd_update --yes) 2>&1 ); then fail "should fail"; fi
  assert_contains "$out" "pulling images failed; nothing was changed"
  assert_not_contains "$(cat "$TMP/docker.log")" "up -d"
}

test_update_restarts_a_service_if_its_backup_fails() {
  fake_update_docker; bump_image radarr; touch "$TMP/st/run_fail"
  if out=$( (cmd_update --yes) 2>&1 ); then fail "should fail"; fi
  assert_contains "$out" "backup of radarr failed"
  assert_contains "$(cat "$TMP/docker.log")" "start radarr"
  assert_not_contains "$(cat "$TMP/docker.log")" "up -d --no-deps radarr"
}

test_update_vpn_goes_first_and_restarts_the_services_on_its_network() {
  fake_update_docker; bump_image vpn; bump_image radarr
  out=$(cmd_update --yes 2>&1) || fail "$out"
  order=$(grep -n 'up -d --no-deps' "$TMP/docker.log" | sed 's/.*--no-deps//' | tr '\n' ' ')
  assert_contains "$order" "vpn"
  case "$order" in *"vpn"*"--force-recreate qbittorrent"*"radarr"*) ;; *) fail "wrong order: $order" ;; esac
  assert_eq "sha256:new-vpn" "$(cat "$TMP/st/img/c-vpn")"
}

test_update_skips_services_that_are_not_running() {
  fake_update_docker; bump_image radarr; rm "$TMP/st/cid/radarr"
  out=$(cmd_update --yes 2>&1) || fail "$out"
  assert_contains "$out" "Everything is up to date."
}

test_update_limits_itself_to_named_services_and_rejects_unknown_ones() {
  fake_update_docker; bump_image radarr; bump_image sonarr
  cmd_update --yes sonarr >/dev/null 2>&1 || fail "update sonarr"
  assert_contains "$(cat "$TMP/docker.log")" "up -d --no-deps sonarr"
  assert_not_contains "$(cat "$TMP/docker.log")" "up -d --no-deps radarr"
  if out=$( (cmd_update nosuch) 2>&1 ); then fail "unknown service"; fi
  assert_contains "$out" "unknown service: nosuch"
}
