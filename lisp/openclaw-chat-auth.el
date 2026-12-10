;;; openclaw-chat-auth.el --- Gateway authentication for openclaw-chat -*- lexical-binding: t; -*-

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

;; Resolves the Gateway URL and shared secret, and maintains the Ed25519
;; device identity required by the Gateway handshake.  Emacs has no public
;; Ed25519 signing API, so the OpenSSL command line tool is used for key
;; generation and signing.  Only the private key is stored on disk, mode 0600.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'subr-x)

(defgroup openclaw-chat nil
  "Chat with an OpenClaw Gateway from Emacs."
  :group 'applications
  :prefix "openclaw-chat-")

(defcustom openclaw-chat-config-file
  (expand-file-name "~/.openclaw/openclaw.json")
  "OpenClaw configuration file used to discover the local Gateway.
Only `gateway.port', `gateway.auth.token' and `gateway.auth.password'
are read.  Set `openclaw-chat-gateway-url' and
`openclaw-chat-gateway-token' explicitly for a remote Gateway."
  :type 'file
  :group 'openclaw-chat)

(defcustom openclaw-chat-gateway-url nil
  "Gateway WebSocket URL, for example \"ws://127.0.0.1:18789\".
When nil, derive the URL from `openclaw-chat-config-file'."
  :type '(choice (const :tag "Auto-detect" nil) string)
  :group 'openclaw-chat)

(defcustom openclaw-chat-gateway-token nil
  "Gateway shared token or password.
When nil, read `gateway.auth.token' (or `gateway.auth.password') from
`openclaw-chat-config-file'.  The value is never written to logs."
  :type '(choice (const :tag "Auto-detect" nil) string)
  :group 'openclaw-chat)

(defcustom openclaw-chat-identity-file
  (locate-user-emacs-file "openclaw-chat/identity.pem")
  "File holding the Ed25519 private key used for Gateway device auth.
The file is created on first connect with mode 0600."
  :type 'file
  :group 'openclaw-chat)

(defcustom openclaw-chat-openssl-program "openssl"
  "OpenSSL executable used to generate and use the Ed25519 identity."
  :type 'string
  :group 'openclaw-chat)

(define-error 'openclaw-chat-auth-error "OpenClaw authentication error")
(define-error 'openclaw-chat-openssl-error
  "OpenSSL command failed"
  'openclaw-chat-auth-error)

(defvar openclaw-chat-auth--identity-cache nil
  "Cached identity plist, keyed by file name and modification time.")

(defun openclaw-chat-auth--read-config ()
  "Return the OpenClaw config as an alist, or nil when unavailable."
  (when (file-readable-p openclaw-chat-config-file)
    (condition-case err
        (with-temp-buffer
          (insert-file-contents openclaw-chat-config-file)
          (json-parse-buffer :object-type 'alist
                             :array-type 'list
                             :null-object :null
                             :false-object :false))
      (error
       (signal 'openclaw-chat-auth-error
               (list (format "Cannot parse %s: %s"
                             openclaw-chat-config-file
                             (error-message-string err))))))))

(defun openclaw-chat-auth--aget (alist key)
  "Return KEY from ALIST, tolerating string and symbol keys."
  (let ((entry (assoc key alist)))
    (cond
     (entry (cdr entry))
     ((keywordp key)
      (cdr (assoc (intern (substring (symbol-name key) 1)) alist)))
     (t nil))))

(defun openclaw-chat-auth-gateway-url ()
  "Return the Gateway WebSocket URL."
  (or (and (stringp openclaw-chat-gateway-url)
           (not (string-empty-p openclaw-chat-gateway-url))
           openclaw-chat-gateway-url)
      (let* ((config (openclaw-chat-auth--read-config))
             (gateway (openclaw-chat-auth--aget config 'gateway))
             (port (or (openclaw-chat-auth--aget gateway 'port) 18789)))
        (format "ws://127.0.0.1:%s" port))))

(defun openclaw-chat-auth-gateway-token ()
  "Return the Gateway shared secret."
  (or (and (stringp openclaw-chat-gateway-token)
           (not (string-empty-p openclaw-chat-gateway-token))
           openclaw-chat-gateway-token)
      (let* ((config (openclaw-chat-auth--read-config))
             (gateway (openclaw-chat-auth--aget config 'gateway))
             (auth (openclaw-chat-auth--aget gateway 'auth))
             (token (or (openclaw-chat-auth--aget auth 'token)
                        (openclaw-chat-auth--aget auth 'password))))
        (unless (and (stringp token) (not (string-empty-p token)))
          (signal 'openclaw-chat-auth-error
                  (list (format "No Gateway token found in %s; set `openclaw-chat-gateway-token'"
                                openclaw-chat-config-file))))
        token)))

