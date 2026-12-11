;;; openclaw-chat-ui.el --- Emacs chat UI for openclaw-chat -*- lexical-binding: t; -*-

;; Copyright (C) 2026 The openclaw-chat Authors

;; Author: PTliu <56099361+liupeitao@users.noreply.github.com>
;; Assisted-by: OpenClaw:deepseek-v4.1-flash

;; This file is part of openclaw-chat.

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

;; A native Emacs chat buffer for an OpenClaw Gateway.  Transcript text is
;; read-only and updated incrementally; the compose area at the end remains
;; editable.  Streaming deltas are coalesced on a short timer so token-level
;; updates do not trigger one redisplay per token.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'tabulated-list)
(require 'easymenu)
(require 'openclaw-chat-auth)
(require 'openclaw-chat-ws)
(require 'openclaw-chat-models)

(declare-function evil-define-key* "evil-core" (&rest args))

(defgroup openclaw-chat-faces nil
  "Faces used by `openclaw-chat'."
  :group 'openclaw-chat)

(defface openclaw-chat-user-face
  '((t :inherit font-lock-keyword-face :weight bold))
  "Face for user message headings."
  :group 'openclaw-chat-faces)

(defface openclaw-chat-assistant-face
  '((t :inherit font-lock-function-name-face :weight bold))
  "Face for assistant message headings."
  :group 'openclaw-chat-faces)

(defface openclaw-chat-system-face
  '((t :inherit shadow))
  "Face for status and system notices."
  :group 'openclaw-chat-faces)

(defface openclaw-chat-error-face
  '((t :inherit error))
  "Face for error notices."
  :group 'openclaw-chat-faces)

(defface openclaw-chat-input-face
  '((t :inherit shadow))
  "Face for the input separator."
  :group 'openclaw-chat-faces)

(defcustom openclaw-chat-history-limit 50
  "Number of recent messages to load when opening a session."
  :type 'integer
  :group 'openclaw-chat)

(defcustom openclaw-chat-stream-flush-interval 0.05
  "Seconds between transcript flushes while streaming."
  :type 'number
  :group 'openclaw-chat)

(defcustom openclaw-chat-show-thinking nil
  "When non-nil, render thinking blocks from history and live events."
  :type 'boolean
  :group 'openclaw-chat)

(defcustom openclaw-chat-default-agent nil
  "Agent id used for new sessions.
Nil lets the Gateway choose its default agent."
  :type '(choice (const :tag "Gateway default" nil) string)
  :group 'openclaw-chat)

(defcustom openclaw-chat-buffer-name "*OpenClaw Chat*"
  "Name of the chat buffer."
  :type 'string
  :group 'openclaw-chat)

(defvar openclaw-chat--session nil
  "Current session plist: :key, :agent-id, :label, :session-id, :model-ref.")
(defvar openclaw-chat--session-config nil
  "Last `sessions.describe' plist for the current session, or nil.")
(defvar openclaw-chat--history-next-offset nil)
(defvar openclaw-chat--history-total nil)
(defvar openclaw-chat--history-has-more nil)
(defvar openclaw-chat--active-run nil)
(defvar openclaw-chat--stream-state nil
  "Streaming state plist: :start, :end, :run-id, :text.")
(defvar openclaw-chat--pending-delta "")
(defvar openclaw-chat--flush-timer nil)
(defvar openclaw-chat--header "")
(defvar openclaw-chat--input-start nil)
(defvar openclaw-chat--transcript-end nil)
(defvar openclaw-chat--last-phase nil)
(defvar-local openclaw-chat--input-state 'idle
  "Compose state for the current chat buffer.
The value is one of `idle', `sending', `running', `stopping', or `error'.")
(defvar-local openclaw-chat--input-separator-start nil)
(defvar-local openclaw-chat--input-separator-end nil)
(defvar-local openclaw-chat--sessions-status "Not refreshed")
(defvar-local openclaw-chat--sessions-rows nil)
(defvar openclaw-chat--sessions-refresh-timer nil)

(defvar openclaw-chat-command-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "o") #'openclaw-chat-switch-session)
    (define-key map (kbd "l") #'openclaw-chat-list-sessions)
    (define-key map (kbd "n") #'openclaw-chat-new-session)
    (define-key map (kbd "r") #'openclaw-chat-refresh)
    (define-key map (kbd "s") #'openclaw-chat-send)
    (define-key map (kbd "t") #'openclaw-chat-stop)
    (define-key map (kbd "b") #'openclaw-chat-bury)
    (define-key map (kbd "d") #'openclaw-chat-diagnose)
    (define-key map (kbd "?") #'describe-mode)
    map)
  "Prefix map for OpenClaw chat commands.
It is installed only in `openclaw-chat-mode', so it does not occupy a
user's global or Doom leader map.")

(defvar openclaw-chat-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c C-c") #'openclaw-chat-send)
    (define-key map (kbd "C-c C-s") #'openclaw-chat-stop)
    (define-key map (kbd "C-c C-n") #'openclaw-chat-new-session)
    (define-key map (kbd "C-c C-m") #'openclaw-chat-set-model)
    (define-key map (kbd "C-c C-f") #'openclaw-chat-derive-session)
    (define-key map (kbd "C-c C-i") #'openclaw-chat-show-config)
    (define-key map (kbd "C-c C-o") #'openclaw-chat-switch-session)
    (define-key map (kbd "C-c C-l") #'openclaw-chat-list-sessions)
    (define-key map (kbd "C-c C-p") #'openclaw-chat-load-older)
    (define-key map (kbd "C-c C-r") #'openclaw-chat-refresh)
    (define-key map (kbd "C-c C-d") #'openclaw-chat-diagnose)
    (define-key map (kbd "C-c C-q") #'openclaw-chat-bury)
    (define-key map (kbd "C-c C-b") #'openclaw-chat-bury)
    (define-key map (kbd "C-c C-m") openclaw-chat-command-map)
    map)
  "Keymap for `openclaw-chat-mode'.")

(defun openclaw-chat--aget (alist key)
  "Return KEY from ALIST, accepting keyword or symbol keys."
  (cond
   ((null alist) nil)
   ((assoc key alist) (cdr (assoc key alist)))
   ((keywordp key)
    (cdr (assoc (intern (substring (symbol-name key) 1)) alist)))
   ((symbolp key)
    (cdr (assoc (intern (symbol-name key)) alist)))
   (t nil)))

(defun openclaw-chat--format-time (timestamp)
  "Format TIMESTAMP milliseconds as local HH:MM."
  (if (numberp timestamp)
      (format-time-string "%H:%M" (seconds-to-time (/ timestamp 1000.0)))
    ""))

(defun openclaw-chat--content-text (content)
  "Return display text for CONTENT, a string or list of blocks."
  (cond
   ((stringp content) content)
   ((listp content)
    (string-join
     (delq nil
           (mapcar
            (lambda (block)
              (let ((type (openclaw-chat--aget block 'type)))
                (cond
                 ((equal type "text")
                  (or (openclaw-chat--aget block 'text) ""))
                 ((equal type "thinking")
                  (when openclaw-chat-show-thinking
                    (format "[thinking] %s\n"
                            (or (openclaw-chat--aget block 'thinking) ""))))
                 ((equal type "toolCall")
                  (format "[tool: %s]\n"
                          (or (openclaw-chat--aget block 'name) "unknown")))
                 (t nil))))
            content))
     ""))
   (t "")))

(defun openclaw-chat--message-text (message)
  "Return display text for MESSAGE alist."
  (let ((content (openclaw-chat--aget message 'content)))
    (openclaw-chat--content-text content)))

(defun openclaw-chat--insert-readonly (text &optional face)
  "Insert TEXT with an optional FACE and mark it read-only.
FACE is a face symbol applied to the inserted text."
  (let ((start (point)))
    (insert text)
    (add-text-properties start (point)
                         (append (list 'read-only t)
                                 (when face (list 'face face))))))

(defun openclaw-chat--insert-heading (title face)
  "Insert a message heading TITLE with FACE."
  (unless (bolp) (insert "\n"))
  (openclaw-chat--insert-readonly
   (concat title "\n") face))

(defun openclaw-chat--input-state-label ()
  "Return a short display label for `openclaw-chat--input-state'."
  (pcase openclaw-chat--input-state
    ('idle "idle · ready")
    ('sending "sending")
    ('running "running")
    ('stopping "stopping")
    ('error "error · retry")
    (_ "ready")))

(defun openclaw-chat--input-prompt ()
  "Return the visible compose-area prompt for the current buffer."
  (format
   "── Input [%s] ── C-c C-c send · C-c C-s stop · C-c C-l list · C-c C-o switch · C-c C-r refresh · C-c C-m menu ──\n"
   (openclaw-chat--input-state-label)))

(defun openclaw-chat--refresh-input-prompt ()
  "Refresh the compose-area prompt without touching user input."
  (when (and (openclaw-chat--chat-buffer-p)
             openclaw-chat--input-separator-start
             openclaw-chat--input-separator-end)
    (let ((inhibit-read-only t)
          (start (marker-position openclaw-chat--input-separator-start))
          (end (marker-position openclaw-chat--input-separator-end)))
      (when (and start end)
        (save-excursion
          (when openclaw-chat--transcript-end
            (set-marker-insertion-type openclaw-chat--transcript-end nil))
          (when openclaw-chat--input-separator-start
            (set-marker-insertion-type openclaw-chat--input-separator-start nil))
          (delete-region start end)
          (goto-char start)
          (openclaw-chat--insert-readonly
           (openclaw-chat--input-prompt)
           'openclaw-chat-input-face)
          (when openclaw-chat--input-separator-start
            (set-marker-insertion-type openclaw-chat--input-separator-start t))
          (when openclaw-chat--transcript-end
            (set-marker-insertion-type openclaw-chat--transcript-end t)))))))

(defun openclaw-chat--set-input-state (state)
  "Set compose STATE and refresh the visible chat status."
  (let ((changed (not (eq state openclaw-chat--input-state))))
    (setq openclaw-chat--input-state state)
    (when (openclaw-chat--chat-buffer-p)
      (when changed
        (openclaw-chat--refresh-input-prompt))
      (openclaw-chat--update-header)
      (force-mode-line-update t))))

(defun openclaw-chat--insert-input-prompt ()
  "Insert the compose prompt and initialize its markers."
  (when openclaw-chat--transcript-end
    (set-marker-insertion-type openclaw-chat--transcript-end nil))
  (setq openclaw-chat--input-separator-start (point-marker))
  (set-marker-insertion-type openclaw-chat--input-separator-start nil)
  (openclaw-chat--insert-readonly
   (openclaw-chat--input-prompt)
   'openclaw-chat-input-face)
  (setq openclaw-chat--input-separator-end (point-marker))
  (set-marker-insertion-type openclaw-chat--input-separator-end nil)
  (insert "\n")
  (set-marker-insertion-type openclaw-chat--input-separator-end t)
  (when openclaw-chat--transcript-end
    (set-marker-insertion-type openclaw-chat--transcript-end t))
  (when openclaw-chat--input-separator-start
    (set-marker-insertion-type openclaw-chat--input-separator-start t))
  (setq openclaw-chat--input-start (point-marker))
  (set-marker-insertion-type openclaw-chat--input-start nil))

(defun openclaw-chat--insert-message (role text timestamp)
  "Insert one message with ROLE, TEXT and TIMESTAMP into the transcript."
  (let* ((userp (equal role "user"))
         (title (if userp
                    (format "You  %s" (openclaw-chat--format-time timestamp))
                  (format "Assistant  %s" (openclaw-chat--format-time timestamp))))
         (face (if userp 'openclaw-chat-user-face
                 'openclaw-chat-assistant-face)))
    (openclaw-chat--insert-heading title face)
    (openclaw-chat--insert-readonly (concat (string-trim-right text) "\n"))))

(defun openclaw-chat--setup-buffer ()
  "Prepare the current buffer as an OpenClaw chat buffer."
  (let ((inhibit-read-only t))
    (erase-buffer)
    (insert "\n")
    (setq-local openclaw-chat--transcript-end (point-marker))
    (set-marker-insertion-type openclaw-chat--transcript-end t)
    (setq-local openclaw-chat--input-state 'idle)
    (openclaw-chat--insert-input-prompt))
  (goto-char (point-max)))

(defun openclaw-chat--new-buffer ()
  "Create or return the chat buffer."
  (let ((buffer (get-buffer openclaw-chat-buffer-name)))
    (unless (buffer-live-p buffer)
      (setq buffer (get-buffer-create openclaw-chat-buffer-name))
      (with-current-buffer buffer
        (openclaw-chat-mode)
        (openclaw-chat--setup-buffer)
        (setq-local openclaw-chat--header "OpenClaw: disconnected")
        (openclaw-chat--update-header)))
    buffer))

(defun openclaw-chat--chat-buffer-p ()
  "Return non-nil when the current buffer is a chat buffer."
  (derived-mode-p 'openclaw-chat-mode))

(defun openclaw-chat--update-header ()
  "Refresh the header line of the current chat buffer."
  (when (openclaw-chat--chat-buffer-p)
    (let* ((state (openclaw-chat-ws-state))
           (state-text (pcase state
                         ('connected "connected")
                         ('connecting "connecting")
                         ('challenging "authenticating")
                         ('error "error")
                         (_ "disconnected")))
           (state-face (pcase state
                         ('connected 'success)
                         ('error 'error)
                         (_ 'warning)))
           (session openclaw-chat--session)
           (label (or (plist-get session :label)
                      (plist-get session :key)
                      "no session"))
           (agent (plist-get session :agent-id))
           (model (or (plist-get session :model-ref) "model unknown"))
           (run (if openclaw-chat--active-run
                    (format "run %s" (truncate-string-to-width openclaw-chat--active-run 8 nil nil t))
                  "idle"))
           (input (openclaw-chat--input-state-label))
           (phase (or openclaw-chat--last-phase "")))
      (setq openclaw-chat--header
            (concat
             (propertize (format " OpenClaw %s " state-text) 'face state-face)
             (propertize "│ " 'face 'shadow)
             (format "%s" label)
             (when agent (format " (%s)" agent))
             (propertize " │ " 'face 'shadow)
             (format "%s" model)
             (propertize " │ " 'face 'shadow)
             (propertize (format "input %s" input)
                         'face (pcase openclaw-chat--input-state
                                 ('idle 'success)
                                 ('error 'error)
                                 (_ 'warning)))
             (propertize " │ " 'face 'shadow)
             (format "%s" run)
             (when (not (string-empty-p phase))
               (format " │ %s" phase))))
      (force-mode-line-update t))))

(defun openclaw-chat--log-note (text &optional face)
  "Insert a system note TEXT into the transcript.
FACE is used for the note heading; it defaults to a system face."
  (when (and (buffer-live-p (get-buffer openclaw-chat-buffer-name))
             openclaw-chat--transcript-end)
    (with-current-buffer openclaw-chat-buffer-name
      (let ((inhibit-read-only t))
        (save-excursion
          (goto-char (openclaw-chat--transcript-insert-point))
          (openclaw-chat--insert-heading
           (format "System  %s" (format-time-string "%H:%M"))
           (or face 'openclaw-chat-system-face))
          (openclaw-chat--insert-readonly (concat (string-trim-right text) "\n")))))))

(defun openclaw-chat--transcript-insert-point ()
  "Return the position where new transcript text should be inserted."
  (if (and openclaw-chat--transcript-end
           (marker-position openclaw-chat--transcript-end))
      (marker-position openclaw-chat--transcript-end)
    (point-max)))

(defun openclaw-chat--clear-transcript ()
  "Erase the transcript, preserving the input area."
  (let ((inhibit-read-only t))
    (when (and openclaw-chat--transcript-end
               (marker-position openclaw-chat--transcript-end))
      (delete-region (point-min)
                     (marker-position openclaw-chat--transcript-end)))))

(defun openclaw-chat--render-history (messages)
  "Render MESSAGES into the transcript."
  (openclaw-chat--clear-transcript)
  (let ((inhibit-read-only t))
    (save-excursion
      (goto-char (point-min))
      (dolist (message messages)
        (let ((role (openclaw-chat--aget message 'role))
              (text (openclaw-chat--message-text message))
              (timestamp (openclaw-chat--aget message 'timestamp)))
          (when (and (stringp role)
                     (not (string-empty-p text)))
            (openclaw-chat--insert-message role text timestamp))))
      (goto-char (openclaw-chat--transcript-insert-point))
      (when (and (not (bobp))
                 (not (looking-back "\n\n" 2)))
        (insert "\n")))))

(defun openclaw-chat--stream-active-p ()
  "Return non-nil when a live assistant message is being rendered."
  (and openclaw-chat--stream-state
       (plist-get openclaw-chat--stream-state :start)
       (marker-position (plist-get openclaw-chat--stream-state :start))))

(defun openclaw-chat--stream-begin (&optional run-id text)
  "Begin an assistant stream for RUN-ID, optionally prefilled with TEXT."
  (unless (openclaw-chat--stream-active-p)
    (with-current-buffer openclaw-chat-buffer-name
      (let ((inhibit-read-only t))
        (save-excursion
          (goto-char (openclaw-chat--transcript-insert-point))
          (openclaw-chat--insert-heading
           (format "Assistant  %s" (format-time-string "%H:%M"))
           'openclaw-chat-assistant-face)
          (let ((start (point-marker)))
            (set-marker-insertion-type start nil)
            (insert "")
            (let ((end (point-marker)))
              (set-marker-insertion-type end t)
              (setq openclaw-chat--stream-state
                    (list :start start :end end :run-id run-id :text ""))))))))
  (when (and text (not (string-empty-p text)))
    (openclaw-chat--stream-set-text text)))

(defun openclaw-chat--stream-flush ()
  "Flush pending streamed text into the buffer."
  (when openclaw-chat--flush-timer
    (cancel-timer openclaw-chat--flush-timer)
    (setq openclaw-chat--flush-timer nil))
  (when (and (openclaw-chat--stream-active-p)
             (not (string-empty-p openclaw-chat--pending-delta)))
    (with-current-buffer openclaw-chat-buffer-name
      (let ((inhibit-read-only t)
            (end (plist-get openclaw-chat--stream-state :end)))
        (save-excursion
          (goto-char (marker-position end))
          (insert openclaw-chat--pending-delta))
        (setq openclaw-chat--pending-delta "")))))

(defun openclaw-chat--stream-append (text)
  "Queue TEXT for the active assistant stream."
  (unless (openclaw-chat--stream-active-p)
    (openclaw-chat--stream-begin openclaw-chat--active-run ""))
  (setq openclaw-chat--pending-delta
        (concat openclaw-chat--pending-delta text))
  (unless openclaw-chat--flush-timer
    (setq openclaw-chat--flush-timer
          (run-at-time openclaw-chat-stream-flush-interval nil
                       #'openclaw-chat--stream-flush))))

(defun openclaw-chat--stream-set-text (text)
  "Replace the active assistant stream text with TEXT."
  (openclaw-chat--stream-flush)
  (when (openclaw-chat--stream-active-p)
    (with-current-buffer openclaw-chat-buffer-name
      (let* ((inhibit-read-only t)
             (start (marker-position (plist-get openclaw-chat--stream-state :start)))
             (end (marker-position (plist-get openclaw-chat--stream-state :end))))
        (delete-region start end)
        (save-excursion
          (goto-char start)
          (insert text)))
      (setf (plist-get openclaw-chat--stream-state :text) text))))

(defun openclaw-chat--stream-finish (&optional final-text note face)
  "Finish the assistant stream.
FINAL-TEXT, when non-nil, replaces streamed text.  NOTE is appended as a
system notice inside the assistant message.  FACE is used for NOTE."
  (openclaw-chat--stream-flush)
  (when (and (openclaw-chat--stream-active-p)
             (stringp final-text)
             (not (string= final-text
                           (or (plist-get openclaw-chat--stream-state :text) ""))))
    (openclaw-chat--stream-set-text final-text))
  (when (openclaw-chat--stream-active-p)
    (with-current-buffer openclaw-chat-buffer-name
      (let ((inhibit-read-only t)
            (end (plist-get openclaw-chat--stream-state :end)))
        (save-excursion
          (goto-char (marker-position end))
          (insert "\n")
          (when (and note (not (string-empty-p note)))
            (openclaw-chat--insert-readonly
             (concat (string-trim-right note) "\n")
             (or face 'openclaw-chat-system-face))))))
    (setq openclaw-chat--stream-state nil
          openclaw-chat--pending-delta "")))

(defun openclaw-chat--handle-chat-event (payload)
  "Handle a chat event PAYLOAD."
  (let* ((session-key (openclaw-chat--aget payload 'sessionKey))
         (current-key (plist-get openclaw-chat--session :key))
         (state (openclaw-chat--aget payload 'state))
         (run-id (openclaw-chat--aget payload 'runId))
         (delta (or (openclaw-chat--aget payload 'deltaText) ""))
         (message (openclaw-chat--aget payload 'message))
         (replace (openclaw-chat-ws--json-true-p
                   (openclaw-chat--aget payload 'replace))))
    (when (and session-key current-key (equal session-key current-key))
      (when (and run-id openclaw-chat--active-run
                 (not (equal run-id openclaw-chat--active-run)))
        (setq state nil))
      (cond
       ((equal state "status")
        (setq openclaw-chat--last-phase
              (or (openclaw-chat--aget payload 'phase) ""))
        (openclaw-chat--set-input-state 'running))
       ((equal state "delta")
        (when (and run-id (not (equal run-id openclaw-chat--active-run)))
          (setq openclaw-chat--active-run run-id))
        (openclaw-chat--set-input-state 'running)
        (cond
         (message
          (openclaw-chat--stream-begin run-id "")
          (openclaw-chat--stream-set-text (openclaw-chat--message-text message)))
         (replace
          (openclaw-chat--stream-begin run-id "")
          (openclaw-chat--stream-set-text delta))
         (t
          (openclaw-chat--stream-append delta)))
        (openclaw-chat--update-header))
       ((equal state "final")
        (openclaw-chat--stream-begin run-id "")
        (let ((stop-reason (openclaw-chat--aget payload 'stopReason)))
          (openclaw-chat--stream-finish
           (and message (openclaw-chat--message-text message))
           (unless (or (null stop-reason) (equal stop-reason "stop"))
             (format "[%s]" stop-reason))
           'openclaw-chat-system-face))
        (setq openclaw-chat--active-run nil
              openclaw-chat--last-phase "")
        (openclaw-chat--set-input-state 'idle))
       ((equal state "aborted")
        (if (openclaw-chat--stream-active-p)
            (openclaw-chat--stream-finish nil "[stopped]"
                                         'openclaw-chat-system-face)
          (openclaw-chat--log-note "[stopped]" 'openclaw-chat-system-face))
        (setq openclaw-chat--active-run nil
              openclaw-chat--last-phase "")
        (openclaw-chat--set-input-state 'idle))
       ((equal state "error")
        (let ((error-message (or (openclaw-chat--aget payload 'errorMessage)
                                 "Run failed")))
          (if (openclaw-chat--stream-active-p)
              (openclaw-chat--stream-finish
               nil (format "[error] %s" error-message) 'openclaw-chat-error-face)
            (openclaw-chat--log-note
             (format "[error] %s" error-message) 'openclaw-chat-error-face)))
        (setq openclaw-chat--active-run nil
              openclaw-chat--last-phase "")
        (openclaw-chat--set-input-state 'error))))))

(defun openclaw-chat--event-handler (event payload)
  "Dispatch Gateway EVENT with PAYLOAD."
  (let ((buffer (get-buffer openclaw-chat-buffer-name)))
    (when (buffer-live-p buffer)
      (with-current-buffer buffer
        (cond
         ((equal event "chat")
          (openclaw-chat--handle-chat-event payload))
         ((equal event "sessions.changed")
          (when (get-buffer-window openclaw-chat-buffer-name)
            (openclaw-chat--schedule-sessions-refresh)))
         ((equal event "socket.drain")
          (let ((session-key (openclaw-chat--aget payload 'sessionKey)))
            (when (equal session-key (plist-get openclaw-chat--session :key))
              (openclaw-chat--log-note
               (format "Session event: %s"
                       (openclaw-chat--aget payload 'reason)))))))))))

(defun openclaw-chat--state-handler (state error)
  "React to connection STATE and ERROR."
  (when (buffer-live-p (get-buffer openclaw-chat-buffer-name))
    (with-current-buffer openclaw-chat-buffer-name
      (openclaw-chat--update-header)
      (cond
       ((eq state 'connected)
        (when openclaw-chat--session
          (openclaw-chat--reload-current)))
       ((eq state 'error)
        (openclaw-chat--set-input-state 'error)
        (when error
          (openclaw-chat--log-note
           (format "Connection error: %s"
                   (openclaw-chat-ws--format-error error))
           'openclaw-chat-error-face)))))))

(defun openclaw-chat--session-label (session)
  "Return a display label for SESSION."
  (or (plist-get session :label)
      (plist-get session :key)
      "session"))

(defun openclaw-chat--fetch-sessions ()
  "Return visible Gateway sessions."
  (let* ((result (openclaw-chat-request-sync
                  "sessions.list"
                  (openclaw-chat-ws--object
                   "limit" 100
                   "sortBy" "activity")))
         (ok (nth 0 result))
         (payload (nth 1 result))
         (error (nth 2 result)))
    (if ok
        (let ((sessions (openclaw-chat--aget payload 'sessions)))
          (or sessions '()))
      (signal 'openclaw-chat-error
              (list (openclaw-chat-ws--format-error error))))))

(defun openclaw-chat--row->session (row)
  "Convert a sessions.list ROW to the local session plist."
  (let ((config (openclaw-chat-session-row->plist row)))
    (list :key (openclaw-chat--aget row 'key)
          :agent-id (openclaw-chat--aget row 'agentId)
          :label (openclaw-chat--aget row 'label)
          :session-id (openclaw-chat--aget row 'sessionId)
          :model-ref (plist-get config :model-ref))))

(defun openclaw-chat--refresh-session-config (&optional session)
  "Re-read SESSION's actual configuration from the Gateway.
SESSION defaults to the current session.  For the current session the
session plist and `openclaw-chat--session-config' are updated from
`sessions.describe', so the header and the config report show what the
Gateway reports rather than what this client requested.  Returns the
config plist, or nil when the read failed."
  (let* ((session (or session openclaw-chat--session))
         (key (plist-get session :key))
         (current (eq session openclaw-chat--session)))
    (when key
      (condition-case err
          (let ((config (openclaw-chat-describe-session key)))
            (when current
              (setq openclaw-chat--session-config config)
              (setf (plist-get openclaw-chat--session :model-ref)
                    (plist-get config :model-ref)
                    (plist-get openclaw-chat--session :agent-id)
                    (or (plist-get config :agent-id)
                        (plist-get openclaw-chat--session :agent-id))
                    (plist-get openclaw-chat--session :session-id)
                    (or (plist-get config :session-id)
                        (plist-get openclaw-chat--session :session-id)))
              (openclaw-chat--update-header))
            config)
        (openclaw-chat-error
         (openclaw-chat--log-note
          (format "Could not read session configuration: %s"
                  (error-message-string err))
          'openclaw-chat-error-face)
         nil)))))

(defun openclaw-chat--agent-choices (roster)
  "Return an alist of (LABEL . AGENT-ID) for ROSTER."
  (mapcar (lambda (agent)
            (cons (format "%s%s"
                          (or (plist-get agent :id) "?")
                          (if (plist-get agent :model-primary)
                              (format "  (%s)" (plist-get agent :model-primary))
                            ""))
                  (plist-get agent :id)))
          (plist-get roster :agents)))

(defun openclaw-chat--read-agent (&optional prompt)
  "Prompt for an agent id and return it, or nil for the Gateway default.
PROMPT overrides the default minibuffer prompt."
  (let* ((roster (openclaw-chat-fetch-agents))
         (choices (openclaw-chat--agent-choices roster))
         (default (or openclaw-chat-default-agent
                      (plist-get roster :default-id)))
         (entries (cons (cons "Gateway default" nil) choices)))
    (unless choices
      (user-error "The Gateway reports no agents; check the Gateway agent roster"))
    (let ((choice (completing-read
                   (or prompt "OpenClaw agent: ")
                   entries nil t nil nil
                   (or (and default
                            (car (cl-find default entries :key #'cdr
                                          :test #'equal)))
                       "Gateway default"))))
      (cdr (assoc choice entries)))))

(defun openclaw-chat--read-model (catalog &optional prompt)
  "Prompt for a model from CATALOG and return its reference, or nil.
PROMPT overrides the default minibuffer prompt.  Nil means the Gateway
default for the selected agent.  Signal `user-error' with a
diagnosable message when the catalog is empty or offers no selectable
model."
  (let* ((models (plist-get catalog :models))
         (choices (openclaw-chat-model-choices models))
         (excluded (openclaw-chat-model-excluded-summary models))
         (entries (cons (cons "Gateway default (agent default)" nil) choices)))
    (cond
     ((null models)
      (user-error
       "The Gateway returned an empty model catalog%s"
       (if (plist-get catalog :refresh-failures)
           (format " (refresh failures: %s)"
                   (mapconcat (lambda (failure)
                                (format "%s/%s"
                                        (or (plist-get failure :acquisition) "?")
                                        (or (plist-get failure :provider) "?")))
                              (plist-get catalog :refresh-failures)
                              ", "))
         "")))
     ((null choices)
      (user-error "No selectable model in the Gateway catalog.  %s" excluded))
     (t
      (unless (string-empty-p excluded)
        (message "OpenClaw: %s" excluded))
      (let* ((default-ref openclaw-chat-default-model)
             (default (or (and default-ref
                               (car (cl-find default-ref choices
                                             :key (lambda (cell)
                                                    (plist-get (cdr cell) :ref))
                                             :test #'equal)))
                          (caar entries)))
             (choice (completing-read (or prompt "OpenClaw model: ")
                                      entries nil t nil nil default)))
        (let ((model (cdr (assoc choice entries))))
          (openclaw-chat-model-ref model)))))))

(defun openclaw-chat--create-session (label agent-id model &optional parent-key fork)
  "Create a session and return (OK PAYLOAD ERROR).
LABEL, AGENT-ID and MODEL are sent only when non-empty; MODEL is a
\"PROVIDER/MODEL\" reference.  PARENT-KEY and FORK request a derived
session that copies the parent transcript."
  (let ((params (openclaw-chat-ws--object "label" label)))
    (when (and agent-id (not (string-empty-p agent-id)))
      (puthash "agentId" agent-id params))
    (when (and model (not (string-empty-p model)))
      (puthash "model" model params))
    (when (and parent-key (not (string-empty-p parent-key)))
      (puthash "parentSessionKey" parent-key params)
      (when fork (puthash "fork" t params)))
    (openclaw-chat-request-sync "sessions.create" params)))

(defun openclaw-chat--report-create (ok payload error requested-model)
  "Report a session creation result and verify REQUESTED-MODEL.
OK, PAYLOAD and ERROR are the `sessions.create' result.  Returns the
session plist when the session exists, else nil.  A model that the
Gateway did not apply is reported as an error, never as a success."
  (if (not ok)
      (progn
        (openclaw-chat--log-note
         (format "Create session failed: %s"
                 (openclaw-chat-ws--format-error error))
         'openclaw-chat-error-face)
        nil)
    (let* ((key (openclaw-chat--aget payload 'key))
           (session (list :key key
                          :agent-id (openclaw-chat--aget
                                     (openclaw-chat--aget payload 'entry)
                                     'agentId)
                          :label (openclaw-chat--aget
                                  (openclaw-chat--aget payload 'entry)
                                  'label)
                          :session-id (openclaw-chat--aget payload 'sessionId))))
      (if (not key)
          (progn
            (openclaw-chat--log-note
             "Create session returned no session key"
             'openclaw-chat-error-face)
            nil)
        (let ((config (openclaw-chat--refresh-session-config session)))
          (when config
            (setf (plist-get session :model-ref) (plist-get config :model-ref)
                  (plist-get session :agent-id)
                  (or (plist-get config :agent-id)
                      (plist-get session :agent-id))
                  (plist-get session :session-id)
                  (or (plist-get config :session-id)
                      (plist-get session :session-id))))
          (when requested-model
            (let ((mismatch (openclaw-chat-model-mismatch requested-model config)))
              (when mismatch
                (openclaw-chat--log-note
                 (format "Model was not applied: %s" mismatch)
                 'openclaw-chat-error-face))))
          session)))))

(defun openclaw-chat--choose-session ()
  "Prompt for a session and return its plist."
  (let* ((sessions (openclaw-chat--fetch-sessions))
         (choices
          (mapcar (lambda (row)
                    (let ((session (openclaw-chat--row->session row)))
                      (cons (format "%s  [%s]  %s  %s"
                                    (openclaw-chat--session-label session)
                                    (or (plist-get session :agent-id) "-")
                                    (or (plist-get session :model-ref) "-")
                                    (plist-get session :key))
                            session)))
                  sessions)))
    (unless choices
      (user-error "No OpenClaw sessions; create one with `openclaw-chat-new-session'"))
    (cdr (assoc (completing-read "OpenClaw session: " choices nil t)
                choices))))

(defun openclaw-chat--open-session (session)
  "Open SESSION in the chat buffer."
  (let ((buffer (openclaw-chat--new-buffer)))
    (with-current-buffer buffer
      (let ((old openclaw-chat--session))
        (when (and old (plist-get old :key)
                   (openclaw-chat-ws-connected-p))
          (openclaw-chat-ws-unsubscribe
           (plist-get old :key) (plist-get old :agent-id))))
      (setq openclaw-chat--session session
            openclaw-chat--session-config nil
            openclaw-chat--history-next-offset nil
            openclaw-chat--history-total nil
            openclaw-chat--history-has-more nil
            openclaw-chat--active-run nil
            openclaw-chat--stream-state nil
            openclaw-chat--pending-delta ""
            openclaw-chat--last-phase nil)
      (openclaw-chat--clear-transcript)
      (openclaw-chat--setup-buffer)
      (openclaw-chat--update-header))
    (when (openclaw-chat-ws-connected-p)
      (openclaw-chat-ws-subscribe (plist-get session :key)
                                  (plist-get session :agent-id))
      (with-current-buffer buffer
        (openclaw-chat--refresh-session-config session))
      (openclaw-chat--load-history buffer session))
    (pop-to-buffer buffer)))

(defun openclaw-chat--load-history (buffer session)
  "Load recent history for SESSION into BUFFER."
  (let* ((params (openclaw-chat-ws--object
                  "sessionKey" (plist-get session :key)
                  "limit" openclaw-chat-history-limit))
         (result (openclaw-chat-request-sync "chat.history" params))
         (ok (nth 0 result))
         (payload (nth 1 result))
         (error (nth 2 result)))
    (if (not ok)
        (with-current-buffer buffer
          (openclaw-chat--set-input-state 'error)
          (openclaw-chat--log-note
           (format "Could not load history: %s"
                   (openclaw-chat-ws--format-error error))
           'openclaw-chat-error-face))
      (with-current-buffer buffer
        (setq openclaw-chat--history-next-offset
              (openclaw-chat--aget payload 'nextOffset)
              openclaw-chat--history-total
              (openclaw-chat--aget payload 'totalMessages)
              openclaw-chat--history-has-more
              (openclaw-chat--aget payload 'hasMore))
        (openclaw-chat--render-history
         (openclaw-chat--aget payload 'messages))
        (let ((in-flight (openclaw-chat--aget payload 'inFlightRun)))
          (if (and in-flight
                   (openclaw-chat--aget in-flight 'text))
              (progn
                (setq openclaw-chat--active-run
                      (openclaw-chat--aget in-flight 'runId))
                (openclaw-chat--set-input-state 'running)
                (openclaw-chat--stream-begin
                 (openclaw-chat--aget in-flight 'runId)
                 (openclaw-chat--aget in-flight 'text)))
            (openclaw-chat--set-input-state 'idle)))
        (openclaw-chat--update-header)))))

(defun openclaw-chat--reload-current ()
  "Reload the current session's history."
  (when openclaw-chat--session
    (openclaw-chat-ws-subscribe
     (plist-get openclaw-chat--session :key)
     (plist-get openclaw-chat--session :agent-id))
    (openclaw-chat--load-history (current-buffer) openclaw-chat--session)))

(defun openclaw-chat--ensure-connected (callback)
  "Call CALLBACK once connected; connect first when necessary."
  (if (openclaw-chat-ws-connected-p)
      (funcall callback)
    (openclaw-chat-connect
     (lambda (ok error)
       (if ok
           (funcall callback)
         (message "OpenClaw: %s" (openclaw-chat-ws--format-error error)))))))

;;;###autoload
(defun openclaw-chat-open ()
  "Open the OpenClaw chat buffer.
Connect to the Gateway first when necessary, then choose a session."
  (interactive)
  (let ((buffer (openclaw-chat--new-buffer)))
    (pop-to-buffer buffer)
    (openclaw-chat--ensure-connected
     (lambda ()
       (with-current-buffer buffer
         (if openclaw-chat--session
             (openclaw-chat--reload-current)
           (let ((session (condition-case nil
                              (openclaw-chat--choose-session)
                            (user-error
                             (call-interactively #'openclaw-chat-new-session)
                             nil))))
             (when session
               (openclaw-chat--open-session session)))))))))

;;;###autoload
(defun openclaw-chat-switch-session ()
  "Switch the chat buffer to another Gateway session."
  (interactive)
  (unless (openclaw-chat-ws-connected-p)
    (user-error "OpenClaw Gateway is not connected"))
  (let ((session (openclaw-chat--choose-session)))
    (openclaw-chat--open-session session)))

;;;###autoload
(defun openclaw-chat-new-session (&optional label agent-id model)
  "Create a new Gateway session with a chosen agent and model.
LABEL defaults to an Emacs-generated name.  AGENT-ID and MODEL are
read from the Gateway: the agent roster comes from `agents.list' and
the model catalog from `models.list' scoped to the chosen agent.  Nil
for either means the Gateway default, which is what
`openclaw-chat-default-agent' and `openclaw-chat-default-model'
preselect.  The created session is verified with `sessions.describe',
so a model the Gateway did not apply is reported instead of assumed."
  (interactive
   (let* ((label (read-string
                  "Session label: "
                  (format "Emacs chat %s"
                          (format-time-string "%Y-%m-%d %H:%M"))))
          (agent (openclaw-chat--read-agent))
          (catalog (openclaw-chat-fetch-models nil agent))
          (model (openclaw-chat--read-model catalog)))
     (list label agent model)))
  (unless (openclaw-chat-ws-connected-p)
    (user-error "OpenClaw Gateway is not connected"))
  (let* ((agent (and agent-id (not (string-empty-p agent-id)) agent-id))
         (requested (and model (not (string-empty-p model)) model))
         (result (openclaw-chat--create-session label agent requested))
         (ok (nth 0 result))
         (payload (nth 1 result))
         (error (nth 2 result)))
    (if (not ok)
        (user-error "Create session failed: %s"
                    (openclaw-chat-ws--format-error error))
      (let ((session (openclaw-chat--report-create ok payload error requested)))
        (unless session
          (user-error "Create session returned no usable session"))
        (openclaw-chat--open-session session)
        (message "Created OpenClaw session %s (agent %s, model %s)"
                 (plist-get session :key)
                 (or (plist-get session :agent-id) "Gateway default")
                 (or (plist-get session :model-ref) "Gateway default"))))))

;;;###autoload
(defun openclaw-chat-set-model (&optional model)
  "Change the model of the current session and verify the result.
MODEL is a \"PROVIDER/MODEL\" reference; nil prompts from the catalog
scoped to this session, and the \"Gateway default\" entry clears the
session override.  The change is applied with `sessions.patch' and
then re-read with `sessions.describe'.  When the Gateway refuses the
change, or does not report the requested model, the failure is shown
and `openclaw-chat-derive-session' is offered as the safe alternative;
this command never reports a switch that did not happen."
  (interactive
   (list (openclaw-chat--read-model
          (openclaw-chat-fetch-models
           (plist-get openclaw-chat--session :key)
           (plist-get openclaw-chat--session :agent-id))
          "OpenClaw model for this session: ")))
  (unless (openclaw-chat-ws-connected-p)
    (user-error "OpenClaw Gateway is not connected"))
  (let* ((session openclaw-chat--session)
         (key (plist-get session :key))
         (agent (plist-get session :agent-id))
         (requested (and model (not (string-empty-p model)) model)))
    (unless key
      (user-error "No OpenClaw session selected"))
    (let ((config (openclaw-chat--refresh-session-config session)))
      (when (and config (eq (plist-get config :selection-locked) t))
        (user-error
         "Model selection is locked for this session; use `openclaw-chat-derive-session'")))
    (let* ((config openclaw-chat--session-config)
           (result (openclaw-chat-patch-session-model
                    key agent requested (plist-get config :session-id)))
           (ok (nth 0 result))
           (error (nth 2 result)))
      (if (not ok)
          (progn
            (openclaw-chat--log-note
             (format "Model change refused: %s. The session still uses %s; use `openclaw-chat-derive-session' for a new session with the requested model."
                     (openclaw-chat-ws--format-error error)
                     (or (plist-get openclaw-chat--session :model-ref)
                         "the previous model"))
             'openclaw-chat-error-face)
            (user-error "Model change refused: %s"
                        (openclaw-chat-ws--format-error error)))
        (let* ((after (openclaw-chat--refresh-session-config session))
               (mismatch (and requested
                              (openclaw-chat-model-mismatch requested after))))
          (if mismatch
              (progn
                (openclaw-chat--log-note
                 (format "Model change not confirmed: %s" mismatch)
                 'openclaw-chat-error-face)
                (user-error "Model change not confirmed: %s" mismatch))
            (openclaw-chat--log-note
             (format "Model is now %s"
                     (or (plist-get after :model-ref)
                         "the Gateway default")))
            (message "OpenClaw model is now %s"
                     (or (plist-get after :model-ref)
                         "the Gateway default"))))))))

;;;###autoload
(defun openclaw-chat-derive-session (&optional label agent-id model fork)
  "Create a new session with a chosen agent and model.
LABEL, AGENT-ID and MODEL default to interactive prompts; nil for
AGENT-ID or MODEL means the Gateway default.  This is the safe path
when the current session cannot switch model or agent: the current
session is left untouched and a new session is created.  When FORK is
non-nil, the new session copies the current transcript through
`sessions.create' with `fork'.  The result is verified with
`sessions.describe'."
  (interactive
   (let* ((current openclaw-chat--session)
          (label (read-string
                  "New session label: "
                  (format "%s (derived)"
                          (or (plist-get current :label)
                              (plist-get current :key)
                              "Emacs chat"))))
          (agent (openclaw-chat--read-agent "OpenClaw agent for the new session: "))
          (catalog (openclaw-chat-fetch-models nil agent))
          (model (openclaw-chat--read-model catalog))
          (fork (and (plist-get current :key)
                     (y-or-n-p "Copy the current transcript into the new session? "))))
     (list label agent model fork)))
  (unless (openclaw-chat-ws-connected-p)
    (user-error "OpenClaw Gateway is not connected"))
  (let* ((current openclaw-chat--session)
         (parent (plist-get current :key))
         (agent (and agent-id (not (string-empty-p agent-id)) agent-id))
         (requested (and model (not (string-empty-p model)) model))
         (result (openclaw-chat--create-session
                  label agent requested (and fork parent) fork))
         (ok (nth 0 result))
         (payload (nth 1 result))
         (error (nth 2 result)))
    (if (not ok)
        (user-error "Derive session failed: %s"
                    (openclaw-chat-ws--format-error error))
      (let ((session (openclaw-chat--report-create ok payload error requested)))
        (unless session
          (user-error "Derive session returned no usable session"))
        (openclaw-chat--open-session session)
        (message "Created derived session %s (agent %s, model %s); the previous session is unchanged"
                 (plist-get session :key)
                 (or (plist-get session :agent-id) "Gateway default")
                 (or (plist-get session :model-ref) "Gateway default"))))))

;;;###autoload
(defun openclaw-chat-show-config ()
  "Show the configuration the Gateway reports for the current session.
The report comes from `sessions.describe' and, when available, the
model catalog scoped to this session.  It shows the agent, the model
actually in use, whether it is a session override, and any catalog
diagnostics.  No provider endpoint, credential or account locator is
included."
  (interactive)
  (unless (openclaw-chat-ws-connected-p)
    (user-error "OpenClaw Gateway is not connected"))
  (let ((key (plist-get openclaw-chat--session :key)))
    (unless key
      (user-error "No OpenClaw session selected"))
    (let ((config (openclaw-chat--refresh-session-config)))
      (unless config
        (user-error "Could not read the session configuration"))
      (let ((catalog (condition-case nil
                         (openclaw-chat-fetch-models
                          key (plist-get config :agent-id))
                       (openclaw-chat-error nil))))
        (openclaw-chat--log-note
         (mapconcat #'identity
                    (openclaw-chat-session-config-lines config catalog)
                    "\n"))))))


;;;###autoload
(defun openclaw-chat-send ()
  "Send the text in the compose area to the current session."
  (interactive)
  (unless (openclaw-chat--chat-buffer-p)
    (user-error "Not in an OpenClaw chat buffer"))
  (unless (openclaw-chat-ws-connected-p)
    (user-error "OpenClaw Gateway is not connected"))
  (unless (plist-get openclaw-chat--session :key)
    (user-error "No OpenClaw session selected"))
  (let* ((start (marker-position openclaw-chat--input-start))
         (text (string-trim
                (buffer-substring-no-properties start (point-max)))))
    (when (string-empty-p text)
      (user-error "Message is empty"))
    (let ((inhibit-read-only t))
      (delete-region start (point-max))
      (goto-char start))
    (let ((inhibit-read-only t))
      (save-excursion
        (goto-char (openclaw-chat--transcript-insert-point))
        (openclaw-chat--insert-message
         "user" text (* (float-time) 1000))))
    (setq openclaw-chat--active-run nil)
    (openclaw-chat--set-input-state 'sending)
    (openclaw-chat-request
     "chat.send"
     (openclaw-chat-ws--object
      "sessionKey" (plist-get openclaw-chat--session :key)
      "message" text
      "idempotencyKey" (format "%x-%x" (random (expt 2 32))
                               (random (expt 2 32))))
     (lambda (ok payload error)
       (if ok
           (with-current-buffer openclaw-chat-buffer-name
             (setq openclaw-chat--active-run
                   (or (openclaw-chat--aget payload 'runId)
                       openclaw-chat--active-run))
             (openclaw-chat--set-input-state
              (if openclaw-chat--active-run 'running 'sending)))
         (with-current-buffer openclaw-chat-buffer-name
           (openclaw-chat--set-input-state 'error)
           (openclaw-chat--log-note
            (format "Send failed: %s"
                    (openclaw-chat-ws--format-error error))
            'openclaw-chat-error-face)))))
    (openclaw-chat--update-header)))

;;;###autoload
(defun openclaw-chat-stop ()
  "Stop the active run in the current session."
  (interactive)
  (unless (openclaw-chat-ws-connected-p)
    (user-error "OpenClaw Gateway is not connected"))
  (unless (plist-get openclaw-chat--session :key)
    (user-error "No OpenClaw session selected"))
  (let ((params (openclaw-chat-ws--object
                 "sessionKey" (plist-get openclaw-chat--session :key))))
    (when openclaw-chat--active-run
      (puthash "runId" openclaw-chat--active-run params)
      (openclaw-chat--set-input-state 'stopping))
    (let* ((result (openclaw-chat-request-sync "chat.abort" params))
           (ok (nth 0 result))
           (payload (nth 1 result))
           (error (nth 2 result)))
      (if ok
          (progn
            (unless (openclaw-chat-ws--json-true-p
                     (openclaw-chat--aget payload 'aborted))
              (openclaw-chat--set-input-state 'idle))
            (message "OpenClaw: %s"
                     (if (openclaw-chat-ws--json-true-p
                          (openclaw-chat--aget payload 'aborted))
                         "stop requested"
                       "no active run")))
        (openclaw-chat--set-input-state 'error)
        (message "OpenClaw stop failed: %s"
                 (openclaw-chat-ws--format-error error))))))

;;;###autoload
(defun openclaw-chat-reconnect ()
  "Reconnect to the Gateway and reload the current session."
  (interactive)
  (openclaw-chat-disconnect)
  (openclaw-chat-connect
   (lambda (ok error)
     (if ok
         (when (buffer-live-p (get-buffer openclaw-chat-buffer-name))
           (with-current-buffer openclaw-chat-buffer-name
             (openclaw-chat--reload-current)))
       (message "OpenClaw reconnect failed: %s"
                (openclaw-chat-ws--format-error error))))))

;;;###autoload
(defun openclaw-chat-refresh ()
  "Refresh the current session transcript.
When the Gateway is disconnected, reconnect before reloading the session."
  (interactive)
  (if (openclaw-chat-ws-connected-p)
      (if openclaw-chat--session
          (progn
            (message "OpenClaw: refreshing session…")
            (openclaw-chat--reload-current))
        (user-error "No OpenClaw session selected"))
    (openclaw-chat-reconnect)))

;;;###autoload
(defun openclaw-chat-load-older ()
  "Load older messages into the current transcript."
  (interactive)
  (unless (plist-get openclaw-chat--session :key)
    (user-error "No OpenClaw session selected"))
  (unless openclaw-chat--history-next-offset
    (user-error "No older history available"))
  (let* ((params (openclaw-chat-ws--object
                  "sessionKey" (plist-get openclaw-chat--session :key)
                  "limit" openclaw-chat-history-limit
                  "offset" openclaw-chat--history-next-offset))
         (result (openclaw-chat-request-sync "chat.history" params))
         (ok (nth 0 result))
         (payload (nth 1 result))
         (error (nth 2 result)))
    (if (not ok)
        (message "OpenClaw history failed: %s"
                 (openclaw-chat-ws--format-error error))
      (let ((messages (openclaw-chat--aget payload 'messages)))
        (with-current-buffer openclaw-chat-buffer-name
          (let ((inhibit-read-only t))
            (save-excursion
              (goto-char (point-min))
              (dolist (message messages)
                (let ((role (openclaw-chat--aget message 'role))
                      (text (openclaw-chat--message-text message))
                      (timestamp (openclaw-chat--aget message 'timestamp)))
                  (when (and (stringp role) (not (string-empty-p text)))
                    (openclaw-chat--insert-message role text timestamp)))))
            (setq openclaw-chat--history-next-offset
                  (openclaw-chat--aget payload 'nextOffset)
                  openclaw-chat--history-has-more
                  (openclaw-chat--aget payload 'hasMore))))
        (message "Loaded %d older message(s)" (length messages))))))

;;;###autoload
(defun openclaw-chat-status ()
  "Show OpenClaw connection and session status."
  (interactive)
  (let ((server (openclaw-chat-ws-server))
        (session openclaw-chat--session))
    (message "OpenClaw: %s | gateway %s | session %s | agent %s | model %s | input %s | run %s | scopes %s"
             (openclaw-chat-ws-state)
             (or (openclaw-chat--aget server 'version) "?")
             (or (plist-get session :key) "-")
             (or (plist-get session :agent-id) "-")
             (or (plist-get session :model-ref) "-")
             (openclaw-chat--input-state-label)
             (or openclaw-chat--active-run "-")
             (mapconcat #'identity (or (openclaw-chat-ws-scopes) '()) ","))))

;;;###autoload
(defun openclaw-chat-diagnose ()
  "Show a diagnostic report for the OpenClaw connection."
  (interactive)
  (let ((buffer (get-buffer-create "*OpenClaw Chat Diagnostics*"))
        (server (openclaw-chat-ws-server))
        (connection openclaw-chat-ws--connection))
    (with-current-buffer buffer
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert (format "OpenClaw chat diagnostics\n\n"))
        (insert (format "Time: %s\n" (format-time-string "%Y-%m-%d %H:%M:%S")))
        (insert (format "Gateway URL: %s\n" (openclaw-chat-auth-gateway-url)))
        (insert (format "State: %s\n" (openclaw-chat-ws-state)))
        (insert (format "Server: %s\n" (or (openclaw-chat--aget server 'version) "?")))
        (insert (format "Commit: %s\n" (or (openclaw-chat--aget server 'commit) "?")))
        (insert (format "Scopes: %s\n"
                        (mapconcat #'identity (or (openclaw-chat-ws-scopes) '()) ",")))
        (insert (format "Session: %s\n" (or (plist-get openclaw-chat--session :key) "-")))
        (insert (format "Agent: %s\n" (or (plist-get openclaw-chat--session :agent-id) "-")))
        (insert (format "Model: %s\n" (or (plist-get openclaw-chat--session :model-ref) "-")))
        (insert (format "models.list advertised: %s\n"
                        (if (openclaw-chat-ws-method-available-p "models.list")
                            "yes" "no")))
        (insert (format "agents.list advertised: %s\n"
                        (if (openclaw-chat-ws-method-available-p "agents.list")
                            "yes" "no")))
        (insert (format "sessions.patch advertised: %s\n"
                        (if (openclaw-chat-ws-method-available-p "sessions.patch")
                            "yes" "no")))
        (insert (format "session-scoped-model-catalog: %s\n"
                        (if (openclaw-chat-ws-capability-p
                             "session-scoped-model-catalog")
                            "yes" "no")))
        (insert (format "Active run: %s\n" (or openclaw-chat--active-run "-")))
        (insert (format "Last error: %s\n"
                        (if (and connection
                                 (openclaw-chat-connection-last-error connection))
                            (openclaw-chat-ws--format-error
                             (openclaw-chat-connection-last-error connection))
                          "-")))
        (insert (format "Log buffer: %s\n"
                        (if (get-buffer "*OpenClaw Chat Log*") "yes" "no")))
        (goto-char (point-min))
        (special-mode)))
    (pop-to-buffer buffer)))

(defun openclaw-chat-bury ()
  "Bury the chat buffer and return to the previous buffer."
  (interactive)
  (bury-buffer))

;;;###autoload
(defun openclaw-chat-disconnect ()
  "Disconnect from the OpenClaw Gateway."
  (interactive)
  (openclaw-chat-ws-disconnect))

;;; Session list

(defvar openclaw-chat-sessions-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map tabulated-list-mode-map)
    (define-key map (kbd "RET") #'openclaw-chat-sessions-open)
    (define-key map (kbd "C-m") #'openclaw-chat-sessions-open)
    (define-key map (kbd "TAB") #'openclaw-chat-sessions-open)
    (define-key map (kbd "o") #'openclaw-chat-sessions-open)
    (define-key map (kbd "n") #'openclaw-chat-new-session)
    (define-key map (kbd "g") #'openclaw-chat-sessions-refresh)
    (define-key map (kbd "r") #'openclaw-chat-sessions-refresh)
    (define-key map (kbd "b") #'openclaw-chat-sessions-back)
    (define-key map (kbd "q") #'openclaw-chat-sessions-back)
    (define-key map [escape] #'openclaw-chat-sessions-back)
    (define-key map (vector ?\e) #'openclaw-chat-sessions-back)
    (define-key map (kbd "?") #'openclaw-chat-sessions-help)
    map)
  "Keymap for `openclaw-chat-sessions-mode'.")

(define-derived-mode openclaw-chat-sessions-mode tabulated-list-mode
  "OpenClaw Sessions"
  "Major mode for listing OpenClaw sessions."
  (setq tabulated-list-format
        [("Label" 30 t)
         ("Agent" 10 t)
         ("Model" 30 t)
         ("Current" 8 nil)
         ("Active" 8 t)
         ("Updated" 20 t)])
  (setq tabulated-list-padding 2)
  (tabulated-list-init-header)
  (setq-local openclaw-chat--sessions-status "Use RET to enter a session")
  (setq-local header-line-format
              '(:eval (openclaw-chat--sessions-header-line)))
  (openclaw-chat--setup-evil-sessions-keymap))

(easy-menu-define openclaw-chat-mode-menu openclaw-chat-mode-map
  "Menu for `openclaw-chat-mode'."
  '("OpenClaw"
    ["Open session list" openclaw-chat-list-sessions]
    ["Switch session" openclaw-chat-switch-session]
    ["New session" openclaw-chat-new-session]
    ["Refresh current session" openclaw-chat-refresh]
    ["Send input" openclaw-chat-send]
    ["Stop run" openclaw-chat-stop]
    ["Back / bury chat" openclaw-chat-bury]
    ["Diagnostics" openclaw-chat-diagnose]
    ["Describe commands" describe-mode]))

(easy-menu-define openclaw-chat-sessions-menu openclaw-chat-sessions-mode-map
  "Menu for `openclaw-chat-sessions-mode'."
  '("OpenClaw Sessions"
    ["Enter session" openclaw-chat-sessions-open]
    ["Refresh list" openclaw-chat-sessions-refresh]
    ["New session" openclaw-chat-new-session]
    ["Back" openclaw-chat-sessions-back]
    ["Describe commands" openclaw-chat-sessions-help]))

(defun openclaw-chat--sessions-current-key ()
  "Return the key of the session open in the chat buffer, if any."
  (let ((buffer (get-buffer openclaw-chat-buffer-name)))
    (when (buffer-live-p buffer)
      (with-current-buffer buffer
        (plist-get openclaw-chat--session :key)))))

(defun openclaw-chat--sessions-header-line ()
  "Return navigation and refresh guidance for the session list."
  (format
   " OpenClaw sessions · %s │ RET/C-m/TAB enter · o open · b/q/ESC back · g/r refresh · n new · ? help │ columns Label / Agent / Model / Current / Active / Updated"
   openclaw-chat--sessions-status))

(defun openclaw-chat--sessions-entries (sessions)
  "Build tabulated-list entries for SESSIONS."
  (let ((current-key (openclaw-chat--sessions-current-key)))
    (mapcar
     (lambda (row)
       (let ((session (openclaw-chat--row->session row))
             (updated (openclaw-chat--aget row 'updatedAt)))
         (list (plist-get session :key)
               (vector (openclaw-chat--session-label session)
                       (or (plist-get session :agent-id) "-")
                       (or (plist-get session :model-ref) "-")
                       (if (equal current-key (plist-get session :key)) "yes" "")
                       (if (openclaw-chat-ws--json-true-p
                            (openclaw-chat--aget row 'hasActiveRun))
                           "yes" "")
                       (if (numberp updated)
                           (format-time-string "%Y-%m-%d %H:%M"
                                               (seconds-to-time (/ updated 1000.0)))
                         "")))))
     sessions)))

(defun openclaw-chat--refresh-sessions-buffer (&optional buffer)
  "Refresh the session list in BUFFER without switching windows."
  (let ((buffer (or buffer (get-buffer "*OpenClaw Sessions*")))
        sessions
        error-message)
    (condition-case err
        (setq sessions (openclaw-chat--fetch-sessions))
      (error
       (setq error-message (error-message-string err))))
    (when (buffer-live-p buffer)
      (with-current-buffer buffer
        (if error-message
            (setq openclaw-chat--sessions-status
                  (format "Refresh failed: %s" error-message))
          (setq openclaw-chat--sessions-rows sessions
                tabulated-list-entries (openclaw-chat--sessions-entries sessions)
                openclaw-chat--sessions-status
                (format "%d session(s) · refreshed %s"
                        (length sessions)
                        (format-time-string "%H:%M")))
          (tabulated-list-print t))
        (force-mode-line-update t)))
    (if error-message
        (message "OpenClaw session refresh failed: %s" error-message)
      (message "OpenClaw: refreshed %d session(s)" (length sessions)))))

;;;###autoload
(defun openclaw-chat-list-sessions ()
  "List OpenClaw sessions in a tabulated buffer."
  (interactive)
  (unless (openclaw-chat-ws-connected-p)
    (user-error "OpenClaw Gateway is not connected"))
  (let ((buffer (get-buffer-create "*OpenClaw Sessions*")))
    (with-current-buffer buffer
      (openclaw-chat-sessions-mode))
    (pop-to-buffer buffer)
    (openclaw-chat--refresh-sessions-buffer buffer)))

(defun openclaw-chat-sessions-refresh ()
  "Refresh the visible OpenClaw session list."
  (interactive)
  (unless (openclaw-chat-ws-connected-p)
    (user-error "OpenClaw Gateway is not connected"))
  (openclaw-chat--refresh-sessions-buffer (current-buffer)))

(defun openclaw-chat-sessions-back ()
  "Return from the session list to the previous buffer."
  (interactive)
  (quit-window))

(defun openclaw-chat-sessions-help ()
  "Show the session list key bindings."
  (interactive)
  (describe-mode))

(defun openclaw-chat-sessions-open ()
  "Open the session at point."
  (interactive)
  (let* ((key (tabulated-list-get-id))
         (row (cl-find key openclaw-chat--sessions-rows
                       :key (lambda (r) (openclaw-chat--aget r 'key))
                       :test #'equal)))
    (unless row (user-error "No session at point"))
    (openclaw-chat--ensure-connected
     (lambda ()
       (openclaw-chat--open-session (openclaw-chat--row->session row))))))

(defun openclaw-chat--schedule-sessions-refresh ()
  "Refresh the session list after a short debounce."
  (unless openclaw-chat--sessions-refresh-timer
    (setq openclaw-chat--sessions-refresh-timer
          (run-at-time
           0.5 nil
           (lambda ()
             (setq openclaw-chat--sessions-refresh-timer nil)
             (when (buffer-live-p (get-buffer "*OpenClaw Sessions*"))
               (condition-case nil
                   (openclaw-chat--refresh-sessions-buffer)
                 (error nil))))))))

(defun openclaw-chat--setup-evil-chat-keymap ()
  "Install Evil state bindings in the chat major-mode map, if available."
  (when (fboundp 'evil-define-key*)
    (evil-define-key* 'normal openclaw-chat-mode-map
      (kbd "C-c C-c") #'openclaw-chat-send
      (kbd "C-c C-s") #'openclaw-chat-stop
      (kbd "C-c C-n") #'openclaw-chat-new-session
      (kbd "C-c C-o") #'openclaw-chat-switch-session
      (kbd "C-c C-l") #'openclaw-chat-list-sessions
      (kbd "C-c C-r") #'openclaw-chat-refresh
      (kbd "C-c C-b") #'openclaw-chat-bury)
    (evil-define-key* 'insert openclaw-chat-mode-map
      (kbd "C-c C-c") #'openclaw-chat-send
      (kbd "C-c C-s") #'openclaw-chat-stop)))

(defun openclaw-chat--setup-evil-sessions-keymap ()
  "Install Evil state bindings in the session list map, if available."
  (when (fboundp 'evil-define-key*)
    (evil-define-key* 'normal openclaw-chat-sessions-mode-map
      (kbd "RET") #'openclaw-chat-sessions-open
      (kbd "C-m") #'openclaw-chat-sessions-open
      (kbd "TAB") #'openclaw-chat-sessions-open
      (kbd "o") #'openclaw-chat-sessions-open
      (kbd "n") #'openclaw-chat-new-session
      (kbd "g") #'openclaw-chat-sessions-refresh
      (kbd "r") #'openclaw-chat-sessions-refresh
      (kbd "b") #'openclaw-chat-sessions-back
      (kbd "q") #'openclaw-chat-sessions-back
      [escape] #'openclaw-chat-sessions-back
      (vector ?\e) #'openclaw-chat-sessions-back
      (kbd "?") #'openclaw-chat-sessions-help)))

(define-derived-mode openclaw-chat-mode text-mode "OpenClaw"
  "Major mode for chatting with an OpenClaw Gateway.

\\{openclaw-chat-mode-map}"
  (setq-local buffer-read-only nil)
  (setq-local truncate-lines nil)
  (setq-local word-wrap t)
  (setq-local header-line-format '(:eval openclaw-chat--header))
  (visual-line-mode 1)
  (setq-local openclaw-chat--session nil
              openclaw-chat--session-config nil
              openclaw-chat--history-next-offset nil
              openclaw-chat--history-total nil
              openclaw-chat--history-has-more nil
              openclaw-chat--active-run nil
              openclaw-chat--stream-state nil
              openclaw-chat--pending-delta ""
              openclaw-chat--last-phase nil
              openclaw-chat--input-state 'idle
              openclaw-chat--input-separator-start nil
              openclaw-chat--input-separator-end nil)
  (openclaw-chat--setup-evil-chat-keymap))

;; Install protocol callbacks after all functions are defined.
(setq openclaw-chat-ws-event-handler #'openclaw-chat--event-handler
      openclaw-chat-ws-state-handler #'openclaw-chat--state-handler)

(provide 'openclaw-chat-ui)
;;; openclaw-chat-ui.el ends here
