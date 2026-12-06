;;; suggest-rank.el --- Experimental local-LLM ranking of corfu candidates -*- lexical-binding: t -*-

;; The corfu auto popup waits for a local instruct model to pick the most relevant
;; candidates; those come first, the rest follow in the usual (prescient) order.
;; One ranking per completion field: typing more of the same word reuses it.

(require 'cl-lib)

(defcustom weo/llm-rank-model "qwen2.5-coder:3b-instruct"
  "Ollama instruct model that ranks corfu candidates."
  :type 'string
  :group 'weo/llm-suggest)

(defcustom weo/llm-rank-timeout 1.5
  "Seconds to wait for a ranking before showing the popup unranked."
  :type 'number
  :group 'weo/llm-suggest)

(defcustom weo/llm-rank-count 10
  "Most candidates the model may float to the top."
  :type 'natnum
  :group 'weo/llm-suggest)

(defconst weo/llm-rank--max-candidates 60
  "Candidates sent to the model, taken from the top of corfu's list.")

(defvar weo/llm-rank--key nil
  "(BUFFER BEG PREFIX) of the field the current ranking belongs to.")

(defvar weo/llm-rank--ranking nil
  "Candidate names for `weo/llm-rank--key', best first, or `pending'.")

(defvar weo/llm-rank--process nil
  "The in-flight ranking request.")

(defvar weo/llm-rank--prev-sort nil
  "`corfu-sort-override-function' before the mode wrapped it.")

(defvar weo/llm-rank--retrigger nil
  "Non-nil while a reply re-runs auto completion.")

(defvar corfu-sort-override-function)
(defvar corfu-sort-function)
(defvar weo/llm-rank-suggestions-mode)
(declare-function plz "plz")
(declare-function corfu--metadata-get "corfu")
(declare-function corfu-auto--complete-deferred "corfu-auto")
(declare-function weo/llm-suggest--root "suggest")
(declare-function weo/llm-suggest--project "suggest")
(declare-function weo/llm-suggest--related "suggest")
(declare-function weo/llm-suggest--warm "suggest")
(declare-function weo/llm-suggest--start "suggest")
(declare-function weo/llm-suggest--stop "suggest")
(defvar weo/llm-suggest-endpoint)

;;;; Pure parts
(defun weo/llm-rank--parse (reply names)
  "Members of NAMES that REPLY lists one per line, in reply order.
Numbering, bullets, backticks and trailing annotations are ignored.
At most `weo/llm-rank-count'."
  (let (out)
    (dolist (line (split-string reply "\n" t))
      (let* ((l (replace-regexp-in-string
                 "\\`[[:space:]]*\\(?:[0-9]+[.):]\\|[-*•]\\)[[:space:]]+" "" line))
             (l (string-trim (replace-regexp-in-string "`" "" l)))
             (name (or (car (member l names))
                       (car (member (car (split-string l)) names)))))
        (when (and name (not (member name out)) (< (length out) weo/llm-rank-count))
          (push name out))))
    (nreverse out)))

(defun weo/llm-rank--merge (ranking cands)
  "CANDS with those named in RANKING first, in RANKING order.
Returns the original candidate objects; the rest keep their order."
  (let ((top (delq nil (mapcar (lambda (r) (seq-find (lambda (c) (string= c r)) cands))
                               ranking))))
    (nconc top (seq-remove (lambda (c) (memq c top)) cands))))

;;;; Request
(defun weo/llm-rank--endpoint ()
  "Chat completions endpoint next to `weo/llm-suggest-endpoint'."
  (replace-regexp-in-string "completions\\'" "chat/completions" weo/llm-suggest-endpoint))

(defun weo/llm-rank--system (project)
  "System message: PROJECT's map and README, stable so Ollama caches it."
  (let ((readme (plist-get project :readme)))
    (concat "You rank code completion candidates for this project.\n\n"
            "Project map (files and their definitions):\n" (plist-get project :map)
            (when readme (format "\n%s:\n%s\n" (car readme) (cdr readme))))))

