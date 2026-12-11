;;; openclaw-chat.el --- Chat with an OpenClaw Gateway -*- lexical-binding: t; -*-

;; Copyright (C) 2026 The openclaw-chat Authors

;; Author: PTliu <56099361+liupeitao@users.noreply.github.com>
;; Maintainer: PTliu <56099361+liupeitao@users.noreply.github.com>
;; Assisted-by: OpenClaw:deepseek-v4.1-flash
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1") (websocket "1.15"))
;; Keywords: chat, tools, convenience
;; URL: https://github.com/liupeitao/openclaw-chat
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This file is not part of GNU Emacs.

;; openclaw-chat is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.
;;
;; openclaw-chat is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.
;;
;; You should have received a copy of the GNU General Public License
;; along with openclaw-chat.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; openclaw-chat is a native Emacs client for an OpenClaw Gateway.  It
;; connects over the Gateway WebSocket protocol, lists and creates sessions,
;; streams assistant output into a normal Emacs buffer, and can stop an
;; in-flight run.  Agents and models are read from the Gateway
;; (`agents.list', `models.list'), can be chosen when creating a session,
;; and the model of the current session can be changed and verified
;; (`sessions.patch' plus `sessions.describe').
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
(require 'openclaw-chat-models)
(require 'openclaw-chat-ui)

(provide 'openclaw-chat)
;;; openclaw-chat.el ends here
