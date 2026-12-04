---
name: add-language
description: Add (or fix) support for a programming language in weomacs — major mode, tree-sitter grammar, language server, lsp-mode hook, and a lsp/langs/<lang>.el file with build/run/test commands. Use when the user wants Emacs support for a new language or asks why highlighting/LSP isn't working for one.
---

# Add a language

Look at `lsp/langs/zig.el` and `lsp/langs/c.el` as the reference shape before writing anything.

## 1. Major mode (emacs.nix `extraPackages`, `# Langs` group)

Prefer a `*-ts-mode` when one exists in Emacs core or nixpkgs. Check core first:
`emacsclient --eval '(fboundp (quote <lang>-ts-mode))'`. Otherwise add the package (see `add-package`).

## 2. Tree-sitter grammar (emacs.nix `home.file`)

If nixpkgs has it (`nix eval --raw nixpkgs#tree-sitter-grammars.tree-sitter-<lang>.name`):
```nix
".emacs.d/tree-sitter/libtree-sitter-<lang>.so".source = "${pkgs.tree-sitter-grammars.tree-sitter-<lang>}/parser";
```
Otherwise build it in the `let` block with `pkgs.tree-sitter.buildGrammar` (see `tree-sitter-odin`) and
pin `rev` to a commit rather than `master`. Also add the source to `treesit-language-source-alist` in
`lsp/lsp.el` for manual fallback.

If a non-ts mode is also installed, add `(<lang>-mode . <lang>-ts-mode)` to the
`major-mode-remap-alist` list in `lsp/lsp.el`.

## 3. Language server (emacs.nix `home.packages`)

Add the server binary. Then in `lsp/lsp.el`:
- add `(<lang>-ts-mode . lsp-deferred)` to the `use-package lsp-mode` `:hook` list;
- add `(<lang>-ts-mode . "<lsp-language-id>")` to the `lsp-language-id-configuration` list if
  lsp-mode doesn't already know the mode;
- only if lsp-mode has no built-in client (check `M-x lsp-describe-session` / the lsp-mode docs), register
  one with `lsp-register-client` inside `with-eval-after-load 'lsp-mode`, guarded by `executable-find`,
  like the csharp-ls block.

Some languages deliberately have no LSP (odin, see git history). Ask before adding one if the user hasn't.

## 4. `lsp/langs/<lang>.el`

```elisp
;;; <lang>.el --- <Lang> language utilities -*- lexical-binding: t -*-
```
Include what's useful for the language: `use-package` for the mode with `:mode`, a
`weo/<lang>-project-root` using `locate-dominating-file` on the project marker, `weo/<lang>-build`/
`-run`/`-test` commands that `let`-bind `default-directory` to the root and call `compile`, and a prefix
keymap bound in the mode's map. Don't over-build — mirror what exists for similar languages.

Then wire it up in **both** places:
- `lsp/lsp.el`: `(load-file "~/.emacs.d/lsp/langs/<lang>.el")` at the bottom with the others.
- `emacs.nix` `home.file`: `".emacs.d/lsp/langs/<lang>.el".source = ./lsp/langs/<lang>.el;`

## 5. Validate and deploy

Run the `validate-config` skill, then point the user at `deploy-config`. After rebuild, verify in a
real file: `M-x treesit-explore-mode` for the grammar and `M-x lsp-describe-session` for the server.
