# APT Repository for Hyggshi OS

Two channels share one package pool:

| Channel | Contents | Use it when |
|---------|----------|-------------|
| `stable` | Newest release of each package, no pre-releases | You want stability (default) |
| `insider` | Newest build of each package, pre-releases included | You want to test new builds |

## Install

```bash
bash <(curl -fsSL https://hyggshi-os-foundation.github.io/apt-repo/install.sh)           # asks which channel
bash <(curl -fsSL https://hyggshi-os-foundation.github.io/apt-repo/install.sh) stable
bash <(curl -fsSL https://hyggshi-os-foundation.github.io/apt-repo/install.sh) insider
```

Run the script again with the other channel name to switch.

## Publishing

A version counts as a pre-release (Insider only) when it contains `~` or the word `insider`,
for example `3.5.7~Insider.10` or a tag `v4.1.0-insider.1` (built as `4.1.0-insider.1-1`).
Anything else goes to both channels.

`scripts/rebuild-index.sh` rebuilds both suites from `pool/`:

```bash
scripts/rebuild-index.sh --add path/to/new.deb          # needs GPG_KEY_ID; gpg asks for the passphrase
scripts/rebuild-index.sh --no-sign                       # CI signs in a later step
```
