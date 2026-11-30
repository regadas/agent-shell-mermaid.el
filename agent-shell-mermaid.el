;;; agent-shell-mermaid.el --- Inline Mermaid diagrams for agent-shell -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Filipe Regadas

;; Author: Filipe Regadas <oss@regadas.email>
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1") (agent-shell "0.63"))
;; Keywords: tools, multimedia, convenience
;; URL: https://github.com/regadas/agent-shell-mermaid.el

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; Render fenced ```mermaid diagrams inline in `agent-shell' buffers via
;; `agent-shell-markdown-render-functions'.
;;
;; Supports four backends:
;; - `pele-el' — In-process `pele.el' Emacs package (optional, no CLI).
;; - `pele'    — Obsidian's DOM-free Mermaid-to-SVG CLI renderer.
;; - `pelers'  — Rust port of Pele.
;; - `mmdc'    — Official `@mermaid-js/mermaid-cli' (outputs HiDPI PNG).
;;
;; Pele's SVG output relies on CSS custom properties (`var(--_*)') and
;; `style="rx:..."' that librsvg does not evaluate; this package inlines
;; them from the active Emacs theme faces before caching each image on
;; disk.  The original fenced Markdown stays in the buffer under the
;; image so copying, saving, and toggling source (`s') round-trip cleanly.
;;
;; Usage:
;;
;;   (add-hook 'agent-shell-mode-hook #'agent-shell-mermaid-mode)
;;   (add-hook 'enable-theme-functions #'agent-shell-mermaid-on-theme-change)

;;; Code:

