;;; openclaw-chat-pkg.el --- Package metadata for openclaw-chat -*- no-byte-compile: t; lexical-binding: t; -*-

;; Copyright (C) 2026 PTliu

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
  :url "https://github.com/liupeitao/openclaw-chat"
  :authors '(("PTliu" . "56099361+liupeitao@users.noreply.github.com"))
  :maintainers '(("PTliu" . "56099361+liupeitao@users.noreply.github.com")))

;;; openclaw-chat-pkg.el ends here
