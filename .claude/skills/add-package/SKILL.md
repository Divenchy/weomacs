---
name: add-package
description: Add or remove an Emacs package in weomacs. Packages are installed via Nix (emacs.nix extraPackages or a trivialBuild derivation), then configured with use-package in the right .el file. Use whenever the user wants to install, try, configure, or remove an Emacs package.
---

# Add an Emacs package

1. **Find the Nix attribute.** Check it exists in `emacsPackages` (names usually match MELPA/ELPA):
   ```sh
   nix eval --raw nixpkgs#emacsPackages.<name>.pname
   ```
   If that fails, try `nix search nixpkgs emacsPackages.<name>`. Not packaged at all → step 2b.

2. **Install it** in `emacs.nix`:
   - a. Add it to `extraPackages` under the matching comment group (`# Langs`, `# Dev`,
     `# Extendability`, `# Note Taking`, `# Presentation`, `# Theming`). Don't add duplicates.
   - b. Not in nixpkgs: add a `trivialBuild` in the `let` block (copy the `claude-code-ide` pattern),
     pin `rev` to a commit, list deps in `packageRequires`, and append the binding to the
     `++ [ ... ]` list. Use `hash = "";`, ask the user to build, then paste in the hash from the error.
   - If it needs an external binary (language server, CLI tool), add that to `home.packages`.
   - If it needs a tree-sitter grammar, use the `add-language` skill.

3. **Configure it** with `use-package` (never `:ensure`) in the file that fits:
   | Kind | File |
   |---|---|
   | Core editor behaviour, fonts, UI toggles | `basic_settings.el` |
   | Global keybindings, navigation | `remaps.el` |
   | Completion, LSP, tree-sitter, snippets | `lsp/lsp.el` |
   | Language-specific | `lsp/langs/<lang>.el` |
   | Git, projects, terminals, Claude | `workflows.el` |
   | Modeline, which-key, cosmetic QoL | `qol.el` |
   | Themes | `themes.el` |
   | Org | `org.el` |
   Prefer `:custom` over `setq` in `:config`, `:hook` over `add-hook`, `:bind` over `global-set-key`.
   Defer with `:commands`/`:hook`/`:mode` when it doesn't need to load at startup.

4. **Keys**: if you bind anything, follow the `add-keybinding` skill's conflict check.

5. **Validate** with the `validate-config` skill. A freshly added package shows as `Cannot load` until
   the user rebuilds — that's expected; everything else must pass.

6. Tell the user to rebuild (see `deploy-config`).

## Removing a package

Remove it from `extraPackages` *and* delete its `use-package` form and every key bound to its commands
(`grep -rn '<pkg>-' --include='*.el' .`). A leftover `use-package` breaks startup.
