#!/usr/bin/env bash

set -eu

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

export HOME="$TMP/home"
export AIC_DATA_DIR="$TMP/data"
export AIC_CODEX_HOME="$TMP/codex"
mkdir -p "$HOME" "$AIC_CODEX_HOME" "$TMP/bin"
export PATH="$TMP/bin:$PATH"

mock_no_codex_processes() {
  cat >"$TMP/bin/pgrep" <<'SH'
#!/usr/bin/env bash
exit 1
SH
  chmod +x "$TMP/bin/pgrep"
}

mock_no_codex_processes

cat >"$TMP/bin/claude" <<'SH'
#!/usr/bin/env bash
exit 1
SH
chmod +x "$TMP/bin/claude"

cat >"$AIC_CODEX_HOME/auth.json" <<'JSON'
{
  "auth_mode": "chatgpt",
  "OPENAI_API_KEY": null,
  "tokens": {
    "id_token": "header.eyJlbWFpbCI6InBlcnNvbmFsQGV4YW1wbGUuY29tIn0.signature",
    "access_token": "access-personal",
    "refresh_token": "refresh-personal",
    "account_id": "account-personal"
  },
  "last_refresh": "2026-06-15T00:00:00Z"
}
JSON

chmod +x "$ROOT/bin/aic"

# ---------------------------------------------------------------------------
# The one-line verbs (codex/claude/model/schedule/...) were removed from the
# CLI; the interactive TUI is now the only human interface. Tests therefore
# exercise the library functions directly by sourcing the modules, and keep a
# thin integration layer for the surviving commands (refresh/status/--help/
# version/uninstall + the no-arg TUI + install.sh).
# ---------------------------------------------------------------------------
export AIC_SELF="$ROOT/bin/aic"   # so resolve_self() locates the repo, not a lib file
# shellcheck source=/dev/null
source "$ROOT/lib/aic/_load.sh"
ensure_dirs

assert_contains() {
  local output="$1" expected="$2"
  case "$output" in
    *"$expected"*) ;;
    *) printf 'Expected output to contain: %s\nActual: %s\n' "$expected" "$output" >&2; exit 1 ;;
  esac
}

jwt_payload() {
  jq -cn --arg email "$1" --arg sub "$2" '{email: $email, sub: $sub}' |
    base64 |
    tr -d '\n=' |
    tr '+/' '-_'
}

save_live_codex_as personal >/dev/null
test -f "$AIC_DATA_DIR/accounts/codex/personal.json"
test "$(jq -r '.active_codex_account' "$AIC_DATA_DIR/state.json")" = "personal"

jq '.tokens.account_id = "account-company" |
    .tokens.access_token = "access-company" |
    .tokens.refresh_token = "refresh-company"' \
  "$AIC_CODEX_HOME/auth.json" >"$AIC_CODEX_HOME/auth.json.tmp"
mv "$AIC_CODEX_HOME/auth.json.tmp" "$AIC_CODEX_HOME/auth.json"
save_live_codex_as company >/dev/null

jq --arg id_token "header.$(jwt_payload other@example.com google-oauth2-other).signature" \
  '.tokens.account_id = "account-company" |
   .tokens.id_token = $id_token |
   .tokens.access_token = "access-same-account-other-user" |
   .tokens.refresh_token = "refresh-same-account-other-user"' \
  "$AIC_CODEX_HOME/auth.json" >"$TMP/same-account-other-user.json"
import_codex_auth_json sameaccountother "$TMP/same-account-other-user.json" >/dev/null
test "$(jq -r '.tokens.account_id' "$AIC_DATA_DIR/accounts/codex/sameaccountother.json")" = "account-company"
test "$(jq -r '.tokens.id_token' "$AIC_DATA_DIR/accounts/codex/sameaccountother.json")" = "header.$(jwt_payload other@example.com google-oauth2-other).signature"

if output="$(import_codex_auth_json sameaccountduplicate "$TMP/same-account-other-user.json" 2>&1)"; then
  printf 'Expected same Codex login duplicate to fail\n' >&2
  exit 1
fi
assert_contains "$output" "This Codex login is already stored as 'sameaccountother'."
test ! -f "$AIC_DATA_DIR/accounts/codex/sameaccountduplicate.json"

jq '.tokens.account_id = "account-imported" |
    .tokens.access_token = "access-imported" |
    .tokens.refresh_token = "refresh-imported"' \
  "$AIC_CODEX_HOME/auth.json" >"$TMP/imported-auth.json"
import_codex_auth_json imported "$TMP/imported-auth.json" >/dev/null
test "$(jq -r '.tokens.account_id' "$AIC_DATA_DIR/accounts/codex/imported.json")" = "account-imported"

jq '.tokens.account_id = "account-path-input" |
    .tokens.access_token = "access-path-input" |
    .tokens.refresh_token = "refresh-path-input"' \
  "$AIC_CODEX_HOME/auth.json" >"$TMP/path-auth.json"
printf '%s\n' "$TMP/path-auth.json" | import_codex_auth_json pathinput >/dev/null
test "$(jq -r '.tokens.account_id' "$AIC_DATA_DIR/accounts/codex/pathinput.json")" = "account-path-input"

mkdir -p "$HOME/Desktop"
jq '.tokens.account_id = "account-tilde-path" |
    .tokens.access_token = "access-tilde-path" |
    .tokens.refresh_token = "refresh-tilde-path"' \
  "$AIC_CODEX_HOME/auth.json" >"$HOME/Desktop/tilde-auth.json"
printf '%s\n' '~/Desktop/tilde-auth.json' | import_codex_auth_json tildepath >/dev/null
test "$(jq -r '.tokens.account_id' "$AIC_DATA_DIR/accounts/codex/tildepath.json")" = "account-tilde-path"

jq '.tokens.account_id = "account-pasted" |
    .tokens.access_token = "access-pasted" |
    .tokens.refresh_token = "refresh-pasted"' \
  "$AIC_CODEX_HOME/auth.json" | import_codex_auth_json pasted >/dev/null
test "$(jq -r '.tokens.account_id' "$AIC_DATA_DIR/accounts/codex/pasted.json")" = "account-pasted"

jq '.tokens.account_id = "account-clipboard" |
    .tokens.access_token = "access-clipboard" |
    .tokens.refresh_token = "refresh-clipboard"' \
  "$AIC_CODEX_HOME/auth.json" >"$TMP/clipboard-auth.json"
cat >"$TMP/bin/pbpaste" <<SH
#!/usr/bin/env bash
cat "$TMP/clipboard-auth.json"
SH
chmod +x "$TMP/bin/pbpaste"
printf 'p' | import_codex_auth_json clipboard >/dev/null
test "$(jq -r '.tokens.account_id' "$AIC_DATA_DIR/accounts/codex/clipboard.json")" = "account-clipboard"

cat >"$TMP/clipboard-auth.json" <<'JSON'
{
  "auth_mode": "chatgpt",
  "OPENAI_API_KEY": null,
  "tokens": {
    "id_token": "header.eyJlbWFpbCI6ImNsaXBib2FyZC1yZXBhaXJAZXhhbXBsZS5jb20ifQ.signature",
    "access_token": "access-
clipboard-
repair",
    "refresh_token": "refresh-
clipboard-
repair",
    "account_id": "account-clipboard-repair"
  },
  "last_refresh": "2026-06-15T00:00:00Z"
}
JSON
repair_output="$(printf 'p' | import_codex_auth_json clipboardrepair 2>&1 >/dev/null)"
assert_contains "$repair_output" "Repaired clipboard JSON by removing raw control characters inside quoted strings."
test "$(jq -r '.tokens.access_token' "$AIC_DATA_DIR/accounts/codex/clipboardrepair.json")" = "access-clipboard-repair"
test "$(jq -r '.tokens.refresh_token' "$AIC_DATA_DIR/accounts/codex/clipboardrepair.json")" = "refresh-clipboard-repair"

cat >"$TMP/clipboard-auth.json" <<'JSON'
{
  "tokens": {
    "access_token": "secret-access-token
JSON
if output="$(printf 'p' | import_codex_auth_json badclipboard 2>&1)"; then
  printf 'Expected bad clipboard JSON to fail\n' >&2
  exit 1
fi
assert_contains "$output" "JSON parse failed (clipboard)."
assert_contains "$output" "jq error:"
assert_contains "$output" "Raw clipboard saved for local inspection:"
assert_contains "$output" "Diagnosis: token lines are missing closing quotes."
assert_contains "$output" "\"access_token\": \"[redacted]"
test -f "$AIC_DATA_DIR/runtime/last-invalid-codex-clipboard.txt"
assert_contains "$(cat "$AIC_DATA_DIR/runtime/last-invalid-codex-clipboard.txt")" "secret-access-token"
test ! -f "$AIC_DATA_DIR/accounts/codex/badclipboard.json"

{
  printf '\033[200~'
  jq '.tokens.account_id = "account-bracketed-paste" |
      .tokens.access_token = "access-bracketed-paste" |
      .tokens.refresh_token = "refresh-bracketed-paste"' \
    "$AIC_CODEX_HOME/auth.json"
  printf '\033[201~'
} | import_codex_auth_json bracketedpaste >/dev/null
test "$(jq -r '.tokens.account_id' "$AIC_DATA_DIR/accounts/codex/bracketedpaste.json")" = "account-bracketed-paste"

long_token="$(printf 'x%.0s' $(seq 1 20000))"
jq -c --arg token "$long_token" \
  '.tokens.account_id = "account-long-paste" |
   .tokens.access_token = $token |
   .tokens.refresh_token = $token' \
  "$AIC_CODEX_HOME/auth.json" | import_codex_auth_json longpaste >/dev/null
test "$(jq -r '.tokens.access_token | length' "$AIC_DATA_DIR/accounts/codex/longpaste.json")" = "20000"

if printf 'q\n' | import_codex_auth_json cancelled >/dev/null 2>&1; then
  printf 'Expected paste import cancellation to return non-zero\n' >&2
  exit 1
fi
test ! -f "$AIC_DATA_DIR/accounts/codex/cancelled.json"

if printf '{\n' | import_codex_auth_json incomplete >/dev/null 2>&1; then
  printf 'Expected incomplete paste import to return non-zero\n' >&2
  exit 1
fi
test ! -f "$AIC_DATA_DIR/accounts/codex/incomplete.json"

cat >"$TMP/bin/codex" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "login" ]]; then
  mkdir -p "$CODEX_HOME"
  printf '%s\n' "$*" >"$CODEX_HOME/login-args.txt"
  cat >"$CODEX_HOME/auth.json" <<'JSON'
{
  "auth_mode": "chatgpt",
  "OPENAI_API_KEY": null,
  "tokens": {
    "id_token": "header.eyJlbWFpbCI6ImJyb3dzZXJAZXhhbXBsZS5jb20ifQ.signature",
    "access_token": "access-browser",
    "refresh_token": "refresh-browser",
    "account_id": "account-browser"
  },
  "last_refresh": "2026-06-15T00:00:00Z"
}
JSON
  exit 0
