#!/usr/bin/env bash
# Validate the weomacs config without deploying it.
#   check.sh            -> paren/read check + full batch load of init.el
#   check.sh FILE...    -> paren/read check of just those files, then full load
#   check.sh --no-load  -> skip the full load (syntax only)
set -uo pipefail

repo="$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
cd "$repo"

load=1
files=()
for a in "$@"; do
  case "$a" in
    --no-load) load=0 ;;
    *) files+=("$a") ;;
  esac
done
[ ${#files[@]} -eq 0 ] && mapfile -t files < <(git ls-files '*.el' | grep -v '#')

fail=0

echo "== Syntax check (${#files[@]} files)"
for f in "${files[@]}"; do
  out=$(emacs --batch -Q --eval "
(with-temp-buffer
  (insert-file-contents \"$f\")
  (emacs-lisp-mode)
  (condition-case err
      (progn
        (check-parens)
        (goto-char (point-min))
        (while (progn (forward-comment (buffer-size)) (not (eobp)))
          (read (current-buffer))))
    (error (message \"%s: %S (line %d)\" \"$f\" err (line-number-at-pos))
           (kill-emacs 1))))" 2>&1)
  if [ $? -ne 0 ]; then echo "FAIL $out"; fail=1; fi
done
[ $fail -eq 0 ] && echo "ok"

echo "== Deployment wiring (every tracked .el under ~/.emacs.d must be in emacs.nix home.file)"
for f in $(git ls-files '*.el' | grep -v '#'); do
  if ! grep -q "\".emacs.d/$f\"" emacs.nix; then
    echo "WARN $f is not symlinked by emacs.nix home.file"
  fi
done

if [ $load -eq 1 ]; then
  echo "== Full batch load of init.el (sandboxed HOME mirroring home.file)"
  sandbox="$(mktemp -d "${TMPDIR:-/tmp}/weomacs-check.XXXXXX")"
  trap 'rm -rf "$sandbox"' EXIT
  mkdir -p "$sandbox/.emacs.d"
  for f in $(git ls-files '*.el' | grep -v '#'); do
    mkdir -p "$sandbox/.emacs.d/$(dirname "$f")"
    ln -s "$repo/$f" "$sandbox/.emacs.d/$f"
  done
  [ -d "$HOME/.emacs.d/tree-sitter" ] && ln -s "$HOME/.emacs.d/tree-sitter" "$sandbox/.emacs.d/tree-sitter"
  out=$(HOME="$sandbox" XDG_RUNTIME_DIR="$sandbox" timeout 120 emacs --batch --eval "
(progn
  (package-activate-all)
  (condition-case err
      (load \"$sandbox/.emacs.d/init.el\" nil t)
    (error (message \"LOAD ERROR: %S\" err) (kill-emacs 1)))
  (message \"LOAD OK\"))" 2>&1)
  status=$?
  echo "$out" | grep -E 'LOAD (OK|ERROR)|^Error|Symbol.s (value|function)|Cannot open load file|void-' | sort -u
  [ $status -ne 0 ] && fail=1
  # use-package swallows load errors into warnings; treat them as failures
  echo "$out" | grep -q '^Error (' && fail=1
fi

exit $fail
