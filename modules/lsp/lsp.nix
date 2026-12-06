{inputs, ...}: {
  flake.modules.homeManager.weomacs = {lib, pkgs, ...}: {
    programs.emacs = {
      # lsp-mode bakes plist-vs-hash-table accessors into its byte-code at compile time (see
      # early-init.el).
      overrides = self: super:
        lib.genAttrs ["lsp-mode" "lsp-ui" "lsp-treemacs" "dap-mode"] (name:
          super.${name}.overrideAttrs (old: {
            env = (old.env or {}) // {LSP_USE_PLISTS = "true";};
          }))
        # pinned source (flake input `corfu`): corfu-row.el depends on corfu internals
        // {corfu = super.corfu.overrideAttrs {src = inputs.corfu;};};

      extraPackages = epkgs: with epkgs; [
        lsp-mode
        lsp-ui
        lsp-treemacs
        dap-mode
        yasnippet
        apheleia
        flycheck
        corfu
        corfu-prescient
        nerd-icons-corfu
        cape
        yasnippet-capf
        minuet
        compat
        kind-icon
      ];
    };

    # local model server for lsp/suggest.el; binary-cached on cache.nixos-cuda.org, not cache.nixos.org
    # universal-ctags builds the project map for lsp/suggest.el
    home.packages = [pkgs.ollama-cuda pkgs.universal-ctags];

    home.file = {
      ".emacs.d/lsp/lsp.el".source = ../../emacs_elisp/lsp/lsp.el;
      ".emacs.d/lsp/debugging.el".source = ../../emacs_elisp/lsp/debugging.el;
      ".emacs.d/lsp/TestExplorer.el".source = ../../emacs_elisp/lsp/TestExplorer.el;
      ".emacs.d/lsp/refactorer.el".source = ../../emacs_elisp/lsp/refactorer.el;
      ".emacs.d/lsp/corfu-row.el".source = ../../emacs_elisp/lsp/corfu-row.el;
      ".emacs.d/lsp/suggest.el".source = ../../emacs_elisp/lsp/suggest.el;
      ".emacs.d/lsp/suggest-rank.el".source = ../../emacs_elisp/lsp/suggest-rank.el;
    };
  };
}
