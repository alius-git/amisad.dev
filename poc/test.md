# AmisAd POC -- test automation

The automatic test prepares the lab without existing VMs.
It runs each scenario in sequence.
For a manual demonstration, see [demo.md](demo.md).

## Native service contract checks

From `poc/`, run the commands in sequence.

- `cargo build --workspace --locked`
- `cargo test --workspace --locked`
- `python3 test/check_messages.py`
- `python3 test/service_contracts.py -v`.

If the binaries are outside `target/debug`, set `AMISAD_BIN_DIR` before the tests.
The tests start separate processes and stubs on the loopback interface.
The deadline test takes approximately 20 seconds.
These tests need no VM or temporary commit.

`cargo test` uses a local sender for the abort test.
Run `python3 test/slice_runtime_http_contracts.py -v` to test the production binary.
The binary sends eight HTTP requests to separate ledger and telemetry services.
The tests include successful responses and errors.
After an abort, the envelope must stay closed.
There must be no record of a match or shortlist.

With `ADVERTISE_URL`, the runtime registers with resource-svc for a 30-second lease.
It registers again to renew the lease.
Without `ADVERTISE_URL`, the lifecycle tests receive only telemetry.
Only requests to write to the ledger include the ledger token.

Run `python3 test/http_shutdown_contracts.py -v` for the [HTTP tests](test/http_shutdown_contracts.py).
The tests use `rustc` to compile a fixture in a temporary folder with only the standard library.
Use `RUSTC` to select a compiler.
To use an existing binary, set `AMISAD_LIFECYCLE_BINARY`.

The usual HTTP tests also run on Windows.
The endpoints `/health` and `/version` respond while a handler operates.
A client that stops during a request does not delay other requests.
A panic in a handler stops the process with status 101.
Each response has an `X-Request-Id` that the error body repeats as `correlation_id`.
The handler sends the same ID with outbound requests.

On Unix, SIGTERM stops new requests.
The service completes the active write and response.
A request that did not start gets HTTP 503 (`service_stopping`).
The service removes its state and keeps the journal across a restart.

On Linux, the tests also examine PID 1 in private `unshare` namespaces.
If the user cannot create a namespace, these tests do not run.
The services keep their deadlines, the Kubernetes time limit for termination and the `Recreate` policy for one writer.

On Windows, the MSVC toolchain for Rust uses the Microsoft linker.
The `link.exe` file from Git for Windows cannot link the fixture.
If you have the GNU toolchain for Rust, use this command for one run.
The command keeps the default toolchain and the environment of the caller.

```powershell
rustup run stable-x86_64-pc-windows-gnu python test/http_shutdown_contracts.py -v
```

**CAUTION**

Do not use the demonstration database for recovery tests.
The tests write offers, instructions, orders, refunds and an allocation policy.
They also restart the services.

1. For each run, initialize a new empty PostgreSQL database with `db/schema.sql`.
2. Set `AMISAD_TEST_DATABASE_URL` to the URL of this database.
3. Run `python3 test/service_contracts.py DurableContracts -v`.

One test uses `psql` to write a policy with unreadable regions because the API rejects the policy.
If `psql` is missing from PATH, the report identifies the test that did not run.
The regular suite uses memory storage independently of `DATABASE_URL`.

These tests do not cover Kubernetes, Bazel runfiles or the specified toolchain for container images.
Use the VM scenarios for the lab tests.

## One-time setup

1. **Install the framework.** Use the command for your operating system in `install/README.md` in the Yuruna repository.
   The command installs dependencies and copies the framework to `~/git/yuruna` (`%USERPROFILE%\git\yuruna` on Windows).

