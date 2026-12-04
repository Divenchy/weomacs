---
name: validate-config
description: Validate weomacs Emacs config changes before deploying — paren/read check of .el files, check that every .el file is wired into emacs.nix home.file, and a full sandboxed batch load of init.el using the Nix-provided packages. Use after any edit to .el files or emacs.nix, or when the user asks whether the config is broken.
---

# Validate the config

Run from the repo root:

```sh
.claude/skills/validate-config/check.sh              # everything
.claude/skills/validate-config/check.sh lsp/lsp.el   # syntax-check one file, then full load
.claude/skills/validate-config/check.sh --no-load    # syntax + wiring only (fast)
```

What it does:

1. **Syntax**: `check-parens` and a full `read` of each file in `emacs -Q --batch`.
2. **Wiring**: warns for every tracked `.el` file missing a `".emacs.d/<path>"` entry in `emacs.nix`.
3. **Full load**: builds a throwaway `$HOME` whose `.emacs.d` symlinks to the repo's files (same layout
   as `home.file`), calls `package-activate-all`, and loads `init.el`. Prints `LOAD OK` or the error.
   `Error (use-package): ...` warnings also count as failures.

The full load only sees packages already in the *currently deployed* Emacs. If you just added a package
to `emacs.nix`, the load will report it missing until the user rebuilds — say so instead of treating it
as a bug in the elisp.

## Interpreting results

- `Cannot load <pkg>` → package missing from `extraPackages` in `emacs.nix` (or not yet rebuilt).
- `void-function X` at top level → called before the package providing it was loaded; move it into
  `use-package ... :config` or add the right `require`.
- `Cannot open load file ... ~/.emacs.d/...` → a `load-file` target with no matching file.
- Byte-compiler "might not be defined at runtime" warnings are noise in this config; don't chase them.

After validating, for pure elisp changes you can also apply them to the running Emacs:
`emacsclient --eval '(load-file "/home/weo/weomacs/<file>.el")'`. Mention that this is a live,
non-persistent change.
