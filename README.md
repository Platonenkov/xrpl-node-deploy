# XRPL Node Deploy

Configuration profiles, compose files and scripts for running an XRP Ledger node — from a local
standalone chain to full history in the cloud.

- Networks: mainnet, testnet, devnet, standalone
- Profiles: light, api, extended, full-history, validator
- Docker and bare metal
- Providers: AWS, DigitalOcean, Hetzner

## Where the packages come from

The node is installed from the **XRP Ledger Foundation** repository at `packages.xrplf.org`,
channel `deb-stable`.

> **If you already run a node, check where it installs from.** Packaging moved off
> `repos.ripple.com` in August 2026 and the binary was renamed from `rippled` to `xrpld`. The old
> repository still answers, but its stable channel stopped at 3.3.0 and never received 3.4.0. A
> node installed from it is a release behind and will never be told, because `apt upgrade` has
> nothing to offer from a frozen index. Such a host needs its source list replaced, not upgraded.
> `/usr/local/bin/rippled` survives as a symlink to the new binary.

Paths the package installs: binary `/usr/bin/xrpld`, config `/etc/xrpld/xrpld.cfg`, validators
`/etc/xrpld/validators.txt`, unit `xrpld.service`, data `/var/lib/xrpld/db`, log
`/var/log/xrpld/debug.log`.

## Layout

| Directory | Contents |
| --- | --- |
| `configs/` | `xrpld.cfg` profiles by how much history you keep |
| `docker/` | `Dockerfile` and one compose file per network |
| `providers/` | cloud-init and user-data for AWS, DigitalOcean, Hetzner |
| `scripts/` | bare-metal install, host and node checks, profile test, amendment list generator |
| `docs/` | the guides listed below |

## Documentation

| Page | Read it when |
| --- | --- |
| [Configuration profiles](docs/profiles.md) | choosing how much history to keep, and what it costs |
| [Run a mainnet node on bare metal](docs/mainnet-bare-metal.md) | installing on a server, including public WSS over TLS |
| [Operate a node](docs/operations.md) | upgrading, restarting, sizing the disk, letting clients in, moving from `rippled` |
| [Troubleshooting](docs/troubleshooting.md) | the node falls behind, does not start, or fills the disk |
| [Deploy from a provider template](docs/cloud-providers.md) | first-boot deployment on AWS, DigitalOcean or Hetzner |
| [Amendments on a standalone chain](docs/standalone-amendments.md) | the local chain behaves like an older node, or refuses to start |

## Quick start

### Standalone in Docker

```bash
cd docker
docker compose -f docker-compose.standalone.yml up -d --build
```

Check it:

```bash
curl -s -H 'Content-Type: application/json' -d '{"method":"server_info","params":[{}]}' http://127.0.0.1:5005/
```

`server_state` should reach `proposing` or `validating`.

The node is built from the official packages rather than pulled as a prebuilt image. The one
third-party image this repository used still served 3.3.0 under `latest` four days after 3.4.0 was
released. The version is pinned in `docker/Dockerfile` (`ARG XRPLD_VERSION`), so a rebuild gives
you the same node rather than whatever the channel holds that day.

### Mainnet in Docker

```bash
cd docker
docker compose -f docker-compose.mainnet.yml up -d --build
```

On mainnet `server_state` reaches `full` once the node has synced. The admin JSON-RPC port listens
on the container's loopback in every shipped profile, so it is not published; query the node from
inside the container:

```bash
docker exec xrpl-mainnet xrpld server_info
```

### Testnet or devnet in Docker

```bash
cd docker
docker compose -f docker-compose.testnet.yml up -d --build   # or docker-compose.devnet.yml
```

The network comes from the mounted `rippled-testnet.cfg` / `rippled-devnet.cfg` and their validator
lists, `validators-testnet.txt` / `validators-devnet.txt`. Host ports are shifted (WebSocket 16006 or
26006) so either can run next to a mainnet node. Devnet often runs ahead of the stable release; a
node that reports `amendment_blocked` there needs a newer build than `deb-stable` carries.