fi
printf 'unexpected codex command: %s\n' "$*" >&2
exit 1
SH
chmod +x "$TMP/bin/codex"

login_codex_browser browser --device-auth >/dev/null
test -f "$AIC_DATA_DIR/accounts/codex/browser.json"
test "$(jq -r '.tokens.account_id' "$AIC_DATA_DIR/accounts/codex/browser.json")" = "account-browser"
test "$(jq -r '.active_codex_account' "$AIC_DATA_DIR/state.json")" = "company"
test "$(jq -r '.tokens.account_id' "$AIC_CODEX_HOME/auth.json")" = "account-company"

switch_codex_impl personal >/dev/null
test "$(jq -r '.tokens.account_id' "$AIC_CODEX_HOME/auth.json")" = "account-personal"

cat >"$TMP/bin/pgrep" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *codex* ]]; then
  printf '100 node /opt/homebrew/bin/codex\n'
  printf '101 /opt/homebrew/lib/node_modules/@openai/codex/vendor/bin/codex\n'
  exit 0
fi
exit 1
SH
chmod +x "$TMP/bin/pgrep"
cat >"$TMP/bin/ps" <<'SH'
#!/usr/bin/env bash
cat <<'OUT'
100 1 ttys001 S 0.0 01:15 node /opt/homebrew/bin/codex
101 100 ttys001 S 0.0 01:15 /opt/homebrew/lib/node_modules/@openai/codex/vendor/bin/codex
102 101 ttys001 S 0.0 00:30 /Applications/ChatGPT.app/Contents/Resources/cua_node/bin/node_repl
OUT
SH
chmod +x "$TMP/bin/ps"
mkdir -p "$HOME/project" "$TMP/sessions"
idle_rollout="$TMP/sessions/idle-rollout.jsonl"
cat >"$idle_rollout" <<JSONL
{"type":"session_meta","payload":{"cwd":"$HOME/project"}}
{"type":"event_msg","payload":{"type":"task_started"}}
{"type":"event_msg","payload":{"type":"task_complete"}}
JSONL
cat >"$TMP/bin/lsof" <<SH
#!/usr/bin/env bash
case " \$* " in
  *" -p 101 "*) printf 'p101\\nn$idle_rollout\\n' ;;
  *" -p 100 "*) printf 'p100\\nfcwd\\nn$HOME/project\\n' ;;
esac
SH
chmod +x "$TMP/bin/lsof"
kill_log="$TMP/kill.log"
output="$(AIC_TEST_KILL_LOG="$kill_log" AIC_TEST_STILL_ALIVE_PIDS="101" AIC_KILL_GRACE_SECONDS=0 \
  switch_codex_impl company 2>&1)"
assert_contains "$output" "Codex sessions are currently open"
assert_contains "$output" "IDLE    Terminal / CLI"
assert_contains "$output" "Project: ~/project"
assert_contains "$output" "Tools: browser control"
assert_contains "$output" "1 session(s): 0 working, 1 idle"
test "$(jq -r '.tokens.account_id' "$AIC_CODEX_HOME/auth.json")" = "account-company"
grep -q '^TERM 102$' "$kill_log"
grep -q '^TERM 101$' "$kill_log"
grep -q '^TERM 100$' "$kill_log"
grep -q '^KILL 101$' "$kill_log"
mock_no_codex_processes
switch_codex_impl personal >/dev/null

cat >"$TMP/bin/pgrep" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *codex* ]]; then
  printf '23456 /Users/test/.vscode/extensions/openai.chatgpt-test/bin/macos-aarch64/codex app-server --analytics-default-enabled\n'
  printf '26591 /Users/test/Library/Application Support/Zed/node/cache/codex app-server\n'
  exit 0
fi
exit 1
SH
chmod +x "$TMP/bin/pgrep"
cat >"$TMP/bin/ps" <<'SH'
#!/usr/bin/env bash
cat <<'OUT'
23456 900 ?? S 0.0 02:30 /Users/test/.vscode/extensions/openai.chatgpt-test/bin/macos-aarch64/codex app-server --analytics-default-enabled
23457 23456 ?? S 0.0 00:10 npm exec @playwright/mcp@latest
23458 23456 ?? S 2.0 00:08 /opt/tools/codex-code-mode-host
26591 901 ?? S 0.0 05:20 /Users/test/Library/Application Support/Zed/node/cache/codex app-server
OUT
SH
chmod +x "$TMP/bin/ps"
working_rollout="$TMP/sessions/working-rollout.jsonl"
cat >"$working_rollout" <<JSONL
{"type":"session_meta","payload":{"cwd":"$HOME/project"}}
{"type":"event_msg","payload":{"type":"task_started"}}
JSONL
cat >"$TMP/bin/lsof" <<SH
#!/usr/bin/env bash
case " \$* " in
  *" -p 23456 "*) printf 'p23456\\nn$working_rollout\\n' ;;
  *" -p 26591 "*) printf 'p26591\\nn$idle_rollout\\n' ;;
esac
SH
chmod +x "$TMP/bin/lsof"
output="$(switch_codex_impl company 2>&1)"
assert_contains "$output" "WORKING VS Code extension"
assert_contains "$output" "IDLE    Zed extension"
assert_contains "$output" "State: unfinished agent turn"
assert_contains "$output" "Tools: Playwright MCP, code-mode host"
assert_contains "$output" "2 session(s): 1 working, 1 idle"
test "$(jq -r '.tokens.account_id' "$AIC_CODEX_HOME/auth.json")" = "account-company"
mock_no_codex_processes
switch_codex_impl personal >/dev/null

touch "$TMP/not-a-codex-home"
if ( CODEX_HOME_DIR="$TMP/not-a-codex-home" switch_codex_impl company ) >/dev/null 2>&1; then
  printf 'Expected account switch to fail when Codex home is not writable\n' >&2
  exit 1
fi
test "$(jq -r '.active_codex_account' "$AIC_DATA_DIR/state.json")" = "personal"

output="$(codex_names)"
assert_contains "$output" "personal"
assert_contains "$output" "company"

jq -n '{
  claudeAiOauth:{
    accessToken:"claude-test-token",
    refreshToken:"claude-refresh-token",
    expiresAt:4102444800000,
    scopes:["user:inference","user:profile"]
  },
  organizationUuid:"org-personal",
  created_at:"2026-01-01T00:00:00Z"
}' >"$AIC_DATA_DIR/accounts/claude/personal.json"
chmod 600 "$AIC_DATA_DIR/accounts/claude/personal.json"
test "$(jq -r '.claudeAiOauth.refreshToken' "$AIC_DATA_DIR/accounts/claude/personal.json")" = "claude-refresh-token"

output="$("$ROOT/bin/aic" status)"
assert_contains "$output" "CODEX"
assert_contains "$output" "CLAUDE"

cat >"$TMP/bin/codex" <<'SH'
#!/usr/bin/env bash
while IFS= read -r line; do
  id="$(jq -r '.id // empty' <<<"$line")"
  if [[ "$id" == "1" ]]; then
    printf '%s\n' '{"id":1,"result":{"userAgent":"mock","codexHome":"/tmp","platformFamily":"unix","platformOs":"macos"}}'
  elif [[ "$id" == "2" ]]; then
    if [[ "${AIC_TEST_CODEX_WEEKLY_PRIMARY:-}" == "1" ]]; then
      printf '%s\n' '{"id":2,"result":{"rateLimits":{"limitId":"codex","planType":"plus","primary":{"usedPercent":2,"windowDurationMins":10080,"resetsAt":1781603429},"secondary":null}}}'
    else
      printf '%s\n' '{"id":2,"result":{"rateLimits":{"limitId":"codex","planType":"plus","primary":{"usedPercent":12,"windowDurationMins":300,"resetsAt":1781506075},"secondary":{"usedPercent":34,"windowDurationMins":10080,"resetsAt":1781603429}}}}'
    fi
  fi
done
SH
chmod +x "$TMP/bin/codex"

"$ROOT/bin/aic" refresh codex personal
test "$(jq -r '.limits.five_hour.remaining_percent' "$AIC_DATA_DIR/usage/codex-personal.json")" = "88"
test "$(jq -r '.limits.weekly.remaining_percent' "$AIC_DATA_DIR/usage/codex-personal.json")" = "66"

# A running Codex session and a fresh AIC login can have different tokens.
stored="$(codex_account_file personal)"
live="$AIC_CODEX_HOME/auth.json"
cp "$live" "$TMP/original-auth"
jq '.last_refresh="2026-06-16T00:00:00Z" | .tokens.access_token="live-new"' "$stored" >"$live"
refresh_codex_account personal background
cmp "$stored" "$live"
jq '.last_refresh="2026-06-17T00:00:00Z" | .tokens.access_token="stored-new"' "$live" >"$stored"
refresh_codex_account personal
test "$(jq -r .tokens.access_token "$live")" = live-new
sync_active_codex
test "$(jq -r .tokens.access_token "$stored")" = stored-new
cp "$TMP/original-auth" "$live"
cp "$live" "$stored"

