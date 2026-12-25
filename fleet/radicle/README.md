# Radicle on hermesbot

Publishes public repos to the [Radicle](https://radicle.dev) peer-to-peer network alongside GitHub.
GitHub is the front door (issues, pull requests); Radicle is the copy no company controls.
Installed 2026-12-24, all under the `hermes` user, no root and no open ports.

- **Radicle 1.11.0** in `~/.radicle` (official installer, signature verified). Upgrade by rerunning
  the installer with `--no-modify-path --version=<v>`.
- **git 2.56 + OpenSSH 10.6** in `~/.local/opt/radicle-deps` (conda-forge via micromamba, ~267 MB).
  Radicle 1.11 refuses anything older than git 2.47 / OpenSSH 9.5; Debian 12 ships 2.39 / 9.2.
  Only `rad-env` uses them; the system versions are untouched.
- **`rad-env <cmd>`** runs a command with those versions on `PATH`.
- **`rad-mirror <repo>`** pulls merges from GitHub, then pushes `main` + tags to both.
  Fast-forward only; exits non-zero if the branches diverged or the copies differ.
- **The node is not always on.** It pulled ~9 MB in 4 minutes with 4 peers, and home internet has a
  data cap. `rad-mirror` starts it when there is something to push and stops it afterwards; the
  public seeds (iris, rosa) serve the repo in between.
- Config (`~/.radicle/config.json`): `connect` and `preferredSeeds` = iris + rosa, `peers` = static,
  seeding policy `block`, no listen address. Without `connect`, the node never dialled the seeds.
- **Back up `~/.radicle/keys/radicle`.** It has no passphrase (mode 600) and is the only key that
  can update the published repos.
- Public repos only: node traffic is unencrypted until Radicle 2
  ([disclosure](https://radicle.dev/2026/09/23/disclosure-of-vulnerability-in-network-protocol)).
