# MELPA readiness

Status: **not submitted, not published**.  The repository is still local; the
intended public home is <https://github.com/liupeitao/openclaw-chat>, which has
not been created or pushed yet.  The package metadata is ready for that future
public repository, and the URL fields already point at it.

## Package metadata

`lisp/openclaw-chat.el` header:

```elisp
;; Author: PTliu <56099361+liupeitao@users.noreply.github.com>
;; Maintainer: PTliu <56099361+liupeitao@users.noreply.github.com>
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1") (websocket "1.15"))
;; Keywords: chat, tools, convenience
;; URL: https://github.com/liupeitao/openclaw-chat
;; SPDX-License-Identifier: GPL-3.0-or-later
```

~~The `URL` is a **placeholder** for the intended public home.  It must be
replaced with the real repository URL (or omitted using a different metadata
strategy) before a MELPA recipe is opened.~~ *Deprecated 2026-12-10:* the URL is
now set to `https://github.com/liupeitao/openclaw-chat`, the verified public
GitHub account.  The repository is not public yet, so the URL does not resolve
until the external push in the next section is done.  Do not claim the package
is on MELPA until the recipe is merged and the archive builds it.

## MELPA recipe draft

Once the source is public, add a recipe to `melpa/melpa` (recipes directory)
like:

```elisp
(openclaw-chat
 :fetcher github
 :repo "liupeitao/openclaw-chat"
 :files ("lisp/*.el" "README.md" "LICENSE"))
```

If the main file is moved to the repository root, simplify the recipe to the
default `:files`.  MELPA's package builder will generate autoloads from the
`;;;###autoload` cookies in `lisp/openclaw-chat-ui.el`.

## Checks already run locally

| Check | Command | Result |
| --- | --- | --- |
| Byte-compile | `make compile` | clean, no warnings |
| ERT unit tests | `make test` | 8/8 pass (2026-12-10 post-fix; 7/7 before the added regression) |
| package-lint | `make lint` | `nil` findings |
| checkdoc | `make lint` | no findings in package files |
| Live Gateway | `make test-live` | `RESULT PASS` against 2026.12.6 (original) and 2026.12.7 (2026-12-10 re-run) |
| GUI smoke | Xvfb + `test/ui/ui-smoke.el` | `STATUS PASS`, screenshot captured (2026-12-10) |
| TUI smoke | tmux + `/usr/bin/emacs -Q -nw` | `STATUS PASS` (2026-12-10) |
| Doom load/live | `early-init.el` + `~/.config/doom/init.el` | `DOOM-PACKAGE-OK`, `DOOM-LIVE state=connected version=2026.12.7` |
| Package build | `make package` | `dist/openclaw-chat-0.1.0.tar` |
| Isolated package install | `make package-test` | `PACKAGE-LOADED ... version=0.1.0` |
| Independent acceptance | Hamilton report, 2026-12-10 | PASS for local MVP; non-blocking findings fixed or explicitly retained (see `REPORT.md` §12) |

*Deprecated 2026-12-10:* ~~ERT 7/7~~ — a message-less delta append / replace /
final regression test (`chat-event-delta-append`) was added after the
independent acceptance, so the current count is 8/8.

`make lint` uses the `websocket` copy in `.test-packages`; run `make deps` on a
fresh checkout.  If package-lint reports "Package websocket is not installable",
check that `.test-packages/websocket-*` exists and is not stale.

~~`package-lint` needs the `websocket` package visible in
`package-archive-contents`; `make lint` initializes MELPA for that check.~~
*Deprecated 2026-12-10:* the target passes with the local `.test-packages` copy
and does not initialize or refresh package archives.

## External actions still required

These cannot be completed inside the local project and are **not** claimed as
done:

1. Create the public source repository `liupeitao/openclaw-chat` and push the
   Git history (the URL fields already target it).
2. ~~Replace the `URL` placeholder with the real HTTPS URL.~~ *Done in local
   metadata on 2026-12-10:* `lisp/openclaw-chat.el`, `openclaw-chat-pkg.el` and
   this file use `https://github.com/liupeitao/openclaw-chat`; the URL only
   resolves after step 1.
3. Add a `README` badge/section and confirm the `LICENSE` is the GPL-3 text.
4. Open a pull request to `melpa/melpa` adding the recipe above.
5. Wait for MELPA review/build; fix any package-lint or build failures reported
   by the MELPA CI.
6. After merge, verify `M-x package-install openclaw-chat` from a clean Emacs
   and update the README installation section.
7. Optional: publish a signed Git tag `v0.1.0` and a release note.

## What MELPA reviewers will look for

- A public, stable source URL and a GPL-compatible license (GPL-3.0-or-later is
  compatible).
- `Package-Requires` with accurate minimum versions.
- No vendored dependencies; `websocket` comes from MELPA/GNU ELPA.
- No byte-compile warnings and no package-lint errors.
- Autoloaded commands and a clear `Commentary` section.
- A recipe that includes only distributable files (exclude `dev/`, `test/`,
  `docs/`, `REPORT.md`; `.elpaignore` documents this).

## Package archive layout

For a local tarball test:

```bash
make package
# produces dist/openclaw-chat-0.1.0.tar containing the four .el files at the
# package root, README.md, LICENSE, and openclaw-chat-pkg.el
make package-test
# installs that tar into an isolated package-user-dir and requires it
```

~~Earlier draft: `openclaw-chat-0.1.0.tar` contains `lisp/*.el`, README.md,
LICENSE, and `openclaw-chat-pkg.el`.~~ *Deprecated 2026-12-10:* a `lisp/`
subdirectory is not added to `load-path` by `package-install-file`, so the
tarball now places the `.el` files at the package root.  The MELPA recipe's
`:files ("lisp/*.el" ...)` is expected to flatten `lisp/` into the package
root; verify this in the MELPA build output before submission.

The tarball does not include `docs/`.  README links to `docs/MELPA.md` and
`docs/ARCHITECTURE.md` therefore use absolute `github.com/liupeitao/openclaw-chat`
URLs instead of relative paths; `make package` rejects README files that would
contain broken in-package `docs/` links.

The package is not currently in any archive.  The local `make package` artifact
is for installation testing only.
