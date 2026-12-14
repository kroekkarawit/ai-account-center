# AI Account Center

A small Bash TUI for switching Codex and Claude subscription accounts, launching
either CLI against an alternate model provider, and monitoring Codex and Claude
subscription limits — all from one interactive menu.

Everything is driven from the menu. There is no long list of subcommands to
remember: run `aic` and pick what you want to do.

## Requirements

- Bash 3.2+
- `jq`
- Codex CLI
- `curl`
- Claude CLI (only for Claude subscription login)
- A terminal with ANSI color and arrow-key support

## Install

Install from GitHub:

```bash
curl -fsSL https://raw.githubusercontent.com/kroekkarawit/ai-account-center/main/install.sh | bash
```

For a private repository, use a GitHub token that can read the repo:

```bash
export GITHUB_TOKEN=ghp_xxx
curl -fsSL \
  -H "Authorization: Bearer $GITHUB_TOKEN" \
  https://raw.githubusercontent.com/kroekkarawit/ai-account-center/main/install.sh | bash
```

The installer copies app files to `~/.local/share/ai-account-center` (the `aic`
launcher plus its `lib/aic` modules) and links `~/.local/bin/aic`. Account data
lives in `~/.ai-account-center`, so updates never overwrite stored tokens or
cached usage.

For local development, symlink the checkout instead of copying:

```bash
cd /path/to/ai-account-center
chmod +x bin/aic install.sh
./install.sh --dev
```

## Commands

The interactive menu is the interface. Only a handful of non-interactive
commands exist, for scripting and the background scheduler:

```bash
aic                          # open the interactive menu (does everything)
aic refresh                  # refresh cached usage for all accounts
aic refresh codex NAME       # refresh a single account
aic refresh claude NAME
aic status                   # print cached usage for all accounts
aic doctor                   # check cached errors, monitors and scheduler without network requests
aic update [REF]             # update from GitHub
aic uninstall                # remove the install, keep account data
aic uninstall --purge-data   # also delete ~/.ai-account-center (tokens included)
aic version
```

Switching, adding accounts, model launches, scheduling, renaming, removing, and
diagnostics all live inside the menu.

## Using the menu

Run:

```bash
aic
```

Navigate with `Up`/`Down` or `j`/`k`, press number keys `1`–`9` to jump, `Enter`
to select, and `Esc` or `q` to cancel. No TUI dependency such as `fzf` is
required. The menu uses Unicode symbols (`◆`, `◇`, `↻`, `⏱`) when a UTF-8 locale
is available, with an ASCII fallback otherwise.

The dashboard at the top shows each stored account with five-hour and seven-day
usage badges whenever the provider reports them:

```text
[5h ███░░░░░░░  34% -> 16:50]
[7d █████████░  94% -> Jun 16, 16:50]
```

The percentage is usage **consumed**, not remaining. Green is low, yellow is
≥70% used, red is ≥90% used. Reset times use `Asia/Bangkok` unless changed in
Settings.

### Switch account

**Switch account → Codex account / Claude account.** For Codex, the live
`~/.codex/auth.json` is replaced atomically; the previous file is synced back to
its stored account first (so refreshed tokens are not lost) and a timestamped
backup is written. If Codex is open, the switch preview groups wrapper/native
processes into real sessions and identifies the owning client (for example,
Terminal, VS Code, Zed, or ChatGPT), project, TTY, age, attached tools, and
whether its current turn is `WORKING` or `IDLE`. Turn state comes from Codex's
live session events when available; `IDLE?` marks the best-effort fallback for
older clients. The menu then offers to close all listed sessions.

### Add a Codex account

**Add account → Codex**

- **Login with browser** — runs `codex login` in a temporary `CODEX_HOME` and
  saves the result, leaving your active `~/.codex/auth.json` untouched.
- **Save current session** — stores the account currently in `~/.codex/auth.json`.
- **Import from file or paste** — paste multi-line JSON, type/drag a file path,
  or press `P` to import from the clipboard. Pasting reads in raw character mode
  so long JWT/token lines survive; clear with `Ctrl-U`, cancel with `Ctrl-C`,
  `Ctrl-D`, or `q`. For very large auth files, importing by path is most
  reliable.