AIC_TEST_CODEX_WEEKLY_PRIMARY=1 "$ROOT/bin/aic" refresh codex personal
test "$(jq -r '.limits.five_hour.used_percent' "$AIC_DATA_DIR/usage/codex-personal.json")" = "null"
test "$(jq -r '.limits.weekly.remaining_percent' "$AIC_DATA_DIR/usage/codex-personal.json")" = "98"

test "$(score_account codex personal | cut -f2)" -gt 0
usage_path="$(usage_file codex personal)"
jq '.limits.weekly.duration_minutes=43200 | .limits.weekly.resets_at_epoch=(now+30*86400|floor)' "$usage_path" >"$TMP/month"
cp "$TMP/month" "$usage_path"
test "$(quota_period "$usage_path")" = 30d
test "$(weekly_pace codex personal | cut -f4)" = 3
assert_contains "$("$ROOT/bin/aic" doctor)" "30d quota"
config_set monitor.codex.enabled false >/dev/null
config_set monitor.claude.enabled false >/dev/null
refresh_all background >/dev/null 2>&1 || true
test "$(jq .total "$REFRESH_STATUS_FILE")" = 0
cmp "$TMP/month" "$usage_path"
config_set monitor.codex.enabled true >/dev/null
config_set monitor.claude.enabled true >/dev/null
AIC_TEST_CODEX_WEEKLY_PRIMARY=1 "$ROOT/bin/aic" refresh codex personal

jq '.account = "company" |
    .limits.five_hour.used_percent = 1 |
    .limits.five_hour.remaining_percent = 99 |
    .limits.five_hour.resets_at_epoch = 1781506075 |
    .limits.weekly.used_percent = 1 |
    .limits.weekly.resets_at_epoch = 1781603429' \
  "$AIC_DATA_DIR/usage/codex-personal.json" >"$AIC_DATA_DIR/usage/codex-company.json"
output="$(print_codex_recommendations)"
assert_contains "$output" "Best now: company"
assert_contains "$output" "★ best"
assert_contains "$output" "weekly usage is low"
assert_contains "$output" "5h usage is low"

switch_codex_impl company >/dev/null
"$ROOT/bin/aic" refresh codex personal
test "$(jq -r '.tokens.account_id' "$AIC_CODEX_HOME/auth.json")" = "account-company"
test "$(jq -r '.active_codex_account' "$AIC_DATA_DIR/state.json")" = "company"

legacy_bin="$TMP/legacy-bin"
legacy_app="$TMP/legacy-app"
mkdir -p "$legacy_bin"
AIC_APP_DIR="$legacy_app" AIC_INSTALL_DIR="$legacy_bin" "$ROOT/install.sh" >/dev/null
rm -f "$legacy_bin/aic"
cp "$legacy_app/bin/aic" "$legacy_bin/aic"
chmod +x "$legacy_bin/aic"
AIC_APP_DIR="$legacy_app" "$legacy_bin/aic" refresh codex personal
test "$(jq -r '.limits.five_hour.remaining_percent' "$AIC_DATA_DIR/usage/codex-personal.json")" = "88"

cat >"$TMP/bin/curl" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *"https://platform.claude.com/v1/oauth/token"* ]]; then
  printf '%s' '{"access_token":"new-usage-token","refresh_token":"new-usage-refresh","expires_in":28800,"refresh_token_expires_in":2592000,"scope":"user:inference user:profile user:sessions:claude_code user:mcp_servers user:file_upload","token_type":"Bearer","account":{"organization":{"uuid":"usage-org-new"}}}'
  [[ "$*" == *"%{http_code}"* ]] && printf '\n200'
elif [[ "$*" == *"/api/oauth/usage"* ]]; then
  printf '%s\n' '{"five_hour":{"utilization":4,"resets_at":"2026-06-15T06:49:59Z"},"seven_day":{"utilization":13,"resets_at":"2026-06-20T07:59:59Z"}}'
fi
SH
chmod +x "$TMP/bin/curl"

"$ROOT/bin/aic" refresh claude personal
test "$(jq -r '.source' "$AIC_DATA_DIR/usage/claude-personal.json")" = "usage_endpoint"
test "$(jq -r '.limits.five_hour.remaining_percent' "$AIC_DATA_DIR/usage/claude-personal.json")" = "96"
test "$(jq -r '.limits.weekly.remaining_percent' "$AIC_DATA_DIR/usage/claude-personal.json")" = "87"

# Claude's usage endpoint can return five_hour: null (no 5h window). That is a
# valid response: weekly alone must be recorded, scored and recommended.
cp "$TMP/bin/curl" "$TMP/curl-two-windows"
cat >"$TMP/bin/curl" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *"/api/oauth/usage"* ]]; then
  printf '%s\n' '{"five_hour":null,"seven_day":{"utilization":11,"resets_at":"2026-06-20T07:59:59Z"}}'
fi
SH
chmod +x "$TMP/bin/curl"
"$ROOT/bin/aic" refresh claude personal
test "$(jq -r '.status' "$AIC_DATA_DIR/usage/claude-personal.json")" = "ok"
test "$(jq -r '.limits.five_hour.used_percent' "$AIC_DATA_DIR/usage/claude-personal.json")" = "null"
test "$(jq -r '.limits.five_hour.remaining_percent' "$AIC_DATA_DIR/usage/claude-personal.json")" = "null"
test "$(jq -r '.limits.weekly.used_percent' "$AIC_DATA_DIR/usage/claude-personal.json")" = "11"
score="$(score_account claude personal | cut -f2)"
[[ "$score" -gt 0 ]] || { printf 'null-5h Claude account was blocked (score %s)\n' "$score" >&2; exit 1; }
output="$(print_claude_recommendation_bar)"
assert_contains "$output" "weekly usage is low"
[[ "$output" != *"5h"* && "$output" != *"refresh usage first"* ]] || { printf '%s\n' "$output" >&2; exit 1; }
# Errors (e.g. 429) are still errors.
cat >"$TMP/bin/curl" <<'SH'
#!/usr/bin/env bash
[[ "$*" == *"/api/oauth/usage"* ]] && printf '%s\n' '{"error":{"type":"rate_limit_error","message":"Rate limited. Please try again later."}}'
SH
"$ROOT/bin/aic" refresh claude personal >/dev/null 2>&1 || true
test "$(jq -r '.status' "$AIC_DATA_DIR/usage/claude-personal.json")" = "error"
jq -e '.retry.kind=="rate-limit"' "$AIC_DATA_DIR/usage/claude-personal.json" >/dev/null
printf '#!/bin/sh\necho 429\n' >"$TMP/bin/curl"
"$ROOT/bin/aic" refresh claude personal || true
jq -e '.retry.kind=="rate-limit" and .retry.attempt==2' "$AIC_DATA_DIR/usage/claude-personal.json" >/dev/null
printf '#!/bin/sh\nexit 28\n' >"$TMP/bin/curl"
if "$ROOT/bin/aic" refresh claude personal; then echo "Timeout recorded as success"; exit 1; fi
jq -e '.status == "error" and (.error | contains("network"))' "$AIC_DATA_DIR/usage/claude-personal.json" >/dev/null
output="$(print_claude_recommendations)"
assert_contains "$output" "No Claude account recommended"
[[ "$output" != *"★ best"* ]]
mv "$TMP/curl-two-windows" "$TMP/bin/curl"
"$ROOT/bin/aic" refresh claude personal
test "$(jq -r '.limits.five_hour.remaining_percent' "$AIC_DATA_DIR/usage/claude-personal.json")" = "96"

jq -e '.status=="ok" and (has("retry") | not)' "$AIC_DATA_DIR/usage/claude-personal.json" >/dev/null
# Smart Retry uses the usage cache so that independent invocations agree.
(
  CODEX_ACCOUNTS_DIR="$TMP/retry-codex"
  CLAUDE_ACCOUNTS_DIR="$TMP/retry-claude"
  USAGE_DIR="$TMP/retry-usage"
  REFRESH_STATUS_FILE="$TMP/retry-status"
  mkdir -p "$CODEX_ACCOUNTS_DIR" "$CLAUDE_ACCOUNTS_DIR" "$USAGE_DIR"
  touch "$CLAUDE_ACCOUNTS_DIR/one.json" "$CODEX_ACCOUNTS_DIR/two.json"
  sync_live_claude_to_store() { :; }
  reconcile_active_claude() { :; }
  refresh_claude_account() { touch "$TMP/probed-claude"; }
  refresh_codex_account() { touch "$TMP/probed-codex"; }
  one="$(usage_file claude one)"
  two="$(usage_file codex two)"
  write_error_usage claude one "Token expired and refresh failed (HTTP 400: Refresh token expired)."
  write_error_usage codex two "Token expired and refresh failed (HTTP 503)"
  test "$(retry_hold claude one)" = "paused until re-login"
  test "$(retry_hold codex two)" = "retry in 1m"
  write_error_usage codex two "network timeout"
  test "$(retry_hold codex two)" = "retry in 2m"
  refresh_all background >/dev/null
  jq -e '.done==2 and .skipped==2 and .failures==0 and .ok==0' "$REFRESH_STATUS_FILE" >/dev/null
  test ! -e "$TMP/probed-claude"
  test ! -e "$TMP/probed-codex"
  jq '.checked_at=((now-121)|floor|todateiso8601)' "$two" >"$TMP/aged"
  mv "$TMP/aged" "$two"
  refresh_all background >/dev/null
  test -f "$TMP/probed-codex"
  test ! -e "$TMP/probed-claude"
  jq -e '.skipped==1 and .ok==1' "$REFRESH_STATUS_FILE" >/dev/null
  touch -t 200001010101 "$one"
  if retry_hold claude one; then echo "Updated account was blocked"; exit 1; fi
  write_error_usage codex two "HTTP 429"
  test "$(retry_hold codex two)" = "retry in 15m"
  for n in 1 2 3 4 5 6 7; do write_error_usage codex two "Rate limited"; done
  test "$(retry_hold codex two)" = "retry in 1h 0m"
  write_error_usage claude one "OAuth authentication is currently not allowed for this organization."
  jq 'del(.retry)' "$one" >"$TMP/legacy-error"
  mv "$TMP/legacy-error" "$one"
  test "$(retry_hold claude one)" = "retry in 24h 0m"
  test "$(retry_kind <<<token_expired)" = retry
  test "$(retry_kind <<<invalid_grant)" = re-login
)

