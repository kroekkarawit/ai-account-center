# shellcheck shell=bash
# aic module: usage
# Usage refresh (Codex + Claude), rate-limit parsing, scoring, recommendations
# Sourced by lib/aic/_load.sh; not executed directly.

find_codex_rate_limit_helper() {
  local script_path script_root candidate
  if [[ -n "${AIC_CODEX_RATE_LIMIT_HELPER:-}" ]]; then
    [[ -f "$AIC_CODEX_RATE_LIMIT_HELPER" ]] && {
      printf '%s' "$AIC_CODEX_RATE_LIMIT_HELPER"
      return 0
    }
  fi

  script_path="$(resolve_self)"
  script_root="$(cd "$(dirname "$script_path")/.." && pwd)"
  for candidate in \
    "$script_root/lib/codex-rate-limits.mjs" \
    "$APP_DIR/lib/codex-rate-limits.mjs" \
    "$HOME/.local/share/ai-account-center/lib/codex-rate-limits.mjs"
  do
    if [[ -f "$candidate" ]]; then
      printf '%s' "$candidate"
      return 0
    fi
  done

  printf '%s' "$script_root/lib/codex-rate-limits.mjs"
  return 1
}

# Use the same classification for old caches, new failures and diagnostics.
# An expired access token alone does not imply a dead refresh token.
retry_kind() {
  jq -Rrs '
    if test("not allowed for this organization";"i") then "org-policy"
    elif test("rate[ _-]?limit(ed| exceeded|_error| reached)|too many requests|(^|[^0-9])429([^0-9]|$)";"i") then "rate-limit"
    elif test("refresh[ _-]?token (has (been )?)?(expired|revoked|reused|already been used)|refresh_token_(expired|reused|revoked)|invalid_grant|token_reused|not a full OAuth login|stored Claude OAuth token is empty";"i") then "re-login"
    else "retry" end'
}

# Print a reason and succeed only while a bulk check should be deferred.
# A newer login releases the hold. Single-account refresh always bypasses it.
retry_hold() {
  local provider="$1" name="$2" usage source kind attempt checked now delay remaining
  usage="$(usage_file "$provider" "$name")"
  [[ -s "$usage" ]] || return 1
  local row
  row="$(jq -er 'select(.status=="error") |
    [(.retry.kind // "legacy"), (.retry.attempt // 1),
     (try (.checked_at | fromdateiso8601) catch 0)] | @tsv' "$usage" 2>/dev/null)" || return 1
  IFS=$'\t' read -r kind attempt checked <<<"$row"
  if [[ "$kind" == legacy ]]; then
    kind="$(jq -r '.error // ""' "$usage" | retry_kind)"
  fi
  source="$("${provider}_account_file" "$name")"
  [[ "$source" -nt "$usage" ]] && return 1
  if [[ "$provider" == codex && "$CODEX_HOME_DIR/auth.json" -nt "$usage" &&
        "$(active_codex_name)" == "$name" ]] &&
     validate_codex_auth "$CODEX_HOME_DIR/auth.json" &&
     [[ "$(codex_identity_key "$CODEX_HOME_DIR/auth.json")" == "$(codex_identity_key "$source")" ]] &&
     codex_auth_newer "$CODEX_HOME_DIR/auth.json" "$source"; then
    return 1
  fi
  [[ "$attempt" =~ ^[1-9][0-9]?$ && "$checked" =~ ^[0-9]+$ ]] || return 1
  (( attempt > 7 )) && attempt=7
  case "$kind" in
    re-login) printf 'paused until re-login'; return 0 ;;
    org-policy) delay=86400 ;;
    rate-limit) delay=$((900 << (attempt - 1))) ;;
    retry) delay=$((60 << (attempt - 1))) ;;
    *) return 1 ;;
  esac
  if [[ "$kind" != org-policy ]] && (( delay > 3600 )); then delay=3600; fi
  now="$(date +%s)"
  remaining=$((checked + delay - now))
  (( remaining > 0 && remaining <= delay )) || return 1
  local minutes=$(( (remaining + 59) / 60 ))
  if (( minutes >= 60 )); then
    printf 'retry in %dh %dm' "$((minutes / 60))" "$((minutes % 60))"
  else
    printf 'retry in %dm' "$minutes"
  fi
}

write_error_usage() {
  local provider="$1" name="$2" message="$3"
  local destination kind attempt=1 previous tmp
  destination="$(usage_file "$provider" "$name")"
  kind="$(retry_kind <<<"$message")"
  if [[ "$provider" == claude && "$kind" == re-login && "$message" != *"Re-login"* ]]; then
    message="$message Fix: Manage accounts -> $name -> Re-login OAuth."
  fi
  if [[ -s "$destination" ]]; then
    previous="$(jq -er --arg kind "$kind" 'select(.status=="error" and .retry.kind==$kind) | .retry.attempt' "$destination" 2>/dev/null)" || previous=""
    if [[ "$previous" =~ ^[1-7]$ ]]; then
      attempt=$((previous < 7 ? previous + 1 : 7))
    fi
  fi
  tmp="$(mktemp "$destination.XXXXXX")" || return 1
  jq -n \
    --arg provider "$provider" \
    --arg account "$name" \
    --arg checked "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --arg error "$message" --arg kind "$kind" --argjson attempt "$attempt" \
    '{provider:$provider, account:$account, checked_at:$checked, status:"error",
      error:$error, retry:{kind:$kind, attempt:$attempt}}' >"$tmp" ||
    { rm -f "$tmp"; return 1; }
  mv -f "$tmp" "$destination"
}

# /api/oauth/usage returns five_hour: null for accounts without a 5-hour window
# (seen since 2026-11), so only seven_day is required for a usable response.
claude_usage_response_ok() {
  jq -e '(.seven_day.utilization | type) == "number"' >/dev/null 2>&1 <<<"$1"
}

