# AmisAd POC -- test automation

Full automation from a **clean machine** (no pre-built VMs): build the design
topology, then run each implemented scenario in order against it. For running
the demo by hand instead, see [demo.md](demo.md).

## Native service contract checks

From `poc/`, run `cargo build --workspace --locked`,
`cargo test --workspace --locked`, `python3 test/check_messages.py`, and
`python3 test/service_contracts.py -v`. Set `AMISAD_BIN_DIR` when the binaries
are outside `target/debug`. Tests start isolated loopback processes and stubs;
the deadline case takes about 20 seconds. They require no VM or temporary commit.

`cargo test` keeps the armed-environment abort case offline with a sender owned
by that test. Run `python3 test/slice_runtime_http_contracts.py -v` to check the
production binary's eight HTTP lifecycle posts to isolated ledger and telemetry
peers, with successful and failed responses. Both checks require the abort to
keep the envelope sealed and omit match and shortlist records. The same suite
checks that a runtime started with `ADVERTISE_URL` registers itself with
resource-svc under a 30-second lease and registers again to renew it, that the
lifecycle cases, which set no `ADVERTISE_URL`, see telemetry posts only, and
that ledger appends carry the ledger write token while telemetry does not.

Run `python3 test/http_shutdown_contracts.py -v` for the
[shared HTTP lifecycle checks](test/http_shutdown_contracts.py). They compile a
std-only fixture in a temporary directory with `rustc` (`RUSTC` can select the
compiler; `AMISAD_LIFECYCLE_BINARY` can select a prebuilt fixture). Normal HTTP
checks run on Windows too: `/health` and `/version` answer while a handler runs,
a client that stalls mid-request delays no other request, a handler panic ends
the process with status 101, every response returns an `X-Request-Id` that error
bodies repeat as `correlation_id`, and an outbound call made inside a handler
forwards it. Unix checks require SIGTERM to stop new intake, finish the active
write and response, answer 503 `service_stopping` to a request that had not
started, drop service state, and preserve the journal across restart. Linux also
checks the real PID 1 behavior in private `unshare` namespaces; those cases skip
when unprivileged namespaces are unavailable. The services retain their request
deadlines, Kubernetes termination grace, and single-writer `Recreate` deployment
policy.

On Windows, an MSVC Rust toolchain needs Microsoft's linker; Git for Windows'
`link.exe` is a different program and cannot link the fixture. If the GNU Rust
toolchain is already installed, select it for one run without changing the
default toolchain or the caller's environment:

```powershell
rustup run stable-x86_64-pc-windows-gnu python test/http_shutdown_contracts.py -v
```

To check durable recovery, initialize an **empty disposable PostgreSQL database**
with `db/schema.sql`, set `AMISAD_TEST_DATABASE_URL` to its connection URL, and run
`python3 test/service_contracts.py DurableContracts -v`. This explicit suite writes
fixture offers, instructions, orders, refunds, and an allocation policy, then
restarts the services.
Its case for a stored policy whose regions cannot be read writes that row with
`psql`, because the API refuses it; without `psql` on PATH that case is skipped,
and the run reports the skip.
Use a fresh database for each invocation; never point it at the demo database.
The regular suite uses memory stores regardless of the caller's `DATABASE_URL`.

These checks complement the VM scenarios below. They do not qualify Kubernetes,
Bazel runfiles, or the pinned container image toolchain.

## One-time setup

1. **Get the framework.** Use the OS one-liner from the Yuruna repo's
   `install/README.md` (Remote one-liners) -- it installs dependencies and
   clones the framework to `~/git/yuruna` (`%USERPROFILE%\git\yuruna` on
   Windows).

