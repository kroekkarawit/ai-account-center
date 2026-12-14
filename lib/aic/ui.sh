# shellcheck shell=bash
# aic module: ui
# TUI primitives (choose_from, menus), dashboard/status rendering, help, settings
# Sourced by lib/aic/_load.sh; not executed directly.

supports_utf8() {
  case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in
    *UTF-8*|*utf8*|*UTF8*) return 0 ;;
    *) return 1 ;;
  esac
}

menu_icon() {
  local name="$1"
  if supports_utf8; then
    case "$name" in
      codex-switch) printf '◆' ;;
      codex-open) printf '▶' ;;
      codex-login) printf '◎' ;;
      codex-add) printf '＋' ;;
      codex-import) printf '⇢' ;;
      add-codex) printf '＋' ;;
      add-claude) printf '◈' ;;
      claude-switch) printf '◆' ;;
      model-launch) printf '◉' ;;
      claude-login) printf '◇' ;;
      claude-import) printf '⇠' ;;
      manage) printf '✎' ;;
      transfer) printf '⇄' ;;
      export) printf '⇪' ;;
      import) printf '⇩' ;;
      refresh) printf '↻' ;;
      schedule) printf '⏱' ;;
      remove) printf '×' ;;
      list) printf '☷' ;;
      help) printf '?' ;;
      exit) printf '⌫' ;;
      *) printf '•' ;;
    esac
  else
    case "$name" in
      codex-switch) printf 'C>' ;;
      codex-open) printf 'C$' ;;
      codex-login) printf 'C@' ;;
      codex-add) printf 'C+' ;;
      codex-import) printf 'C<' ;;
      add-codex) printf 'C+' ;;
      add-claude) printf 'A+' ;;
      claude-switch) printf 'A>' ;;
      model-launch) printf 'M>' ;;
      claude-login) printf 'A@' ;;
      claude-import) printf 'A<' ;;
      manage) printf 'M~' ;;
      transfer) printf 'IO' ;;
      export) printf 'E>' ;;
      import) printf 'I<' ;;
      refresh) printf 'R*' ;;
      schedule) printf 'T~' ;;
      remove) printf 'X-' ;;
      list) printf 'L=' ;;
      help) printf '??' ;;
      exit) printf 'Q!' ;;
      *) printf '--' ;;
    esac
  fi
}

# One-column dashboard marker for an inactive account (⏸ can render 2 wide).
inactive_marker() {
  if supports_utf8; then printf '‖'; else printf '#'; fi
}

# Two-column account marker for the dashboard: a colored "> " (active) or
# "‖ " (inactive), else blank, so the name never sits flush against it.
account_marker() {
  local provider="$1" name="$2" active_name="$3"
  if [[ -n "$active_name" && "$active_name" == "$name" ]]; then
    printf '%s%s>%s ' "$GREEN" "$BOLD" "$RESET"
  elif is_account_inactive "$provider" "$name"; then
    printf '%s%s%s ' "$YELLOW" "$(inactive_marker)" "$RESET"
  else
    printf '  '
  fi
}

menu_item() {
  local icon="$1" text="$2" action="$3"
  printf '%s  %s::%s' "$(menu_icon "$icon")" "$text" "$action"
}

manage_account_menu() {
  local options=() item provider name
  while IFS= read -r name; do
    [[ -n "$name" ]] && options+=("Codex  | $name")
  done < <(codex_names)
  while IFS= read -r name; do
    [[ -n "$name" ]] && options+=("Claude | $name")
  done < <(claude_names)

  [[ "${#options[@]}" -gt 0 ]] || { warn "No accounts found."; return 1; }

  item="$(choose_from "Select account to manage" "${options[@]}")" || return 1
  provider="${item%%|*}"
  provider="${provider// /}"
  name="${item#*| }"
  name="${name## }"

  local sub_options=()
  if [[ "$provider" == "Codex" ]]; then
    sub_options=(
      "◆  Switch to this account::switch"
      "↻  Refresh this account::refresh"
      "✎  Rename::rename"
      "◎  Re-login with browser::relogin"
      "⇢  Re-import auth.json::reimport"
      "×  Remove::remove"
    )
  elif [[ "$(claude_account_kind "$name")" == "oauth" ]]; then
    sub_options=(
      "◆  Switch to this account (global)::switch"
      "↻  Refresh this account::refresh"
      "✎  Rename::rename"
      "◇  Re-login OAuth::relogin"
      "×  Remove::remove"
    )
  else
    sub_options=(
      "↻  Refresh this account::refresh"
      "✎  Rename::rename"
      "×  Remove::remove"
    )
  fi

  local pkey; pkey="$(printf '%s' "$provider" | tr '[:upper:]' '[:lower:]')"
  if is_account_inactive "$pkey" "$name"; then
    # Switching would be refused anyway, so offer "Mark active" in its place.
    local opt kept=()
    for opt in "${sub_options[@]}"; do [[ "$opt" == *::switch ]] || kept+=("$opt"); done
    sub_options=("▶  Mark active (allow switching again)::activate" "${kept[@]}")
  else
    sub_options+=("⏸  Mark inactive (block switching to it)::deactivate")
  fi

  local sub_action new_name
  sub_action="$(choose_from "Manage $provider: $name$(is_account_inactive "$pkey" "$name" && printf '  [%s]' "$(inactive_label "$pkey" "$name")")" "${sub_options[@]}")" || return 1
  sub_action="${sub_action##*::}"

  case "$sub_action" in
    switch)
      if [[ "$provider" == "Codex" ]]; then
        with_lock switch_codex_impl "$name" confirm
      else
        switch_claude_impl "$name" confirm
      fi
      ;;
    refresh)
      if [[ "$provider" == "Codex" ]]; then
        refresh_codex_account "$name"
      else
        refresh_claude_account "$name"
      fi
      ;;
    rename)
      printf 'New name: '
      IFS= read -r new_name
      [[ -n "$new_name" ]] || return 0
      if [[ "$provider" == "Codex" ]]; then
        with_lock rename_codex_account "$name" "$new_name"
      else
        rename_claude_account "$name" "$new_name"
      fi
      ;;
    relogin)
      if [[ "$provider" == "Codex" ]]; then
        with_lock relogin_codex_browser "$name" && refresh_codex_account "$name"
      else
        with_lock relogin_claude_oauth "$name" && refresh_claude_account "$name"
      fi
      ;;
    reimport)
      with_lock reimport_codex_auth_json "$name" && refresh_codex_account "$name"
      ;;
    activate)
      clear_account_inactive "$pkey" "$name"
      printf '%s account %s is active again — it can be switched to.\n' "$provider" "$name"
      ;;
    deactivate)
      mark_account_inactive_interactive "$pkey" "$name"
      ;;
    remove)
      local answer
      answer="$(choose_from "Remove $provider account '$name'?" "No, cancel" "Yes, remove it")" || return 1
      if [[ "$answer" == "Yes, remove it" ]]; then
        if [[ "$provider" == "Codex" ]]; then
          with_lock remove_codex_impl "$name"
        else
          remove_claude "$name"
        fi
      fi
      ;;
  esac
}

