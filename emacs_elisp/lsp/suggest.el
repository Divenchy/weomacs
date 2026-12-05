;;; suggest.el --- Experimental local-LLM inline suggestions -*- lexical-binding: t -*-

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

(defcustom weo/llm-suggest-project-chars 12000
  "Character budget for the per-project context (file list and README)."
  :type 'natnum)

(defvar weo/llm-suggest--server nil
  "The `ollama serve' process this mode started, or nil.")

(defvar weo/llm-suggest--projects (make-hash-table :test #'equal)
  "Project root to its prompt header, built once per project.")

(defvar weo/llm-suggest-mode)
(declare-function projectile-project-files "projectile")
(declare-function projectile-project-name "projectile")

;;;; Minuet
(use-package minuet
  :defer t
  :custom
  (minuet-provider 'openai-fim-compatible)
  (minuet-n-completions 1)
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

;;;; Project context
(defun weo/llm-suggest--root ()
  "Projectile root of the current buffer, or nil."
  (and (fboundp 'projectile-project-root) (projectile-project-root)))

(defun weo/llm-suggest--cap (s n)
  "S cut to at most N characters."
  (substring s 0 (min n (length s))))

(defun weo/llm-suggest--build-context (root)
  "Qwen repo-level prompt header for ROOT: file list and README."
  (let* ((default-directory root)
         (half (/ weo/llm-suggest-project-chars 2))
         (readme (seq-find #'file-regular-p (file-expand-wildcards "README*"))))
    (concat (format "<|repo_name|>%s\n" (projectile-project-name root))
            "<|file_sep|>FILES\n"
            (weo/llm-suggest--cap (string-join (projectile-project-files root) "\n") half)
            "\n"
            (when readme
              (format "<|file_sep|>%s\n%s\n" readme
                      (weo/llm-suggest--cap
                       (with-temp-buffer (insert-file-contents readme) (buffer-string))
                       half))))))

(defun weo/llm-suggest--warm (prompt &optional tries)
  "Load the code model and cache PROMPT's KV prefix in Ollama.
Retries while the server starts; TRIES counts attempts."
  (plz 'post weo/llm-suggest-endpoint
    :headers '(("Content-Type" . "application/json"))
    :body (json-serialize (list :model weo/llm-suggest-code-model :prompt prompt :max_tokens 1))
    :then #'ignore
    :else (lambda (_)
            (let ((tries (1+ (or tries 0))))
              (when (and weo/llm-suggest-mode (< tries 15))
                (run-at-time 1 nil #'weo/llm-suggest--warm prompt tries))))))

(defun weo/llm-suggest--project-context (root)
  "Prompt header for ROOT; built and warmed on first use."
  (or (gethash root weo/llm-suggest--projects)
      (let ((ctx (weo/llm-suggest--build-context root)))
        (weo/llm-suggest--warm ctx)
        (puthash root ctx weo/llm-suggest--projects))))

(defun weo/llm-suggest--on-switch-project ()
  "Load context for the project just switched to."
  (when-let* ((root (weo/llm-suggest--root)))
    (weo/llm-suggest--project-context root)))

(defun weo/llm-suggest--prompt (ctx)
  "Qwen repo-level FIM prompt from CTX.
The project header comes first so Ollama reuses its cached KV prefix."
  (let ((root (weo/llm-suggest--root)))
    (concat (when root (weo/llm-suggest--project-context root))
            (when buffer-file-name
              (format "<|file_sep|>%s\n"
                      (file-relative-name buffer-file-name (or root default-directory))))
            "<|fim_prefix|>" (plist-get ctx :before-cursor)
            "<|fim_suffix|>" (plist-get ctx :after-cursor)
            "<|fim_middle|>")))

(defun weo/llm-suggest--options (model)
  "Fresh minuet FIM options for Ollama MODEL.
No :suffix, so Ollama passes the hand-built prompt through raw."
  (list :model model
        :end-point weo/llm-suggest-endpoint
        :api-key (lambda () "ollama")
        :name "Ollama"
        :template (list :prompt #'weo/llm-suggest--prompt :suffix nil)
        :transform nil
        :get-text-fn #'minuet--openai-fim-get-text-fn
        :optional (list :max_tokens 48 :temperature 0.2
                        :stop ["<|file_sep|>" "<|repo_name|>" "<|endoftext|>"])))

;;;; Mode
(defun weo/llm-suggest--server-up-p ()
  "Return non-nil if something listens on Ollama's port."
  (ignore-errors
    (delete-process
     (make-network-process :name "ollama-probe" :host "127.0.0.1" :service 11434))
    t))

(defconst weo/llm-suggest--windows-env
  '(("OLLAMA_FLASH_ATTENTION" . "1")
    ("OLLAMA_CONTEXT_LENGTH" . "8192")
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
                     "OLLAMA_CONTEXT_LENGTH=8192"
                     "OLLAMA_NUM_PARALLEL=1")
                   ;; WSL: libcuda.so lives here, not in /run/opengl-driver/lib
                   (when (file-directory-p "/usr/lib/wsl/lib")
                     (list (concat "LD_LIBRARY_PATH=/usr/lib/wsl/lib"
                                   (when-let* ((p (getenv "LD_LIBRARY_PATH"))) (concat ":" p)))))
                   process-environment)))
      (setq weo/llm-suggest--server
            (start-process "ollama" " *ollama*" "ollama" "serve")))
    (set-process-query-on-exit-flag weo/llm-suggest--server nil))))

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
  "Experimental: inline suggestions from a local Ollama model.
Code buffers use `weo/llm-suggest-code-model', `text-mode' buffers use
`weo/llm-suggest-prose-model'.  Each projectile project's file list and
README are loaded once and prefixed to every prompt.  Starts `ollama
serve' if needed and stops it when turned off.  Pull models first:
ollama pull MODEL."
  :global t
  :group 'weo/llm-suggest
  (clrhash weo/llm-suggest--projects)
  (if weo/llm-suggest-mode
      (progn
        (require 'minuet)
        (when (eq system-type 'windows-nt)
          (weo/llm-suggest--windows-setx))
        (weo/llm-suggest--start-server)
        (setq minuet-openai-fim-compatible-options
              (weo/llm-suggest--options weo/llm-suggest-code-model))
        (add-hook 'prog-mode-hook #'weo/llm-suggest--setup-buffer)
        (add-hook 'text-mode-hook #'weo/llm-suggest--setup-buffer)
        (add-hook 'projectile-after-switch-project-hook #'weo/llm-suggest--on-switch-project)
        (dolist (b (weo/llm-suggest--buffers))
          (with-current-buffer b (weo/llm-suggest--setup-buffer)))
        (unless (weo/llm-suggest--on-switch-project)
          (weo/llm-suggest--warm "")))
    (remove-hook 'prog-mode-hook #'weo/llm-suggest--setup-buffer)
    (remove-hook 'text-mode-hook #'weo/llm-suggest--setup-buffer)
    (remove-hook 'projectile-after-switch-project-hook #'weo/llm-suggest--on-switch-project)
    (dolist (b (weo/llm-suggest--buffers))
      (with-current-buffer b
        (when (bound-and-true-p minuet-auto-suggestion-mode)
          (minuet-dismiss-suggestion)
          (minuet-auto-suggestion-mode -1))))
    (when (process-live-p weo/llm-suggest--server)
      (kill-process weo/llm-suggest--server))
    (setq weo/llm-suggest--server nil)))

(provide 'suggest)
;;; suggest.el ends here
