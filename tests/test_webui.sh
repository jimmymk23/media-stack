test_webui_server_unit_tests() {
  command -v python3 >/dev/null || { echo "    SKIP: python3 not found"; return 0; }
  out=$(cd "$ROOT/webui" && python3 -m unittest -q test_server 2>&1) || fail "webui tests failed: $(printf '%s' "$out" | tail -20)"
}

test_web_command_and_usage_are_wired() {
  assert_contains "$(usage)" "web [--port N]"
  assert_contains "$(usage)" "find archive|restore TERM"
  [ -f "$ROOT/webui/server.py" ] && [ -f "$ROOT/webui/index.html" ] || fail "webui files missing"
}

test_launchd_plist_renders_valid_with_no_placeholders_left() {
  command -v plutil >/dev/null || { echo "    SKIP: plutil not found"; return 0; }
  "$ROOT/webui/install.sh" print > "$TMP/agent.plist"
  plutil -lint "$TMP/agent.plist" >/dev/null || fail "invalid plist"
  assert_not_contains "$(cat "$TMP/agent.plist")" "@"
  assert_contains "$(cat "$TMP/agent.plist")" "$ROOT/webui/server.py"
}

test_container_ui_ports_are_published_in_compose() {
  ports=$(sed -n '/^SERVICE_UI_PORTS = {/,/^}/p' "$ROOT/webui/server.py" | grep -oE '"[a-z]+": [0-9]+' | sed 's/.*: //')
  [ -n "$ports" ] || fail "could not read SERVICE_UI_PORTS"
  for port in $ports; do
    grep -qE "^[[:space:]]+- \"?(127\.0\.0\.1:)?$port:$port\"?[[:space:]]*$" "$ROOT/docker-compose.yml" || fail "port $port is not published in docker-compose.yml"
  done
}
