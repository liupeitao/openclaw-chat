;;; openclaw-chat-models.el --- Agent and model catalog for openclaw-chat -*- lexical-binding: t; -*-

;; Copyright (C) 2026 The openclaw-chat Authors
;;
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

;; Reads the agent roster and the model catalog from the Gateway, and
;; reads or changes the model of one session.  Every value that reaches
;; the UI is copied through a field whitelist, so provider endpoints,
;; auth material, account locators and runtime request parameters are
;; never displayed or logged.  Nothing here writes Gateway
;; configuration: a model change is a `sessions.patch' on one session
;; key, and the result is verified by re-reading that session.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'openclaw-chat-ws)

(defcustom openclaw-chat-default-model nil
  "Model reference offered first when creating a session.
Nil offers the Gateway default, which omits `model' from
`sessions.create' so the agent default applies.  A non-nil value must
be a \"PROVIDER/MODEL\" reference as returned by
`openclaw-chat-fetch-models'."
  :type '(choice (const :tag "Gateway default" nil) string)
  :group 'openclaw-chat)

(defconst openclaw-chat-models--row-fields
  '(id name provider family available manualSelectionAllowed
    unavailableReason recommended)
  "Model row fields copied into a display plist.")

(defconst openclaw-chat-models--agent-fields '(id name kind)
  "Agent row fields copied into a display plist.")

(defconst openclaw-chat-models--session-fields
  '(key sessionId agentId displayName model modelProvider
    modelDisplayName modelOverrideSource runtimeSelectionLocked
    thinkingDefault)
  "Session row fields copied into a display plist.")

(defun openclaw-chat-models--field (row field)
  "Return FIELD from ROW, or nil when it is absent or JSON null."
  (let ((value (openclaw-chat-ws--aget row field)))
    (unless (eq value :null) value)))

(defun openclaw-chat-models--flag (value)
  "Return a tri-state flag for a decoded JSON boolean VALUE.
The result is non-nil for JSON true, nil for JSON false, and the
symbol `unknown' when the Gateway sent neither the field nor a value
this client can interpret."
  (cond
   ((eq value :false) nil)
   ((eq value :null) 'unknown)
   ((null value) 'unknown)
   (t t)))

(defun openclaw-chat-models--string (value)
  "Return VALUE when it is a non-empty string, else nil."
  (and (stringp value) (not (string-empty-p value)) value))

(defun openclaw-chat-models--request (method params)
  "Send METHOD with PARAMS and return the response payload.
Signal `openclaw-chat-not-connected' without a connection and
`openclaw-chat-error' with a diagnosable message when the Gateway
rejects the request.  Request and response bodies are never logged."
  (unless (openclaw-chat-ws-connected-p)
    (signal 'openclaw-chat-not-connected nil))
  (let* ((result (openclaw-chat-request-sync method params))
         (ok (nth 0 result))
         (payload (nth 1 result))
         (error (nth 2 result)))
    (if ok
        payload
      (signal 'openclaw-chat-error
              (list (format "%s failed: %s"
                            method
                            (openclaw-chat-ws--format-error error)))))))

(defun openclaw-chat-models--require-method (method)
  "Signal `openclaw-chat-error' unless the Gateway advertises METHOD."
  (unless (openclaw-chat-ws-method-available-p method)
    (signal 'openclaw-chat-error
            (list (format "Gateway does not advertise %s; update the Gateway or use the OpenClaw CLI"
                          method)))))

(defun openclaw-chat-models--scoped-catalog-p ()
  "Return non-nil when the Gateway advertises session-scoped catalogs."
  (openclaw-chat-ws-capability-p "session-scoped-model-catalog"))