2. **Select the project.** If the installer did not start setup, run this command from the `yuruna` folder.

   ```powershell
   pwsh install/Invoke-YurunaSetup.ps1
   ```

   Setup makes `host/config/current/test.config.yml` in the data folder from a template.
   Only the owner has access.
   Edit the current copy.

   - Set `repositories.project_url` to `https://github.com/alius-git/amisad.dev.git` or a local clone path.
     The runner finds sequences in `poc/test/`.
   - If the guest needs a private repository, use a GitHub personal access token with read access.
     Run these commands on the host.
     Then set `repositories.git_hub_token` to `vault:github-token`.

     ```powershell
     Import-Module ./framework/runner/extension/authentication/default.psm1
     Write-Host 'Set the GitHub token for github-token'
     Set-Password -username github-token -new_password (Read-Host -MaskInput 'Password')
     ```

     Git on the host does not use this key. For a private repository, set the environment
     variable `GH_TOKEN` on the host or run `gh auth login`.
   - The runner uses `test/test.runner.yml` in this repository for the plan (`amisad.end-to-end`).
     If the file gives no plan, the runner uses `guest_sequence`.

3. **Prepare the vault.** Use only letters and digits in each password.
   For an existing lab, keep only new accounts in the list.
   The commands replace the passwords for all accounts in the list.
   From the `yuruna` folder, run these commands in `pwsh`.

   ```powershell
   Import-Module ./framework/runner/extension/authentication/default.psm1
   $accounts = @(
       'amisad-build-admin', 'amisad-core-admin', 'amisad-edge-a-admin', 'amisad-edge-b-admin',
       'maya', 'elena', 'tom', 'priya', 'marcel', 'kai', 'pat', 'alex', 'sam', 'dana', 'ingrid'
   )
   foreach ($username in $accounts) {
       Write-Host "Set the vault password for $username"
       Set-Password -username $username -new_password (Read-Host -MaskInput 'Password')
   }
   ```

   Only the production clone uses the guest token.
   For that configuration, run these commands.

   ```powershell
   Set-UserVaultKey -logical_user amisad-pat -vault_key amisad-pat
   Write-Host 'Set the GitHub token for amisad-pat'
   Set-Password -username amisad-pat -new_password (Read-Host -MaskInput 'Password')
   ```

   Git ignores the local vault file.
   Before the first run, add each new user to the vault.
   See [usernames.md](usernames.md) for the account requirements.

4. **Select a stash service.** The build VM `amisad-build` uploads the binaries to the service.
   The cluster VM `amisad-core` downloads them.
   The project has no default address.
   Use one of these methods.

   - From the `yuruna` folder, run `operate/service/Start-StashVM.ps1` on this host.
   - Join a pool with a stash service.
     The service gives its address to the pool aggregator.
     The host reads the address through the existing proxy configuration.
   - In the shell for the suite, set `$env:YURUNA_STASH_SERVICE_HOST = '<address>'`.

   Do not run `test/Initialize-AmisAdLab.ps1` to set the address for the suite.
   This script starts provisioning immediately.
   The suite removes the lab VMs and selects the service again.
   For independent provisioning, `test/Initialize-AmisAdLab.ps1` accepts `-stash_service_host '<address>'`.

   Before provisioning, the script sends a request to `/healthz` at each applicable address.
   It supplies the first address that answers for the rest of the cycle.
   If no service answers, the script stops.

5. From the `yuruna` folder, run `operate/Test-RunnerConfig.ps1`.

## The automation model

The driver prepares the VMs that [plan/design/01-overview.md](../plan/design/01-overview.md) describes.
For each scenario, it restores the same `amisad-core` snapshot on `amisad-core`.
Thus, the scenarios have the same initial state and can use the same VMs.
The framework uses `hostname` for each VM.
The administrator for each VM is `<hostname>-admin` (see [usernames.md](usernames.md)).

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

For each VM, `start.guest` uses optical character recognition for the first login.
Subsequent operations use SSH with the test key and sudo without a password.

