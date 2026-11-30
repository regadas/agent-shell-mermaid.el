;;; agent-shell-mermaid-test.el --- Tests for agent-shell-mermaid -*- lexical-binding: t; -*-

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'agent-shell-markdown nil t)
(require 'agent-shell-mermaid)

(declare-function agent-shell-markdown-replace-markup "agent-shell-markdown")
(declare-function agent-shell-markdown-reconstruct "agent-shell-markdown")
(declare-function agent-shell-markdown--style-source-blocks "agent-shell-markdown")
(defvar agent-shell-markdown-image-max-width)
(defvar agent-shell-markdown-render-functions)

(defmacro agent-shell-mermaid-test--with-temp-cache (&rest body)
  "Run BODY with `agent-shell-mermaid-cache-directory' bound to a fresh temp dir."
  (declare (indent 0))
  `(let ((agent-shell-mermaid-cache-directory
          (make-temp-file "agent-shell-mermaid-test-" t)))
     (unwind-protect
         (progn ,@body)
       (ignore-errors
         (delete-directory agent-shell-mermaid-cache-directory t)))))

(defmacro agent-shell-mermaid-test--with-mock-display (&rest body)
  "Run BODY with GUI display, image creation, and a temp cache mocked."
  (declare (indent 0))
  `(agent-shell-mermaid-test--with-temp-cache
     (cl-letf (((symbol-function 'display-graphic-p) (lambda (&optional _) t))
               ((symbol-function 'image-type-available-p) (lambda (_) t))
               ((symbol-function 'create-image)
                (lambda (file &optional type _data-p &rest props)
                  `(image :type ,(or type 'svg) :file ,file ,@props)))
               ((symbol-function 'image-flush) #'ignore))
       (let ((agent-shell-markdown-image-max-width 400))
         ,@body))))

(defun agent-shell-mermaid-test--make-context (blocks)
  "Build a render context alist from BLOCKS of `(START END BODY)'."
  `((:source-blocks
     . ,(mapcar (lambda (b)
                  `((:language . "mermaid")
                    (:complete . t)
                    (:body . ,(nth 2 b))
                    (:block . ((:start . ,(copy-marker (nth 0 b)))
                               (:end . ,(copy-marker (nth 1 b)))))))
                blocks))))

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
  "Backend auto-detection prefers pele-el, then pele, pelers, and mmdc."
  (cl-letf (((symbol-function 'executable-find)
             (lambda (cmd)
               (when (member cmd '("pelers" "mmdc"))
                 (concat "/usr/bin/" cmd))))
            ((symbol-function 'agent-shell-mermaid--pele-el-available-p)
             (lambda () nil)))
    (let ((agent-shell-mermaid-backend 'auto))
      (should (equal (agent-shell-mermaid--resolve-backend)
                     '(pelers . "/usr/bin/pelers"))))
    (let ((agent-shell-mermaid-backend 'mmdc))
      (should (equal (agent-shell-mermaid--resolve-backend)
                     '(mmdc . "/usr/bin/mmdc"))))
    (let ((agent-shell-mermaid-backend 'pele))
      (should-not (agent-shell-mermaid--resolve-backend)))
    (let ((agent-shell-mermaid-backend 'pele-el))
      (should-not (agent-shell-mermaid--resolve-backend))))
  (cl-letf (((symbol-function 'executable-find)
             (lambda (cmd) (concat "/usr/bin/" cmd)))
            ((symbol-function 'agent-shell-mermaid--pele-el-available-p)
             (lambda () t)))
    (let ((agent-shell-mermaid-backend 'auto))
      (should (equal (agent-shell-mermaid--resolve-backend)
                     '(pele-el . pele))))))

(ert-deftest agent-shell-mermaid-test-pele-el-backend ()
  "The optional `pele-el' backend renders sync/async and handles errors."
  (agent-shell-mermaid-test--with-temp-cache
    (let* ((theme '((:bg . "#ffffff") (:fg . "#111111") (:surface . "#eeeeee")))
           (agent-shell-mermaid-svg-css ".node rect { fill: #dbeafe; }")
           (sync-file (expand-file-name "sync.svg" agent-shell-mermaid-cache-directory))
           (async-file (expand-file-name "async.svg" agent-shell-mermaid-cache-directory))
           (seen-opts nil))
      (cl-letf (((symbol-function 'pele-render)
                 (lambda (source &optional opts)
                   (setq seen-opts opts)
                   (if (string-match-p "invalid" source)
                       (error "Pele error")
                     (list :ok t :svg "<svg><g class=\"node\"><rect/></g></svg>"))))
                ((symbol-function 'pele-render-async)
                 (lambda (source cb &optional opts)
                   (setq seen-opts opts)
                   (cond
                    ((string-match-p "throw" source) (error "No module"))
                    ((string-match-p "invalid" source)
                     (funcall cb '(:ok nil :error (:message "bad"))))
                    (t
                     (funcall cb '(:ok t :svg "<svg><rect/></svg>")))))))
        ;; Sync success: passes `--pele-*' theme without overriding font-mono and injects CSS
        (should (equal (agent-shell-mermaid--render-sync
                        'pele-el 'pele "flowchart LR\nA-->B" theme sync-file)
                       sync-file))
        (let ((theme-alist (plist-get seen-opts :theme)))
          (should (equal (cdr (assoc "--pele-bg" theme-alist)) "#ffffff"))
          (should-not (assoc "--pele-font-mono" theme-alist)))
        (with-temp-buffer
          (insert-file-contents sync-file)
          (should (string-match-p "<style>\\.node rect { fill: #dbeafe; }</style>"
                                  (buffer-string))))
        ;; Sync failure returns nil
        (should-not (agent-shell-mermaid--render-sync
                     'pele-el 'pele "invalid" theme sync-file))
        ;; Async success
        (let (got)
          (agent-shell-mermaid--render-async
           'pele-el 'pele "flowchart LR\nA-->B" theme async-file
           (lambda (f) (setq got f)))
          (should (equal got async-file))
          (should (file-exists-p async-file)))
        ;; Async invalid diagram -> callback gets nil
        (let ((got :unset))
          (agent-shell-mermaid--render-async
           'pele-el 'pele "invalid" theme async-file
           (lambda (f) (setq got f)))
          (should-not got))
        ;; Async synchronous error (e.g. missing native module) -> callback gets nil
        (let ((got :unset))
          (agent-shell-mermaid--render-async
           'pele-el 'pele "throw" theme async-file
           (lambda (f) (setq got f)))
          (should-not got))))))

(ert-deftest agent-shell-mermaid-test-cache-dir-per-user ()
  "Default cache directory is scoped to `user-uid' and created with `#o700'."
  (let ((agent-shell-mermaid-cache-directory nil))
    (should (equal (agent-shell-mermaid--cache-dir)
                   (expand-file-name
                    (format "agent-shell-mermaid-%d" (user-uid))
                    temporary-file-directory))))
  (agent-shell-mermaid-test--with-temp-cache
    (let ((subdir (expand-file-name "nested-cache" agent-shell-mermaid-cache-directory)))
      (agent-shell-mermaid--ensure-cache-dir subdir)
      (should (file-directory-p subdir))
      (unless (memq system-type '(windows-nt ms-dos))
        (should (eq (file-modes subdir) #o700))))))

(ert-deftest agent-shell-mermaid-test-mode-disable-and-reenable ()
  "Disabling `agent-shell-mermaid-mode' unfreezes blocks so re-enabling renders."
  (agent-shell-mermaid-test--with-mock-display
    (let ((agent-shell-mermaid-backend 'pele-el)
          (agent-shell-mermaid-async nil)
          (restyled 0))
      (cl-letf (((symbol-function 'agent-shell-mermaid--pele-el-available-p)
                 (lambda () t))
                ((symbol-function 'pele-render)
                 (lambda (_src &optional _opts)
                   '(:ok t :svg "<svg><rect/></svg>")))
                ((symbol-function 'agent-shell-markdown--style-source-blocks)
                 (lambda (&rest _) (cl-incf restyled))))
        (with-temp-buffer
          (agent-shell-mermaid-mode 1)
          (insert "Before\n")
          (let ((b-start (point)))
            (insert "```mermaid\nflowchart LR\n  A --> B\n```\n")
            (let ((b-end (point)))
              (insert "After\n")
              (let ((ctx (agent-shell-mermaid-test--make-context
                          (list (list b-start b-end "flowchart LR\n  A --> B")))))
                (agent-shell-mermaid--render ctx)
                (should (eq (car-safe (get-text-property b-start 'display)) 'image))
                (should (get-text-property b-start 'agent-shell-markdown-frozen))
                (should (get-text-property b-start 'agent-shell-mermaid-body))
                (should (get-text-property b-start 'agent-shell-mermaid-render-id))
                ;; Disable mode: unfreezes, clears render-id/properties, keeps fences and point
                (goto-char b-end)
                (agent-shell-mermaid-mode -1)
                (should (= (point) b-end))
                (should (= restyled 0))
                (should (string-match-p "```mermaid" (buffer-string)))
                (should-not (get-text-property b-start 'display))
                (should-not (get-text-property b-start 'agent-shell-markdown-frozen))
                (should-not (get-text-property b-start 'agent-shell-mermaid-body))
                (should-not (get-text-property b-start 'agent-shell-mermaid-render-id))
                (should-not (get-text-property b-start 'rear-nonsticky))
                ;; Re-enable mode: block is no longer frozen and renders again
                (agent-shell-mermaid-mode 1)
                (agent-shell-mermaid--render ctx)
                (should (eq (car-safe (get-text-property b-start 'display)) 'image))
                (should (get-text-property b-start 'agent-shell-markdown-frozen))))))))))

(ert-deftest agent-shell-mermaid-test-adjacent-blocks ()
  "Adjacent Mermaid blocks with identical bodies stay independent on toggle."
  (agent-shell-mermaid-test--with-mock-display
    (let ((agent-shell-mermaid-backend 'pele-el)
          (agent-shell-mermaid-async nil)
          (same-body "flowchart LR\n  A --> B"))
      (cl-letf (((symbol-function 'agent-shell-mermaid--pele-el-available-p)
                 (lambda () t))
                ((symbol-function 'pele-render)
                 (lambda (_src &optional _opts)
                   '(:ok t :svg "<svg><rect/></svg>"))))
        (with-temp-buffer
          (agent-shell-mermaid-mode 1)
          (let ((b1-start (point)))
            (insert "```mermaid\nflowchart LR\n  A --> B\n```\n")
            (let ((b1-end (point))
                  (b2-start (point)))
              (insert "```mermaid\nflowchart LR\n  A --> B\n```\n")
              (let ((b2-end (point)))
                (agent-shell-mermaid--render
                 (agent-shell-mermaid-test--make-context
                  (list (list b1-start b1-end same-body)
                        (list b2-start b2-end same-body))))
                ;; `--span-at' never merges block 1 and block 2
                (should (equal (agent-shell-mermaid--span-at b1-start)
                               (cons b1-start b1-end)))
                (should (equal (agent-shell-mermaid--span-at (1+ b1-start))
                               (cons b1-start b1-end)))
                (should (equal (agent-shell-mermaid--span-at (1- b1-end))
                               (cons b1-start b1-end)))
                (should (equal (agent-shell-mermaid--span-at b2-start)
                               (cons b2-start b2-end)))
                (should (equal (agent-shell-mermaid--span-at (1+ b2-start))
                               (cons b2-start b2-end)))
                (should (equal (agent-shell-mermaid--span-at (1- b2-end))
                               (cons b2-start b2-end)))
                ;; Toggle block 2 at its first char: block 1 stays an image
                (goto-char b2-start)
                (agent-shell-mermaid-toggle-source)
                (should (eq (car-safe (get-text-property b1-start 'display)) 'image))
                (should-not (get-text-property b2-start 'display))
                (should-not (get-text-property b2-start 'agent-shell-mermaid-render-id))
                ;; Toggle block 2 back to image
                (agent-shell-mermaid-toggle-source)
                (should (eq (car-safe (get-text-property b1-start 'display)) 'image))
                (should (eq (car-safe (get-text-property b2-start 'display)) 'image))
                ;; Toggle block 1: block 2 stays an image
                (goto-char b1-start)
                (agent-shell-mermaid-toggle-source)
                (should-not (get-text-property b1-start 'display))
                (should (eq (car-safe (get-text-property b2-start 'display)) 'image))
                ;; Disable mode clears both adjacent blocks cleanly
                (agent-shell-mermaid-mode -1)
                (should-not (text-property-not-all (point-min) (point-max) 'display nil))
                (should-not (text-property-not-all (point-min) (point-max)
                                                   'agent-shell-markdown-frozen nil))
                (should-not (get-text-property b1-start 'agent-shell-mermaid-body))
                (should-not (get-text-property b2-start 'agent-shell-mermaid-body))))))))))

(ert-deftest agent-shell-mermaid-test-async-staleness ()
  "Stale async callbacks are ignored after mode-disable, refresh, or toggle."
  (agent-shell-mermaid-test--with-mock-display
    (let ((agent-shell-mermaid-backend 'pele-el)
          (agent-shell-mermaid-async t)
          (pending nil)
          (buf (generate-new-buffer "*agent-shell-mermaid-stale-test*")))
      (unwind-protect
          (cl-letf (((symbol-function 'agent-shell-mermaid--pele-el-available-p)
                     (lambda () t))
                    ((symbol-function 'pele-render-async)
                     (lambda (_src cb &optional _opts)
                       (setq pending (append pending (list cb))))))
            (with-current-buffer buf
              (agent-shell-mermaid-mode 1)
              (let ((b-start (point)))
                (insert "```mermaid\nflowchart LR\n  A --> B\n```\n")
                (let* ((b-end (point))
                       (ctx (agent-shell-mermaid-test--make-context
                             (list (list b-start b-end "flowchart LR\n  A --> B")))))
                  ;; 1. Late callback after mode disable is ignored
                  (agent-shell-mermaid--render ctx)
                  (should (= (length pending) 1))
                  (should (get-text-property b-start 'agent-shell-markdown-frozen))
                  (should (get-text-property b-start 'agent-shell-mermaid-render-id))
                  (agent-shell-mermaid-mode -1)
                  (should-not (get-text-property b-start 'agent-shell-markdown-frozen))
                  (funcall (pop pending) '(:ok t :svg "<svg><rect/></svg>"))
                  (should-not (get-text-property b-start 'display))
                  (should-not (get-text-property b-start 'agent-shell-markdown-frozen))
                  (should-not (get-text-property b-start 'agent-shell-mermaid-body))

                  ;; 2. Late callback after disable + re-enable is also ignored
                  (agent-shell-mermaid-mode 1)
                  (agent-shell-mermaid-clear-cache)
                  (agent-shell-mermaid--render ctx)
                  (should (= (length pending) 1))
                  (agent-shell-mermaid-mode -1)
                  (agent-shell-mermaid-mode 1)
                  (funcall (pop pending) '(:ok t :svg "<svg><rect/></svg>"))
                  (should-not (get-text-property b-start 'display))

                  ;; 3. Late callback after a newer refresh is ignored
                  (agent-shell-mermaid-clear-cache)
                  (agent-shell-mermaid--render ctx)
                  (agent-shell-mermaid-refresh t)
                  (should (= (length pending) 2))
                  (let ((cb-old (pop pending))
                        (cb-new (pop pending)))
                    ;; Stale failure must not unfreeze the block
                    (funcall cb-old '(:ok nil :error (:message "stale")))
                    (should (get-text-property b-start 'agent-shell-markdown-frozen))
                    (should-not (get-text-property b-start 'display))
                    ;; Newer callback applies the image
                    (funcall cb-new '(:ok t :svg "<svg><rect/></svg>"))
                    (should (eq (car-safe (get-text-property b-start 'display)) 'image)))

                  ;; 4. Late refresh callback after toggle-to-source is ignored
                  (agent-shell-mermaid-refresh t)
                  (should (= (length pending) 1))
                  (goto-char b-start)
                  (agent-shell-mermaid-toggle-source)
                  (should-not (get-text-property b-start 'display))
                  (funcall (pop pending) '(:ok t :svg "<svg><rect/></svg>"))
                  (should-not (get-text-property b-start 'display))))))
        (when (buffer-live-p buf) (kill-buffer buf))))))

(ert-deftest agent-shell-mermaid-test-async-startup-failure ()
  "Async CLI startup and stdin-write failures clean up and unfreeze blocks."
  (agent-shell-mermaid-test--with-mock-display
    (let ((count-temp-bufs
           (lambda ()
             (cl-count-if
              (lambda (b)
                (string-match-p "^ \\*agent-shell-mermaid-\\(out\\|err\\)\\*"
                                (buffer-name b)))
              (buffer-list)))))
      ;; 1. `make-process' error unfreezes block and leaks no buffers
      (let ((agent-shell-mermaid-backend 'pele)
            (agent-shell-mermaid-async t)
            (before (funcall count-temp-bufs))
            (buf (generate-new-buffer "*agent-shell-mermaid-fail-test*")))
        (unwind-protect
            (cl-letf (((symbol-function 'executable-find) (lambda (_) "/usr/bin/pele"))
                      ((symbol-function 'make-process)
                       (lambda (&rest _) (error "Cannot spawn pele"))))
              (with-current-buffer buf
                (agent-shell-mermaid-mode 1)
                (let ((b-start (point)))
                  (insert "```mermaid\nflowchart LR\n  A --> B\n```\n")
                  (agent-shell-mermaid--render-block
                   b-start (point) "flowchart LR\n  A --> B")
                  (should-not (get-text-property b-start 'display))
                  (should-not (get-text-property b-start 'agent-shell-markdown-frozen))
                  (should-not (get-text-property b-start 'agent-shell-mermaid-body))
                  (should-not (get-text-property b-start 'agent-shell-mermaid-render-id))
                  (should (= (funcall count-temp-bufs) before)))))
          (when (buffer-live-p buf) (kill-buffer buf))))
      ;; 2. `process-send-string' error detaches sentinel, deletes process,
      ;; invokes callback once, and cleans buffers
      (let ((before (funcall count-temp-bufs))
            (captured-sentinel nil)
            (dummy-proc nil)
            (calls 0)
            (got :unset)
            (out-file (expand-file-name "fail.svg" agent-shell-mermaid-cache-directory)))
        (unwind-protect
            (cl-letf (((symbol-function 'make-process)
                       (lambda (&rest plist)
                         (setq captured-sentinel (plist-get plist :sentinel)
                               dummy-proc (make-pipe-process
                                           :name "test-dummy"
                                           :buffer nil
                                           :noquery t
                                           :sentinel captured-sentinel))
                         dummy-proc))
                      ((symbol-function 'process-send-string)
                       (lambda (_p _s) (error "Broken pipe"))))
              (agent-shell-mermaid--render-async
               'pele "/usr/bin/pele" "flowchart LR\nA-->B" nil out-file
               (lambda (f) (cl-incf calls) (setq got f)))
              (should (processp dummy-proc))
              (should (eq (process-sentinel dummy-proc) #'ignore))
              (should-not (process-live-p dummy-proc))
              ;; Even if the original sentinel fires afterward, callback is not called twice
              (when captured-sentinel
                (funcall captured-sentinel dummy-proc "exited\n")))
          (when (and (processp dummy-proc) (process-live-p dummy-proc))
            (ignore-errors (delete-process dummy-proc))))
        (should (= calls 1))
        (should-not got)
        (should (= (funcall count-temp-bufs) before))))))

(ert-deftest agent-shell-mermaid-test-refresh-and-theme-change ()
  "Refresh and `on-theme-change' update active mode buffers cleanly."
  (agent-shell-mermaid-test--with-mock-display
    (let ((agent-shell-mermaid-backend 'pele-el)
          (agent-shell-mermaid-async nil)
          (agent-shell-mermaid-theme '((:bg . "#ffffff")))
          (render-count 0)
          (buf-on (generate-new-buffer "*agent-shell-mermaid-on*"))
          (buf-off (generate-new-buffer "*agent-shell-mermaid-off*")))
      (unwind-protect
          (cl-letf (((symbol-function 'agent-shell-mermaid--pele-el-available-p)
                     (lambda () t))
                    ((symbol-function 'pele-render)
                     (lambda (_src &optional _opts)
                       (cl-incf render-count)
                       '(:ok t :svg "<svg><rect/></svg>"))))
            (with-current-buffer buf-off
              (insert "```mermaid\nflowchart LR\n  X --> Y\n```\n"))
            (with-current-buffer buf-on
              (agent-shell-mermaid-mode 1)
              (let ((b1-start (point)))
                (insert "```mermaid\nflowchart LR\n  A --> B\n```\n\n")
                (let ((b1-end (1- (point)))
                      (b2-start (point)))
                  (insert "```mermaid\nflowchart LR\n  C --> D\n```\n")
                  (let ((b2-end (point)))
                    (agent-shell-mermaid--render
                     (agent-shell-mermaid-test--make-context
                      (list (list b1-start b1-end "flowchart LR\n  A --> B")
                            (list b2-start b2-end "flowchart LR\n  C --> D"))))
                    ;; Toggle block 2 to source view
                    (goto-char b2-start)
                    (agent-shell-mermaid-toggle-source)
                    (let ((file-before (plist-get (cdr (get-text-property b1-start 'display))
                                                  :file)))
                      (should (stringp file-before))
                      (should-not (get-text-property b2-start 'display))
                      ;; Theme change refreshes block 1, keeps block 2 in source
                      (let ((agent-shell-mermaid-theme '((:bg . "#111111"))))
                        (agent-shell-mermaid-on-theme-change)
                        (let ((file-after (plist-get (cdr (get-text-property b1-start 'display))
                                                     :file)))
                          (should (stringp file-after))
                          (should-not (equal file-before file-after)))
                        (should-not (get-text-property b2-start 'display))
                        ;; `refresh' with BYPASS-CACHE re-renders both blocks
                        (let ((count-before render-count))
                          (agent-shell-mermaid-refresh t)
                          (should (= render-count (+ count-before 2)))
                          (should (eq (car-safe (get-text-property b2-start 'display))
                                      'image)))))))))
            (with-current-buffer buf-off
              (should-not (get-text-property (point-min) 'display))))
        (when (buffer-live-p buf-on) (kill-buffer buf-on))
        (when (buffer-live-p buf-off) (kill-buffer buf-off))))))

(ert-deftest agent-shell-mermaid-test-mmdc-args-and-render ()
  "The `mmdc' backend builds args, renders sync/async, and cleans temp files."
  (agent-shell-mermaid-test--with-temp-cache
    (let ((agent-shell-mermaid-mmdc-scale 3)
          (agent-shell-mermaid-mmdc-extra-args '("-p" "/tmp/pup.json"))
          (temp-files
           (lambda ()
             (directory-files agent-shell-mermaid-cache-directory
                              nil "^\\.\\(in\\|out\\|cfg\\)-"))))
      ;; Args without config-file use -t dark / -t default
      (cl-letf (((symbol-function 'agent-shell-mermaid--dark-theme-p) (lambda () t)))
        (let ((args (agent-shell-mermaid--mmdc-args "/in.mmd" "/out.png")))
          (should (equal (cadr (member "-i" args)) "/in.mmd"))
          (should (equal (cadr (member "-o" args)) "/out.png"))
          (should (equal (cadr (member "-s" args)) "3"))
          (should (equal (cadr (member "-t" args)) "dark"))
          (should-not (member "-c" args))
          (should (equal (cadr (member "-p" args)) "/tmp/pup.json"))))
      (cl-letf (((symbol-function 'agent-shell-mermaid--dark-theme-p) (lambda () nil)))
        (should (equal (cadr (member "-t" (agent-shell-mermaid--mmdc-args "/in.mmd" "/out.png")))
                       "default")))
      ;; Args with config-file pass -c instead of -t
      (let ((args (agent-shell-mermaid--mmdc-args "/in.mmd" "/out.png" "/cfg.json")))
        (should (equal (cadr (member "-c" args)) "/cfg.json"))
        (should-not (member "-t" args)))

      ;; Sync and async render with theme overrides (creates .in, .out, .cfg)
      (let* ((agent-shell-mermaid-theme '((:bg . "#ffffff")))
             (theme '((:bg . "#ffffff") (:fg . "#000000")))
             (sync-out (expand-file-name "sync.png" agent-shell-mermaid-cache-directory))
             (async-out (expand-file-name "async.png" agent-shell-mermaid-cache-directory)))
        ;; Sync success
        (cl-letf (((symbol-function 'call-process)
                   (lambda (_exe _in _buf _disp &rest args)
                     (let ((out-arg (cadr (member "-o" args))))
                       (with-temp-file out-arg (insert "PNG-SYNC")))
                     0)))
          (should (equal (agent-shell-mermaid--render-sync
                          'mmdc "/usr/bin/mmdc" "graph LR\nA-->B" theme sync-out)
                         sync-out))
          (should (file-exists-p sync-out))
          (should-not (funcall temp-files)))
        ;; Sync failure cleans up temp files
        (cl-letf (((symbol-function 'call-process)
                   (lambda (&rest _) 1)))
          (should-not (agent-shell-mermaid--render-sync
                       'mmdc "/usr/bin/mmdc" "graph LR\nA-->B" theme sync-out))
          (should-not (funcall temp-files)))
        ;; Async success
        (let ((captured-sentinel nil)
              (captured-err-buf nil)
              (captured-cmd nil)
              (got :unset))
          (cl-letf (((symbol-function 'make-process)
                     (lambda (&rest plist)
                       (setq captured-sentinel (plist-get plist :sentinel)
                             captured-err-buf (plist-get plist :stderr)
                             captured-cmd (plist-get plist :command))
                       'fake-proc))
                    ((symbol-function 'process-live-p) (lambda (_) nil))
                    ((symbol-function 'process-status) (lambda (_) 'exit))
                    ((symbol-function 'process-exit-status) (lambda (_) 0)))
            (agent-shell-mermaid--render-async
             'mmdc "/usr/bin/mmdc" "graph LR\nA-->B" theme async-out
             (lambda (f) (setq got f)))
            (let ((out-arg (cadr (member "-o" captured-cmd))))
              (with-temp-file out-arg (insert "PNG-ASYNC")))
            (funcall captured-sentinel 'fake-proc "finished\n"))
          (should (equal got async-out))
          (should (file-exists-p async-out))
          (should-not (buffer-live-p captured-err-buf))
          (should-not (funcall temp-files)))
        ;; Async failure (non-zero exit) cleans temp files and err-buf
        (let ((captured-sentinel nil)
              (captured-err-buf nil)
              (got :unset))
          (cl-letf (((symbol-function 'make-process)
                     (lambda (&rest plist)
                       (setq captured-sentinel (plist-get plist :sentinel)
                             captured-err-buf (plist-get plist :stderr))
                       'fake-proc))
                    ((symbol-function 'process-live-p) (lambda (_) nil))
                    ((symbol-function 'process-status) (lambda (_) 'exit))
                    ((symbol-function 'process-exit-status) (lambda (_) 1)))
            (agent-shell-mermaid--render-async
             'mmdc "/usr/bin/mmdc" "graph LR\nA-->B" theme async-out
             (lambda (f) (setq got f)))
            (funcall captured-sentinel 'fake-proc "exited abnormally\n"))
          (should-not got)
          (should-not (buffer-live-p captured-err-buf))
          (should-not (funcall temp-files)))
        ;; Async startup error cleans temp files, err-buf, and calls callback once
        (let ((calls 0)
              (got :unset)
              (before-err
               (cl-count-if
                (lambda (b)
                  (string-match-p "^ \\*agent-shell-mermaid-err\\*" (buffer-name b)))
                (buffer-list))))
          (cl-letf (((symbol-function 'make-process)
                     (lambda (&rest _) (error "Cannot spawn mmdc"))))
            (agent-shell-mermaid--render-async
             'mmdc "/usr/bin/mmdc" "graph LR\nA-->B" theme async-out
             (lambda (f) (cl-incf calls) (setq got f))))
          (should (= calls 1))
          (should-not got)
          (should-not (funcall temp-files))
          (should (= (cl-count-if
                      (lambda (b)
                        (string-match-p "^ \\*agent-shell-mermaid-err\\*" (buffer-name b)))
                      (buffer-list))
                     before-err)))))))

(ert-deftest agent-shell-mermaid-test-refresh-marker-advancement ()
  "Refresh advances via marker when block 1 shrinks on sync startup failure."
  (agent-shell-mermaid-test--with-mock-display
    (let ((agent-shell-mermaid-backend 'pele-el)
          (agent-shell-mermaid-async nil)
          (buf (generate-new-buffer "*agent-shell-mermaid-marker-test*")))
      (unwind-protect
          (cl-letf (((symbol-function 'agent-shell-mermaid--pele-el-available-p)
                     (lambda () t))
                    ((symbol-function 'pele-render)
                     (lambda (_src &optional _opts)
                       '(:ok t :svg "<svg><rect/></svg>")))
                    ((symbol-function 'pele-render-async)
                     (lambda (src cb &optional _opts)
                       (if (string-match-p "A --> B" src)
                           (error "Startup failure on block 1")
                         (funcall cb '(:ok t :svg "<svg><circle/></svg>")))))
                    ((symbol-function 'agent-shell-markdown--style-source-blocks)
                     (lambda (&rest _)
                       (goto-char (point-min))
                       (when (re-search-forward "^```mermaid\n" nil t)
                         (delete-region (match-beginning 0) (match-end 0)))
                       (when (re-search-forward "^```\n" nil t)
                         (delete-region (match-beginning 0) (match-end 0))))))
            (with-current-buffer buf
              (agent-shell-mermaid-mode 1)
              (let ((b1-start (point)))
                (insert "```mermaid\nflowchart LR\n  A --> B\n```\n")
                (let ((b1-end (point))
                      (b2-start (point)))
                  (insert "```mermaid\nflowchart LR\n  C --> D\n```\n")
                  (let ((b2-end (point)))
                    (agent-shell-mermaid--render
                     (agent-shell-mermaid-test--make-context
                      (list (list b1-start b1-end "flowchart LR\n  A --> B")
                            (list b2-start b2-end "flowchart LR\n  C --> D"))))
                    (goto-char b1-start)
                    (agent-shell-mermaid-toggle-source)
                    (let ((agent-shell-mermaid-async t)
                          (b2-marker (copy-marker b2-start)))
                      (unwind-protect
                          (progn
                            (agent-shell-mermaid-refresh t)
                            (should (< (marker-position b2-marker) b2-start))
                            (should-not (get-text-property (point-min) 'display))
                            (should-not (get-text-property (point-min) 'agent-shell-markdown-frozen))
                            (let ((disp (get-text-property (marker-position b2-marker) 'display)))
                              (should (eq (car-safe disp) 'image))
                              (with-temp-buffer
                                (insert-file-contents (plist-get (cdr disp) :file))
                                (should (string-match-p "<circle/>" (buffer-string))))))
                        (set-marker b2-marker nil))))))))
        (when (buffer-live-p buf) (kill-buffer buf))))))

(ert-deftest agent-shell-mermaid-test-face-color-undefined-face ()
  "Undefined face symbols fall back cleanly without signaling an error."
  (should (equal (agent-shell-mermaid--face-color
                  'agent-shell-mermaid--nonexistent-face-xyz :background "#abcdef")
                 "#abcdef")))

(ert-deftest agent-shell-mermaid-test-narrowing-safety ()
  "Mode disable and async callbacks handle narrowed buffers safely."
  (agent-shell-mermaid-test--with-mock-display
    (let ((agent-shell-mermaid-backend 'pele-el)
          (agent-shell-mermaid-async nil)
          (pending nil)
          (buf (generate-new-buffer "*agent-shell-mermaid-narrow-test*")))
      (unwind-protect
          (cl-letf (((symbol-function 'agent-shell-mermaid--pele-el-available-p)
                     (lambda () t))
                    ((symbol-function 'pele-render)
                     (lambda (_src &optional _opts)
                       '(:ok t :svg "<svg><rect/></svg>")))
                    ((symbol-function 'pele-render-async)
                     (lambda (_src cb &optional _opts)
                       (setq pending (append pending (list cb))))))
            (with-current-buffer buf
              (agent-shell-mermaid-mode 1)
              (insert "Header\n")
              (let ((b1-start (point)))
                (insert "```mermaid\nflowchart LR\n  A --> B\n```\n")
                (let ((b1-end (point))
                      (b2-start (point)))
                  (insert "```mermaid\nflowchart LR\n  C --> D\n```\n")
                  (let* ((b2-end (point))
                         (ctx (agent-shell-mermaid-test--make-context
                               (list (list b1-start b1-end "flowchart LR\n  A --> B")
                                     (list b2-start b2-end "flowchart LR\n  C --> D")))))
                    (agent-shell-mermaid--render ctx)
                    (should (eq (car-safe (get-text-property b1-start 'display)) 'image))
                    (should (eq (car-safe (get-text-property b2-start 'display)) 'image))
                    ;; Disable while narrowed to block 1: clears properties across whole buffer
                    (save-restriction
                      (narrow-to-region b1-start b1-end)
                      (agent-shell-mermaid-mode -1)
                      (should (= (point-min) b1-start))
                      (should (= (point-max) b1-end)))
                    (should-not (text-property-not-all (point-min) (point-max) 'display nil))
                    (should-not (text-property-not-all (point-min) (point-max)
                                                       'agent-shell-mermaid-render-id nil))
                    (should-not (text-property-not-all (point-min) (point-max)
                                                       'agent-shell-markdown-frozen nil))
                    ;; Re-enable and start async render, then fire callbacks while narrowed
                    (agent-shell-mermaid-mode 1)
                    (agent-shell-mermaid-clear-cache)
                    (let ((agent-shell-mermaid-async t))
                      (agent-shell-mermaid--render ctx)
                      (should (= (length pending) 2))
                      (save-restriction
                        (narrow-to-region (point-min) b1-start)
                        (funcall (pop pending) '(:ok t :svg "<svg><rect/></svg>"))
                        (funcall (pop pending) '(:ok nil :error (:message "bad")))
                        (should (= (point-min) 1))
                        (should (= (point-max) b1-start)))
                      (should (eq (car-safe (get-text-property b1-start 'display)) 'image))
                      (should-not (get-text-property b2-start 'display))
                      (should-not (get-text-property b2-start 'agent-shell-markdown-frozen))
                      ;; Toggling to source while narrowed to the middle of a span clears
                      ;; `render-id' at the true span start so pending async callbacks are ignored
                      (agent-shell-mermaid-refresh t)
                      (should (= (length pending) 1))
                      (save-restriction
                        (narrow-to-region (+ b1-start 4) (- b1-end 4))
                        (goto-char (+ b1-start 4))
                        (agent-shell-mermaid-toggle-source)
                        (should (= (point-min) (+ b1-start 4)))
                        (should (= (point-max) (- b1-end 4))))
                      (should-not (get-text-property b1-start 'display))
                      (should-not (get-text-property b1-start 'agent-shell-mermaid-render-id))
                      (funcall (pop pending) '(:ok t :svg "<svg><rect/></svg>"))
                      (should-not (get-text-property b1-start 'display))))))))
        (when (buffer-live-p buf) (kill-buffer buf))))))

(ert-deftest agent-shell-mermaid-test-sync-refresh-failure-handling ()
  "Failed sync refresh unfreezes pending blocks and keeps displayed images."
  (agent-shell-mermaid-test--with-mock-display
    (let ((agent-shell-mermaid-backend 'pele-el)
          (restyled 0)
          (pending nil)
          (buf (generate-new-buffer "*agent-shell-mermaid-sync-fail-test*")))
      (unwind-protect
          (cl-letf (((symbol-function 'agent-shell-mermaid--pele-el-available-p)
                     (lambda () t))
                    ((symbol-function 'pele-render)
                     (lambda (_src &optional _opts)
                       '(:ok t :svg "<svg><rect/></svg>")))
                    ((symbol-function 'pele-render-async)
                     (lambda (_src cb &optional _opts)
                       (setq pending (append pending (list cb)))))
                    ((symbol-function 'agent-shell-markdown--style-source-blocks)
                     (lambda (&rest _)
                       (cl-incf restyled)
                       (goto-char (point-min))
                       (when (re-search-forward "^```mermaid\n" nil t)
                         (delete-region (match-beginning 0) (match-end 0))))))
            (with-current-buffer buf
              (agent-shell-mermaid-mode 1)
              (let ((b1-start (point)))
                (insert "```mermaid\nflowchart LR\n  A --> B\n```\n")
                (let ((b1-end (point))
                      (b2-start (point)))
                  (insert "```mermaid\nflowchart LR\n  C --> D\n```\n")
                  (let ((b2-end (point)))
                    (put-text-property (point-min) (point-max) 'read-only t)
                    ;; Block 1: already displayed synchronously
                    (let ((agent-shell-mermaid-async nil))
                      (agent-shell-mermaid--render
                       (agent-shell-mermaid-test--make-context
                        (list (list b1-start b1-end "flowchart LR\n  A --> B")))))
                    ;; Block 2: pending async render (frozen, render-id set, no display)
                    (let ((agent-shell-mermaid-async t))
                      (agent-shell-mermaid--render
                       (agent-shell-mermaid-test--make-context
                        (list (list b2-start b2-end "flowchart LR\n  C --> D")))))
                    (let ((img-before (get-text-property b1-start 'display)))
                      (should (eq (car-safe img-before) 'image))
                      (should (get-text-property b1-start 'agent-shell-mermaid-render-id))
                      (should (get-text-property b2-start 'agent-shell-markdown-frozen))
                      (should (get-text-property b2-start 'agent-shell-mermaid-render-id))
                      (should-not (get-text-property b2-start 'display))
                      ;; Failed synchronous refresh
                      (cl-letf (((symbol-function 'pele-render)
                                 (lambda (_src &optional _opts)
                                   (error "Sync render failed"))))
                        (let ((agent-shell-mermaid-async nil))
                          (agent-shell-mermaid-refresh t)))
                      ;; Block 1 keeps its existing image & cache file, clears render-id
                      (should (equal (get-text-property b1-start 'display) img-before))
                      (should (file-exists-p (plist-get (cdr img-before) :file)))
                      (should-not (get-text-property b1-start 'agent-shell-mermaid-render-id))
                      ;; Block 2 fell back via `--fallback-to-code' (unfrozen & restyled)
                      (should (= restyled 1))
                      (should-not (get-text-property b2-start 'display))
                      (should-not (get-text-property b2-start 'agent-shell-markdown-frozen))
                      (should-not (get-text-property b2-start 'agent-shell-mermaid-body))
                      (should-not (get-text-property b2-start 'agent-shell-mermaid-render-id))
                      ;; Stale pending callback for block 2 is ignored
                      (should (= (length pending) 1))
                      (funcall (pop pending) '(:ok t :svg "<svg><rect/></svg>"))
                      (should-not (get-text-property b2-start 'display))
                      ;; Failed async bypass refresh also preserves block 1's display & file
                      (let ((agent-shell-mermaid-async t))
                        (agent-shell-mermaid-refresh t)
                        (should (= (length pending) 1))
                        (funcall (pop pending) '(:ok nil :error (:message "async fail")))
                        (should (equal (get-text-property b1-start 'display) img-before))
                        (should (file-exists-p (plist-get (cdr img-before) :file)))
                        (should-not (get-text-property b1-start 'agent-shell-mermaid-render-id)))))))))
        (when (buffer-live-p buf) (kill-buffer buf))))))

(ert-deftest agent-shell-mermaid-test-async-stale-no-overwrite-and-svg-css-capture ()
  "Stale async `pele-el' does not overwrite cache and captures `svg-css' at submit."
  (agent-shell-mermaid-test--with-mock-display
    (let ((agent-shell-mermaid-backend 'pele-el)
          (agent-shell-mermaid-async t)
          (pending nil)
          (buf (generate-new-buffer "*agent-shell-mermaid-css-test*")))
      (unwind-protect
          (cl-letf (((symbol-function 'agent-shell-mermaid--pele-el-available-p)
                     (lambda () t))
                    ((symbol-function 'pele-render-async)
                     (lambda (_src cb &optional _opts)
                       (setq pending (append pending (list cb))))))
            ;; Part 1: Stale `pele-el' callback does not overwrite newer cache file
            (with-current-buffer buf
              (agent-shell-mermaid-mode 1)
              (let ((b-start (point)))
                (insert "```mermaid\nflowchart LR\n  A --> B\n```\n")
                (let* ((b-end (point))
                       (ctx (agent-shell-mermaid-test--make-context
                             (list (list b-start b-end "flowchart LR\n  A --> B")))))
                  (agent-shell-mermaid--render ctx)
                  (agent-shell-mermaid-refresh t)
                  (should (= (length pending) 2))
                  (let ((cb-old (pop pending))
                        (cb-new (pop pending)))
                    (funcall cb-new '(:ok t :svg "<svg id=\"new\"/>"))
                    (let ((file (plist-get (cdr (get-text-property b-start 'display)) :file)))
                      (should (stringp file))
                      (funcall cb-old '(:ok t :svg "<svg id=\"stale\"/>"))
                      (with-temp-buffer
                        (insert-file-contents file)
                        (should (string-match-p "id=\"new\"" (buffer-string)))
                        (should-not (string-match-p "id=\"stale\"" (buffer-string)))))))))
            ;; Part 2: `agent-shell-mermaid-svg-css' is captured at submission time
            (let ((out-file (expand-file-name "css-capture.svg"
                                              agent-shell-mermaid-cache-directory))
                  (theme '((:bg . "#ffffff") (:fg . "#000000")))
                  (got nil))
              (let ((agent-shell-mermaid-svg-css ".submitted { fill: red; }"))
                (agent-shell-mermaid--render-async
                 'pele-el 'pele "flowchart LR\nA-->B" theme out-file
                 (lambda (f) (setq got f))))
              (should (= (length pending) 1))
              (let ((agent-shell-mermaid-svg-css ".later { fill: blue; }"))
                (funcall (pop pending) '(:ok t :svg "<svg><rect/></svg>")))
              (should (equal got out-file))
              (with-temp-buffer
                (insert-file-contents out-file)
                (should (string-match-p "\\.submitted { fill: red; }" (buffer-string)))
                (should-not (string-match-p "\\.later" (buffer-string))))))
        (when (buffer-live-p buf) (kill-buffer buf))))))

(ert-deftest agent-shell-mermaid-test-ensure-cache-dir-safety ()
  "Default cache dir rejects symlinks and tightens modes; custom dir keeps modes."
  (let ((root (make-temp-file "agent-shell-mermaid-safety-" t)))
    (unwind-protect
        (let ((real-dir (expand-file-name "real" root))
              (link-dir (expand-file-name "link" root))
              (custom-dir (expand-file-name "custom" root)))
          (make-directory real-dir)
          (make-directory custom-dir)
          (unless (memq system-type '(windows-nt ms-dos))
            ;; Symlink rejected when using default temp cache dir
            (make-symbolic-link real-dir link-dir)
            (let ((agent-shell-mermaid-cache-directory nil))
              (should-error (agent-shell-mermaid--ensure-cache-dir link-dir)))
            ;; `--render-block' fails closed cleanly when default cache dir is a symlink
            (agent-shell-mermaid-test--with-mock-display
              (let ((agent-shell-mermaid-cache-directory nil)
                    (agent-shell-mermaid-backend 'pele-el)
                    (agent-shell-mermaid-async nil)
                    (render-calls 0))
                (cl-letf (((symbol-function 'agent-shell-mermaid--cache-dir)
                           (lambda () link-dir))
                          ((symbol-function 'agent-shell-mermaid--pele-el-available-p)
                           (lambda () t))
                          ((symbol-function 'pele-render)
                           (lambda (&rest _)
                             (cl-incf render-calls)
                             '(:ok t :svg "<svg><rect/></svg>"))))
                  (with-temp-buffer
                    (insert "```mermaid\nflowchart LR\n  A --> B\n```\n")
                    (should-not (agent-shell-mermaid--render-block
                                 (point-min) (point-max) "flowchart LR\n  A --> B"))
                    (should (= render-calls 0))
                    (should-not (get-text-property (point-min) 'display))
                    (should-not (get-text-property (point-min) 'agent-shell-markdown-frozen))))))
            ;; Default temp cache dir with permissive mode is tightened to #o700
            (set-file-modes real-dir #o755)
            (let ((agent-shell-mermaid-cache-directory nil))
              (agent-shell-mermaid--ensure-cache-dir real-dir)
              (should (eq (file-modes real-dir) #o700)))
            ;; Explicit custom cache directory is NOT chmod'd
            (set-file-modes custom-dir #o755)
            (let ((agent-shell-mermaid-cache-directory custom-dir))
              (agent-shell-mermaid--ensure-cache-dir custom-dir)
              (should (eq (file-modes custom-dir) #o755)))
            ;; Delayed async SVG save submitted with custom cache dir does not chmod it
            ;; even when the callback runs with `agent-shell-mermaid-cache-directory' nil
            (let ((pending-cb nil)
                  (got nil)
                  (out-file (expand-file-name "delayed.svg" custom-dir)))
              (cl-letf (((symbol-function 'pele-render-async)
                         (lambda (_src cb &optional _opts)
                           (setq pending-cb cb))))
                (let ((agent-shell-mermaid-cache-directory custom-dir))
                  (agent-shell-mermaid--render-async
                   'pele-el 'pele "flowchart LR\nA-->B" nil out-file
                   (lambda (f) (setq got f))))
                (should pending-cb)
                (let ((agent-shell-mermaid-cache-directory nil))
                  (funcall pending-cb '(:ok t :svg "<svg><rect/></svg>")))
                (should (equal got out-file))
                (should (eq (file-modes custom-dir) #o755))))))
      (ignore-errors (delete-directory root t)))))

(ert-deftest agent-shell-mermaid-test-pele-el-available-p ()
  "Probing `pele-el' handles load errors, unloaded native modules, and interaction."
  (let ((module-file-suffix ".so")
        (orig-require (symbol-function 'require))
        (orig-featurep (symbol-function 'featurep)))
    ;; Load-time error inside `require' returns nil instead of signaling
    (let ((res (cl-letf (((symbol-function 'require)
                          (lambda (feature &optional filename noerror)
                            (if (eq feature 'pele)
                                (error "Broken pele.el")
                              (funcall orig-require feature filename noerror)))))
                 (agent-shell-mermaid--pele-el-available-p))))
      (should-not res))
    ;; `pele--ensure-module' returning nil without loading `pele-native' returns nil
    (let ((seen-inhibit :unset)
          (native-loaded nil))
      (let ((res (cl-letf (((symbol-function 'require)
                            (lambda (feature &optional filename noerror)
                              (if (eq feature 'pele)
                                  t
                                (funcall orig-require feature filename noerror))))
                           ((symbol-function 'pele-render) #'ignore)
                           ((symbol-function 'pele-render-async) #'ignore)
                           ((symbol-function 'featurep)
                            (lambda (feature &optional subfeature)
                              (if (eq feature 'pele-native)
                                  native-loaded
                                (funcall orig-featurep feature subfeature))))
                           ((symbol-function 'pele--ensure-module)
                            (lambda ()
                              (setq seen-inhibit inhibit-interaction)
                              nil)))
                   (agent-shell-mermaid--pele-el-available-p))))
        (should-not res)
        (should (eq seen-inhibit t)))
      ;; When `pele--ensure-module' loads `pele-native', probe returns non-nil
      (let ((res (cl-letf (((symbol-function 'require)
                            (lambda (feature &optional filename noerror)
                              (if (eq feature 'pele)
                                  t
                                (funcall orig-require feature filename noerror))))
                           ((symbol-function 'pele-render) #'ignore)
                           ((symbol-function 'pele-render-async) #'ignore)
                           ((symbol-function 'featurep)
                            (lambda (feature &optional subfeature)
                              (if (eq feature 'pele-native)
                                  native-loaded
                                (funcall orig-featurep feature subfeature))))
                           ((symbol-function 'pele--ensure-module)
                            (lambda ()
                              (setq native-loaded t))))
                   (agent-shell-mermaid--pele-el-available-p))))
        (should res)))))

(ert-deftest agent-shell-mermaid-test-mmdc-cleanup-resilience ()
  "Errors in `file-exists-p' or `--file-valid-p' during `mmdc' do not leak resources."
  (agent-shell-mermaid-test--with-temp-cache
    (let* ((agent-shell-mermaid-theme '((:bg . "#ffffff")))
           (theme '((:bg . "#ffffff") (:fg . "#000000")))
           (async-out (expand-file-name "cleanup-resilient.png"
                                        agent-shell-mermaid-cache-directory))
           (captured-sentinel nil)
           (captured-err-buf nil)
           (captured-cmd nil)
           (calls 0)
           (got :unset)
           (orig-file-exists-p (symbol-function 'file-exists-p)))
      (cl-letf (((symbol-function 'make-process)
                 (lambda (&rest plist)
                   (setq captured-sentinel (plist-get plist :sentinel)
                         captured-err-buf (plist-get plist :stderr)
                         captured-cmd (plist-get plist :command))
                   'fake-proc))
                ((symbol-function 'process-live-p) (lambda (_) nil))
                ((symbol-function 'process-status) (lambda (_) 'exit))
                ((symbol-function 'process-exit-status) (lambda (_) 1)))
        (agent-shell-mermaid--render-async
         'mmdc "/usr/bin/mmdc" "graph LR\nA-->B" theme async-out
         (lambda (f) (cl-incf calls) (setq got f)))
        (let ((in-arg (cadr (member "-i" captured-cmd)))
              (out-arg (cadr (member "-o" captured-cmd)))
              (cfg-arg (cadr (member "-c" captured-cmd))))
          (should (funcall orig-file-exists-p in-arg))
          (should (funcall orig-file-exists-p out-arg))
          (should (funcall orig-file-exists-p cfg-arg))
          (cl-letf (((symbol-function 'file-exists-p)
                     (lambda (f)
                       (if (equal f in-arg)
                           (error "I/O error on in-arg")
                         (funcall orig-file-exists-p f)))))
            (funcall captured-sentinel 'fake-proc "exited abnormally\n"))
          (should-not (funcall orig-file-exists-p out-arg))
          (should-not (funcall orig-file-exists-p cfg-arg))
          (should-not (buffer-live-p captured-err-buf))
          (should (= calls 1))
          (should-not got)))
      ;; `agent-shell-mermaid--file-valid-p' signaling on exit 0 is caught cleanly
      (let ((sentinel2 nil)
            (err-buf2 nil)
            (calls2 0)
            (got2 :unset))
        (cl-letf (((symbol-function 'make-process)
                   (lambda (&rest plist)
                     (setq sentinel2 (plist-get plist :sentinel)
                           err-buf2 (plist-get plist :stderr))
                     'fake-proc))
                  ((symbol-function 'process-live-p) (lambda (_) nil))
                  ((symbol-function 'process-status) (lambda (_) 'exit))
                  ((symbol-function 'process-exit-status) (lambda (_) 0))
                  ((symbol-function 'agent-shell-mermaid--file-valid-p)
                   (lambda (_) (error "Stat error"))))
          (agent-shell-mermaid--render-async
           'mmdc "/usr/bin/mmdc" "graph LR\nA-->B" theme async-out
           (lambda (f) (cl-incf calls2) (setq got2 f)))
          (funcall sentinel2 'fake-proc "finished\n"))
        (should-not (buffer-live-p err-buf2))
        (should (= calls2 1))
        (should-not got2)))))

(ert-deftest agent-shell-mermaid-test-sync-render-and-toggle ()
  "Completed mermaid block renders, round-trips markdown, and toggles source."
  (skip-unless (and (featurep 'agent-shell-markdown)
                    (display-graphic-p)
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
          (should (functionp (lookup-key km [mouse-1])))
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
  (skip-unless (and (featurep 'agent-shell-markdown)
                    (display-graphic-p)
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
  (skip-unless (and (featurep 'agent-shell-markdown)
                    (display-graphic-p)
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
