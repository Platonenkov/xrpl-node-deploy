# Operate a node

What to do with a node after it is installed: check it, upgrade it, give it enough disk, let
clients in, and rebuild it when nothing else helps.

> **Where the numbers come from.** Durations and sizes marked *measured* were taken on a few mainnet
> servers in 2026. They are a guide to the order of magnitude, not a promise: both follow network
> activity and the disk you rent.

## Check the node

```bash
sudo bash scripts/check-node.sh
```

It exits with 1 on a problem, so cron or a monitoring agent can call it. For a container:

```bash
XRPLD="docker exec xrpl-mainnet xrpld" DATA_DIR=docker/data-mainnet LOG_FILE= bash scripts/check-node.sh
```

What it looks at, and what to alert on if you use your own monitoring:

| Signal | Healthy | Why it matters |
| --- | --- | --- |
| `server_state` | `full`, or `proposing` on a validator | anything else serves stale data or none |
| `validated_ledger.age` | a few seconds | the first sign of falling behind |
| `state_accounting` | `full` 99% of the time or more | uptime hides trouble: one node had been up for 49 hours and had re-entered `full` 461 times (*measured*) |
| `complete_ledgers` | one range | a gap also keeps online deletion waiting |
| free disk space | more than the size of the `nudb` directory | see [Disk space](#disk-space) |
| `amendment_blocked` | absent | the node is too old for the network and has stopped following it |

## Disk space

`online_delete` is a minimum, not a limit. Ledgers build up to twice that number, then a rotation
starts. NuDB does not delete in place: the rotation writes a second copy of the data and only then
drops the first. At the peak both are on disk.

Per ledger, *measured* at the end of 2026: about 1.03 MB in NuDB and 0.28 MB in `transaction.db`. In
August it was 1.25 and 0.36 MB. That gives this rule:

```text
database    = 2 x online_delete x 1.3 MB
free space  > size of the nudb directory, at all times
```

For `online_delete=25000` that is about 65 GB of data and another 50 GB free.

**If the second condition fails, the next rotation cannot finish**, and the node runs the disk full
while trying. This is visible days ahead, which is why `check-node.sh` checks it.

- `transaction.db` never shrinks. Online deletion frees rows inside the file and SQLite reuses them,
  so the file grows to a plateau and stays there.
- Raising `online_delete` "just in case" makes rotations, disk use and cold starts longer.
- Lowering it helps only after the next rotation.
- If your clients never ask for `tx` or `account_tx`, you can stop keeping those tables. The node
  then refuses both methods:

  ```ini
  [ledger_tx_tables]
  use_tx_tables=0
  ```

## Restart the node

```bash
sudo systemctl restart xrpld
```

- **Stopping takes minutes.** The node flushes its databases first: 2.5 to 4.5 minutes *measured*.
  Never kill it. `setup-mainnet.sh` raises the systemd limit to 10 minutes, and the compose files set
  `stop_grace_period` for the same reason, since Docker kills a container after 10 seconds by default.
- **Do not restart during a rotation.** An interrupted one starts over, and the half-written copy
  stays on disk meanwhile. Two directories under `nudb` are normal and prove nothing; the log does. When
  the last line says `finished rotation`, or there is none at all, no rotation is running:

  ```bash
  grep -E 'SHAMapStore.*(rotating|finished rotation)' /var/log/xrpld/debug.log | tail -1
  ```

- **Then it catches up.** With its database intact a node took 10 to 25 minutes to reach `full`
  (*measured*). Until then `server_state` is `connected` and `complete_ledgers` is `empty`. That does
  not mean the data is gone, so do not delete anything.
- **Let clients back in after `full`, a few at a time.** Nine clients reconnecting at once knocked a
  freshly synced node out of consensus for about five minutes (seen once).

## Upgrade

`setup-mainnet.sh` puts the package on hold, so upgrades happen when you decide. In exchange, you have
to watch for releases: subscribe to [the releases feed](https://github.com/XRPLF/rippled/releases). An
amendment can make an old version useless within two weeks.

1. Read the release notes. If your configuration has a `[features]` section, check that no name in it
   was retired: the node refuses to start on an unknown one. The network profiles here have none.

2. Make sure that no rotation is running, then keep a copy of the configuration:

   ```bash
   sudo cp -p /etc/xrpld/xrpld.cfg /root/xrpld.cfg.before-upgrade
   ```

3. Install the new package and hold it again:

   ```bash
   sudo apt-get update
   sudo apt-get install -y --allow-change-held-packages -o Dpkg::Options::="--force-confold" xrpld
   sudo apt-mark hold xrpld
   ```

4. Restart. **Installing the package does not do it**: the old process keeps running until you do.

   ```bash
   sudo systemctl restart xrpld
   ```

5. Check the version of the running process, not of the file on disk:

   ```bash
   xrpld server_info | grep -E '"(build_version|server_state)"'
   ```

6. Once it is `full`, look for amendments that the network enabled and this version does not know:

   ```bash
   sudo xrpld feature | sed -n '/^{/,$p' \
     | jq '.result.features | map(select(.enabled and (.supported | not)) | .name)'
   ```

   The answer has to be `[]`.

A package can appear before its source code and release notes. That is how security releases are
published. Look for the announcement on [xrpl.org](https://xrpl.org/blog) before you decide anything.

### Roll back

```bash
sudo apt-get install -y --allow-downgrades --allow-change-held-packages xrpld=3.4.1-2
sudo systemctl restart xrpld
```

Before you do, check that the older version supports every amendment enabled since. If it does not, the
rollback leaves you with a node that is `amendment_blocked`.

### Restarts you did not ask for

On Ubuntu, `unattended-upgrades` installs a new glibc or OpenSSL, and `needrestart` then restarts every
service that uses it, the node included. One such morning cost a node 18 minutes (*measured*).

`setup-mainnet.sh` excludes `xrpld` from this in `/etc/needrestart/conf.d/xrpld.conf`. Security updates
still install, but the running node keeps the old library until you restart it, so do that at a quiet
time after such an update.

## Move from the old `rippled` package

Up to 3.1 the package was `rippled`, from `repos.ripple.com`. That repository stopped at 3.3.0.
`apt upgrade` offers such a host nothing, and installing `xrpld` does not carry the settings over.

| | Old | New |
| --- | --- | --- |
| Configuration | `/etc/opt/ripple/rippled.cfg` | `/etc/xrpld/xrpld.cfg` |
| Service, user | `rippled` | `xrpld` |
| Data | `/var/lib/rippled/db` | `/var/lib/xrpld/db` |
| Log | `/var/log/rippled/debug.log` | `/var/log/xrpld/debug.log` |

The simple way is to install the new package with a profile from this repository and let the node sync
from scratch, which takes up to an hour. Remove the old data when the new node is `full`.

To keep the history you have, leave the database where it is and let the new service use it. If you move
it instead, move the files and change the paths together: a node that finds `state.db` but not the
directories it names aborts with `state db error`.

1. Stop and disable the old service, and wait for it to finish:

   ```bash
   sudo systemctl disable --now rippled
   ```

2. Disable the old source: rename its file in `/etc/apt/sources.list.d/` to end in `.disabled`.

3. Install the new package without `PROFILE`, then stop the node it starts:

   ```bash
   sudo bash scripts/setup-mainnet.sh
   sudo systemctl stop xrpld
   ```

4. Give the old data to the new user:

   ```bash
   sudo chown -R xrpld:xrpld /var/lib/rippled
   ```

5. Copy your configuration and `validators.txt` to `/etc/xrpld/`. Keep the paths in `[node_db]` and
   `[database_path]` as they are, under `/var/lib/rippled`.

6. Change `[debug_logfile]` to `/var/log/xrpld/debug.log`. The new logrotate rule covers only that
   directory, and the old rule calls a binary that is gone. A node left between the two wrote 205 MB a
   day into a file nothing rotated (*measured*).

7. Start the node and check it:

   ```bash
   sudo systemctl start xrpld
   sudo DATA_DIR=/var/lib/rippled bash scripts/check-node.sh
   ```

## Reset the database

This throws away the local history. The node downloads the current ledger again and is `full` in 25 to
60 minutes (*measured*). It is the right move when:

- the node stops at startup with `state db error`;
- you change the type in `[node_db]`, for example when moving from an older version of
  these profiles, which used RocksDB in `/var/lib/xrpld/db`;
- a rotation ran the disk full and there is no room to finish it.

It is **not** a cure for a node that keeps falling behind. On one server the lag was back soon after
each of two resets, with a small database. Start with [troubleshooting](troubleshooting.md) instead.

1. Stop the node and make sure that the process is gone:

   ```bash
   sudo systemctl stop xrpld
   pgrep -a xrpld
   ```

2. Delete the ledger store together with the SQLite files that describe it. Deleting only some of them
   leaves records that point at nothing:

   ```bash
   cd /var/lib/xrpld/db
   sudo sh -c 'rm -rf nudb rippledb.* state.db* transaction.db* ledger.db*'
   ```

   **Leave `wallet.db` alone.** It holds the identity of the node.

3. Start it and wait for `full`:

   ```bash
   sudo systemctl start xrpld
   ```

In Docker, stop the container and delete the same files in `docker/data-<network>/db`.

## Let clients in

**Give your own clients and the public different ports.** A connection to a port with an `admin` line,
from an address that line covers, is an administrator: no rate limits, and it can also stop the node.

- Your own services on the same machine can use a WebSocket port of their own:

  ```ini
  [port_ws_admin_local]
  port = 6007
  ip = 127.0.0.1
  admin = 127.0.0.1
  protocol = ws
  send_queue_limit = 1000
  ```

  Add `port_ws_admin_local` to the `[server]` list, after the first port.

- Everyone else gets a port without `admin`.

> **Never point a proxy at an admin port.** A proxy on the same machine connects from `127.0.0.1`, so
> everyone behind it becomes an administrator.

### Public WebSocket behind nginx

TLS can end in nginx rather than in the node. The node then needs no access to the certificate, and
nginx is the place for passwords and limits.

1. Make the public port local, and tell the node to believe the proxy about client addresses. Without
   `secure_gateway` all clients share one address, and one rate limit:

   ```ini
   [port_ws_public]
   port = 6006
   ip = 127.0.0.1
   protocol = ws
   secure_gateway = 127.0.0.1
   send_queue_limit = 500
   ```

2. Add a site to nginx. If another site already defines `$connection_upgrade`, leave the `map` out:
   nginx does not start with two.

   ```nginx
   map $http_upgrade $connection_upgrade {
       default upgrade;
       ''      close;
   }

   server {
       listen 443 ssl;
       server_name node.example.org;

       ssl_certificate     /etc/letsencrypt/live/node.example.org/fullchain.pem;
       ssl_certificate_key /etc/letsencrypt/live/node.example.org/privkey.pem;

       location / {
           proxy_pass http://127.0.0.1:6006;
           proxy_http_version 1.1;
           proxy_set_header Upgrade $http_upgrade;
           proxy_set_header Connection $connection_upgrade;
           proxy_set_header Host $host;
           # $remote_addr, not the header the client sent: that one can say anything.
           proxy_set_header X-Forwarded-For $remote_addr;
           proxy_set_header X-User "";
           proxy_read_timeout 1h;

           # To let in only people you know:
           #auth_basic "XRPL node";
           #auth_basic_user_file /etc/nginx/xrpl-node.htpasswd;
           #proxy_set_header Authorization "";
       }
   }
   ```

   `X-User` is cleared because the node trusts that header from a secure gateway and lifts the limits
   for any request that carries it.

   With a password file, test a login that should work as well as one that should not. If nginx cannot
   read the file, a request without a password still gets a correct 401, and only the real login fails,
   with a 500.

3. Restart the node, reload nginx, and connect from another machine:

   ```bash
   wscat -c wss://node.example.org
   ```

### Clients that read a lot

- **`client is too slow`** means that a client did not read its messages as fast as the node queued
  them. `send_queue_limit` sets the size of that queue: the default is 100, the maximum 65535. Raising it
  helps with bursts. It does not help a client that is always slower than the stream.
- **Subscribe to one transaction stream, not two.** `transactions_proposed` includes the validated
  transactions as well, so a client on both streams receives those twice. Dropping the duplicate cut the
  disconnects of one client from 13 to 4 a day (*measured*).
- **`tooBusy`** is usually about the node itself, not about a limit on the port. See
  [the node reports tooBusy](troubleshooting.md#the-node-reports-toobusy).
