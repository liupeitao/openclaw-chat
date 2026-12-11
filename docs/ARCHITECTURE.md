# Architecture and technical decisions

This document records why `openclaw-chat` is a native Emacs buffer client, how
it speaks to the Gateway, and which trade-offs were measured rather than
assumed.  Protocol facts were checked against the OpenClaw `2026.12.6`
installation on lptos (`docs/gateway/protocol/*`) and against the live Gateway;
the live checks were repeated on 2026-12-10 against OpenClaw `2026.12.7`.
The live version and RPC shapes are not taken from memory.

## 1. Scope and public surface

Package name: `openclaw-chat` (file `lisp/openclaw-chat.el`).  The name is
specific enough for MELPA and does not imply that it embeds a browser or
replaces the OpenClaw CLI.

Public commands (all autoloaded):

- `openclaw-chat-open` — connect, choose/open a session.
- `openclaw-chat-new-session`, `openclaw-chat-switch-session`,
  `openclaw-chat-list-sessions` — session discovery and creation.
- `openclaw-chat-set-model`, `openclaw-chat-derive-session`,
  `openclaw-chat-show-config` — model selection, the safe derived-session path,
  and the configuration the Gateway reports.
- `openclaw-chat-send`, `openclaw-chat-stop` — the core chat loop.
- `openclaw-chat-load-older`, `openclaw-chat-reconnect`,
  `openclaw-chat-refresh`, `openclaw-chat-status`, `openclaw-chat-diagnose`,
  `openclaw-chat-disconnect`.
- `openclaw-chat-sessions-refresh`, `openclaw-chat-sessions-open`,
  `openclaw-chat-sessions-back` — explicit session-list actions.

Internal modules are split so the protocol layer can be tested without a UI:

| File | Responsibility |
| --- | --- |
| `lisp/openclaw-chat-auth.el` | Config/token discovery, Ed25519 device identity, v3 signing payload |
| `lisp/openclaw-chat-ws.el` | WebSocket transport, handshake, request correlation, reconnect, event fan-out |
| `lisp/openclaw-chat-models.el` | Agent roster, model catalog, session model patch, whitelisted display plists |
| `lisp/openclaw-chat-ui.el` | Chat buffer, streaming reducer, session list, commands |
| `lisp/openclaw-chat.el` | Package header and entry point |

## 2. Wire protocol actually used

The Gateway protocol is WebSocket + JSON text frames.  The request frame is
`{type:"req", id, method, params}`; the response is
`{type:"res", id, ok, payload|error}`; events are
`{type:"event", event, payload}`.  The connection is authenticated with a
`connect.challenge` event and a signed `connect` request.

Implemented handshake (protocol v4, device-auth payload v3):

1. Open `ws://host:port` (the `websocket` package; no browser origin header).
2. Wait for `connect.challenge` with `nonce` and `ts`.
3. Build the v3 signing payload in the exact field order:
   `v3|deviceId|clientId|clientMode|role|scopes|signedAt|token|nonce|platform|deviceFamily`.
4. `deviceId` is the SHA-256 hex of the 32-byte raw Ed25519 public key;
   `publicKey` is the raw key encoded as unpadded base64url.  The signature is a
   base64url Ed25519 signature over the payload.
5. Send `connect` with `role:"operator"`, `scopes:["operator.read",
   "operator.write"]`, `client:{id:"cli", mode:"cli"}` and
   `caps:["session-scoped-events","model-selection-policy"]`.

The `cli`/`cli` client identity is intentional.  A browser-style identity
(`webchat-ui`/`webchat`) triggers the Gateway's Control UI origin check and
fails with `CONTROL_UI_ORIGIN_NOT_ALLOWED` when no browser `Origin` header is
present.  The CLI identity is allowed on loopback and was verified live:

```
CONNECT ok=t
STATE connected server="2026.12.6"   ; original run
LIST ok=t count=5
```

A 2026-12-10 re-run against Gateway `2026.12.7` produced the same connect,
list, send, stream, stop, and session-switch results (see `REPORT.md`).

Device auth details were verified against
`docs/gateway/protocol/auth.md` and the installed
`packages/gateway-client/src/device-auth.ts` equivalent in the dist bundle:
`deviceId = sha256(raw public key)` and the v3 field order above.  The package
uses OpenSSL because Emacs Lisp exposes no Ed25519 signing API; the key is
created with `openssl genpkey -algorithm ed25519` and kept at mode 0600.

`caps:["session-scoped-events"]` is advertised because the client only renders
the subscribed session.  In a live probe without it, the Gateway sent `chat`
and `agent` events for every session; with it, the event log contained only the
test session's events.  This is both a correctness and a noise/latency win.

