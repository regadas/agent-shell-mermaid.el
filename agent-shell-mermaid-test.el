;;; agent-shell-mermaid-test.el --- Tests for agent-shell-mermaid -*- lexical-binding: t; -*-

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'agent-shell-markdown)
(require 'agent-shell-mermaid)

(defmacro agent-shell-mermaid-test--with-temp-cache (&rest body)
  "Run BODY with `agent-shell-mermaid-cache-directory' bound to a fresh temp dir."
  (declare (indent 0))
  `(let ((agent-shell-mermaid-cache-directory
          (make-temp-file "agent-shell-mermaid-test-" t)))
     (unwind-protect
         (progn ,@body)
       (ignore-errors
         (delete-directory agent-shell-mermaid-cache-directory t)))))

(ert-deftest agent-shell-mermaid-test-theme-and-svg-css ()
  "Semantic theme overrides map cleanly to Pele SVG and mmdc config JSON."
  (let* ((agent-shell-mermaid-theme
          '((:surface . "#dbeafe")
            (:border  . "#2563eb")
            (:series  . ("#ff0055" "#00aa88"))))
         (agent-shell-mermaid-svg-css
          ".pele-shape-diam polygon { fill: #fef3c7; }")
         (theme (append agent-shell-mermaid-theme
                        '((:bg          . "#ffffff")
                          (:fg          . "#000000")
                          (:surface     . "#f2f2f2")
                          (:surface-alt . "#e6e6e6")
                          (:border      . "#9f9f9f")
                          (:radius      . "4px"))))
         (raw "<svg style=\"--_bg:var(--pele-bg,#fff);font-family:var(--pele-font,sans-serif)\" fill=\"var(--_fg)\"><rect fill=\"var(--_s)\" stroke=\"var(--_b)\" style=\"rx:var(--_r)\"/><rect style=\"rx:var(--_r);opacity:0.5\" fill=\"color-mix(in srgb,var(--_a) 50%,var(--_bg))\"/><path fill=\"var(--pele-series-1,#4c78a8)\"/><path fill=\"var(--pele-series-2,#f58518)\"/><path fill=\"var(--pele-series-3,#54a24b)\"/></svg>")
         (out (agent-shell-mermaid--inline-pele-svg raw theme))
         (cfg (json-parse-string (agent-shell-mermaid--mmdc-config-json theme)
                                 :object-type 'alist)))
    ;; Pele SVG translation
    (should-not (string-match-p "var(--" out))
    (should-not (string-match-p "color-mix(" out))
    (should (string-match-p "fill=\"#000000\"" out))
    (should (string-match-p "fill=\"#dbeafe\"" out))
    (should (string-match-p "stroke=\"#2563eb\"" out))
    (should (string-match-p "fill=\"#ff0055\"" out))
    (should (string-match-p "fill=\"#00aa88\"" out))
    (should (string-match-p "fill=\"#54a24b\"" out))
    (should (string-match-p " rx=\"4\"/>" out))
    (should (string-match-p " rx=\"4\" style=\"opacity:0.5\"" out))
    (should (string-match-p "fill=\"#e6e6e6\"" out))
    (should (string-match-p "<style>\\.pele-shape-diam polygon { fill: #fef3c7; }</style>" out))
    ;; mmdc config JSON translation
    (should (equal (alist-get 'theme cfg) "base"))
    (let ((tv (alist-get 'themeVariables cfg)))
      (should (equal (alist-get 'primaryColor tv) "#dbeafe"))
      (should (equal (alist-get 'primaryBorderColor tv) "#2563eb"))
      (should (equal (alist-get 'pie1 tv) "#ff0055"))
      (should (equal (alist-get 'git1 tv) "#00aa88")))))

(ert-deftest agent-shell-mermaid-test-resolve-backend ()
  "Backend auto-detection prefers pele, then pelers, then mmdc."
  (cl-letf (((symbol-function 'executable-find)
             (lambda (cmd)
               (when (member cmd '("pelers" "mmdc"))
                 (concat "/usr/bin/" cmd)))))
    (let ((agent-shell-mermaid-backend 'auto))
      (should (equal (agent-shell-mermaid--resolve-backend)
                     '(pelers . "/usr/bin/pelers"))))
    (let ((agent-shell-mermaid-backend 'mmdc))
      (should (equal (agent-shell-mermaid--resolve-backend)
                     '(mmdc . "/usr/bin/mmdc"))))
    (let ((agent-shell-mermaid-backend 'pele))
      (should-not (agent-shell-mermaid--resolve-backend)))))

(ert-deftest agent-shell-mermaid-test-sync-render-and-toggle ()
  "Completed mermaid block renders, round-trips markdown, and toggles source."
  (skip-unless (and (display-graphic-p)
                    (image-type-available-p 'svg)
                    (executable-find agent-shell-mermaid-pele-program)))
  (agent-shell-mermaid-test--with-temp-cache
    (let ((agent-shell-mermaid-backend 'pele)
          (agent-shell-mermaid-async nil)
          (src "Before\n\n```mermaid\nflowchart LR\n  A[Start] --> B[End]\n```\n\nAfter\n"))
      (with-temp-buffer
        (agent-shell-mermaid-mode 1)
        (insert src)
        (agent-shell-markdown-replace-markup :force t)
        (goto-char (point-min))
        (search-forward "```mermaid")
        (let* ((pos (match-beginning 0))
               (img (get-text-property pos 'display))
               (km (get-text-property pos 'keymap))
               (after-pos (save-excursion (search-forward "After") (match-beginning 0))))
          (should (eq (car-safe img) 'image))
          (should (> (car (image-size img t)) 0))
          (should (get-text-property pos 'agent-shell-markdown-frozen))
          (should (eq (lookup-key km "s") #'agent-shell-mermaid-toggle-source))
          (should (closurep (lookup-key km [mouse-1])))
          (should-not (get-text-property after-pos 'display))
          (should (equal (agent-shell-markdown-reconstruct (point-min) (point-max)) src))
          ;; Toggle to source and back to image
          (goto-char pos)
          (agent-shell-mermaid-toggle-source)
          (should-not (get-text-property pos 'display))
          (should (eq (lookup-key (get-text-property pos 'keymap) "s")
                      #'agent-shell-mermaid-toggle-source))
          (agent-shell-mermaid-toggle-source)
          (should (eq (car-safe (get-text-property pos 'display)) 'image))
          ;; Disabling the mode removes display and buffer-local hook
          (agent-shell-mermaid-mode -1)
          (should-not (get-text-property pos 'display))
          (should-not (memq #'agent-shell-mermaid--render
                            agent-shell-markdown-render-functions)))))))

(ert-deftest agent-shell-mermaid-test-streaming-incomplete-fence ()
  "An open mermaid fence stays raw until its closing fence arrives."
  (skip-unless (and (display-graphic-p)
                    (image-type-available-p 'svg)
                    (executable-find agent-shell-mermaid-pele-program)))
  (agent-shell-mermaid-test--with-temp-cache
    (let ((agent-shell-mermaid-backend 'pele)
          (agent-shell-mermaid-async nil))
      (with-temp-buffer
        (agent-shell-mermaid-mode 1)
        (insert "```mermaid\nflowchart LR\n  A --> B")
        (agent-shell-markdown-replace-markup)
        (should-not (get-text-property (point-min) 'display))
        (should-not (get-text-property (point-min) 'agent-shell-markdown-frozen))
        (goto-char (point-max))
        (insert "\n```\n")
        (agent-shell-markdown-replace-markup)
        (should (eq (car-safe (get-text-property (point-min) 'display)) 'image))))))

(ert-deftest agent-shell-mermaid-test-async-render-and-invalid-fallback ()
  "Async rendering populates valid diagrams and falls back to code on errors."
  (skip-unless (and (display-graphic-p)
                    (image-type-available-p 'svg)
                    (executable-find agent-shell-mermaid-pele-program)))
  (agent-shell-mermaid-test--with-temp-cache
    (let ((agent-shell-mermaid-backend 'pele)
          (agent-shell-mermaid-async t)
          (buf (generate-new-buffer "*agent-shell-mermaid-async-test*")))
      (unwind-protect
          (with-current-buffer buf
            (agent-shell-mermaid-mode 1)
            (insert "```mermaid\nsequenceDiagram\n  Alice->>Bob: Hi\n```\n\n```mermaid\ninvalid @@@ mermaid\n```\n")
            (agent-shell-markdown-replace-markup :force t)
            ;; Wait up to 3s for both async processes to settle
            (let ((deadline (+ (float-time) 3.0)))
              (while (and (< (float-time) deadline)
                          (or (not (eq (car-safe (get-text-property (point-min) 'display)) 'image))
                              (save-excursion
                                (goto-char (point-min))
                                (search-forward "invalid @@@ mermaid" nil t)
                                (not (string-match-p "mermaid" (buffer-string))))))
                (accept-process-output nil 0.05)))
            ;; Wait a tiny extra tick for the invalid fallback sentinel
            (let ((deadline (+ (float-time) 2.0)))
              (while (and (< (float-time) deadline)
                          (save-excursion
                            (goto-char (point-min))
                            (and (search-forward "invalid @@@ mermaid" nil t)
                                 (get-text-property (match-beginning 0) 'agent-shell-mermaid-body))))
                (accept-process-output nil 0.05)))
            ;; First block rendered as image
            (should (eq (car-safe (get-text-property (point-min) 'display)) 'image))
            ;; Second block fell back cleanly (not stuck frozen as mermaid body, no image)
            (goto-char (point-min))
            (should (search-forward "invalid @@@ mermaid" nil t))
            (should-not (get-text-property (match-beginning 0) 'display))
            (should-not (get-text-property (match-beginning 0) 'agent-shell-mermaid-body)))
        (when (buffer-live-p buf) (kill-buffer buf))))))

(provide 'agent-shell-mermaid-test)
;;; agent-shell-mermaid-test.el ends here
