# Deploy from a provider template

`providers/` holds first-boot templates that install and start a node without anyone logging in:
cloud-init for DigitalOcean and Hetzner, user-data for AWS.

They add the XRPL Foundation repository, install `xrpld` with a profile from this repository, and start
the service.

## Choose a profile

Pick a machine for the profile first: [configuration profiles](profiles.md) lists RAM and disk. Take one
with a local NVMe disk. Network volumes such as EBS do not keep a mainnet node in sync.

- **DigitalOcean and Hetzner:** set `PROFILE` in the `write_files` block to `light`, `api`, `extended` or
  `full`. The template downloads `scripts/setup-mainnet.sh` and the profile from this repository.
- **AWS:** set `CONFIG_URL` to the raw address of a profile. The default is `rippled-light.cfg`.

Both follow the `main` branch. To install the same thing every time, put a commit in place of `main`: in
`REPO_REF`, or in the address.

To use a configuration of your own, set `CONFIG_URL` to its address, and in the cloud-init files remove
`PROFILE`. The address has to serve the file as plain text, not as a preview page.

## The templates

| File | Platform | Mechanism |
| --- | --- | --- |
| `providers/aws/userdata-mainnet.sh` | AWS EC2 | user-data, handles both apt and rpm hosts |
| `providers/digitalocean/cloud-init-mainnet.yaml` | DigitalOcean | cloud-init |
| `providers/hetzner/cloud-init-mainnet.yaml` | Hetzner | cloud-init |

The AWS script detects the package manager, so it works on Amazon Linux as well as Ubuntu. The
cloud-init files are apt-only.

## Install on an existing machine instead

`scripts/setup-mainnet.sh` does the same work on a server you already have:

```bash
sudo bash scripts/setup-mainnet.sh
```

Add `PROFILE=api`, or another profile, to replace the configuration that the package ships. It is the
same sequence as [the bare-metal guide](mainnet-bare-metal.md), without the optional TLS
and nginx sections. Read that guide if you want to understand what the script does, or if it fails
part-way and you need to continue by hand.

## After first boot

A template gives you a node, not a finished deployment. Once the machine is up:

1. Confirm the node is running and syncing:

   ```bash
   xrpld server_info
   ```

   `server_state` reaches `full` after it syncs.

2. Close the admin port if the template left it open, and put a firewall in front of the machine.
   See [harden the deployment](mainnet-bare-metal.md#harden-the-deployment).

3. Decide whether this node serves traffic from outside. If it does, it needs TLS — see
   [serve public WSS](mainnet-bare-metal.md#serve-public-wss).

> **Verification status.** Every change runs the DigitalOcean and Hetzner templates on a clean Ubuntu
> machine, and the AWS script in an Amazon Linux container. They have not been run at the providers
> themselves for this revision.