`model-selection-policy` is advertised so `models.list` rows carry
`manualSelectionAllowed`; a row without the field is treated as unknown and is
still offered, because the Gateway checks the policy again when a model is
selected.  The `hello-ok` `features` block (methods and capabilities) is stored
on the connection and checked before a method is used, so an older Gateway that
does not advertise `models.list`, `agents.list` or `sessions.patch` produces a
diagnosable message instead of a silent assumption.  Session-scoped catalog
fields (`sessionKey`, `agentId`) are sent only when the Gateway advertises
`session-scoped-model-catalog`.

## 3. RPC methods and payload shapes used

| Purpose | Method | Parameters used |
| --- | --- | --- |
| List sessions | `sessions.list` | `{limit, sortBy:"activity"}` |
| Create session | `sessions.create` | `{label, agentId?, model?, parentSessionKey?, fork?}` |
| Describe session | `sessions.describe` | `{key}` |
| Change session model | `sessions.patch` | `{key, agentId?, expectedSessionId?, model}` |
| List agents | `agents.list` | `{}` |
| List models | `models.list` | `{sessionKey?}` or `{agentId?}` |
| Subscribe | `sessions.messages.subscribe` | `{key, agentId?}` |
| Unsubscribe | `sessions.messages.unsubscribe` | `{key, agentId?}` |
| History | `chat.history` | `{sessionKey, limit, offset?}` |
| Send | `chat.send` | `{sessionKey, message, idempotencyKey}` |
| Stop | `chat.abort` | `{sessionKey, runId?}` |

Agent and model facts used by this client (all read live, none assumed):

- `agents.list` returns `agents[]` with `id`, `name`, `kind` and
  `model.primary`; `defaultId` and `selectionRequired` describe the roster.
  The client does not advertise `agent-kind`, so the Gateway returns the
  selector-safe roster without system rows.
- `models.list` returns `models[]` with `id`, `name`, `provider`, `family`,
  `available`, `manualSelectionAllowed`, `unavailableReason` and
  `recommended`, plus `refreshFailed`, `refreshFailures`,
  `modelSelectionPolicy` and `sessionModelRevision`.  A model is always sent as
  `provider/id`; a bare id is resolved against the Gateway default provider and
  can select a different model.
- `sessions.describe` returns `{session}` with `model`, `modelProvider`,
  `modelDisplayName`, `modelOverrideSource`, `runtimeSelectionLocked` and
  `sessionId`.  It is the source of truth for what the session actually uses;
  the header line and `openclaw-chat-show-config` read it rather than the value
  this client requested.
- `sessions.patch` accepts `model` as a string or `null` (clear the session
  override).  `expectedSessionId` fences the write: a replaced session is
  rejected with `INVALID_REQUEST` / `session-changed` instead of being mutated.
  The result is not trusted; the session is re-read and compared.
- `sessions.create` with `parentSessionKey` and `fork:true` creates a derived
  session with a copied transcript and leaves the parent untouched.

Only whitelisted fields from these payloads reach the UI.  Provider endpoints,
auth material, account locators (`accountSelection`, `authProfileId`),
provider presentations and runtime request parameters are never copied into a
display plist, and no request or response body is written to the debug log.

A model change is a session-scoped write.  The client requests only
`operator.read` and `operator.write`, so the Gateway's sticky model-selection
policy keeps the change on the session and no Gateway configuration is written.

`chat.history` returns `messages`, `hasMore`, `totalMessages`, `nextOffset`,
and `olderCursor`.  The tail page is requested with `limit`; older pages use
`offset = nextOffset`.  A live read of a 2,402-message session confirmed that
`offset` advances by the requested page size and that `nextOffset` is the
correct continuation value.

Live `chat` event shapes observed from the Gateway:

- `state:"status"` with `phase` (`preparing_workspace`, `starting_model`, …).
- `state:"delta"` with `deltaText`; the first text frame for a run also carries
  a complete `message` snapshot (content blocks), and later frames may omit it.
  `replace:true` means `deltaText` is the entire replacement text.
- `state:"final"` with `message` and `stopReason`.
- `state:"aborted"` with `stopReason:"rpc"` after `chat.abort`.
- `state:"error"` with `errorMessage`.

The client follows the documented rule that a supplied message snapshot is
authoritative and already includes `deltaText`; it replaces the stream text
instead of appending the delta twice.  This was covered by an ERT regression
test.

Decoded JSON `false` is the keyword `:false`, which is non-nil in Elisp.  Every
boolean read from a frame therefore goes through
`openclaw-chat-ws--json-true-p`: the response `ok` flag, the `replace` flag on
`chat` deltas, `aborted` on `chat.abort` and `hasActiveRun` on session rows.
Before this check existed, a Gateway error frame was delivered to callers as a
successful response with a nil payload, which would have made a refused model
change look like an applied one.

