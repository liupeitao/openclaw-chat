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
    (should (equal (how-many "PONG-OK") 1))))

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
    (should (= 1 (how-many "Hello world")))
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
    (should (= 1 (how-many "Hello world!")))
    (should-not (string-match-p "Hello world world" (buffer-string)))))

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

(provide 'openclaw-chat-test)
;;; openclaw-chat-test.el ends here
