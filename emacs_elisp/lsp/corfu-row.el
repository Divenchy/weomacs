;;; corfu-row.el --- One-line, numbered, paged Corfu popup -*- lexical-binding: t -*-

;; Shows `corfu-count' candidates per page on one line: "< 1foo  2bar  3baz >".
;; "<" / ">" appear only when an earlier / later page exists.  Typing a digit
;; inserts the candidate with that number; M-N / M-P switch pages.

(require 'cl-lib)
(require 'corfu)

(defun corfu-row--page-start ()
  "Index of the first candidate on the page holding the selection."
  (* corfu-count (/ (max 0 corfu--index) corfu-count)))

(defun corfu-row--line ()
  "Return the popup line for the current page."
  (setq corfu--scroll (corfu-row--page-start))
  (let* ((cands (cl-loop repeat corfu-count
                         for c in (nthcdr corfu--scroll corfu--candidates)
                         ;; bug#77754: highlight the unquoted string, as corfu does
                         collect (funcall corfu--hilit
                                          (substring (or (get-text-property
                                                          0 'completion--unquoted c)
                                                         c)))))
         (items (cl-loop for (cand prefix _suffix) in (cdr (corfu--affixate cands))
                         for i from 0
                         collect
                         (let ((s (concat (propertize (number-to-string (1+ i))
                                                      'face 'corfu-annotations
                                                      'display '((raise 0.3) (height 0.7)))
                                          prefix cand)))
                           (when (= (+ corfu--scroll i) corfu--index)
                             (add-face-text-property 0 (length s) 'corfu-current
                                                     'append s))
                           s))))
    (concat (if (> corfu--scroll 0) "< " "")
            (string-join items "  ")
            (if (< (+ corfu--scroll corfu-count) corfu--total) " >" ""))))

(defun corfu-row--candidates-popup (pos)
  "Show the current page of candidates on one line at POS."
  (let* ((line (corfu-row--line))
         ;; pixel width: kind-icon SVGs and the small digit labels don't match `string-width'
         (cols (with-current-buffer (corfu--make-buffer " *corfu*")
                 (ceiling (string-pixel-width line (current-buffer)) (default-font-width))))
         (width (min cols (- (frame-width) 4))))
    ;; shortcut: a page wider than the frame is cut off (">" included);
    ;; shorten candidates if that shows up in practice.
    (corfu--popup-show pos 0 width
                       (list (if (> cols width) (truncate-string-to-width line width) line)))))

(defun corfu-row--turn-page (dir)
  "Select the first candidate DIR pages away, if that page exists."
  (let ((i (+ (corfu-row--page-start) (* dir corfu-count))))
    (when (<= 0 i (1- corfu--total))
      (corfu--goto i))))

(defun corfu-row-next-page ()
  "Select the first candidate of the next page, if there is one."
  (interactive)
  (corfu-row--turn-page 1))

(defun corfu-row-previous-page ()
  "Select the first candidate of the previous page, if there is one."
  (interactive)
  (corfu-row--turn-page -1))

(defun corfu-row-insert-nth ()
  "Insert the candidate on the current page numbered by the typed digit.
Insert the digit itself when no candidate has that number."
  (interactive)
  (let* ((n (- last-command-event ?0))
         (index (+ (corfu-row--page-start) n -1)))
    (if (and (<= 1 n corfu-count) (< index corfu--total))
        (progn (corfu--goto index)
               (corfu-insert))
      (self-insert-command 1 last-command-event))))

(advice-add 'corfu--candidates-popup :override #'corfu-row--candidates-popup)
(dotimes (i 9)
  (keymap-set corfu-map (number-to-string (1+ i)) #'corfu-row-insert-nth))
(keymap-set corfu-map "M-N" #'corfu-row-next-page)
(keymap-set corfu-map "M-P" #'corfu-row-previous-page)

(provide 'corfu-row)
;;; corfu-row.el ends here