# Expired Claude OAuth access tokens are refreshed before probing
# /api/oauth/usage, then the rotated refresh chain is synced back atomically.
expired_usage_ms=$(( ($(date +%s) - 3600) * 1000 ))
jq -n \
  --argjson exp "$expired_usage_ms" \
  '{claudeAiOauth:{accessToken:"old-usage-token",refreshToken:"old-usage-refresh",expiresAt:$exp,scopes:["user:inference","user:profile"]},organizationUuid:"usage-org",created_at:"2026-01-01T00:00:00Z"}' \
  >"$AIC_DATA_DIR/accounts/claude/usage-expired.json"
"$ROOT/bin/aic" refresh claude usage-expired
test "$(jq -r '.claudeAiOauth.accessToken' "$AIC_DATA_DIR/accounts/claude/usage-expired.json")" = "new-usage-token"
test "$(jq -r '.claudeAiOauth.refreshToken' "$AIC_DATA_DIR/accounts/claude/usage-expired.json")" = "new-usage-refresh"
test "$(jq -r '.organizationUuid' "$AIC_DATA_DIR/accounts/claude/usage-expired.json")" = "usage-org-new"
test "$(jq -r '.status' "$AIC_DATA_DIR/usage/claude-usage-expired.json")" = "ok"
remove_claude usage-expired >/dev/null

# Claude recommendation/scoring — parity with Codex. Add a heavily-used second
# account; the lightly-used one must win and be marked best.
jq -n '{
  claudeAiOauth:{accessToken:"claude-work-token",refreshToken:"claude-work-refresh",expiresAt:4102444800000,scopes:["user:inference","user:profile"]},
  organizationUuid:"org-work",
  created_at:"2026-01-01T00:00:00Z"
}' >"$AIC_DATA_DIR/accounts/claude/work.json"
chmod 600 "$AIC_DATA_DIR/accounts/claude/work.json"
jq '.account = "work" |
    .limits.five_hour.used_percent = 82 |
    .limits.weekly.used_percent = 91 |
    .limits.five_hour.remaining_percent = 18 |
    .limits.weekly.remaining_percent = 9' \
  "$AIC_DATA_DIR/usage/claude-personal.json" >"$AIC_DATA_DIR/usage/claude-work.json"
output="$(print_claude_recommendations)"
assert_contains "$output" "Best now: personal"
assert_contains "$output" "★ best"
test "$(best_claude_recommendation | cut -f1)" = "personal"
rm -f "$AIC_DATA_DIR/accounts/claude/work.json" "$AIC_DATA_DIR/usage/claude-work.json"

# Account-kind classification: full OAuth login vs unsupported legacy token.
test "$(claude_account_kind personal)" = "oauth"
jq -n '{claudeAiOauth:{accessToken:"sk-ant-oat01-a",refreshToken:"sk-ant-ort01-r",expiresAt:0,scopes:["user:inference"]},organizationUuid:"o",created_at:"t"}' \
  > "$AIC_DATA_DIR/accounts/claude/oauthy.json"
jq -n '{token:"sk-ant-oat01-legacy",created_at:"t"}' >"$AIC_DATA_DIR/accounts/claude/legacy-token.json"
test "$(claude_account_kind oauthy)" = "oauth"
test "$(claude_account_kind legacy-token)" = "unsupported"
test "$(claude_oauth_names | grep -c '^oauthy$')" = "1"
test "$(claude_oauth_names | grep -c '^personal$')" = "1"
test "$(claude_oauth_names | grep -c '^legacy-token$')" = "0"
rm -f "$AIC_DATA_DIR/accounts/claude/oauthy.json" "$AIC_DATA_DIR/accounts/claude/legacy-token.json"

output="$("$ROOT/bin/aic" status)"
assert_contains "$output" "5-HOUR STATUS"
# Width comes from the real terminal (no AIC_COLUMNS): run under a pty.
if command -v script >/dev/null 2>&1; then
  pty_out="$(script -q /dev/null bash -c "stty cols 90; unset AIC_COLUMNS; '$ROOT/bin/aic' status" </dev/null 2>&1 | tr -d '\r')"
  assert_contains "$pty_out" "  ACCOUNT"
  case "$pty_out" in *"5-HOUR STATUS"*) printf 'ERROR: 90-column terminal got the wide layout\n' >&2; exit 1 ;; esac
fi
# Narrow terminals (split panes) get the compact layout.
compact="$(AIC_COLUMNS=80 "$ROOT/bin/aic" status)"
assert_contains "$compact" "ACCOUNT"
assert_contains "$compact" "█░░░░  12% 13:47"
if printf '%s\n' "$compact" | perl -CS -ne 's/\e\[[0-9;]*m//g; chomp; $bad = 1 if length($_) > 80; END { exit($bad ? 0 : 1) }'; then
  printf 'ERROR: compact status has a line wider than 80 columns\n' >&2
  exit 1
fi
assert_contains "$output" "[5h █░░░░░░░░░  12% → 13:47]"
assert_contains "$output" "13:49]"
assert_contains "$output" "Jun 20, 14:59]"
assert_contains "$output" "4% → 13:49"
assert_contains "$output" "13% → Jun 20, 14:59"
assert_contains "$(printf '%s\n' "$output" | rg '^CODEX')" "[5h █░░░░░░░░░  12% → 13:47]"

output="$("$ROOT/bin/aic" --help)"
assert_contains "$output" "AI Account Center"
assert_contains "$output" "aic update"
assert_contains "$output" "aic uninstall"

install_app="$TMP/install-app"
install_bin="$TMP/install-bin"
AIC_APP_DIR="$install_app" AIC_INSTALL_DIR="$install_bin" "$ROOT/install.sh" >/dev/null
test -x "$install_app/bin/aic"
test -x "$install_app/install.sh"
test -f "$install_app/lib/aic/_load.sh"
test -L "$install_bin/aic"
expected_version="$("$ROOT/bin/aic" version)"
test "$("$install_bin/aic" version)" = "$expected_version"

uninstall_data="$TMP/uninstall-data"
mkdir -p "$uninstall_data"
touch "$uninstall_data/keep.json"
AIC_DATA_DIR="$uninstall_data" AIC_APP_DIR="$install_app" AIC_INSTALL_DIR="$install_bin" "$install_bin/aic" uninstall --yes >/dev/null
test ! -e "$install_bin/aic"
test ! -d "$install_app"
test -f "$uninstall_data/keep.json"

output="$(printf 'q' | "$ROOT/bin/aic")"
assert_contains "$output" "refresh:"

rename_codex_account company company-renamed >/dev/null
test ! -f "$AIC_DATA_DIR/accounts/codex/company.json"
test -f "$AIC_DATA_DIR/accounts/codex/company-renamed.json"
test "$(jq -r '.tokens.account_id' "$AIC_DATA_DIR/accounts/codex/company-renamed.json")" = "account-company"

jq -n '{
  claudeAiOauth:{accessToken:"claude-rename-test",refreshToken:"claude-rename-refresh",expiresAt:4102444800000,scopes:["user:inference","user:profile"]},
  organizationUuid:"org-rename",
  created_at:"2026-01-01T00:00:00Z"
}' >"$AIC_DATA_DIR/accounts/claude/rename-src.json"
chmod 600 "$AIC_DATA_DIR/accounts/claude/rename-src.json"
rename_claude_account rename-src rename-dst >/dev/null
test ! -f "$AIC_DATA_DIR/accounts/claude/rename-src.json"
test -f "$AIC_DATA_DIR/accounts/claude/rename-dst.json"
test "$(jq -r '.claudeAiOauth.accessToken' "$AIC_DATA_DIR/accounts/claude/rename-dst.json")" = "claude-rename-test"
remove_claude rename-dst >/dev/null

remove_codex_impl company-renamed >/dev/null
test ! -f "$AIC_DATA_DIR/accounts/codex/company-renamed.json"
test "$(jq -r '.active_codex_account // empty' "$AIC_DATA_DIR/state.json")" = ""
test "$(jq -r '.tokens.account_id' "$AIC_CODEX_HOME/auth.json")" = "account-company"

# Claude account switch tests
# Create a full OAuth account (future expiresAt = not expired)
future_ms=$(( ($(date +%s) + 3600) * 1000 ))
oauth_blob="$(jq -n \
  --argjson exp "$future_ms" \
  '{claudeAiOauth:{accessToken:"sk-ant-oat01-test",refreshToken:"sk-ant-ort01-test",expiresAt:$exp,scopes:["user:inference"],subscriptionType:"pro",rateLimitTier:"default"},organizationUuid:"test-org-uuid",created_at:"2026-01-01T00:00:00Z"}')"
printf '%s\n' "$oauth_blob" >"$AIC_DATA_DIR/accounts/claude/switch-test.json"
chmod 600 "$AIC_DATA_DIR/accounts/claude/switch-test.json"

# Set up a fake live keychain file
CLAUDE_CRED_FILE="$TMP/claude-creds.json"
export CLAUDE_CRED_FILE
printf '{"claudeAiOauth":{"accessToken":"old-token","refreshToken":"old-rt","expiresAt":1000},"organizationUuid":"old-org","mcpOAuth":{"plugin:test":{"accessToken":"mcp-token"}}}\n' >"$CLAUDE_CRED_FILE"

# Switch to the new account
switch_claude_impl switch-test >/dev/null

# Verify: accessToken and orgUuid updated, mcpOAuth preserved
test "$(jq -r '.claudeAiOauth.accessToken' "$CLAUDE_CRED_FILE")" = "sk-ant-oat01-test"
test "$(jq -r '.organizationUuid' "$CLAUDE_CRED_FILE")" = "test-org-uuid"
test "$(jq -r '.mcpOAuth["plugin:test"].accessToken' "$CLAUDE_CRED_FILE")" = "mcp-token"
test "$(jq -r '.active_claude_account' "$AIC_DATA_DIR/state.json")" = "switch-test"