Both host scripts start the edge VMs before they wait for addresses.
Each edge must supply a new file with a correct IP address.
If a start fails or a file is missing, the test stops before the scenarios.
See [host requirements](https://yuruna.link/42010605-0006) and [download checks](https://yuruna.link/42010605-0008).

## Run

On a Hyper-V host, start `pwsh` with administrator permissions.
KVM and UTM use the permissions of the current user.
The script examines the permissions before it operates on a VM.

**CAUTION**

If you must keep a VM with one of these prefixes, do not run this command.
The script removes VMs with names that start with `amisad-`, `amisad.` or `test-`.
It also removes their files.

From the repository root, run this command.

```powershell
pwsh poc/build/Invoke-AmisAdScenarioSuite.ps1 -skip_pre_cycle_config_check
```

After removal, `Invoke-AmisAdScenarioSuite.ps1` looks for the stash service.
If no service is available, the script stops (see step 4 of [one-time setup](#one-time-setup)).
It prepares the lab and gives the public key of amisad-core to the edges.
See [usernames.md](usernames.md#core-edge-access).

The script runs each scenario in sequence.
After a successful run, it shows `ALL SCENARIOS PASSED`.
The cluster VM `amisad-core` and both edge VMs continue to run for the demonstration.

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

The [compile script](test/ubuntu.server.24/ubuntu.server.24.amisad-build.compile.sh) and [deploy script](test/ubuntu.server.24/ubuntu.server.24.amisad-core.deploy.sh) use this endpoint.
Before extraction, they do the [download checks](#verified-nested-downloads).
The design for production uses a Git clone with the vault token in a `sensitive: true` step.

**Database storage.** The database script creates the `amisad` database and the `amisad` role without a password.
It sets `listen_addresses` and pg_hba for the pod and node networks.
The role has SELECT and INSERT permissions on the three append-only ledger tables.
It cannot use UPDATE or DELETE on these tables.

The role has SELECT, INSERT and UPDATE permissions on the following tables.

- `ledger.settlement_instructions`
- `seller.offers`, `seller.orders` and `seller.inventory`
- `resource.allocation_policies`.

The seller service needs inventory access at startup and for stock changes.
The resource service reads the allocation policies at startup.
It adds or changes a row for each policy that a user sets.

For each build, `ubuntu.server.24.amisad-core.deploy.sh` makes a password of 48 hexadecimal characters for the role.
This length lets the password fit in a URL.
The psql client reads it on standard input with statement logs off.
Only the Secret `amisad-database` keeps the password.

The script `ubuntu.server.24.amisad-core.deploy.sh` supplies `DATABASE_URL` to ledger-svc, seller-svc and resource-svc through the Helm value `database_url`.
The value uses the node IP address, port 5432, `$(AMISAD_DB_PASSWORD)` and `$(NODE_IP)`.
The value `database_password_secret` identifies the Secret.
Each pod makes the URL at startup.
The Helm release and Deployment do not contain the password.

The services write to PostgreSQL first and read their state again at startup.
Scenario s001 examines the rows.
After `kubectl rollout restart`, it examines the chains and the settled order again.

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

**Ledger write token.** After the password operation, `ubuntu.server.24.amisad-core.deploy.sh` calls `amisad_publish_ledger_write_token`.
For each build, this function makes a token of 64 hexadecimal characters.
It deletes the previous Secret and creates `amisad/amisad-ledger-write` from standard input.
Only the key `token` in this Secret keeps the value.

The charts for ledger-svc, fabric-coordinator, seller-svc and platform-svc use `ledger_write_secret` to set `LEDGER_WRITE_TOKEN`.
Without `Authorization: Bearer <token>`, a POST to ledger-svc gives HTTP 401 (`write_token_required`).
GET requests need no token.
The script `test/amisad-scenario.sh` reads the Secret on `amisad-core`.
It sends the token through SSH on standard input to the startup command for slice-runtime.
In single-VM mode, the script does the same operation locally.

Scenarios s008 and s010 use `POST /v1/support/cases/refund` in platform-svc for refunds.
Without the variable, ledger-svc accepts writes from all callers.
This applies to `cargo test` and most contract tests.
The tests for the token start ledger-svc with a token.

**Existing snapshots.** Before you use old snapshots of `amisad-core-k8s` and `amisad-core`, examine the inventory and policy permissions.
If the permissions are missing, repair the snapshots or make new ones.
The usual cycle removes these VMs and makes new ones automatically.

To keep an existing lab, apply the current `db/schema.sql` as the database administrator.
Then run these commands in the `amisad` database.

```sql
GRANT SELECT, INSERT, UPDATE ON seller.inventory TO amisad;
GRANT USAGE ON SCHEMA resource TO amisad;
GRANT SELECT, INSERT, UPDATE ON resource.allocation_policies TO amisad;
```

Save the repaired infrastructure snapshot again.
Use it to make the deployed `amisad-core` snapshot again.
For a deployed VM in operation, restart the seller service after the permission changes.
The resource service reads the policy table when the deployment supplies `database_url`.

## Verified nested downloads

The host sends the SHA-256 digest of each script in the SSH command.
The framework compares this digest with the digest of the script before it runs.
The first check covers only the script.
The script also downloads files through HTTP without encryption from the host service and the stash service.

These files include the project archive, an SQL file and a binary archive for one architecture.
The guest builds the project.
It runs the SQL file as `postgres`.
The guest also makes container images from the binaries.
These images run as root.

Each file needs a separate check.
The host calculates the SHA-256 digest when the step starts.
It includes the digest in `command:` for the `ssh_fetch_and_execute` step.
Before extraction, installation or execution, the guest compares the calculated digest with this value.

| Input | Script | Variable in the command | Source of the digest |
| --- | --- | --- | --- |
| Project archive | Compile, deploy | `AMISAD_PROJECT_ARCHIVE_SHA256` | `${ext:digest.GetArchiveSha256(project)}` uses the bytes from the host service through the loopback interface. |
| `poc/db/schema.sql` | Database | `AMISAD_SCHEMA_SHA256` | `${ext:digest.GetFileSha256(data/work/project/poc/db/schema.sql)}` uses the file that the host service supplies. |
| Binary archive | Deploy | `AMISAD_BINARIES_SHA256` | `${ext:digest.GetPublishedSha256(amisad-binaries)}` uses the SHA-256 digest from the build VM. After the upload, `call_extension` gets it through SSH. |

By default, a missing digest causes the script to delete the download and stop with exit code 7.
The message identifies the variable.
A missing value can occur after a manual start or an error on the host.
For host errors, examine the host log.

For a manual run, `AMISAD_ALLOW_UNVERIFIED=1` lets the script use a download without a digest.
The script gives a warning.
No sequence sets this variable.
The script always rejects an incorrect or malformed digest.
It deletes a download that does not agree with the digest.

The script uses a private folder with mode 0700 for downloads.
This prevents direct access to these files in `/tmp`.
It sends the schema to `psql` on standard input.
This prevents another user from replacing a file between the check and its use.

**Project archive.** The host service makes the archive from HEAD of the project clone.
It includes files that identify the origin and commit.

For the same commit, the bytes stay the same.
The tar entries use the commit time and fixed ownership.
The gzip header has no timestamp.
The archive tests examine these properties.

The service also keeps a copy for each commit.
If HEAD changes between the 2 operations, the guest rejects the download.
For example, `git pull` can change HEAD during the step.
If this occurs, do the step again.

**Binary archive.** A different lab host can upload an archive with the same label.
The deployment script examines the ten most recent uploads for the SHA-256 digest from this build.
It rejects a different archive, including a file that changed during the transfer.

**External releases.** The installation scripts specify releases for `rustup-init`, `bazelisk` and NATS.
They do not send the rustup.rs installer to `sh` or select `latest`.
Before installation or execution as root, each script compares the file with the SHA-256 digest from the publisher.
The framework examines the script that contains these digests before it runs.

The sources are the `.sha256` file for each `rustup-init`, the GitHub release for Bazelisk and `SHA256SUMS` for NATS.
When you change a version, change its digests at the same time.

The tests in `test/download_contracts.py` and `test/nats_installer_contracts.py` compare the copies of the helper functions.
They make sure that the commands supply the necessary variables and the scripts examine each file before extraction.
They also test the rejection and removal of incorrect downloads.

The tests in `test/workload_contracts.py` examine the local workloads.
Each namespace deletion has a `--timeout` so a namespace in `Terminating` cannot prevent further tests.

**Other downloads.** These checks do not include the following operations.

- The package managers for `apt-get install`, `cargo` and `npm` examine signed indexes or hashes in `Cargo.lock` and `package-lock.json`.
- Bazel compares the module and toolchain archives with the hashes from the registry.
- The command `docker build` uses tags for `rust:*-slim` and the distroless base image.
  These tags can change.
  The guest makes the images for the ten services locally with the binaries that passed the checks.

<a id="project-archive-helper"></a>

## Project archive publisher

[build/Publish-ProjectArchive.ps1](build/Publish-ProjectArchive.ps1) writes the committed HEAD of this checkout
to `project-poc.tar.gz` in the `work/transfer/archive` folder of the Yuruna data folder.
The data folder is `<yuruna-root>/data`, or `<yuruna-root>/data.nosync` on macOS.
The host service does not give this file. It is a local file for a manual copy.

After a commit, run the script again. The archive does not contain changes without a commit.
The guest scripts use the project archive endpoint above. Normal test and demo runs do not use this script.

## Snapshot page-cache flush

Before a snapshot, the guest scripts run `sync`.
When the step ends, the host stops disk changes immediately for the snapshot.
It does not tell the guest to write the page cache first.
Data in the cache can be missing from the snapshot.

A file can stay available during the SSH session and disappear after a restore.
A missing tool gives "command not found".
A missing binary or unit file prevents a service from starting.
If the snapshot lacks a change to `/etc/shadow`, only the previous passwords operate.

Large files that the system wrote last have the highest risk.
For example, an 8 MB binary can stay in the cache after smaller files reach the disk.
If the last write uses an inline `ssh_exec` command, the sequence adds a `sync` step before the snapshot.

## Stash artifact naming

The compile step makes `amisad-<arch>-binaries.tgz`.
The value of `<arch>` comes from `uname -m`.
The deployment script requests only the label for its architecture.
All hosts share one stash service.
A binary for a different architecture can give "exec format error" in each pod.
The deployment can then stop at the time limit without the original error.

The service finds labels by substring.
An older request for `amisad-binaries` can also find `amisad-binaries-<arch>`.
It cannot find `amisad-<arch>-binaries`.
Thus, hosts can change to the new labels independently.

## Adding a scenario

1. Put the guest script `ubuntu.server.24.amisad-core.sNNN.<word>.sh` in `poc/test/ubuntu.server.24/`.
   Put the sequence in `poc/test/`.
   Use scenarios s001 to s004 as examples.
   Specify `workload.guest.ubuntu.server.24.amisad-core.deploy` as the prerequisite.
   Use `amisad-core` for `requires_snapshot` and `load_disk_snapshot`.
   Set `username: amisad-core-admin` and `hostname: amisad-core`.

   In `component:`, use one `retry` block.
   Start with `load_disk_snapshot`.
   Then use `ssh_wait_ready`.
   Use `ssh_fetch_and_execute` for `ubuntu.server.24.amisad-core.ready.sh`.
   This script restarts the services on the current pods and waits for all NodePorts.

   Keep `workload:` outside the retry block.
   Use `ssh_fetch_and_execute` for the scenario script.
   Then use `save_system_diagnostic`.
   You can repeat the cluster preparation safely.
   A second attempt at a scenario can hide an error.
   The scenario starts with the first call to the prepared cluster.

2. Add the sequence name to `$scenarios` in `poc/build/Invoke-AmisAdScenarioSuite.ps1`.
   Add an `InvokeTestSequence` step with this name to `test/amisad.end-to-end.yml`.
3. Get each edge address from its IP address file on the host service (see s004).
   The driver starts both edges and keeps them in operation.
4. If the procedure changes, update [usernames.md](usernames.md) and this file.

## Focused recovery and packaging checks

From the proof of concept folder, run `cargo build --workspace --locked`.
Then run `python3 test/service_contracts.py`.
Run `python3 test/check_messages.py`.

For recovery tests, apply `db/schema.sql` to a new temporary PostgreSQL database.
Set `AMISAD_TEST_DATABASE_URL` to the database URL.
Run `python3 test/service_contracts.py DurableContracts`.
These tests write records and restart their own services.

The tests in this list use temporary paths and command fixtures.
They do not change the host firewall, install system services or deploy VMs.

- `python3 test/build_contracts.py`
- `python3 test/nats_installer_contracts.py`
- `pwsh test/Invoke-AmisAdHostContractTest.ps1`.

The next five suites also run in `test/AmisAd.Regression.Tests.ps1`.

- `python3 test/bash_contracts.py -v` examines Bash operations.
- `python3 test/cluster_ready_contracts.py -v` examines the cluster after a restore.
- `python3 test/database_secret_contracts.py -v` examines credentials for each build.
- `python3 test/image_import_contracts.py -v` examines image delivery.
- `python3 test/slice_runtime_stop_contracts.py -v` examines the stop and start of slice-runtime on an edge.

These tests include time limits on API and NodePort requests, Flannel data for the current boot, proxy bypass and retries.
All deployments and all ten NodePorts must be ready.
Each startup or HTTP check has a 300-second limit.

The role password goes to psql and its Secret only on standard input.
The ledger token goes to its Secret and the edge only on standard input.
The tests also look for fixed database passwords in files that Git tracks.
If an image import fails, the deployment must stop before Helm uses the image.

The suites need Python 3 and Bash.
A probe with a time limit uses a private folder to examine paths with spaces, commands without extensions and POSIX tools.
The probe excludes missing or incompatible shells.
HTTP tests also need curl and separate loopback sockets.
The API tests use kubectl and an authentication fixture with OpenSSL.
If a tool is missing, the applicable tests do not run.

In `components/apps/buyer-flutter`, run `flutter test`.
Then run `flutter analyze`.
These checks include deadlines, navigation, disposal and old responses.

The project archive contains `test/amisad-scenario.sh`.
This script supplies the HTTP diagnostics and finds the edge.
It also delivers slice-runtime, controls the single-VM option and waits for the health response.
The publisher is `build/Publish-ProjectArchive.ps1`.

The seller, ledger and resource services compile `amisad-common/src/database.rs` directly.
The common library uses only the standard library.
An SQL error gives HTTP 503 (`store_unavailable`) and keeps an open connection.
A closed connection causes the process to stop for a restart.

**CAUTION**

Do not use an existing lab database for `test/database_policy_contracts.py`.
The full suite changes table names and closes service connections.

Set `DATABASE_POLICY_URL` to an administrator connection for a temporary PostgreSQL cluster.
If `psql` is outside PATH, use `PSQL` to specify its path.

The permissions test applies `db/schema.sql` and the permissions from the database script in the guest.
It cancels the transaction after the test.
It uses the `amisad` role without administrator permissions to read and write inventory and update an allocation policy.
It also makes sure that the role cannot use UPDATE or DELETE on the ledgers.

To run only this check, use this command.

```bash
python3 test/database_policy_contracts.py DatabasePolicy.test_provisioned_inventory_permissions -v
```

For the full suite, build the services first.
The services read the tables at startup.
From `poc/`, load the schema into the temporary database before you run the tests.

```bash
"${PSQL:-psql}" "$DATABASE_POLICY_URL" -v ON_ERROR_STOP=1 -f db/schema.sql
python3 test/database_policy_contracts.py -v
```

The web application gives a recovery page for unknown routes in English, Portuguese, Chinese and Hebrew.
The machine translations need review.
The file `messages.provenance.json` contains the source hashes.
The command `python3 test/check_messages.py` finds missing, unused and old messages.

Use `node test/low_browser_contracts.cjs` to test the application in Chrome through the DevTools protocol.
The tests use only Node.js modules that come with Node.js.
Use `CHROME_PATH` to select the browser.

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026-2027 by Alisson Sol et al.