## 4. UI architecture

The chat buffer has three regions:

```
[header line: connection | session (agent) | model | run | phase]
transcript (read-only text properties)
── Input (C-c C-c send, C-c C-s stop) ──
editable compose area
```

- `openclaw-chat--transcript-end` is a marker with insertion type `t`; new
  messages are inserted before it.  `openclaw-chat--input-start` has insertion
  type `nil` so text typed after it remains part of the compose region.
- Transcript text carries `read-only` properties; all programmatic edits bind
  `inhibit-read-only`.  The compose area is ordinary editable text.
- A live assistant message uses `start` (insertion type `nil`) and `end`
  (insertion type `t`) markers.  Deltas append at `end`; a snapshot or
  `replace:true` deletes `start..end` and inserts the authoritative text.
- Streaming deltas are appended to `openclaw-chat--pending-delta` and flushed
  on a 50 ms timer (customizable).  This bounds redisplay work during token
  bursts and keeps point in the compose area.
- History is rendered once.  Older pages are inserted at `point-min` without
  re-rendering existing messages.
- The header line is a buffer-local string evaluated by `header-line-format`,
  updated on state/phase/run changes.  It reports connection, current session,
  input state, run, and phase without touching the transcript.  It also shows
  the model reported by `sessions.describe` for the open session, not the model
  this client asked for.
- Agent and model selection uses `completing-read` over Gateway data:
  `openclaw-chat--read-agent` offers the `agents.list` roster plus an explicit
  "Gateway default" entry, and `openclaw-chat--read-model` offers the selectable
  `models.list` rows plus "Gateway default (agent default)".  Unavailable and
  policy-blocked rows are excluded and reported.  Choosing a row always sends
  the full `provider/id` reference.
- `openclaw-chat-set-model` patches the current session and re-reads it; when the
  Gateway refuses the change, or the selection is locked, the failure is shown
  and `openclaw-chat-derive-session` is offered instead of a fake success.
- The compose prompt reports `idle · ready`, `sending`, `running`, `stopping`,
  or `error · retry` and lists the local send, stop, list, switch, refresh, and
  command-prefix keys.  The editable area begins after a writable blank line,
  so the prompt remains read-only while typed text remains editable.
- The session table marks the current session and places `RET`, `C-m`, `TAB`,
  `o`, `g`, `r`, `b`, `q`, and `ESC` in its local map.  Its header line lists
  enter, back, refresh, and help actions.  `easy-menu` exposes the same actions
  through a major-mode menu, while `C-c C-m` provides the chat command prefix.
- The package defines no global or Doom leader binding.  When Evil is already
  loaded, each mode installs equivalent normal-state bindings in its own local
  map.  The Evil setup does not mutate `evil-normal-state-map` globally.

## 5. Native buffer vs embedded browser vs external UI

The requirement allowed browser embedding, native UI, or an external UI.  The
choice is native Emacs text.

| Option | Latency / responsiveness | Interaction | Maintenance |
| --- | --- | --- | --- |
| Native Emacs buffer (chosen) | Appends at markers; 1,500-message render measured at **14.7 ms** (retained 2026-12-10 runs: 13.45–14.73 ms), 10,000 coalesced deltas at **2.8 ms** (2.52–2.99 ms on early 2026-12-10 runs); no web engine startup | Keyboard-first, works in GUI/TUI/daemon/SSH, read-only transcript plus editable compose | Small Elisp surface; depends on `websocket` and OpenSSL only |
| Embedded browser (WebKit/CEF) | Adds a web engine process, HTML/CSS/JS startup, and a second event loop; memory and first-paint costs are much larger | Rich HTML/markdown fidelity, but focus/keyboard integration is awkward in Emacs | Native module or xwidgets availability, platform packaging, security surface |
| External web UI | Browser rendering is fast after load, but requires context switching and a separate window/tab | Best fidelity, but not keyboard-first inside Emacs | No Emacs packaging; already exists as OpenClaw Control UI |

*Corrected 2026-12-10:* ~~13.45–14.56 ms~~ had no retained raw `14.56` line
and excluded the original `14.73` value.  Retained early runs span
13.45–14.73 ms.  Six post-fix re-runs on the same host measured 14.00–16.59 ms
while the host load average reached 15.6; the spread is host scheduling, not a
code change.  The benchmark is single-shot, not a controlled suite.

The native choice directly targets the user's stated priority: fluency and
interaction inside Emacs.  The measured Emacs-side work is negligible compared
with model/network latency (live first delta 1.38 s, final 1.47 s for a short
reply in the original test session; 1.21–4.47 s and 1.29–4.54 s across the
2026-12-10 re-runs).  A browser would add startup and memory cost without
improving the dominant latency.  The trade-off is plain-text rendering: markdown
and rich tool cards are not rendered in the MVP.