# The dashboard marks the active Claude account with ">" (same as Codex).
output="$("$ROOT/bin/aic" status)"
assert_contains "$output" "> switch-test"

# Claude credential lock: cooperates with Claude Code's ~/.claude.lock so a swap
# never interleaves with a running claude's token refresh.
test "$(claude_credentials_lock_dir)" = "$HOME/.claude.lock"
rm -rf "$(claude_credentials_lock_dir)"
with_claude_credentials_lock true
test ! -d "$(claude_credentials_lock_dir)"                 # released after use
# A stale lock (mtime > 10s old) is stolen, so a switch never blocks forever.
mkdir -p "$(claude_credentials_lock_dir)"
touch -t 200001010000 "$(claude_credentials_lock_dir)"
with_claude_credentials_lock bash -c "printf ran > '$TMP/lock-ran'"
test "$(cat "$TMP/lock-ran")" = "ran"                     # ran despite stale lock
test ! -d "$(claude_credentials_lock_dir)"                # released

# Verify expired token detection: create account with past expiresAt
past_ms=$(( ($(date +%s) - 3600) * 1000 ))
expired_blob="$(jq -n \
  --argjson exp "$past_ms" \
  '{claudeAiOauth:{accessToken:"sk-ant-oat01-expired",refreshToken:"sk-ant-ort01-expired",expiresAt:$exp,scopes:["user:inference"],subscriptionType:"pro",rateLimitTier:"default"},organizationUuid:"expired-org","created_at":"2026-01-01T00:00:00Z"}')"
printf '%s\n' "$expired_blob" >"$AIC_DATA_DIR/accounts/claude/expired-test.json"
chmod 600 "$AIC_DATA_DIR/accounts/claude/expired-test.json"

# Switching with expired token writes it to keychain and calls claude auth status;
# since there's no real claude, the refresh fails gracefully but switch still happens
switch_claude_impl expired-test >/dev/null 2>&1 || true
test "$(jq -r '.active_claude_account' "$AIC_DATA_DIR/state.json")" = "expired-test"

# Verify unsupported legacy token-only accounts cannot switch
jq -n '{token:"sk-ant-oat01-legacy",created_at:"t"}' >"$AIC_DATA_DIR/accounts/claude/legacy-token.json"
if ( switch_claude_impl legacy-token ) >/dev/null 2>&1; then
  printf 'ERROR: legacy token-only account should have failed switch\n' >&2
  exit 1
fi
remove_claude legacy-token >/dev/null

cat >"$TMP/bin/claude" <<'SH'
#!/usr/bin/env bash
if [[ "$1" == "auth" && "$2" == "login" && "$3" == "--claudeai" ]]; then
  cat >"$CLAUDE_CRED_FILE" <<'JSON'
{"claudeAiOauth":{"accessToken":"sk-ant-oat01-relogin","refreshToken":"sk-ant-ort01-relogin","expiresAt":4102444800000,"scopes":["user:inference"],"subscriptionType":"pro","rateLimitTier":"default"},"organizationUuid":"relogin-org"}
JSON
  exit 0
fi
exit 1
SH
chmod +x "$TMP/bin/claude"
hash -r

relogin_claude_oauth personal >/dev/null
test "$(jq -r '.claudeAiOauth.refreshToken' "$AIC_DATA_DIR/accounts/claude/personal.json")" = "sk-ant-ort01-relogin"
switch_claude_impl personal >/dev/null
test "$(jq -r '.active_claude_account' "$AIC_DATA_DIR/state.json")" = "personal"

# curl mock with a profile endpoint: the token prefix decides the account.
cat >"$TMP/bin/curl" <<'SH'
#!/usr/bin/env bash
all="$*"
token="${all#*Bearer }"; token="${token%% *}"
if [[ "$all" == *"https://platform.claude.com/v1/oauth/token"* ]]; then
  if [[ "$all" == *"dead-rt"* ]]; then
    printf '%s' '{"error":"invalid_grant","error_description":"Refresh token not found or invalid"}'
    printf '\n400'
    exit 0
  fi
  printf '%s' '{"access_token":"new-usage-token","refresh_token":"new-usage-refresh","expires_in":28800,"scope":"user:inference user:profile","account":{"organization":{"uuid":"usage-org-new"}}}'
  [[ "$all" == *"%{http_code}"* ]] && printf '\n200'
elif [[ "$all" == *"/api/oauth/profile"* ]]; then
  case "$token" in
    a-*) uuid=uuid-a email=alpha@example.com ;;
    b-*|new-usage-token) uuid=uuid-b email=beta@example.com ;;
    g-*) uuid=uuid-g email=gamma.user@example.com ;;
    *) [[ "$all" == *"%{http_code}"* ]] && printf '401'; exit 0 ;;
  esac
  if [[ "$all" == *"%{http_code}"* ]]; then printf '200'; else
    printf '{"account":{"uuid":"%s","email":"%s"},"organization":{"uuid":"org"}}' "$uuid" "$email"; fi
elif [[ "$all" == *"/api/oauth/usage"* ]]; then
  printf '%s\n' '{"five_hour":{"utilization":4,"resets_at":"2026-06-15T06:49:59Z"},"seven_day":{"utilization":13,"resets_at":"2026-06-20T07:59:59Z"}}'
fi
SH
chmod +x "$TMP/bin/curl"

# Two-account switching keeps both refresh chains alive: tokens the live client
# rotated are written back to the outgoing account, and Claude Code's identity
# (~/.claude.json oauthAccount) follows the swap.
far_ms=4102444800000
jq -n --argjson exp "$far_ms" '{claudeAiOauth:{accessToken:"a-at-1",refreshToken:"a-rt-1",expiresAt:($exp - 10)},organizationUuid:"org-a",oauthAccount:{accountUuid:"uuid-a",emailAddress:"alpha@example.com"},created_at:"t"}' \
  >"$AIC_DATA_DIR/accounts/claude/alpha.json"
jq -n --argjson exp "$far_ms" '{claudeAiOauth:{accessToken:"b-at-1",refreshToken:"b-rt-1",expiresAt:$exp},organizationUuid:"org-b",oauthAccount:{accountUuid:"uuid-b",emailAddress:"beta@example.com"},created_at:"t"}' \
  >"$AIC_DATA_DIR/accounts/claude/beta.json"
printf '{"theme":"dark","oauthAccount":{"accountUuid":"uuid-x","emailAddress":"x@example.com"}}\n' >"$HOME/.claude.json"
switch_claude_impl alpha >/dev/null 2>&1
test "$(jq -r '.oauthAccount.accountUuid' "$HOME/.claude.json")" = "uuid-a"
test "$(jq -r '.theme' "$HOME/.claude.json")" = "dark"
# Claude Code rotates alpha's tokens in the keychain while it is live…
jq --argjson exp "$far_ms" '.claudeAiOauth.accessToken = "a-at-2" | .claudeAiOauth.refreshToken = "a-rt-2" | .claudeAiOauth.expiresAt = $exp' \
  "$CLAUDE_CRED_FILE" >"$CLAUDE_CRED_FILE.tmp" && mv "$CLAUDE_CRED_FILE.tmp" "$CLAUDE_CRED_FILE"
switch_claude_impl beta >/dev/null 2>&1
# …and switching away saves them, so switching back uses the live chain.
test "$(jq -r '.claudeAiOauth.refreshToken' "$AIC_DATA_DIR/accounts/claude/alpha.json")" = "a-rt-2"
test "$(jq -r '.claudeAiOauth.refreshToken' "$CLAUDE_CRED_FILE")" = "b-rt-1"
test "$(jq -r '.oauthAccount.accountUuid' "$HOME/.claude.json")" = "uuid-b"
test "$(jq -r '.active_claude_account' "$AIC_DATA_DIR/state.json")" = "beta"
switch_claude_impl alpha >/dev/null 2>&1
test "$(jq -r '.claudeAiOauth.refreshToken' "$CLAUDE_CRED_FILE")" = "a-rt-2"
# Switching to the account that is already live is a no-op.
switch_claude_impl alpha >/dev/null 2>&1
test "$(jq -r '.claudeAiOauth.refreshToken' "$CLAUDE_CRED_FILE")" = "a-rt-2"

# A live login that was never added is auto-saved (named from its email) before
# a switch overwrites it, instead of being lost.
printf '{"claudeAiOauth":{"accessToken":"g-at","refreshToken":"g-rt","expiresAt":%s}}\n' "$far_ms" >"$CLAUDE_CRED_FILE"
printf '{"oauthAccount":{"accountUuid":"uuid-g","emailAddress":"gamma.user@example.com"}}\n' >"$HOME/.claude.json"
reconcile_active_claude
test "$(jq -r '.active_claude_account // empty' "$AIC_DATA_DIR/state.json")" = "alpha"   # alpha.json still exists
switch_claude_impl beta >/dev/null 2>&1
test "$(jq -r '.claudeAiOauth.refreshToken' "$AIC_DATA_DIR/accounts/claude/gamma.user.json")" = "g-rt"
test "$(jq -r '.oauthAccount.accountUuid' "$AIC_DATA_DIR/accounts/claude/gamma.user.json")" = "uuid-g"
# A target whose saved login is dead is refused, and the current login stays.
jq -n --argjson exp "$far_ms" '{claudeAiOauth:{accessToken:"d-at",refreshToken:"dead-rt",expiresAt:1000},organizationUuid:"org-d",created_at:"t"}' \
  >"$AIC_DATA_DIR/accounts/claude/delta.json"
before="$(cat "$CLAUDE_CRED_FILE")"
if ( switch_claude_impl delta ) >/dev/null 2>&1; then
  printf 'ERROR: switching to a dead Claude login should be refused\n' >&2
  exit 1
