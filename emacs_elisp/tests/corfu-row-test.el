;;; corfu-row-test.el --- Tests for corfu-row.el -*- lexical-binding: t -*-

(require 'ert)
(require 'corfu-row)

(defmacro corfu-row-test--with (cands index &rest body)
  "Run BODY with corfu state holding CANDS and selection INDEX."
  (declare (indent 2))
  `(let* ((corfu--candidates ,cands)
          (corfu--total (length corfu--candidates))
          (corfu--index ,index)
          (corfu--preselect 0)
          (corfu--scroll 0)
          (corfu--hilit #'identity)
          (corfu--metadata nil)
          (corfu-margin-formatters nil)
          (corfu-count 5))
     ,@body))

(defconst corfu-row-test--seven '("socrates" "soap" "socket" "soaked" "sole" "sock" "soy"))

(ert-deftest corfu-row-line-arrows ()
  (corfu-row-test--with (list "a" "b") 0
    (should (equal (substring-no-properties (corfu-row--line)) "1a  2b")))
  (corfu-row-test--with corfu-row-test--seven 0
    (should (equal (substring-no-properties (corfu-row--line))
                   "1socrates  2soap  3socket  4soaked  5sole >")))
  (corfu-row-test--with corfu-row-test--seven 6
    (should (equal (substring-no-properties (corfu-row--line)) "< 1sock  2soy"))))

(ert-deftest corfu-row-paging ()
  (corfu-row-test--with corfu-row-test--seven 2
    (corfu-row-next-page)
    (should (= corfu--index 5))
    (corfu-row-next-page)               ; no further page
    (should (= corfu--index 5))
    (corfu-row-previous-page)
    (should (= corfu--index 0))
    (corfu-row-previous-page)
    (should (= corfu--index 0))))

(ert-deftest corfu-row-insert-nth ()
  (let (inserted)
    (cl-letf (((symbol-function 'corfu-insert)
               (lambda () (setq inserted (nth corfu--index corfu--candidates)))))
      (corfu-row-test--with corfu-row-test--seven 0
        (let ((last-command-event ?3)) (corfu-row-insert-nth))
        (should (equal inserted "socket")))
      (corfu-row-test--with corfu-row-test--seven 6
        (let ((last-command-event ?2)) (corfu-row-insert-nth))
        (should (equal inserted "soy"))
        ;; no 3rd candidate on the last page: the digit is typed instead
        (setq inserted nil)
        (with-temp-buffer
          (let ((last-command-event ?3)) (corfu-row-insert-nth))
          (should (equal (buffer-string) "3")))
        (should-not inserted)))))

;;; corfu-row-test.el ends here