refresh_codex_account() {
  local name="$1"
  local mode="${2:-manual}"
  local source
  source="$(codex_account_file "$name")"
  [[ -f "$source" ]] || return 1

  local enabled
  enabled="$(jq -r '.monitor.codex.enabled != false' "$CONFIG_FILE")"
  [[ "$enabled" == "true" ]] || return 0
  require_command node
  require_command codex

  local runtime output timeout_seconds helper
  local live="$CODEX_HOME_DIR/auth.json" input
  runtime="$(mktemp -d "$RUNTIME_DIR/codex-$name-XXXXXX")" || return 1
  output="$runtime/limits.json"
  timeout_seconds="$(jq -r '.monitor.codex.timeout_seconds // 120' "$CONFIG_FILE")"
  helper="$(find_codex_rate_limit_helper)" ||
    die "Missing Codex rate-limit helper. Reinstall with: curl -fsSL $APP_REPO_URL/raw/main/install.sh | bash"
  [[ -f "$helper" ]] || die "Missing Codex rate-limit helper: $helper"

  cp "$source" "$runtime/stored" || { rm -rf "$runtime"; return 1; }
  input="$runtime/stored"
  if [[ "$(active_codex_name)" == "$name" && -f "$live" ]] &&
     cp "$live" "$runtime/live" && validate_codex_auth "$runtime/live" &&
     [[ "$(codex_identity_key "$runtime/live")" == "$(codex_identity_key "$input")" ]] &&
     codex_auth_newer "$runtime/live" "$input"; then
    input="$runtime/live"
  fi
  cp "$input" "$runtime/auth.json"
  chmod 600 "$runtime/auth.json"

  local status=0
  CODEX_HOME="$runtime" node "$helper" "$timeout_seconds" \
    >"$output" 2>"$output.stderr" || status=$?

  # Discard a stale probe if the account was replaced during the request.
  if ! cmp -s "$runtime/stored" "$source"; then
    rm -rf "$runtime"
    return 1
  fi
  if [[ "$status" -eq 0 && -f "$runtime/auth.json" ]] && validate_codex_auth "$runtime/auth.json"; then
    cp "$runtime/auth.json" "$source.tmp"
    chmod 600 "$source.tmp"
    mv -f "$source.tmp" "$source"

    # Only propagate a rotation of the exact session still in use.
    if [[ "$mode" != "background" && "$(active_codex_name)" == "$name" ]] &&
       cmp -s "$input" "$live" && ! cmp -s "$source" "$live"; then
      cp "$source" "$CODEX_HOME_DIR/auth.json.tmp"
      chmod 600 "$CODEX_HOME_DIR/auth.json.tmp"
      mv -f "$CODEX_HOME_DIR/auth.json.tmp" "$CODEX_HOME_DIR/auth.json"
    fi
  fi

  local limits
  limits="$(jq -c '.rateLimitsByLimitId.codex // .rateLimits // empty' "$output" 2>/dev/null)"
  if [[ -z "$limits" || "$limits" == "null" ]]; then
    local error_message
    error_message="$(jq -r '.error.message // empty' "$output" 2>/dev/null)" || error_message=""
    [[ -n "$error_message" ]] ||
      error_message="$(tail -1 "$output.stderr" 2>/dev/null)"
    [[ -n "$error_message" ]] ||
      error_message="Codex app-server returned no rate-limit metadata (exit $status)."
    write_error_usage codex "$name" "$error_message"
    rm -rf "$runtime"
    return 1
  fi

  local destination
  destination="$(usage_file codex "$name")"
  jq -n \
    --arg account "$name" \
    --arg checked "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --argjson limits "$limits" \
    '(
      [$limits | .. | objects |
        select(.usedPercent? != null and .windowDurationMins? != null)]
    ) as $windows |
    ($windows | map(select((.windowDurationMins // 0) <= 360)) | .[0] // {}) as $five_hour |
    ($windows | map(select((.windowDurationMins // 0) >= 10080)) | .[0] // {}) as $weekly |
    {
      provider:"codex",
      account:$account,
      checked_at:$checked,
      status:"ok",
      plan_type:($limits.planType // null),
      limits:{
        five_hour:{
          used_percent:($five_hour.usedPercent // null),
          remaining_percent:(if $five_hour.usedPercent == null then null else 100 - $five_hour.usedPercent end),
          resets_at_epoch:($five_hour.resetsAt // null)
        },
        weekly:{
          used_percent:($weekly.usedPercent // null),
          duration_minutes:$weekly.windowDurationMins,
          remaining_percent:(if $weekly.usedPercent == null then null else 100 - $weekly.usedPercent end),
          resets_at_epoch:($weekly.resetsAt // null)
        }
      }
    }' >"$destination.tmp"
  chmod 600 "$destination.tmp"
  mv -f "$destination.tmp" "$destination"
  rm -rf "$runtime"
  return 0
}

# Refresh an account's OAuth token for a usage probe. For the live global login
# the rotated token is written back to the keychain under Claude Code's lock,
# otherwise the running client would be left holding a used refresh token.
_refresh_claude_for_usage() {
  local name="$1" source="$2" is_live="$3"
  refresh_claude_oauth_account "$name" "$source" || return 1
  if [[ "$is_live" == "1" ]]; then
    with_claude_credentials_lock _switch_claude_write "$source" keep-identity
  fi
  return 0
}

# Preserve 429 even when a proxy sends an empty or non-JSON error page.
claude_usage_request() {
  local response code
  response="$(curl -sS --max-time "$2" -w '\n%{http_code}' \
    -H "Accept: application/json" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $1" \
    -H "anthropic-beta: oauth-2025-04-20" \
    -H "User-Agent: ai-account-center/$APP_VERSION" \
    "https://api.anthropic.com/api/oauth/usage" 2>/dev/null)" || return 0
  code="${response##*$'\n'}"
  if [[ "$code" == 429 ]]; then
    printf '%s' '{"message":"HTTP 429 (rate limited)"}'
  elif [[ "$code" =~ ^[0-9]{3}$ ]]; then
    printf '%s' "${response%$'\n'*}"
  else
    printf '%s' "$response"
  fi
}

refresh_claude_account() {
  local name="$1"
  local source token timeout_seconds enabled
  local CLAUDE_REFRESH_ERROR="" CLAUDE_REFRESH_HTTP=""
  source="$(claude_account_file "$name")"
  [[ -f "$source" ]] || return 1
  enabled="$(jq -r '.monitor.claude.enabled != false' "$CONFIG_FILE")"
  [[ "$enabled" == "true" ]] || return 0
  require_command curl

  if [[ "$(claude_account_kind "$name")" != "oauth" ]]; then
    write_error_usage claude "$name" "Claude account is not a full OAuth login. Re-add it from Add account -> Claude -> Login with OAuth."
    return 1
  fi

  token="$(jq -r '.claudeAiOauth.accessToken // empty' "$source")"
  token="$(sanitize_claude_token "$token")"
  [[ -n "$token" ]] || {
    write_error_usage claude "$name" "Stored Claude OAuth token is empty."
    return 1
  }
  timeout_seconds="$(jq -r '.monitor.claude.timeout_seconds // 15' "$CONFIG_FILE")"

  # The stored copy of a live account is stale (Claude Code rotates tokens in its
  # own credential store). Read the current tokens from where the account is
  # running, and never rotate them behind that client's back.
  local is_live=0 in_session=0
  _resolve_live_claude || true
  if [[ "$LIVE_VERIFIED" == "1" && "$LIVE_OWNER" == "$name" ]]; then
    is_live=1
    _adopt_claude_oauth "$name" "$(current_claude_oauth_blob | jq -c '.claudeAiOauth // empty' 2>/dev/null)" || true
  elif claude_account_in_session "$name"; then
    in_session=1
    _adopt_claude_oauth "$name" "$(read_claude_session_credentials "$(claude_session_config_dir "$name")" 2>/dev/null | jq -c '.claudeAiOauth // empty' 2>/dev/null)" || true
  fi
  token="$(sanitize_claude_token "$(jq -r '.claudeAiOauth.accessToken // empty' "$source")")"

  if is_claude_token_expired "$source"; then
    if [[ "$in_session" == "1" ]]; then
      write_error_usage claude "$name" "Token expired; this account is running in a parallel session, which refreshes it. Try again shortly."
      return 1
    elif _refresh_claude_for_usage "$name" "$source" "$is_live"; then
      token="$(sanitize_claude_token "$(jq -r '.claudeAiOauth.accessToken // empty' "$source")")"
    else
      write_error_usage claude "$name" "Token expired and refresh failed (${CLAUDE_REFRESH_ERROR:-unknown})."
      return 1
    fi
  fi

  local usage message source_type="usage_endpoint" retried=0
  while true; do
    usage="$(claude_usage_request "$token" "$timeout_seconds")"
    claude_usage_response_ok "$usage" && break
    message="$(jq -r '.error.message // .message // "Claude usage request failed."' <<<"$usage" 2>/dev/null)" || message=""
    if [[ "$message" == "Invalid authentication credentials" && "$in_session" != 1 && "$retried" == 0 ]] &&
       _refresh_claude_for_usage "$name" "$source" "$is_live"; then
      retried=1
      token="$(sanitize_claude_token "$(jq -r '.claudeAiOauth.accessToken // empty' "$source")")"
      continue
    fi
    [[ -n "$message" ]] || message="Claude usage unavailable (empty or invalid response). Check network and retry."
    [[ -n "$CLAUDE_REFRESH_ERROR" ]] && message="$message (token refresh: $CLAUDE_REFRESH_ERROR)."
    write_error_usage claude "$name" "$message"
    return 1
  done
  backfill_claude_account_identity "$name" || true

  local destination
  destination="$(usage_file claude "$name")"
  jq -n \
    --arg account "$name" \
    --arg checked "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --arg source "$source_type" \
    --argjson usage "$usage" \
    '{
      provider:"claude",
      account:$account,
      checked_at:$checked,
      status:"ok",
      source:$source,
      limits:{
        five_hour:{
          used_percent:($usage.five_hour.utilization // null),
          remaining_percent:(if $usage.five_hour.utilization == null then null else 100 - $usage.five_hour.utilization end),
          resets_at:($usage.five_hour.resets_at // null),
          resets_at_epoch:($usage.five_hour.resets_at_epoch // null)
        },
        weekly:{
          used_percent:($usage.seven_day.utilization // null),
          remaining_percent:(100 - ($usage.seven_day.utilization // 0)),
          resets_at:($usage.seven_day.resets_at // null),
          resets_at_epoch:($usage.seven_day.resets_at_epoch // null)
        }
      }
    }' >"$destination.tmp"
  chmod 600 "$destination.tmp"
  mv -f "$destination.tmp" "$destination"
  return 0
}

refresh_all() {
  local mode="${1:-manual}" failures=0 successes=0 found=0 total=0 skipped=0 hold
  local result_dir pids=() job_keys=() file name codex_on claude_on
  codex_on="$(jq -r '.monitor.codex.enabled != false' "$CONFIG_FILE")"
  claude_on="$(jq -r '.monitor.claude.enabled != false' "$CONFIG_FILE")"

  # Once, before the parallel jobs: store the live Claude login's current tokens
  # (saving it as a new account if it was never added) so its usage is real.
  if [[ "$claude_on" == true ]]; then
    sync_live_claude_to_store >/dev/null || true
    reconcile_active_claude
  fi

  for file in "$CODEX_ACCOUNTS_DIR"/*.json "$CLAUDE_ACCOUNTS_DIR"/*.json; do
    [[ -e "$file" ]] || continue
    [[ "$file" == "$CODEX_ACCOUNTS_DIR/"* && "$codex_on" != true ]] && continue
    [[ "$file" == "$CLAUDE_ACCOUNTS_DIR/"* && "$claude_on" != true ]] && continue
    total=$((total + 1))
    found=1
  done

  if [[ "$found" -eq 0 ]]; then
    [[ "$mode" == background ]] && write_refresh_status done 0 0 "" 0 0
    warn "No accounts with monitoring enabled."
    return 1
  fi

  [[ "$mode" == "background" ]] && write_refresh_status running 0 "$total" "" 0 0

  result_dir="$(mktemp -d "$RUNTIME_DIR/refresh-XXXXXX")" || return 1

  for file in "$CODEX_ACCOUNTS_DIR"/*.json; do
    [[ -e "$file" ]] || continue
    name="$(basename "$file" .json)"
    [[ "$codex_on" == true ]] || continue
    if hold="$(retry_hold codex "$name")"; then
      printf 'codex/%s: skipped (%s)\n' "$name" "$hold"
      skipped=$((skipped + 1))
      continue
    fi
    job_keys+=("codex:$name")
    printf 'Refreshing Codex/%s...\n' "$name"
    (
      local r='fail'
      trap 'printf "%s" "$r" >"$result_dir/codex-$name"' EXIT
      refresh_codex_account "$name" "$mode" && r='ok' || true
    ) &
    pids+=("$!")
  done

  for file in "$CLAUDE_ACCOUNTS_DIR"/*.json; do
    [[ -e "$file" ]] || continue
    name="$(basename "$file" .json)"
    [[ "$claude_on" == true ]] || continue
    if hold="$(retry_hold claude "$name")"; then
      printf 'claude/%s: skipped (%s)\n' "$name" "$hold"
      skipped=$((skipped + 1))
      continue
    fi
    job_keys+=("claude:$name")
    printf 'Refreshing Claude/%s...\n' "$name"
    (
      local r='fail'
      trap 'printf "%s" "$r" >"$result_dir/claude-$name"' EXIT
      refresh_claude_account "$name" && r='ok' || true
    ) &
    pids+=("$!")
  done

  local pid
  for pid in ${pids[@]+"${pids[@]}"}; do
    wait "$pid" 2>/dev/null || true
  done

  local job provider acct result
  for job in ${job_keys[@]+"${job_keys[@]}"}; do
    provider="${job%%:*}"
    acct="${job##*:}"
    result="$(cat "$result_dir/$provider-$acct" 2>/dev/null)"
    if [[ "$result" == "ok" ]]; then
      printf '%s/%s: ok\n' "$(uppercase "$provider")" "$acct"
      successes=$((successes + 1))
    else
      printf '%s/%s: failed\n' "$(uppercase "$provider")" "$acct"
      failures=$((failures + 1))
    fi
  done
  rm -rf "$result_dir"

  local done_count=$((successes + failures + skipped))
  if [[ "$mode" == "background" ]]; then
    if [[ "$failures" -eq 0 ]]; then
      write_refresh_status done "$done_count" "$total" "" "$successes" "$failures" "$skipped"
    else
      write_refresh_status failed "$done_count" "$total" "" "$successes" "$failures" "$skipped"
    fi
  fi
  [[ "$failures" -eq 0 ]]
}

write_refresh_status() {
  local state="$1" done="$2" total="$3" current="$4" ok="$5" failures="$6"
  jq -n \
    --arg state "$state" \
    --arg checked "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --arg current "$current" \
    --argjson done "$done" \
    --argjson total "$total" \
    --argjson ok "$ok" \
    --argjson skipped "${7:-0}" \
    --argjson failures "$failures" \
    '{
      state:$state,
      updated_at:$checked,
      current:$current,
      done:$done,
      total:$total,
      ok:$ok,
      skipped:$skipped,
      failures:$failures
    }' >"$REFRESH_STATUS_FILE.tmp" 2>/dev/null || return 0
  chmod 600 "$REFRESH_STATUS_FILE.tmp" 2>/dev/null || true
  mv -f "$REFRESH_STATUS_FILE.tmp" "$REFRESH_STATUS_FILE" 2>/dev/null || true
}

refresh_status_line() {
  [[ -f "$REFRESH_STATUS_FILE" ]] || return 0
  local state current done total ok failures updated timezone updated_epoch updated_text
  state="$(jq -r '.state // empty' "$REFRESH_STATUS_FILE" 2>/dev/null)"
  [[ -n "$state" ]] || return 0
  current="$(jq -r '.current // empty' "$REFRESH_STATUS_FILE" 2>/dev/null)"
  done="$(jq -r '.done // 0' "$REFRESH_STATUS_FILE" 2>/dev/null)"
  total="$(jq -r '.total // 0' "$REFRESH_STATUS_FILE" 2>/dev/null)"
  ok="$(jq -r '.ok // 0' "$REFRESH_STATUS_FILE" 2>/dev/null)"
  failures="$(jq -r '.failures // 0' "$REFRESH_STATUS_FILE" 2>/dev/null)"
  updated="$(jq -r '.updated_at // empty' "$REFRESH_STATUS_FILE" 2>/dev/null)"
  timezone="$(jq -r '.display.timezone // "Asia/Bangkok"' "$CONFIG_FILE")"

  if [[ "$state" == "running" ]]; then
    printf '%sBackground refresh:%s %s [%s/%s]\n' "$YELLOW" "$RESET" "${current:-starting}" "$done" "$total"
  elif [[ "$state" == "done" || "$state" == "failed" ]]; then
    updated_epoch="$(epoch_from_iso "$updated")"
    updated_text="-"
    if [[ -n "$updated_epoch" ]]; then
      updated_text="$(TZ="$timezone" date -r "$updated_epoch" '+%H:%M' 2>/dev/null ||
        TZ="$timezone" date -d "@$updated_epoch" '+%H:%M' 2>/dev/null)"
    fi
    local skipped color="$DIM"
    skipped="$(jq -r '.skipped // 0' "$REFRESH_STATUS_FILE")"
    [[ "$state" == failed ]] && color="$YELLOW"
    printf '%sLast background refresh:%s %s, %s ok, %s failed, %s skipped\n' "$color" "$RESET" "$updated_text" "$ok" "$failures" "$skipped"
  fi
}

background_refresh_running() {
  [[ -f "$REFRESH_STATUS_FILE" ]] || return 1
  [[ "$(jq -r '.state // empty' "$REFRESH_STATUS_FILE" 2>/dev/null)" == "running" ]] || return 1
  local updated updated_epoch now
  updated="$(jq -r '.updated_at // empty' "$REFRESH_STATUS_FILE" 2>/dev/null)"
  updated_epoch="$(epoch_from_iso "$updated")"
  now="$(date +%s)"
  [[ -n "$updated_epoch" ]] && ((now - updated_epoch < 1800))
}

background_refresh_recent() {
  [[ -f "$REFRESH_STATUS_FILE" ]] || return 1
  local state updated updated_epoch now interval cooldown
  state="$(jq -r '.state // empty' "$REFRESH_STATUS_FILE" 2>/dev/null)"
  [[ "$state" == "done" || "$state" == "failed" ]] || return 1
  updated="$(jq -r '.updated_at // empty' "$REFRESH_STATUS_FILE" 2>/dev/null)"
  updated_epoch="$(epoch_from_iso "$updated")"
  [[ -n "$updated_epoch" ]] || return 1
  now="$(date +%s)"
  interval="$(jq -r '.schedule.interval_minutes // 15' "$CONFIG_FILE" 2>/dev/null)"
  [[ "$interval" =~ ^[0-9]+$ ]] || interval=15
  cooldown=$((interval * 60))
  ((cooldown < 300)) && cooldown=300
  ((now - updated_epoch < cooldown))
}

start_background_refresh_for_tui() {
  background_refresh_running && return 0
  background_refresh_recent && return 0
  rm -f "$REFRESH_REDRAW_FILE"
  write_refresh_status running 0 0 "" 0 0
  (
    refresh_all background >"$RUNTIME_DIR/background-refresh.log" 2>"$RUNTIME_DIR/background-refresh-error.log" || true
    : >"$REFRESH_REDRAW_FILE"
  ) &
}

reset_epoch() {
  local file="$1" window="$2"
  local value epoch timezone
  value="$(jq -r --arg window "$window" '.limits[$window].resets_at // empty' "$file" 2>/dev/null)"
  epoch="$(jq -r --arg window "$window" '.limits[$window].resets_at_epoch // empty' "$file" 2>/dev/null)"
  if [[ -n "$value" ]]; then
    epoch="$(epoch_from_iso "$value")"
  fi
  printf '%s' "$epoch"
}

format_reset() {
  local file="$1" window="$2" style="$3"
  local epoch timezone format
  timezone="$(jq -r '.display.timezone // "Asia/Bangkok"' "$CONFIG_FILE")"
  epoch="$(reset_epoch "$file" "$window")"
  [[ -n "$epoch" ]] || {
    printf '-'
    return
  }

  if [[ "$style" == "time" ]]; then
    format='+%H:%M'
  else
    format='+%b %d, %H:%M'
  fi
  TZ="$timezone" date -r "$epoch" "$format" 2>/dev/null ||
    TZ="$timezone" date -d "@$epoch" "$format" 2>/dev/null
}

quota_color() {
  local used="$1"
  if [[ ! "$used" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
    printf '%s' "$DIM"
  elif awk "BEGIN { exit !($used >= 90) }"; then
    printf '%s' "$RED"
  elif awk "BEGIN { exit !($used >= 70) }"; then
    printf '%s' "$YELLOW"
  else
    printf '%s' "$GREEN"
  fi
}

quota_bar() {
  local used="$1" width="${QUOTA_BAR_WIDTH:-10}" filled=0
  if [[ "$used" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
    filled="$(awk -v value="$used" -v width="$width" \
      'BEGIN { n=int((value * width / 100) + 0.5); if(n<0)n=0; if(n>width)n=width; print n }')"
  fi
  local empty=$((width - filled))
  local i
  for ((i = 0; i < filled; i++)); do printf '█'; done
  for ((i = 0; i < empty; i++)); do printf '░'; done
}

format_quota_badge() {
  local label="$1" used="$2" reset="$3"
  if [[ ! "$used" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
    printf '%s[%s ░░░░░░░░░░  -- → %s]%s' "$DIM" "$label" "$reset" "$RESET"
    return
  fi
  local color bar
  color="$(quota_color "$used")"
  bar="$(quota_bar "$used")"
  printf '%s[%s %s %3.0f%% → %s]%s' "$color" "$label" "$bar" "$used" "$reset" "$RESET"
}

# Retained for an explicit provider-side suspension of Codex's five-hour limit.
# The normal path renders the actual five-hour usage window.
format_codex_unlimited_badge() {
  printf '%s[5h unlimited — temporary]%s' "$GREEN" "$RESET"
}

recommendation_label() {
  local score="$1"
  if awk "BEGIN { exit !($score >= 75) }"; then
    printf 'good'
  elif awk "BEGIN { exit !($score >= 50) }"; then
    printf 'ok'
  elif awk "BEGIN { exit !($score <= -50) }"; then
    printf 'blocked'
  else
    printf 'avoid'
  fi
}

# Some plans expose only a 7-day or 30-day quota.
quota_period() {
  jq -r '(.limits.weekly.duration_minutes // 10080) / 1440 | tostring + "d"' "$1"
}

five_hour_counts() {
  local provider="$1" five="$2"
  [[ "$provider" != "codex" || "$CODEX_FIVE_HOUR_LIMIT_ENABLED" == "1" ]] &&
    [[ "$five" =~ ^[0-9]+([.][0-9]+)?$ ]]
}

recommendation_reason() {
  local provider="$1" five="$2" week="$3" reset5_hours="$4" resetw_hours="$5" stale="$6"
  local reasons=()
  if five_hour_counts "$provider" "$five"; then
    if awk "BEGIN { exit !($five <= 20) }"; then
      reasons+=("5h usage is low")
    elif awk "BEGIN { exit !($five >= 90) }"; then
      reasons+=("5h usage is near limit")
    fi
  fi
  if awk "BEGIN { exit !($week <= 35) }"; then
    reasons+=("weekly usage is low")
  elif awk "BEGIN { exit !($week >= 95) }"; then
    reasons+=("weekly usage is almost full")
  fi
  if [[ "$resetw_hours" != "-" ]] && awk "BEGIN { exit !($resetw_hours > 0 && $resetw_hours <= 24) }"; then
    reasons+=("weekly reset is near")
  fi
  if five_hour_counts "$provider" "$five" &&
    [[ "$reset5_hours" != "-" ]] && awk "BEGIN { exit !($reset5_hours > 0 && $reset5_hours <= 1) }"; then
    reasons+=("5h reset is soon")
  fi
  [[ "$stale" == "1" ]] && reasons+=("usage data is stale")

  if [[ "${#reasons[@]}" -eq 0 ]]; then
    printf 'balanced usage and reset timing'
    return
  fi

  local reason_text="" reason
  for reason in "${reasons[@]}"; do
    if [[ -n "$reason_text" ]]; then
      reason_text+=", $reason"
    else
      reason_text="$reason"
    fi
  done
  printf '%s' "$reason_text"
}

# Account scoring / recommendations. Both providers normally use their
# five-hour and weekly windows.
score_account() {
  local provider="$1" name="$2" usage now status five week reset5 resetw checked checked_epoch stale=0
  usage="$(usage_file "$provider" "$name")"
  now="$(date +%s)"

  if [[ ! -f "$usage" ]]; then
    printf '%s\t%s\t%s\t%s\t%s\n' "$name" "-40" "no usage data; refresh first" "blocked" ""
    return
  fi

  status="$(jq -r '.status // "error"' "$usage")"
  if [[ "$status" != "ok" ]]; then
    printf '%s\t%s\t%s\t%s\t%s\n' "$name" "-100" "usage check failed" "blocked" ""
    return
  fi

  five="$(jq -r '.limits.five_hour.used_percent // empty' "$usage")"
  week="$(jq -r '.limits.weekly.used_percent // empty' "$usage")"
  if [[ ! "$week" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
    printf '%s\t%s\t%s\t%s\t%s\n' "$name" "-80" "usage data is incomplete" "blocked" ""
    return
  fi

  reset5="$(reset_epoch "$usage" five_hour)"
  resetw="$(reset_epoch "$usage" weekly)"
  checked="$(jq -r '.checked_at // empty' "$usage")"
  checked_epoch="$(epoch_from_iso "$checked")"
  if [[ -n "$checked_epoch" ]] && awk "BEGIN { exit !(($now - $checked_epoch) > 1800) }"; then
    stale=1
  fi

  awk -v name="$name" \
    -v use_five_hour="$(five_hour_counts "$provider" "$five" && printf 1 || printf 0)" \
    -v five="$five" \
    -v week="$week" \
    -v reset5="${reset5:-0}" \
    -v resetw="${resetw:-0}" \
    -v now="$now" \
    -v stale="$stale" '
    function reset_bonus(hours, short, medium, long) {
      if (hours <= 0) return 0
      if (hours <= short) return 1
      if (hours <= medium) return 0.7
      if (hours <= long) return 0.35
      return 0
    }
    BEGIN {
      reset5_hours = reset5 > 0 ? (reset5 - now) / 3600 : -1
      resetw_hours = resetw > 0 ? (resetw - now) / 3600 : -1
      if (use_five_hour) {
        score = (45 * (1 - five / 100)) + (25 * (1 - week / 100))
        score += 10 * reset_bonus(reset5_hours, 0.5, 1, 2)
        if (five >= 95) score -= 50
        else if (five >= 90) score -= 30
      } else {
        score = 70 * (1 - week / 100)
      }
      score += 15 * reset_bonus(resetw_hours, 6, 24, 72)
      score += stale ? 0 : 5
      if (use_five_hour && five >= 100) score = -100
      if (week >= 100) score -= 100
      else if (week >= 95) score -= 50
      else if (week >= 90) score -= 25
      if (stale) score -= 20
      if (score > 100) score = 100
      if (score < -100) score = -100
      printf "%s\t%.0f\t%.2f\t%.2f\t%d\n", name, score, reset5_hours, resetw_hours, stale
    }'
}

# ---- Weekly pace (use it or lose it) ----------------------------------------
# Weekly quota doesn't roll over, so the goal is ~100% used right at the reset
# without hitting the cap early. Prints one tab-separated row:
#   state used left_days need_per_day today_target diff days_to_cap
# state: behind | on_pace | ahead | capped | done ; diff = used - even-pace used.
weekly_pace() {
  local provider="$1" name="$2" usage week resetw
  usage="$(usage_file "$provider" "$name")"
  [[ -f "$usage" && "$(jq -r '.status // ""' "$usage")" == "ok" ]] || return 1
  week="$(jq -r '.limits.weekly.used_percent // empty' "$usage")"
  [[ "$week" =~ ^[0-9]+([.][0-9]+)?$ ]] || return 1
  resetw="$(reset_epoch "$usage" weekly)"
  [[ "$resetw" =~ ^[0-9]+$ ]] || return 1
  local period
  period="$(quota_period "$usage")"
  awk -v days="${period%d}" -v used="$week" -v reset="$resetw" -v now="$(date +%s)" '
    BEGIN {
      left = (reset - now) / 86400
      if (left < 0) left = 0
      if (days <= 0) days = 7
      if (left > days) left = days
      elapsed = days - left
      expected = elapsed / days * 100
      diff = used - expected
      remaining = 100 - used; if (remaining < 0) remaining = 0
      need = left > 0 ? remaining / (left > 1 ? left : 1) : 0
      if (need > 0 && need < 1) need = 1
      today = used + need; if (today > 100) today = 100
      to_cap = -1
      if (elapsed >= 0.5 && used > 0) to_cap = remaining / (used / elapsed)
      if (used >= 99.5) state = "done"
      else if (to_cap >= 0 && to_cap < left - 0.5) state = (diff > 10 ? "ahead" : "on_pace")
      else if (diff < -10) state = "behind"
      else state = "on_pace"
      if (used >= 100) state = "capped"
      printf "%s\t%.0f\t%.1f\t%.0f\t%.0f\t%.0f\t%.1f\n", state, used, left, need, today, diff, to_cap
    }'
}

format_days() {
  awk -v d="$1" 'BEGIN {
    if (d < 1) printf "%dh", d * 24 + 0.5
    else printf "%dd %dh", int(d), (d - int(d)) * 24
  }'
}

# Soonest-reset account that still has quota to burn (use it or lose it).
pace_pick() {
  local provider="$1" name row state used left best="" best_left=99
  (( $("${provider}_names" | grep -c .) > 1 )) || return 0
  while IFS= read -r name; do
    [[ -n "$name" ]] || continue
    is_account_inactive "$provider" "$name" && continue
    row="$(weekly_pace "$provider" "$name")" || continue
    IFS=$'\t' read -r state used left _ <<<"$row"
    [[ "$state" == "behind" || "$state" == "on_pace" ]] || continue
    jq -e '(.limits.five_hour.used_percent // 0) < 100' "$(usage_file "$provider" "$name")" >/dev/null || continue
    if awk "BEGIN { exit !($left < $best_left) }"; then
      best="$name" best_left="$left"
    fi
  done < <("${provider}_names")
  printf '%s' "$best"
}

# Compact dashboard cell: ✓ on pace, ▼ behind (min %/day to not waste),
# ▲ ahead (time until the cap at the current rate), ★ use this account first.
pace_badge() {
  local provider="$1" name="$2" pick="${3:-}" row state used left need today diff to_cap star=""
  row="$(weekly_pace "$provider" "$name")" || return 0
  IFS=$'\t' read -r state used left need today diff to_cap <<<"$row"
  [[ -n "$pick" && "$pick" == "$name" ]] && star=" ★"
  case "$state" in
    behind)  printf '%s▼ %s%%/d%s%s' "$YELLOW" "$need" "$RESET" "$star" ;;
    ahead)   printf '%s▲ cap %s%s%s' "$RED" "$(format_days "$to_cap" | tr -d ' ')" "$RESET" "$star" ;;
    on_pace) printf '%s✓ %s%%/d%s%s' "$GREEN" "$need" "$RESET" "$star" ;;
    *)       printf '%s– full%s' "$DIM" "$RESET" ;;
  esac
}

score_codex_account() { score_account codex "$1"; }
score_claude_account() { score_account claude "$1"; }

# Inactive accounts are left out: they are never recommended or offered.
provider_recommendations() {
  local provider="$1" name
  while IFS= read -r name; do
    [[ -n "$name" ]] || continue
    is_account_inactive "$provider" "$name" && continue
    score_account "$provider" "$name"
  done < <("${provider}_names") | sort -t $'\t' -k2,2nr
}

codex_recommendations() { provider_recommendations codex; }
claude_recommendations() { provider_recommendations claude; }

best_codex_recommendation() { codex_recommendations | head -1; }
best_claude_recommendation() { claude_recommendations | head -1; }

print_recommendation_bar() {
  local provider="$1" label="$2"
  local best best_fn name score reset5_hours resetw_hours stale usage five week reason rec_label
  best_fn="best_${provider}_recommendation"
  best="$("$best_fn")"
  [[ -n "$best" ]] || {
    if [[ -n "$("${provider}_names")" ]]; then
      printf '%sRecommendation%s\n  Every %s account is marked inactive.\n\n' "$BOLD" "$RESET" "$label"
    else
      printf '%sRecommendation%s\n  No %s accounts found.\n\n' "$BOLD" "$RESET" "$label"
    fi
    return 0
  }

  IFS=$'\t' read -r name score reset5_hours resetw_hours stale <<<"$best"
  usage="$(usage_file "$provider" "$name")"
  if [[ -f "$usage" ]]; then
    five="$(jq -r '.limits.five_hour.used_percent // "-"' "$usage")"
    week="$(jq -r '.limits.weekly.used_percent // "-"' "$usage")"
  else
    five="-"
    week="-"
  fi
  if (( score < 0 )); then
    printf '%sRecommendation%s\n  No %s account recommended. Check usage with aic doctor.\n\n' "$BOLD" "$RESET" "$label"
    return 0
  fi
  if [[ "$week" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
    reason="$(recommendation_reason "$provider" "$five" "$week" "$reset5_hours" "$resetw_hours" "$stale")"
    local period
    period="$(quota_period "$usage")"
    [[ "$period" == 7d ]] || reason="${reason//weekly/$period}"
  else
    reason="refresh usage first"
  fi
  rec_label="$(recommendation_label "$score")"

  printf '%sRecommendation%s\n' "$BOLD" "$RESET"
  printf '  Best now: %s%s%s  (%s, score %s/100)\n' "$CYAN" "$name" "$RESET" "$rec_label" "$score"
  printf '  Reason: %s\n\n' "$reason"
}

print_codex_recommendation_bar() { print_recommendation_bar codex Codex; }
print_claude_recommendation_bar() { print_recommendation_bar claude Claude; }

account_choice_label() {
  local provider="$1" name="$2" best_name="$3" score="$4" usage five week reset5 resetw label suffix
  usage="$(usage_file "$provider" "$name")"
  suffix=""
  [[ "$name" == "$best_name" && "$score" -ge 0 ]] && suffix="  ★ best"
  label="$(recommendation_label "$score")"

  if [[ ! -f "$usage" ]]; then
    if [[ "$provider" == "codex" && "$CODEX_FIVE_HOUR_LIMIT_ENABLED" != "1" ]]; then
      printf '%-18s [5h unlimited] [7d -- → -]  %s%s' "$name" "$label" "$suffix"
    else
      printf '%-18s [5h -- → -] [7d -- → -]  %s%s' "$name" "$label" "$suffix"
    fi
    return
  fi

  if [[ "$(jq -r '.status // "error"' "$usage")" != "ok" ]]; then
    printf '%-18s [usage error]  blocked%s' "$name" "$suffix"
    return
  fi

  five="$(jq -r '.limits.five_hour.used_percent // "-"' "$usage")"
  week="$(jq -r '.limits.weekly.used_percent // "-"' "$usage")"
  reset5="$(format_reset "$usage" five_hour time)"
  resetw="$(format_reset "$usage" weekly datetime)"
  if [[ "$provider" == "codex" && "$CODEX_FIVE_HOUR_LIMIT_ENABLED" != "1" ]]; then
    printf '%-18s [5h unlimited] [%s %3s%% → %s]  %s%s' \
      "$name" "$(quota_period "$usage")" "$week" "$resetw" "$label" "$suffix"
  else
    if [[ "$five" == "-" ]]; then five="--"; else five="$five%"; fi
    printf '%-18s [5h %4s → %s] [%s %3s%% → %s]  %s%s' \
      "$name" "$five" "$reset5" "$(quota_period "$usage")" "$week" "$resetw" "$label" "$suffix"
  fi
}

codex_choice_label() { account_choice_label codex "$1" "$2" "$3"; }
claude_choice_label() { account_choice_label claude "$1" "$2" "$3"; }

print_recommendations() {
  local provider="$1" label="$2" best best_fn best_name name score reset5_hours resetw_hours stale
  print_recommendation_bar "$provider" "$label"
  best_fn="best_${provider}_recommendation"
  best="$("$best_fn")"
  best_name="${best%%$'\t'*}"
  printf '%sAccounts%s\n' "$BOLD" "$RESET"
  while IFS=$'\t' read -r name score reset5_hours resetw_hours stale; do
    [[ -n "$name" ]] || continue
    printf '  '
    account_choice_label "$provider" "$name" "$best_name" "$score"
    printf '\n'
  done < <("${provider}_recommendations")
}

print_codex_recommendations() { print_recommendations codex Codex; }
print_claude_recommendations() { print_recommendations claude Claude; }

# Picker footnote: "2 inactive accounts hidden: a, b" (nothing when none).
inactive_accounts_note() {
  local provider="$1" name list="" count=0
  while IFS= read -r name; do
    [[ -n "$name" ]] && is_account_inactive "$provider" "$name" || continue
    list="${list:+$list, }$name" count=$((count + 1))
  done < <("${provider}_names")
  (( count > 0 )) || return 0
  printf '%s⏸ %d inactive hidden: %s  (Manage accounts → Mark active)%s\n' \
    "$DIM" "$count" "$list" "$RESET"
}

uppercase() {
  printf '%s' "$1" | tr '[:lower:]' '[:upper:]'
}

next_refresh_countdown() {
  local enabled interval_minutes
  enabled="$(jq -r '.schedule.enabled // false' "$CONFIG_FILE")"
  [[ "$enabled" == "true" ]] || { printf 'off'; return 0; }
  scheduler_missing && { printf 'scheduler missing'; return 0; }
  interval_minutes="$(jq -r '.schedule.interval_minutes // 60' "$CONFIG_FILE")"
  [[ "$interval_minutes" =~ ^[0-9]+$ ]] || interval_minutes=60

  local updated updated_epoch now remaining
  updated="$(jq -r '.updated_at // empty' "$REFRESH_STATUS_FILE" 2>/dev/null)"
  [[ -n "$updated" ]] || { printf 'every %sm' "$interval_minutes"; return 0; }
  updated_epoch="$(epoch_from_iso "$updated")"
  [[ -n "$updated_epoch" ]] || { printf 'every %sm' "$interval_minutes"; return 0; }

  now="$(date +%s)"
  remaining=$(( updated_epoch + interval_minutes * 60 - now ))
  if ((remaining <= 0)); then
    printf 'due now'
  elif ((remaining < 60)); then
    printf 'in %ds' "$remaining"
  else
    printf 'in %dm' "$((remaining / 60))"
  fi
}

# Offline diagnostics deliberately omit raw server messages and credentials.
usage_doctor() {
  local provider name file state action enabled interval
  printf 'AI Account Center %s  ·  cached checks\n' "$APP_VERSION"
  if jq -e '.schedule.enabled == true' "$CONFIG_FILE" >/dev/null; then
    interval="$(jq -r '.schedule.interval_minutes' "$CONFIG_FILE")"
    if scheduler_missing; then
      printf 'Schedule  missing launchd job · Settings → Schedule → %sm\n' "$interval"
    else
      printf 'Schedule  configured every %sm\n' "$interval"
    fi
  else
    printf 'Schedule  off\n'
  fi
  for provider in codex claude; do
    enabled="$(jq -r --arg p "$provider" '.monitor[$p].enabled != false' "$CONFIG_FILE")"
    if [[ "$enabled" != true ]]; then
      printf '%s  monitoring disabled\n' "$provider"
      continue
    fi
    while IFS= read -r name; do
      [[ -n "$name" ]] || continue
      file="$(usage_file "$provider" "$name")"
      state=missing
      if [[ -s "$file" ]]; then
        state="$(jq -r '
          if .status == "ok" then
            if (.limits.weekly.used_percent | type) != "number" then "incomplete"
            elif (now - (try (.checked_at | fromdateiso8601) catch 0)) > 1800 then "stale"
            else "ok" end
          else .retry.kind // "legacy" end' "$file" 2>/dev/null)" || state=invalid
      fi
      if [[ "$state" == legacy ]]; then
        state="$(jq -r '.error // ""' "$file" | retry_kind)"
      fi
      case "$state" in
        ok) action="$(quota_period "$file") quota" ;;
        org-policy) action="Ask the organization admin about OAuth access" ;;
        re-login) action="Manage accounts → $name → Re-login" ;;
        rate-limit) action="Eligible on next refresh" ;;
        *) action="aic refresh $provider $name" ;;
      esac
      local hold
      if hold="$(retry_hold "$provider" "$name")"; then
        case "$state" in
          re-login|org-policy) action="$hold · $action" ;;
          *) action="$hold" ;;
        esac
      fi
      printf '%-26s %-11s %s\n' "$provider/$name" "$state" "$action"
    done < <("${provider}_names")
  done
}