(defun weo/llm-rank--messages (project user)
  "Chat messages for PROJECT's system prompt and USER."
  (vector (list :role "system" :content (weo/llm-rank--system project))
          (list :role "user" :content user)))

(defun weo/llm-rank--warm (project)
  "Load the rank model and cache PROJECT's system prompt."
  (weo/llm-suggest--warm (weo/llm-rank--endpoint)
                         (list :model weo/llm-rank-model :max_tokens 1
                               :messages (weo/llm-rank--messages project "ok"))))

(defun weo/llm-rank--describe (cand props)
  "CAND with its kind and annotation from completion PROPS."
  (let ((kind (when-let* ((f (plist-get props :company-kind))) (ignore-errors (funcall f cand))))
        (ann (when-let* ((f (plist-get props :annotation-function)))
               (ignore-errors (funcall f cand)))))
    (string-trim (concat (substring-no-properties cand)
                         (when kind (format " [%s]" kind))
                         " " (and (stringp ann) (string-trim ann))))))

(defun weo/llm-rank--user (project prefix cands props)
  "User message: code at point, related definitions, PREFIX and CANDS.
PROPS are the completion properties."
  (let ((related (weo/llm-suggest--related project)))
    (format "File: %s\n\nCode (cursor at <CURSOR>):\n%s<CURSOR>%s\n\n%sThe word being typed \
starts with %S.  Candidates:\n%s\n\nReply with up to %d candidates copied exactly from the list, \
the one most likely typed next first, one per line, nothing else."
            (or buffer-file-name (buffer-name))
            (buffer-substring-no-properties (save-excursion (forward-line -30) (point)) (point))
            (buffer-substring-no-properties (point) (line-end-position))
            (if related (concat "Related definitions:\n" (string-join related "\n") "\n\n") "")
            prefix
            (mapconcat (lambda (c) (weo/llm-rank--describe c props)) cands "\n")
            weo/llm-rank-count)))