(defun openclaw-chat-auth--run-openssl (args &optional input-file output-file)
  "Run OpenSSL with ARGS.
INPUT-FILE and OUTPUT-FILE, when non-nil, are passed through to the
process as stdin and stdout.  Signal `openclaw-chat-openssl-error' on
failure.  Return stdout as a unibyte string when OUTPUT-FILE is nil."
  (let ((err-file (make-temp-file "openclaw-chat-openssl-err-"))
        (out-buffer (unless output-file (generate-new-buffer " *openclaw-chat-openssl*")))
        status)
    (unwind-protect
        (progn
          (setq status
                (apply #'call-process
                       openclaw-chat-openssl-program
                       input-file
                       (list (or output-file out-buffer) err-file)
                       nil
                       args))
          (unless (and (integerp status) (zerop status))
            (let ((stderr (with-temp-buffer
                            (when (file-exists-p err-file)
                              (insert-file-contents err-file))
                            (buffer-string))))
              (signal 'openclaw-chat-openssl-error
                      (list (format "OpenSSL failed (%s): %s"
                                    status (string-trim stderr))))))
          (when out-buffer
            (with-current-buffer out-buffer
              (set-buffer-multibyte nil)
              (buffer-string))))
      (when (buffer-live-p out-buffer)
        (kill-buffer out-buffer))
      (ignore-errors (delete-file err-file)))))

(defun openclaw-chat-auth--base64url (bytes)
  "Encode unibyte string BYTES as unpadded base64url."
  (let ((encoded (base64-encode-string bytes t)))
    (thread-last encoded
      (string-replace "+" "-")
      (string-replace "/" "_")
      (string-replace "=" ""))))

(defun openclaw-chat-auth--sha256-hex (bytes)
  "Return the SHA-256 of unibyte string BYTES as lowercase hex."
  (secure-hash 'sha256 bytes))

(defun openclaw-chat-auth--public-key-raw (key-file)
  "Return the 32-byte raw Ed25519 public key for KEY-FILE."
  (let ((der-file (make-temp-file "openclaw-chat-pub-")))
    (unwind-protect
        (progn
          (openclaw-chat-auth--run-openssl
           (list "pkey" "-in" key-file "-pubout" "-outform" "DER"
                 "-out" der-file))
          (let ((der (with-temp-buffer
                       (set-buffer-multibyte nil)
                       (insert-file-contents-literally der-file)
                       (buffer-string))))
            (unless (and (= (length der) 44)
                         (string= (substring der 0 12)
                                  (unibyte-string #x30 #x2a #x30 #x05 #x06
                                                  #x03 #x2b #x65 #x70 #x03
                                                  #x21 #x00)))
              (signal 'openclaw-chat-auth-error
                      (list "Unsupported Ed25519 public key encoding")))
            (substring der 12)))
      (ignore-errors (delete-file der-file)))))

(defun openclaw-chat-auth-identity ()
  "Return the device identity plist for this Emacs installation.
The plist has :file, :device-id and :public-key (raw base64url)."
  (let* ((file (expand-file-name openclaw-chat-identity-file))
         (mtime (and (file-exists-p file) (file-attribute-modification-time
                                           (file-attributes file)))))
    (if (and openclaw-chat-auth--identity-cache
             (equal (plist-get openclaw-chat-auth--identity-cache :file) file)
             (equal (plist-get openclaw-chat-auth--identity-cache :mtime) mtime))
        openclaw-chat-auth--identity-cache
      (unless (file-exists-p file)
        (make-directory (file-name-directory file) t)
        (openclaw-chat-auth--run-openssl
         (list "genpkey" "-algorithm" "ed25519" "-out" file))
        (set-file-modes file #o600)
        (setq mtime (file-attribute-modification-time (file-attributes file))))
      (set-file-modes file #o600)
      (let* ((raw (openclaw-chat-auth--public-key-raw file))
             (identity (list :file file
                             :mtime mtime
                             :device-id (openclaw-chat-auth--sha256-hex raw)
                             :public-key (openclaw-chat-auth--base64url raw))))
        (setq openclaw-chat-auth--identity-cache identity)
        identity))))

(defun openclaw-chat-auth-sign (identity payload)
  "Sign PAYLOAD with the Ed25519 key in IDENTITY, return base64url.
IDENTITY is the plist returned by `openclaw-chat-auth-identity'."
  (let ((payload-file (make-temp-file "openclaw-chat-payload-"))
        (sig-file (make-temp-file "openclaw-chat-sig-")))
    (unwind-protect
        (progn
          (let ((coding-system-for-write 'binary))
            (with-temp-buffer
              (set-buffer-multibyte nil)
              (insert payload)
              (write-region (point-min) (point-max) payload-file nil 'silent)))
          (openclaw-chat-auth--run-openssl
           (list "pkeyutl" "-sign" "-rawin"
                 "-inkey" (plist-get identity :file)
                 "-in" payload-file "-out" sig-file))
          (openclaw-chat-auth--base64url
           (with-temp-buffer
             (set-buffer-multibyte nil)
             (insert-file-contents-literally sig-file)
             (buffer-string))))
      (ignore-errors (delete-file payload-file))
      (ignore-errors (delete-file sig-file)))))

(defun openclaw-chat-auth-payload-v3 (identity client-id client-mode role scopes
                                                signed-at token nonce platform
                                                device-family)
  "Build the protocol v3 device-auth payload.
IDENTITY, CLIENT-ID, CLIENT-MODE, ROLE, SCOPES, SIGNED-AT, TOKEN,
NONCE, PLATFORM and DEVICE-FAMILY contribute fields in the exact order
required by the Gateway."
  (mapconcat #'identity
             (list "v3"
                   (plist-get identity :device-id)
                   client-id
                   client-mode
                   role
                   (mapconcat #'identity scopes ",")
                   (number-to-string signed-at)
                   (or token "")
                   nonce
                   (downcase (or platform ""))
                   (downcase (or device-family "")))
             "|"))

(provide 'openclaw-chat-auth)
;;; openclaw-chat-auth.el ends here
