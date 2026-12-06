;;; suggest-test.el --- Tests for suggest.el and suggest-rank.el -*- lexical-binding: t -*-

(require 'ert)
(load (expand-file-name "../lsp/suggest.el" (file-name-directory (or load-file-name buffer-file-name))))
(load (expand-file-name "../lsp/suggest-rank.el" (file-name-directory (or load-file-name buffer-file-name))))

(defconst suggest-test--ctags
  '("{\"_type\": \"ptag\", \"name\": \"JSON_OUTPUT_VERSION\"}"
    "{\"_type\": \"tag\", \"name\": \"f\", \"path\": \"b.el\", \"pattern\": \"/^(defun f (x)$/\", \"kind\": \"function\"}"
    "{\"_type\": \"tag\", \"name\": \"g\", \"path\": \"b.el\", \"pattern\": \"/^(defun g (a\\\\/b)$/\", \"kind\": \"function\"}"
    "{\"_type\": \"tag\", \"name\": \"f\", \"path\": \"a.zig\", \"pattern\": \"/^pub fn f() void {$/\", \"kind\": \"function\"}"
    "not json")
  "ctags JSON output: a ptag, three tags (one with an escaped slash), junk.")

(ert-deftest suggest-test-parse-tags ()
  (pcase-let ((`(,tags . ,index) (weo/llm-suggest--parse-tags suggest-test--ctags)))
    (should (equal (gethash "b.el" tags) '("(defun f (x)" "(defun g (a/b)")))
    (should (equal (gethash "a.zig" tags) '("pub fn f() void {")))
    (should (equal (sort (mapcar #'car (gethash "f" index)) #'string<) '("a.zig" "b.el")))
    (should-not (gethash "JSON_OUTPUT_VERSION" index))))

(ert-deftest suggest-test-render-map ()
  (let ((tags (car (weo/llm-suggest--parse-tags suggest-test--ctags))))
    (should (equal (weo/llm-suggest--render-map '("c.txt" "b.el" "a.zig") tags 1000)
                   (cons "a.zig\n  pub fn f() void {\nb.el\n  (defun f (x)\n  (defun g (a/b)\nc.txt\n"
                         nil)))
    (should (equal (weo/llm-suggest--render-map '("b.el" "a.zig") tags 30)
                   (cons "a.zig\n  pub fn f() void {\n" t)))))

(ert-deftest suggest-test-lookup ()
  (let ((index (cdr (weo/llm-suggest--parse-tags suggest-test--ctags))))
    (should (equal (weo/llm-suggest--lookup index '("f" "g" "nope") "b.el")
                   '("a.zig: pub fn f() void {")))))

(ert-deftest suggest-test-block-p ()
  (should (weo/llm-suggest--block-p "if (x) {"))
  (should (weo/llm-suggest--block-p "foo(a, "))
  (should (weo/llm-suggest--block-p "def f():  "))
  (should-not (weo/llm-suggest--block-p "x = 1"))
  (should-not (weo/llm-suggest--block-p "f(a)")))

(ert-deftest suggest-test-rank-parse ()
  (should (equal (weo/llm-rank--parse "1. `bar`\n- foo  [function] (x)\nnope\nbar\n"
                                      '("foo" "bar" "baz"))
                 '("bar" "foo")))
  (let ((weo/llm-rank-count 2))
    (should (equal (weo/llm-rank--parse "baz\nbar\nfoo" '("foo" "bar" "baz")) '("baz" "bar")))))

(ert-deftest suggest-test-rank-merge ()
  (let* ((a (propertize "a" 'item 1))
         (b (propertize "b" 'item 2))
         (c (propertize "c" 'item 3))
         (merged (weo/llm-rank--merge '("c" "x" "a") (list a b c))))
    (should (equal merged '("c" "a" "b")))
    (should (eq (car merged) c))
    (should (eq (nth 2 merged) b))))

;;; suggest-test.el ends here
