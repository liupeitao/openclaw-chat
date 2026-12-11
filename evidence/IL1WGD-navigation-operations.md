# IL1WGD navigation operation record

Date: 2026-12-10, Asia/Shanghai

Worktree: `/home/liupeitao/work/openclaw-chat-IL1WGD`

Branch: `feat/IL1WGD-navigation`

The checks below ran against the worktree and did not install the package into
Doom or change the user's Doom configuration.

## Build and regression checks

The branch baseline had 8 ERT tests passing.  `make compile` and `make lint`
were initially blocked because this worktree did not contain the isolated
`websocket` and `package-lint` dependencies.  `make deps` installed those
packages into `.test-packages/`, which is project-local and ignored.

The final commands produced the following results.

```text
make compile
exit 0, byte-compile-error-on-warn=t

make test
Ran 10 tests, 10 results as expected, 0 unexpected

make lint
checkdoc clean
package-lint: no findings

make perf
PERF render_1500_messages_ms=14.82 gc_runs=1
PERF stream_10000_deltas_ms=2.73 gc_runs=0

make package-test
PACKAGE-LOADED .../openclaw-chat-0.1.0/openclaw-chat.elc version=0.1.0
```

The two added ERT checks cover the visible compose state and the session table
navigation labels/current-session marker.  Existing stream reducer tests were
adjusted to search from `point-min` because the new layout keeps point in the
editable compose area below the prompt.

## Ordinary Emacs key audit

Command:

```text
emacs -Q --batch -L lisp -L .test-packages/websocket-20260301.157 \
  --eval '<local-map audit expression>'
```

Observed output was:

```text
GLOBAL C-c o=nil
CHAT C-c C-c=openclaw-chat-send
CHAT C-c C-s=openclaw-chat-stop
CHAT C-c C-n=openclaw-chat-new-session
CHAT C-c C-o=openclaw-chat-switch-session
CHAT C-c C-l=openclaw-chat-list-sessions
CHAT C-c C-r=openclaw-chat-refresh
CHAT C-c C-b=openclaw-chat-bury
CHAT C-c C-m=<local OpenClaw command map>
LIST RET=openclaw-chat-sessions-open
LIST C-m=openclaw-chat-sessions-open
LIST TAB=openclaw-chat-sessions-open
LIST o=openclaw-chat-sessions-open
LIST g=openclaw-chat-sessions-refresh
LIST r=openclaw-chat-sessions-refresh
LIST b=openclaw-chat-sessions-back
LIST q=openclaw-chat-sessions-back
LIST ESC=openclaw-chat-sessions-back
```

The package does not call `global-set-key`, `map!`, `leader!`, or mutate a Doom
leader map.  `C-c o` remained unbound in the vanilla global map.

## Doom and Evil isolation audit

The audit loaded the actual Doom `early-init.el` and `~/.config/doom/init.el`
in batch mode, added this worktree's `lisp/` directory, then loaded the
already-installed Evil package from its isolated straight checkout.  It did
not run `doom sync`.

```text
DOOM-EVIL version=31.1 doom-user-dir=/home/liupeitao/.config/doom/
CHAT state=normal send=openclaw-chat-send refresh=openclaw-chat-refresh
CHAT menu=<local OpenClaw command map> back=openclaw-chat-bury
LIST state=normal enter=openclaw-chat-sessions-open
LIST refresh=openclaw-chat-sessions-refresh back=openclaw-chat-sessions-back
LIST esc=openclaw-chat-sessions-back
GLOBAL C-c-o=nil
```

The Evil bindings are installed with `evil-define-key*` into the two local mode
maps when a mode is initialized.  Evil's global normal-state map retains its
existing `q`, `g`, and `RET` bindings outside these buffers.

## Ordinary Emacs TUI navigation smoke

Command:

```text
emacs -Q -nw -L lisp -L .test-packages/websocket-20260301.157 \
  -l /tmp/il1wgd-navigation-smoke.el
```

The script connected to Gateway `2026.12.7`, created one session labelled
`openclaw-emacs navigation smoke <timestamp>`, and exercised the normal Emacs
path with `C-c C-l`, `g`, `RET`, `C-c C-r`, `C-c C-l`, and `q`.

The visible TUI record included:

```text
NAV chat-before ── Input [idle · ready] ── ...
NAV list-header OpenClaw sessions · ... RET/C-m/TAB enter · ... back · ... refresh ...
NAV after-enter *OpenClaw Chat*
NAV after-refresh-state idle
NAV after-back *OpenClaw Chat*
NAV result PASS
```

The session table displayed the created row with `Current=yes` and the header
listed `RET/C-m/TAB enter`, `b/q/ESC back`, `g/r refresh`, `n new`, and `? help`.
The marked test session was deleted with `openclaw sessions delete`, and a
fresh `openclaw sessions list --agent ken --json` check reported
`NAVIGATION_SMOKE_REMAINING 0`.

## Real Gateway core loop

```text
OPENCLAW_CHAT_TEST_IDENTITY=.test-identity/IL1WGD-live.pem make test-live
PASS connect to Gateway (state=connected)
PASS sessions.list
PASS sessions.create (marked openclaw-emacs live session)
PASS assistant reply streamed
PASS streaming produced multiple deltas
PASS stop produced an aborted transcript note
PASS switch to another session
PASS switch back to the test session
RESULT PASS
```

The marked live session was deleted immediately afterward and a separate list
check confirmed that its key was absent.

The Gateway's delete command archives the transcript.  Removing the archived
session from the memory index was attempted, but the Gateway rejected the
offline-only memory mutation while it owned the state directory.  No memory
mutation was attempted after that rejection.
