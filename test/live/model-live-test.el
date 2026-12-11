;;; model-live-test.el --- Live Gateway test for agent/model selection -*- lexical-binding: t; -*-

;; Copyright (C) 2026 The openclaw-chat Authors

;;; Commentary:

;; Requires a running OpenClaw Gateway and a token in
;; ~/.openclaw/openclaw.json.  Creates clearly labelled test sessions,
;; verifies that the requested agent and model are the ones the Gateway
;; reports, that a reply arrives on the requested model, that a model
;; change on an existing session is applied and verified, and that the
;; derived-session path works.  Every session it creates is archived and
;; deleted at the end; sessions it did not create are never touched.
;;
;; Run:
;;   emacs -Q --batch -L lisp -L .test-packages/websocket-* \
;;         -l test/live/model-live-test.el
;;
;; Environment:
;;   OPENCLAW_CHAT_TEST_IDENTITY  identity PEM path (default .test-identity/model-live-test.pem)
;;   OPENCLAW_CHAT_TEST_AGENT     agent id (default ken)
;;   OPENCLAW_CHAT_TEST_MODEL     model reference (default sub2api-xiaoxi/qwen3.8-flash-next)
;;   OPENCLAW_CHAT_TEST_MODEL2    second model reference (default sub2api-us-openapi/gpt-6.2-sol)

;;; Code:

