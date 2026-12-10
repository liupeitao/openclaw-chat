# MELPA readiness

Status (2026-12-10): **source is public; the MELPA recipe pull request is open
and under review**.  The public repository is
<https://github.com/liupeitao/openclaw-chat>; the recipe PR is
<https://github.com/melpa/melpa/pull/10360> (base `main`, head
`liupeitao:add-openclaw-chat`).  The package is **not on MELPA** and is not
installable from any package archive yet: an open pull request is not an
accepted package, and the CI result must be read from the PR.

~~Status: **not submitted, not published**.  The repository is still local; the
intended public home is <https://github.com/liupeitao/openclaw-chat>, which has
not been created or pushed yet.  The package metadata is ready for that future
public repository, and the URL fields already point at it.~~
*Deprecated 2026-12-10:* the repository was created and pushed on 2026-12-10.
The earlier local-only statement is kept for the record; it must not be read as
the current state.

## Package metadata

The metadata lives in the main library header.  `openclaw-chat-pkg.el` is
**no longer tracked in Git**: MELPA's current CONTRIBUTING.org says "No
`NAME-pkg.el` should be checked into version control", because the builder
generates it from the main library.  `make package` now generates the local
tarball's `-pkg.el` from the same header instead of copying a checked-in file.

```elisp
;; Author: PTliu <56099361+liupeitao@users.noreply.github.com>
;; Maintainer: PTliu <56099361+liupeitao@users.noreply.github.com>
;; Assisted-by: OpenClaw:deepseek-v4.1-flash
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1") (websocket "1.15"))
;; Keywords: chat, tools, convenience
;; URL: https://github.com/liupeitao/openclaw-chat
;; SPDX-License-Identifier: GPL-3.0-or-later
```

The `Author` and `Assisted-by` information is repeated in each library file,
above its GPL-3.0-or-later boilerplate and `;;; Commentary:` section, as
CONTRIBUTING.org requests for multi-file packages; `Maintainer` stays in the
main library.

~~The `URL` is a **placeholder** for the intended public home.  It must be
replaced with the real repository URL (or omitted using a different metadata
strategy) before a MELPA recipe is opened.~~ *Deprecated 2026-12-10:* the URL is
now the real public repository, `https://github.com/liupeitao/openclaw-chat`.
Do not claim the package is on MELPA until the recipe is merged and the archive
builds it.

## MELPA recipe

The submitted recipe (file `recipes/openclaw-chat` in the submission branch) is:

```elisp
(openclaw-chat :fetcher github :repo "liupeitao/openclaw-chat")
```

No `:files` override is needed.  MELPA's default files specification already
includes `lisp/*.el`, copies those files into the package root, and excludes
`test/`; overriding it would contradict the current guidance to keep the
default when it is adequate.

