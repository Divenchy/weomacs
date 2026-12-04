# weomacs

Personal Emacs 31 configuration, packaged as a Nix flake that exports a home-manager module
(`homeManagerModules.default` → `emacs.nix`). Consumed by `~/nixweo` as the `weomacs-flake` input
(`github:Divenchy/weomacs`).

## How the config is built and deployed

- **Packages come from Nix, not package.el.** Every package is listed in `programs.emacs.extraPackages`
  in `emacs.nix`. `use-package` forms never use `:ensure`; a `use-package` for a package missing from
  `emacs.nix` fails at startup with `Error (use-package): Cannot load <pkg>`.
- **Lisp files are symlinked, not copied.** Each `.el` file is mapped into `~/.emacs.d/` by an explicit
  `home.file` entry in `emacs.nix`, keeping the same relative path. A new `.el` file needs a
  `home.file` entry *and* a `load-file` call, or it silently never loads.
- **Load order** is `init.el` → `basic_settings.el`, `remaps.el`, `eshell.el`, `visible-mark.el`,
  `themes.el`, `lsp/lsp.el` (which loads `lsp/debugging.el` and `lsp/langs/*.el`), `org.el`, `qol.el`,
  `workflows.el`. All loads use absolute `~/.emacs.d/...` paths.
- **Tree-sitter grammars** are symlinked from `pkgs.tree-sitter-grammars` into
  `~/.emacs.d/tree-sitter/libtree-sitter-<lang>.so` via `home.file`. Custom grammars are built with
  `pkgs.tree-sitter.buildGrammar` in the `let` block. `treesit-language-source-alist` in `lsp/lsp.el` is
  only a manual fallback.
- **Language servers** are installed through `home.packages` in `emacs.nix`, not inside Emacs.
- Check whether a package/option exists in nixpkgs or home-manager with the `nixos` MCP server
  (`.mcp.json`, runs `mcp-nixos`) before adding it.
- **Packages not in nixpkgs** are built in the `let` block with `trivialBuild` (see `ats2-mode`,
  `claude-code-ide`, `odin-ts-mode`). Hashes: set `hash = lib.fakeHash`/empty, build, copy the real
  hash from the error.

`~/.emacs.d/*.el` are read-only Nix store symlinks. Never edit them; edit this repo.

## Workflow

1. Edit files in this repo.
2. Validate: `.claude/skills/validate-config/check.sh` (syntax check, home.file wiring check, and a
   full batch load of `init.el` in a sandboxed `$HOME`). It exits non-zero on any load error.
3. Try pure-elisp changes live without rebuilding: `emacsclient --eval '(load-file "/home/weo/weomacs/<file>.el")'`.
4. Deploy (user-driven, needs sudo; see the `deploy-config` skill):
   - Test uncommitted: `cd ~/nixweo && sudo nixos-rebuild switch --flake path:.#nixweo --override-input weomacs-flake path:/home/weo/weomacs`
   - Real: commit + push here, then `cd ~/nixweo && nix flake update weomacs-flake && sudo nixos-rebuild switch --flake path:.#nixweo`, and commit `flake.lock` there.

Hosts: `nixweo` (desktop) and `nixweosl` (laptop) both import this module.

## Conventions

- Every file starts with `;;; name.el --- Description -*- lexical-binding: t -*-`.
- Personal functions/commands use the `weo/` prefix (older code has `my/` and unprefixed names; don't
  rename those unprompted).
- Prefer `use-package` with `:custom`, `:bind`, `:hook`, `:init`/`:config`. Global keys outside
  packages use `global-set-key` with `kbd`.
- Section headers inside files: `;;;;` for major sections in `lsp/`, `;; Name ;;` elsewhere — match the
  file you're in.
- Per-language setup lives in `lsp/langs/<lang>.el`: mode setup, project-root finder, build/run/test
  commands via `compile`, and a prefix keymap. LSP hooks and `lsp-language-id-configuration` entries
  live centrally in `lsp/lsp.el`.
- Completion stack: vertico + orderless + marginalia + consult + embark (minibuffer); corfu + cape +
  prescient (in-buffer). LSP is `lsp-mode` with `lsp-completion-provider :none` (corfu does UI).
- Terminal is `ghostel` (vterm was removed). Claude integration is `claude-code-ide` with the ghostel
  backend.
- Keep `fill-column` at 110.
- When making changes, minimize unnecessary comments outside of function descriptions. Keep descriptions concise.

## Keybindings

Before binding a key, check both the repo and the live session:

```sh
grep -rn '"C-c x' --include='*.el' .
emacsclient --eval '(lookup-key global-map (kbd "C-c x"))'
```

`C-c <letter>` is reserved for the user and heavily used here (`C-c t` themes, `C-c p` projectile,
`C-c l` lsp, `C-c a` cape, `M-n` navigator, `C-c w` layouts, `C-c v` ghostel). Mode-local
keys go in the mode's map, not `global-map`.

## Known quirks

- Don't set `programs.emacs.extraConfig`: `init.el` is already symlinked, so the config would run twice.
- No Emacs daemon: the editor starts its own server (`basic_settings.el`), so `emacsclient` reaches the
  Emacs you're using. Check with `emacsclient --eval '(locate-library "consult")'`: `nil` means a stray
  plain-`emacs` server owns the socket.
