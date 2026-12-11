EMACS ?= emacs
VERSION := 0.1.0
PKG_NAME := openclaw-chat
PKG_DIR := dist/$(PKG_NAME)-$(VERSION)
TARBALL := dist/$(PKG_NAME)-$(VERSION).tar
WEBSOCKET_DIR := $(firstword $(wildcard .test-packages/websocket-*))
PACKAGE_LINT_DIR := $(firstword $(wildcard .test-packages/package-lint-*))
LOAD_PATH = -L lisp $(if $(WEBSOCKET_DIR),-L $(WEBSOCKET_DIR))
PACKAGE_FILES := lisp/openclaw-chat.el lisp/openclaw-chat-auth.el \
	lisp/openclaw-chat-ws.el lisp/openclaw-chat-models.el \
	lisp/openclaw-chat-ui.el

.PHONY: all compile test perf lint test-live test-live-model deps package package-test clean

all: compile test

compile:
	rm -f lisp/*.elc
	$(EMACS) -Q --batch $(LOAD_PATH) \
		--eval '(setq byte-compile-error-on-warn t)' \
		-f batch-byte-compile $(PACKAGE_FILES)

test:
	$(EMACS) -Q --batch $(LOAD_PATH) -l test/openclaw-chat-test.el \
		-f ert-run-tests-batch-and-exit

perf:
	$(EMACS) -Q --batch $(LOAD_PATH) -l test/perf/perf-test.el

lint:
	@test -n "$(PACKAGE_LINT_DIR)" || (echo "package-lint not installed in .test-packages; run make deps"; exit 1)
	$(EMACS) -Q --batch -L $(PACKAGE_LINT_DIR) $(LOAD_PATH) \
		--eval '(progn (require (quote package)) (setq package-user-dir (expand-file-name ".test-packages")) (package-initialize) (require (quote package-lint)) (let ((failed nil)) (dolist (f (list "lisp/openclaw-chat.el" "lisp/openclaw-chat-auth.el" "lisp/openclaw-chat-ws.el" "lisp/openclaw-chat-models.el" "lisp/openclaw-chat-ui.el")) (with-current-buffer (find-file-noselect f) (setq-local package-lint-main-file "openclaw-chat.el") (let ((res (package-lint-buffer))) (when res (princ (format "%s: %S\n" f res)) (setq failed t))))) (when failed (kill-emacs 1))))'
	@out=$$($(EMACS) -Q --batch $(LOAD_PATH) --eval '(progn (require (quote checkdoc)) (dolist (f (list "lisp/openclaw-chat.el" "lisp/openclaw-chat-auth.el" "lisp/openclaw-chat-ws.el" "lisp/openclaw-chat-models.el" "lisp/openclaw-chat-ui.el")) (checkdoc-file f)))' 2>&1); \
	if printf '%s\n' "$$out" | grep -q 'Warning (emacs)'; then \
		printf '%s\n' "$$out"; exit 1; \
	else \
		echo "checkdoc clean"; \
	fi

test-live:
	$(EMACS) -Q --batch $(LOAD_PATH) -l test/live/live-test.el

test-live-model:
	$(EMACS) -Q --batch $(LOAD_PATH) -l test/live/model-live-test.el

deps:
	$(EMACS) -Q --batch --eval '(progn (require (quote package)) (setq package-user-dir (expand-file-name ".test-packages")) (add-to-list (quote package-archives) (cons "gnu" "https://elpa.gnu.org/packages/") t) (add-to-list (quote package-archives) (cons "melpa" "https://melpa.org/packages/") t) (package-initialize) (unless (and (package-installed-p (quote websocket)) (package-installed-p (quote package-lint))) (package-refresh-contents) (dolist (p (quote (websocket package-lint))) (unless (package-installed-p p) (package-install p)))))'

package:
	rm -rf $(PKG_DIR)
	mkdir -p $(PKG_DIR)
	cp README.md LICENSE $(PKG_DIR)/
	cp $(PACKAGE_FILES) $(PKG_DIR)/
	$(EMACS) -Q --batch --eval '(progn (require (quote package)) (with-temp-buffer (insert-file-contents "lisp/$(PKG_NAME).el") (package-generate-description-file (package-buffer-info) "$(PKG_DIR)/$(PKG_NAME)-pkg.el")))'
	tar -C dist -cf $(TARBALL) $(PKG_NAME)-$(VERSION)
	@if tar -xOf $(TARBALL) $(PKG_NAME)-$(VERSION)/README.md | grep -q '](docs/'; then \
		echo "README.md has relative docs/ links that break inside the tarball"; exit 1; \
	fi
	@echo "built $(TARBALL)"

package-test: package
	@test -n "$(WEBSOCKET_DIR)" || (echo "websocket not installed in .test-packages; run make deps"; exit 1)
	@tmp=$$(mktemp -d); \
	trap 'rm -rf "$$tmp"' EXIT; \
	cp -a "$(WEBSOCKET_DIR)" "$$tmp/"; \
	$(EMACS) -Q --batch --eval "(progn (require 'package) (setq package-user-dir \"$$tmp\") (package-initialize) (package-install-file \"$(abspath $(TARBALL))\") (require 'openclaw-chat) (let* ((desc (car (cdr (assq 'openclaw-chat package-alist)))) (lib (locate-library \"openclaw-chat\"))) (princ (format \"PACKAGE-LOADED file=%s version=%s\\n\" lib (package-version-join (package-desc-version desc))))))"

clean:
	rm -f lisp/*.elc test/live/*.elc
	rm -rf dist
