# Signed opkg feed (GitHub Pages)

Every version tag is published as a signed [opkg][] repository on GitHub
Pages, so users can install/upgrade without building anything locally:

```
https://christiankuehnel.github.io/luci-app-lte-stick/
```

The release workflow (`.github/workflows/release.yml`) runs the full test
pipeline first (SDK build + container install test), then publishes the
`.ipk`, the feed index (`Packages`, `Packages.gz`), its signature
(`Packages.sig`) and the public key (`release.key`).

[opkg]: https://openwrt.org/docs/guide-user/additional-software/opkg

## User installation (on the router)

```sh
# 1. trust the feed signing key (one time)
wget -O /tmp/lte-stick.key \
    https://christiankuehnel.github.io/luci-app-lte-stick/release.key
opkg-key add /tmp/lte-stick.key

# 2. add the feed
echo 'src/gz lte-stick https://christiankuehnel.github.io/luci-app-lte-stick' \
    >> /etc/opkg/customfeeds.conf

# 3. install (and later: opkg update && opkg upgrade luci-app-lte-stick)
opkg update
opkg install luci-app-lte-stick
```

Notes:

- The package is `Architecture: all` (pure Lua/shell), so the feed works on
  any OpenWrt/GL.iNet device that has `opkg` — including 21.02-based
  firmware like the GL-MT3000.
- `opkg-key add` computes the key fingerprint and installs the key as
  `/etc/opkg/keys/<fingerprint>` — the location opkg looks signatures up in.
- On firmware with signature checking disabled (common on vendor images),
  step 1 can be skipped; it is harmless either way.
- If `opkg update` complains about signature verification and `usign` is
  missing from the image, install it once: `opkg install usign`.
- No feed wanted? Download the `.ipk` from the
  [releases page](https://github.com/ChristianKuehnel/luci-app-lte-stick/releases)
  and run `opkg install ./luci-app-lte-stick_*.ipk`.

## One-time repository setup (maintainer)

The feed is signed with a dedicated usign (ed25519) key. Setup happens
once:

### 1. Generate the keypair

`usign` is not packaged for most distros; it is self-contained C and
builds with a single gcc invocation (the same way CI builds it):

```sh
git clone --depth 1 https://git.openwrt.org/project/usign.git /tmp/usign-src
gcc -O2 -std=gnu99 -o usign \
    /tmp/usign-src/{main,edsign,ed25519,f25519,fprime,sha512,base64}.c

./usign -G -s feed-signing.sec -p feed-signing.pub \
        -c "luci-app-lte-stick opkg feed"
```

(An OpenWrt buildroot/SDK also provides it as `staging_dir/host/bin/usign`.)

### 2. Commit the PUBLIC key

```sh
mkdir -p keys
cp feed-signing.pub keys/feed-signing.pub
git add keys/feed-signing.pub && git commit -m "Add opkg feed signing key (public)"
```

The public key is not secret — it ships to users as `release.key` on the
feed anyway.

### 3. Store the SECRET key as a GitHub secret

GitHub secrets are text, so the key is base64-encoded:

```sh
gh secret set OPKG_SIGNING_KEY_B64 < <(base64 -w0 feed-signing.sec)
```

Then delete the local `feed-signing.sec` (or keep it offline — it must
never be committed; `keys/` only ever holds the `.pub`).

### 4. Enable GitHub Pages

Repo **Settings → Pages → Build and deployment → Source: GitHub
Actions**. The workflow deploys via `actions/deploy-pages`; no branch is
needed.

### 5. Release

```sh
git tag v1.0.3 && git push --tags
```

The workflow then: tests the tagged version (SDK + container install
test) → builds the `.ipk` → generates/signs the feed index → deploys to
Pages → attaches everything to the GitHub Release.

**Key rotation:** generate a new keypair, update the secret and
`keys/feed-signing.pub`, and tell users to re-run step 1 of the user
installation. Old signatures simply stop verifying (a visible failure,
never a silent accept).

## How it works (maintainer details)

- **Feed layout on Pages:** `*.ipk`, `Packages`, `Packages.gz`,
  `Packages.sig`, `release.key`. Each deploy replaces the site content,
  so the feed always carries exactly the latest release; older versions
  remain downloadable from the GitHub Releases.
- **Index generation:** `scripts/make-feed-index.sh` reads `./control`
  straight out of each `.ipk` and appends `Filename`/`Size`/`SHA256`.
  `opkg-make-index` from opkg-utils is deliberately NOT used: opkg-utils
  is not packaged for Ubuntu (CI runners) and cannot read our
  gzip-wrapped-tar container (the GL.iNet/21.02 feed convention) anyway.
- **Signature semantics:** the signature covers the *uncompressed*
  `Packages` content. On the router, `opkg-key verify` runs
  `zcat Packages.gz | usign -V -P /etc/opkg/keys -q -x Packages.sig -m -`
  (see `package/system/opkg/files/opkg-key` in the OpenWrt tree). The
  workflow reproduces exactly this command as a self-check before
  publishing, which also proves the committed public key matches the
  secret.
- **Version source:** `PKG_VERSION` comes from the tag
  (`v1.0.3` → `1.0.3`) and is passed through to `build-ipk.sh` and the
  buildroot `Makefile` (both accept env overrides, defaults kept for
  plain local builds).