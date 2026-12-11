;;; openclaw-chat-ws.el --- Gateway WebSocket transport for openclaw-chat -*- lexical-binding: t; -*-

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

;; A small JSON-RPC client for the OpenClaw Gateway WebSocket protocol.
;; It performs the connect.challenge / Ed25519 device handshake, keeps
;; request/response correlation, and forwards Gateway events to a handler.
;; The protocol version implemented here is v4 with device-auth payload v3,
;; as documented by OpenClaw 2026.12.x.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'subr-x)
(require 'openclaw-chat-auth)
(require 'websocket nil t)

(defcustom openclaw-chat-request-timeout 30
  "Seconds to wait for a Gateway RPC response."
  :type 'number
  :group 'openclaw-chat)

(defcustom openclaw-chat-connect-timeout 30
  "Seconds to wait for the Gateway handshake to finish."
  :type 'number
  :group 'openclaw-chat)

(defcustom openclaw-chat-auto-reconnect t
  "Whether to reconnect automatically after an unexpected disconnect."
  :type 'boolean
  :group 'openclaw-chat)

(defcustom openclaw-chat-reconnect-delay 1
  "Initial reconnect delay in seconds."
  :type 'number
  :group 'openclaw-chat)

(defcustom openclaw-chat-reconnect-max-delay 30
  "Maximum reconnect delay in seconds."
  :type 'number
  :group 'openclaw-chat)

(defcustom openclaw-chat-debug nil
  "When non-nil, log protocol traffic to *OpenClaw Chat Log*.
Message bodies and credentials are never logged."
  :type 'boolean
  :group 'openclaw-chat)

(define-error 'openclaw-chat-error "OpenClaw error")
(define-error 'openclaw-chat-not-connected "OpenClaw Gateway is not connected"
  'openclaw-chat-error)

(cl-defstruct (openclaw-chat-connection
               (:constructor openclaw-chat-connection--create))
  "Connection state for one Gateway socket."
  (ws nil)
  (state 'disconnected)
  (generation 0)
  (server nil)
  (features nil)
  (policy nil)
  (scopes nil)
  (pending nil)
  (subscription nil)
  (last-error nil)
  (reconnect-timer nil)
  (reconnect-attempts 0)
  (explicit-disconnect nil)
  (no-reconnect nil)
  (connect-callbacks nil))

(defvar openclaw-chat-ws--connection nil
  "The active `openclaw-chat-connection'.")

(defvar openclaw-chat-ws-event-handler nil
  "Function called with each Gateway event plist while connected.
It receives EVENT and PAYLOAD.")

(defvar openclaw-chat-ws-state-handler nil
  "Function called with (STATE ERROR) whenever connection state changes.")

(defvar openclaw-chat-ws--client-id "cli"
  "Gateway client id used by this client.")

(defvar openclaw-chat-ws--client-version "0.1.0"
  "Gateway client version string.")

(defvar openclaw-chat-ws--client-mode "cli"
  "Gateway client mode used by this client.")

(defvar openclaw-chat-ws--client-caps
  '("session-scoped-events" "model-selection-policy")
  "Gateway client capabilities advertised in the connect request.
`model-selection-policy' asks the Gateway to mark every `models.list'
row with `manualSelectionAllowed'.  Older Gateways ignore unknown
capabilities and return the previous row shape, which this client
treats as \"unknown\" rather than \"allowed\".")

(defun openclaw-chat-ws--client-platform ()
  "Return the Gateway platform string for this Emacs."
  (cond ((eq system-type 'darwin) "macos")
        ((memq system-type '(windows-nt ms-dos)) "windows")
        ((eq system-type 'gnu/linux) "linux")
        (t (symbol-name system-type))))

(defun openclaw-chat-ws--object (&rest pairs)
  "Build a JSON object from string-keyed PAIRS."
  (let ((table (make-hash-table :test #'equal)))
    (while pairs
      (let ((key (pop pairs))
            (value (pop pairs)))
        (when (and key value)
          (puthash key value table))))
    table))

(defun openclaw-chat-ws--array (list)
  "Return LIST as a JSON array (vector)."
  (vconcat list))

(defun openclaw-chat-ws--aget (alist key)
  "Return KEY from ALIST, accepting keyword, symbol or string keys."
  (cond
   ((null alist) nil)
   ((assoc key alist) (cdr (assoc key alist)))
   ((keywordp key)
    (cdr (assoc (intern (substring (symbol-name key) 1)) alist)))
   ((symbolp key)
    (cdr (assoc (intern (symbol-name key)) alist)))
   (t nil)))

(defun openclaw-chat-ws--json-encode (object)
  "Serialize OBJECT to a JSON string."
  (json-serialize object :null-object :null :false-object :false))

(defun openclaw-chat-ws--json-decode (string)
  "Parse STRING as JSON into alists."
  (json-parse-string string
                     :object-type 'alist
                     :array-type 'list
                     :null-object :null
                     :false-object :false))

(defun openclaw-chat-ws--json-true-p (value)
  "Return non-nil when VALUE is JSON true.
Decoded JSON false is the keyword `:false', which is non-nil in
Elisp, so response and row flags must not be tested for truthiness
directly."
  (and value (not (eq value :false))))

(defun openclaw-chat-ws--log (format-string &rest args)
  "Append a timestamped FORMAT-STRING to the log buffer.
ARGS are passed to `format'."
  (when openclaw-chat-debug
    (with-current-buffer (get-buffer-create "*OpenClaw Chat Log*")
      (let ((inhibit-read-only t))
        (goto-char (point-max))
        (insert (format-time-string "[%Y-%m-%d %H:%M:%S] ")
                (apply #'format format-string args)
                "\n")))))

(defun openclaw-chat-ws--set-state (state &optional error)
  "Set connection STATE and notify the state handler.
ERROR, when non-nil, is recorded as the last error."
  (when openclaw-chat-ws--connection
    (setf (openclaw-chat-connection-state openclaw-chat-ws--connection) state
          (openclaw-chat-connection-last-error openclaw-chat-ws--connection) error))
  (when openclaw-chat-ws-state-handler
    (funcall openclaw-chat-ws-state-handler state error)))

(defun openclaw-chat-ws-connected-p ()
  "Return non-nil when the Gateway connection is established."
  (and openclaw-chat-ws--connection
       (eq (openclaw-chat-connection-state openclaw-chat-ws--connection)
           'connected)))

(defun openclaw-chat-ws-state ()
  "Return the current connection state symbol."
  (if openclaw-chat-ws--connection
      (openclaw-chat-connection-state openclaw-chat-ws--connection)
    'disconnected))

(defun openclaw-chat-ws-server ()
  "Return the hello-ok server plist, or nil."
  (and openclaw-chat-ws--connection
       (openclaw-chat-connection-server openclaw-chat-ws--connection)))

(defun openclaw-chat-ws-features ()
  "Return the hello-ok features alist, or nil."
  (and openclaw-chat-ws--connection
       (openclaw-chat-connection-features openclaw-chat-ws--connection)))

(defun openclaw-chat-ws-capabilities ()
  "Return the advertised Gateway capability strings."
  (let ((features (openclaw-chat-ws-features)))
    (or (openclaw-chat-ws--aget features 'capabilities) '())))

(defun openclaw-chat-ws-methods ()
  "Return the advertised Gateway method names."
  (let ((features (openclaw-chat-ws-features)))
    (or (openclaw-chat-ws--aget features 'methods) '())))

(defun openclaw-chat-ws-method-available-p (method)
  "Return non-nil when the Gateway advertises METHOD.
METHOD is a string such as \"models.list\".  When the hello-ok payload
did not list methods, return nil so callers can report the method as
unverified instead of assuming support."
  (and (member method (openclaw-chat-ws-methods)) t))

(defun openclaw-chat-ws-capability-p (capability)
  "Return non-nil when the Gateway advertises CAPABILITY."
  (and (member capability (openclaw-chat-ws-capabilities)) t))

(defun openclaw-chat-ws-scopes ()
  "Return the negotiated operator scopes."
  (and openclaw-chat-ws--connection
       (openclaw-chat-connection-scopes openclaw-chat-ws--connection)))

(defun openclaw-chat-ws--error-plist (frame-error)
  "Convert a Gateway error alist FRAME-ERROR to a readable plist."
  (let* ((code (openclaw-chat-ws--aget frame-error 'code))
         (message (openclaw-chat-ws--aget frame-error 'message))
         (details (openclaw-chat-ws--aget frame-error 'details))
         (detail-code (openclaw-chat-ws--aget details 'code))
         (reason (openclaw-chat-ws--aget details 'reason)))
    (list :code code
          :detail-code detail-code
          :reason reason
          :message (or message "Gateway error")
          :details details
          :retryable (openclaw-chat-ws--aget frame-error 'retryable))))

(defun openclaw-chat-ws--format-error (error)
  "Return a human-readable string for ERROR plist."
  (let ((message (or (plist-get error :message) "unknown error"))
        (code (or (plist-get error :detail-code)
                  (plist-get error :code)))
        (reason (plist-get error :reason)))
    (concat message
            (when code (format " [%s]" code))
            (when (and reason (not (equal reason code)))
              (format " (%s)" reason)))))

(defun openclaw-chat-ws--clear-pending (&optional error)
  "Fail all pending requests with ERROR."
  (when openclaw-chat-ws--connection
    (let ((pending (openclaw-chat-connection-pending openclaw-chat-ws--connection)))
      (maphash
       (lambda (_id request)
         (when (plist-get request :timer)
           (cancel-timer (plist-get request :timer)))
         (when-let* ((callback (plist-get request :callback)))
           (funcall callback nil nil
                    (or error (list :message "Connection closed")))))
       pending)
      (clrhash pending))))

(defun openclaw-chat-ws--send-request (method params callback)
  "Send METHOD with PARAMS; call CALLBACK with (OK PAYLOAD ERROR)."
  (unless (openclaw-chat-ws-connected-p)
    (signal 'openclaw-chat-not-connected nil))
  (let* ((id (format "%x-%x" (random (expt 2 32)) (random (expt 2 32))))
         (frame (openclaw-chat-ws--object
                 "type" "req"
                 "id" id
                 "method" method
                 "params" (or params (openclaw-chat-ws--object))))
         (timer (run-at-time
                 openclaw-chat-request-timeout nil
                 (lambda ()
                   (when openclaw-chat-ws--connection
                     (let ((request (gethash id (openclaw-chat-connection-pending
                                                 openclaw-chat-ws--connection))))
                       (when request
                         (remhash id (openclaw-chat-connection-pending
                                      openclaw-chat-ws--connection))
                         (when-let* ((cb (plist-get request :callback)))
                           (funcall cb nil nil
                                    (list :message (format "Request timed out: %s" method)))))))))))
    (puthash id (list :callback callback :timer timer :method method)
             (openclaw-chat-connection-pending openclaw-chat-ws--connection))
    (openclaw-chat-ws--log "-> %s" method)
    (condition-case err
        (websocket-send-text (openclaw-chat-connection-ws openclaw-chat-ws--connection)
                             (openclaw-chat-ws--json-encode frame))
      (error
       (remhash id (openclaw-chat-connection-pending openclaw-chat-ws--connection))
       (cancel-timer timer)
       (funcall callback nil nil
                (list :message (format "Send failed: %s" (error-message-string err))))))))

(defun openclaw-chat-ws--handle-response (frame)
  "Dispatch a response FRAME to its pending callback."
  (let* ((id (openclaw-chat-ws--aget frame 'id))
         (connection openclaw-chat-ws--connection)
         (request (and connection
                       (gethash id (openclaw-chat-connection-pending connection)))))
    (when request
      (remhash id (openclaw-chat-connection-pending connection))
      (when-let* ((timer (plist-get request :timer)))
        (cancel-timer timer))
      (let ((ok (openclaw-chat-ws--aget frame 'ok)))
        (if (openclaw-chat-ws--json-true-p ok)
            (funcall (plist-get request :callback)
                     t (openclaw-chat-ws--aget frame 'payload) nil)
          (funcall (plist-get request :callback)
                   nil nil
                   (openclaw-chat-ws--error-plist
                    (openclaw-chat-ws--aget frame 'error))))))))

(defun openclaw-chat-ws--handle-connect-response (ok payload error)
  "Finish the handshake from OK, PAYLOAD and ERROR."
  (if (and ok payload
           (equal (openclaw-chat-ws--aget payload 'type) "hello-ok"))
      (let ((connection openclaw-chat-ws--connection))
        (setf (openclaw-chat-connection-server connection)
              (openclaw-chat-ws--aget payload 'server)
              (openclaw-chat-connection-features connection)
              (openclaw-chat-ws--aget payload 'features)
              (openclaw-chat-connection-policy connection)
              (openclaw-chat-ws--aget payload 'policy)
              (openclaw-chat-connection-scopes connection)
              (openclaw-chat-ws--aget (openclaw-chat-ws--aget payload 'auth) 'scopes)
              (openclaw-chat-connection-reconnect-attempts connection) 0)
        (openclaw-chat-ws--set-state 'connected nil)
        (openclaw-chat-ws--log "hello-ok from %s"
                              (openclaw-chat-ws--aget
                               (openclaw-chat-ws--aget payload 'server) 'version))
        (let ((callbacks (openclaw-chat-connection-connect-callbacks connection)))
          (setf (openclaw-chat-connection-connect-callbacks connection) nil)
          (dolist (callback callbacks)
            (funcall callback t nil))))
    (let ((error (or error (list :message "Handshake failed"))))
      (let ((callbacks (openclaw-chat-connection-connect-callbacks
                        openclaw-chat-ws--connection)))
        (setf (openclaw-chat-connection-connect-callbacks
               openclaw-chat-ws--connection) nil
              (openclaw-chat-connection-no-reconnect openclaw-chat-ws--connection) t)
        (openclaw-chat-ws--set-state 'error error)
        (openclaw-chat-ws--log "handshake failed: %s"
                              (openclaw-chat-ws--format-error error))
        (openclaw-chat-ws--clear-pending error)
        (when (and openclaw-chat-ws--connection
                   (openclaw-chat-connection-ws openclaw-chat-ws--connection))
          (condition-case nil
              (websocket-close (openclaw-chat-connection-ws openclaw-chat-ws--connection))
            (error nil)))
        (dolist (callback callbacks)
          (funcall callback nil error))))))

(defun openclaw-chat-ws--handle-challenge (payload)
  "Answer a connect.challenge with the signed connect request.
PAYLOAD is the challenge plist."
  (let* ((nonce (openclaw-chat-ws--aget payload 'nonce))
         (signed-at (openclaw-chat-ws--aget payload 'ts))
         (token (openclaw-chat-auth-gateway-token))
         (identity (openclaw-chat-auth-identity))
         (scopes '("operator.read" "operator.write"))
         (platform (openclaw-chat-ws--client-platform))
         (device-family "")
         (signing-payload (openclaw-chat-auth-payload-v3
                           identity
                           openclaw-chat-ws--client-id
                           openclaw-chat-ws--client-mode
                           "operator"
                           scopes
                           signed-at
                           token
                           nonce
                           platform
                           device-family))
         (signature (openclaw-chat-auth-sign identity signing-payload))
         (client (openclaw-chat-ws--object
                  "id" openclaw-chat-ws--client-id
                  "version" openclaw-chat-ws--client-version
                  "platform" platform
                  "mode" openclaw-chat-ws--client-mode))
         (device (openclaw-chat-ws--object
                  "id" (plist-get identity :device-id)
                  "publicKey" (plist-get identity :public-key)
                  "signature" signature
                  "signedAt" signed-at
                  "nonce" nonce))
         (params (openclaw-chat-ws--object
                  "minProtocol" 4
                  "maxProtocol" 4
                  "client" client
                  "role" "operator"
                  "scopes" (openclaw-chat-ws--array scopes)
                  "caps" (openclaw-chat-ws--array
                          openclaw-chat-ws--client-caps)
                  "commands" (openclaw-chat-ws--array nil)
                  "permissions" (openclaw-chat-ws--object)
                  "auth" (openclaw-chat-ws--object "token" token)
                  "locale" "en-US"
                  "userAgent" (format "openclaw-chat/%s"
                                      openclaw-chat-ws--client-version)
                  "device" device))
         (id (format "%x-%x" (random (expt 2 32)) (random (expt 2 32))))
         (frame (openclaw-chat-ws--object
                 "type" "req" "id" id "method" "connect" "params" params)))
    (openclaw-chat-ws--set-state 'challenging nil)
    (openclaw-chat-ws--log "connect.challenge received; sending signed connect")
    (let ((request (list :callback #'openclaw-chat-ws--handle-connect-response
                         :timer (run-at-time
                                 openclaw-chat-connect-timeout nil
                                 (lambda ()
                                   (when (and openclaw-chat-ws--connection
                                              (not (openclaw-chat-ws-connected-p)))
                                     (openclaw-chat-ws--handle-connect-response
                                      nil nil
                                      (list :message "Handshake timed out"))))))))
      (puthash id request
               (openclaw-chat-connection-pending openclaw-chat-ws--connection))
      (websocket-send-text (openclaw-chat-connection-ws openclaw-chat-ws--connection)
                           (openclaw-chat-ws--json-encode frame)))))

(defun openclaw-chat-ws--handle-message (frame)
  "Handle one decoded Gateway FRAME."
  (let ((type (openclaw-chat-ws--aget frame 'type)))
    (cond
     ((equal type "event")
      (let ((event (openclaw-chat-ws--aget frame 'event))
            (payload (openclaw-chat-ws--aget frame 'payload)))
        (cond
         ((equal event "connect.challenge")
          (condition-case err
              (openclaw-chat-ws--handle-challenge payload)
            (error
             (openclaw-chat-ws--handle-connect-response
              nil nil
              (list :message (error-message-string err))))))
         ((equal event "tick") nil)
         ((and (openclaw-chat-ws-connected-p)
               openclaw-chat-ws-event-handler)
          (funcall openclaw-chat-ws-event-handler event payload)))))
     ((equal type "res")
      (openclaw-chat-ws--handle-response frame))
     (t
      (openclaw-chat-ws--log "ignored frame type %S" type)))))

(defun openclaw-chat-ws--schedule-reconnect ()
  "Schedule a reconnect using exponential backoff."
  (when (and openclaw-chat-ws--connection
             openclaw-chat-auto-reconnect
             (not (openclaw-chat-connection-explicit-disconnect
                   openclaw-chat-ws--connection))
             (not (openclaw-chat-connection-no-reconnect
                   openclaw-chat-ws--connection))
             (not (openclaw-chat-connection-reconnect-timer
                   openclaw-chat-ws--connection)))
    (let* ((attempts (openclaw-chat-connection-reconnect-attempts
                      openclaw-chat-ws--connection))
           (delay (min openclaw-chat-reconnect-max-delay
                       (* openclaw-chat-reconnect-delay
                          (expt 2 attempts)))))
      (setf (openclaw-chat-connection-reconnect-attempts openclaw-chat-ws--connection)
            (1+ attempts))
      (openclaw-chat-ws--log "reconnecting in %.1fs (attempt %d)" delay (1+ attempts))
      (setf (openclaw-chat-connection-reconnect-timer openclaw-chat-ws--connection)
            (run-at-time
             delay nil
             (lambda ()
               (when openclaw-chat-ws--connection
                 (setf (openclaw-chat-connection-reconnect-timer
                        openclaw-chat-ws--connection) nil)
                 (openclaw-chat-connect))))))))

(defun openclaw-chat-ws--on-close (ws)
  "Handle WS close."
  (when (and openclaw-chat-ws--connection
             (eq ws (openclaw-chat-connection-ws openclaw-chat-ws--connection)))
    (openclaw-chat-ws--log "socket closed")
    (openclaw-chat-ws--clear-pending
     (list :message "Gateway connection closed"))
    (unless (eq (openclaw-chat-connection-state openclaw-chat-ws--connection)
                'error)
      (openclaw-chat-ws--set-state 'disconnected nil))
    (openclaw-chat-ws--schedule-reconnect)))

(defun openclaw-chat-connect (&optional callback)
  "Connect to the Gateway; call CALLBACK with (OK ERROR) after hello-ok.
When already connected, CALLBACK is called immediately."
  (interactive)
  (unless (featurep 'websocket)
    (user-error "The websocket package is required; install it from MELPA"))
  (if (openclaw-chat-ws-connected-p)
      (when callback (funcall callback t nil))
    (let ((connection (or openclaw-chat-ws--connection
                          (setq openclaw-chat-ws--connection
                                (openclaw-chat-connection--create
                                 :pending (make-hash-table :test #'equal))))))
      (when (openclaw-chat-connection-reconnect-timer connection)
        (cancel-timer (openclaw-chat-connection-reconnect-timer connection))
        (setf (openclaw-chat-connection-reconnect-timer connection) nil))
      (when callback
        (push callback (openclaw-chat-connection-connect-callbacks connection)))
      (if (memq (openclaw-chat-connection-state connection)
                '(connecting challenging))
          (openclaw-chat-ws--log "connect already in progress")
        (let ((url (openclaw-chat-auth-gateway-url))
              (generation (1+ (openclaw-chat-connection-generation connection))))
          (setf (openclaw-chat-connection-generation connection) generation
                (openclaw-chat-connection-explicit-disconnect connection) nil
                (openclaw-chat-connection-no-reconnect connection) nil
                (openclaw-chat-connection-last-error connection) nil)
          (openclaw-chat-ws--set-state 'connecting nil)
          (openclaw-chat-ws--log "connecting to %s" url)
          (condition-case err
              (let ((ws (websocket-open
                         url
                         :on-open
                         (lambda (ws)
                           (when (and openclaw-chat-ws--connection
                                      (= generation
                                         (openclaw-chat-connection-generation
                                          openclaw-chat-ws--connection)))
                             (ignore ws)
                             (openclaw-chat-ws--log "socket open; waiting for challenge")))
                         :on-message
                         (lambda (_ws frame)
                           (when (and openclaw-chat-ws--connection
                                      (= generation
                                         (openclaw-chat-connection-generation
                                          openclaw-chat-ws--connection)))
                             (condition-case err
                                 (openclaw-chat-ws--handle-message
                                  (openclaw-chat-ws--json-decode
                                   (websocket-frame-text frame)))
                               (error
                                (openclaw-chat-ws--log "message error: %s"
                                                      (error-message-string err))))))
                         :on-close
                         (lambda (ws)
                           (when (and openclaw-chat-ws--connection
                                      (= generation
                                         (openclaw-chat-connection-generation
                                          openclaw-chat-ws--connection)))
                             (openclaw-chat-ws--on-close ws)))
                         :on-error
                         (lambda (_ws _symbol err)
                           (openclaw-chat-ws--log "socket error: %s"
                                                 (error-message-string err))))))
                (setf (openclaw-chat-connection-ws connection) ws))
            (error
             (openclaw-chat-ws--set-state 'error
                                          (list :message
                                                (error-message-string err)))
             (let ((callbacks (openclaw-chat-connection-connect-callbacks connection)))
               (setf (openclaw-chat-connection-connect-callbacks connection) nil)
               (dolist (cb callbacks)
                 (funcall cb nil (list :message (error-message-string err)))))
             (openclaw-chat-ws--schedule-reconnect))))))))

(defun openclaw-chat-ws-disconnect ()
  "Close the Gateway connection and stop automatic reconnects."
  (interactive)
  (when openclaw-chat-ws--connection
    (let ((connection openclaw-chat-ws--connection))
      (setf (openclaw-chat-connection-explicit-disconnect connection) t)
      (when (openclaw-chat-connection-reconnect-timer connection)
        (cancel-timer (openclaw-chat-connection-reconnect-timer connection))
        (setf (openclaw-chat-connection-reconnect-timer connection) nil))
      (openclaw-chat-ws--clear-pending (list :message "Disconnected"))
      (when (openclaw-chat-connection-ws connection)
        (condition-case nil
            (websocket-close (openclaw-chat-connection-ws connection))
          (error nil))
        (setf (openclaw-chat-connection-ws connection) nil))
      (openclaw-chat-ws--set-state 'disconnected nil))))

(defun openclaw-chat-request (method params callback)
  "Send a Gateway request METHOD with PARAMS.
CALLBACK receives (OK PAYLOAD ERROR)."
  (openclaw-chat-ws--send-request method params callback))

(defun openclaw-chat-request-sync (method params &optional timeout)
  "Send METHOD with PARAMS and wait for the result.
Return (OK PAYLOAD ERROR).  TIMEOUT defaults to
`openclaw-chat-request-timeout'."
  (let* ((timeout (or timeout openclaw-chat-request-timeout))
         (deadline (+ (float-time) timeout))
         (done nil)
         (result nil))
    (openclaw-chat-request
     method params
     (lambda (ok payload error)
       (setq done t result (list ok payload error))))
    (while (and (not done) (< (float-time) deadline))
      (accept-process-output nil 0.05))
    (or result
        (list nil nil (list :message (format "Timed out waiting for %s" method))))))

(defun openclaw-chat-ws-subscribe (session-key agent-id)
  "Subscribe to SESSION-KEY messages for AGENT-ID."
  (openclaw-chat-request
   "sessions.messages.subscribe"
   (openclaw-chat-ws--object
    "key" session-key
    "agentId" agent-id)
   (lambda (ok _payload error)
     (if ok
         (when openclaw-chat-ws--connection
           (setf (openclaw-chat-connection-subscription openclaw-chat-ws--connection)
                 (list :key session-key :agent-id agent-id)))
       (openclaw-chat-ws--log "subscribe failed: %s"
                             (openclaw-chat-ws--format-error error))))))

(defun openclaw-chat-ws-unsubscribe (session-key agent-id)
  "Unsubscribe from SESSION-KEY messages for AGENT-ID."
  (when (openclaw-chat-ws-connected-p)
    (openclaw-chat-request
     "sessions.messages.unsubscribe"
     (openclaw-chat-ws--object
      "key" session-key
      "agentId" agent-id)
     (lambda (_ok _payload _error) nil)))
  (when openclaw-chat-ws--connection
    (setf (openclaw-chat-connection-subscription openclaw-chat-ws--connection) nil)))

(defun openclaw-chat-ws-subscription ()
  "Return the current subscription plist."
  (and openclaw-chat-ws--connection
       (openclaw-chat-connection-subscription openclaw-chat-ws--connection)))

(provide 'openclaw-chat-ws)
;;; openclaw-chat-ws.el ends here