2. **Point Yuruna at AmisAd.** If the installer did not start setup, run this
   command from the `yuruna` folder:

   ```powershell
   pwsh install/Invoke-YurunaSetup.ps1
   ```

   Setup makes `host/config/current/test.config.yml` in the data folder
   from its template, with owner-only access. Edit the current copy.

   - `repositories.project_url`: `https://github.com/alius-git/amisad.dev.git`
     (or a local clone path) -- sequences are discovered under `poc/test/`.
   - If a guest must read a private repository, use a GitHub PAT with read access.
     Run these commands on the host. Then set `repositories.git_hub_token` to `vault:github-token`.

     ```powershell
     Import-Module ./framework/runner/extension/authentication/default.psm1
     Set-Password -Username github-token -new_password (Read-Host -MaskInput 'GitHub PAT')
     ```

     Git on the host does not use this key. For a private repository, set the environment
     variable `GH_TOKEN` on the host or run `gh auth login`.
   - The cycle runs the sequences listed in this repository's `test/test.runner.yml`
     (`amisad.end-to-end`); `guest_sequence` is read only when that file resolves no plan.

3. **Seed the vault.** From the `yuruna` folder in `pwsh`:

   ```powershell
   Import-Module ./framework/runner/extension/authentication/default.psm1
   # Guest PAT for the production clone path (lab mode does not use it):
   Set-UserVaultKey -logical_user amisad-pat -vault_key amisad-pat
   Set-Password -Username amisad-pat -new_password '<the PAT>'
   # One keystroke-safe (alphanumeric) password per username -- see usernames.md:
   Set-Password -Username amisad-build-admin  -new_password '<alnum>'
   Set-Password -Username amisad-core-admin   -new_password '<alnum>'
   Set-Password -Username amisad-edge-a-admin -new_password '<alnum>'
   Set-Password -Username amisad-edge-b-admin -new_password '<alnum>'
   Set-Password -Username maya  -new_password '<alnum>'
   Set-Password -Username elena -new_password '<alnum>'
   Set-Password -Username tom   -new_password '<alnum>'
   Set-Password -Username priya -new_password '<alnum>'
   Set-Password -Username marcel -new_password '<alnum>'
   Set-Password -Username kai    -new_password '<alnum>'
   Set-Password -Username pat    -new_password '<alnum>'
   Set-Password -Username alex   -new_password '<alnum>'
   Set-Password -Username sam    -new_password '<alnum>'
   Set-Password -Username dana   -new_password '<alnum>'
   Set-Password -Username ingrid -new_password '<alnum>'
   ```

   The vault is a local, gitignored file. Seed every new username before its
   first cold run ([usernames.md](usernames.md) explains why).

4. **Provide a stash service.** `amisad-build` uploads its binaries to it and
   `amisad-core` downloads them, so a run without one has nothing to deploy.
   This project ships **no stash address** -- a lab's stash address is that
   lab's, and a literal here would go stale the first time the service moved.
   Any one of these is enough:

   - run one on this host: `operate/service/Start-StashVM.ps1` from the `yuruna`
     folder;
   - join a pool that runs one -- the service announces itself to the
     pool aggregator and this host reads the address back (nothing to
     configure beyond the caching proxy this host already uses);
   - state it: `$env:YURUNA_STASH_SERVICE_HOST = '<address>'`, or
     `pwsh test/Initialize-AmisAdLab.ps1 -stash_service_host '<address>'` from this
     repository.

   The preflight probes `/healthz` on each candidate before anything long
   starts, publishes the one that answered for the rest of the cycle, and
   **stops the run immediately** when none does -- it never guesses an address.

5. **Validate.** `operate/Test-RunnerConfig.ps1` from the `yuruna` folder.

## The automation model

The driver builds the design topology
([plan/design/01-overview.md](../plan/design/01-overview.md)) and runs every
scenario against the same `amisad-core` -- each scenario's opening restore of
the `amisad-core` snapshot **is** its state reset, so scenarios stay
independent without per-scenario VMs. Hostnames are set with the framework's
`hostname` variable; each VM's admin is `<hostname>-admin`
([usernames.md](usernames.md)).