fi
test "$(cat "$CLAUDE_CRED_FILE")" = "$before"
test "$(jq -r '.active_claude_account' "$AIC_DATA_DIR/state.json")" = "beta"
# A valid-looking but revoked access token (profile 401) with a dead refresh token too.
jq '.claudeAiOauth.expiresAt = 4102444800000' "$AIC_DATA_DIR/accounts/claude/delta.json" >"$TMP/d.tmp" && mv "$TMP/d.tmp" "$AIC_DATA_DIR/accounts/claude/delta.json"
if ( switch_claude_impl delta ) >/dev/null 2>&1; then
  printf 'ERROR: switching to a revoked Claude login should be refused\n' >&2
  exit 1
fi
test "$(cat "$CLAUDE_CRED_FILE")" = "$before"
rm -f "$AIC_DATA_DIR/accounts/claude/delta.json"
# ~/.claude.json naming the wrong account (a running client rewrote it) never
# causes the live tokens to be saved into that account.
printf '{"oauthAccount":{"accountUuid":"uuid-a"}}\n' >"$HOME/.claude.json"
jq '.claudeAiOauth.refreshToken = "b-rt-rotated" | .claudeAiOauth.accessToken = "b-at-rotated"' "$CLAUDE_CRED_FILE" >"$CLAUDE_CRED_FILE.tmp" && mv "$CLAUDE_CRED_FILE.tmp" "$CLAUDE_CRED_FILE"
test "$(sync_live_claude_to_store 2>/dev/null)" = "beta"
test "$(jq -r '.claudeAiOauth.refreshToken' "$AIC_DATA_DIR/accounts/claude/alpha.json")" = "a-rt-2"
test "$(jq -r '.claudeAiOauth.refreshToken' "$AIC_DATA_DIR/accounts/claude/beta.json")" = "b-rt-rotated"
printf '{"oauthAccount":{"accountUuid":"uuid-b"}}\n' >"$HOME/.claude.json"
# Importing a login that is already stored under another name is refused.
if ( save_current_claude_oauth beta-dupe ) >/dev/null 2>&1; then
  printf 'ERROR: duplicate Claude login should not be saved twice\n' >&2
  exit 1
fi

# Usage for the live account: an expired token is refreshed AND written back to
# the keychain, so the running Claude Code never holds a used refresh token.
jq '.claudeAiOauth.expiresAt = 1000' "$CLAUDE_CRED_FILE" >"$CLAUDE_CRED_FILE.tmp" && mv "$CLAUDE_CRED_FILE.tmp" "$CLAUDE_CRED_FILE"
jq '.claudeAiOauth.expiresAt = 1000' "$AIC_DATA_DIR/accounts/claude/beta.json" >"$TMP/beta.tmp" && mv "$TMP/beta.tmp" "$AIC_DATA_DIR/accounts/claude/beta.json"
refresh_claude_account beta
test "$(jq -r '.status' "$AIC_DATA_DIR/usage/claude-beta.json")" = "ok"
test "$(jq -r '.claudeAiOauth.refreshToken' "$CLAUDE_CRED_FILE")" = "new-usage-refresh"
test "$(jq -r '.claudeAiOauth.refreshToken' "$AIC_DATA_DIR/accounts/claude/beta.json")" = "new-usage-refresh"
# A non-live account's refresh must leave the keychain alone.
jq '.claudeAiOauth.expiresAt = 1000' "$AIC_DATA_DIR/accounts/claude/alpha.json" >"$TMP/alpha.tmp" && mv "$TMP/alpha.tmp" "$AIC_DATA_DIR/accounts/claude/alpha.json"
jq '.claudeAiOauth.refreshToken = "beta-live-rt"' "$CLAUDE_CRED_FILE" >"$CLAUDE_CRED_FILE.tmp" && mv "$CLAUDE_CRED_FILE.tmp" "$CLAUDE_CRED_FILE"
refresh_claude_account alpha
test "$(jq -r '.claudeAiOauth.refreshToken' "$CLAUDE_CRED_FILE")" = "beta-live-rt"
rm -f "$AIC_DATA_DIR/accounts/claude/"{alpha,beta,gamma.user}.json "$AIC_DATA_DIR/usage/claude-"{alpha,beta,gamma.user}.json "$HOME/.claude.json"
switch_claude_impl personal >/dev/null 2>&1

# Parallel-account session: "Run a profile session" candidate filter.
jq -n '{claudeAiOauth:{accessToken:"a",refreshToken:"r",expiresAt:0,scopes:[]},organizationUuid:"o-a",created_at:"t"}' \
  >"$AIC_DATA_DIR/accounts/claude/par-a.json"
jq -n '{claudeAiOauth:{accessToken:"a",refreshToken:"r",expiresAt:0,scopes:[]},created_at:"t"}' \
  >"$AIC_DATA_DIR/accounts/claude/par-b.json"
clear_active_claude_name
test "$(claude_account_kind par-a)" = "oauth"
test "$(claude_account_kind par-b)" = "oauth"
# both are candidates when not the global-active account
test "$(claude_parallel_candidates | grep -c '^par-a$')" = "1"
test "$(claude_parallel_candidates | grep -c '^par-b$')" = "1"
# a running account is NOT hidden (it stays a candidate, just flagged elsewhere)
register_claude_session par-a
test "$(claude_parallel_candidates | grep -c '^par-a$')" = "1"
# claude_account_in_session: a dead pid reports not-running and is pruned
printf '99999999' >"$(claude_session_pid_file par-b)"
claude_account_in_session par-b && { echo "FAIL: dead pid reported running"; exit 1; }
test ! -f "$(claude_session_pid_file par-b)"
# claude_account_in_session: a live NON-claude pid ($$ = bash) is not a claude session
test "$(cat "$(claude_session_pid_file par-a)")" = "$$"
claude_account_in_session par-a && { echo "FAIL: bash pid flagged as claude session"; exit 1; }
# the global-active account is never a parallel candidate
rm -f "$(claude_session_pid_file par-a)"
set_active_claude_name par-a
test "$(claude_parallel_candidates | grep -c '^par-a$')" = "0"
clear_active_claude_name

# launch_claude_parallel must seed Claude Code's credential profile, not pass
# credential material through env. ANTHROPIC_AUTH_TOKEN reports as API Usage
# Billing, and CLAUDE_CODE_OAUTH_TOKEN can be shadowed by macOS keychain state.
# The isolated, seeded config dir is the auth boundary for this terminal.
cat >"$TMP/bin/claude" <<'SH'
#!/usr/bin/env bash
printf 'ANTHROPIC_AUTH_TOKEN=%s\n' "${ANTHROPIC_AUTH_TOKEN:-}"
printf 'ANTHROPIC_API_KEY=%s\n' "${ANTHROPIC_API_KEY:-}"
printf 'ANTHROPIC_BASE_URL=%s\n' "${ANTHROPIC_BASE_URL:-}"
printf 'ANTHROPIC_MODEL=%s\n' "${ANTHROPIC_MODEL:-}"
printf 'CLAUDE_CODE_OAUTH_TOKEN=%s\n' "${CLAUDE_CODE_OAUTH_TOKEN:-}"
printf 'CLAUDE_CODE_API_KEY_FILE_DESCRIPTOR=%s\n' "${CLAUDE_CODE_API_KEY_FILE_DESCRIPTOR:-}"
printf 'CLAUDE_CONFIG_DIR=%s\n' "${CLAUDE_CONFIG_DIR:-}"
printf 'CLAUDE_CODE_USE_BEDROCK=%s\n' "${CLAUDE_CODE_USE_BEDROCK:-}"
printf 'CLAUDE_CODE_USE_VERTEX=%s\n' "${CLAUDE_CODE_USE_VERTEX:-}"
printf 'ANTHROPIC_VERTEX_PROJECT_ID=%s\n' "${ANTHROPIC_VERTEX_PROJECT_ID:-}"
printf 'CLOUD_ML_REGION=%s\n' "${CLOUD_ML_REGION:-}"
printf 'ARGS=%s\n' "$*"
SH
chmod +x "$TMP/bin/claude"
output="$(
  ANTHROPIC_AUTH_TOKEN=ambient-auth \
  ANTHROPIC_API_KEY=ambient-api \
  ANTHROPIC_BASE_URL=https://api.deepseek.com/anthropic \
  ANTHROPIC_MODEL=wrong-model \
  CLAUDE_CODE_OAUTH_TOKEN=ambient-claude-oauth \
  CLAUDE_CODE_API_KEY_FILE_DESCRIPTOR=3 \
  CLAUDE_CODE_USE_BEDROCK=1 \
  CLAUDE_CODE_USE_VERTEX=1 \
  ANTHROPIC_VERTEX_PROJECT_ID=ambient-project \
  CLOUD_ML_REGION=ambient-region \
  launch_claude_parallel par-a --print 2>/dev/null
)"
assert_contains "$output" "ANTHROPIC_AUTH_TOKEN="
assert_contains "$output" "ANTHROPIC_API_KEY="
assert_contains "$output" "ANTHROPIC_BASE_URL="
assert_contains "$output" "ANTHROPIC_MODEL="
assert_contains "$output" "CLAUDE_CODE_OAUTH_TOKEN="
assert_contains "$output" "CLAUDE_CODE_API_KEY_FILE_DESCRIPTOR="
assert_contains "$output" "CLAUDE_CONFIG_DIR=$AIC_DATA_DIR/sessions/claude-par-a"
assert_contains "$output" "CLAUDE_CODE_USE_BEDROCK="
assert_contains "$output" "CLAUDE_CODE_USE_VERTEX="
assert_contains "$output" "ANTHROPIC_VERTEX_PROJECT_ID="
assert_contains "$output" "CLOUD_ML_REGION="
assert_contains "$output" "ARGS=--print"
test "$(jq -r '.hasCompletedOnboarding' "$AIC_DATA_DIR/sessions/claude-par-a/.claude.json")" = "true"
test "$(jq -r 'has("oauthAccount")' "$AIC_DATA_DIR/sessions/claude-par-a/.claude.json")" = "false"
test "$(jq -r '.claudeAiOauth.accessToken' "$AIC_DATA_DIR/sessions/claude-par-a/.credentials.json")" = "a"
test "$(jq -r '.claudeAiOauth.refreshToken' "$AIC_DATA_DIR/sessions/claude-par-a/.credentials.json")" = "r"
test "$(jq -r '.claudeAiOauth.expiresAt' "$AIC_DATA_DIR/sessions/claude-par-a/.credentials.json")" = "0"
remove_claude par-a >/dev/null; remove_claude par-b >/dev/null
rm -f "$(claude_session_pid_file par-a)"