### Mainnet on bare metal

```bash
sudo bash scripts/check-host.sh                  # is this machine up to it?
sudo PROFILE=api bash scripts/setup-mainnet.sh
sudo bash scripts/check-node.sh                  # once it has synced
```

The script checks the signing key's fingerprint before trusting it and installs the newest build in
`deb-stable`. It then puts the package on hold, so that apt never upgrades the node on its own: from then
on [upgrades are yours](docs/operations.md#upgrade). To pin a version, as `docker/Dockerfile` does, pass it:

```bash
sudo XRPLD_VERSION=3.5.0-1 bash scripts/setup-mainnet.sh
```

### Restart after a config change

```bash
docker compose -f docker-compose.standalone.yml down
docker compose -f docker-compose.standalone.yml up -d --build --force-recreate
```

## Configuration profiles

| Profile | History | For |
| --- | --- | --- |
| `rippled-light.cfg` | ~2 hours | wallets, backends |
| `rippled-api.cfg` | ~1 day | API servers |
| `rippled-extended.cfg` | ~4 days | analytics over a short window |
| `rippled-standalone.cfg` | its own chain | local development |
| `rippled-testnet.cfg`, `rippled-devnet.cfg` | ~2 hours | the light profile on a test network |
| `rippled-validator.cfg` | ~1 day | validator, needs a `validator_token` |
| `rippled-full.cfg` | complete | about 44 TB, only if you genuinely need it |

Applying one on bare metal:

```bash
sudo cp configs/rippled-light.cfg /etc/xrpld/xrpld.cfg
sudo systemctl restart xrpld
```

> **If you already use a profile from an earlier version of this repository**, it kept a RocksDB database.
> The current profiles use NuDB in another directory, and the node does not start on the new
> configuration until you [reset the database](docs/operations.md#reset-the-database).

## The amendment list in the standalone profile

`rippled-standalone.cfg` lists amendments explicitly, because nothing enables them on a chain of
your own. **Do not maintain that list by hand.** rippled refuses to start on an amendment name it
does not know, and every release retires more names. This pack stopped starting for exactly that
reason once, on `Unknown feature: NonFungibleTokensV1`.

Generate it from the version you run instead:

```bash
bash scripts/generate-amendments.sh 3.5.0
```

The version you pass should match the one pinned in `docker/Dockerfile`.

## What is checked automatically

`.github/workflows/check-channel.yml`, weekly and on every push or pull request that touches
`configs/`, `docker/`, `providers/` or `scripts/`. Each job fails rather than warns:

1. `pin` compares the pinned version against the newest in `deb-stable`, and checks when the channel
   index last changed at all — a channel that has stopped shows up as an age that keeps growing. On
   a scheduled run a stale pin also opens a `pin-behind` issue, closed again once the pin catches up;
2. `stand` starts a standalone node from these very files and waits for a usable `server_state`, then
   checks that the mainnet, testnet and devnet compose files parse;
3. `profiles` starts every network profile on the pinned build and checks that it accepts log rotation.
   To run it yourself: `bash scripts/test-profiles.sh`;
4. `bare-metal` runs `scripts/setup-mainnet.sh` twice on a clean Ubuntu runner, as an install and as an
   upgrade, waits for the node to answer `server_info` and rotates its log;
5. `cloud-init` and `aws` run the provider templates;
6. `shellcheck` reads the scripts.

The pin check used to only warn, and stayed green for over a month while the pin sat behind 3.4.1.
The `stand` job exists because reading a diff does not catch a config carrying a retired amendment
name, and starting the node catches it immediately. The `bare-metal` job exists because the install
script once wrote a codename suite that `deb-stable` does not have, and nothing ran it.

## Validator

`rippled-validator.cfg` has a placeholder in `[validator_token]`. The token comes from the
`validator-keys` tool and does not belong in a repository; see
[the validator profile](docs/profiles.md#the-validator-profile-needs-a-token).