(defun weo/llm-rank--content (json)
  "Message text of a chat completion JSON string, or \"\"."
  (or (ignore-errors
        (let ((reply (json-parse-string json :object-type 'plist)))
          (plist-get (plist-get (aref (plist-get reply :choices) 0) :message) :content)))
      ""))

(defun weo/llm-rank--start (key cands props)
  "Request a ranking of CANDS for field KEY.  PROPS are completion properties."
  (when (process-live-p weo/llm-rank--process)
    (delete-process weo/llm-rank--process))
  (setq weo/llm-rank--key key
        weo/llm-rank--ranking 'pending)
  (let* ((root (weo/llm-suggest--root))
         (project (and root (weo/llm-suggest--project root)))
         (shown (seq-take cands weo/llm-rank--max-candidates))
         (names (mapcar #'substring-no-properties shown)))
    (setq weo/llm-rank--process
          (plz 'post (weo/llm-rank--endpoint)
            :headers '(("Content-Type" . "application/json"))
            :body (json-serialize
                   (list :model weo/llm-rank-model :temperature 0 :max_tokens 160
                         :messages (weo/llm-rank--messages
                                    project
                                    (weo/llm-rank--user project (nth 2 key) shown props))))
            :as 'string
            :timeout weo/llm-rank-timeout
            :then (lambda (s)
                    (weo/llm-rank--finish key (weo/llm-rank--parse (weo/llm-rank--content s) names)))
            :else (lambda (_) (weo/llm-rank--finish key nil))))))

(defun weo/llm-rank--finish (key ranking)
  "Store RANKING for KEY and show the popup if KEY is still awaited."
  (when (and (equal key weo/llm-rank--key) (eq weo/llm-rank--ranking 'pending))
    (setq weo/llm-rank--ranking ranking)
    (run-at-time 0 nil #'weo/llm-rank--retrigger key)))

(defun weo/llm-rank--retrigger (key)
  "Re-run auto completion in KEY's buffer if it is still in front."
  (let ((buf (car key)))
    (when (and weo/llm-rank-suggestions-mode
               (eq buf (window-buffer))
               (not completion-in-region-mode))
      (with-current-buffer buf
        (let ((weo/llm-rank--retrigger t))
          (corfu-auto--complete-deferred))))))

;;;; Corfu glue
(defun weo/llm-rank--matches-p (beg)
  "Non-nil if the field starting at BEG is the one ranked.
Same buffer and start, and the typed text extends the ranked prefix."
  (and weo/llm-rank--key
       (eq (nth 0 weo/llm-rank--key) (current-buffer))
       (eql (nth 1 weo/llm-rank--key) beg)
       (<= beg (point))
       (string-prefix-p (nth 2 weo/llm-rank--key) (buffer-substring-no-properties beg (point)))))

(defun weo/llm-rank--gate (setup beg end table pred)
  "Call corfu's SETUP with BEG END TABLE PRED once the field is ranked.
Otherwise request a ranking and abort this auto completion."
  (let ((beg (+ 0 beg))
        (state (plist-get completion-extra-properties :corfu--state)))
    (cond
     ((and (weo/llm-rank--matches-p beg) (listp weo/llm-rank--ranking))
      (when-let* ((ranking weo/llm-rank--ranking)
                  (cell (assq 'corfu--candidates state)))
        (setcdr cell (weo/llm-rank--merge ranking (cdr cell))))
      (funcall setup beg end table pred))
     ((or weo/llm-rank--retrigger (weo/llm-rank--matches-p beg))
      (throw 'weo/llm-rank--defer nil))
     (t
      (weo/llm-rank--start (list (current-buffer) beg (buffer-substring-no-properties beg (point)))
                           (alist-get 'corfu--candidates state)
                           completion-extra-properties)
      (throw 'weo/llm-rank--defer nil)))))

(defun weo/llm-rank--deferred (orig &rest args)
  "Around `corfu-auto--complete-deferred' (ORIG with ARGS): gate the popup."
  (if (minibufferp)
      (apply orig args)
    (let ((setup (symbol-function 'corfu--setup)))
      (catch 'weo/llm-rank--defer
        (cl-letf (((symbol-function 'corfu--setup)
                   (lambda (&rest a) (apply #'weo/llm-rank--gate setup a))))
          (apply orig args))))))

(defun weo/llm-rank--sort (cands)
  "Sort CANDS as before the mode, then float the ranked ones of this field."
  (let ((sorted (funcall (or weo/llm-rank--prev-sort
                             (corfu--metadata-get 'display-sort-function)
                             corfu-sort-function
                             #'identity)
                         cands)))
    (if (and (consp weo/llm-rank--ranking)
             completion-in-region-mode
             (weo/llm-rank--matches-p (car completion-in-region--data)))
        (weo/llm-rank--merge weo/llm-rank--ranking sorted)
      sorted)))

;;;###autoload
(define-minor-mode weo/llm-rank-suggestions-mode
  "Experimental: a local model ranks the corfu auto popup.
The popup waits (at most `weo/llm-rank-timeout') for
`weo/llm-rank-model' to pick up to `weo/llm-rank-count' candidates,
using the project map shared with `weo/llm-suggest-mode'.  Picks come
first, the rest after.  Pull the model first: ollama pull MODEL."
  :global t
  :group 'weo/llm-suggest
  (if weo/llm-rank-suggestions-mode
      (progn
        (require 'corfu-auto)
        (unless (eq corfu-sort-override-function #'weo/llm-rank--sort)
          (setq weo/llm-rank--prev-sort corfu-sort-override-function
                corfu-sort-override-function #'weo/llm-rank--sort))
        (advice-add 'corfu-auto--complete-deferred :around #'weo/llm-rank--deferred)
        (weo/llm-suggest--start))
    (advice-remove 'corfu-auto--complete-deferred #'weo/llm-rank--deferred)
    (when (eq corfu-sort-override-function #'weo/llm-rank--sort)
      (setq corfu-sort-override-function weo/llm-rank--prev-sort))
    (when (process-live-p weo/llm-rank--process)
      (delete-process weo/llm-rank--process))
    (setq weo/llm-rank--key nil
          weo/llm-rank--ranking nil)
    (weo/llm-suggest--stop)))

(provide 'suggest-rank)
;;; suggest-rank.el ends here
