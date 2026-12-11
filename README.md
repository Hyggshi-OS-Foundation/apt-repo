# apt-repo

Source of the Hyggshi OS APT repository. The published repository lives on the
`gh-pages` branch: https://hyggshi-os-foundation.github.io/apt-repo/

Two channels: `stable` and `insider`. A version containing `~` or `insider`
(for example tag `v1.2.0-insider.1`) goes to Insider only; anything else goes to both.

## Publish a new app from its own repo

1. Add these Actions secrets to the app repo (or at organization level):
   `APT_REPO_TOKEN` (contents: write on this repo), `GPG_PRIVATE_KEY`, `GPG_PASSPHRASE`.
2. In the app's release workflow, make the build job upload the `.deb` files as artifacts
   (one per architecture, same name prefix), then add:

```yaml
  publish:
    needs: build-deb
    if: startsWith(github.ref, 'refs/tags/v')
    uses: Hyggshi-OS-Foundation/apt-repo/.github/workflows/publish.yml@main
    with:
      artifact-pattern: "myapp-deb-*"
    secrets: inherit
```

3. Push a tag: `v1.0.0` for stable, `v1.1.0-insider.1` for the Insider channel.

The workflow adds the packages to `pool/`, rebuilds and signs both suites with
`scripts/rebuild-index.sh` on `gh-pages`, and retries if another app pushed first.
Publishing one app never removes another.

Manual publish: clone `gh-pages`, run
`GPG_KEY_ID=<key> scripts/rebuild-index.sh --add file.deb ...`, commit `dists pool`, push.
