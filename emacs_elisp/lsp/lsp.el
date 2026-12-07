;;; lsp.el --- LSP and language configuration -*- lexical-binding: t -*-

;;;; Corfu
(use-package corfu
  :custom
  (corfu-cycle t)
  (corfu-count 5) ; page size of the one-line popup (corfu-row.el)
  (corfu-auto t)
  (corfu-auto-delay 0.0)
  (corfu-auto-prefix 1)
  (corfu-popupinfo-delay '(0.4 . 0.2))
  (corfu-preview-current nil)
  (corfu-on-exact-match nil)
  :init
  (global-corfu-mode)
  (corfu-popupinfo-mode)
  :config
  ;; Only our keys: corfu's defaults remap C-a/C-e, arrows, scrolling and more
  (setcdr corfu-map (cdr (define-keymap
                           "M-n" #'corfu-next
                           "M-p" #'corfu-previous
                           "C-i" #'corfu-insert
                           "C-g" #'corfu-quit
                           "M-d" #'corfu-popupinfo-toggle)))
  (with-eval-after-load 'corfu-popupinfo
    (setcdr corfu-popupinfo-map nil))
  (load-file "~/.emacs.d/lsp/corfu-row.el"))
(use-package corfu-prescient
  :after corfu
  :config
  (corfu-prescient-mode 1)
  ;; corfu-prescient binds `prescient-toggle-map' here; let global `save-buffer' through
  (define-key corfu-map (kbd "M-s") nil)
  (define-key corfu-map (kbd "M-'") prescient-toggle-map))

;;;; Cape
(use-package cape
  :init
  (add-to-list 'completion-at-point-functions #'cape-dabbrev)
  (add-to-list 'completion-at-point-functions #'cape-file)
  (add-to-list 'completion-at-point-functions #'cape-keyword)
  :bind (("C-c c p" . completion-at-point)
         ("C-c c d" . cape-dabbrev)
         ("C-c c f" . cape-file)
         ("C-c c k" . cape-keyword)
         ("C-c c s" . cape-elisp-symbol)
         ("C-c c h" . cape-history)))

;;;; Kind-icon
(use-package kind-icon
  :after corfu
  :custom
  (kind-icon-default-face 'corfu-default)
  ;; A full-height (1.0) SVG icon sits centred on the text and makes each row ~7px taller than the
  ;; line height corfu sizes its popup by, cutting off the last candidate.  0.8 fits the line.
  (kind-icon-default-style
   '(:padding 0 :stroke 0 :margin 0 :radius 0 :height 0.8 :scale 1.0 :background nil))
  :config
  (add-to-list 'corfu-margin-formatters #'kind-icon-margin-formatter))

;;;; Yasnippet
(use-package yasnippet
  ;; TAB (= C-i) is corfu-insert, so field navigation moves off it
  :bind (:map yas-keymap
              ("TAB" . nil)
              ([(shift tab)] . nil)
              ([backtab] . nil)
              ("C-o" . yas-next-field)
              ("C-S-o" . yas-prev-field))
  :config
  (yas-global-mode 1))

;;;; Tree-sitter Sources (for manual installation if needed)
(setq treesit-language-source-alist
      '((elixir "https://github.com/elixir-lang/tree-sitter-elixir")
        (heex "https://github.com/phoenixframework/tree-sitter-heex")
        (yaml "https://github.com/ikatyang/tree-sitter-yaml")
        (json "https://github.com/tree-sitter/tree-sitter-json")
        (toml "https://github.com/ikatyang/tree-sitter-toml")
        (typescript "https://github.com/tree-sitter/tree-sitter-typescript" "master" "typescript/src")
        (tsx "https://github.com/tree-sitter/tree-sitter-typescript" "master" "tsx/src")
        (rust "https://github.com/tree-sitter/tree-sitter-rust")
        (c "https://github.com/tree-sitter/tree-sitter-c")
        (cpp "https://github.com/tree-sitter/tree-sitter-cpp")
        (python "https://github.com/tree-sitter/tree-sitter-python")
        (bash "https://github.com/tree-sitter/tree-sitter-bash")
        (html "https://github.com/tree-sitter/tree-sitter-html")
        (css "https://github.com/tree-sitter/tree-sitter-css")
        (javascript "https://github.com/tree-sitter/tree-sitter-javascript")
        (odin "https://github.com/ap29600/tree-sitter-odin")
	(ada "https://github.com/briot/tree-sitter-ada")
        (c-sharp "https://github.com/tree-sitter/tree-sitter-c-sharp")
        (java "https://github.com/tree-sitter/tree-sitter-java")
        (scala "https://github.com/tree-sitter/tree-sitter-scala")
        (haskell "https://github.com/tree-sitter/tree-sitter-haskell")
        (fsharp "https://github.com/ionide/tree-sitter-fsharp" "main" "fsharp/src")
        (fsharp-signature "https://github.com/ionide/tree-sitter-fsharp" "main" "fsharp_signature/src")
        (zig "https://github.com/tree-sitter-grammars/tree-sitter-zig")))

(when (treesit-available-p)
  (dolist (remap '((csharp-mode . csharp-ts-mode)
                   (yaml-mode . yaml-ts-mode)))
    (add-to-list 'major-mode-remap-alist remap)))

;;;; LSP Performance
;; - Native JSON: built into Emacs 30+, nothing to do.
;; - Plists: LSP_USE_PLISTS is set in early-init.el

;; Server responses can be several MB; the 4 KB default means many small reads
(setq read-process-output-max (* 1024 1024)) ; Max is 1 MB, it don't hurt to max why not

(defun weo/lsp-check-plists ()
  "Warn if lsp-mode's byte-code disagrees with `lsp-use-plists'.
A mismatch makes every protocol accessor return nil, which breaks LSP silently."
  (let ((compiled-with-plists (equal (lsp:hover-contents (list :contents t)) t)))
    (unless (eq compiled-with-plists (and lsp-use-plists t))
      (display-warning
       'lsp-mode
       (format "lsp-mode was compiled with plists %s but `lsp-use-plists' is %S. Set LSP_USE_PLISTS before \
lsp-mode loads (early-init.el) and reinstall lsp-mode, lsp-ui, lsp-treemacs and dap-mode."
               (if compiled-with-plists "on" "off") lsp-use-plists)
       :error))))

;;;; Xref History
(defvar weo/xref--landing nil
  "Marker where the last xref jump or history step landed.")

(defvar weo/xref--stepping nil)

(defun weo/xref--record-landing ()
  "Remember point as where the current xref move landed."
  (setq weo/xref--landing (point-marker)))

(defun weo/xref--forget-landing (&rest _)
  "Drop the landing spot; a new jump whose destination never runs the hook falls back to point."
  (setq weo/xref--landing nil))

(defun weo/xref--step-from-landing (step)
  "Run xref history STEP, saving the last landing spot rather than point."
  (let ((weo/xref--stepping t))
    (funcall step))
  (weo/xref--record-landing))

(defun weo/xref--landing-args (args)
  "While stepping, replace the marker in ARGS with the last landing spot."
  (if (and weo/xref--stepping (markerp weo/xref--landing) (marker-buffer weo/xref--landing))
      (list (copy-marker weo/xref--landing))
    args))

(use-package xref
  :config
  (add-hook 'xref-after-jump-hook #'weo/xref--record-landing)
  (advice-add 'xref-push-marker-stack :after #'weo/xref--forget-landing)
  (advice-add 'xref-go-back :around #'weo/xref--step-from-landing)
  (advice-add 'xref-go-forward :around #'weo/xref--step-from-landing)
  (advice-add 'xref--push-backward :filter-args #'weo/xref--landing-args)
  (advice-add 'xref--push-forward :filter-args #'weo/xref--landing-args))

;;;; LSP Mode Configuration
(use-package lsp-mode
  :init
  (setq lsp-keymap-prefix "C-c l")
  (setq lsp-enable-snippet t)
  (setq lsp-completion-provider :none)
  (setq lsp-headerline-breadcrumb-enable t)
  (setq lsp-enable-symbol-highlighting t)
  (setq lsp-enable-on-type-formatting nil)
  (setq lsp-modeline-diagnostics-enable t)
  (setq lsp-modeline-code-actions-enable t)
  
  (setq lsp-idle-delay 0.2)
  (setq lsp-log-io nil)  ; Set to t for debugging; slows everything down

  :config
  (weo/lsp-check-plists)
  ;; `lsp-find-definition' pushes the xref marker stack; pop it back toward the first jump
  (define-key lsp-mode-map (kbd "<left>") #'xref-go-back)
  (define-key lsp-mode-map (kbd "<right>") #'xref-go-forward)

  ;; lsp-mode's defaults already cover target, _build, obj, .gradle, ...
  (dolist (dir '("[/\\\\]build\\'"
                 "[/\\\\]out\\'"
                 "[/\\\\]bin\\'"
                 "[/\\\\]cmake-build-[^/\\\\]+\\'"
                 "[/\\\\]\\.cache\\'"
                 "[/\\\\]artifacts\\'"
                 "[/\\\\]TestResults\\'"
                 "[/\\\\]\\.zig-cache\\'"
                 "[/\\\\]zig-cache\\'"
                 "[/\\\\]zig-out\\'"
                 "[/\\\\]alire\\'"
                 "[/\\\\]deps\\'"
                 "[/\\\\]ebin\\'"
                 "[/\\\\]cover\\'"
                 "[/\\\\]_checkouts\\'"
                 "[/\\\\]\\.expert\\'"))
    (add-to-list 'lsp-file-watch-ignored-directories dir))


  (dolist (config '((c-ts-mode . "c")
		    (c++-ts-mode . "cpp")
		    (ada-ts-mode . "ada")
                    (zig-ts-mode . "zig")
		    (csharp-mode . "csharp")
                    (csharp-ts-mode . "csharp")
		    (nix-mode . "nix")
                    (elixir-mode . "elixir")
                    (elixir-ts-mode . "elixir")
                    (heex-ts-mode . "elixir")
                    (yaml-mode . "yaml")
                    (yaml-ts-mode . "yaml")
                    (json-ts-mode . "json")
                    (toml-ts-mode . "toml")
                    (tsx-ts-mode . "typescriptreact")))
    (add-to-list 'lsp-language-id-configuration config))

  :hook
  ((c-ts-mode . lsp-deferred)
   (c++-ts-mode . lsp-deferred)
   (c-mode . lsp-deferred)   
   (ada-ts-mode . lsp-deferred)
   (zig-ts-mode . lsp-deferred)
   (rust-mode . lsp-deferred)
   (csharp-ts-mode . lsp-deferred)
   (nix-mode . lsp-deferred)
   (elixir-mode . lsp-deferred)
   (elixir-ts-mode . lsp-deferred)
   (heex-ts-mode . lsp-deferred)
   (yaml-mode . lsp-deferred)
   (yaml-ts-mode . lsp-deferred)
   (js-mode . lsp-deferred)
   (json-ts-mode . lsp-deferred)
   (typescript-mode . lsp-deferred)
   (tsx-ts-mode . lsp-deferred)
   (toml-ts-mode . lsp-deferred)
   (powershell-mode . lsp-deferred)
   (glsl-mode . lsp-deferred)
   (haskell-ts-mode . lsp-deferred)
   (fsharp-ts-mode . lsp-deferred)
   (lsp-mode . lsp-enable-which-key-integration))

  :commands (lsp lsp-deferred))

;;;; UI
(use-package lsp-ui
  :after lsp-mode
  :custom
  (lsp-ui-doc-enable t)
  (lsp-ui-doc-show-with-cursor nil)
  (lsp-ui-doc-show-with-mouse t)
  (lsp-ui-sideline-enable t)
  (lsp-ui-sideline-show-diagnostics t)
  (lsp-ui-sideline-show-code-actions t)
  (lsp-ui-peek-always-show t))
;;;; LSP Treemacs
(use-package lsp-treemacs
  :after lsp-mode
  :commands lsp-treemacs-errors-list)

;;;; Custom Language Server Registration
;; Elixir LS
(defun weo/find-elixir-ls ()
  "Find Elixir language server."
  (or (executable-find "lexical")
      (executable-find "elixir-ls")
      (executable-find "language_server.sh")
      (let ((path (expand-file-name "~/.local/share/elixir-ls/release/language_server.sh")))
        (when (file-executable-p path) path))))

(with-eval-after-load 'lsp-mode
  (when-let ((elixir-ls (weo/find-elixir-ls)))
    (lsp-register-client
     (make-lsp-client
      :new-connection (lsp-stdio-connection (list elixir-ls))
      :major-modes '(elixir-mode elixir-ts-mode heex-ts-mode)
      :server-id 'elixir-ls
      :priority 1))))

;; CSharp LS (client comes from lsp-csharp; defs into BCL/NuGet need metadata URIs)
(with-eval-after-load 'lsp-mode
  (lsp-register-custom-settings '(("csharp.useMetadataUris" t t))))
(put 'lsp-csharp-solution-file 'safe-local-variable #'stringp)

;;;; Completion Setup for LSP
(defun weo/lsp-mode-setup-completion ()
  "Configure completion for LSP; offer snippets alongside server candidates."
  (setf (alist-get 'styles (alist-get 'lsp-capf completion-category-defaults))
        '(orderless))
  (when lsp-completion-mode
    (setq-local completion-at-point-functions
                (list (cape-capf-super #'lsp-completion-at-point #'yasnippet-capf) t))))

(add-hook 'lsp-completion-mode-hook #'weo/lsp-mode-setup-completion)

(defun weo/treesit-install-all-grammars ()
  "Install all tree-sitter grammars."
  (interactive)
  (dolist (grammar treesit-language-source-alist)
    (let ((lang (car grammar)))
      (unless (treesit-language-available-p lang)
        (message "Installing %s grammar..." lang)
        (treesit-install-language-grammar lang)))))

(load-file "~/.emacs.d/lsp/debugging.el")
(load-file "~/.emacs.d/lsp/suggest.el")
(load-file "~/.emacs.d/lsp/suggest-rank.el")
(load-file "~/.emacs.d/lsp/TestExplorer.el")
(load-file "~/.emacs.d/lsp/refactorer.el")

;; Each language module (modules/langs/*.nix) deploys its own file here, so none are listed.
(dolist (file (directory-files "~/.emacs.d/lsp/langs" t "\\.el\\'"))
  (load-file file))
