;;; openclaw-chat-pkg.el --- Package metadata for openclaw-chat -*- no-byte-compile: t; lexical-binding: t; -*-

;; Copyright (C) 2026 The openclaw-chat Authors

;; This file is part of openclaw-chat.

;;; Commentary:

;; Package metadata used by `package-install-file' and by MELPA's package
;; builder.  Keep the version in sync with the `Version:' header in
;; lisp/openclaw-chat.el.

;;; Code:

(define-package "openclaw-chat" "0.1.0"
  "Chat with an OpenClaw Gateway from Emacs"
  '((emacs "29.1") (websocket "1.15"))
  :keywords '("chat" "tools" "convenience")
  :url "https://github.com/lpt/openclaw-chat"
  :authors '(("The openclaw-chat Authors"))
  :maintainers '(("The openclaw-chat Authors")))

;;; openclaw-chat-pkg.el ends here
