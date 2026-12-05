{
  description = "Emacs Configuration For A Weo";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    home-manager.url = "github:nix-community/home-manager";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";
    flake-parts.url = "github:hercules-ci/flake-parts";
    flake-parts.inputs.nixpkgs-lib.follows = "nixpkgs";
    import-tree.url = "github:vic/import-tree";
    # corfu-row.el uses corfu internals; nixweo's tack pin `corfu` overrides this via follows
    corfu.url = "github:minad/corfu/9c2bf9add6c182ae524eb378d0d0f45ecc805eef";
    corfu.flake = false;
  };

  outputs = inputs: inputs.flake-parts.lib.mkFlake {inherit inputs;} (inputs.import-tree ./modules);
}
