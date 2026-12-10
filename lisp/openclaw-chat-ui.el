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
(require 'openclaw-chat-auth)
(require 'openclaw-chat-ws)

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
  "Current session plist: :key, :agent-id, :label, :session-id.")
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
(defvar openclaw-chat--sessions-refresh-timer nil)
(defvar openclaw-chat--sessions-rows nil)

(defvar openclaw-chat-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c C-c") #'openclaw-chat-send)
    (define-key map (kbd "C-c C-s") #'openclaw-chat-stop)
    (define-key map (kbd "C-c C-n") #'openclaw-chat-new-session)
    (define-key map (kbd "C-c C-o") #'openclaw-chat-switch-session)
    (define-key map (kbd "C-c C-l") #'openclaw-chat-list-sessions)
    (define-key map (kbd "C-c C-p") #'openclaw-chat-load-older)
    (define-key map (kbd "C-c C-r") #'openclaw-chat-reconnect)
    (define-key map (kbd "C-c C-d") #'openclaw-chat-diagnose)
    (define-key map (kbd "C-c C-q") #'openclaw-chat-bury)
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
    (openclaw-chat--insert-readonly
     "── Input (C-c C-c send, C-c C-s stop) ──\n"
     'openclaw-chat-input-face)
    (setq-local openclaw-chat--input-start (point-marker))
    (set-marker-insertion-type openclaw-chat--input-start nil))
  (goto-char (point-max)))

(defun openclaw-chat--new-buffer ()
  "Create or return the chat buffer."
  (let ((buffer (get-buffer openclaw-chat-buffer-name)))
    (unless (buffer-live-p buffer)
      (setq buffer (get-buffer-create openclaw-chat-buffer-name))
      (with-current-buffer buffer
        (openclaw-chat-mode)
        (openclaw-chat--setup-buffer)
        (setq-local openclaw-chat--header "OpenClaw: disconnected")))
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
           (run (if openclaw-chat--active-run
                    (format "run %s" (truncate-string-to-width openclaw-chat--active-run 8 nil nil t))
                  "idle"))
           (phase (or openclaw-chat--last-phase "")))
      (setq openclaw-chat--header
            (concat
             (propertize (format " OpenClaw %s " state-text) 'face state-face)
             (propertize "│ " 'face 'shadow)
             (format "%s" label)
             (when agent (format " (%s)" agent))
             (propertize " │ " 'face 'shadow)
             (format "%s" run)
             (when (not (string-empty-p phase))
               (format " │ %s" phase)))))))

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
         (replace (openclaw-chat--aget payload 'replace)))
    (when (and session-key current-key (equal session-key current-key))
      (when (and run-id openclaw-chat--active-run
                 (not (equal run-id openclaw-chat--active-run)))
        (setq state nil))
      (cond
       ((equal state "status")
        (setq openclaw-chat--last-phase
              (or (openclaw-chat--aget payload 'phase) ""))
        (openclaw-chat--update-header))
       ((equal state "delta")
        (when (and run-id (not (equal run-id openclaw-chat--active-run)))
          (setq openclaw-chat--active-run run-id))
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
        (openclaw-chat--update-header))
       ((equal state "aborted")
        (if (openclaw-chat--stream-active-p)
            (openclaw-chat--stream-finish nil "[stopped]"
                                         'openclaw-chat-system-face)
          (openclaw-chat--log-note "[stopped]" 'openclaw-chat-system-face))
        (setq openclaw-chat--active-run nil
              openclaw-chat--last-phase "")
        (openclaw-chat--update-header))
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
        (openclaw-chat--update-header))))))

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
  (list :key (openclaw-chat--aget row 'key)
        :agent-id (openclaw-chat--aget row 'agentId)
        :label (openclaw-chat--aget row 'label)
        :session-id (openclaw-chat--aget row 'sessionId)))

(defun openclaw-chat--choose-session ()
  "Prompt for a session and return its plist."
  (let* ((sessions (openclaw-chat--fetch-sessions))
         (choices
          (mapcar (lambda (row)
                    (let ((session (openclaw-chat--row->session row)))
                      (cons (format "%s  [%s]  %s"
                                    (openclaw-chat--session-label session)
                                    (or (plist-get session :agent-id) "-")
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
          (when (and in-flight
                     (openclaw-chat--aget in-flight 'text))
            (openclaw-chat--stream-begin
             (openclaw-chat--aget in-flight 'runId)
             (openclaw-chat--aget in-flight 'text))))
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
(defun openclaw-chat-new-session (&optional label agent-id)
  "Create a new Gateway session.
LABEL defaults to an Emacs-generated name; AGENT-ID defaults to
`openclaw-chat-default-agent'."
  (interactive
   (list (read-string "Session label: "
                      (format "Emacs chat %s" (format-time-string "%Y-%m-%d %H:%M")))
         (when (or current-prefix-arg openclaw-chat-default-agent)
           (read-string "Agent id (empty for Gateway default): "
                        (or openclaw-chat-default-agent "")))))
  (unless (openclaw-chat-ws-connected-p)
    (user-error "OpenClaw Gateway is not connected"))
  (let* ((agent (and agent-id (not (string-empty-p agent-id)) agent-id))
         (params (openclaw-chat-ws--object "label" label))
         (result
          (progn
            (when agent
              (puthash "agentId" agent params))
            (openclaw-chat-request-sync "sessions.create" params)))
         (ok (nth 0 result))
         (payload (nth 1 result))
         (error (nth 2 result)))
    (if (not ok)
        (user-error "Create session failed: %s"
                    (openclaw-chat-ws--format-error error))
      (let ((session (list :key (openclaw-chat--aget payload 'key)
                           :agent-id (or agent
                                         (openclaw-chat--aget
                                          (openclaw-chat--aget payload 'entry)
                                          'agentId))
                           :label label
                           :session-id (openclaw-chat--aget payload 'sessionId))))
        (openclaw-chat--open-session session)
        (message "Created OpenClaw session %s" (plist-get session :key))))))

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
             (openclaw-chat--update-header))
         (with-current-buffer openclaw-chat-buffer-name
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
      (puthash "runId" openclaw-chat--active-run params))
    (let* ((result (openclaw-chat-request-sync "chat.abort" params))
           (ok (nth 0 result))
           (payload (nth 1 result))
           (error (nth 2 result)))
      (if ok
          (message "OpenClaw: %s"
                   (if (openclaw-chat--aget payload 'aborted)
                       "stop requested"
                     "no active run"))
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
    (message "OpenClaw: %s | gateway %s | session %s | run %s | scopes %s"
             (openclaw-chat-ws-state)
             (or (openclaw-chat--aget server 'version) "?")
             (or (plist-get session :key) "-")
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
  "Bury the chat buffer."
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
    (define-key map (kbd "n") #'openclaw-chat-new-session)
    (define-key map (kbd "g") #'openclaw-chat-list-sessions)
    (define-key map (kbd "q") #'quit-window)
    map)
  "Keymap for `openclaw-chat-sessions-mode'.")

(define-derived-mode openclaw-chat-sessions-mode tabulated-list-mode
  "OpenClaw Sessions"
  "Major mode for listing OpenClaw sessions."
  (setq tabulated-list-format
        [("Label" 40 t)
         ("Agent" 10 t)
         ("Active" 8 t)
         ("Updated" 20 t)])
  (setq tabulated-list-padding 2)
  (tabulated-list-init-header))

(defun openclaw-chat--sessions-entries (sessions)
  "Build tabulated-list entries for SESSIONS."
  (mapcar
   (lambda (row)
     (let ((session (openclaw-chat--row->session row))
           (updated (openclaw-chat--aget row 'updatedAt)))
       (list (plist-get session :key)
             (vector (openclaw-chat--session-label session)
                     (or (plist-get session :agent-id) "-")
                     (if (openclaw-chat--aget row 'hasActiveRun) "yes" "")
                     (if (numberp updated)
                         (format-time-string "%Y-%m-%d %H:%M"
                                             (seconds-to-time (/ updated 1000.0)))
                       "")))))
   sessions))

(defun openclaw-chat--refresh-sessions-buffer (&optional buffer)
  "Refresh the session list in BUFFER without switching windows."
  (let* ((buffer (or buffer (get-buffer "*OpenClaw Sessions*")))
         (sessions (openclaw-chat--fetch-sessions)))
    (with-current-buffer buffer
      (setq openclaw-chat--sessions-rows sessions
            tabulated-list-entries (openclaw-chat--sessions-entries sessions))
      (tabulated-list-print t))))

;;;###autoload
(defun openclaw-chat-list-sessions ()
  "List OpenClaw sessions in a tabulated buffer."
  (interactive)
  (unless (openclaw-chat-ws-connected-p)
    (user-error "OpenClaw Gateway is not connected"))
  (let ((buffer (get-buffer-create "*OpenClaw Sessions*")))
    (with-current-buffer buffer
      (openclaw-chat-sessions-mode))
    (openclaw-chat--refresh-sessions-buffer buffer)
    (pop-to-buffer buffer)))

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

;;; Mode

(define-derived-mode openclaw-chat-mode text-mode "OpenClaw"
  "Major mode for chatting with an OpenClaw Gateway.

\\{openclaw-chat-mode-map}"
  (setq-local buffer-read-only nil)
  (setq-local truncate-lines nil)
  (setq-local word-wrap t)
  (setq-local header-line-format '(:eval openclaw-chat--header))
  (visual-line-mode 1)
  (setq-local openclaw-chat--session nil
              openclaw-chat--history-next-offset nil
              openclaw-chat--history-total nil
              openclaw-chat--history-has-more nil
              openclaw-chat--active-run nil
              openclaw-chat--stream-state nil
              openclaw-chat--pending-delta ""
              openclaw-chat--last-phase nil))

;; Install protocol callbacks after all functions are defined.
(setq openclaw-chat-ws-event-handler #'openclaw-chat--event-handler
      openclaw-chat-ws-state-handler #'openclaw-chat--state-handler)

(provide 'openclaw-chat-ui)
;;; openclaw-chat-ui.el ends here