(defun openclaw-chat-models--row->plist (row)
  "Convert one `models.list' ROW to a display plist.
Only whitelisted fields are copied; the reference is derived from
`provider' and `id'."
  (let ((provider (openclaw-chat-models--string
                   (openclaw-chat-models--field row 'provider)))
        (id (openclaw-chat-models--string
             (openclaw-chat-models--field row 'id)))
        (name (openclaw-chat-models--string
               (openclaw-chat-models--field row 'name))))
    (list :id id
          :name (or name id)
          :provider provider
          :family (openclaw-chat-models--string
                   (openclaw-chat-models--field row 'family))
          :ref (when (and provider id) (concat provider "/" id))
          :available (openclaw-chat-models--flag
                      (openclaw-chat-models--field row 'available))
          :manual-allowed (openclaw-chat-models--flag
                           (openclaw-chat-models--field
                            row 'manualSelectionAllowed))
          :unavailable-reason (openclaw-chat-models--string
                               (openclaw-chat-models--field
                                row 'unavailableReason))
          :recommended (openclaw-chat-models--flag
                        (openclaw-chat-models--field row 'recommended)))))

(defun openclaw-chat-models--agent-row->plist (row)
  "Convert one `agents.list' ROW to a display plist."
  (let* ((id (openclaw-chat-models--string
              (openclaw-chat-models--field row 'id)))
         (name (openclaw-chat-models--string
                (openclaw-chat-models--field row 'name)))
         (model (openclaw-chat-models--field row 'model))
         (primary (and (listp model)
                       (openclaw-chat-models--string
                        (openclaw-chat-models--field model 'primary)))))
    (list :id id
          :name (or name id)
          :kind (openclaw-chat-models--string
                 (openclaw-chat-models--field row 'kind))
          :model-primary primary)))

(defun openclaw-chat-session-row->plist (row)
  "Convert one session ROW to a display plist."
  (let* ((model (openclaw-chat-models--string
                 (openclaw-chat-models--field row 'model)))
         (provider (openclaw-chat-models--string
                    (openclaw-chat-models--field row 'modelProvider)))
         (source (openclaw-chat-ws--aget row 'modelOverrideSource)))
    (list :key (openclaw-chat-models--string
                (openclaw-chat-models--field row 'key))
          :session-id (openclaw-chat-models--string
                       (openclaw-chat-models--field row 'sessionId))
          :agent-id (openclaw-chat-models--string
                     (openclaw-chat-models--field row 'agentId))
          :display-name (openclaw-chat-models--string
                         (openclaw-chat-models--field row 'displayName))
          :model model
          :model-provider provider
          :model-ref (when (and model provider) (concat provider "/" model))
          :model-display-name (openclaw-chat-models--string
                               (openclaw-chat-models--field
                                row 'modelDisplayName))
          :model-source (cond
                         ((stringp source) source)
                         ((eq source :null) 'none)
                         (t 'unknown))
          :selection-locked (openclaw-chat-models--flag
                             (openclaw-chat-models--field
                              row 'runtimeSelectionLocked))
          :thinking-default (openclaw-chat-models--string
                             (openclaw-chat-models--field
                              row 'thinkingDefault)))))

(defun openclaw-chat-model-ref (model)
  "Return the \"PROVIDER/MODEL\" reference of MODEL, or nil.
MODEL is a model plist from `openclaw-chat-fetch-models'."
  (let ((provider (plist-get model :provider))
        (id (plist-get model :id)))
    (when (and (stringp provider) (stringp id)
               (not (string-empty-p provider))
               (not (string-empty-p id)))
      (concat provider "/" id))))

(defun openclaw-chat-fetch-agents ()
  "Return a plist describing the Gateway agent roster.
The plist has :agents, :default-id, :selection-required and
:ownership.  Signal `openclaw-chat-error' when the roster cannot be
read."
  (openclaw-chat-models--require-method "agents.list")
  (let* ((payload (openclaw-chat-models--request
                   "agents.list" (openclaw-chat-ws--object)))
         (rows (openclaw-chat-models--field payload 'agents))
         (agents (mapcar #'openclaw-chat-models--agent-row->plist
                         (if (listp rows) rows '()))))
    (list :agents agents
          :default-id (openclaw-chat-models--string
                       (openclaw-chat-models--field payload 'defaultId))
          :selection-required (openclaw-chat-models--flag
                               (openclaw-chat-models--field
                                payload 'selectionRequired))
          :ownership (openclaw-chat-models--string
                      (openclaw-chat-models--field payload 'ownership)))))

(defun openclaw-chat-fetch-models (&optional session-key agent-id)
  "Return a plist describing the Gateway model catalog.
SESSION-KEY scopes the read to that session's saved agent and account
selection.  AGENT-ID previews the catalog of a new session.  Both are
sent only when the Gateway advertises `session-scoped-model-catalog';
otherwise the read is unscoped and :scoped is nil, because an older
Gateway rejects the fields instead of ignoring them.  The plist has
:models, :scoped, :refresh-failed, :refresh-failures, :restricted and
:policy-default-model.  Signal `openclaw-chat-error' when the catalog
cannot be read."
  (openclaw-chat-models--require-method "models.list")
  (let ((params (openclaw-chat-ws--object))
        (scoped (openclaw-chat-models--scoped-catalog-p)))
    (when scoped
      (when (openclaw-chat-models--string session-key)
        (puthash "sessionKey" session-key params))
      (when (and (not (openclaw-chat-models--string session-key))
                 (openclaw-chat-models--string agent-id))
        (puthash "agentId" agent-id params)))
    (let* ((payload (openclaw-chat-models--request "models.list" params))
           (rows (openclaw-chat-models--field payload 'models))
           (failures (openclaw-chat-models--field payload 'refreshFailures))
           (policy (openclaw-chat-models--field payload 'modelSelectionPolicy)))
      (list :models (mapcar #'openclaw-chat-models--row->plist
                            (if (listp rows) rows '()))
            :scoped scoped
            :refresh-failed (openclaw-chat-models--flag
                             (openclaw-chat-models--field payload 'refreshFailed))
            :refresh-failures
            (mapcar (lambda (failure)
                      (list :acquisition
                            (openclaw-chat-models--string
                             (openclaw-chat-models--field failure 'acquisition))
                            :provider
                            (openclaw-chat-models--string
                             (openclaw-chat-models--field failure 'provider))))
                    (if (listp failures) failures '()))
            :restricted (if (listp policy)
                            (openclaw-chat-models--flag
                             (openclaw-chat-models--field policy 'restricted))
                          'unknown)
            :policy-default-model
            (openclaw-chat-models--string
             (and (listp policy)
                  (openclaw-chat-models--field policy 'defaultModel)))))))

(defun openclaw-chat-describe-session (key)
  "Return the display plist the Gateway reports for session KEY."
  (openclaw-chat-models--require-method "sessions.describe")
  (let* ((payload (openclaw-chat-models--request
                   "sessions.describe"
                   (openclaw-chat-ws--object "key" key)))
         (row (openclaw-chat-models--field payload 'session)))
    (unless (listp row)
      (signal 'openclaw-chat-error
              (list (format "sessions.describe returned no session row for %s"
                            key))))
    (openclaw-chat-session-row->plist row)))

(defun openclaw-chat-model-selectable-p (model)
  "Return non-nil when MODEL may be offered as a manual choice.
Rows the Gateway marks as not manually selectable and rows it reports
as unavailable are excluded.  A row without either field is offered;
the Gateway checks the policy again when the model is selected."
  (and (not (eq (plist-get model :manual-allowed) nil))
       (not (eq (plist-get model :available) nil))
       (stringp (plist-get model :ref))))

(defun openclaw-chat-model-label (model)
  "Return a one-line display label for MODEL."
  (let ((ref (or (plist-get model :ref) (plist-get model :id) "?"))
        (name (plist-get model :name))
        (family (plist-get model :family)))
    (concat ref
            (when (and name (not (equal name (plist-get model :id))))
              (format "  %s" name))
            (when family (format "  [%s]" family))
            (when (eq (plist-get model :recommended) t) "  (recommended)"))))

(defun openclaw-chat-model-choices (models)
  "Return an alist of (LABEL . MODEL) for the selectable MODELS."
  (mapcar (lambda (model)
            (cons (openclaw-chat-model-label model) model))
          (cl-remove-if-not #'openclaw-chat-model-selectable-p models)))

(defun openclaw-chat-model-excluded (models)
  "Return the MODELS that cannot be offered as a manual choice."
  (cl-remove-if #'openclaw-chat-model-selectable-p models))

(defun openclaw-chat-model-excluded-summary (models)
  "Return a one-line summary of the MODELS that are not offered."
  (let ((excluded (openclaw-chat-model-excluded models)))
    (if (null excluded)
        ""
      (format "%d model(s) not offered: %s"
              (length excluded)
              (mapconcat
               (lambda (model)
                 (format "%s%s"
                         (or (plist-get model :ref)
                             (plist-get model :id)
                             "?")
                         (cond
                          ((plist-get model :unavailable-reason)
                           (format " (%s)"
                                   (plist-get model :unavailable-reason)))
                          ((eq (plist-get model :manual-allowed) nil)
                           " (not manually selectable)")
                          (t ""))))
               excluded
               ", ")))))

(defun openclaw-chat-patch-session-model (key agent-id model &optional session-id)
  "Set the model of session KEY and return (OK PAYLOAD ERROR).
MODEL is a \"PROVIDER/MODEL\" reference, or nil to clear the session
override so the agent default applies again.  AGENT-ID, when given,
must match the session's agent.  SESSION-ID, when given, is sent as
`expectedSessionId' so a replaced session is rejected instead of
mutated.  This call never reports success on its own: callers verify
the result with `openclaw-chat-describe-session'."
  (openclaw-chat-models--require-method "sessions.patch")
  (let ((params (openclaw-chat-ws--object "key" key)))
    (when (openclaw-chat-models--string agent-id)
      (puthash "agentId" agent-id params))
    (when (openclaw-chat-models--string session-id)
      (puthash "expectedSessionId" session-id params))
    (puthash "model" (or model :null) params)
    (openclaw-chat-request-sync "sessions.patch" params)))

(defun openclaw-chat-model-mismatch (requested actual)
  "Return a description when ACTUAL does not match REQUESTED, else nil.
REQUESTED is a model reference string or a model plist.  ACTUAL is a
session plist from `openclaw-chat-describe-session' or a reference
string."
  (let ((requested-ref (if (stringp requested)
                           requested
                         (openclaw-chat-model-ref requested)))
        (actual-ref (if (stringp actual)
                        actual
                      (plist-get actual :model-ref))))
    (cond
     ((null requested-ref) nil)
     ((null actual-ref)
      (format "the Gateway reports no model for the session (requested %s)"
              requested-ref))
     ((equal requested-ref actual-ref) nil)
     (t (format "the Gateway reports %s, not the requested %s"
                actual-ref requested-ref)))))

(defun openclaw-chat-models--flag-text (flag)
  "Return display text for a tri-state FLAG."
  (cond
   ((eq flag t) "yes")
   ((eq flag nil) "no")
   (t "not reported by the Gateway")))

(defun openclaw-chat-session-config-lines (config &optional catalog)
  "Return display lines for session CONFIG, optionally with CATALOG.
CONFIG is a plist from `openclaw-chat-describe-session'.  CATALOG is a
plist from `openclaw-chat-fetch-models'."
  (let ((source (plist-get config :model-source)))
    (append
     (list (format "Session: %s" (or (plist-get config :key) "-"))
           (format "Agent: %s" (or (plist-get config :agent-id) "-"))
           (format "Model: %s" (or (plist-get config :model-ref)
                                   (plist-get config :model-display-name)
                                   "not reported by the Gateway"))
           (format "Model source: %s"
                   (cond
                    ((equal source "user") "session override")
                    ((equal source "default") "agent default")
                    ((equal source "auto") "automatic fallback")
                    ((eq source 'none) "no session override")
                    (t "not reported by the Gateway")))
           (format "Selection locked: %s"
                   (openclaw-chat-models--flag-text
                    (plist-get config :selection-locked))))
     (when catalog
       (let ((models (plist-get catalog :models)))
         (append
          (list (format "Catalog: %d model(s), %d selectable"
                        (length models)
                        (length (openclaw-chat-model-choices models)))
                (format "Catalog scoped to this session: %s"
                        (if (plist-get catalog :scoped) "yes" "no"))
                (format "Catalog refresh failed: %s"
                        (openclaw-chat-models--flag-text
                         (plist-get catalog :refresh-failed))))
          (when (plist-get catalog :refresh-failures)
            (list (format "Refresh failures: %s"
                          (mapconcat (lambda (failure)
                                       (format "%s/%s"
                                               (or (plist-get failure :acquisition)
                                                   "?")
                                               (or (plist-get failure :provider)
                                                   "?")))
                                     (plist-get catalog :refresh-failures)
                                     ", "))))
          (let ((summary (openclaw-chat-model-excluded-summary models)))
            (when (not (string-empty-p summary))
              (list summary)))))))))

(provide 'openclaw-chat-models)
;;; openclaw-chat-models.el ends here