(require 'openclaw-chat)

(defvar openclaw-chat-model-live--failed nil)
(defvar openclaw-chat-model-live--sessions nil)
(defvar openclaw-chat-model-live--agent "ken")
(defvar openclaw-chat-model-live--model "sub2api-xiaoxi/qwen3.8-flash-next")
(defvar openclaw-chat-model-live--model2 "sub2api-us-openapi/gpt-6.2-sol")

(defun openclaw-chat-model-live--assert (condition format-string &rest args)
  "Assert CONDITION, printing PASS/FAIL with FORMAT-STRING and ARGS."
  (if condition
      (princ (concat "PASS " (apply #'format format-string args) "\n"))
    (princ (concat "FAIL " (apply #'format format-string args) "\n"))
    (setq openclaw-chat-model-live--failed t)))

(defun openclaw-chat-model-live--wait (predicate timeout)
  "Wait until PREDICATE returns non-nil or TIMEOUT seconds pass."
  (let ((deadline (+ (float-time) timeout)))
    (while (and (not (funcall predicate)) (< (float-time) deadline))
      (accept-process-output nil 0.05))
    (funcall predicate)))

(defun openclaw-chat-model-live--cleanup (key)
  "Archive and delete the test session KEY."
  (let* ((config (condition-case nil
                     (openclaw-chat-describe-session key)
                   (error nil)))
         (session-id (plist-get config :session-id))
         (archive (openclaw-chat-request-sync
                   "sessions.patch"
                   (openclaw-chat-ws--object
                    "key" key
                    "agentId" openclaw-chat-model-live--agent
                    "archived" t
                    "expectedSessionId" session-id)))
         (delete (openclaw-chat-request-sync
                  "sessions.delete"
                  (openclaw-chat-ws--object
                   "key" key
                   "agentId" openclaw-chat-model-live--agent
                   "archivedOnly" t
                   "expectedSessionId" session-id))))
    (openclaw-chat-model-live--assert
     (and (nth 0 archive) (nth 0 delete)
          (openclaw-chat--aget (nth 1 delete) 'deleted))
     "cleanup %s (archived=%s deleted=%s)"
     key (nth 0 archive) (openclaw-chat--aget (nth 1 delete) 'deleted))))

(defun openclaw-chat-model-live--check-catalog ()
  "Check the live agent roster and model catalog."
  (let* ((agent openclaw-chat-model-live--agent)
         (model openclaw-chat-model-live--model)
         (roster (openclaw-chat-fetch-agents))
         (agents (plist-get roster :agents))
         (catalog (openclaw-chat-fetch-models nil agent))
         (models (plist-get catalog :models))
         (choices (openclaw-chat-model-choices models))
         (requested (cl-find-if (lambda (cell)
                                  (equal (plist-get (cdr cell) :ref) model))
                                choices)))
    (openclaw-chat-model-live--assert
     (cl-find-if (lambda (a) (equal (plist-get a :id) agent)) agents)
     "agents.list contains %s (roster=%d default=%s)"
     agent (length agents) (plist-get roster :default-id))
    (openclaw-chat-model-live--assert
     (> (length models) 0)
     "models.list returned %d model(s), %d selectable, scoped=%s refreshFailed=%s"
     (length models) (length choices)
     (plist-get catalog :scoped)
     (plist-get catalog :refresh-failed))
    (openclaw-chat-model-live--assert
     requested "requested model %s is selectable in the catalog" model)
    (princ (format "INFO excluded=%s\n"
                   (openclaw-chat-model-excluded-summary models)))))

(defun openclaw-chat-model-live--check-reply (key label)
  "Open KEY and prove a reply arrives on the requested model."
  (let ((model openclaw-chat-model-live--model))
    (openclaw-chat--open-session
     (list :key key :agent-id openclaw-chat-model-live--agent :label label))
    (with-current-buffer openclaw-chat-buffer-name
      (openclaw-chat-model-live--assert
       (equal (plist-get openclaw-chat--session :model-ref) model)
       "chat buffer header model is %s"
       (plist-get openclaw-chat--session :model-ref))
      (goto-char (marker-position openclaw-chat--input-start))
      (insert "Reply with exactly: PONG-OK")
      (openclaw-chat-send)
      (openclaw-chat-model-live--assert
       (openclaw-chat-model-live--wait
        (lambda ()
          (with-current-buffer openclaw-chat-buffer-name
            (and (not openclaw-chat--active-run)
                 (save-excursion
                   (goto-char (point-min))
                   (search-forward "PONG-OK" nil t 2)))))
        120)
       "assistant replied on the requested model %s" model))))

(defun openclaw-chat-model-live--check-switch (key)
  "Switch the model of KEY and verify the applied result."
  (let* ((agent openclaw-chat-model-live--agent)
         (model2 openclaw-chat-model-live--model2)
         (before (openclaw-chat-describe-session key))
         (patch (openclaw-chat-patch-session-model
                 key agent model2 (plist-get before :session-id)))
         (after (openclaw-chat-describe-session key))
         (mismatch (openclaw-chat-model-mismatch model2 after)))
    (openclaw-chat-model-live--assert (nth 0 patch)
                                      "sessions.patch model=%s" model2)
    (openclaw-chat-model-live--assert
     (null mismatch)
     "session now reports %s (mismatch=%s)"
     (plist-get after :model-ref) mismatch)
    ;; An unknown model must be refused, and must not change the session.
    (let ((bad (openclaw-chat-patch-session-model
                key agent "no-such-provider/no-such-model")))
      (openclaw-chat-model-live--assert
       (not (nth 0 bad))
       "unknown model refused (%s)"
       (openclaw-chat-ws--format-error (nth 2 bad)))
      (openclaw-chat-model-live--assert
       (equal (plist-get (openclaw-chat-describe-session key) :model-ref)
              model2)
       "session still reports %s after the refused change" model2))))

(defun openclaw-chat-model-live--check-derived (key label)
  "Create a forked session derived from KEY and verify its model."
  (let* ((agent openclaw-chat-model-live--agent)
         (model openclaw-chat-model-live--model)
         (derived (openclaw-chat--create-session
                   (format "%s derived" label) agent model key t))
         (derived-key (and (nth 1 derived)
                           (openclaw-chat--aget (nth 1 derived) 'key))))
    (openclaw-chat-model-live--assert (nth 0 derived)
                                      "derived session created (key=%s)"
                                      derived-key)
    (when derived-key
      (push derived-key openclaw-chat-model-live--sessions)
      (let ((config (openclaw-chat-describe-session derived-key)))
        (openclaw-chat-model-live--assert
         (equal (plist-get config :model-ref) model)
         "derived session reports model %s"
         (plist-get config :model-ref))
        (openclaw-chat-model-live--assert
         (not (equal derived-key key))
         "derived session is a separate session")))))

(defun openclaw-chat-model-live--check-created (key label)
  "Verify the created session KEY with LABEL and exercise it."
  (push key openclaw-chat-model-live--sessions)
  (let ((config (openclaw-chat-describe-session key)))
    (openclaw-chat-model-live--assert
     (equal (plist-get config :model-ref) openclaw-chat-model-live--model)
     "created session reports model %s (source=%s)"
     (plist-get config :model-ref) (plist-get config :model-source))
    (openclaw-chat-model-live--assert
     (equal (plist-get config :agent-id) openclaw-chat-model-live--agent)
     "created session reports agent %s" (plist-get config :agent-id))
    (princ (format "INFO config=%s\n"
                   (mapconcat #'identity
                              (openclaw-chat-session-config-lines config)
                              " | "))))
  (openclaw-chat-model-live--check-reply key label)
  (openclaw-chat-model-live--check-switch key)
  (openclaw-chat-model-live--check-derived key label))

(defun openclaw-chat-model-live--run ()
  "Run the live agent/model selection test."
  (setq openclaw-chat-identity-file
        (expand-file-name (or (getenv "OPENCLAW_CHAT_TEST_IDENTITY")
                              ".test-identity/model-live-test.pem"))
        openclaw-chat-model-live--agent
        (or (getenv "OPENCLAW_CHAT_TEST_AGENT") "ken")
        openclaw-chat-model-live--model
        (or (getenv "OPENCLAW_CHAT_TEST_MODEL")
            "sub2api-xiaoxi/qwen3.8-flash-next")
        openclaw-chat-model-live--model2
        (or (getenv "OPENCLAW_CHAT_TEST_MODEL2")
            "sub2api-us-openapi/gpt-6.2-sol"))
  (openclaw-chat-connect)
  (openclaw-chat-model-live--assert
   (openclaw-chat-model-live--wait #'openclaw-chat-ws-connected-p 20)
   "connect to Gateway (state=%s)" (openclaw-chat-ws-state))
  (when (openclaw-chat-ws-connected-p)
    (princ (format "INFO gateway=%s scopes=%s\n"
                   (openclaw-chat--aget (openclaw-chat-ws-server) 'version)
                   (openclaw-chat-ws-scopes)))
    (openclaw-chat-model-live--check-catalog)
    (let* ((label (format "openclaw-chat IL1WGE model live %s" (float-time)))
           (result (openclaw-chat--create-session
                    label
                    openclaw-chat-model-live--agent
                    openclaw-chat-model-live--model))
           (key (and (nth 1 result) (openclaw-chat--aget (nth 1 result) 'key))))
      (openclaw-chat-model-live--assert (nth 0 result)
                                        "sessions.create (key=%s)" key)
      (when key
        (openclaw-chat-model-live--check-created key label)))
    (dolist (key openclaw-chat-model-live--sessions)
      (openclaw-chat-model-live--cleanup key))
    (ignore-errors (openclaw-chat-ws-disconnect)))
  (princ (format "RESULT %s\n"
                 (if openclaw-chat-model-live--failed "FAIL" "PASS")))
  (kill-emacs (if openclaw-chat-model-live--failed 1 0)))

(openclaw-chat-model-live--run)
;;; model-live-test.el ends here
