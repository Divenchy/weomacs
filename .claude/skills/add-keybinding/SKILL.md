---
name: add-keybinding
description: Add, change, or audit Emacs keybindings in weomacs, with a conflict check against both the repo and the running Emacs. Use when the user wants to bind or remap a key, asks what a key does, or asks for free keys.
---

# Add a keybinding

## 1. Check for conflicts — repo and live session

```sh
grep -rnF '"C-c x' --include='*.el' .                      # repo (also try the key without a trailing space)
emacsclient --eval '(lookup-key global-map (kbd "C-c x"))'  # global binding in the running Emacs
emacsclient --eval '(with-current-buffer (car (buffer-list)) (key-binding (kbd "C-c x")))'
```

`lookup-key` returning a number means the key is a prefix of a longer bound sequence. To see a whole
prefix map: `emacsclient --eval '(lookup-key global-map (kbd "C-c t"))'`.

If the key is taken, tell the user what it currently does and suggest a free alternative rather than
silently overriding it. Overriding a built-in default is fine if the user asks for it — say which
command they lose.

## 2. Choose the place

- Bound to a package's command → that package's `use-package` `:bind` (or `:bind (:map <mode>-map ...)`).
- General global keys, navigation, window/buffer movement → `remaps.el`, grouped under the matching
  `;; Section ;;` comment.
- Language-specific → the prefix keymap in `lsp/langs/<lang>.el`.
- A group of related commands → a prefix keymap (`define-prefix-command` + `define-key`, like
  `theme-prefix` in `themes.el`), and consider `repeat-mode` (enabled globally) via a `repeat-map` for
  commands you press repeatedly.

## 3. Conventions

- Always `kbd` strings: `(global-set-key (kbd "C-c x") #'command)`, sharp-quoted functions.
- `C-c <letter>` is the user's space; `C-c C-<x>` belongs to major modes — don't bind it globally.
- Terminal note: `C-~`, `C-,`, `C-S-s` etc. only work in GUI frames; that's fine (GUI is the main use).
- `<f9>` style function keys must be lowercase in `kbd` (`(kbd "<F9>")` is wrong and silently never
  fires).

## 4. Apply

Validate with `validate-config`, then optionally apply live:
`emacsclient --eval '(global-set-key (kbd "C-c x") (function command))'` and tell the user it's
temporary until they rebuild.