# Ask how long, then mark the account inactive. "Until I turn it back on"
# is the default; timed holds expire on their own.
mark_account_inactive_interactive() {
  local provider="$1" name="$2" choice until=0 active
  choice="$(choose_from "Block switching to '$name' for how long?" \
    "Until I turn it back on::0" \
    "1 hour::3600" \
    "5 hours::18000" \
    "24 hours::86400" \
    "7 days::604800")" || return 1
  choice="${choice##*::}"
  (( choice > 0 )) && until=$(( $(date +%s) + choice ))
  set_account_inactive "$provider" "$name" "$until"
  printf 'Account %s marked %s. It is hidden from switch lists and cannot be switched to.\n' \
    "$name" "$(inactive_label "$provider" "$name")"
  if [[ "$provider" == "codex" ]]; then active="$(active_codex_name)"; else active="$(active_claude_name)"; fi
  [[ "$active" == "$name" ]] &&
    printf '%sNote: %s is the current global account. It stays active until you switch to another one.%s\n' \
      "$YELLOW" "$name" "$RESET"
  return 0
}

print_dashboard_header() {
  local active schedule_text title_line state_line timezone
  active="$(active_codex_name)"
  timezone="$(jq -r '.display.timezone // "Asia/Bangkok"' "$CONFIG_FILE")"
  schedule_text="$(next_refresh_countdown)"

  local on_tty=""
  [[ -t 1 ]] && on_tty=tty
  if (( $(status_columns "$on_tty") < 110 )); then
    # Split-pane header: one line; the table's ">" already marks active accounts.
    printf '%s%sAI ACCOUNT CENTER%s %sv%s · refresh %s · %s%s\n' \
      "$CYAN" "$BOLD" "$RESET" "$DIM" "$APP_VERSION" "$schedule_text" "$timezone" "$RESET"
    return 0
  fi

  title_line="AI ACCOUNT CENTER  v$APP_VERSION"
  state_line="Active Codex: ${active:-none}  |  Next refresh: $schedule_text  |  TZ: $timezone"
  printf '%s+------------------------------------------------------------------------------+%s\n' "$CYAN" "$RESET"
  printf '%s|%s %s%-76s%s %s|%s\n' \
    "$CYAN" "$RESET" "$BOLD" "$title_line" "$RESET" "$CYAN" "$RESET"
  printf '%s|%s %-76s %s|%s\n' \
    "$CYAN" "$RESET" "$state_line" "$CYAN" "$RESET"
  printf '%s+------------------------------------------------------------------------------+%s\n' "$CYAN" "$RESET"
}

# Terminal width for layout decisions. Pass "tty" when the caller's stdout is a
# terminal — test `-t 1` into a variable first, because inside any $(...)
# stdout is a pipe. Non-terminal output (pipes, tests) gets the wide layout unless
# AIC_COLUMNS says otherwise.
status_columns() {
  local cols="${AIC_COLUMNS:-}"
  if [[ -z "$cols" && "${1:-}" == "tty" ]]; then
    cols="$(stty size </dev/tty 2>/dev/null | awk '{print $2}')"
    [[ "$cols" =~ ^[0-9]+$ && "$cols" -gt 0 ]] || cols="$(tput cols </dev/tty 2>/dev/null || true)"
    [[ "$cols" =~ ^[0-9]+$ ]] || cols="${COLUMNS:-}"
  fi
  [[ "$cols" =~ ^[0-9]+$ ]] || cols=200
  printf '%s' "$cols"
}

# Fit a plain-text line to WIDTH, ending in "…" when cut.
fit_width() {
  perl -CSA -e 'my ($t, $w) = @ARGV; print length($t) <= $w ? $t : substr($t, 0, $w - 1) . "\x{2026}"' -- "$1" "$2" 2>/dev/null ||
    printf '%s' "$1"
}