# reclaim_claude_session: a stale (dead-pid) session registration is pruned.
jq -n '{claudeAiOauth:{accessToken:"a",refreshToken:"r",expiresAt:0,scopes:[]},organizationUuid:"o",created_at:"t"}' \
  >"$AIC_DATA_DIR/accounts/claude/rec-a.json"
printf '99999998' >"$(claude_session_pid_file rec-a)"   # dead pid → pruned, no kill
reclaim_claude_session rec-a warn >/dev/null
test ! -f "$(claude_session_pid_file rec-a)"   # pid pruned
remove_claude rec-a >/dev/null

# OAuth session reclaim syncs a rotated credential chain back before removing
# the isolated session dir.
jq -n '{claudeAiOauth:{accessToken:"old-ac",refreshToken:"old-rt",expiresAt:0,scopes:[]},organizationUuid:"o",created_at:"t"}' \
  >"$AIC_DATA_DIR/accounts/claude/rec-sync.json"
rec_dir="$(claude_session_config_dir rec-sync)"
mkdir -p "$rec_dir"
jq -n '{claudeAiOauth:{accessToken:"new-ac",refreshToken:"new-rt",expiresAt:9,scopes:[]}}' >"$rec_dir/.credentials.json"
reclaim_claude_session rec-sync warn >/dev/null
test "$(jq -r '.claudeAiOauth.refreshToken' "$AIC_DATA_DIR/accounts/claude/rec-sync.json")" = "new-rt"
test ! -d "$rec_dir"
remove_claude rec-sync >/dev/null

# Clean up
remove_claude switch-test >/dev/null
remove_claude expired-test >/dev/null
unset CLAUDE_CRED_FILE

remove_claude personal >/dev/null
test ! -f "$AIC_DATA_DIR/accounts/claude/personal.json"

# Model profile tests — create profile directly (bypass interactive wizard)
deepseek_profile_file="$AIC_DATA_DIR/model-profiles/test-deepseek.json"
jq -n '{
  name:"test-deepseek",
  display_name:"DeepSeek V4 Pro",
  base_url:"https://api.deepseek.com/anthropic",
  api_key:"sk-test-deepseek-key",
  default_model:"deepseek-v4-pro",
  opus_model:"deepseek-v4-pro",
  sonnet_model:"deepseek-v4-pro",
  haiku_model:"deepseek-v4-flash",
  subagent_model:"deepseek-v4-flash",
  created_at:"2026-01-01T00:00:00Z"
}' >"$deepseek_profile_file"
chmod 600 "$deepseek_profile_file"

# list (model_profile_names + display name)
output="$(model_profile_names)"
assert_contains "$output" "test-deepseek"
assert_contains "$(jq -r '.display_name' "$deepseek_profile_file")" "DeepSeek V4 Pro"

# launch_with_profile: mock claude binary prints the env it receives
cat >"$TMP/bin/claude" <<'SH'
#!/usr/bin/env bash
printf 'ANTHROPIC_BASE_URL=%s\n' "${ANTHROPIC_BASE_URL:-}"
printf 'ANTHROPIC_AUTH_TOKEN=%s\n' "${ANTHROPIC_AUTH_TOKEN:-}"
printf 'ANTHROPIC_MODEL=%s\n' "${ANTHROPIC_MODEL:-}"
printf 'ANTHROPIC_DEFAULT_OPUS_MODEL=%s\n' "${ANTHROPIC_DEFAULT_OPUS_MODEL:-}"
printf 'ANTHROPIC_DEFAULT_HAIKU_MODEL=%s\n' "${ANTHROPIC_DEFAULT_HAIKU_MODEL:-}"
printf 'CLAUDE_CODE_SUBAGENT_MODEL=%s\n' "${CLAUDE_CODE_SUBAGENT_MODEL:-}"
SH
chmod +x "$TMP/bin/claude"

output="$(launch_with_profile test-deepseek 2>/dev/null)"
assert_contains "$output" "ANTHROPIC_BASE_URL=https://api.deepseek.com/anthropic"
assert_contains "$output" "ANTHROPIC_AUTH_TOKEN=sk-test-deepseek-key"
assert_contains "$output" "ANTHROPIC_MODEL=deepseek-v4-pro"
assert_contains "$output" "ANTHROPIC_DEFAULT_OPUS_MODEL=deepseek-v4-pro"
assert_contains "$output" "ANTHROPIC_DEFAULT_HAIKU_MODEL=deepseek-v4-flash"
assert_contains "$output" "CLAUDE_CODE_SUBAGENT_MODEL=deepseek-v4-flash"

# launch_codex_with_profile: mock codex binary prints the env and args it receives
cat >"$TMP/bin/codex" <<'SH'
#!/usr/bin/env bash
printf 'OPENAI_API_KEY=%s\n' "${OPENAI_API_KEY:-}"
printf 'OPENAI_BASE_URL=%s\n' "${OPENAI_BASE_URL:-}"
printf 'OVF_API_KEY=%s\n' "${OVF_API_KEY:-}"
printf 'ARGS=%s\n' "$*"
SH
chmod +x "$TMP/bin/codex"

output="$(launch_codex_with_profile test-deepseek --no-alt-screen 2>/dev/null)"
assert_contains "$output" "OPENAI_API_KEY=sk-test-deepseek-key"
assert_contains "$output" "OPENAI_BASE_URL=https://api.deepseek.com"
assert_contains "$output" 'ARGS=-c openai_base_url="https://api.deepseek.com" --model deepseek-v4-pro --no-alt-screen'

codex_only_profile_file="$AIC_DATA_DIR/model-profiles/codex-only.json"
jq -n '{
  name:"codex-only",
  display_name:"Codex Only",
  base_url:"https://api.ovf-ai.online/v1",
  api_key:"ovf-test-key",
  default_model:"qwen3-coder:30b",
  models:[
    {id:"qwen3-coder:30b", name:"Qwen3 Coder 30B"},
    {id:"qwen3.6:latest", name:"Qwen3.6 36B"},
    {id:"gpt-oss:20b", name:"GPT OSS 20B"}
  ],
  codex_provider_id:"ovf_api",
  codex_wire_api:"responses",
  codex_env_key:"OVF_API_KEY",
  opencode_provider_id:"ovf",
  opencode_env_key:"OVF_API_KEY",
  opencode_base_url_env:"OVF_API_BASE_URL",
  claude_enabled:false,
  targets:["codex","opencode"],
  created_at:"2026-01-01T00:00:00Z"
}' >"$codex_only_profile_file"
chmod 600 "$codex_only_profile_file"

profile_supports_target "$codex_only_profile_file" codex
profile_supports_target "$codex_only_profile_file" opencode
if profile_supports_target "$codex_only_profile_file" claude; then
  printf 'Expected codex-only profile to be hidden from Claude\n' >&2
  exit 1
fi

output="$(launch_codex_with_profile codex-only --no-alt-screen 2>/dev/null)"
assert_contains "$output" "OVF_API_KEY=ovf-test-key"
assert_contains "$output" 'ARGS=-c model_provider="ovf_api" -c model_providers.ovf_api.name="Codex Only" -c model_providers.ovf_api.base_url="https://api.ovf-ai.online/v1" -c model_providers.ovf_api.env_key="OVF_API_KEY" -c model_providers.ovf_api.wire_api="responses" --model qwen3-coder:30b --no-alt-screen'

model_options="$(profile_model_options "$codex_only_profile_file")"
assert_contains "$model_options" $'qwen3.6:latest\tQwen3.6 36B'

output="$(AIC_PROFILE_MODEL_OVERRIDE='qwen3.6:latest' launch_codex_with_profile codex-only --no-alt-screen 2>/dev/null)"
assert_contains "$output" '--model qwen3.6:latest --no-alt-screen'

cat >"$TMP/bin/opencode" <<'SH'
#!/usr/bin/env bash
printf 'OVF_API_KEY=%s\n' "${OVF_API_KEY:-}"
printf 'OVF_API_BASE_URL=%s\n' "${OVF_API_BASE_URL:-}"
printf 'ARGS=%s\n' "$*"
SH
chmod +x "$TMP/bin/opencode"

output="$(launch_opencode_with_profile codex-only run --no-color 2>/dev/null)"
assert_contains "$output" "OVF_API_KEY=ovf-test-key"
assert_contains "$output" "OVF_API_BASE_URL=https://api.ovf-ai.online/v1"
assert_contains "$output" "ARGS=--model ovf/qwen3-coder:30b run --no-color"

output="$(AIC_PROFILE_MODEL_OVERRIDE='gpt-oss:20b' launch_opencode_with_profile codex-only run --no-color 2>/dev/null)"
assert_contains "$output" "ARGS=--model ovf/gpt-oss:20b run --no-color"

# remove
remove_model_profile test-deepseek >/dev/null
test ! -f "$deepseek_profile_file"
remove_model_profile codex-only >/dev/null
test ! -f "$codex_only_profile_file"

disable_schedule >/dev/null
test "$(jq -r '.schedule.enabled' "$AIC_DATA_DIR/config.json")" = "false"

# ---------------------------------------------------------------------------
# Account transfer (encrypted export/import) — spec §7
# ---------------------------------------------------------------------------
cat >"$AIC_CODEX_HOME/auth.json" <<'JSON'
{"auth_mode":"chatgpt","OPENAI_API_KEY":null,"tokens":{"id_token":"h.eyJlbWFpbCI6InhAeC5jb20ifQ.s","access_token":"ax-a","refresh_token":"rtx-a","account_id":"acct-XA"}}
JSON
save_live_codex_as xfera >/dev/null
jq '.tokens.account_id="acct-XB"|.tokens.access_token="ax-b"|.tokens.refresh_token="rtx-b"' \
  "$AIC_CODEX_HOME/auth.json" >"$AIC_CODEX_HOME/auth.json.tmp"
