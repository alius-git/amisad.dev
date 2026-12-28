# AmisAd guest accounts

The guest VMs use the lab topology in [plan/design/01-overview.md](../plan/design/01-overview.md).
Yuruna supplies `hostname` and `username` to the provisioning steps in the sequence.
The initial administrator for each VM is `<hostname>-admin`.
The cluster VM uses `adduser` to create demonstration accounts without sudo access.

Before the first run, set a password for each account in the vault.
Use only letters and digits.
Automatic passwords can contain characters such as `@` and `^`.
The graphical interface can enter these characters incorrectly at the first login.

From the Yuruna checkout, run these commands in `pwsh` for each account.

```powershell
Import-Module ./framework/runner/extension/authentication/default.psm1
$username = Read-Host 'Username'
Write-Host "Set the vault password for $username"
Set-Password -username $username -new_password (Read-Host -MaskInput 'Password')
```

## VMs and administrators

| VM / host name | Node | Administrator | Function |
| --- | --- | --- | --- |
| `amisad-build` | Build VM | `amisad-build-admin` | Runs Bazel and the tests. Compiles the Rust workspace and uploads the binaries for the architecture to the stash service. Then the VM stops. |
| `amisad-core` | Cluster VM | `amisad-core-admin` | Runs Kubernetes, PostgreSQL, NATS and the ten services. Each scenario restores the `amisad-core` snapshot and uses SSH. |
| `amisad-edge-a` | Region A | `amisad-edge-a-admin` | Receives `slice-runtime` through SSH from the cluster VM for each scenario. |
| `amisad-edge-b` | Region B | `amisad-edge-b-admin` | Operates as in region A. In `s004.failover`, the policy excludes this region despite its higher capacity. |

Both edges stay in operation during the tests and demonstrations.
The deployment sequence renames the temporary VM `amisad-core-k8s` to `amisad-core`.
During provisioning, administrators get the test key for SSH and sudo access without a password.
The first login in `start.guest` uses optical character recognition.
Subsequent operations use SSH.

## Demo users (non-administrators, on `amisad-core`)

| Username | Role | Function |
| --- | --- | --- |
| `maya` | Buyer | Uses the console or SSH for `curl` requests. Only the administrator can run `buyer-client` from the home folder with mode 0750. |
| `elena` | Seller | Uses the console or SSH for `curl` requests to the order board. |
| `tom` | Carrier administrator | Uses `curl` with resource-svc to set policy and report incidents in s004.failover. |
| `priya` | Platform operator | Examines cases in s004.failover and the participant registry in s007.inventory. |
| `marcel` | Agency administrator | Uses `curl` with ads-svc for the campaign, brief and credit report in s005.attribution. |
| `kai` | Creator | Accepts the brief and makes the asset for s005.attribution. |
| `pat` | Delegate | Uses the mandate from Maya in s006.mandate. |
| `alex` | Integration partner | Makes and certifies the connector in s007.inventory. Uses `curl` with connect-svc. |
| `sam` | Support agent | Uses metadata and requests a limited disclosure in s008.mediation. |
| `dana` | Demand analyst | Reads the workbench and publishes the outlook in s009.suppression. |
| `ingrid` | Auditor | Runs independent certification in audit-svc in s010.certification. |

The script `ubuntu.server.24.amisad-core.users.sh` creates all eleven accounts with `adduser --disabled-password`.
Then `chpasswd` gets the vault passwords in a `sensitive: true` step.
These accounts have no sudo permissions.

## Service accounts (not login users)

| Account | Location | Function |
| --- | --- | --- |
| `amisad` | PostgreSQL role on `amisad-core` | The services ledger-svc, seller-svc and resource-svc use `DATABASE_URL`. Only SELECT and INSERT are available on the three append-only ledger tables. |
| `amisad_audit_ro` | PostgreSQL role (NOLOGIN) | Reserved for independent read access to the ledgers by audit-svc. |

The database script creates the application role without a password.
For each build, the deployment script supplies a new password of 48 hexadecimal characters to psql on standard input.
This length permits use in a URL.
The pods use the Kubernetes Secret `amisad-database` to make `DATABASE_URL`.
Only services on `amisad-core` use this role.
The vault does not manage it.

## Core->edge access

The scripts use `~/.ssh/amisad-demo-key` in the home folder of `amisad-core-admin` to connect to the edges.
The cluster VM creates the ed25519 key pair without a passphrase when it prepares the accounts.
If the existing key is valid, the script keeps it.
The private key stays on the cluster VM.

The driver prepares both edges before it creates the cluster VM.
When both edges run, `test/Initialize-AmisAdLab.ps1` or `poc/build/Invoke-AmisAdScenarioSuite.ps1` reads the public key through SSH.
The driver writes it to `authorized_keys` on each edge through SSH.
Then it tests the login from the cluster VM.
Each edge keeps one entry with the suffix `amisad-demo`.
A new public key replaces the previous one.

**Access through the host service.** Do not put a private key in a folder that the host service supplies.
Each machine with access to the port can read the available files.
This includes `framework/runner/status`, the mounts `runtime/` and `log/` and the checkout at `yuruna-repo/`.
The listener also rejects file names for private keys.

The public key goes through SSH.
The cluster VM can get the edge addresses without DNS.
It reads `<hostname>.ip.txt` from `log/handoff/` on the host service.

**Key replacement.** Older versions made both keys in `test/status/handoff/` on the host.
The host service could supply both files to the network.
Treat that private key as exposed.

If the host has `test/status/handoff/amisad-demo-key` or its `.pub` file, delete those files.
The current scripts use a new key for new VMs.
For an older VM, rebuild it or remove the line that ends in `amisad-demo` from `authorized_keys`.
To remove that line, run `sed -i '/ amisad-demo$/d' ~/.ssh/authorized_keys`.
Let the driver add the new key.
Restart the host service to enable the file name restrictions.

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026-2027 by Alisson Sol et al.
