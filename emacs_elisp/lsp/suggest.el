;;; suggest.el --- Experimental local-LLM inline suggestions -*- lexical-binding: t -*-

(require 'cl-lib)

;;;; Settings
(defgroup weo/llm-suggest nil
  "Inline ghost-text suggestions from a local Ollama model."
  :group 'completion)

(defcustom weo/llm-suggest-code-model "qwen2.5-coder:3b-base"
  "Ollama model for code buffers.
Must be a Qwen2.5-Coder base model: prompts use its FIM and repo tokens."
  :type 'string)

(defcustom weo/llm-suggest-prose-model "qwen2.5-coder:3b-base"
  "Ollama model for prose (`text-mode') buffers.
Same as the code model by default so only one model sits in VRAM."
  :type 'string)

(defcustom weo/llm-suggest-endpoint "http://127.0.0.1:11434/v1/completions"
  "OpenAI-compatible completions endpoint of the Ollama server."
  :type 'string)

(defcustom weo/llm-suggest-map-chars 40000
  "Character budget for the project map (files and their definitions)."
  :type 'natnum)

(defcustom weo/llm-suggest-ctags-program "ctags"
  "Universal Ctags executable that builds the project map.
On Windows: winget install UniversalCtags.Ctags.  Without it the map
lists file names only."
  :type 'string)

(defconst weo/llm-suggest--stops ["<|file_sep|>" "<|repo_name|>" "<|endoftext|>"]
  "Stop sequences that end every FIM request.")

(defvar weo/llm-suggest--server nil
  "The `ollama serve' process this mode started, or nil.")

(defvar weo/llm-suggest--projects (make-hash-table :test #'equal)
  "Project root to its context plist, see `weo/llm-suggest--project'.")

(defvar weo/llm-suggest--ctags-warned nil
  "Non-nil once the missing-ctags message was shown.")

(defvar weo/llm-suggest-mode)
(defvar weo/llm-rank-suggestions-mode)
(declare-function projectile-project-files "projectile")
(declare-function projectile-project-name "projectile")
(declare-function weo/llm-rank--warm "suggest-rank")
(declare-function plz "plz")

;;;; Minuet
(use-package minuet
  :defer t
  :custom
  (minuet-provider 'openai-fim-compatible)
  ;; >1 so M-] / M-[ have something to cycle; Ollama queues the requests (NUM_PARALLEL=1)
  (minuet-n-completions 3)
  (minuet-context-window 4096)
  (minuet-auto-suggestion-debounce-delay 0.25)
  ;; minuet drops (not defers) keystrokes inside the throttle window; debounce alone paces requests
  (minuet-auto-suggestion-throttle-delay 0)
  :config
  ;; minuet--get-context assumes `comment-start' is a string; plain `text-mode' leaves it nil
  (dolist (fn '(minuet--add-tab-comment minuet--add-language-comment))
    (advice-add fn :around #'weo/llm-suggest--no-comment-syntax))
  (add-to-list 'minuet-auto-suggestion-block-predicates
               (lambda () buffer-read-only))
  (keymap-set minuet-active-mode-map "C-<tab>" #'minuet-accept-suggestion)
  (keymap-set minuet-active-mode-map "C-M-<return>" #'minuet-accept-suggestion-line)
  (keymap-set minuet-active-mode-map "M-]" #'minuet-next-suggestion)
  (keymap-set minuet-active-mode-map "M-[" #'minuet-previous-suggestion))

(defun weo/llm-suggest--no-comment-syntax (fn)
  "Call FN only when the buffer has comment syntax, else return \"\"."
  (if comment-start (funcall fn) ""))

;;;; Project map
(defun weo/llm-suggest--root ()
  "Projectile root of the current buffer, or nil."
  (and (fboundp 'projectile-project-root) (projectile-project-root)))

(defun weo/llm-suggest--pattern-line (pattern)
  "Definition line from ctags PATTERN, e.g. \"/^(defun f ()$/\"."
  (string-trim
   (replace-regexp-in-string
    "\\\\\\([/\\\\]\\)" "\\1"
    (replace-regexp-in-string "\\`/\\^\\|\\$?/\\'" "" pattern))))

(defun weo/llm-suggest--parse-tags (lines)
  "Parse ctags JSON LINES into (TAGS . INDEX).
TAGS maps a path to its definition lines in file order.  INDEX maps a
name to a list of (PATH . LINE)."
  (let ((tags (make-hash-table :test #'equal))
        (index (make-hash-table :test #'equal)))
    (dolist (l lines)
      (when-let* (((string-prefix-p "{" l))
                  (tag (ignore-errors (json-parse-string l :object-type 'plist)))
                  ((equal (plist-get tag :_type) "tag"))
                  (path (plist-get tag :path))
                  (pattern (plist-get tag :pattern))
                  (line (weo/llm-suggest--pattern-line pattern)))
        (unless (member line (gethash path tags))
          (push line (gethash path tags)))
        (push (cons path line) (gethash (plist-get tag :name) index))))
    (maphash (lambda (k v) (puthash k (nreverse v) tags)) tags)
    (cons tags index)))

(defun weo/llm-suggest--render-map (files tags budget)
  "Map text for FILES with their TAGS definitions, cut to BUDGET chars.
Return (TEXT . CUT), CUT non-nil when files were left out."
  (let ((len 0) parts cut)
    (catch 'full
      (dolist (f (sort (copy-sequence files) #'string<))
        (let ((chunk (concat f "\n" (mapconcat (lambda (l) (concat "  " l "\n"))
                                               (gethash f tags) ""))))
          (when (> (+ len (length chunk)) budget)
            (setq cut t)
            (throw 'full nil))
          (push chunk parts)
          (setq len (+ len (length chunk))))))
    (cons (apply #'concat (nreverse parts)) cut)))

(defun weo/llm-suggest--ctags (root files callback)
  "Run ctags on FILES (relative to ROOT) in the background.
Call CALLBACK with the output lines, or `failed'."
  (if-let* ((prog (executable-find weo/llm-suggest-ctags-program)))
      (let* ((default-directory root)
             (buf (generate-new-buffer " *llm-ctags*"))
             (proc (make-process
                    :name "llm-ctags" :buffer buf :noquery t :connection-type 'pipe
                    :command (list prog "--output-format=json" "--sort=no" "-L" "-" "-f" "-")
                    :sentinel
                    (lambda (p _)
                      (unless (process-live-p p)
                        (let ((ok (and (eq (process-status p) 'exit)
                                       (zerop (process-exit-status p))))
                              (out (with-current-buffer buf (buffer-string))))
                          (kill-buffer buf)
                          (funcall callback (if ok (split-string out "\r?\n" t) 'failed))))))))
        (process-send-string proc (concat (string-join files "\n") "\n"))
        (process-send-eof proc))
    (funcall callback 'failed)))

(defun weo/llm-suggest--render (project)
  "Re-render PROJECT's :map; return non-nil if the text changed."
  (pcase-let ((`(,text . ,cut) (weo/llm-suggest--render-map
                                (plist-get project :files) (plist-get project :tags)
                                weo/llm-suggest-map-chars)))
    (when (and cut (not (plist-get project :cut)))
      (message "weo/llm-suggest: project map cut to %d chars" weo/llm-suggest-map-chars))
    (plist-put project :cut cut)
    (unless (equal text (plist-get project :map))
      (plist-put project :map text)
      t)))

(defun weo/llm-suggest--merge-tags (project files lines)
  "Replace PROJECT's definitions for FILES with ctags LINES.
Warm the models when the map text changed."
  (if (eq lines 'failed)
      (unless weo/llm-suggest--ctags-warned
        (setq weo/llm-suggest--ctags-warned t)
        (message "weo/llm-suggest: universal-ctags failed or missing; map lists files only"))
    (pcase-let ((`(,tags . ,index) (weo/llm-suggest--parse-tags lines))
                (old-index (plist-get project :index)))
      (dolist (f files)
        (remhash f (plist-get project :tags)))
      (maphash (lambda (k v) (puthash k v (plist-get project :tags))) tags)
      (maphash (lambda (name hits)
                 (puthash name (seq-remove (lambda (h) (member (car h) files)) hits) old-index))
               old-index)
      (maphash (lambda (name hits)
                 (puthash name (append hits (gethash name old-index)) old-index))
               index)))
  (when (weo/llm-suggest--render project)
    (weo/llm-suggest--warm-project project)))

(defun weo/llm-suggest--readme (root)
  "(FILE . TEXT) of ROOT's README, TEXT capped at 4000 chars, or nil."
  (let ((default-directory root))
    (when-let* ((file (seq-find #'file-regular-p (file-expand-wildcards "README*"))))
      (cons file (with-temp-buffer
                   (insert-file-contents file nil 0 4000)
                   (buffer-string))))))

(defun weo/llm-suggest--project (root)
  "Context plist for ROOT, built on first use.
Keys :root :name :files :tags :index :readme :map :cut.  The map lists
file names until ctags finishes in the background."
  (or (gethash root weo/llm-suggest--projects)
      (let* ((default-directory root)
             (files (projectile-project-files root))
             (project (list :root root :name (projectile-project-name root) :files files
                            :tags (make-hash-table :test #'equal)
                            :index (make-hash-table :test #'equal)
                            :readme (weo/llm-suggest--readme root) :map nil :cut nil)))
        (puthash root project weo/llm-suggest--projects)
        (weo/llm-suggest--ctags root files
                                (lambda (lines) (weo/llm-suggest--merge-tags project files lines)))
        project)))

(defun weo/llm-suggest--after-save ()
  "Refresh the saved file's definitions in its project map."
  (when-let* ((root (weo/llm-suggest--root))
              (project (gethash root weo/llm-suggest--projects))
              (file (file-relative-name buffer-file-name root))
              ;; shortcut: files created after the project loaded stay out of the map until the
              ;; modes are toggled; add them here if that shows up in practice.
              ((member file (plist-get project :files))))
    (weo/llm-suggest--ctags root (list file)
                            (lambda (lines)
                              (weo/llm-suggest--merge-tags project (list file) lines)))))

(defun weo/llm-suggest--on-switch-project ()
  "Load the current project's map, or re-warm it if already loaded."
  (if-let* ((root (weo/llm-suggest--root)))
      (if-let* ((project (gethash root weo/llm-suggest--projects)))
          (weo/llm-suggest--warm-project project)
        (weo/llm-suggest--project root))
    (weo/llm-suggest--warm-project nil)))

;;;; Prompts
(defun weo/llm-suggest--fim-header (project)
  "Qwen repo-level prompt header for PROJECT: map and README."
  (let ((readme (plist-get project :readme)))
    (concat (format "<|repo_name|>%s\n" (or (plist-get project :name) ""))
            "<|file_sep|>PROJECT_MAP\n" (plist-get project :map)
            (when readme (format "<|file_sep|>%s\n%s\n" (car readme) (cdr readme))))))

(defun weo/llm-suggest--symbols-near-point ()
  "Symbols within 20 lines of point, in buffer order."
  (save-excursion
    (let ((beg (progn (forward-line -20) (point)))
          (end (progn (forward-line 40) (point)))
          syms)
      (goto-char beg)
      (while (re-search-forward "\\_<\\(?:\\sw\\|\\s_\\)+\\_>" end t)
        (push (match-string-no-properties 0) syms))
      (delete-dups (nreverse syms)))))

(defun weo/llm-suggest--lookup (index symbols file)
  "Up to 8 \"path: line\" definitions from INDEX for SYMBOLS outside FILE.
At most 2 per symbol."
  (let (out)
    (catch 'done
      (dolist (s symbols)
        (dolist (hit (seq-take (seq-remove (lambda (h) (equal (car h) file)) (gethash s index)) 2))
          (let ((str (format "%s: %s" (car hit) (cdr hit))))
            (unless (member str out) (push str out))
            (when (= (length out) 8) (throw 'done nil))))))
    (nreverse out)))

(defun weo/llm-suggest--related (project)
  "Definitions from other files of PROJECT for symbols near point."
  (when project
    (weo/llm-suggest--lookup
     (plist-get project :index) (weo/llm-suggest--symbols-near-point)
     (and buffer-file-name (file-relative-name buffer-file-name (plist-get project :root))))))

(defun weo/llm-suggest--prompt (ctx)
  "Qwen repo-level FIM prompt from CTX.
The project header comes first so Ollama reuses its cached KV prefix."
  (let* ((root (weo/llm-suggest--root))
         (project (and root (weo/llm-suggest--project root)))
         (related (weo/llm-suggest--related project)))
    (concat (when project (weo/llm-suggest--fim-header project))
            (when related
              (concat "<|file_sep|>RELATED\n" (string-join related "\n") "\n"))
            (when buffer-file-name
              (format "<|file_sep|>%s\n"
                      (file-relative-name buffer-file-name (or root default-directory))))
            "<|fim_prefix|>" (plist-get ctx :before-cursor)
            "<|fim_suffix|>" (plist-get ctx :after-cursor)
            "<|fim_middle|>")))

(defun weo/llm-suggest--block-p (line)
  "Non-nil if LINE, the text before point, opens a block.
That is an unclosed bracket or a trailing colon."
  (or (string-suffix-p ":" (string-trim-right line))
      (> (cl-count-if (lambda (c) (memq c '(?\( ?\[ ?\{))) line)
         (cl-count-if (lambda (c) (memq c '(?\) ?\] ?\}))) line))))

(defun weo/llm-suggest--line-transform (request)
  "Limit REQUEST to the rest of the line, or the block the line opens.
Lisp buffers always get line mode: nearly every line has open parens."
  (let ((block (and (not (derived-mode-p 'lisp-data-mode))
                    (weo/llm-suggest--block-p
                     (buffer-substring-no-properties (line-beginning-position) (point)))))
        (body (plist-get request :body)))
    (plist-put body :max_tokens (if block 160 48))
    (plist-put body :stop (vconcat (list (if block "\n\n" "\n")) weo/llm-suggest--stops))
    request))

(defun weo/llm-suggest--options (model)
  "Fresh minuet FIM options for Ollama MODEL.
No :suffix, so Ollama passes the hand-built prompt through raw."
  (list :model model
        :end-point weo/llm-suggest-endpoint
        :api-key (lambda () "ollama")
        :name "Ollama"
        :template (list :prompt #'weo/llm-suggest--prompt :suffix nil)
        :transform (list #'weo/llm-suggest--line-transform)
        :get-text-fn #'minuet--openai-fim-get-text-fn
        ;; temperature high enough that the n completions differ; minuet drops duplicates
        :optional (list :max_tokens 48 :temperature 0.6 :stop weo/llm-suggest--stops)))

;;;; Server
(defun weo/llm-suggest--active-p ()
  "Non-nil while ghost text or ranking is on."
  (or weo/llm-suggest-mode (bound-and-true-p weo/llm-rank-suggestions-mode)))

(defun weo/llm-suggest--warm (endpoint body &optional tries)
  "POST BODY to ENDPOINT so Ollama loads the model and caches the prefix.
Retries while the server starts; TRIES counts attempts."
  (plz 'post endpoint
    :headers '(("Content-Type" . "application/json"))
    :body (json-serialize body)
    :then #'ignore
    :else (lambda (_)
            (let ((tries (1+ (or tries 0))))
              (when (and (weo/llm-suggest--active-p) (< tries 15))
                (run-at-time 1 nil #'weo/llm-suggest--warm endpoint body tries))))))

(defun weo/llm-suggest--warm-project (project)
  "Warm the models of the enabled modes with PROJECT's prefix.
PROJECT nil just loads the models."
  (when weo/llm-suggest-mode
    (weo/llm-suggest--warm weo/llm-suggest-endpoint
                           (list :model weo/llm-suggest-code-model :max_tokens 1
                                 :prompt (if project (weo/llm-suggest--fim-header project) ""))))
  (when (bound-and-true-p weo/llm-rank-suggestions-mode)
    (weo/llm-rank--warm project)))

(defun weo/llm-suggest--server-up-p ()
  "Return non-nil if something listens on Ollama's port."
  (ignore-errors
    (delete-process
     (make-network-process :name "ollama-probe" :host "127.0.0.1" :service 11434))
    t))

(defconst weo/llm-suggest--windows-env
  '(("OLLAMA_FLASH_ATTENTION" . "1")
    ("OLLAMA_CONTEXT_LENGTH" . "16384")
    ("OLLAMA_NUM_PARALLEL" . "1")
    ("OLLAMA_KEEP_ALIVE" . "30m"))
  "User env vars for the always-on Windows Ollama tray server.
30m, not -1: the tray server outlives the mode, so the model must unload.")

(defun weo/llm-suggest--windows-setx ()
  "Persist `weo/llm-suggest--windows-env' with setx where Emacs's env differs."
  (when-let* ((stale (seq-remove (lambda (kv) (equal (getenv (car kv)) (cdr kv)))
                                 weo/llm-suggest--windows-env)))
    (dolist (kv stale)
      (call-process "setx" nil nil nil (car kv) (cdr kv)))
    (message "Ollama env set (%s); restart the Ollama tray app to apply"
             (mapconcat #'car stale ", "))))

(defun weo/llm-suggest--start-server ()
  "Start `ollama serve' unless a server is already running.
Warn when the running server is not ours: it lacks the env below."
  (cond
   ((process-live-p weo/llm-suggest--server))
   ((weo/llm-suggest--server-up-p)
    ;; Windows always uses the tray server, configured by `weo/llm-suggest--windows-setx'
    (unless (eq system-type 'windows-nt)
      (display-warning 'weo/llm-suggest
                       "Ollama was started outside `weo/llm-suggest-mode'; it may run on \
CPU without the CUDA path or context length.  Stop it, then toggle the mode.")))
   (t
    (unless (executable-find "ollama")
      (user-error "Ollama not found on `exec-path'"))
    (let ((process-environment
           (append '("OLLAMA_KEEP_ALIVE=-1" ; stay warm while the mode is on
                     "OLLAMA_FLASH_ATTENTION=1"
                     "OLLAMA_CONTEXT_LENGTH=16384"
                     "OLLAMA_NUM_PARALLEL=1")
                   ;; WSL: libcuda.so lives here, not in /run/opengl-driver/lib
                   (when (file-directory-p "/usr/lib/wsl/lib")
                     (list (concat "LD_LIBRARY_PATH=/usr/lib/wsl/lib"
                                   (when-let* ((p (getenv "LD_LIBRARY_PATH"))) (concat ":" p)))))
                   process-environment)))
      (setq weo/llm-suggest--server
            (start-process "ollama" " *ollama*" "ollama" "serve")))
    (set-process-query-on-exit-flag weo/llm-suggest--server nil))))

(defun weo/llm-suggest--start ()
  "Start the server and project tracking shared by both modes."
  (require 'plz)
  (when (eq system-type 'windows-nt)
    (weo/llm-suggest--windows-setx))
  (weo/llm-suggest--start-server)
  (add-hook 'projectile-after-switch-project-hook #'weo/llm-suggest--on-switch-project)
  (add-hook 'after-save-hook #'weo/llm-suggest--after-save)
  (weo/llm-suggest--on-switch-project))

(defun weo/llm-suggest--stop ()
  "Stop the server and project tracking once neither mode is on."
  (unless (weo/llm-suggest--active-p)
    (remove-hook 'projectile-after-switch-project-hook #'weo/llm-suggest--on-switch-project)
    (remove-hook 'after-save-hook #'weo/llm-suggest--after-save)
    (clrhash weo/llm-suggest--projects)
    (when (process-live-p weo/llm-suggest--server)
      (kill-process weo/llm-suggest--server))
    (setq weo/llm-suggest--server nil)))

;;;; Mode
(defun weo/llm-suggest--setup-buffer ()
  "Turn on minuet suggestions in the current buffer."
  (unless (derived-mode-p 'prog-mode)
    (setq-local minuet-openai-fim-compatible-options
                (weo/llm-suggest--options weo/llm-suggest-prose-model)))
  (minuet-auto-suggestion-mode 1))

(defun weo/llm-suggest--buffers ()
  "Live buffers that suggestions apply to."
  (seq-filter (lambda (b)
                (with-current-buffer b
                  (and (not (minibufferp)) (derived-mode-p 'prog-mode 'text-mode))))
              (buffer-list)))

;;;###autoload
(define-minor-mode weo/llm-suggest-mode
  "Experimental: ghost-text suggestions from a local Ollama model.
Suggests the rest of the current line, or the rest of the block the
line opens.  Code buffers use `weo/llm-suggest-code-model', `text-mode'
buffers `weo/llm-suggest-prose-model'.  Each projectile project's map
(files and their definitions, from universal-ctags) and README are
loaded once and prefixed to every prompt.  Starts `ollama serve' if
needed and stops it when no LLM mode is on.  Pull models first:
ollama pull MODEL."
  :global t
  :group 'weo/llm-suggest
  (if weo/llm-suggest-mode
      (progn
        (require 'minuet)
        (setq minuet-openai-fim-compatible-options
              (weo/llm-suggest--options weo/llm-suggest-code-model))
        (add-hook 'prog-mode-hook #'weo/llm-suggest--setup-buffer)
        (add-hook 'text-mode-hook #'weo/llm-suggest--setup-buffer)
        (dolist (b (weo/llm-suggest--buffers))
          (with-current-buffer b (weo/llm-suggest--setup-buffer)))
        (weo/llm-suggest--start))
    (remove-hook 'prog-mode-hook #'weo/llm-suggest--setup-buffer)
    (remove-hook 'text-mode-hook #'weo/llm-suggest--setup-buffer)
    (dolist (b (weo/llm-suggest--buffers))
      (with-current-buffer b
        (when (bound-and-true-p minuet-auto-suggestion-mode)
          (minuet-dismiss-suggestion)
          (minuet-auto-suggestion-mode -1))))
    (weo/llm-suggest--stop)))

(provide 'suggest)
;;; suggest.el ends here