compact_quota_cell() {
  local used="$1" reset="$2" width="$3" color
  if [[ ! "$used" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
    printf "%s░░░░░ %-$((width - 6))s%s" "$DIM" "  -- -" "$RESET"
    return
  fi
  color="$(quota_color "$used")"
  printf "%s%s %3.0f%% %-$((width - 11))s%s" "$color" "$(QUOTA_BAR_WIDTH=5 quota_bar "$used")" "$used" "$reset" "$RESET"
}

# Narrow layout (≤ ~72 columns) for split panes: providers become group
# headings, bars shrink, and the weekly reset shows as "Sat 11:26".
print_status_compact() {
  local cols="$1" active_name provider dir file name usage marker status five week pick label color
  local errors=() timezone epoch resetw
  timezone="$(jq -r '.display.timezone // "Asia/Bangkok"' "$CONFIG_FILE")"
  printf '%s   %-16s %-18s %-20s %s%s\n' "$BOLD" "ACCOUNT" "5H" "LIMIT" "PACE" "$RESET"
  for provider in codex claude; do
    if [[ "$provider" == "codex" ]]; then
      dir="$CODEX_ACCOUNTS_DIR" color="$CYAN" active_name="$(active_codex_name)"
    else
      dir="$CLAUDE_ACCOUNTS_DIR" color="$MAGENTA" active_name="$(active_claude_name)"
    fi
    compgen -G "$dir/*.json" >/dev/null || continue
    printf '%s%s%s\n' "$color$BOLD" "$(uppercase "$provider")" "$RESET"
    pick="$(pace_pick "$provider")"
    for file in "$dir"/*.json; do
      [[ -e "$file" ]] || continue
      name="$(basename "$file" .json)"
      usage="$(usage_file "$provider" "$name")"
      marker="$(account_marker "$provider" "$name" "$active_name")"
      printf ' %s%-16s ' "$marker" "$(fit_width "$name" 16)"
      if [[ ! -f "$usage" ]]; then
        printf '%sno usage yet — refresh%s\n' "$DIM" "$RESET"
        continue
      fi
      status="$(jq -r '.status // "error"' "$usage")"
      if [[ "$status" != "ok" ]]; then
        local hint
        hint="$(retry_hold "$provider" "$name" || true)"
        errors+=("$provider/$name: ${hint:+$hint · }$(jq -r '.error // "unknown"' "$usage")")
        printf '%sERR — see errors below%s\n' "$RED" "$RESET"
        continue
      fi
      five="$(jq -r '.limits.five_hour.used_percent // "-"' "$usage")"
      week="$(jq -r '.limits.weekly.used_percent // "-"' "$usage")"
      if [[ "$provider" == "codex" && "$CODEX_FIVE_HOUR_LIMIT_ENABLED" != "1" ]]; then
        printf "%s%-18s%s " "$GREEN" "unlimited" "$RESET"
      else
        compact_quota_cell "$five" "$(format_reset "$usage" five_hour time)" 18
        printf ' '
      fi
      epoch="$(reset_epoch "$usage" weekly)"
      resetw="-"
      [[ -n "$epoch" ]] && resetw="$(TZ="$timezone" date -r "$epoch" '+%a %H:%M' 2>/dev/null ||
        TZ="$timezone" date -d "@$epoch" '+%a %H:%M' 2>/dev/null)"
      if [[ "$(quota_period "$usage")" != 7d ]]; then
        resetw="$(quota_period "$usage") $(TZ="$timezone" date -r "$epoch" '+%m/%d' 2>/dev/null || TZ="$timezone" date -d "@$epoch" '+%m/%d' 2>/dev/null)"
      else
        [[ -z "$epoch" ]] || resetw="7d $(TZ="$timezone" date -r "$epoch" '+%a %H' 2>/dev/null || TZ="$timezone" date -d "@$epoch" '+%a %H' 2>/dev/null)"
      fi
      compact_quota_cell "$week" "$resetw" 20
      printf ' %s\n' "$(pace_badge "$provider" "$name" "$pick")"
    done
  done
  printf '%s✓ on track  ▼ behind (min/day)  ▲ caps early  ★ use first  %s%s%s%s inactive%s\n' "$DIM" "$YELLOW" "$(inactive_marker)" "$RESET" "$DIM" "$RESET"

  if [[ "${#errors[@]}" -gt 0 ]]; then
    printf '\n%s%s[!] ERRORS%s\n' "$BOLD" "$RED" "$RESET"
    local error
    for error in "${errors[@]}"; do
      printf '  %s!%s %s\n' "$RED" "$RESET" "$(fit_width "$error" $((cols - 5)))"
    done
  fi
}

print_status() {
  local cols on_tty=""
  [[ -t 1 ]] && on_tty=tty
  cols="$(status_columns "$on_tty")"
  if (( cols < 110 )); then
    print_status_compact "$cols"
    return
  fi
  local active_codex active_claude active_name
  active_codex="$(active_codex_name)"
  active_claude="$(active_claude_name)"
  local errors=()
  printf '%s%-9s   %-17s %-29s %-37s %s%s\n' \
    "$BOLD" "PROVIDER" "ACCOUNT" "5-HOUR STATUS" "LONG-TERM LIMIT" "PACE" "$RESET"
  printf '%s%-9s   %-17s %-29s %-37s %s%s\n' \
    "$DIM" "--------" "-----------------" "----------------------------" "-------------------------------------" "---------" "$RESET"

  local provider provider_label provider_color dir file name usage marker status five week reset5 resetw pick
  for provider in codex claude; do
    pick="$(pace_pick "$provider")"
    provider_label="$(uppercase "$provider")"
    if [[ "$provider" == "codex" ]]; then
      dir="$CODEX_ACCOUNTS_DIR"
      provider_color="$CYAN"
      active_name="$active_codex"
    else
      dir="$CLAUDE_ACCOUNTS_DIR"
      provider_color="$MAGENTA"
      active_name="$active_claude"
    fi

    for file in "$dir"/*.json; do
      [[ -e "$file" ]] || continue
      name="$(basename "$file" .json)"
      usage="$(usage_file "$provider" "$name")"
      marker="$(account_marker "$provider" "$name" "$active_name")"

      if [[ ! -f "$usage" ]]; then
        printf '%s%-9s%s %s%-17s ' "$provider_color" "$provider_label" "$RESET" "$marker" "$(fit_width "$name" 17)"
        if [[ "$provider" == "codex" && "$CODEX_FIVE_HOUR_LIMIT_ENABLED" != "1" ]]; then
          format_codex_unlimited_badge
          printf ' '
          printf '%s%s%s\n' "$DIM" "[7d ░░░░░░░░░░  -- → -]" "$RESET"
        else
          printf '%s%s %s%s\n' \
            "$DIM" "[5h ░░░░░░░░░░  -- → -]" "[7d ░░░░░░░░░░  -- → -]" "$RESET"
        fi
        continue
      fi

      status="$(jq -r '.status // "error"' "$usage")"
      if [[ "$status" != "ok" ]]; then
        local full_error
        full_error="$(jq -r '.error // "unknown"' "$usage")"
        local hint
        hint="$(retry_hold "$provider" "$name" || true)"
        errors+=("$provider/$name: ${hint:+$hint · }$full_error")
        printf '%s%-9s%s %s%-17s %s' \
          "$provider_color" "$provider_label" "$RESET" "$marker" "$(fit_width "$name" 17)" "$RED"
        if [[ "$provider" == "codex" && "$CODEX_FIVE_HOUR_LIMIT_ENABLED" != "1" ]]; then
          format_codex_unlimited_badge
          printf ' %s%s\n' "[7d !!!!!!!!!! ERR → see errors]" "$RESET"
        else
          printf '%s %s%s\n' "[5h !!!!!!!!!! ERR → -]" "[7d !!!!!!!!!! ERR → see errors]" "$RESET"
        fi
        continue
      fi

      five="$(jq -r '.limits.five_hour.used_percent // "-"' "$usage")"
      week="$(jq -r '.limits.weekly.used_percent // "-"' "$usage")"
      reset5="$(format_reset "$usage" five_hour time)"
      resetw="$(format_reset "$usage" weekly datetime)"
      printf '%s%-9s%s %s%-17s ' "$provider_color" "$provider_label" "$RESET" "$marker" "$(fit_width "$name" 17)"
      if [[ "$provider" == "codex" && "$CODEX_FIVE_HOUR_LIMIT_ENABLED" != "1" ]]; then
        format_codex_unlimited_badge
        printf ' '
      else
        format_quota_badge "5h" "$five" "$reset5"
        printf ' '
      fi
      format_quota_badge "$(quota_period "$usage")" "$week" "$resetw"
      printf ' %s\n' "$(pace_badge "$provider" "$name" "$pick")"
    done
  done
  printf '%sPACE: ✓ on track · ▼ behind (min %%/day) · ▲ caps before reset · ★ use first   %s>%s%s active · %s%s%s%s inactive%s\n' \
    "$DIM" "$GREEN" "$RESET" "$DIM" "$YELLOW" "$(inactive_marker)" "$RESET" "$DIM" "$RESET"

  if [[ "${#errors[@]}" -gt 0 ]]; then
    printf '\n%s%s[!] ERRORS%s\n' "$BOLD" "$RED" "$RESET"
    local error
    for error in "${errors[@]}"; do
      printf '  %s!%s %s\n' "$RED" "$RESET" "$error"
    done
  fi
}

choose_from() {
  local prompt="$1"
  shift
  local options=("$@")
  [[ "${#options[@]}" -gt 0 ]] || return 1

  local selected=0 key rest i lines
  lines=$((${#options[@]} + 3))
  if [[ -t 0 ]]; then
    exec 3<&0
  elif [[ -r /dev/tty ]]; then
    { exec 3</dev/tty; } 2>/dev/null || return 1
  else
    return 1
  fi

  option_label() {
    local value="$1"
    printf '%s' "${value%%::*}"
  }

  local show_numbers=0
  ((${#options[@]} >= 2)) && show_numbers=1
  local max_shortcut=9
  ((${#options[@]} < max_shortcut)) && max_shortcut="${#options[@]}"

  local rendered=0
  while true; do
    if ((rendered == 0)); then
      printf '%s%s%s\n' "$BOLD" "$prompt" "$RESET" >&2
      if ((show_numbers)); then
        printf '%s  Up/Down or j/k, Enter to confirm, 1-%d to jump+confirm, Esc/q cancel%s\n' \
          "$DIM" "$max_shortcut" "$RESET" >&2
      else
        printf '%s  Use Up/Down or j/k, Enter to select, Esc/q to cancel%s\n' "$DIM" "$RESET" >&2
      fi
      for ((i = 0; i < ${#options[@]}; i++)); do
        local label
        label="$(option_label "${options[$i]}")"
        local num_prefix
        ((show_numbers && i < 9)) && num_prefix="$((i+1)) " || num_prefix="   "
        if ((i == selected)); then
          printf ' %s%s%s> %-44s%s\n' "$DIM" "$num_prefix" "$RESET$CYAN$REVERSE" "$label" "$RESET" >&2
        else
          printf ' %s%s%s  %-44s%s\n' "$DIM" "$num_prefix" "$RESET" "$label" "$RESET" >&2
        fi
      done
      printf '\n' >&2
      rendered=1
    fi

    if [[ "${AIC_REDRAW_ON_REFRESH_DONE:-}" == "1" ]]; then
      IFS= read -r -s -n 1 -t 1 key <&3 || {
        if [[ -f "$REFRESH_REDRAW_FILE" ]]; then
          rm -f "$REFRESH_REDRAW_FILE"
          printf '\033[%dA\033[J' "$lines" >&2
          exec 3<&-
          printf '%s\n' "__AIC_REDRAW__"
          return 0
        fi
        continue
      }
    else
      IFS= read -r -s -n 1 key <&3 || {
        exec 3<&-
        return 1
      }
    fi
    if [[ "$key" == $'\033' ]]; then
      rest=""
      IFS= read -r -s -n 2 -t 1 rest <&3 || true
      key+="$rest"
    fi

    printf '\033[%dA\033[J' "$lines" >&2
    rendered=0
    case "$key" in
      $'\033[A'|k|K)
        selected=$(((selected - 1 + ${#options[@]}) % ${#options[@]}))
        ;;
      $'\033[B'|j|J)
        selected=$(((selected + 1) % ${#options[@]}))
        ;;
      ""|$'\n'|$'\r')
        exec 3<&-
        printf '%s\n' "${options[$selected]}"
        return 0
        ;;
      q|Q|$'\033')
        exec 3<&-
        return 1
        ;;
      [1-9])
        if ((show_numbers && key <= ${#options[@]} && key <= 9)); then
          exec 3<&-
          printf '%s\n' "${options[$((key - 1))]}"
          return 0
        fi
        ;;
    esac
  done
}

# Multi-select checkbox picker. Prints the ::value of each checked option, one
# per line. Space toggles, 'a' toggles all, Enter confirms, Esc/q cancels.
choose_multi() {
  local prompt="$1"
  shift
  local options=("$@")
  [[ "${#options[@]}" -gt 0 ]] || return 1

  local selected=() i cursor=0 key rest lines box label anyoff
  for ((i = 0; i < ${#options[@]}; i++)); do selected[i]=0; done
  lines=$((${#options[@]} + 3))

  if [[ -t 0 ]]; then
    exec 3<&0
  elif [[ -r /dev/tty ]]; then
    { exec 3</dev/tty; } 2>/dev/null || return 1
  else
    return 1
  fi

  local rendered=0
  while true; do
    if ((rendered == 0)); then
      printf '%s%s%s\n' "$BOLD" "$prompt" "$RESET" >&2
      printf '%s  Up/Down or j/k · Space toggle · a all · Enter confirm · Esc/q cancel%s\n' \
        "$DIM" "$RESET" >&2
      for ((i = 0; i < ${#options[@]}; i++)); do
        label="${options[$i]%%::*}"
        ((selected[i])) && box="[x]" || box="[ ]"
        if ((i == cursor)); then
          printf ' %s%s %-42s%s\n' "$REVERSE$CYAN" "$box" "$label" "$RESET" >&2
        else
          printf ' %s %-42s\n' "$box" "$label" >&2
        fi
      done
      printf '\n' >&2
      rendered=1
    fi

    IFS= read -r -s -n 1 key <&3 || {
      exec 3<&-
      return 1
    }
    if [[ "$key" == $'\033' ]]; then
      rest=""
      IFS= read -r -s -n 2 -t 1 rest <&3 || true
      key+="$rest"
    fi

    printf '\033[%dA\033[J' "$lines" >&2
    rendered=0
    case "$key" in
      $'\033[A'|k|K) cursor=$(((cursor - 1 + ${#options[@]}) % ${#options[@]})) ;;
      $'\033[B'|j|J) cursor=$(((cursor + 1) % ${#options[@]})) ;;
      ' ') ((selected[cursor] = !selected[cursor])) ;;
      a|A)
        anyoff=0
        for ((i = 0; i < ${#options[@]}; i++)); do ((selected[i])) || anyoff=1; done
        for ((i = 0; i < ${#options[@]}; i++)); do selected[i]=$anyoff; done
        ;;
      ""|$'\n'|$'\r')
        exec 3<&-
        for ((i = 0; i < ${#options[@]}; i++)); do
          ((selected[i])) && printf '%s\n' "${options[$i]##*::}"
        done
        return 0
        ;;
      q|Q|$'\033')
        exec 3<&-
        return 1
        ;;
    esac
  done
}

confirm_action() {
  local prompt="$1" answer
  answer="$(choose_from "$prompt" "No, cancel" "Yes, remove it")" || return 1
  [[ "$answer" == "Yes, remove it" ]]
}

interactive_remove() {
  local options=() item provider name
  while IFS= read -r name; do
    [[ -n "$name" ]] && options+=("Codex  | $name")
  done < <(codex_names)
  while IFS= read -r name; do
    [[ -n "$name" ]] && options+=("Claude | $name")
  done < <(claude_names)

  [[ "${#options[@]}" -gt 0 ]] || {
    warn "No accounts to remove."
    return 1
  }

  item="$(choose_from "Select account to remove" "${options[@]}")" || return 1
  provider="${item%%|*}"
  provider="${provider// /}"
  name="${item#*| }"

  confirm_action "Remove $provider account '$name'?" || return 1
  if [[ "$provider" == "Codex" ]]; then
    with_lock remove_codex_impl "$name"
  else
    remove_claude "$name"
  fi
}

help_content_en() {
  cat <<HELP
AI ACCOUNT CENTER - USER GUIDE

OVERVIEW
AI Account Center stores multiple Codex account credentials, switches the
active Codex CLI account, and monitors Codex and Claude subscription limits.
All account data is stored locally under ~/.ai-account-center.

KEYBOARD CONTROLS
Up / Down       Move through menus or scroll this guide
j / k           Alternative navigation keys
PageUp/PageDown Scroll one page
Home / End      Jump to the beginning or end
Enter           Select the highlighted menu item
Esc / q         Cancel or close the current screen

DASHBOARD
The > marker identifies the active Codex account stored by Account Center.
The percentage in each badge is usage consumed, not quota remaining. Codex and
Claude show their 5-hour and 7-day usage windows when reported.

  [5h ███░░░░░░░  34% -> 16:50]
  [7d █████████░  94% -> Jun 16, 16:50]

Green means low usage, yellow means at least 70% used, and red means at least
90% used. Reset times use Asia/Bangkok unless changed in config.json.

ADD A CODEX ACCOUNT
Choose "Add account -> Codex", then one of:
  Login with browser    - opens Codex OAuth in a temporary CODEX_HOME
  Save current session  - saves the current ~/.codex/auth.json
  Import from file or paste - paste the JSON, a file path, or the clipboard
Enter a short name such as personal or company. To bring an account from
another computer, copy its auth.json over and use "Import from file or paste".

SWITCH CODEX
Choose "Switch account -> Codex account", pick one, and press Enter; Account
Center atomically replaces ~/.codex/auth.json. To run Codex with the active
account afterward, just run `codex` in your terminal.

If Codex is open, Account Center shows each owning app, project, and whether its
agent is WORKING or IDLE before asking to close the sessions and switch.

CLAUDE ACCOUNTS
  Account (OAuth login)  - has a refresh token; switches GLOBALLY (written to
                           the keychain, so every terminal + VS Code + extension
                           uses it). Add under "Add account -> Claude".

ADD A CLAUDE ACCOUNT (global switch)
Choose "Add account -> Claude":
  Login with OAuth      - normal Claude subscription OAuth
  Import current login  - import this machine's Claude Code login
Both capture a refresh token for this machine, so the account switches across
local clients. Do not clone Claude keychain credentials across machines; Claude
refresh tokens rotate, and the first machine to refresh invalidates the stale
copy.

RUN A PROFILE SESSION  (this terminal only)
"Run a profile session -> Codex / Claude" launches the CLI for ONE terminal, so
it runs alongside your global account. For Claude it lists:
  Parallel account  - run another Claude account here, on ITS OWN quota (great
                      for burning two accounts at once near a weekly reset).
                      Accounts launch from an isolated, pre-seeded
                      CLAUDE_CONFIG_DIR containing .credentials.json, so they
                      use subscription OAuth quota, avoid keychain hijack, and
                      skip the first-run wizard.
                      The global-active account is hidden; an account already
                      running is shown but flagged "running" (never hidden).
  Model / provider  - alternate model or API provider (DeepSeek / custom).
Reclaiming: switching globally to an account that is running in a parallel
session offers to terminate that session; its latest token is synced back
automatically, so you never re-import. Closing the terminal also frees the
session.

MONITORING
"Refresh all usage" skips accounts on cooldown or awaiting re-login.
Use Manage accounts → Refresh this account to retry immediately.
Codex usage is read from account/rateLimits/read without an inference prompt.
Claude full OAuth uses its usage endpoint.

BACKGROUND SCHEDULE
Open "Settings" and set a schedule interval (15m, 30m, 1h, 2h, 4h, 6h) or turn
it off. macOS uses launchd, so the terminal does not need to stay open. The
computer must be awake and connected to the internet when the refresh runs.

MANAGE OR REMOVE AN ACCOUNT
"Manage accounts" lets you switch, refresh, rename, re-login, re-import, or
remove a single account. Removing an active Codex profile does not delete the
live ~/.codex/auth.json and does not log the account out; it only removes
Account Center's saved copy.

INACTIVE ACCOUNTS
"Manage accounts -> Mark inactive" blocks switching to an account, e.g. while
someone else is using it heavily and its quota could run out mid-task. Pick a
duration (1h, 5h, 24h, 7d) or "until I turn it back on". While inactive the
account is hidden from switch lists, recommendations, and parallel sessions,
and any switch to it is refused. The dashboard marks it with ‖. If it is the
current global account it stays live until you switch away. Turn it back on
with "Manage accounts -> Mark active".

DIAGNOSTICS
Help -> Diagnostics prints environment, command paths, token expiry, and a
live rate-limit check for troubleshooting.

COMMAND LINE (for scripts and the background scheduler)
aic                 open this menu
aic status          print cached usage for all accounts
aic refresh         refresh all accounts (or: aic refresh codex NAME)
aic update          update from GitHub
aic uninstall       remove the install (keeps account data)
Everything else - switching, adding, model launch, schedule, remove - is here
in the menu.

FILES
Source code: $APP_DIR
Private data: ~/.ai-account-center
Live Codex credential: ~/.codex/auth.json
HELP
}

help_content_th() {
  cat <<HELP
AI ACCOUNT CENTER - คู่มือการใช้งาน

ภาพรวม
AI Account Center ใช้เก็บบัญชี Codex หลายบัญชี สลับบัญชีที่ Codex CLI ใช้งาน
และตรวจสอบ limit ของ Codex กับ Claude ในที่เดียว ข้อมูลบัญชีทั้งหมดเก็บไว้ใน
เครื่องที่ ~/.ai-account-center

ปุ่มควบคุม
ขึ้น / ลง         เลื่อนเมนูหรือเลื่อนอ่านคู่มือ
j / k             ปุ่มสำรองสำหรับเลื่อน
PageUp/PageDown   เลื่อนครั้งละหนึ่งหน้า
Home / End        ไปต้นเอกสารหรือท้ายเอกสาร
Enter             เลือกรายการที่ highlight
Esc / q           ยกเลิกหรือปิดหน้าปัจจุบัน

หน้า DASHBOARD
เครื่องหมาย > แสดงบัญชี Codex ที่ active อยู่ใน Account Center
เปอร์เซ็นต์ใน badge คือจำนวนที่ใช้ไปแล้ว ไม่ใช่จำนวนที่เหลือ
Codex และ Claude จะแสดง usage ทั้งช่วง 5 ชั่วโมงและ 7 วันเมื่อมีข้อมูล

  [5h ███░░░░░░░  34% -> 16:50]
  [7d █████████░  94% -> Jun 16, 16:50]

สีเขียวหมายถึงใช้ไม่มาก สีเหลืองหมายถึงใช้ตั้งแต่ 70% และสีแดงหมายถึงใช้
ตั้งแต่ 90% เวลา reset แสดงเป็น Asia/Bangkok เว้นแต่แก้ใน config.json

เพิ่มบัญชี CODEX
เลือก "Add account -> Codex" แล้วเลือกอย่างใดอย่างหนึ่ง:
  Login with browser        - เปิด Codex OAuth ใน CODEX_HOME ชั่วคราว
  Save current session      - บันทึก ~/.codex/auth.json ปัจจุบัน
  Import from file or paste - แปะ JSON, ใส่ path ไฟล์ หรือใช้ clipboard
ตั้งชื่อสั้น ๆ เช่น personal หรือ company ถ้าจะย้ายบัญชีจากอีกเครื่อง ให้ copy
ไฟล์ auth.json มา แล้วใช้ "Import from file or paste"

สลับ CODEX
เลือก "Switch account -> Codex account" เลือกบัญชีแล้วกด Enter ระบบจะเปลี่ยน
~/.codex/auth.json แบบ atomic จะเปิด Codex ด้วยบัญชีที่ active ก็รันคำสั่ง `codex`
ได้เลย

ถ้า Codex เปิดอยู่ ระบบจะแสดง app เจ้าของ session, project และสถานะ agent ว่า
WORKING หรือ IDLE ก่อนถามว่าจะปิด session ทั้งหมดแล้วสลับบัญชีหรือไม่

บัญชี CLAUDE
  บัญชี (OAuth login) - มี refresh token สลับได้ระดับ GLOBAL (เขียนลง keychain
                        ทุก terminal + VS Code + extension จะใช้บัญชีนี้)
                        เพิ่มที่ "Add account -> Claude"

เพิ่มบัญชี CLAUDE (สลับระดับ global)
เลือก "Add account -> Claude":
  Login with OAuth      - Claude subscription OAuth ตามปกติ
  Import current login  - ใช้ login ที่ Claude Code มีอยู่บนเครื่องนี้
ทั้งสองวิธีเก็บ refresh token สำหรับเครื่องนี้ จึงสลับได้ใน local clients
อย่า clone Claude keychain credential ข้ามเครื่อง เพราะ refresh token rotate;
เครื่องแรกที่ refresh จะทำให้ copy เก่าใช้ต่อไม่ได้

RUN A PROFILE SESSION  (เฉพาะ terminal นี้)
"Run a profile session -> Codex / Claude" เปิด CLI สำหรับ terminal เดียว รันคู่ขนานกับ
บัญชี global ได้ ฝั่ง Claude จะลิสต์:
  Parallel account - รันอีกบัญชีที่นี่ ใช้ quota ของบัญชีนั้นเอง (เหมาะตอนใกล้ reset
                     รายสัปดาห์ อยากเบิร์นสองบัญชีพร้อมกัน) บัญชีเปิดจาก
                     CLAUDE_CONFIG_DIR แยกที่ seed .credentials.json ไว้แล้ว จึงใช้ quota
                     subscription OAuth, ไม่โดน keychain hijack, และไม่ขึ้น wizard ตั้งค่า
                     บัญชี global-active จะถูกซ่อน ส่วนบัญชีที่รันอยู่แล้วจะแสดงพร้อมป้าย
                     "running" (ไม่ซ่อน จะได้ไม่หายไป)
  Model / provider - โมเดล/provider อื่น (DeepSeek/custom)
การเรียกคืน: ถ้าสลับ global ไปบัญชีที่กำลังรัน parallel อยู่ aic จะถามเพื่อปิด session นั้น
แล้ว sync token ล่าสุดกลับให้อัตโนมัติ จึงไม่ต้อง import ใหม่ (ปิด terminal ก็ปลดได้เช่นกัน)

การ MONITOR
"Refresh all usage" ข้ามบัญชีที่รอลองใหม่หรือรอเข้าสู่ระบบ
หากต้องการลองทันที เลือก Manage accounts → Refresh this account
Codex อ่าน account/rateLimits/read โดยไม่ยิง inference prompt
Claude full OAuth ใช้ usage endpoint

ตั้งเวลา BACKGROUND
เปิด "Settings" แล้วตั้งช่วงเวลา (15m, 30m, 1h, 2h, 4h, 6h) หรือปิด
บน macOS ระบบใช้ launchd จึงไม่ต้องเปิด Terminal ค้างไว้ แต่เครื่องต้องตื่น
และเชื่อมต่ออินเทอร์เน็ตตอนถึงเวลาที่กำหนด

จัดการหรือลบบัญชี
"Manage accounts" ให้สลับ, refresh, เปลี่ยนชื่อ, re-login, re-import หรือลบ
บัญชีทีละบัญชี ถ้าลบ Codex account ที่ active ระบบจะไม่ลบ ~/.codex/auth.json
และไม่ logout แต่จะลบเฉพาะสำเนาที่ Account Center เก็บไว้

บัญชี INACTIVE (ห้ามสลับชั่วคราว)
"Manage accounts -> Mark inactive" ใช้ห้ามสลับมาใช้บัญชีนั้น เช่น ตอนที่มีคนอื่นใช้
บัญชีนี้หนัก ๆ แล้ว quota อาจหมดกลางงาน เลือกระยะเวลาได้ (1h, 5h, 24h, 7d) หรือ
"จนกว่าจะเปิดกลับเอง" ระหว่างนี้บัญชีจะถูกซ่อนจากรายการสลับ, คำแนะนำ และ parallel
session และการสลับไปบัญชีนี้จะถูกปฏิเสธ แดชบอร์ดจะแสดงเครื่องหมาย ‖ ถ้าเป็นบัญชี
global ที่ใช้อยู่ตอนนี้ จะยังใช้ได้จนกว่าจะสลับไปบัญชีอื่น เปิดกลับได้ที่
"Manage accounts -> Mark active"

DIAGNOSTICS
Help -> Diagnostics แสดงข้อมูล environment, path ของคำสั่ง, วันหมดอายุ token
และตรวจ rate-limit สด ๆ สำหรับแก้ปัญหา

คำสั่ง CLI (สำหรับสคริปต์และตัวตั้งเวลาเบื้องหลัง)
aic                 เปิดเมนูนี้
aic status          แสดง usage ที่ cache ไว้ของทุกบัญชี
aic refresh         refresh ทุกบัญชี (หรือ: aic refresh codex NAME)
aic update          อัปเดตจาก GitHub
aic uninstall       ถอนการติดตั้ง (ยังเก็บข้อมูลบัญชีไว้)
ส่วนอื่น ๆ ทั้งหมด - สลับ, เพิ่ม, เปิดด้วย model, ตั้งเวลา, ลบ - อยู่ในเมนูนี้

ตำแหน่งไฟล์
Source code: $APP_DIR
ข้อมูลส่วนตัว: ~/.ai-account-center
Credential ที่ Codex ใช้อยู่: ~/.codex/auth.json
HELP
}

terminal_height() {
  local height
  height="$(tput lines 2>/dev/null || true)"
  [[ "$height" =~ ^[0-9]+$ && "$height" -ge 12 ]] || height=24
  printf '%s' "$height"
}

show_help_pager() {
  local language="$1" content_file="$RUNTIME_DIR/help-$$.txt"
  if [[ "$language" == "th" ]]; then
    help_content_th >"$content_file"
  else
    help_content_en >"$content_file"
  fi

  local total height page_size offset=0 key rest max_offset
  total="$(wc -l <"$content_file" | tr -d ' ')"
  height="$(terminal_height)"
  page_size=$((height - 5))
  ((page_size < 5)) && page_size=5
  max_offset=$((total - page_size))
  ((max_offset < 0)) && max_offset=0

  if [[ -t 0 ]]; then
    exec 3<&0
  elif [[ -r /dev/tty ]]; then
    exec 3</dev/tty
  else
    cat "$content_file"
    rm -f "$content_file"
    return 0
  fi

  while true; do
    clear 2>/dev/null || printf '\033[2J\033[H'
    printf '%s%sHELP / คู่มือ%s  %sLine %d-%d of %d%s\n' \
      "$BOLD" "$CYAN" "$RESET" "$DIM" "$((offset + 1))" \
      "$((offset + page_size > total ? total : offset + page_size))" "$total" "$RESET"
    printf '%sUp/Down scroll  PgUp/PgDn page  Home/End jump  Esc/q close%s\n\n' "$DIM" "$RESET"
    sed -n "$((offset + 1)),$((offset + page_size))p" "$content_file"

    IFS= read -r -s -n 1 key <&3 || break
    if [[ "$key" == $'\033' ]]; then
      rest=""
      IFS= read -r -s -n 2 -t 1 rest <&3 || true
      if [[ "$rest" == $'[1' || "$rest" == $'[4' || "$rest" == $'[5' || "$rest" == $'[6' ]]; then
        local suffix=""
        IFS= read -r -s -n 1 -t 1 suffix <&3 || true
        rest+="$suffix"
      fi
      key+="$rest"
    fi

    case "$key" in
      $'\033[A'|k|K) ((offset > 0)) && offset=$((offset - 1)) ;;
      $'\033[B'|j|J) ((offset < max_offset)) && offset=$((offset + 1)) ;;
      $'\033[5~') offset=$((offset - page_size)); ((offset < 0)) && offset=0 ;;
      $'\033[6~') offset=$((offset + page_size)); ((offset > max_offset)) && offset=$max_offset ;;
      $'\033[H'|$'\033[1~'|g) offset=0 ;;
      $'\033[F'|$'\033[4~'|G) offset=$max_offset ;;
      q|Q|$'\033') break ;;
    esac
  done

  exec 3<&-
  rm -f "$content_file"
}

interactive_help() {
  local choice
  choice="$(choose_from "Help / คู่มือ" \
    "English guide::en" \
    "ไทย::th" \
    "Diagnostics (environment, tokens, rate-limit check)::diagnostics")" || return 0
  choice="${choice##*::}"
  case "$choice" in
    en) show_help_pager en ;;
    th) show_help_pager th ;;
    diagnostics)
      printf '\n'
      cmd_debug
      printf '\n%sPress Enter to return...%s' "$DIM" "$RESET"
      IFS= read -r _ </dev/tty
      ;;
  esac
}

interactive_config_editor() {
  local tz codex_on codex_timeout claude_on claude_timeout probe_model sched_on sched_interval
  local field new_val

  while true; do
    tz="$(jq -r '.display.timezone // "Asia/Bangkok"' "$CONFIG_FILE")"
    codex_on="$(jq -r '.monitor.codex.enabled != false' "$CONFIG_FILE")"
    codex_timeout="$(jq -r '.monitor.codex.timeout_seconds // 120' "$CONFIG_FILE")"
    claude_on="$(jq -r '.monitor.claude.enabled != false' "$CONFIG_FILE")"
    claude_timeout="$(jq -r '.monitor.claude.timeout_seconds // 15' "$CONFIG_FILE")"
    probe_model="$(jq -r '.monitor.claude.probe_model // "claude-haiku-4-5-20251001"' "$CONFIG_FILE")"
    sched_on="$(jq -r '.schedule.enabled // false' "$CONFIG_FILE")"
    sched_interval="$(jq -r '.schedule.interval_minutes // 60' "$CONFIG_FILE")"

    local sched_label
    [[ "$sched_on" == "true" ]] && sched_label="every ${sched_interval}m" || sched_label="off"

    field="$(choose_from "Settings  (Enter to edit, q to close)" \
      "Timezone              $tz::timezone" \
      "Codex monitor         $codex_on::codex-enabled" \
      "Codex timeout         ${codex_timeout}s::codex-timeout" \
      "Claude monitor        $claude_on::claude-enabled" \
      "Claude timeout        ${claude_timeout}s::claude-timeout" \
      "Claude probe model    $probe_model::claude-model" \
      "Schedule              $sched_label::schedule" \
    )" || return 0
    field="${field##*::}"

    case "$field" in
      timezone)
        printf 'Timezone (e.g. Asia/Bangkok, America/New_York) [%s]: ' "$tz"
        IFS= read -r new_val
        [[ -n "$new_val" ]] || continue
        config_set display.timezone "$new_val"
        ;;
      codex-enabled)
        [[ "$codex_on" == "true" ]] && new_val="false" || new_val="true"
        config_set monitor.codex.enabled "$new_val"
        ;;
      codex-timeout)
        printf 'Codex timeout seconds [%s]: ' "$codex_timeout"
        IFS= read -r new_val
        [[ "$new_val" =~ ^[0-9]+$ ]] || { warn "Must be a number."; continue; }
        config_set monitor.codex.timeout_seconds "$new_val"
        ;;
      claude-enabled)
        [[ "$claude_on" == "true" ]] && new_val="false" || new_val="true"
        config_set monitor.claude.enabled "$new_val"
        ;;
      claude-timeout)
        printf 'Claude timeout seconds [%s]: ' "$claude_timeout"
        IFS= read -r new_val
        [[ "$new_val" =~ ^[0-9]+$ ]] || { warn "Must be a number."; continue; }
        config_set monitor.claude.timeout_seconds "$new_val"
        ;;
      claude-model)
        printf 'Claude probe model [%s]: ' "$probe_model"
        IFS= read -r new_val
        [[ -n "$new_val" ]] || continue
        config_set monitor.claude.probe_model "$new_val"
        ;;
      schedule)
        local interval
        interval="$(choose_from "Schedule interval" \
          "Every 15 minutes::15" "Every 30 minutes::30" "Every hour::60" \
          "Every 2 hours::120" "Every 4 hours::240" "Every 6 hours::360" \
          "Disable schedule::off"
        )" || continue
        interval="${interval##*::}"
        if [[ "$interval" == "off" ]]; then
          disable_schedule
        else
          set_schedule_interval "${interval}m"
        fi
        ;;
    esac
  done
}

interactive_menu() {
  local name sched_label action sub prov
  start_background_refresh_for_tui
  while true; do
    reconcile_active_codex
    clear 2>/dev/null || true
    print_dashboard_header
    printf '\n'
    print_status
    refresh_status_line
    printf '\n'

    sched_label="Settings  ($(next_refresh_countdown))"

    action="$(
      AIC_REDRAW_ON_REFRESH_DONE=1 choose_from "Action" \
        "$(menu_item codex-switch "Switch account →" switch-account)" \
        "$(menu_item model-launch "Run a profile session →" model-launch)" \
        "$(menu_item add-codex "Add account →" add-account)" \
        "$(menu_item refresh "Refresh all usage" refresh-all)" \
        "$(menu_item manage "Manage accounts" manage)" \
        "$(menu_item transfer "Export / Import accounts →" transfer)" \
        "$(menu_item schedule "$sched_label" settings)" \
        "$(menu_item help "Help / คู่มือ" help)"
    )" || return 0
    [[ "$action" == "__AIC_REDRAW__" ]] && continue
    action="${action##*::}"

    case "$action" in
      switch-account)
        sub="$(choose_from "Switch account" \
          "$(menu_item codex-switch "Codex account" switch-codex)" \
          "$(menu_item claude-switch "Claude account" switch-claude)" \
        )" || continue
        sub="${sub##*::}"
        case "$sub" in
          switch-codex) interactive_use ;;
          switch-claude) interactive_claude_use ;;
        esac
        ;;
      model-launch)
        prov="$(choose_from "Run a profile session" \
          "$(menu_item codex-switch "Codex" codex)" \
          "$(menu_item model-launch "OpenCode" opencode)" \
          "$(menu_item claude-switch "Claude" claude)" \
        )" || continue
        prov="${prov##*::}"
        case "$prov" in
          codex) interactive_codex_model_launch ;;
          opencode) interactive_opencode_model_launch ;;
          claude) interactive_claude_launch ;;
        esac
        ;;
      add-account)
        prov="$(choose_from "Add account" \
          "$(menu_item add-codex "Codex" codex)" \
          "$(menu_item add-claude "Claude" claude)" \
        )" || continue
        prov="${prov##*::}"
        if [[ "$prov" == "codex" ]]; then
          sub="$(choose_from "Add Codex account" \
            "$(menu_item codex-login "Login with browser" codex-login)" \
            "$(menu_item codex-add  "Save current session" codex-add-current)" \
            "$(menu_item codex-import "Import from file or paste" codex-import)" \
          )" || continue
          sub="${sub##*::}"
          case "$sub" in
            codex-login) printf 'Account name: '; IFS= read -r name; with_lock login_codex_browser "$name" ;;
            codex-add-current) printf 'Account name: '; IFS= read -r name; with_lock save_live_codex_as "$name" ;;
            codex-import) printf 'Account name: '; IFS= read -r name; with_lock import_codex_auth_json "$name" ;;
          esac
        else
          # Accounts here are OAuth logins only — they switch globally (keychain).
          sub="$(choose_from "Add Claude account (global switch)" \
            "$(menu_item claude-login "Login with OAuth" claude-login)" \
            "$(menu_item claude-import "Import current login" claude-import)" \
          )" || continue
          sub="${sub##*::}"
          case "$sub" in
            claude-login) printf 'Account name: '; IFS= read -r name; login_claude "$name" ;;
            claude-import) printf 'Account name: '; IFS= read -r name; import_current_claude "$name" ;;
          esac
        fi
        ;;
      manage) manage_account_menu ;;
      transfer)
        sub="$(choose_from "Export / Import accounts" \
          "$(menu_item export "Export accounts (to file or string)" export)" \
          "$(menu_item import "Import accounts (from file or string)" import)" \
        )" || continue
        sub="${sub##*::}"
        case "$sub" in
          export) interactive_export_accounts ;;
          import) interactive_import_accounts ;;
        esac
        ;;
      refresh-all) refresh_all || true ;;
      settings) interactive_config_editor ;;
      help) interactive_help ;;
    esac
    printf '\n%sPress Enter to return to the dashboard...%s' "$DIM" "$RESET"
    IFS= read -r _ </dev/tty
  done
}