### Claude accounts

Claude support is limited to full OAuth logins with a refresh token. These
switch **globally**: the switch writes the account to the keychain and every
client (terminal, VS Code, extensions) picks it up, just like Codex. Add these
under **Add account → Claude**.

### Add a Claude account

**Add account → Claude** (global switch):

- **Login with OAuth** — full Claude subscription OAuth, imported automatically.
- **Import current login** — imports the Claude Code login on this machine.

Both capture a refresh token for this machine, so the account switches across
local clients. Do not clone Claude keychain credentials across machines: Claude
refresh tokens rotate, and the first machine to refresh invalidates stale
copies. For multi-machine use, run **Login with OAuth** on each machine.

### Run a profile session (this terminal only)

**Run a profile session → Codex / Claude** launches the respective CLI in **one
terminal**, so it runs alongside your global account. For Claude the picker
lists:

- **Parallel account** — run **another** Claude account right here, on **its own
  quota**. Great for burning down two accounts at once when a weekly reset is a
  day or two away. Accounts launch from an isolated, pre-seeded
  `CLAUDE_CONFIG_DIR` containing `.credentials.json`, so Claude Code treats the
  session as subscription OAuth usage. The isolation prevents the ambient
  keychain login from hijacking inference, and the pre-seeded config avoids the
  first-run wizard. aic also scrubs custom-provider env such as
  `ANTHROPIC_AUTH_TOKEN`, `ANTHROPIC_BASE_URL`, and Bedrock/Vertex flags, so a
  stale DeepSeek/OpenRouter export cannot steal the session. The
  **global-active** account is hidden; an account **already
  running** in a session is shown but flagged **`⏵ running`** (so it never
  mysteriously disappears from the list). Usage is shown per account.
- **Model / provider** — alternate model or API provider (for example DeepSeek),
  applied via environment variables. **+ Add model / API provider** / **Manage
  profiles**.

**Reclaiming a parallel account:** an account running in a parallel session is
flagged **`⏵ running`** in the list. If you **global-switch** to it, aic offers
to **terminate that running session** first and sync its latest OAuth credential
back. Closing the terminal also frees the session.

### Manage accounts

**Manage accounts** picks a single account and offers: switch, refresh, rename,
re-login, re-import (Codex), update token (Claude), and remove. Removing an
active Codex profile does **not** delete the live `~/.codex/auth.json` and does
not log the account out — it only removes Account Center's saved copy.

### Inactive accounts (temporarily block switching)

**Manage accounts → *account* → Mark inactive** blocks switching to an account —
useful when someone else is using it heavily and its quota could run out in the
middle of your work. Choose a duration (1h, 5h, 24h, 7d) or **until I turn it
back on**; timed holds expire on their own. While inactive, the account:

- is hidden from the switch pickers, recommendations, the `★ use first` pace
  pick, and the parallel-session list (a dim note shows what was hidden);
- refuses any switch or parallel launch with a warning;
- shows `‖` in front of its name on the dashboard.

Marking the current global account inactive does not log it out — it stays live
until you switch to another account. **Mark active** turns it back on. The flag
is stored in `state.json` and follows the account through a rename.

### Move accounts to another machine (export / import)

The top-level **Export / Import accounts** menu bundles the accounts you pick
(Space to multi-select) into a single encrypted, self-expiring transfer —
either **saved to a file** (folder picker) or shown as a **copy-paste string**.
On the other machine, **Export / Import accounts → Import** reads the file or
pasted string, previews what's inside, lets you pick which to import, and
resolves any duplicates (replace / rename / skip). Because the full account is
transferred, the new machine works without a fresh browser login or 2FA.

The transfer is encrypted by aic and **expires after 3 days**. Note this is
*obfuscation, not secrecy*: aic is open source, so anyone who runs aic could
decode the blob — it protects against accidental leaks and secret-scanners, not
a determined attacker. Send it to yourself over a channel you trust, import it,
then delete it. (Model profiles and config are not included.)

### Settings

**Settings** edits `~/.ai-account-center/config.json`: display timezone, the
Codex/Claude monitor toggles and timeouts, the Claude probe model, and the
background refresh schedule.

## Monitoring