~~## MELPA recipe draft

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
`;;;###autoload` cookies in `lisp/openclaw-chat-ui.el`.~~
*Deprecated 2026-12-10:* the `:files` override was dropped after checking the
current MELPA README ("please do not override this if the default value is
adequate") and package-build's default specification.  README.md and LICENSE
are useful in the source repository but are not required in the package
tarball; package-build derives `openclaw-chat-readme.txt` from the main file's
Commentary.

## Checks run locally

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
| Package build | `make package` | `dist/openclaw-chat-0.1.0.tar` (pkg file generated at build time) |
| Isolated package install | `make package-test` | `PACKAGE-LOADED ... version=0.1.0` |
| Independent acceptance | Hamilton report, 2026-12-10 | PASS for local MVP; non-blocking findings fixed or explicitly retained (see `REPORT.md` §12) |
| MELPA recipe build | `make CONFIG='"(setq package-build-badge-data nil)"' recipes/openclaw-chat` | exit 0 at source commit `4696425`; `openclaw-chat-20261210.637.tar`, 5 files (4 `.el` + generated `-pkg.el`), SHA-256 `f84f4343ae2549ad46504402acfdc8dd25513390a01218c0cd21e7e22dc521a6`; install/load test passed |

*Deprecated 2026-12-10:* ~~ERT 7/7~~ — a message-less delta append / replace /
final regression test (`chat-event-delta-append`) was added after the
independent acceptance, so the current count is 8/8.

`make lint` uses the `websocket` copy in `.test-packages`; run `make deps` on a
fresh checkout.  If package-lint reports "Package websocket is not
installable", check that `.test-packages/websocket-*` exists and is not stale.

~~`package-lint` needs the `websocket` package visible in
`package-archive-contents`; `make lint` initializes MELPA for that check.~~
*Deprecated 2026-12-10:* the target passes with the local `.test-packages` copy
and does not initialize or refresh package archives.

## External actions still required

1. ~~Create the public source repository `liupeitao/openclaw-chat` and push the
   Git history.~~ *Done 2026-12-10:* public repository created and `master`
   pushed.
2. ~~Replace the `URL` placeholder with the real HTTPS URL.~~ *Done in local
   metadata on 2026-12-10:* `lisp/openclaw-chat.el`, `README.md` and this file
   use `https://github.com/liupeitao/openclaw-chat`.
3. ~~Add a `README` badge/section and confirm the `LICENSE` is the GPL-3 text.~~
   *Done 2026-12-10:* the README documents the project status and installation;
   `LICENSE` is the GNU GPL v3 text (SHA-256
   `fb981668c18a279e285fc4d83fba1e836cc84dd4daa73c9697d3cfd2d8aca6e0`).
4. ~~Open a pull request to `melpa/melpa` adding the recipe above.~~ *Done
   2026-12-10:* <https://github.com/melpa/melpa/pull/10360>, base `main`, head
   `liupeitao:add-openclaw-chat`, diff = one added file `recipes/openclaw-chat`
   with one line.  The initial CI run (`build`, 2026-12-10) failed in the
   `Install dependencies` step: Ubuntu's archive returned 404 for
   `gsasl-common` and `libgsasl18`, so the recipe build never ran.  That is a
   CI infrastructure failure, not a recipe/build error; re-running the
   workflow requires write access to `melpa/melpa`, which this account does
   not have.  Opening the PR is not acceptance.
5. Wait for MELPA review/build; fix any package-lint or build failures reported
   by the MELPA CI.  Submitting does **not** mean acceptance.
6. After merge, verify `M-x package-install openclaw-chat` from a clean Emacs
   and update the README installation section.
7. Optional: publish a signed Git tag `v0.1.0` and a release note.

**Current MELPA caveat:** the official pull-request template asks the submitter
to confirm that the package "must have been maintained in a public repository
for 1 month or more".  This project became public on 2026-12-10, so that
criterion is not met and the corresponding checkbox is left unchecked and
explained in the pull request.  MELPA maintainers may therefore ask us to wait
or may close the submission; that is a review outcome, not a build failure.
The 1-month statement is recorded here so the repository does not imply
otherwise.

## What MELPA reviewers will look for

- A public, stable source URL and a GPL-compatible license (GPL-3.0-or-later is
  compatible).  The GPL boilerplate is present above `;;; Commentary:` in every
  source file, and `LICENSE` contains the GPL v3 text.
- `Package-Requires` with accurate minimum versions.
- No vendored dependencies; `websocket` comes from MELPA/GNU ELPA.
- No checked-in `openclaw-chat-pkg.el`; the builder generates it.
- No byte-compile warnings and no package-lint errors.
- Autoloaded commands and a clear `Commentary` section.
- An `Assisted-by:` line when LLM assistance was used, with the human author
  remaining the first and most thorough reviewer.
- A recipe that includes only distributable files (the default `:files` spec
  excludes `test/`; `.elpaignore` documents the source-repository exclusions).

## Package archive layout

For a local tarball test:

```bash
make package
# produces dist/openclaw-chat-0.1.0.tar containing the four .el files at the
# package root, README.md, LICENSE, and a generated openclaw-chat-pkg.el
make package-test
# installs that tar into an isolated package-user-dir and requires it
```

~~Earlier draft: `openclaw-chat-0.1.0.tar` contains `lisp/*.el`, README.md,
LICENSE, and `openclaw-chat-pkg.el`.~~ *Deprecated 2026-12-10:* a `lisp/`
subdirectory is not added to `load-path` by `package-install-file`, so the
tarball places the `.el` files at the package root.  The `-pkg.el` is generated
during `make package`, not copied from a tracked file.  MELPA's builder performs
the same flattening from the recipe's default `lisp/*.el` glob.

The tarball does not include `docs/`.  README links to `docs/MELPA.md` and
`docs/ARCHITECTURE.md` therefore use absolute
`github.com/liupeitao/openclaw-chat` URLs instead of relative paths;
`make package` rejects README files that would contain broken in-package
`docs/` links.

The package is not currently in any archive.  The local `make package` artifact
is for installation testing only.