```
[0] cleanup        remove every amisad lab VM (current and legacy names)
                      and any leftover test-* VMs with their storage dirs;
                      resolve the stash service (pinned or
                      discovered), verify /healthz,
                      and publish the address -- no stash, no run.
[1] amisad-build   start.guest -> build tools -> snapshot; compile run
                      uploads amisad-<arch>-binaries.tgz to the stash service
                      and records its SHA-256 for the deploy to verify;
                      VM stopped afterwards.
[2] amisad-edge-a  start.guest -> IP reporter -> snapshot.
    amisad-edge-b  (provisioned one at a time: first-login OCR is only
                      reliable with no other lab VM running)
[3] amisad-core    start.guest -> k8s + PostgreSQL + NATS (snapshot
                      amisad-core-k8s) -> binaries from the stash, deploy
                      10 services (ledger, seller and resource
                      on PostgreSQL), add
                      maya/elena/tom/priya/marcel/kai/pat/alex/sam/dana/ingrid
                      and generate the core->edge demo keypair INSIDE this
                      VM -> snapshot amisad-core.
[4] both edges started; each reports its IP to the host service.
[4b] the PUBLIC half of amisad-core's demo key is written into both edges'
                      authorized_keys over the harness SSH channel, and
                      amisad-core's login to each is proved.
[5] scenarios in order, each: restore amisad-core -> drive over SSH
    (ssh_wait_ready + ssh_fetch_and_execute; no OCR, so live edge VMs cannot
    disturb it) -> check every target verification point. slice-runtime runs on amisad-edge-a
    (s004 also on amisad-edge-b, with attested region identity).
```

After `start.guest`'s one OCR-driven first login per VM, everything runs over
SSH with the harness key and passwordless sudo.

