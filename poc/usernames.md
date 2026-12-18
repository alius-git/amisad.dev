# AmisAd POC -- guest VM hostnames and usernames

Guest VMs follow the design topology ([plan/design/01-overview.md](../plan/design/01-overview.md)).
Each VM's **hostname** is set with the Yuruna `hostname` sequence variable
(cascades down the chain to provisioning, like `username`), and its initial
**administrator** account is `<hostname>-admin`. Demo persona accounts are
added as **non-administrators** (`adduser`, no sudo) on the VM that hosts
their scenarios.

**Vault seeding (required once per username).** Auto-generated vault passwords
can contain characters (`@`, `^`, ...) the GUI keystroke path mistypes at first
login. Seed every username keystroke-safe (letters+digits) before its first
cold run, from the Yuruna checkout directory in `pwsh`:

```powershell
Import-Module ./framework/runner/extension/authentication/default.psm1
Set-Password -Username <name> -NewPassword '<alphanumeric>'
```

## VMs and administrators

| VM / hostname | Design node | Administrator | Function |
|---------------|-------------|---------------|----------|
| `amisad-build` | **Build VM** | `amisad-build-admin` | Rust toolchain and Bazel: runs the Bazel gate and the tests, compiles the workspace and uploads the architecture-specific binary archive to the stash service. Stopped after the build stage. |
| `amisad-core` | **Cluster VM** | `amisad-core-admin` | Kubernetes + PostgreSQL + NATS + the ten deployed services. Scenarios run here over SSH; each restores the `amisad-core` snapshot as its state reset. |
| `amisad-edge-a` | **Region A edge VM** | `amisad-edge-a-admin` | Stateless edge VM; `slice-runtime` is delivered per scenario run over SSH from the cluster VM. Live during scenarios/demos. |
| `amisad-edge-b` | **Region B edge VM** | `amisad-edge-b-admin` | Same, region B; live during scenarios/demos since `s004.failover` (the sovereignty scenario needs a roomier non-compliant region to exclude). |

The intermediate snapshot `amisad-core-k8s` is transient (consumed by the
deploy tier's rename). Admins get passwordless sudo and the harness SSH key at
provisioning; after `start.guest`'s one OCR-driven first login, everything runs
over SSH.

## Demo users (non-administrators, on `amisad-core`)

| Username | Persona | Purpose |
|----------|---------|---------|
| `maya` | Maya, the buyer | Console/SSH login persona for the demo narrative; API (`curl`) steps work from her account. `buyer-client` itself runs from the admin account (the binaries live under the admin's 0750 home). |
| `elena` | Elena, the seller | Console/SSH login persona for the seller narrative; the order-board `curl` steps work from her account. |
| `tom` | Tom, the carrier administrator | s004.failover narrative: allocation policy, incident queue, escalation; the resource-svc `curl` steps work from his account. |
| `priya` | Priya, the platform operator | s004.failover + s007.inventory narrative: operations case; participant registry verification. |
| `marcel` | Marcel, the ad agency administrator | s005.attribution narrative: campaign, creative brief, attribution report; the ads-svc `curl` steps work from his account. |
| `kai` | Kai, the creator | s005.attribution narrative: accepts the brief, produces the asset, Attribution. |
| `pat` | Pat, the delegate | s006.mandate narrative: acts under Maya's mandate in delegate mode. |
| `alex` | Alex, the integration partner | s007.inventory narrative: builds/certifies the connector; the connect-svc `curl` steps work from his account. |
| `sam` | Sam, the support agent | s008.mediation narrative: works the support case from metadata; requests the scoped disclosure. |
| `dana` | Dana, the demand analyst | s009.suppression narrative: reads the demand workbench, publishes the demand outlook. |
| `ingrid` | Ingrid, the trust auditor | s010.certification narrative: runs the independent certification in audit-svc. |

All eleven are created by the cluster VM deploy chain (`adduser --disabled-password`,
then a vault-rendered `chpasswd` in a `sensitive: true` step) and are **not**
in sudoers.

## Service accounts (not login users)

| Account | Where | Purpose |
|---------|-------|---------|
| `amisad` | PostgreSQL role on `amisad-core` | Application database role for ledger-svc, seller-svc, and resource-svc (`DATABASE_URL`). INSERT+SELECT only on ledger tables -- append-only is database-enforced. Created by the db step without a password; the deploy step sets a new one on every build (48 hex characters, so it fits in a URL) through psql standard input and publishes it only as the Kubernetes Secret `amisad-database`, from which the pods build `DATABASE_URL`. Not vault-managed: nothing outside `amisad-core` signs in with it. |
| `amisad_audit_ro` | PostgreSQL role (NOLOGIN) | Read-only ledger access reserved for audit-svc; independence is architectural. |

## Core->edge access

Scenario scripts on the cluster VM reach the edge VMs with a dedicated **demo
keypair** (`~/.ssh/amisad-demo-key` in the `amisad-core-admin` home). The pair is
generated **inside the cluster VM**, by the users step of the deploy chain (ed25519,
empty passphrase; a key that already parses is kept), and **the private key never
leaves that VM**. Once both edges are live, the lab driver
(the Authorize demo public key step of `test/Initialize-AmisAdLab.ps1` and
`poc/build/Invoke-AmisAdScenarioSuite.ps1`) reads the
*public* half out of the cluster VM and writes it into each edge's `authorized_keys`,
both over the harness SSH channel -- the one every other host-to-guest action
uses -- and then proves the login from the cluster VM. Each edge keeps exactly one entry
ending in `amisad-demo`: a re-run replaces it instead of appending, so a rotated
key invalidates the previous one. The edges cannot be given the key when they are
provisioned, because they are built before the cluster VM exists.

**Why the host service is not the channel.** The host service answers every
machine that can reach its port, so a file it serves is readable by the whole LAN:
a design that parks the private key where guests can download it publishes the
key, and a "trusted lab LAN" does not bound who can read a served file. So nothing
here creates, copies or serves a private key under a directory the host service
serves (`framework/runner/status`, its `runtime/` and `log/` mounts, or the
checkout it serves as `yuruna-repo/`), and the framework's listener also refuses
private-key file names wherever they sit. The public key is not secret and travels over SSH. The edge VMs' IP address files
(`<hostname>.ip.txt` under the host service's `log/handoff/`, which is how the cluster VM
resolves them without DNS) are also not secret and travel by
that route.

**Rotation (operator).** A host that ran an older version of this lab generated
the pair under `test/status/handoff/` and had the guests download both halves
from the host service, so it may have served the private key to the LAN: treat
it as exposed. `Initialize-AmisAdLab.ps1` and
`Invoke-AmisAdScenarioSuite.ps1` delete `test/status/handoff/amisad-demo-key` and its `.pub` when they
find them and say so, and every VM built from then on trusts a new key. A
long-lived VM built earlier still trusts the old one: rebuild it, or remove the
`authorized_keys` line ending in `amisad-demo`
(`sed -i '/ amisad-demo$/d' ~/.ssh/authorized_keys`) and let the driver add the new
one. Restart the host service too, so a listener started before the
framework refused key names is not left running.

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026 by Alisson Sol et al.