mv "$AIC_CODEX_HOME/auth.json.tmp" "$AIC_CODEX_HOME/auth.json"
save_live_codex_as xferb >/dev/null
xfer_future=$(( ($(date +%s) + 3600) * 1000 ))
jq -n --argjson e "$xfer_future" \
  '{claudeAiOauth:{accessToken:"cx",refreshToken:"rtx-c",expiresAt:$e},organizationUuid:"org-X"}' \
  >"$AIC_DATA_DIR/accounts/claude/xferc.json"
chmod 600 "$AIC_DATA_DIR/accounts/claude/xferc.json"

# build + encode + decode round-trip is lossless
xfer_payload="$(build_transfer_payload codex:xfera codex:xferb claude:xferc)"
test "$(jq -r '.accounts | length' <<<"$xfer_payload")" = "3"
xfer_blob="$(printf '%s' "$xfer_payload" | transfer_encode)"
case "$xfer_blob" in AIC1.*) ;; *) printf 'blob prefix wrong: %s\n' "$xfer_blob" >&2; exit 1 ;; esac
xfer_dec="$(transfer_decode "$xfer_blob")"
test "$(jq -rS . <<<"$xfer_dec")" = "$(jq -rS . <<<"$xfer_payload")"

# expiry: fresh ok, 3-day-old refused
if transfer_payload_expired "$xfer_dec"; then printf 'fresh transfer flagged expired\n' >&2; exit 1; fi
if ! transfer_payload_expired "$(jq '.created_at -= 999999' <<<"$xfer_payload")"; then
  printf 'old transfer not flagged expired\n' >&2; exit 1
fi

# decode error codes: corrupt=4, newer version=3, not-an-aic-blob=2
xfer_rc=0; transfer_decode "AIC1.1.@@notbase64@@" >/dev/null 2>&1 || xfer_rc=$?; test "$xfer_rc" = "4"
xfer_rc=0; transfer_decode "AIC2.1.abcd"         >/dev/null 2>&1 || xfer_rc=$?; test "$xfer_rc" = "3"
xfer_rc=0; transfer_decode "just some text"      >/dev/null 2>&1 || xfer_rc=$?; test "$xfer_rc" = "2"

# duplicate detection + name helpers
xfer_adata="$(jq -c '.accounts[0].data' <<<"$xfer_dec")"
test "$(transfer_identity_conflict codex "$xfer_adata")" = "xfera"
if ! transfer_name_exists codex xfera; then printf 'xfera should exist\n' >&2; exit 1; fi
if transfer_name_exists codex nope-nope; then printf 'nope-nope should not exist\n' >&2; exit 1; fi
test "$(transfer_unique_name codex xfera)" = "xfera-2"

# write a brand-new account from transfer data + validate
xfer_newdata="$(jq -c '.tokens.account_id="acct-XN"|.tokens.access_token="ax-n"|.tokens.refresh_token="rtx-n"' \
  "$(codex_account_file xfera)")"
transfer_write_account codex xferimported "$xfer_newdata"
test "$(jq -r '.tokens.account_id' "$AIC_DATA_DIR/accounts/codex/xferimported.json")" = "acct-XN"

# overwrite backs up the previous file
transfer_write_account codex xferimported "$xfer_newdata"
ls "$AIC_DATA_DIR/backups/"xferimported-xfer-*.json >/dev/null 2>&1 ||
  { printf 'no backup created on overwrite\n' >&2; exit 1; }

# invalid data is rejected, nothing written
if transfer_write_account codex xferbad '{"garbage":true}' 2>/dev/null; then
  printf 'invalid transfer data was accepted\n' >&2; exit 1
fi
test ! -f "$AIC_DATA_DIR/accounts/codex/xferbad.json"

# claude account writes from transfer data
xfer_cdata="$(jq -c '.accounts[2].data' <<<"$xfer_dec")"
transfer_write_account claude xferc2 "$xfer_cdata"
test "$(jq -r '.claudeAiOauth.refreshToken' "$AIC_DATA_DIR/accounts/claude/xferc2.json")" = "rtx-c"

# Inactive accounts: switching to them is blocked, and they leave every picker.
switch_codex_impl personal >/dev/null
set_account_inactive codex xfera 0
is_account_inactive codex xfera
if ( switch_codex_impl xfera ) >/dev/null 2>&1; then echo "FAIL: switched to inactive account"; exit 1; fi
test "$(active_codex_name)" = "personal"
test "$(codex_recommendations | grep -c "^xfera"$'\t')" = "0"
inactive_accounts_note codex | grep -q "xfera"
test -z "$(pace_pick codex | grep -x xfera)"
# an internal restore can still bypass the guard
AIC_ALLOW_INACTIVE=1 switch_codex_impl xfera >/dev/null
switch_codex_impl personal >/dev/null
# rename carries the flag, remove-less clear re-enables it
rename_codex_account xfera xfera2 >/dev/null
is_account_inactive codex xfera2
! is_account_inactive codex xfera
rename_codex_account xfera2 xfera >/dev/null
clear_account_inactive codex xfera
! is_account_inactive codex xfera
switch_codex_impl xfera >/dev/null
switch_codex_impl personal >/dev/null
test -z "$(inactive_accounts_note codex)"
# timed holds expire on their own
set_account_inactive codex xfera $(( $(date +%s) + 3600 ))
is_account_inactive codex xfera
inactive_label codex xfera | grep -q "^inactive until "
set_account_inactive codex xfera $(( $(date +%s) - 1 ))
! is_account_inactive codex xfera
clear_account_inactive codex xfera
# Claude: an inactive account is not a parallel candidate and can't be launched
jq -n '{claudeAiOauth:{accessToken:"a",refreshToken:"r",expiresAt:0,scopes:[]},created_at:"t"}' \
  >"$AIC_DATA_DIR/accounts/claude/held.json"
test "$(claude_parallel_candidates | grep -c '^held$')" = "1"
set_account_inactive claude held 0
test "$(claude_parallel_candidates | grep -c '^held$')" = "0"
test "$(claude_recommendations | grep -c "^held"$'\t')" = "0"
if ( launch_claude_parallel held ) >/dev/null 2>&1; then echo "FAIL: launched inactive parallel account"; exit 1; fi
output="$( ( switch_claude_impl held ) 2>&1 || true)"
[[ "$output" == *"switching to it is blocked"* ]] || { echo "FAIL: inactive Claude switch not blocked: $output"; exit 1; }
remove_claude held >/dev/null
test -z "$(account_inactive_until claude held)"
# a stale flag on the target name is not inherited by a rename
set_account_inactive codex ghost 0
rename_codex_account xfera ghost >/dev/null
! is_account_inactive codex ghost
rename_codex_account ghost xfera >/dev/null
# every account inactive: say so instead of "no accounts found"
for n in $(codex_names); do set_account_inactive codex "$n" 0; done
test -z "$(codex_recommendations)"
print_codex_recommendation_bar | grep -q "Every Codex account is marked inactive"
output="$(interactive_use 2>&1 </dev/null || true)"
[[ "$output" == *"Every Codex account is marked inactive"* ]] || { echo "FAIL: all-inactive picker message: $output"; exit 1; }
for n in $(codex_names); do clear_account_inactive codex "$n"; done
test -z "$(inactive_accounts_note codex)"
# a corrupt or missing state file never blocks switching
cp "$STATE_FILE" "$TMP/state.bak"; printf 'not json' >"$STATE_FILE"
! is_account_inactive codex xfera
cp "$TMP/state.bak" "$STATE_FILE"

# Weekly pace: behind (would waste quota), ahead (would cap early), on pace.
pace_usage() {
  jq -n --arg n "$1" --argjson w "$2" --argjson r "$(( $(date +%s) + $3 ))" \
    '{provider:"claude",account:$n,status:"ok",limits:{five_hour:{used_percent:0},weekly:{used_percent:$w,resets_at_epoch:$r}}}' \
    >"$AIC_DATA_DIR/usage/claude-$1.json"
}
pace_usage pace-behind 10 $((2 * 86400))    # 5 days in, only 10% used
test "$(weekly_pace claude pace-behind | cut -f1)" = "behind"
test "$(weekly_pace claude pace-behind | cut -f4)" = "45"       # 90% over 2 days
pace_usage pace-ahead 80 $((6 * 86400))     # 1 day in, 80% used
test "$(weekly_pace claude pace-ahead | cut -f1)" = "ahead"
pace_usage pace-even 50 $((7 * 86400 / 2))  # half-way, half used
test "$(weekly_pace claude pace-even | cut -f1)" = "on_pace"
pace_usage pace-full 100 86400
test "$(weekly_pace claude pace-full | cut -f1)" = "capped"
rm -f "$AIC_DATA_DIR/usage/claude-pace-"*.json

# Resume commands after a switch: keep safe flags, never re-send a prompt or an
# old --resume, and keep non-ASCII paths readable.
test "$(claude_resume_command "/w/ไทย dir" sid-1 "--dangerously-skip-permissions --model opus --resume OLD fix the bug")" = \
  "cd '/w/ไทย dir' && claude --dangerously-skip-permissions --model opus --resume sid-1"
test "$(claude_resume_command /w sid-2 "")" = "cd /w && claude --resume sid-2"
test "$(codex_resume_command /w cid " -m gpt-5 --search write tests")" = "cd /w && codex resume -m gpt-5 --search cid"
test "$(codex_resume_command /w "" "")" = "cd /w && codex resume"
test "$(zsh -c "print -r -- $(shell_quote "it's")" 2>/dev/null || bash -c "printf %s $(shell_quote "it's")")" = "it's"
# No registry → nothing to restart, and the switch path stays quiet.
test -z "$(claude_terminal_sessions)"

printf 'All tests passed.\n'
