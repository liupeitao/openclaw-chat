;;; ui-smoke.el --- GUI/TUI smoke test for openclaw-chat -*- lexical-binding: t; -*-

;; Copyright (C) 2026 The openclaw-chat Authors

;;; Commentary:

;; Drives an interactive Emacs (GUI or TUI) through a real Gateway session
;; without blocking redisplay: each step runs from an idle timer.  Writes the
;; final buffer text to OPENCLAW_CHAT_UI_OUT and exits.
;;
;; Usage:
;;   OPENCLAW_CHAT_UI_OUT=/tmp/ui.txt emacs -Q -nw \
;;     -L lisp -L .test-packages/websocket-* -l test/ui/ui-smoke.el

;;; Code:

(require 'openclaw-chat)

(defvar openclaw-chat-ui-state 'connect)
(defvar openclaw-chat-ui-deadline (+ (float-time) 120))
(defvar openclaw-chat-ui-session nil)
(defvar openclaw-chat-ui-sent nil)

(defun openclaw-chat-ui--write-and-exit (status)
  "Write status and buffer text, then exit."
  (let ((out (or (getenv "OPENCLAW_CHAT_UI_OUT") "/tmp/openclaw-chat-ui.txt")))
    (with-temp-file out
      (insert (format "STATUS %s\n" status))
      (when (buffer-live-p (get-buffer openclaw-chat-buffer-name))
        (insert (with-current-buffer openclaw-chat-buffer-name
                  (buffer-substring-no-properties (point-min) (point-max)))))))
  (let ((code (if (equal status "PASS") 0 1))
        (hold (string-to-number (or (getenv "OPENCLAW_CHAT_UI_HOLD") "0"))))
    (if (> hold 0)
        (run-at-time hold nil (lambda () (kill-emacs code)))
      (kill-emacs code))))

(defun openclaw-chat-ui--tick ()
  "Advance the UI smoke state machine."
  (when (> (float-time) openclaw-chat-ui-deadline)
    (openclaw-chat-ui--write-and-exit "TIMEOUT"))
  (pcase openclaw-chat-ui-state
    ('connect
     (setq openclaw-chat-identity-file
           (or (getenv "OPENCLAW_CHAT_UI_IDENTITY")
               ".test-identity/ui-test.pem"))
     (openclaw-chat-connect)
     (setq openclaw-chat-ui-state 'wait-connect))
    ('wait-connect
     (when (openclaw-chat-ws-connected-p)
       (let* ((params (openclaw-chat-ws--object
                       "label" (format "openclaw-emacs ui smoke %s" (float-time))
                       "agentId" "ken"
                       "model" "sub2api-xiaoxi/qwen3.8-flash-next"))
              (result (openclaw-chat-request-sync "sessions.create" params)))
         (if (nth 0 result)
             (let ((payload (nth 1 result)))
               (setq openclaw-chat-ui-session
                     (list :key (openclaw-chat--aget payload 'key)
                           :agent-id "ken"
                           :label "UI smoke"))
               (openclaw-chat--open-session openclaw-chat-ui-session)
               (with-current-buffer openclaw-chat-buffer-name
                 (goto-char (marker-position openclaw-chat--input-start))
                 (insert "Reply with exactly: PONG-OK")
                 (openclaw-chat-send)
                 (setq openclaw-chat-ui-sent (float-time))))
           (openclaw-chat-ui--write-and-exit "CREATE-FAILED"))
         (setq openclaw-chat-ui-state 'wait-reply))))
    ('wait-reply
     (when (buffer-live-p (get-buffer openclaw-chat-buffer-name))
       (with-current-buffer openclaw-chat-buffer-name
         (when (and openclaw-chat-ui-sent
                    (not openclaw-chat--active-run)
                    (save-excursion
                      (goto-char (point-min))
                      (search-forward "PONG-OK" nil t 2)))
           (openclaw-chat-ui--write-and-exit "PASS")))))))

(setq openclaw-chat-ui-state 'connect)
(run-at-time 0.3 0.3 #'openclaw-chat-ui--tick)
;;; ui-smoke.el ends here