Both host entrypoints use the same edge admission helper: start both edges before
waiting and require a fresh, valid IP address file from each. A missing file or failed
start stops the run before scenarios. See the
[host orchestration constraints](https://yuruna.link/42010605-0006) and
[download trust boundary](https://yuruna.link/42010605-0008).

## Run

From `pwsh` -- on a Hyper-V host it must be **elevated** (KVM and UTM drive the
hypervisor as the invoking user, so they need no elevation; the driver asserts
whichever applies to the detected host before it touches a VM):

```powershell
pwsh poc/build/Invoke-AmisAdScenarioSuite.ps1 -skip_pre_cycle_config_check
```

`Invoke-AmisAdScenarioSuite.ps1` removes all amisad lab VMs and the `test-*` VMs
of previous runs for a clean start. It finds the stash service. If no stash service is available,
it stops immediately (see [one-time setup](#one-time-setup) step 4). It builds the
topology and gives the public demo key of amisad-core to the edges (see
[usernames.md](usernames.md#core-edge-access)). Then it runs the scenarios of its
list in sequence. Green ends with `ALL SCENARIOS PASSED`,
leaving `amisad-core` and both edge VMs live as the demo environment.

The stage logs go to `amisad-tests` in the `work/tmp` folder of the Yuruna data folder.
To use a different folder, use `-log_dir`. To monitor the progress, open
`http://localhost:8080/status/`. Expect ~15 min for the build, ~15 min per
edge, ~20 min for the cluster VM, and a few minutes per scenario.

**Headless runs.** On a Hyper-V host, an active display is necessary for the GUI
keystrokes of the first login. For unattended runs, use the virtual display of the
framework. Set its variable one time:
`[Environment]::SetEnvironmentVariable('YURUNA_VIRTUAL_DISPLAY','1','User')`.
If you do not use it, keep a console or RDP session active on the host during the
installation.

**Repo delivery.** Guests fetch the project source archive (`/yuruna-project-archive.tar.gz`)
from the host service. The archive contains HEAD of the project clone in the `work/project` folder
of the Yuruna data folder. The archive root contains `poc/`, `test/`, and the other project files. The
runner clones the project from `repositories.project_url`. The archive does not
include uncommitted edits.

Both the [compile script](test/ubuntu.server.24/ubuntu.server.24.amisad-build.compile.sh)
and the [deploy script](test/ubuntu.server.24/ubuntu.server.24.amisad-core.deploy.sh)
use this endpoint, and verify what it returns before extracting it (see
[Verified nested downloads](#verified-nested-downloads)). The production path (kept for later) git-clones with the
vault PAT in a `sensitive: true` step.

**Durable stores.** The db step provisions the `amisad` database with the
application database role `amisad`, which it creates without a password, opens
`listen_addresses`/pg_hba to the pod and node networks, and grants SELECT and
INSERT on the three append-only ledger tables, with no UPDATE or DELETE grant.
It also grants SELECT, INSERT, and UPDATE on
`ledger.settlement_instructions`. The same
application database role receives SELECT, INSERT, and UPDATE on `seller.offers`, `seller.orders`,
and `seller.inventory`; inventory access is required during seller startup as
well as during stock updates. It also receives SELECT, INSERT, and UPDATE on
`resource.allocation_policies`, which resource-svc reads at startup and upserts
when a policy is set.

`deploy.sh` gives the role a new password on every build (48 hex characters,
so it fits in a URL): psql reads it on standard input with statement logging
turned off, and only the Secret `amisad-database` keeps it. `deploy.sh` passes
`DATABASE_URL` (node IP:5432) to ledger-svc, seller-svc, and resource-svc via
the `database_url` helm value, written with `$(AMISAD_DB_PASSWORD)` and
`$(NODE_IP)`, and names the Secret in the `database_password_secret` value, so
each pod builds the URL when it starts and neither the Helm release nor the
Deployment holds the password; writes go to PostgreSQL first, and pods reload
state on start. s001 asserts the rows
landed and that a `kubectl rollout restart` reloads verifying chains and the
settled order.

Other scenarios assert these results:

- s002: the row of the booked appointment.
- s003: the six rows of the consent chain (grant, revoke and grant again) and one use for
  each match. No use is inside the revocation window.
- s004: all twelve attestation rows.
- s005: the boosted settlement with 5 parties.
- s006: the consent rows for the grant and the revocation of the mandate, and the two
  mandate uses (within the per-item limit, then after an approval).
- s007: the offer is not in the catalog after a delta sets its stock to zero.
- s008: the compensating adjustment entries, the disclosure grant and its one use.
- s010: the independent certification in four dimensions and the location of the tamper.

If `database_url` is empty (the chart default), a service keeps its data in memory.
`cargo test` and the skeleton services use this mode.

**Ledger write token.** `deploy.sh`'s `amisad_publish_ledger_write_token`, run
right after the database password, makes a 64-hex token for each build and
publishes it only as Secret `amisad/amisad-ledger-write` (key `token`; the old
one is deleted, the new one created from standard input). The ledger-svc,
fabric-coordinator, seller-svc and platform-svc charts read it into
`LEDGER_WRITE_TOKEN` (`ledger_write_secret`). ledger-svc answers any POST without
`Authorization: Bearer <token>` with 401 `write_token_required`; GETs stay open.
`test/amisad-scenario.sh` reads the Secret on `amisad-core` and pipes the token
into the edge's SSH standard input, where the start command reads it into
slice-runtime's environment; the single-VM fallback does the same locally. s008
and s010 refund through platform-svc's `POST /v1/support/cases/refund`. Services
started without the variable, as `cargo test` and most contract cases do, keep
appends open; the contract cases for the token start ledger-svc with one.

Existing `amisad-core-k8s` and `amisad-core` snapshots created before the inventory
and policy grants must be rebuilt or repaired before reuse. The normal end-to-end cycle
removes and rebuilds these VMs automatically. For a retained lab, apply the current
`db/schema.sql` as the database administrator, then run this in the `amisad`
database. Recapture the repaired infrastructure snapshot and rebuild the deployed
`amisad-core` snapshot from it; for a running deployed VM, restart seller after
applying the grants. resource-svc reads the policy table once a deploy passes it
`database_url`.

```sql
GRANT SELECT, INSERT, UPDATE ON seller.inventory TO amisad;
GRANT USAGE ON SCHEMA resource TO amisad;
GRANT SELECT, INSERT, UPDATE ON resource.allocation_policies TO amisad;
```

## Verified nested downloads

The framework verifies the script a sequence launches against a SHA-256 the host
types into the launch command, over SSH, never against anything the download
itself carries. That protects the launched script and nothing it fetches
afterwards. The guest scripts here also get these files from the host service and
the stash service through HTTP without encryption:

- a source archive of the project, which they extract and build
- an SQL file, which they run as the `postgres` superuser
- a binary archive for one architecture, from which they make images that run as root

The program that sends a file controls the contents of that file. So every such input is checked
against a SHA-256 carried by the **same launch command** (the `command:` of the
`ssh_fetch_and_execute` step), computed on the host at step time, and **before** it
is extracted, installed or executed.

The digest is the trust boundary. The host service supplies only HTTP.
Thus, a more secure transport is not available.

| Input | Script | Variable in the launch command | Where the host gets it |
| --- | --- | --- | --- |
| Project source archive | compile, deploy | `AMISAD_PROJECT_ARCHIVE_SHA256` | `${ext:digest.GetArchiveSha256(project)}`: the host service is asked for the tarball over loopback and the bytes it answers are hashed. |
| `poc/db/schema.sql` | db | `AMISAD_SCHEMA_SHA256` | `${ext:digest.GetFileSha256(data/work/project/poc/db/schema.sql)}`: the file the service serves. |
| Architecture-specific binary archive | deploy | `AMISAD_BINARIES_SHA256` | `${ext:digest.GetPublishedSha256(amisad-binaries)}`: right after the build uploads, the compile sequence's `call_extension` step asks the **build VM** for the SHA-256 of the file it built, over the harness SSH channel. |

Each script verifies, deletes the download on a mismatch, and fails closed with
exit 7 and a message naming the variable when the digest is **absent** -- an empty
value means the host could not compute it (its warning is in the host log) or the
script was started by hand. A hand run that has no digest can set
`AMISAD_ALLOW_UNVERIFIED=1`: the download is then used as it arrived and a warning
banner says so. No sequence sets it, a wrong digest is still refused, and a
malformed one is refused even with it set. Downloads land in a private directory
(mode 0700), not loose in `/tmp`, and the schema reaches `psql` on stdin, so
another local user cannot swap a file between its check and its use.

**The archive digest is of the exact bytes the service serves.** The tarball is
cut on demand from the project clone's HEAD, with two sidecars carrying the origin
and the commit. A re-cut of one commit is byte-identical -- tar entries carry the
commit time and fixed ownership, and the gzip header has no timestamp, which the
framework's archive suite holds -- and the service also keeps what it cut per
commit, so the download that follows the hash gets the bytes that were hashed.
If HEAD of the project clone changes between the 2 operations, the guest does not accept the download.
For example, a `git pull` in the project clone during the step changes HEAD. Then do the step again.

**The architecture-specific binary archive is selected by digest, not by recency.** The stash is shared
by the whole lab, so another pass or host can upload the same label after this
pass's build. The deploy script looks back through the ten newest uploads for the
one whose SHA-256 is the build's, so an upload altered or replaced on its way
through the stash is refused, and a busy lab does not hand one pass another pass's
binaries.

**Upstream releases are pinned, not trusted by transport.** `rustup-init` (a named
release, instead of piping the rustup.rs installer into `sh`), `bazelisk` (a named
release, instead of whatever `latest` is on the day) and the NATS server tarball
are downloaded from their publishers and then executed or installed as root. Each is
checked against the publisher's own SHA-256, pinned in the script that fetches it:
the `.sha256` beside each `rustup-init`, the digest GitHub shows on each bazelisk
release asset, and the `SHA256SUMS` of the NATS release. The pins live in a script
the framework verified against the digest the host typed into the launch command,
so they are exactly as trustworthy as the script. To bump a version, change it and
its digests together.

`test/download_contracts.py` and `test/nats_installer_contracts.py` hold all of
this: the helper copies stay identical, each script verifies before it extracts, the
launch commands carry every variable their script reads, and a download that does
not match is refused and removed.

`test/workload_contracts.py` holds every namespace deletion in the localhost
workload files to a `--timeout`, so a namespace stuck in `Terminating` cannot
hold the lane.

**Deliberately not covered:**

- `apt-get install`, `cargo` (with the committed `Cargo.lock`) and `npm` (with
  `package-lock.json`): the package managers verify signed indexes or lockfile
  hashes themselves.
- Bazel's module and toolchain archives: Bazel verifies them against the
  registry's integrity hashes.
- The container base images pulled during `docker build` (`rust:*-slim` and the
  distroless runtime base): referenced by tag, not by digest. The images that run
  the ten services are built locally from the verified binaries.

<a id="project-archive-helper"></a>

## Project archive publisher

[build/Publish-ProjectArchive.ps1](build/Publish-ProjectArchive.ps1) writes the committed HEAD of this checkout
to `project-poc.tar.gz` in the `work/transfer/archive` folder of the Yuruna data folder.
The data folder is `<yuruna-root>/data`, or `<yuruna-root>/data.nosync` on macOS.
The host service does not give this file. It is a local file for a manual copy.

After a commit, run the script again. The archive does not contain changes without a commit.
The guest scripts use the project archive endpoint above. Normal test and demo runs do not use this script.

## Snapshot page-cache flush

Guest steps that end in a snapshot finish with `sync`. The host freezes the
VM's disk for the snapshot as soon as the step exits, and it does not ask the
guest to write back first; whatever is still in the page cache at that
instant is not in the snapshot. The failure is silent and deferred --
the file stays readable for the rest of the SSH session and is missing only
once the snapshot is restored -- so it surfaces far from its cause, in
whichever later sequence first needs the lost write: a dropped tool is a bare
"command not found", a dropped service binary or unit file means a restored
VM whose dependents start against a service that is not there, and a dropped
`/etc/shadow` rewrite leaves users whose logins accept only their old
passwords. Large, recently written files are lost first: an 8 MB binary
installed as a script's last action has not aged past the file system's
writeback interval, while the small files written seconds earlier have. The
guest scripts flush at the end of their own runs; a sequence whose last write
rides an inline `ssh_exec` (which has no such tail) adds an explicit `sync`
step before the snapshot instead.

## Stash artifact naming

The compile step packs the release binaries as `amisad-<arch>-binaries.tgz`
(`<arch>` from `uname -m`) and the deploy step downloads only the label
matching its own architecture. The stash is one shared service for the whole
lab, so the artifact name has to say which machine code it holds: were every
host to upload under one label, the newest upload would answer every request,
and a guest handed another architecture's build gets binaries its kernel
cannot run -- every pod then dies with "exec format error" and the deploy only
reports a rollout timeout, far from the cause.

The architecture sits in the middle of the name on purpose. The stash matches
filenames by substring, so a host still asking for the bare `amisad-binaries`
label would keep matching a trailing `amisad-binaries-<arch>` form and stay
exposed; it cannot match `amisad-<arch>-binaries`. Hosts adopt the
architecture-qualified label at their own pace without ever being handed a
foreign build.

## Adding a scenario

1. Implement the guest run script under `poc/test/ubuntu.server.24/`
   (`ubuntu.server.24.amisad-core.sNNN.<word>.sh`) and the sequence under
   `poc/test/`. Start from the s001-s004 set: chain to
   `...amisad-core.deploy`, `requires_snapshot`/`load_disk_snapshot`
   `amisad-core`, `username: amisad-core-admin`, `hostname: amisad-core`.
   `component:` is a single `retry` block -- `load_disk_snapshot`,
   `ssh_wait_ready`, then `ssh_fetch_and_execute` of
   `...amisad-core.ready.sh`, which restarts the deployed services onto pods
   that exist now and waits for every NodePort to answer. `workload:` is
   `ssh_fetch_and_execute` of the scenario script plus `save_system_diagnostic`,
   outside the retry on purpose: putting the cluster in position is
   idempotent and worth a second attempt, while a scenario that passes only
   on a replay is reporting a defect. The scenario script therefore assumes a
   live cluster and starts at its first call -- no readiness gate of its own.
2. Add the sequence name to the `$scenarios` list in
   `poc/build/Invoke-AmisAdScenarioSuite.ps1`. Add an `InvokeTestSequence` step
   with this name to `test/amisad.end-to-end.yml`.
3. Both edges are started by the driver and stay live; resolve either from
   its IP address file on the host service (see the s004 script).
4. Update [usernames.md](usernames.md) and this file if the pattern changes.

## Focused recovery and packaging checks

After `cargo build --workspace --locked`, run `python3 test/service_contracts.py`
and `python3 test/check_messages.py`. For durable inventory, settlement, and policy recovery,
apply `db/schema.sql` to a disposable PostgreSQL database, set
`AMISAD_TEST_DATABASE_URL`, and run `python3 test/service_contracts.py DurableContracts`.
These tests create records and restart their own local service processes.

`python3 test/build_contracts.py`, `python3 test/nats_installer_contracts.py`, and
`pwsh test/Invoke-AmisAdHostContractTest.ps1` use disposable paths and native command fixtures;
they do not modify the host firewall, install system services, or deploy VMs.
Run `python3 test/bash_contracts.py -v`, `python3 test/cluster_ready_contracts.py -v`,
`python3 test/database_secret_contracts.py -v`, `python3 test/image_import_contracts.py -v`,
and `python3 test/slice_runtime_stop_contracts.py -v`
for restored-cluster readiness, the per-build credentials, thin-image
delivery, and edge slice-runtime stop and start checks. They cover bounded API and NodePort requests,
current-boot Flannel evidence, proxy bypass, retry recovery, a role password
that reaches psql and its Secret only on standard input, a ledger write token
that reaches its Secret and the edge only on standard input, no fixed database
password in any tracked file, and failures before
Helm can deploy an image that was not imported. Readiness still requires every
deployment rollout and all ten NodePorts; each startup or HTTP gate keeps its
300-second allowance. The repository's `test/AmisAd.Regression.Tests.ps1` gate also
runs all five suites. They require Python 3 and usable Bash; a bounded private
file system probe skips absent or incompatible shell launchers. The probe checks
paths with spaces, extensionless command fixtures, and the required POSIX tools.
Real HTTP cases also require
curl and isolated loopback sockets. Real API-client cases use kubectl, and their
private authentication fixture uses OpenSSL. Missing tools skip the relevant cases.
Run `flutter test` and `flutter analyze` in `components/apps/buyer-flutter` for
request-deadline, navigation/disposal, and stale-response checks.

Scenario HTTP diagnostics, edge lookup, and the slice-runtime start (delivery to
the edge, the gated single-VM fallback, and the health wait) are shared in
`test/amisad-scenario.sh`, loaded from the extracted project archive. `build/Publish-ProjectArchive.ps1`
is the project archive publisher.
Seller, ledger, and resource compile the database-specific `amisad-common/src/database.rs`
module directly; the common library itself remains std-only. SQL errors return
503 `store_unavailable` without terminating a live connection; a closed
connection exits for restart.
`test/database_policy_contracts.py` verifies both against a disposable PostgreSQL
database selected by `DATABASE_POLICY_URL` (never use an existing lab database).
Run it with an administrative connection to a disposable PostgreSQL cluster and
`PSQL` pointing to `psql` if it is outside PATH. Its provisioning regression applies
`db/schema.sql` and the actual grant block from the guest db script in a rolled-back
transaction, then exercises inventory reads and writes and an allocation policy
upsert as the non-superuser `amisad` role and verifies that ledger UPDATE/DELETE remain forbidden. Run that
check alone with:

```bash
python3 test/database_policy_contracts.py DatabasePolicy.test_provisioned_inventory_permissions -v
```

The SPA provides unknown-route recovery in English, Portuguese, Chinese, and
Hebrew. The machine translations are pending review and come with source hashes in
`messages.provenance.json`; `python3 test/check_messages.py` checks completeness,
unused keys, and staleness. `node test/low_browser_contracts.cjs` tests the built SPA
in Chrome through the DevTools protocol, with Node built-ins only; `CHROME_PATH` selects the browser.

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026 by Alisson Sol et al.
