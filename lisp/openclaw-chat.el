;;; openclaw-chat.el --- Chat with an OpenClaw Gateway -*- lexical-binding: t; -*-

;; Copyright (C) 2026 The openclaw-chat Authors

;; Author: PTliu <56099361+liupeitao@users.noreply.github.com>
;; Maintainer: PTliu <56099361+liupeitao@users.noreply.github.com>
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1") (websocket "1.15"))
;; Keywords: chat, tools, convenience
;; URL: https://github.com/liupeitao/openclaw-chat
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This file is not part of GNU Emacs.

;;; Commentary:

;; openclaw-chat is a native Emacs client for an OpenClaw Gateway.  It
;; connects over the Gateway WebSocket protocol, lists and creates sessions,
;; streams assistant output into a normal Emacs buffer, and can stop an
;; in-flight run.
;;
;; Quick start:
;;
;;   M-x openclaw-chat-open
;;
;; The Gateway URL and token are read from ~/.openclaw/openclaw.json by
;; default; customize `openclaw-chat-gateway-url' and
;; `openclaw-chat-gateway-token' for a remote Gateway.  The first connection
;; creates an Ed25519 device identity under `user-emacs-directory' (vanilla
;; Emacs: ~/.emacs.d/openclaw-chat/; Doom Emacs: its cache directory, measured
;; as ~/.config/emacs/.local/cache/openclaw-chat/).
;;
;; See README.md for Doom Emacs and vanilla Emacs setup.

;;; Code:

(require 'openclaw-chat-auth)
(require 'openclaw-chat-ws)
(require 'openclaw-chat-ui)

(provide 'openclaw-chat)
;;; openclaw-chat.el ends here
