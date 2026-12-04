---
name: deploy-config
description: Deploy weomacs changes to the system — test uncommitted changes via --override-input, or push and bump the weomacs-flake input in ~/nixweo and rebuild NixOS. Use when the user says deploy, rebuild, apply, or switch.
disable-model-invocation: true
---

# Deploy weomacs

The config only reaches `~/.emacs.d` through a NixOS rebuild of `~/nixweo`, which pins this repo as
the `weomacs-flake` input. Rebuilding needs `sudo`, so give the user the command to run with `! <cmd>`
rather than running it yourself unless they've said to.

First run `.claude/skills/validate-config/check.sh` and stop if it fails (other than a just-added
package showing as missing).

Pick the host: `nixweo` (desktop) or `nixweosl` (laptop) — `hostname` tells you which machine this is.

## Option A: try uncommitted changes

```sh
cd ~/nixweo && sudo nixos-rebuild switch --flake path:.#<host> --override-input weomacs-flake path:/home/weo/weomacs
```

Doesn't touch `~/nixweo/flake.lock`. Untracked new files in this repo *are* visible with `path:`.

## Option B: publish

1. Commit here (only if the user asked) and `git push`.
2. ```sh
   cd ~/nixweo && nix flake update weomacs-flake && sudo nixos-rebuild switch --flake path:.#<host>
   ```
3. Commit `~/nixweo/flake.lock` (ask first — it's a separate repo).

If `flake.lock` ends up root-owned: `sudo chown $USER ~/nixweo/flake.lock`.

## After switching

Restart Emacs (or `emacsclient --eval '(load-file "~/.emacs.d/init.el")'` for elisp-only changes;
new packages need a restart). Check `*Messages*` and `*Warnings*` for startup errors.
A Nix hash mismatch in a `trivialBuild`/`fetchFromGitHub` means: copy the `got:` hash into `emacs.nix`.
