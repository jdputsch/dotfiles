dotfiles
========

Your dotfiles are how you personalize your system. These are mine.

Note of caution for those that use, or try to use, these dotfiles: I use zsh,
followed by bash if zsh is not installed, as my shell. On systems where my shell is not
zsh, these dotfiles put me back to zsh when it is available.

install
=======

Run this:

```sh
git clone --recurse-submodules git@github.com:jdputsch/dotfiles.git
cd ~/.dotfiles
make
```

This will symlink the appropriate files in `.dotfiles` to your home directory.
Everything is configured and tweaked within `~/.dotfiles`.

The main file you'll want to change right off the bat is `zsh/zshrc
which sets up a few paths that'll be different on your particular machine.

encrypted secret environment variables
======================================

Sensitive environment variables (API tokens, passwords) live in this repo
encrypted with [SOPS](https://github.com/getsops/sops) and
[age](https://github.com/FiloSottile/age), and are decrypted and exported at
shell startup by `config/profile.d/15-env-secret.sh`.

Threat model: the payload, `config/secrets/env-secret.sops.sh`, is encrypted at
rest and safe to commit and push. The plaintext exists only in the memory of
the shell that decrypted it: it is never written to disk and there is no
cache. Anything with access to a machine's age private key can read the
secrets, and every shell you start (and its children) can see the variables.

Everything degrades to a silent no-op: if sops, age, the key file, or the
encrypted file is missing, or decryption fails, the shell starts normally with
nothing set. Only `~/ENV_DEBUG` (below) says why.

new machine
-----------

```sh
# install sops and age (brew install sops age, or put the binaries in ~/bin or ~/.local/bin)
make secrets-keygen    # writes ~/.config/sops/age/keys.txt, prints the PUBLIC key
```

Send the public key to a machine that can already decrypt. There, add it to
`.sops.yaml` with a comment naming the site/platform, run `make secrets-rekey`,
and commit. Pull on the new machine and open a new shell. The very first
machine does the same on its own: replace the `REPLACE ME` recipient in
`.sops.yaml` with its public key, then `make secrets-edit` creates the
encrypted file from `config/secrets/env-secret.sops.sh.example`.

Private keys never go in the repo. To remove a machine, delete its recipient,
rekey, and rotate the secrets, since that machine could already read them.

day to day
----------

```sh
make secrets-edit      # opens the decrypted file in $EDITOR, re-encrypts on save
```

The file holds only `export NAME="value"` lines in POSIX sh syntax. It is
syntax-checked before it is eval'd, so a typo means nothing is set, rather than
half of it.

debugging
---------

```sh
make secrets-check     # sops/age resolution, key file, payload, decrypt test
touch ~/ENV_DEBUG      # then open a new shell and read ~/ENV_DEBUG
```

`secrets-check` exits non-zero when the setup is broken and shows whether each
tool came from `PATH` or from the fallback directories (`~/bin`,
`~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`). The loader runs as
`15-` because it must run after `10-path.sh`; do not renumber it. If a secret
ever has to influence `PATH`, add a `~/.paths.d` entry instead of moving the
loader earlier.

Note that on macOS `10-path.sh` does not add `~/.local/bin` to `PATH`; the
loader finds tools there through its fallback probe, but an interactive `sops`
will not be on `PATH` until that is added (for example with a `~/.paths.d`
entry).
