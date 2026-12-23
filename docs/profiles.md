# Configuration profiles

Each profile in `configs/` is a complete `xrpld.cfg`. They differ in how much ledger history the
node keeps, which decides almost everything else: disk, memory, and how long a fresh node takes to
become useful.

Pick by the oldest data you need to answer a request. Keeping more history than that costs storage
and buys nothing.

## The profiles

| Profile | History kept | Disk | RAM | Use it for |
| --- | --- | --- | --- | --- |
| `rippled-light.cfg` | 2 hours | 60 GB | 16 GB, better 32 | wallets, services that only submit and watch |
| `rippled-api.cfg` | 1 day | 150 GB | 32 GB | backends and public APIs |
| `rippled-extended.cfg` | 4 days | 600 GB | 32–64 GB | analytics over a recent window |
| `rippled-validator.cfg` | 1 day | 150 GB | 32 GB | validators |
| `rippled-full.cfg` | complete | about 44 TB in 2026 | 128 GB or more | archives and explorers |
| `rippled-standalone.cfg` | its own chain | under 1 GB | 2 GB | local development |
| `rippled-testnet.cfg`, `rippled-devnet.cfg` | 2 hours | 60 GB | 8 GB | the light profile on a test network |

"History kept" is the least a synced node has after a rotation; between rotations it is up to twice
that. A ledger closes about every 4 seconds, so 25,000 ledgers are a little over a day.

After a restart the node fetches back only `[ledger_history]` ledgers, which is less than it keeps. The
rest fills up again with time. Raise that value if your clients need the whole window right away.

The test network profiles differ from `rippled-light.cfg` in `[node_size]`, `[ips]`, `[network_id]` and
`[validators_file]`. The validator list (`validators-testnet.txt`, `validators-devnet.txt`) is what
decides which chain the node follows; `[network_id]` only helps it find peers.

### Disk

Local SSD or NVMe only. Network volumes and spinning disks do not keep up, whatever their IOPS figure
says. The sizes above leave room for a rotation, during which two copies of the database are on disk;
[disk space](operations.md#disk-space) has the arithmetic for a value of your own. Check a machine
before you commit to it:

```bash
sudo ONLINE_DELETE=25000 FIO=1 bash scripts/check-host.sh
```

`FIO=1` needs the packages `fio` and `jq`, and writes a 1 GB test file for 30 seconds.

### Memory

`[node_size]` sets how much the node caches. Match it to the machine:

| RAM of the machine | `node_size` |
| --- | --- |
| 8 GB | `small`, test networks only |
| 16 GB | `medium` |
| 32 GB | `large` |
| 64 GB or more | `huge` |

16 GB is the floor for mainnet, with little headroom. A node that served clients on 16 GB, with
`small`, used 11 GB and pushed another 4 to 5 GB into swap. The table follows
[capacity planning](https://xrpl.org/docs/infrastructure/prerequisites/capacity-planning) on xrpl.org.

### Path finding

`path_find` and `ripple_path_find` are the most expensive requests a node serves, and they are on by
default. If none of your clients use them, turn them off, above all on a public node:

```ini
[path_search_max]
0
```

## Apply a profile

The node reads one config file. Replacing it and restarting is the whole procedure, as long as
`[node_db]` stays the same. Earlier versions of these profiles kept a RocksDB database in
`/var/lib/xrpld/db`; the current ones use NuDB in `/var/lib/xrpld/db/nudb`. A node moving between the
two has to [reset its database](operations.md#reset-the-database), or it does not start.

1. Copy the profile into place:

   ```bash
   sudo cp configs/rippled-light.cfg /etc/xrpld/xrpld.cfg
   ```

2. Restart the service:

   ```bash
   sudo systemctl restart xrpld
   ```

3. Confirm the node came back:

   ```bash
   xrpld server_info
   ```

   On a network node `server_state` reaches `full` after it syncs, which takes minutes to an hour.

## The validator profile needs a token

`rippled-validator.cfg` has a placeholder in `[validator_token]`, and the node does not start until you
replace it. The `validator-keys` tool comes with the package.

1. On a machine that is **not** the validator, create the keys. The file this writes is the identity of
   your validator: keep it offline, and have a backup.

   ```bash
   validator-keys create_keys
   ```

2. Create a token there and paste it into the configuration on the validator:

   ```bash
   validator-keys create_token
   ```

3. Fill in and uncomment `[peer_private]` and `[ips_fixed]`, so that the validator reaches the network
   through peers you chose.

4. Let only the service read the file:

   ```bash
   sudo chown root:xrpld /etc/xrpld/xrpld.cfg
   sudo chmod 640 /etc/xrpld/xrpld.cfg
   ```

Run an ordinary node for a few weeks first. The
[validator guide](https://xrpl.org/docs/infrastructure/configuration/server-modes/validator) on
xrpl.org explains why, and what else a validator needs.

## Amendments in the standalone profile

`rippled-standalone.cfg` lists amendments explicitly. Nothing enables them on a chain of your own,
so a standalone node without the list behaves like a node from before those amendments existed.

**Do not edit the list by hand.** The node refuses to start on an amendment name it does not know,
and every release retires more names. Generate the list for the version you run:

```bash
bash scripts/generate-amendments.sh 3.5.0
```

Pass the same version pinned in `docker/Dockerfile`. See
[the amendment list](standalone-amendments.md) for what the two config sections do and why the
version has to match.

## Changing amendments on a running standalone chain

Amendments in `[amendments]` are applied once, at genesis. Adding a name to a chain that already
exists does nothing. Start over instead:

```bash
cd docker
docker compose -f docker-compose.standalone.yml down
rm -rf ./data-standalone
docker compose -f docker-compose.standalone.yml up -d --build
```

This destroys the local chain, which is the point — a standalone chain is disposable.