(require 'cl-lib)
(require 'color)
(require 'json)
(require 'map)
(require 'subr-x)

(declare-function agent-shell-markdown-visit-file "agent-shell-markdown")
(declare-function agent-shell-markdown--style-source-blocks "agent-shell-markdown")
(declare-function agent-shell-markdown--put-hint-sensor "agent-shell-markdown")
(declare-function agent-shell-markdown--image-hint "agent-shell-markdown")
(declare-function pele-render "pele")
(declare-function pele-render-async "pele")
(declare-function pele--ensure-module "pele")
(defvar agent-shell-markdown-image-max-width)
(defvar agent-shell-markdown-render-functions)

(defgroup agent-shell-mermaid nil
  "Render fenced Mermaid diagrams inline in `agent-shell' buffers."
  :group 'agent-shell
  :prefix "agent-shell-mermaid-")

(defcustom agent-shell-mermaid-backend 'auto
  "Backend used to render Mermaid diagrams.
`auto' picks the first available backend in order: `pele-el' (if the
optional `pele.el' package and its native module are installed), `pele',
`pelers', then `mmdc'."
  :type '(choice (const :tag "Auto-detect (pele-el, pele, pelers, mmdc)" auto)
                 (const :tag "pele.el (in-process SVG)" pele-el)
                 (const :tag "Pele CLI (SVG)" pele)
                 (const :tag "Pelers CLI (SVG)" pelers)
                 (const :tag "mermaid-cli mmdc (PNG)" mmdc))
  :group 'agent-shell-mermaid)

(defcustom agent-shell-mermaid-pele-program "pele"
  "Executable name or path for the `pele' CLI."
  :type 'string
  :group 'agent-shell-mermaid)

(defcustom agent-shell-mermaid-pelers-program "pelers"
  "Executable name or path for the `pelers' CLI."
  :type 'string
  :group 'agent-shell-mermaid)

(defcustom agent-shell-mermaid-mmdc-program "mmdc"
  "Executable name or path for the `mmdc' (`@mermaid-js/mermaid-cli') CLI."
  :type 'string
  :group 'agent-shell-mermaid)

(defcustom agent-shell-mermaid-mmdc-scale 2
  "Scale factor passed to `mmdc -s' when rendering PNG output."
  :type 'number
  :group 'agent-shell-mermaid)

(defcustom agent-shell-mermaid-mmdc-extra-args nil
  "Extra command-line arguments passed to `mmdc'.
For example, `(\"-p\" \"/path/to/puppeteer-config.json\")'."
  :type '(repeat string)
  :group 'agent-shell-mermaid)

(defcustom agent-shell-mermaid-async t
  "When non-nil, render uncached diagrams asynchronously.
Temporary internal work buffers (such as `agent-shell-markdown-convert')
always render synchronously so the returned string carries the image."
  :type 'boolean
  :group 'agent-shell-mermaid)

(defcustom agent-shell-mermaid-cache-directory nil
  "Directory used to cache rendered Mermaid images.
When nil, defaults to an `agent-shell-mermaid' subdirectory under
`temporary-file-directory'."
  :type '(choice (const :tag "Default temp directory" nil)
                 (directory :tag "Custom directory"))
  :group 'agent-shell-mermaid)

(defcustom agent-shell-mermaid-fence-languages '("mermaid")
  "Lower-case fenced code block language tags rendered as Mermaid diagrams."
  :type '(repeat string)
  :group 'agent-shell-mermaid)

(defcustom agent-shell-mermaid-theme nil
  "Alist of semantic theme overrides merged over active Emacs theme faces.
Recognised keys: `:bg', `:fg', `:muted', `:line', `:surface',
`:surface-alt', `:border', `:accent', `:critical', `:radius', and
`:series' (a list of up to 8 chart colors).  Values are CSS strings
\(typically `#rrggbb' colors), except `:series' which is a list of
strings.

Applies to all backends: mapped to CSS variables for `pele-el', `pele',
and `pelers', and to Mermaid `themeVariables' for `mmdc'.

Example:
  \\='((:surface     . \"#edf2ff\")
    (:surface-alt . \"#e0e7ff\")
    (:border      . \"#5b7bd5\")
    (:line        . \"#3548cf\")
    (:accent      . \"#3548cf\"))"
  :type '(alist :key-type symbol :value-type sexp)
  :group 'agent-shell-mermaid)

(defcustom agent-shell-mermaid-svg-css nil
  "Optional CSS string injected as a `<style>' block into rendered SVGs.
Applies to SVG backends (`pele-el', `pele', and `pelers') and lets you
style diagram element classes (e.g. per-shape colors) while explicit
Mermaid `classDef'/`style' inline attributes still take precedence."
  :type '(choice (const :tag "None" nil)
                 (string :tag "CSS rules"))
  :group 'agent-shell-mermaid)

(defconst agent-shell-mermaid--theme-to-pele
  '((:bg          . "--pele-bg")
    (:fg          . "--pele-fg")
    (:line        . "--pele-line")
    (:muted       . "--pele-muted")
    (:surface     . "--pele-surface")
    (:surface-alt . "--pele-surface-alt")
    (:border      . "--pele-border")
    (:accent      . "--pele-accent")
    (:critical    . "--pele-critical")
    (:radius      . "--pele-radius"))
  "Mapping from semantic theme keys to Pele `--pele-*' CSS variable names.")

(defconst agent-shell-mermaid--pele-aliases
  '(("--_bg" . "--pele-bg")
    ("--_fg" . "--pele-fg")
    ("--_l"  . "--pele-line")
    ("--_m"  . "--pele-muted")
    ("--_s"  . "--pele-surface")
    ("--_a"  . "--pele-surface-alt")
    ("--_b"  . "--pele-border")
    ("--_c"  . "--pele-accent")
    ("--_r"  . "--pele-radius")
    ("--_fm" . "--pele-font-mono")
    ("--_w"  . "--pele-bold-weight")
    ("--_hw" . "--pele-heading-weight")
    ("--_tw" . "--pele-title-weight"))
  "Mapping from Pele internal shorthand CSS vars to public `--pele-*' names.")

(defconst agent-shell-mermaid--rear-nonsticky
  '(display keymap pointer help-echo
    agent-shell-markdown-frozen
    agent-shell-markdown-image-width-ratio
    agent-shell-markdown-image-window-width
    agent-shell-mermaid-body)
  "Text properties marked rear-nonsticky on rendered Mermaid spans.")

;;; Cache and backend resolution

(defun agent-shell-mermaid--cache-dir ()
  "Return the cache directory path for rendered Mermaid images."
  (or agent-shell-mermaid-cache-directory
      (expand-file-name "agent-shell-mermaid" temporary-file-directory)))

(defun agent-shell-mermaid--program-for (backend)
  "Return the configured executable string for BACKEND."
  (pcase backend
    ('pele agent-shell-mermaid-pele-program)
    ('pelers agent-shell-mermaid-pelers-program)
    ('mmdc agent-shell-mermaid-mmdc-program)))

(defun agent-shell-mermaid--pele-el-available-p ()
  "Return non-nil when optional `pele.el' is installed and ready to render."
  ;; shortcut: calls private `pele--ensure-module' when present so auto-detect
  ;; falls through to CLI backends if `pele.el' lacks its native module; upgrade
  ;; once `pele.el' exposes a public availability predicate.
  (condition-case nil
      (let ((inhibit-interaction t))
        (and module-file-suffix
             (require 'pele nil t)
             (fboundp 'pele-render)
             (fboundp 'pele-render-async)
             (or (featurep 'pele-native)
                 (not (fboundp 'pele--ensure-module))
                 (progn
                   (pele--ensure-module)
                   (featurep 'pele-native)))))
    (error nil)))

(defun agent-shell-mermaid--resolve-backend ()
  "Return `(BACKEND . TARGET)' for the active backend, or nil.
TARGET is the executable path for CLI backends, or `pele' for `pele-el'."
  (let ((candidates (if (eq agent-shell-mermaid-backend 'auto)
                        '(pele-el pele pelers mmdc)
                      (list agent-shell-mermaid-backend))))
    (cl-some (lambda (backend)
               (if (eq backend 'pele-el)
                   (and (agent-shell-mermaid--pele-el-available-p)
                        '(pele-el . pele))
                 (let* ((prog (agent-shell-mermaid--program-for backend))
                        (exe (and (stringp prog) (executable-find prog))))
                   (and exe (cons backend exe)))))
             candidates)))

(defun agent-shell-mermaid--backend-image-type (backend)
  "Return the Emacs image type symbol produced by BACKEND."
  (if (eq backend 'mmdc) 'png 'svg))

;;; Theme helpers and Pele SVG post-processing

(defun agent-shell-mermaid--face-color (face attr fallback)
  "Return FACE's ATTR color as `#rrggbb', or FALLBACK."
  (let* ((val (face-attribute face attr nil t))
         (rgb (and (stringp val) (color-name-to-rgb val))))
    (if rgb
        (apply #'color-rgb-to-hex (append rgb '(2)))
      fallback)))

(defun agent-shell-mermaid--dark-theme-p ()
  "Return non-nil when the active `default' background is dark."
  (when-let* ((bg (face-background 'default nil t))
              (rgb (and (stringp bg) (color-name-to-rgb bg))))
    (< (+ (* 0.2126 (nth 0 rgb))
          (* 0.7152 (nth 1 rgb))
          (* 0.0722 (nth 2 rgb)))
       0.5)))

(defun agent-shell-mermaid--theme ()
  "Return semantic theme alist derived from Emacs faces and user overrides."
  (let* ((fg (agent-shell-mermaid--face-color 'default :foreground "#1f1f1f"))
         (base `((:bg          . ,(agent-shell-mermaid--face-color 'default :background "#ffffff"))
                 (:fg          . ,fg)
                 (:line        . ,fg)
                 (:muted       . ,(agent-shell-mermaid--face-color 'shadow :foreground "#6e6e6e"))
                 (:surface     . ,(agent-shell-mermaid--face-color 'org-block :background "#f3f3f3"))
                 (:surface-alt . ,(agent-shell-mermaid--face-color 'mode-line-inactive :background "#e6e6e6"))
                 (:border      . ,(agent-shell-mermaid--face-color 'vertical-border :foreground "#8a8a8a"))
                 (:accent      . ,(agent-shell-mermaid--face-color 'link :foreground "#5b7bd5"))
                 (:radius      . "4px"))))
    (append agent-shell-mermaid-theme base)))

(defun agent-shell-mermaid--pele-el-theme (theme)
  "Translate semantic THEME alist into `--pele-*' color/radius entries."
  (let ((vars nil))
    (dolist (pair agent-shell-mermaid--theme-to-pele)
      (when-let* ((val (alist-get (car pair) theme)))
        (push (cons (cdr pair) val) vars)))
    (when-let* ((series (alist-get :series theme)))
      (cl-loop for color in series
               for idx from 1 to 8
               do (push (cons (format "--pele-series-%d" idx) color) vars)))
    vars))

(defun agent-shell-mermaid--pele-vars (theme)
  "Translate semantic THEME alist into Pele `--pele-*' CSS variable entries."
  (append (agent-shell-mermaid--pele-el-theme theme)
          '(("--pele-font-mono"      . "monospace")
            ("--pele-bold-weight"    . "bold")
            ("--pele-heading-weight" . "bold")
            ("--pele-title-weight"   . "bold"))))

(defun agent-shell-mermaid--inline-pele-svg (svg theme)
  "Resolve Pele CSS custom properties, `rx' styles, and SVG CSS in SVG.
THEME is a semantic theme alist as returned by `agent-shell-mermaid--theme'."
  (let ((vars (agent-shell-mermaid--pele-vars theme)))
    (setq svg (replace-regexp-in-string
               "var(\\(--pele-[a-z0-9-]+\\),\\([^)]+\\))"
               (lambda (match)
                 (or (cdr (assoc (match-string 1 match) vars))
                     (match-string 2 match)))
               svg t t))
    (dolist (alias agent-shell-mermaid--pele-aliases)
      (when-let* ((val (cdr (assoc (cdr alias) vars))))
        (setq svg (string-replace (concat "var(" (car alias) ")") val svg))))
    (setq svg (replace-regexp-in-string
               "color-mix(in srgb,\\([^, ]+\\) [0-9.]+%,[^)]+)" "\\1" svg t))
    (setq svg (replace-regexp-in-string
               " style=\"rx:\\([0-9.]+\\)\\(?:px\\)?\"" " rx=\"\\1\"" svg t))
    (setq svg (replace-regexp-in-string
               " style=\"rx:\\([0-9.]+\\)\\(?:px\\)?;" " rx=\"\\1\" style=\"" svg t))
    (if (and (stringp agent-shell-mermaid-svg-css)
             (not (string-blank-p agent-shell-mermaid-svg-css))
             (string-match "<svg[^>]*>" svg))
        (concat (substring svg 0 (match-end 0))
                "<style>" agent-shell-mermaid-svg-css "</style>"
                (substring svg (match-end 0)))
      svg)))

(defun agent-shell-mermaid--cache-file (backend body theme-key)
  "Return the cache file path for BACKEND, BODY, and THEME-KEY."
  (let ((ext (if (eq backend 'mmdc) ".png" ".svg")))
    (expand-file-name
     (concat (sha1 (format "%s\0%s\0%S" backend body theme-key)) ext)
     (agent-shell-mermaid--cache-dir))))

(defun agent-shell-mermaid--file-valid-p (file)
  "Return non-nil when FILE exists and is non-empty."
  (and (file-exists-p file)
       (> (file-attribute-size (file-attributes file)) 0)))

(defun agent-shell-mermaid--write-atomic (content file)
  "Write UTF-8 CONTENT to FILE atomically via a temporary sibling file."
  (let* ((dir (file-name-directory file))
         (_ (make-directory dir t))
         (tmp (make-temp-file (expand-file-name ".tmp-" dir))))
    (unwind-protect
        (progn
          (let ((coding-system-for-write 'utf-8-unix))
            (write-region content nil tmp nil 'silent))
          (rename-file tmp file t))
      (when (file-exists-p tmp)
        (ignore-errors (delete-file tmp))))))

;;; Backend execution (sync and async)

(defun agent-shell-mermaid--mmdc-config-json (theme)
  "Return Mermaid JSON config string for semantic THEME, or nil if no overrides."
  (when agent-shell-mermaid-theme
    (let ((tv nil))
      (dolist (pair '((:bg          . background)
                      (:fg          . primaryTextColor)
                      (:line        . lineColor)
                      (:surface     . primaryColor)
                      (:surface-alt . secondaryColor)
                      (:border      . primaryBorderColor)))
        (when-let* ((val (alist-get (car pair) theme)))
          (push (cons (cdr pair) val) tv)))
      (when-let* ((series (alist-get :series theme)))
        (cl-loop for color in series
                 for idx from 1 to 8
                 do (push (cons (intern (format "pie%d" idx)) color) tv)
                 do (push (cons (intern (format "git%d" (1- idx))) color) tv)))
      (json-encode `((theme . "base")
                     (themeVariables . ,tv))))))

(defun agent-shell-mermaid--mmdc-args (in-file out-file &optional config-file)
  "Build CLI arguments for `mmdc' converting IN-FILE to OUT-FILE.
When CONFIG-FILE is non-nil, pass it via `-c' instead of `-t'."
  (append (list "-i" in-file
                "-o" out-file
                "-b" "transparent"
                "-s" (number-to-string agent-shell-mermaid-mmdc-scale))
          (if config-file
              (list "-c" config-file)
            (list "-t" (if (agent-shell-mermaid--dark-theme-p) "dark" "default")))
          agent-shell-mermaid-mmdc-extra-args))

(defun agent-shell-mermaid--render-sync (backend exe body theme file)
  "Synchronously render Mermaid BODY with BACKEND (EXE) into FILE.
THEME is the semantic theme alist.  Return FILE on success, or nil."
  (pcase backend
    ('pele-el
     (when-let* ((res (condition-case nil
                          (pele-render body
                                       (list :theme (agent-shell-mermaid--pele-el-theme theme)))
                        (error nil)))
                 ((plist-get res :ok))
                 (svg (plist-get res :svg))
                 ((and (stringp svg) (string-prefix-p "<svg" (string-trim-left svg)))))
       (agent-shell-mermaid--write-atomic
        (agent-shell-mermaid--inline-pele-svg svg theme)
        file)
       file))
    ((or 'pele 'pelers)
     (let ((svg (with-temp-buffer
                  (insert body)
                  (let ((coding-system-for-write 'utf-8-unix)
                        (coding-system-for-read 'utf-8-unix))
                    (when (zerop (call-process-region
                                  (point-min) (point-max) exe t '(t nil)))
                      (buffer-string))))))
       (when (and svg (string-prefix-p "<svg" (string-trim-left svg)))
         (agent-shell-mermaid--write-atomic
          (agent-shell-mermaid--inline-pele-svg svg theme)
          file)
         file)))
    ('mmdc
     (let* ((dir (file-name-directory file))
            (_ (make-directory dir t))
            (in-file (make-temp-file (expand-file-name ".in-" dir) nil ".mmd"))
            (out-file (make-temp-file (expand-file-name ".out-" dir) nil ".png"))
            (cfg-json (agent-shell-mermaid--mmdc-config-json theme))
            (cfg-file (when cfg-json
                        (make-temp-file (expand-file-name ".cfg-" dir) nil ".json"))))
       (unwind-protect
           (progn
             (let ((coding-system-for-write 'utf-8-unix))
               (write-region body nil in-file nil 'silent)
               (when cfg-file
                 (write-region cfg-json nil cfg-file nil 'silent)))
             (when (and (zerop (apply #'call-process exe nil nil nil
                                      (agent-shell-mermaid--mmdc-args in-file out-file cfg-file)))
                        (agent-shell-mermaid--file-valid-p out-file))
               (rename-file out-file file t)
               file))
         (ignore-errors (delete-file in-file))
         (when cfg-file (ignore-errors (delete-file cfg-file)))
         (when (file-exists-p out-file)
           (ignore-errors (delete-file out-file))))))))

(defun agent-shell-mermaid--render-async (backend exe body theme file callback)
  "Asynchronously render Mermaid BODY with BACKEND (EXE) into FILE.
THEME is the semantic theme alist.  Calls CALLBACK with FILE on success or nil."
  (pcase backend
    ('pele-el
     (condition-case nil
         (pele-render-async
          body
          (lambda (res)
            (let ((result nil)
                  (svg (plist-get res :svg)))
              (when (and (plist-get res :ok)
                         (stringp svg)
                         (string-prefix-p "<svg" (string-trim-left svg)))
                (agent-shell-mermaid--write-atomic
                 (agent-shell-mermaid--inline-pele-svg svg theme)
                 file)
                (setq result file))
              (funcall callback result)))
          (list :theme (agent-shell-mermaid--pele-el-theme theme)))
       (error (funcall callback nil))))
    ((or 'pele 'pelers)
     (let* ((out-buf (generate-new-buffer " *agent-shell-mermaid-out*"))
            (err-buf (generate-new-buffer " *agent-shell-mermaid-err*"))
            (proc (make-process
                   :name "agent-shell-mermaid"
                   :buffer out-buf
                   :stderr err-buf
                   :command (list exe)
                   :connection-type 'pipe
                   :coding '(utf-8-unix . utf-8-unix)
                   :noquery t
                   :sentinel
                   (lambda (p _event)
                     (unless (process-live-p p)
                       (let ((result nil))
                         (unwind-protect
                             (when (and (eq (process-status p) 'exit)
                                        (zerop (process-exit-status p))
                                        (buffer-live-p out-buf))
                               (let ((svg (with-current-buffer out-buf (buffer-string))))
                                 (when (string-prefix-p "<svg" (string-trim-left svg))
                                   (agent-shell-mermaid--write-atomic
                                    (agent-shell-mermaid--inline-pele-svg svg theme)
                                    file)
                                   (setq result file))))
                           (when (buffer-live-p out-buf) (kill-buffer out-buf))
                           (when (buffer-live-p err-buf) (kill-buffer err-buf)))
                         (funcall callback result)))))))
       (process-send-string proc body)
       (process-send-eof proc)))
    ('mmdc
     (let* ((dir (file-name-directory file))
            (_ (make-directory dir t))
            (in-file (make-temp-file (expand-file-name ".in-" dir) nil ".mmd"))
            (out-file (make-temp-file (expand-file-name ".out-" dir) nil ".png"))
            (cfg-json (agent-shell-mermaid--mmdc-config-json theme))
            (cfg-file (when cfg-json
                        (make-temp-file (expand-file-name ".cfg-" dir) nil ".json")))
            (err-buf (generate-new-buffer " *agent-shell-mermaid-err*")))
       (let ((coding-system-for-write 'utf-8-unix))
         (write-region body nil in-file nil 'silent)
         (when cfg-file
           (write-region cfg-json nil cfg-file nil 'silent)))
       (make-process
        :name "agent-shell-mermaid"
        :buffer nil
        :stderr err-buf
        :command (cons exe (agent-shell-mermaid--mmdc-args in-file out-file cfg-file))
        :connection-type 'pipe
        :noquery t
        :sentinel
        (lambda (p _event)
          (unless (process-live-p p)
            (let ((result nil))
              (unwind-protect
                  (when (and (eq (process-status p) 'exit)
                             (zerop (process-exit-status p))
                             (agent-shell-mermaid--file-valid-p out-file))
                    (rename-file out-file file t)
                    (setq result file))
                (ignore-errors (delete-file in-file))
                (when cfg-file (ignore-errors (delete-file cfg-file)))
                (when (file-exists-p out-file)
                  (ignore-errors (delete-file out-file)))
                (when (buffer-live-p err-buf) (kill-buffer err-buf)))
              (funcall callback result)))))))))

;;; Buffer display integration

(defun agent-shell-mermaid--image-max-width ()
  "Return max image width in pixels using `agent-shell-markdown-image-max-width'."
  (let ((setting (if (boundp 'agent-shell-markdown-image-max-width)
                     agent-shell-markdown-image-max-width
                   0.4)))
    (if (floatp setting)
        (let ((win (or (get-buffer-window (current-buffer) t)
                       (frame-first-window))))
          (round (* setting (window-body-width win t))))
      setting)))

(defun agent-shell-mermaid--window-width ()
  "Return body pixel width of a window displaying the current buffer, or nil."
  (when-let* ((win (get-buffer-window (current-buffer) t)))
    (window-body-width win t)))

(defun agent-shell-mermaid--make-keymap (open-action)
  "Return a sparse keymap binding RET/`mouse-1' to OPEN-ACTION and `s' to toggle."
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "RET") open-action)
    (define-key map [mouse-1] open-action)
    (define-key map "s" #'agent-shell-mermaid-toggle-source)
    (define-key map [remap self-insert-command] #'ignore)
    map))

(defun agent-shell-mermaid--display-end (start end)
  "Return END excluding a single trailing newline when END > START."
  (if (and (> end start) (eq (char-before end) ?\n))
      (1- end)
    end))

(defun agent-shell-mermaid--apply-image (start end file body)
  "Display rendered diagram FILE over [START, END) with Mermaid source BODY."
  (let* ((inhibit-read-only t)
         (dend (agent-shell-mermaid--display-end start end))
         (image (create-image file nil nil
                              :max-width (agent-shell-mermaid--image-max-width)))
         (open-action (lambda ()
                        (interactive)
                        (if (fboundp 'agent-shell-markdown-visit-file)
                            (agent-shell-markdown-visit-file :file file)
                          (find-file-other-window file))))
         (keymap (agent-shell-mermaid--make-keymap open-action)))
    (image-flush image t)
    (with-silent-modifications
      (add-text-properties
       start dend
       `(display ,image
         keymap ,keymap
         pointer hand
         help-echo "RET/click: open diagram, s: toggle source"
         agent-shell-markdown-image-width-ratio default
         agent-shell-markdown-image-window-width ,(agent-shell-mermaid--window-width)))
      (add-text-properties
       start end
       `(agent-shell-markdown-frozen t
         agent-shell-mermaid-body ,body
         rear-nonsticky ,agent-shell-mermaid--rear-nonsticky))
      (when (and (fboundp 'agent-shell-markdown--put-hint-sensor)
                 (fboundp 'agent-shell-markdown--image-hint))
        (agent-shell-markdown--put-hint-sensor
         start dend
         (lambda ()
           (when-let* ((hint (agent-shell-markdown--image-hint
                              :action open-action
                              :keymap keymap)))
             (concat hint ", s to toggle source"))))))))

(defun agent-shell-mermaid--fallback-to-code (start end)
  "Unfreeze a failed async Mermaid block at [START, END) and style it as code."
  (let ((inhibit-read-only t))
    (with-silent-modifications
      (remove-text-properties start end
                              '(display nil
                                keymap nil
                                pointer nil
                                help-echo nil
                                cursor-sensor-functions nil
                                agent-shell-markdown-image-width-ratio nil
                                agent-shell-markdown-image-window-width nil
                                agent-shell-markdown-frozen nil
                                agent-shell-mermaid-body nil
                                rear-nonsticky nil)))
    (when (fboundp 'agent-shell-markdown--style-source-blocks)
      (save-excursion
        (save-restriction
          (narrow-to-region start end)
          (agent-shell-markdown--style-source-blocks :highlight-blocks t))))))

(defun agent-shell-mermaid--render-block (start end body &optional force-sync bypass-cache)
  "Render Mermaid BODY for [START, END) using the configured backend.
When FORCE-SYNC is non-nil, render synchronously.  When BYPASS-CACHE is
non-nil, ignore any existing cached image."
  (when-let* ((resolved (agent-shell-mermaid--resolve-backend))
              (backend (car resolved))
              (exe (cdr resolved))
              ((image-type-available-p (agent-shell-mermaid--backend-image-type backend))))
    (let* ((theme (agent-shell-mermaid--theme))
           (theme-key (if (memq backend '(pele-el pele pelers))
                          (cons theme agent-shell-mermaid-svg-css)
                        (cons (if (agent-shell-mermaid--dark-theme-p) 'dark 'light)
                              agent-shell-mermaid-theme)))
           (file (agent-shell-mermaid--cache-file backend body theme-key))
           (use-async (and agent-shell-mermaid-async
                           (not force-sync)
                           (not (string-prefix-p " " (buffer-name))))))
      (when (and bypass-cache (file-exists-p file))
        (ignore-errors (delete-file file)))
      (cond
       ((agent-shell-mermaid--file-valid-p file)
        (agent-shell-mermaid--apply-image start end file body))
       (use-async
        ;; Freeze the span so `--style-source-blocks' leaves the fences intact
        ;; while the renderer process runs; sentinel either applies the image or
        ;; unfreezes and styles it as a regular code block on failure.
        (let ((inhibit-read-only t)
              (buf (current-buffer))
              (start-m (copy-marker start))
              (end-m (copy-marker end)))
          (with-silent-modifications
            (add-text-properties
             start end
             `(agent-shell-markdown-frozen t
               agent-shell-mermaid-body ,body
               rear-nonsticky ,agent-shell-mermaid--rear-nonsticky)))
          (agent-shell-mermaid--render-async
           backend exe body theme file
           (lambda (rendered-file)
             (unwind-protect
                 (when (buffer-live-p buf)
                   (with-current-buffer buf
                     (let ((s (marker-position start-m))
                           (e (marker-position end-m)))
                       (when (and s e (< s e) (<= e (point-max)))
                         (if rendered-file
                             (agent-shell-mermaid--apply-image s e rendered-file body)
                           (agent-shell-mermaid--fallback-to-code s e))))))
               (set-marker start-m nil)
               (set-marker end-m nil))))))
       (t
        (when-let* ((rendered (agent-shell-mermaid--render-sync
                               backend exe body theme file)))
          (agent-shell-mermaid--apply-image start end rendered body)))))))

(defun agent-shell-mermaid--render (context)
  "Hook for `agent-shell-markdown-render-functions' rendering Mermaid fences.
CONTEXT is the render context alist supplied by `agent-shell-markdown'."
  (when (display-graphic-p)
    (dolist (block (map-elt context :source-blocks))
      (when-let* (((member (map-elt block :language)
                           agent-shell-mermaid-fence-languages))
                  ((map-elt block :complete))
                  (body (map-elt block :body))
                  ((and (stringp body) (not (string-blank-p body))))
                  (start (marker-position (map-nested-elt block '(:block :start))))
                  (end (marker-position (map-nested-elt block '(:block :end))))
                  ((<= (point-min) start))
                  ((<= end (point-max)))
                  ((not (get-text-property start 'agent-shell-markdown-frozen))))
        (agent-shell-mermaid--render-block start end body))))
  nil)

;;; Interactive commands and minor mode

(defun agent-shell-mermaid--span-at (pos)
  "Return `(BEG . END)' of the Mermaid span at POS, or nil."
  (when (get-text-property pos 'agent-shell-mermaid-body)
    (let ((beg (if (and (> pos (point-min))
                        (get-text-property (1- pos) 'agent-shell-mermaid-body))
                   (or (previous-single-property-change
                        pos 'agent-shell-mermaid-body)
                       (point-min))
                 pos))
          (end (or (next-single-property-change
                    pos 'agent-shell-mermaid-body)
                   (point-max))))
      (cons beg end))))

;;;###autoload
(defun agent-shell-mermaid-toggle-source ()
  "Toggle between rendered diagram and raw Mermaid source at point."
  (interactive)
  (let ((span (agent-shell-mermaid--span-at (point))))
    (unless span
      (user-error "No Mermaid diagram at point"))
    (let* ((beg (car span))
           (end (cdr span))
           (dend (agent-shell-mermaid--display-end beg end))
           (body (get-text-property beg 'agent-shell-mermaid-body))
           (inhibit-read-only t))
      (if (get-text-property beg 'display)
          (with-silent-modifications
            (remove-text-properties
             beg dend
             '(display nil
               agent-shell-markdown-image-width-ratio nil
               agent-shell-markdown-image-window-width nil)))
        (agent-shell-mermaid--render-block beg end body)))))

;;;###autoload
(defun agent-shell-mermaid-refresh (&optional bypass-cache)
  "Re-render Mermaid diagrams in the current buffer for the active theme.
With prefix argument BYPASS-CACHE, discard cached images and re-render."
  (interactive "P")
  (when (display-graphic-p)
    (save-excursion
      (goto-char (point-min))
      (let ((pos (point-min)))
        (while (< pos (point-max))
          (let* ((body (get-text-property pos 'agent-shell-mermaid-body))
                 (next (or (next-single-property-change
                            pos 'agent-shell-mermaid-body)
                           (point-max))))
            (when (and body (or bypass-cache (get-text-property pos 'display)))
              (agent-shell-mermaid--render-block pos next body nil bypass-cache))
            (setq pos next)))))))

;;;###autoload
(defun agent-shell-mermaid-on-theme-change (&rest _)
  "Refresh Mermaid diagrams in all buffers with `agent-shell-mermaid-mode'.
Suitable for `enable-theme-functions' or `doom-load-theme-hook'."
  (dolist (buf (buffer-list))
    (when (buffer-live-p buf)
      (with-current-buffer buf
        (when (bound-and-true-p agent-shell-mermaid-mode)
          (agent-shell-mermaid-refresh))))))

;;;###autoload
(defun agent-shell-mermaid-clear-cache ()
  "Delete all cached Mermaid images from `agent-shell-mermaid-cache-directory'."
  (interactive)
  (let ((dir (agent-shell-mermaid--cache-dir)))
    (when (file-directory-p dir)
      (delete-directory dir t)
      (when (called-interactively-p 'interactive)
        (message "Cleared Mermaid cache at %s" dir)))))

(defun agent-shell-mermaid--clear-buffer ()
  "Remove Mermaid image displays from the current buffer."
  (let ((inhibit-read-only t))
    (with-silent-modifications
      (save-excursion
        (let ((pos (point-min)))
          (while (< pos (point-max))
            (let* ((body (get-text-property pos 'agent-shell-mermaid-body))
                   (next (or (next-single-property-change
                              pos 'agent-shell-mermaid-body)
                             (point-max))))
              (when body
                (remove-text-properties
                 pos next
                 '(display nil keymap nil pointer nil help-echo nil
                   cursor-sensor-functions nil
                   agent-shell-markdown-image-width-ratio nil
                   agent-shell-markdown-image-window-width nil
                   agent-shell-mermaid-body nil)))
              (setq pos next))))))))

;;;###autoload
(define-minor-mode agent-shell-mermaid-mode
  "Minor mode to render fenced Mermaid diagrams inline in `agent-shell'."
  :lighter " Mermaid"
  :group 'agent-shell-mermaid
  (if agent-shell-mermaid-mode
      (add-hook 'agent-shell-markdown-render-functions
                #'agent-shell-mermaid--render nil t)
    (remove-hook 'agent-shell-markdown-render-functions
                 #'agent-shell-mermaid--render t)
    (agent-shell-mermaid--clear-buffer)))

(provide 'agent-shell-mermaid)
;;; agent-shell-mermaid.el ends here
