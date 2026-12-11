# openclaw-chat — an Emacs client for OpenClaw

`openclaw-chat` is a native Emacs client for an [OpenClaw](https://openclaw.ai)
Gateway.  It talks to the Gateway over its WebSocket protocol, lists and creates
sessions, streams assistant output into a normal Emacs buffer, and can stop an
in-flight run.

The package is designed for both vanilla Emacs and Doom Emacs.  It has no
browser or Electron dependency: the UI is a plain Emacs buffer, so it works in
GUI and TUI frames, over SSH, and inside a daemon.

Status: **MVP; source published on GitHub; MELPA recipe PR open and under
review**.  The public repository is
<https://github.com/liupeitao/openclaw-chat>, and the recipe pull request is
<https://github.com/melpa/melpa/pull/10360>.  The package is **not on MELPA
yet**: an open PR is not an accepted package.  The initial MELPA CI run failed
while installing Ubuntu packages (archive 404) before the recipe build, so it
says nothing about the package itself; read the PR for the current status.  See
[docs/MELPA.md](https://github.com/liupeitao/openclaw-chat/blob/master/docs/MELPA.md)
for the submission record and remaining external actions.

~~Status: **MVP; not yet published and not submitted to MELPA**.  The intended
public home is <https://github.com/liupeitao/openclaw-chat>, but that repository
has not been created or pushed yet, and the package is not in any archive.~~
*Deprecated 2026-12-10:* the source repository was made public on 2026-12-10 and
the MELPA recipe PR was opened the same day.  The local-only status above is no
longer true; submission is still not acceptance, so this is not a claim that
MELPA accepted the package.

## Features

- Connect to a local or remote OpenClaw Gateway with the documented v4
  WebSocket protocol and Ed25519 device authentication.
- Discover sessions (`sessions.list`), create sessions (`sessions.create`), and
  switch between them without restarting Emacs.
- Discover agents (`agents.list`) and models (`models.list`) from the Gateway,
  choose both when creating a session, change the model of the current session
  (`sessions.patch`), and see the configuration the Gateway actually reports
  (`sessions.describe`).
- Send messages (`chat.send`) and render streamed `chat` events incrementally.
- Stop the active run (`chat.abort`).  ~~`chat.abort` / `sessions.abort`
  fallback.~~ *Deprecated 2026-12-10: the client only calls `chat.abort`; no
  `sessions.abort` fallback is implemented.*
- Load older history pages (`chat.history` with `offset`), keeping long
  conversations usable.
- Readable status: connection state, Gateway version, current session, active
  run, and last error in the header line and `M-x openclaw-chat-status`.
- Keyboard-first operation; the compose area stays editable while the
  transcript is read-only.
- Automatic reconnect with exponential backoff, and a diagnostic buffer.

## Requirements

- GNU Emacs **29.1 or later** (tested with 31.1, GUI and TUI; 29.1 is the
  declared floor and has not been run on this machine).
- [`websocket`](https://melpa.org/#/websocket) (tested with the current MELPA
  release).
- OpenSSL 3 or later on `PATH` (used only for Ed25519 key generation and
  signing; no private key leaves the machine).
- An OpenClaw Gateway with token/password authentication.  The client requests
  `operator.read` and `operator.write`; it deliberately does not request
  `operator.admin`.

The client was originally verified against OpenClaw `2026.12.6` (protocol v4)
and was re-verified against `2026.12.7` on 2026-12-10.  Re-check the
[Gateway protocol docs](https://docs.openclaw.ai/gateway/protocol) when
upgrading the Gateway.

## Installation

### Vanilla Emacs (local checkout)

```elisp
(add-to-list 'load-path "/path/to/openclaw-emacs/lisp")
(require 'openclaw-chat)
```

Install `websocket` first if it is not already available:

```
M-x package-install RET websocket RET
```

~~Then bind an entry point globally: `(global-set-key (kbd "C-c o") #'openclaw-chat-open)`.~~
*Deprecated 2026-12-10:* a global binding is outside the package's default
scope and can collide with an existing user or Doom binding.  Use `M-x
openclaw-chat-open` instead.  The package installs its commands only in its
chat and session-list major-mode maps.

### Vanilla Emacs (package file)

Build a package archive from this repository with `make package` and verify it
in an isolated package directory with `make package-test`, then:

```
M-x package-install-file RET /path/to/openclaw-chat-0.1.0.tar RET
```

Once the package is accepted by MELPA:

```
M-x package-install RET openclaw-chat RET
```

As of 2026-12-10 the package is **not yet installable from MELPA**; the recipe
PR (<https://github.com/melpa/melpa/pull/10360>) is under review and the package
only becomes installable after MELPA merges it and builds the archive.

### Doom Emacs

Add a local recipe to `~/.config/doom/packages.el`:

```elisp
(package! openclaw-chat
  :recipe (:local-repo "/path/to/openclaw-emacs"
           :files ("lisp/*.el")))
```

Then run `doom sync`.  If you prefer not to use a recipe, add the load path in
`~/.config/doom/config.el`:

~~The earlier example added `:bind (("C-c o" . openclaw-chat-open))`.~~
*Deprecated 2026-12-10:* the package does not add a global or Doom leader
binding.  The local major-mode map, the `C-c C-m` command prefix, the menu bar,
and optional Evil state bindings provide the entry points after `M-x
openclaw-chat-open`.

```elisp
(use-package openclaw-chat
  :load-path "/path/to/openclaw-emacs/lisp"
  :commands (openclaw-chat-open openclaw-chat-switch-session))
```


## Configuration

By default the package reads the gateway port, token, and password from
`~/.openclaw/openclaw.json`, which is the same file the OpenClaw CLI uses.  For
a remote Gateway, set the values explicitly:

```elisp
(setq openclaw-chat-gateway-url "wss://gateway.example.com")
(setq openclaw-chat-gateway-token "…")   ; or use auth-source
(setq openclaw-chat-default-agent "ken") ; nil = Gateway default
```

Useful options:

| Option | Default | Meaning |
| --- | --- | --- |
| `openclaw-chat-config-file` | `~/.openclaw/openclaw.json` | Local config used for URL/token discovery |
| `openclaw-chat-gateway-url` | nil (auto) | WebSocket URL |
| `openclaw-chat-gateway-token` | nil (auto) | Shared token/password |
| `openclaw-chat-identity-file` | `(locate-user-emacs-file "openclaw-chat/identity.pem")` — vanilla Emacs `~/.emacs.d/openclaw-chat/identity.pem`; Doom Emacs `~/.config/emacs/.local/cache/openclaw-chat/identity.pem` | Ed25519 device key (created mode 0600) |
| `openclaw-chat-default-agent` | nil | Agent id preselected when creating a session; nil offers the Gateway default |
| `openclaw-chat-default-model` | nil | `PROVIDER/MODEL` reference preselected when creating a session; nil offers the Gateway default |
| `openclaw-chat-history-limit` | 50 | Messages loaded on open / per older page |
| `openclaw-chat-stream-flush-interval` | 0.05 | Seconds between streamed transcript flushes |
| `openclaw-chat-auto-reconnect` | t | Reconnect after unexpected close |
| `openclaw-chat-request-timeout` | 30 | RPC timeout in seconds |
| `openclaw-chat-debug` | nil | Log protocol events to `*OpenClaw Chat Log*` |

### Agent and model selection

- The agent list comes from `agents.list` and the model list from
  `models.list`; both are Gateway data, never a local guess.  A model is always
  sent as the full `PROVIDER/MODEL` reference from the catalog, because a bare
  model id is resolved against the Gateway default provider and can select a
  different model.
- Rows the Gateway marks unavailable (`available: false`) or not manually
  selectable (`manualSelectionAllowed: false`) are not offered; the prompt
  reports how many were excluded and why.  An empty catalog, a failed read and a
  partially refreshed catalog (`refreshFailed`) each produce their own message.
- Creating a session applies the choice, and the result is verified with
  `sessions.describe`.  A model the Gateway did not apply is reported as a
  failure, never as a success.
- `openclaw-chat-set-model` changes the current session with `sessions.patch`
  and re-reads the session.  The patch carries the observed `sessionId` as
  `expectedSessionId`, so a replaced session is rejected instead of mutated.
  When the Gateway refuses the change, or the session's selection is locked, the
  command reports it and points at `openclaw-chat-derive-session`, which creates
  a new session (optionally forking the current transcript) and leaves the
  current session untouched.
- Inheritance: `nil` for agent or model means the Gateway default, so
  `sessions.create` omits the field and the agent default applies.  An explicit
  model is a session override, which the config report shows as
  `Model source: session override`; clearing it with the "Gateway default" entry
  removes the override again.  This client requests only `operator.read` and
  `operator.write`, so a model change stays scoped to that session and no
  Gateway configuration is written.
- Only whitelisted catalog and session fields are shown.  Provider endpoints,
  auth material, account locators and runtime request parameters are never
  displayed or logged, and request/response bodies are not written to the debug
  log.

~~`openclaw-chat-identity-file` defaults to the fixed path
`~/.emacs.d/openclaw-chat/identity.pem`.~~ *Deprecated 2026-12-10: the default
is computed with `locate-user-emacs-file`, so it follows
`user-emacs-directory`; the Doom value above was measured on 2026-12-10.*

The first connection creates an Ed25519 key at `openclaw-chat-identity-file`
(mode 0600).  The device id is the SHA-256 of the raw public key, as required by
the Gateway.  On a loopback connection the Gateway can auto-approve the device;
a remote Gateway may return `PAIRING_REQUIRED` and require:

```
openclaw devices approve <requestId>
```

then `M-x openclaw-chat-reconnect`.

## Usage

| Command | Default binding | Purpose |
| --- | --- | --- |
| `openclaw-chat-open` | — | Connect and open/choose a session |
| `openclaw-chat-new-session` | `C-c C-n` | Create a session with a chosen agent and model |
| `openclaw-chat-set-model` | `C-c C-m` | Change the model of the current session and verify it |
| `openclaw-chat-derive-session` | `C-c C-f` | Create a new session (optionally forked) with a chosen agent and model |
| `openclaw-chat-show-config` | `C-c C-i` | Show the configuration the Gateway reports for this session |
| `openclaw-chat-switch-session` | `C-c C-o` | Choose another session |
| `openclaw-chat-list-sessions` | `C-c C-l` | Session table. `RET`, `C-m`, `TAB`, or `o` enters. `g`/`r` refreshes. `b`, `q`, or `ESC` returns. |
| `openclaw-chat-sessions-refresh` | `g` or `r` in the session table | Refresh the visible session list |
| `openclaw-chat-send` | `C-c C-c` | Send the compose area |
| `openclaw-chat-stop` | `C-c C-s` | Stop the active run |
| `openclaw-chat-load-older` | `C-c C-p` | Load one older history page |
| `openclaw-chat-refresh` | `C-c C-r` | Refresh the current session, or reconnect when disconnected |
| `openclaw-chat-reconnect` | — | Reconnect and reload |
| `openclaw-chat-status` | — | Echo connection, session, input, and run status |
| `openclaw-chat-diagnose` | `C-c C-d` | Open a diagnostic report |
| `openclaw-chat-disconnect` | — | Close the connection |
| `openclaw-chat-bury` | `C-c C-q` or `C-c C-b` | Return from the chat buffer |
| `openclaw-chat-command-map` | `C-c C-m` prefix | Command palette for session, refresh, send, stop, back, and diagnostics |

The header line always shows the session label, its agent, the model the
Gateway reports for it, and the current input state; the session list shows
the same model per row.

The buffer layout is deliberately simple: a read-only transcript, a visible
input/status prompt, an editable compose area, and a header line containing the
connection, current session, input state, run, and phase.  `C-c C-c` sends and
clears the compose area.  The prompt changes from `idle · ready` to `sending`,
`running`, `stopping`, or `error · retry` as the request progresses.  While a
reply streams, the transcript grows incrementally without moving point out of
the compose area.

The session table keeps the active session marked and displays its navigation
keys in the header line.  `RET`, `C-m`, `TAB`, and `o` enter a row.  `g` and `r`
refresh it.  `b`, `q`, and `ESC` return to the previous buffer.  The same
commands are installed in the table's local Evil normal-state map when Evil is
available.

## Performance

The package avoids the two common Emacs chat bottlenecks:

1. **One redisplay per token.**  Incoming `chat` deltas are accumulated and
   flushed on a 50 ms timer, so token-level bursts become a small number of
   buffer insertions.
2. **Full-buffer re-rendering.**  A live reply is appended at a marker; history
   is rendered once.  Older pages are prepended without re-rendering the rest.

Reproducible microbenchmarks (Emacs 31.1, lptos, batch mode):

> ~~PERF render_1500_messages_ms=14.73   ; 2026-12-10 re-runs: 13.45-14.56~~
> ~~PERF stream_10000_deltas_ms=2.78     ; 2026-12-10 re-runs: 2.52-2.99~~

*Deprecated 2026-12-10: the `14.56` upper bound had no retained raw `PERF`
line, and it excluded the recorded original `14.73` value.  Raw retained runs
are listed below; no number is rounded into an interval without its log.*

```
PERF render_1500_messages_ms=14.73   ; original
PERF render_1500_messages_ms=13.45   ; 2026-12-10 re-run A
PERF render_1500_messages_ms=14.01   ; 2026-12-10 re-run B
PERF render_1500_messages_ms=14.19   ; 2026-12-10 independent re-run
PERF stream_10000_deltas_ms=2.78     ; original
PERF stream_10000_deltas_ms=2.99     ; 2026-12-10 re-run A
PERF stream_10000_deltas_ms=2.52     ; 2026-12-10 re-run B
PERF stream_10000_deltas_ms=2.76     ; 2026-12-10 independent re-run
```

The retained early runs span **13.45–14.73 ms** for render and
**2.52–2.99 ms** for 10,000 coalesced deltas.  Six post-fix re-runs on the same
host measured 14.00–16.59 ms and 2.56–4.89 ms while the host load average
reached 15.6; that spread tracks host scheduling, not a code change.  These are
single-shot batch measurements, not a controlled benchmark suite.

Live test on loopback (original OpenClaw 2026.12.6 run, then three 2026-12-10
re-runs against 2026.12.7):

```
INFO first_delta_ms=1384.5 final_ms=1470.0 delta_count=2 delta_bytes=5
INFO first_delta_ms=1991.5 final_ms=2096.3 delta_count=2 delta_bytes=4  ; 2026-12-10 run A
INFO first_delta_ms=4466.5 final_ms=4536.5 delta_count=2 delta_bytes=4  ; 2026-12-10 run B
INFO first_delta_ms=1214.2 final_ms=1286.7 delta_count=2 delta_bytes=1  ; 2026-12-10 run C
```

The first-delta spread (1.21 s to 4.47 s) is dominated by model/agent startup
for the selected agent; the Emacs-side rendering is sub-millisecond.  These
live runs used short replies (`delta_bytes` 1–5), and the first text frame
carried a complete `message` snapshot.  They therefore verify
connect/list/create/send/final/abort/switch, **not** long-reply, token-by-token
incremental append from the real Gateway.  The append/replace/final reducer is
covered by ERT (`stream-reducer` and `chat-event-delta-append`); a long-text
live stream remains unverified.  See
[docs/ARCHITECTURE.md](https://github.com/liupeitao/openclaw-chat/blob/master/docs/ARCHITECTURE.md)
for the measurement method and the native-vs-browser trade-off.

## Security

- The Gateway token is read from the local config or a user-supplied variable
  and is never written to the log buffer.
- The Ed25519 private key is created with mode 0600; only the public key is sent
  to the Gateway.
- The client requests only `operator.read` and `operator.write`.  Session
  deletion and administrative operations are intentionally out of scope.
- Model and agent data is copied through a field whitelist, so provider
  endpoints, auth material, account locators and runtime request parameters
  never reach the buffer, the diagnostics buffer or the debug log.  Request and
  response bodies are not logged; the debug log records method names only.
- `wss://` uses Emacs's normal TLS trust store.  Certificate pinning is not
  implemented in the MVP.

## Troubleshooting

**`The websocket package is required`** — install `websocket` from MELPA.

**`OpenSSL failed`** — ensure `openssl` is on the daemon's `PATH`; set
`openclaw-chat-openssl-program` to an absolute path if Emacs is started by
systemd.

**`PAIRING_REQUIRED`** — approve the request with `openclaw devices approve
<requestId>` on the Gateway host, then reconnect.  Loopback connections are
auto-approved by default; LAN/tailnet connections are treated as remote.

**`missing scope: operator.admin`** — only administrative RPCs need this.  The
client's `sessions.delete` cleanup is intentionally done with the CLI; normal
chat, history, stop, and session creation use read/write scopes.

**`CONTROL_UI_ORIGIN_NOT_ALLOWED`** — the client identifies as the CLI mode,
which does not send a browser origin.  If you change
`openclaw-chat-ws--client-id`/mode, keep a non-browser pair such as
`cli`/`cli`.

**Daemon cannot find `~/.openclaw/openclaw.json`** — set
`openclaw-chat-gateway-url` and `openclaw-chat-gateway-token` explicitly, or
use an absolute `openclaw-chat-config-file`.

## Limitations (MVP)

- Text only: no attachment upload, image rendering, or file preview.
- No approval/question UI (`operator.approvals` / `operator.questions`).
- No markdown/HTML rendering; text is shown as plain text with faces.
- No tool-call cards; tool calls in history are summarized as `[tool: name]`.
- No TLS certificate pinning or multi-gateway profile manager.
- History pagination uses the Gateway's `offset`/`nextOffset`; extremely large
  sessions still cost one page render per request.
- Older `chat.history` pages have not been read from a real Gateway in the
  final acceptance; the rendering path is unit-tested, but the live older-page
  path remains unverified.
- The Doom `package! :recipe` example has not been verified against a real
  straight build; the tested Doom path is `load-path` loading.
- The interactive session chooser behind `M-x openclaw-chat-open` has not been
  driven end-to-end by the automated TUI/GUI smoke tests.
- The agent and model prompts are `completing-read` prompts: the live test
  drives the same Gateway reads, creation, patch, verification and cleanup
  non-interactively, but no automated run types into the prompts.
- An agent cannot be changed on an existing session; `openclaw-chat-derive-session`
  creates a new session instead.
- Context-window and token statistics are deliberately not shown; only the
  agent, the model and the model source are reported.

## Development

```bash
make deps         # install websocket + package-lint into .test-packages
make compile      # byte-compile with warnings as errors
make test         # 24 ERT unit tests (no Gateway required)
make perf         # reproducible microbenchmarks
make lint         # package-lint (all five files) + checkdoc
make test-live    # real Gateway integration test (requires a running Gateway)
make test-live-model # real Gateway agent/model selection test; cleans up its sessions
make package      # build dist/openclaw-chat-0.1.0.tar
make package-test # install the tar in an isolated package-user-dir and load it
```

The test and lint targets use the local `.test-packages/` directory, which is
git-ignored.  `make deps` downloads `websocket` and `package-lint` there when
they are missing.  On an offline machine, place unpacked package directories
there manually or override `WEBSOCKET_DIR`/`PACKAGE_LINT_DIR` on the `make`
command line.

See
[docs/ARCHITECTURE.md](https://github.com/liupeitao/openclaw-chat/blob/master/docs/ARCHITECTURE.md)
for protocol details and design decisions, and
[docs/MELPA.md](https://github.com/liupeitao/openclaw-chat/blob/master/docs/MELPA.md)
for release materials.

## License

GPL-3.0-or-later.  See [LICENSE](LICENSE).
