;;; live-test.el --- Live Gateway integration test for openclaw-chat -*- lexical-binding: t; -*-

;; Copyright (C) 2026 The openclaw-chat Authors

;;; Commentary:

;; Requires a running OpenClaw Gateway and a token in
;; ~/.openclaw/openclaw.json (or OPENCLAW_CHAT_GATEWAY_TOKEN).  Creates a
;; clearly labelled test session, exercises send/stream/stop/switch, then
;; leaves cleanup to the caller (sessions.delete needs operator.admin; this
;; client intentionally requests only operator.read/write).
;;
;; Run:
;;   emacs -Q --batch -L lisp -L .test-packages/websocket-* \
;;         -l test/live/live-test.el
;;
;; Environment:
;;   OPENCLAW_CHAT_TEST_IDENTITY  identity PEM path (default .test-identity/live-test.pem)
;;   OPENCLAW_CHAT_TEST_AGENT     agent id (default ken)
;;   OPENCLAW_CHAT_TEST_MODEL     model id (default sub2api-xiaoxi/qwen3.8-flash-next)

;;; Code:

(require 'openclaw-chat)

(defvar openclaw-chat-live--first-delta nil)
(defvar openclaw-chat-live--final nil)
(defvar openclaw-chat-live--delta-count 0)
(defvar openclaw-chat-live--delta-bytes 0)
(defvar openclaw-chat-live--failed nil)

(defun openclaw-chat-live--advice (orig payload)
  "Record stream timing for PAYLOAD, then call ORIG."
  (let ((state (openclaw-chat--aget payload 'state)))
    (when (and (equal state "delta")
               (equal (openclaw-chat--aget payload 'sessionKey)
                      (plist-get openclaw-chat--session :key))
               (not openclaw-chat-live--first-delta))
      (setq openclaw-chat-live--first-delta (float-time)))
    (when (equal state "delta")
      (setq openclaw-chat-live--delta-count (1+ openclaw-chat-live--delta-count)
            openclaw-chat-live--delta-bytes
            (+ openclaw-chat-live--delta-bytes
               (length (or (openclaw-chat--aget payload 'deltaText) "")))))
    (when (and (equal state "final")
               (equal (openclaw-chat--aget payload 'sessionKey)
                      (plist-get openclaw-chat--session :key)))
      (setq openclaw-chat-live--final (float-time)))
    (funcall orig payload)))

(defun openclaw-chat-live--wait (predicate timeout)
  "Wait until PREDICATE returns non-nil or TIMEOUT seconds pass."
  (let ((deadline (+ (float-time) timeout)))
    (while (and (not (funcall predicate)) (< (float-time) deadline))
      (accept-process-output nil 0.05))
    (funcall predicate)))

(defun openclaw-chat-live--assert (condition format-string &rest args)
  "Assert CONDITION, printing PASS/FAIL with FORMAT-STRING and ARGS."
  (if condition
      (princ (concat "PASS " (apply #'format format-string args) "\n"))
    (princ (concat "FAIL " (apply #'format format-string args) "\n"))
    (setq openclaw-chat-live--failed t)))

(defun openclaw-chat-live--run ()
  "Run the live integration test."
  (setq openclaw-chat-identity-file
        (expand-file-name (or (getenv "OPENCLAW_CHAT_TEST_IDENTITY")
                              ".test-identity/live-test.pem")))
  (setq openclaw-chat-debug t)
  (advice-add 'openclaw-chat--handle-chat-event :around
              #'openclaw-chat-live--advice)
  (unwind-protect
      (progn
        (openclaw-chat-connect)
        (openclaw-chat-live--assert
         (openclaw-chat-live--wait #'openclaw-chat-ws-connected-p 20)
         "connect to Gateway (state=%s)" (openclaw-chat-ws-state))
        (when (openclaw-chat-ws-connected-p)
          (princ (format "INFO gateway version %s scopes %s\n"
                         (openclaw-chat--aget (openclaw-chat-ws-server) 'version)
                         (openclaw-chat-ws-scopes)))
          (let* ((list-result (openclaw-chat-request-sync
                               "sessions.list" (openclaw-chat-ws--object "limit" 5)))
                 (list-ok (nth 0 list-result)))
            (openclaw-chat-live--assert list-ok "sessions.list")
            (let* ((agent (or (getenv "OPENCLAW_CHAT_TEST_AGENT") "ken"))
                   (model (or (getenv "OPENCLAW_CHAT_TEST_MODEL")
                              "sub2api-xiaoxi/qwen3.8-flash-next"))
                   (params (openclaw-chat-ws--object
                            "label" (format "openclaw-emacs live %s" (float-time))
                            "agentId" agent
                            "model" model))
                   (create-result (openclaw-chat-request-sync "sessions.create" params))
                   (create-ok (nth 0 create-result))
                   (create-payload (nth 1 create-result))
                   (key (and create-payload
                             (openclaw-chat--aget create-payload 'key))))
              (openclaw-chat-live--assert create-ok "sessions.create (key=%s)" key)
              (when key
                (let ((session (list :key key :agent-id agent
                                     :label (format "openclaw-emacs live %s"
                                                    (float-time)))))
                  (openclaw-chat--open-session session)
                  (with-current-buffer openclaw-chat-buffer-name
                    (goto-char (marker-position openclaw-chat--input-start))
                    (insert "Reply with exactly: PONG-OK")
                    (setq openclaw-chat-live--first-delta nil
                          openclaw-chat-live--final nil
                          openclaw-chat-live--delta-count 0
                          openclaw-chat-live--delta-bytes 0)
                    (let ((send-time (float-time)))
                      (openclaw-chat-send)
                      (openclaw-chat-live--assert
                       (openclaw-chat-live--wait
                        (lambda ()
                          (with-current-buffer openclaw-chat-buffer-name
                            (and (not openclaw-chat--active-run)
                                 (save-excursion
                                   (goto-char (point-min))
                                   (search-forward "PONG-OK" nil t 2)))))
                        90)
                       "assistant reply streamed")
                      (let ((first (and openclaw-chat-live--first-delta
                                        (* 1000 (- openclaw-chat-live--first-delta send-time))))
                            (final (and openclaw-chat-live--final
                                        (* 1000 (- openclaw-chat-live--final send-time)))))
                        (princ (format "INFO first_delta_ms=%.1f final_ms=%.1f delta_count=%d delta_bytes=%d\n"
                                       (or first -1) (or final -1)
                                       openclaw-chat-live--delta-count
                                       openclaw-chat-live--delta-bytes))
                        (openclaw-chat-live--assert
                         (and first final (> openclaw-chat-live--delta-count 1))
                         "streaming produced multiple deltas")))))
                  ;; Stop a second run.
                  (with-current-buffer openclaw-chat-buffer-name
                    (goto-char (marker-position openclaw-chat--input-start))
                    (insert "Write a 300 word story about a lighthouse, then say DONE.")
                    (openclaw-chat-send))
                  (openclaw-chat-live--wait
                   (lambda ()
                     (with-current-buffer openclaw-chat-buffer-name
                       openclaw-chat--active-run))
                   10)
                  (sleep-for 0.5)
                  (openclaw-chat-stop)
                  (openclaw-chat-live--assert
                   (openclaw-chat-live--wait
                    (lambda ()
                      (with-current-buffer openclaw-chat-buffer-name
                        (save-excursion
                          (goto-char (point-min))
                          (search-forward "[stopped]" nil t))))
                    15)
                   "stop produced an aborted transcript note")
                  ;; Switch away and back (exercise unsubscribe/subscribe/history).
                  (let ((other (cl-find-if
                                (lambda (row)
                                  (not (equal (openclaw-chat--aget row 'key) key)))
                                (or (openclaw-chat--aget
                                     (nth 1 (openclaw-chat-request-sync
                                             "sessions.list"
                                             (openclaw-chat-ws--object "limit" 10)))
                                     'sessions)
                                    '()))))
                    (when other
                      (openclaw-chat--open-session (openclaw-chat--row->session other))
                      (openclaw-chat-live--assert
                       (equal (plist-get openclaw-chat--session :key)
                              (openclaw-chat--aget other 'key))
                       "switch to another session")
                      (openclaw-chat--open-session
                       (list :key key :agent-id agent :label "openclaw-emacs live test"))
                      (openclaw-chat-live--assert
                       (equal (plist-get openclaw-chat--session :key) key)
                       "switch back to the test session")))
                  (with-temp-file "test/live/.last-session-key"
                    (insert key "\n"))
                  (princ (format "INFO test_session=%s\n" key)))))))
    (advice-remove 'openclaw-chat--handle-chat-event
                   #'openclaw-chat-live--advice)
    (ignore-errors (openclaw-chat-ws-disconnect)))
  (princ (format "RESULT %s\n" (if openclaw-chat-live--failed "FAIL" "PASS")))
  (kill-emacs (if openclaw-chat-live--failed 1 0)))

(openclaw-chat-live--run)
;;; live-test.el ends here
