;;; perf-test.el --- Reproducible performance checks for openclaw-chat -*- lexical-binding: t; -*-

;; Copyright (C) 2026 The openclaw-chat Authors

;;; Commentary:

;; Synthesizes a long transcript and a high-rate stream, then prints elapsed
;; times.  This is a microbenchmark of the Emacs-side reducer, not a network
;; benchmark; live first-token latency is reported by test/live/live-test.el.
;;
;; Run:
;;   emacs -Q --batch -L lisp -L .test-packages/websocket-* \
;;         -l test/perf/perf-test.el

;;; Code:

(require 'benchmark)
(require 'openclaw-chat)

(defun openclaw-chat-perf--message (i)
  "Return a synthetic message plist for index I."
  (let ((role (if (cl-evenp i) "user" "assistant"))
        (body (make-string 180 (+ ?a (% i 26)))))
    (list (cons 'role role)
          (cons 'content
                (if (equal role "user")
                    (format "message %d: %s" i body)
                  (list (list (cons 'type "text")
                              (cons 'text (format "reply %d: %s" i body))))))
          (cons 'timestamp (+ 1700000000000 (* i 1000))))))

(let ((openclaw-chat-buffer-name "*OpenClaw Chat Perf*")
      (messages (cl-loop for i below 1500 collect (openclaw-chat-perf--message i))))
  (let ((buffer (get-buffer-create openclaw-chat-buffer-name)))
    (unwind-protect
        (with-current-buffer buffer
          (openclaw-chat-mode)
          (openclaw-chat--setup-buffer)
          (setq-local openclaw-chat--session
                      (list :key "agent:perf:main" :agent-id "perf"))
          (let ((render (benchmark-run 1
                          (openclaw-chat--render-history messages))))
            (princ (format "PERF render_1500_messages_ms=%.2f gc_runs=%d\n"
                           (* 1000 (nth 0 render)) (nth 1 render))))
          (let ((text-bytes (buffer-size)))
            (princ (format "PERF rendered_buffer_chars=%d\n" text-bytes)))
          ;; Stream: 10,000 appends of 8 chars, flush every 50 appends.
          (openclaw-chat--stream-begin "perf-run" "")
          (let ((stream (benchmark-run 1
                          (dotimes (i 10000)
                            (openclaw-chat--stream-append "abcdefgh")
                            (when (zerop (% (1+ i) 50))
                              (openclaw-chat--stream-flush))))))
            (princ (format "PERF stream_10000_deltas_ms=%.2f gc_runs=%d\n"
                           (* 1000 (nth 0 stream)) (nth 1 stream))))
          (openclaw-chat--stream-finish nil nil nil)
          (princ (format "PERF final_buffer_chars=%d stream_text_chars=%d\n"
                         (buffer-size)
                         (save-excursion
                           (goto-char (point-min))
                           (if (search-forward "Assistant" nil t)
                               (- (point-max) (point)) 0)))))
      (when (buffer-live-p buffer)
        (kill-buffer buffer)))))

;;; perf-test.el ends here
