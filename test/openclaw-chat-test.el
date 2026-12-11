;;; openclaw-chat-test.el --- ERT tests for openclaw-chat -*- lexical-binding: t; -*-

;; Copyright (C) 2026 The openclaw-chat Authors

;;; Commentary:

;; Unit tests that do not require a Gateway.  Run with:
;;
;;   emacs -Q --batch -L lisp -L .test-packages/websocket-* \
;;         -l test/openclaw-chat-test.el -f ert-run-tests-batch-and-exit

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'openclaw-chat)

(defmacro openclaw-chat-test--with-chat-buffer (&rest body)
  "Run BODY in a fresh chat buffer."
  (declare (indent 0) (debug t))
  `(let ((openclaw-chat-buffer-name "*OpenClaw Chat Test*"))
     (let ((buffer (get-buffer-create openclaw-chat-buffer-name)))
       (unwind-protect
           (with-current-buffer buffer
             (openclaw-chat-mode)
             (openclaw-chat--setup-buffer)
             (setq-local openclaw-chat--session
                         (list :key "agent:test:main" :agent-id "test"
                               :label "Test"))
             ,@body)
         (when (buffer-live-p buffer)
           (kill-buffer buffer))))))

(ert-deftest openclaw-chat-test-auth-payload-v3 ()
  "The v3 payload must match the documented field order."
  (let ((identity (list :device-id "abc123"))
        (payload (openclaw-chat-auth-payload-v3
                  (list :device-id "abc123")
                  "cli" "cli" "operator"
                  '("operator.read" "operator.write")
                  1234567890 "token-value" "nonce-value"
                  "linux" "")))
    (should (equal payload
                   "v3|abc123|cli|cli|operator|operator.read,operator.write|1234567890|token-value|nonce-value|linux|"))))

(ert-deftest openclaw-chat-test-json-encode-nested ()
  "Objects and arrays must serialize unambiguously."
  (let* ((inner (openclaw-chat-ws--object "x" "y"))
         (outer (openclaw-chat-ws--object
                 "a" 1
                 "b" :false
                 "c" :null
                 "d" (openclaw-chat-ws--array (list inner)))))
    (should (equal (openclaw-chat-ws--json-encode outer)
                   "{\"a\":1,\"b\":false,\"c\":null,\"d\":[{\"x\":\"y\"}]}"))))

(ert-deftest openclaw-chat-test-content-text ()
  "Text blocks are rendered; thinking is hidden by default."
  (let ((openclaw-chat-show-thinking nil))
    (should (equal (openclaw-chat--content-text
                    (list (list (cons 'type "thinking")
                                (cons 'thinking "secret"))
                          (list (cons 'type "text")
                                (cons 'text "hello"))))
                   "hello")))
  (let ((openclaw-chat-show-thinking t))
    (should (string-match-p "\\[thinking\\] secret"
                            (openclaw-chat--content-text
                             (list (list (cons 'type "thinking")
                                         (cons 'thinking "secret"))))))))

(ert-deftest openclaw-chat-test-stream-reducer ()
  "Deltas append, snapshots replace, and final text wins."
  (openclaw-chat-test--with-chat-buffer
    (openclaw-chat--stream-begin "run-1" "")
    (openclaw-chat--stream-append "Hel")
    (openclaw-chat--stream-append "lo")
    (openclaw-chat--stream-flush)
    (should (string-match-p "Hello" (buffer-string)))
    (openclaw-chat--stream-set-text "Hello world")
    (should (string-match-p "Hello world" (buffer-string)))
    (openclaw-chat--stream-finish "Hello world!" nil nil)
    (should (string-match-p "Hello world!" (buffer-string)))
    (should-not openclaw-chat--stream-state)))

(ert-deftest openclaw-chat-test-history-render ()
  "User and assistant messages are rendered with headings."
  (openclaw-chat-test--with-chat-buffer
    (openclaw-chat--render-history
     (list (list (cons 'role "user")
                 (cons 'content "hi")
                 (cons 'timestamp 1700000000000))
           (list (cons 'role "assistant")
                 (cons 'content
                       (list (list (cons 'type "text")
                                   (cons 'text "hello"))))
                 (cons 'timestamp 1700000001000))))
    (should (string-match-p "You" (buffer-string)))
    (should (string-match-p "Assistant" (buffer-string)))
    (should (string-match-p "hello" (buffer-string)))
    (should (string-match-p "hi" (buffer-string)))))

(ert-deftest openclaw-chat-test-chat-event-dedup ()
  "A delta with a message snapshot must not double-append deltaText."
  (openclaw-chat-test--with-chat-buffer
    (openclaw-chat--handle-chat-event
     (list (cons 'sessionKey "agent:test:main")
           (cons 'state "delta")
           (cons 'runId "run-1")
           (cons 'deltaText "PONG-OK")
           (cons 'message
                 (list (cons 'role "assistant")
                       (cons 'content
                             (list (list (cons 'type "text")
                                         (cons 'text "PONG-OK"))))))))
    (openclaw-chat--stream-flush)
    (should (equal (save-excursion
                    (goto-char (point-min))
                    (how-many "PONG-OK"))
                   1))))

(ert-deftest openclaw-chat-test-chat-event-delta-append ()
  "Message-less deltas append; replace and final snapshots are authoritative."
  (openclaw-chat-test--with-chat-buffer
    (dolist (delta '("Hel" "lo"))
      (openclaw-chat--handle-chat-event
       (list (cons 'sessionKey "agent:test:main")
             (cons 'state "delta")
             (cons 'runId "run-2")
             (cons 'deltaText delta))))
    (openclaw-chat--stream-flush)
    (should (string-match-p "Hello" (buffer-string)))
    (openclaw-chat--handle-chat-event
     (list (cons 'sessionKey "agent:test:main")
           (cons 'state "delta")
           (cons 'runId "run-2")
           (cons 'deltaText "Hello world")
           (cons 'replace t)))
    (openclaw-chat--stream-flush)
    (should (string-match-p "Hello world" (buffer-string)))
    (should (= 1 (save-excursion
                   (goto-char (point-min))
                   (how-many "Hello world"))))
    (openclaw-chat--handle-chat-event
     (list (cons 'sessionKey "agent:test:main")
           (cons 'state "final")
           (cons 'runId "run-2")
           (cons 'message
                 (list (cons 'role "assistant")
                       (cons 'content
                             (list (list (cons 'type "text")
                                         (cons 'text "Hello world!"))))))))
    (openclaw-chat--stream-flush)
    (should (string-match-p "Hello world!" (buffer-string)))
    (should (= 1 (save-excursion
                   (goto-char (point-min))
                   (how-many "Hello world!"))))
    (should-not (string-match-p "Hello world world" (buffer-string)))))

(ert-deftest openclaw-chat-test-navigation-and-input-status ()
  "The chat prompt and local command entry expose navigation and state."
  (openclaw-chat-test--with-chat-buffer
    (openclaw-chat--update-header)
    (should (string-match-p "Input \\[idle · ready\\]" (buffer-string)))
    (insert "draft")
    (openclaw-chat--set-input-state 'sending)
    (should (string-match-p "Input \\[sending\\]" (buffer-string)))
    (should (string-suffix-p "draft" (buffer-string)))
    (should (string-match-p "input sending" openclaw-chat--header))
    (openclaw-chat--set-input-state 'idle)
    (should (string-match-p "Input \\[idle · ready\\]" (buffer-string)))
    (should (eq (lookup-key openclaw-chat-mode-map (kbd "C-c C-r"))
                #'openclaw-chat-refresh))
    (should (eq (lookup-key openclaw-chat-mode-map (kbd "C-c C-m"))
                openclaw-chat-command-map))
    (should-not (lookup-key (current-global-map) (kbd "C-c o")))))

(ert-deftest openclaw-chat-test-session-list-navigation-labels ()
  "The session list labels enter, back, refresh, and current session."
  (let ((openclaw-chat-buffer-name "*OpenClaw Chat Navigation Test*"))
    (let ((chat (get-buffer-create openclaw-chat-buffer-name)))
      (unwind-protect
          (progn
            (with-current-buffer chat
              (openclaw-chat-mode)
              (setq-local openclaw-chat--session
                          (list :key "agent:test:main" :label "Current")))
            (let* ((row (list (cons 'key "agent:test:main")
                              (cons 'agentId "test")
                              (cons 'label "Current")
                              (cons 'hasActiveRun t)
                              (cons 'updatedAt 1700000000000)))
                   (entry (car (openclaw-chat--sessions-entries (list row))))
                   (vector (cadr entry)))
              (should (equal (aref vector 3) "yes"))
              (should (equal (aref vector 4) "yes"))
              (should (string-match-p "RET/C-m/TAB enter"
                                      (let ((openclaw-chat--sessions-status "ready"))
                                        (openclaw-chat--sessions-header-line))))
              (should (eq (lookup-key openclaw-chat-sessions-mode-map (kbd "RET"))
                          #'openclaw-chat-sessions-open))
              (should (eq (lookup-key openclaw-chat-sessions-mode-map (kbd "q"))
                          #'openclaw-chat-sessions-back))
              (should (eq (lookup-key openclaw-chat-sessions-mode-map (kbd "g"))
                          #'openclaw-chat-sessions-refresh))))
        (when (buffer-live-p chat)
          (kill-buffer chat))))))

(ert-deftest openclaw-chat-test-identity-sign-verify ()
  "Generated Ed25519 identity signs a payload that OpenSSL verifies."
  (let* ((dir (make-temp-file "openclaw-chat-test-" t))
         (key (expand-file-name "identity.pem" dir))
         (payload "v3|test-payload")
         (openclaw-chat-identity-file key))
    (unwind-protect
        (let* ((identity (openclaw-chat-auth-identity))
               (signature (openclaw-chat-auth-sign identity payload))
               (pub-file (expand-file-name "pub.pem" dir))
               (sig-file (expand-file-name "sig.bin" dir))
               (payload-file (expand-file-name "payload.bin" dir)))
          (should (= (length (plist-get identity :device-id)) 64))
          (should (string-match-p "\\`[A-Za-z0-9_-]+\\'" signature))
          (call-process openclaw-chat-openssl-program nil nil nil
                        "pkey" "-in" key "-pubout" "-out" pub-file)
          (let ((coding-system-for-write 'binary))
            (with-temp-buffer
              (set-buffer-multibyte nil)
              (let* ((b64 (thread-last signature
                            (string-replace "-" "+")
                            (string-replace "_" "/")))
                     (pad (% (- 4 (% (length b64) 4)) 4)))
                (insert (base64-decode-string
                         (concat b64 (make-string pad ?=)))))
              (write-region (point-min) (point-max) sig-file nil 'silent))
            (with-temp-buffer
              (set-buffer-multibyte nil)
              (insert payload)
              (write-region (point-min) (point-max) payload-file nil 'silent)))
          (should (zerop (call-process openclaw-chat-openssl-program nil nil nil
                                       "pkeyutl" "-verify" "-rawin"
                                       "-pubin" "-inkey" pub-file
                                       "-sigfile" sig-file "-in" payload-file))))
      (delete-directory dir t))))

(ert-deftest openclaw-chat-test-model-row-whitelist ()
  "Only whitelisted model fields reach the display plist."
  (let ((model (openclaw-chat-models--row->plist
                (list (cons 'id "qwen3.8-flash-next")
                      (cons 'name "Qwen 3.8 Flash")
                      (cons 'provider "sub2api-xiaoxi")
                      (cons 'family "qwen")
                      (cons 'available t)
                      (cons 'manualSelectionAllowed t)
                      (cons 'recommended :false)
                      (cons 'apiKey "sk-should-not-leak")
                      (cons 'endpoint "https://example.invalid/v1")
                      (cons 'params (list (cons 'extra_body "secret")))))))
    (should (equal (plist-get model :ref) "sub2api-xiaoxi/qwen3.8-flash-next"))
    (should (equal (plist-get model :name) "Qwen 3.8 Flash"))
    (should (eq (plist-get model :available) t))
    (should (eq (plist-get model :manual-allowed) t))
    (should (eq (plist-get model :recommended) nil))
    (let ((rendered (format "%S" model)))
      (should-not (string-match-p "sk-should-not-leak" rendered))
      (should-not (string-match-p "example.invalid" rendered))
      (should-not (string-match-p "extra_body" rendered)))))

(ert-deftest openclaw-chat-test-model-row-unknown-flags ()
  "Absent flags are unknown, not allowed and not unavailable."
  (let ((model (openclaw-chat-models--row->plist
                (list (cons 'id "m") (cons 'provider "p")))))
    (should (eq (plist-get model :available) 'unknown))
    (should (eq (plist-get model :manual-allowed) 'unknown))
    (should (openclaw-chat-model-selectable-p model))))

(ert-deftest openclaw-chat-test-model-choices-exclude-unselectable ()
  "Unavailable and policy-blocked rows are excluded and summarized."
  (let* ((models (mapcar #'openclaw-chat-models--row->plist
                         (list (list (cons 'id "ok") (cons 'provider "p")
                                     (cons 'available t)
                                     (cons 'manualSelectionAllowed t))
                               (list (cons 'id "down") (cons 'provider "p")
                                     (cons 'available :false)
                                     (cons 'unavailableReason "cooldown"))
                               (list (cons 'id "blocked") (cons 'provider "p")
                                     (cons 'available t)
                                     (cons 'manualSelectionAllowed :false)))))
         (choices (openclaw-chat-model-choices models))
         (summary (openclaw-chat-model-excluded-summary models)))
    (should (= 1 (length choices)))
    (should (equal (plist-get (cdr (car choices)) :ref) "p/ok"))
    (should (string-match-p "p/down (cooldown)" summary))
    (should (string-match-p "p/blocked (not manually selectable)" summary))))

(ert-deftest openclaw-chat-test-model-mismatch ()
  "A model the Gateway did not apply is reported, never assumed."
  (let ((actual (list :model-ref "p/other")))
    (should-not (openclaw-chat-model-mismatch "p/wanted"
                                               (list :model-ref "p/wanted")))
    (should (string-match-p "p/other"
                            (openclaw-chat-model-mismatch "p/wanted" actual)))
    (should (string-match-p "no model"
                            (openclaw-chat-model-mismatch "p/wanted"
                                                           (list :model-ref nil))))
    (should-not (openclaw-chat-model-mismatch nil actual))))

(ert-deftest openclaw-chat-test-session-row-whitelist ()
  "Session rows expose the model facts without account locators."
  (let ((config (openclaw-chat-session-row->plist
                 (list (cons 'key "agent:ken:main")
                       (cons 'sessionId "sid")
                       (cons 'agentId "ken")
                       (cons 'model "qwen3.8-flash-next")
                       (cons 'modelProvider "sub2api-xiaoxi")
                       (cons 'modelOverrideSource "user")
                       (cons 'runtimeSelectionLocked :false)
                       (cons 'authProfileOverride "sub2api-xiaoxi:default")
                       (cons 'owner (list (cons 'id "someone")))))))
    (should (equal (plist-get config :model-ref)
                   "sub2api-xiaoxi/qwen3.8-flash-next"))
    (should (equal (plist-get config :model-source) "user"))
    (should (eq (plist-get config :selection-locked) nil))
    (let ((rendered (format "%S" config)))
      (should-not (string-match-p "authProfileOverride" rendered))
      (should-not (string-match-p "someone" rendered)))))

(ert-deftest openclaw-chat-test-patch-session-model-params ()
  "The patch sends the model and the session fence, and clears with null."
  (let (captured)
    (cl-letf (((symbol-function 'openclaw-chat-ws-method-available-p)
               (lambda (_method) t))
              ((symbol-function 'openclaw-chat-request-sync)
               (lambda (method params)
                 (setq captured (cons method params))
                 (list t nil nil))))
      (openclaw-chat-patch-session-model "agent:ken:main" "ken"
                                         "p/m" "sid")
      (should (equal (car captured) "sessions.patch"))
      (should (equal (gethash "key" (cdr captured)) "agent:ken:main"))
      (should (equal (gethash "agentId" (cdr captured)) "ken"))
      (should (equal (gethash "model" (cdr captured)) "p/m"))
      (should (equal (gethash "expectedSessionId" (cdr captured)) "sid"))
      (openclaw-chat-patch-session-model "agent:ken:main" nil nil)
      (should (eq (gethash "model" (cdr captured)) :null))
      (should-not (gethash "agentId" (cdr captured)))
      (should-not (gethash "expectedSessionId" (cdr captured))))))

(ert-deftest openclaw-chat-test-patch-requires-method ()
  "A Gateway without sessions.patch is reported, not silently ignored."
  (cl-letf (((symbol-function 'openclaw-chat-ws-method-available-p)
             (lambda (_method) nil)))
    (should-error (openclaw-chat-patch-session-model "k" "a" "p/m")
                  :type 'openclaw-chat-error)))

(ert-deftest openclaw-chat-test-fetch-models-requires-method ()
  "A Gateway without models.list is reported, not silently ignored."
  (cl-letf (((symbol-function 'openclaw-chat-ws-method-available-p)
             (lambda (_method) nil)))
    (should-error (openclaw-chat-fetch-models) :type 'openclaw-chat-error)))

(ert-deftest openclaw-chat-test-fetch-models-scoped-params ()
  "Session scoping is sent only when the Gateway advertises it."
  (let (captured)
    (cl-letf (((symbol-function 'openclaw-chat-ws-connected-p)
               (lambda () t))
              ((symbol-function 'openclaw-chat-ws-method-available-p)
               (lambda (_method) t))
              ((symbol-function 'openclaw-chat-ws-capability-p)
               (lambda (capability)
                 (equal capability "session-scoped-model-catalog")))
              ((symbol-function 'openclaw-chat-request-sync)
               (lambda (method params)
                 (setq captured (cons method params))
                 (list t (list (cons 'models '())) nil))))
      (let ((catalog (openclaw-chat-fetch-models "agent:ken:main" "ken")))
        (should (equal (gethash "sessionKey" (cdr captured)) "agent:ken:main"))
        (should-not (gethash "agentId" (cdr captured)))
        (should (plist-get catalog :scoped))
        (should (eq (plist-get catalog :refresh-failed) 'unknown)))
      (openclaw-chat-fetch-models nil "ken")
      (should (equal (gethash "agentId" (cdr captured)) "ken"))
      (should-not (gethash "sessionKey" (cdr captured))))
    (cl-letf (((symbol-function 'openclaw-chat-ws-connected-p)
               (lambda () t))
              ((symbol-function 'openclaw-chat-ws-method-available-p)
               (lambda (_method) t))
              ((symbol-function 'openclaw-chat-ws-capability-p)
               (lambda (_capability) nil))
              ((symbol-function 'openclaw-chat-request-sync)
               (lambda (method params)
                 (setq captured (cons method params))
                 (list t (list (cons 'models '())) nil))))
      (let ((catalog (openclaw-chat-fetch-models "agent:ken:main" "ken")))
        (should-not (gethash "sessionKey" (cdr captured)))
        (should-not (gethash "agentId" (cdr captured)))
        (should-not (plist-get catalog :scoped))))))

(ert-deftest openclaw-chat-test-fetch-models-diagnostics ()
  "Refresh failures and empty catalogs stay diagnosable."
  (cl-letf (((symbol-function 'openclaw-chat-ws-connected-p)
             (lambda () t))
            ((symbol-function 'openclaw-chat-ws-method-available-p)
             (lambda (_method) t))
            ((symbol-function 'openclaw-chat-ws-capability-p)
             (lambda (_capability) t))
            ((symbol-function 'openclaw-chat-request-sync)
             (lambda (_method _params)
               (list t (list (cons 'models '())
                             (cons 'refreshFailed t)
                             (cons 'refreshFailures
                                   (list (list (cons 'acquisition "provider")
                                               (cons 'provider "acp-copilot")))))
                     nil))))
    (let ((catalog (openclaw-chat-fetch-models)))
      (should (eq (plist-get catalog :refresh-failed) t))
      (should (equal (plist-get (car (plist-get catalog :refresh-failures))
                                :provider)
                     "acp-copilot"))
      (should (null (plist-get catalog :models))))))

(ert-deftest openclaw-chat-test-session-config-lines ()
  "The config report shows the applied model and catalog diagnostics."
  (let* ((config (openclaw-chat-session-row->plist
                  (list (cons 'key "agent:ken:main")
                        (cons 'agentId "ken")
                        (cons 'model "qwen3.8-flash-next")
                        (cons 'modelProvider "sub2api-xiaoxi")
                        (cons 'modelOverrideSource "user"))))
         (catalog (list :models (list (openclaw-chat-models--row->plist
                                       (list (cons 'id "qwen3.8-flash-next")
                                             (cons 'provider "sub2api-xiaoxi")
                                             (cons 'available t))))
                        :scoped t
                        :refresh-failed t
                        :refresh-failures (list (list :acquisition "provider"
                                                       :provider "acp-copilot"))))
         (text (mapconcat #'identity
                          (openclaw-chat-session-config-lines config catalog)
                          "\n")))
    (should (string-match-p "Agent: ken" text))
    (should (string-match-p "Model: sub2api-xiaoxi/qwen3.8-flash-next" text))
    (should (string-match-p "Model source: session override" text))
    (should (string-match-p "Catalog: 1 model(s), 1 selectable" text))
    (should (string-match-p "Catalog refresh failed: yes" text))
    (should (string-match-p "provider/acp-copilot" text))))

(ert-deftest openclaw-chat-test-session-config-lines-missing-model ()
  "A session without a reported model says so instead of guessing."
  (let ((text (mapconcat #'identity
                         (openclaw-chat-session-config-lines
                          (openclaw-chat-session-row->plist
                           (list (cons 'key "agent:ken:main"))))
                         "\n")))
    (should (string-match-p "Model: not reported by the Gateway" text))
    (should (string-match-p "Model source: not reported by the Gateway" text))))

(ert-deftest openclaw-chat-test-response-false-is-error ()
  "A response frame with ok:false must reach the callback as an error."
  (let* ((connection (openclaw-chat-connection--create
                      :pending (make-hash-table :test #'equal)))
         (openclaw-chat-ws--connection connection)
         (result nil))
    (puthash "id-1"
             (list :callback (lambda (ok payload error)
                               (setq result (list ok payload error)))
                   :timer nil
                   :method "sessions.patch")
             (openclaw-chat-connection-pending connection))
    (openclaw-chat-ws--handle-response
     (list (cons 'type "res")
           (cons 'id "id-1")
           (cons 'ok :false)
           (cons 'error (list (cons 'code "INVALID_REQUEST")
                              (cons 'message "Unknown provider")))))
    (should (eq (nth 0 result) nil))
    (should (equal (plist-get (nth 2 result) :code) "INVALID_REQUEST"))
    (should (equal (plist-get (nth 2 result) :message) "Unknown provider"))))

(ert-deftest openclaw-chat-test-response-true-is-payload ()
  "A response frame with ok:true reaches the callback with its payload."
  (let* ((connection (openclaw-chat-connection--create
                      :pending (make-hash-table :test #'equal)))
         (openclaw-chat-ws--connection connection)
         (result nil))
    (puthash "id-2"
             (list :callback (lambda (ok payload error)
                               (setq result (list ok payload error)))
                   :timer nil
                   :method "models.list")
             (openclaw-chat-connection-pending connection))
    (openclaw-chat-ws--handle-response
     (list (cons 'type "res")
           (cons 'id "id-2")
           (cons 'ok t)
           (cons 'payload (list (cons 'models '())))))
    (should (eq (nth 0 result) t))
    (should (null (nth 2 result)))))

(ert-deftest openclaw-chat-test-read-agent-offers-gateway-default ()
  "The agent prompt offers the roster plus an explicit Gateway default."
  (let (prompted)
    (cl-letf (((symbol-function 'openclaw-chat-fetch-agents)
               (lambda ()
                 (list :agents (list (list :id "ken" :name "Ken")
                                     (list :id "kitty" :name "Kitty"))
                       :default-id "kitty")))
              ((symbol-function 'completing-read)
               (lambda (prompt collection &rest _rest)
                 (setq prompted (cons prompt collection))
                 "Gateway default")))
      (should (null (openclaw-chat--read-agent)))
      (should (member "Gateway default" (mapcar #'car (cdr prompted))))
      (should (member "ken" (mapcar #'cdr (cdr prompted))))))
  (cl-letf (((symbol-function 'openclaw-chat-fetch-agents)
             (lambda () (list :agents '()))))
    (should-error (openclaw-chat--read-agent) :type 'user-error)))

(ert-deftest openclaw-chat-test-read-model-choices ()
  "The model prompt returns a reference, or nil for the Gateway default."
  (let ((catalog (list :models (mapcar #'openclaw-chat-models--row->plist
                                       (list (list (cons 'id "m1")
                                                   (cons 'provider "p")
                                                   (cons 'available t))
                                             (list (cons 'id "m2")
                                                   (cons 'provider "p")
                                                   (cons 'available :false)
                                                   (cons 'unavailableReason
                                                         "cooldown"))))
                      :refresh-failures nil)))
    (cl-letf (((symbol-function 'completing-read)
               (lambda (_prompt collection &rest _rest)
                 (car (cl-find-if (lambda (cell)
                                    (equal (plist-get (cdr cell) :ref) "p/m1"))
                                  collection)))))
      (should (equal (openclaw-chat--read-model catalog) "p/m1")))
    (cl-letf (((symbol-function 'completing-read)
               (lambda (_prompt _collection &rest _rest)
                 "Gateway default (agent default)")))
      (should (null (openclaw-chat--read-model catalog))))
    (should-error (openclaw-chat--read-model (list :models '()))
                  :type 'user-error)
    (should-error
     (openclaw-chat--read-model
      (list :models (list (openclaw-chat-models--row->plist
                           (list (cons 'id "m") (cons 'provider "p")
                                 (cons 'available :false))))
            :refresh-failures nil))
     :type 'user-error)))

(provide 'openclaw-chat-test)
;;; openclaw-chat-test.el ends here