## 6. Why not shell out to the OpenClaw CLI

A subprocess client (`openclaw agent` / `openclaw message`) cannot provide the
required loop cleanly:

- no incremental `chat` delta stream without parsing a terminal UI;
- no exact `chat.abort`/run id correlation;
- no session subscription or event-driven updates;
- process startup and output parsing add latency and fragility.

The WebSocket protocol is documented as the integration surface for external
apps and provides exactly the required primitives (`sessions.*`, `chat.send`,
`chat.abort`, `chat` events).  The package therefore implements the protocol
directly and keeps the CLI only as a fallback for administrative cleanup.

## 7. Minimum Emacs version

`Package-Requires: ((emacs "29.1") (websocket "1.15"))`.

- Emacs 29.1 has native `json-parse-string`/`json-serialize` with the
  performance needed for high-rate deltas, `when-let*`, and the
  `websocket` package's supported feature set.
- Supporting 27/28 would add compatibility branches for JSON and timer behavior
  without evidence that the target environments need it.
- Tested on Emacs 31.1 (vanilla GUI, TUI, and Doom).  Doom itself requires a
  recent Emacs; 29.1 is a conservative floor.  Emacs 29.1 itself has not been
  available on the test machine, so the declared floor remains unverified.

## 8. Security and permission boundary

- Only `operator.read` and `operator.write` are requested.  `sessions.delete`
  needs `operator.admin`; the integration test intentionally uses the CLI for
  cleanup instead of widening the client's scopes.
- The shared token is read from `~/.openclaw/openclaw.json` or a user variable
  and is never logged.  `openclaw-chat-debug` logs method names and errors, not
  auth frames or message bodies.
- The Ed25519 private key is written mode 0600 under the Emacs user directory.
- `wss://` relies on Emacs/GnuTLS trust; certificate pinning is a documented
  non-goal for the MVP.

## 9. Verification summary

~~- Unit tests: 8 ERT tests (`make test`), including v3 payload order, JSON
  object/array encoding, content extraction, stream append/replace/final,
  message-less delta append plus replace/final authority, history rendering,
  duplicate-delta prevention, and OpenSSL sign/verify.~~
*Deprecated 2026-12-10:* IL1WGD adds the compose-state and session-navigation
regressions.  The current suite has 10 ERT tests and `make test` reports 10/10
pass with 0 unexpected.
- Live integration: `test/live/live-test.el` connects to the real Gateway,
  creates a labelled session, sends a prompt, observes multiple chat delta
  frames and a final, stops a second run, switches sessions, and exits PASS.
  Result: `RESULT PASS`, originally against Gateway `2026.12.6`; re-run on
  2026-12-10 against `2026.12.7` also returned `RESULT PASS`.
- UI smoke: `test/ui/ui-smoke.el` run in a tmux TUI (`STATUS PASS`) and in an
  isolated Xvfb GUI (`STATUS PASS`, 2026-12-10); the GUI screenshot shows the
  chat buffer, header, user message, and `PONG-OK` reply.
- IL1WGD navigation smoke: an ordinary Emacs TUI completed `C-c C-l`, `g`,
  `RET`, `C-c C-r`, and `q` with the marked session cleaned afterward.  The
  session header exposed enter/back/refresh/help hints and the compose prompt
  exposed the idle state.
- Doom: package loaded and live-connected under Doom's actual `early-init.el` +
  `~/.config/doom/init.el` in batch (`DOOM-PACKAGE-OK`, `DOOM-LIVE
  state=connected version=2026.12.7`, 2026-12-10).
- Performance: `test/perf/perf-test.el` produced the numbers above.  Retained
  early 2026-12-10 runs measured 13.45–14.73 ms and 2.52–2.99 ms.  Six post-fix
  runs under a host load average of 15.6 measured 14.00–16.59 ms and
  2.56–4.89 ms.  ~~13.45–14.56 ms~~ is deprecated: it had no retained raw
  `14.56` line and excluded the original 14.73 ms.
- Packaging: byte-compile clean with warnings-as-errors, `package-lint` clean,
  `checkdoc` no findings for the package files, and `make package-test`
  installs `dist/openclaw-chat-0.1.0.tar` into an isolated `package-user-dir`
  and loads it (`PACKAGE-LOADED ... version=0.1.0`).

## 10. Known gaps

Attachments, approval prompts, markdown rendering, tool cards, TLS pinning,
multiple gateway profiles, and a full offline queue are not implemented.  The
MVP focuses on the required loop: discover/create/switch sessions, send, stream,
read, stop, and diagnose.  These gaps are listed in `README.md` and
`docs/MELPA.md` so they are not mistaken for completed work.