**Refresh all usage** (or `aic refresh`) checks eligible accounts:

- **Codex** — calls the CLI app-server's `account/rateLimits/read` method. No
  inference prompt is sent and no model tokens are consumed.
- **Claude** — calls the usage endpoint used by Claude Code OAuth logins.

These provider details are implementation-dependent and may need updates when
either CLI changes.

### Smart Retry

Bulk refreshes from the menu, CLI and scheduler respect per-account cooldowns.
Run `aic doctor` to see why an account is paused. Use `aic refresh codex NAME`
or `aic refresh claude NAME` to check one account immediately. The same override
is available in **Manage accounts → Refresh this account**.

- Network and other temporary errors wait 1, 2, 4, 8, 16, 32, then 60 minutes.
- Rate limits wait 15, 30, then 60 minutes.
- Organization OAuth restrictions are checked again after 24 hours.
- Expired or revoked refresh tokens pause until credentials change or you retry manually.

These are minimum waits. The next bulk refresh after the wait makes the request.
No new timer is installed. A successful check clears the failure count.
Skipped accounts keep their last error and are counted separately.

## Background schedule

In **Settings**, set a refresh interval (15m, 30m, 1h, 2h, 4h, 6h) or turn it
off. On macOS this installs a user `launchd` agent; on Linux with systemd it
installs a user timer (both run `aic refresh --scheduled`). No terminal needs to
stay open, but the machine must be awake and online when the refresh runs.

## Diagnostics

If Codex auth or rate-limit checks fail, open **Help → Diagnostics**. It prints:

- OS, shell, and every directory in `PATH`
- `codex`, `node`, and `jq` paths and versions (or `NOT FOUND`)
- location of the rate-limit helper script
- live `~/.codex/auth.json` inspection: `auth_mode`, field names, `account_id`,
  and whether the access token is valid or expired (token values are never shown)
- per stored account: the same auth inspection plus a live 20-second run of the
  rate-limit helper with full `stdout`/`stderr`

| Symptom | Likely cause |
|---------|--------------|
| `codex: NOT FOUND` | Codex CLI not in `$PATH` (`~/.local/bin` may be missing) |
| `node: NOT FOUND` | Node.js not installed or not in `$PATH` |
| `access_token: EXPIRED` | Token expired; re-login the account from the menu |
| `Stdout: (empty)` | Codex version does not support `app-server --stdio` |
| Stderr shows network error | Proxy or firewall blocking the OpenAI auth endpoint |
| `validate: FAILED` | Auth file missing required fields; re-import it |

## Data layout

```text
~/.ai-account-center/
├── accounts/
│   ├── codex/
│   └── claude/
├── model-profiles/
├── backups/
├── runtime/
├── usage/
├── config.json
└── state.json
```

## Project layout

The launcher is a thin entrypoint; all logic lives in focused modules that it
sources at startup (and that the test suite unit-tests directly):

```text
bin/aic                 # entrypoint: locate modules, dispatch the 4 commands
lib/aic/_load.sh        # sources the modules below (core first)
lib/aic/core.sh         # globals, colors, state, path/time helpers
lib/aic/codex.sh        # Codex accounts, JWT/auth parsing, switch
lib/aic/codex-import.sh # paste/file/clipboard auth import
lib/aic/codex-process.sh# running-Codex detection & force-close on switch
lib/aic/claude.sh       # Claude accounts, keychain, switch
lib/aic/model.sh        # model profiles + launch
lib/aic/usage.sh        # refresh, rate-limit parsing, scoring
lib/aic/ui.sh           # TUI primitives, dashboard, menus, help, settings
lib/aic/schedule.sh     # scheduled refresh (launchd/systemd)
lib/aic/lifecycle.sh    # self update/uninstall + diagnostics
lib/aic/transfer.sh     # encrypted account export/import between machines
lib/codex-rate-limits.mjs
```

Run the tests with:

```bash
bash tests/test.sh
```

## Security notes

- Account and token files use mode `0600`.
- The data directory uses mode `0700`.
- Tokens are stored locally in files, not in the macOS Keychain.
- Never commit `~/.ai-account-center` or its contents.
- Removing the data directory removes stored copies but does not revoke tokens.
