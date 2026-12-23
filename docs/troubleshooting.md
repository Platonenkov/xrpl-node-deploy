# A node that falls behind or does not start

Work from the machine up to the configuration, in this order. Most nodes that fall behind do so because
of the disk or the host, and no setting in `xrpld.cfg` fixes that.

```bash
sudo bash scripts/check-node.sh
sudo bash scripts/check-host.sh
```

The log is `/var/log/xrpld/debug.log`. `journalctl -u xrpld` shows only starts, stops and startup
errors: the service runs with `--silent`.

## The node keeps leaving `full`

1. **Measure disk latency.** Look at the `w_await` and `r_await` columns, over minutes:

   ```bash
   sudo apt-get install -y sysstat
   iostat -x 5
   ```

   Single milliseconds are fine. If you see tens, find out whose fault it is: stop the node and look
   again. On one rented NVMe server the wait stayed at 15 to 38 ms with the node **stopped** (measured).
   That is the provider's host, and the only cure is another host.

   A good `fio` result from the day you ordered the server proves little. The same server had shown over
   110,000 IOPS. Leave `sar` collecting for several days.

2. **Check CPU steal**, the `st` column of `vmstat 5`. More than a few percent, for long, means an
   oversubscribed host. Building a ledger mostly takes one thread, so one fast core is worth more than
   many slow ones.

3. **Check memory.** Watch `MemAvailable`, not "used": the kernel fills free memory with cache on
   purpose. Trouble starts when `MemAvailable` stays below 2 or 3 GB, or when `si` in `vmstat 5` is not
   zero, which means pages are coming back from swap. With 16 GB one node kept 4 to 5 GB of itself in
   swap, and its cache cleanup took 3 to 16 seconds with peaks of minutes (measured).

4. **Look for slow jobs inside the node:**

   ```bash
   grep -E 'LoadMonitor.*Job: ' /var/log/xrpld/debug.log | tail -20
   ```

   Long `sweep` runs point at memory, long `AcceptLedger` runs at the disk or the CPU.

5. **Check what the clients do.** Requests for old history read from disk all the time. Disconnect the
   heavy ones for an hour and compare.

6. **Only now look at the configuration:** `node_size` against [the table](profiles.md#memory), and
   `online_delete` against the disk.

Resetting the database is not on this list on purpose; see
[when it helps](operations.md#reset-the-database).

## The node does not reach `full`

After a start it normally takes from 5 to 25 minutes, and up to an hour with an empty database. When
it takes longer:

- **Fewer than about 10 peers** (`xrpld server_info`, `peers`): check that outbound connections to port
  51235 are allowed. An inbound rule for that port brings more peers.
- **No validator list:** `sudo xrpld validator_list_sites` has to show a recent successful refresh. The
  node needs outbound HTTPS and a machine clock that is right.
- **`amendment_blocked`:** upgrade.
- **A lot of disk activity and no progress for more than an hour:** the disk is too slow, or an
  interrupted rotation left two large copies. In the second case
  [a reset](operations.md#reset-the-database) is faster than waiting.

## The node does not start

`journalctl -u xrpld -n 50` and the end of `debug.log` give the reason.

| Message | Cause |
| --- | --- |
| `state db error` | the `[node_db]` path or type changed and the files did not move with it, or part of the database was deleted: [reset it](operations.md#reset-the-database) |
| `Unknown feature: <name> in config file` | `[features]` names an amendment that this version does not know; see [amendments](standalone-amendments.md) |
| `Invalid token specified in [validator_token]` | the placeholder is still there, or the token was cut |
| `online_delete must not be less than ledger_history` | lower `[ledger_history]` |

## The node reports `tooBusy`

The node says this when it cannot keep up, whichever port the request came to. In one case it coincided
with slow `sweep` and `AcceptLedger` jobs rather than with traffic (measured). Follow
[the list above](#the-node-keeps-leaving-full). Clients should wait and retry, not give up.

## The disk fills up

- **A rotation is running.** Two copies of NuDB on disk are normal for an hour or more, and up to 3.7
  hours have been seen. It needs `server_state` to be `full` and no gaps in `complete_ledgers`; if either
  fails, it waits.
- **There was never enough room for one.** See [disk space](operations.md#disk-space).
- **The log is not rotated.** `check-node.sh` reports it. If `debug.log.1` is newer than `debug.log`,
  the node was never told to reopen its log and still writes to the old file. Ask it by hand:

  ```bash
  sudo xrpld logrotate
  ```

  The answer has to be `The log file was closed and reopened.` If the command fails, the first `http`
  port in `[server]` has no `admin = 127.0.0.1` line. Earlier versions of the profiles in this
  repository had that fault. Add the line, put the admin port first, and restart the node.
- **The log is too detailed.** Without a `log_level` in `[rpc_startup]` the node writes at `debug` level,
  several GB a day.
