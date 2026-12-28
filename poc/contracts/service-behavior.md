# Service behavior and recovery

The POC services share a small HTTP server. Aggregate request lines and headers
are limited to 32 KiB, bodies to 1 MiB, and the whole request read to 20 seconds.
Oversized requests return 413, malformed framing returns 400, and an expired read
returns 408. Duplicate Content-Length and Transfer-Encoding are rejected. Bodies
must be UTF-8. JSON allows at most 64 nested containers and rejects duplicate keys,
unescaped control characters, invalid surrogate escapes, leading-zero integers,
and incomplete fractions/exponents. Invalid JSON uses the localized `invalid_request`
problem response. Responses have a five-second write timeout.

Each connection is read and answered on its own thread, at most 32 at a time;
further connections wait in the listen backlog. `/health` and `/version` answer
without the service state, so they respond while a handler runs or a client
stalls mid-request. Every other request starts its handler only after it has
fully arrived, and each service runs one handler at a time under its state lock,
so service state keeps a single writer. Handlers see every request header in
arrival order and look names up ignoring ASCII case. After SIGTERM, running
handlers finish and answer, and requests that have not started answer 503
`service_stopping`. A handler panic exits the process with status 101.

`/health` answers 503 `service_stalled` once the running handler has gone 120
seconds without starting or finishing an outbound call through the shared client;
a handler that makes no call counts from its start. Only the handler's own calls
count as progress. Calls from other threads, such as slice-runtime's lease
renewal or seller-svc's event resends, do not, so they cannot hide a wedged
handler.

The shared client stops an outbound call after 52 seconds. The time to
find the address of the peer is not part of that limit. Thus the 120-second limit
finds a handler wedged in other work, such as one blocked in a database call on a
half-open connection. It fires for any handler that spends 120 seconds without an
outbound call, however, including one busy with a slow database statement. The charts'
liveness probe reads `/health`, so Kubernetes then restarts the service.

## Ownership and retries

- For the offer catalog and inventory, the connector uses the tenant from the grant.
  If the tenant is different, the gateway rejects the offer catalog before it sends the offers.
  An update cannot change the tenant of an offer. The same limit applies in SQL.
  Only the lab uses the internal API for `seller-svc`.
  Some internal endpoints do not use authentication.
- For an inventory update, send `tenant`, `offer_id`, and `stock` to `seller-svc`.
  The field `delta_ts` gives the **inventory source version** for the offer.
  This number must be 0 or more. If the field is missing, the version is 0.
  The connector sends this number without a change.
- If the version and stock are the same, the service accepts the update again (HTTP 200).
  If the version is less than the last version, the service rejects the update (HTTP 409, `inventory_conflict`).
  If the stock changes without an increase in version, the service gives the same error.
  The stock does not change after an error.
- With `DATABASE_URL`, the service saves the stock and version together in `seller.inventory`.
  After a restart, the service reads these 2 values from this table.
  Before you restart `seller-svc` after an upgrade, run `db/schema.sql` to add the table.
- An instruction replay with identical match ID, value, and splits returns 200;
  conflicting contents return 409. Order creation behaves the same way for the
  match ID, offer, tenant, need context, and appointment. A new write returns 201.
- Manual booking retains its deterministic match ID. Retrying after failure between
  the instruction and order resumes these writes. A completed identical booking
  returns 200 without another notification or attribution. A different selection
  on that completed handle returns 409. Shortlists and completed response caches
  remain in memory; coordinator restart still loses those handles. Instructions
  and orders survive restart when their services use `DATABASE_URL`.
- A delegated approval stays held until its commit succeeds. A failed commit
  answers 502 or 503 and keeps the hold, so the principal can approve again:
  each attempt records one mandate use, and the retry resumes the settlement
  instruction and order writes, whose identical replays answer 200. A committed
  approval leaves the held list, so approving it again answers 404
  `held_match_not_found`; revoking the mandate drops its holds. Holds stay in
  memory, like shortlists. Every delegated need is dispatched with policy
  `manual`, so the environment returns a shortlist and the coordinator decides
  commit or hold against the mandate's per-item limit. A match record that comes back anyway
  answers 502 `manual_dispatch_ignored` with no consent use or order recorded,
  which leaves the environment's own instruction for the auditor to report as
  unbacked. Approving a held match whose mandate no longer covers it -- the
  mandate expired, or was re-granted for another category -- answers 403
  `mandate_not_valid` with no mandate use, instruction or order recorded, and
  the match stays pending approval. The per-item limit is not checked again
  because Maya can approve matches that exceed it. The approval executes under the
  mandate and records a mandate use. If the mandate does not include the match, the
  auditor counts this use as a violation. The scope check is the same as for the resume
  of a commit within the per-item limit, and a repeat gives the same refusal. If a
  delegated commit within the per-item limit is not completed, the response is 502
  or 503. The commit stays pending for the same need: the same
  opaque envelope for the same jurisdiction, stated by the same delegate for
  the same principal. The delegate's retry of that need resumes it with the
  same environment, offer and match ID instead of a new dispatch, recording
  one more mandate use while the instruction and order replay with 200; a
  committed need leaves nothing pending, so stating it again is a new
  purchase. The retry passes the mandate check first, so an expired mandate
  refuses it, and a pending commit the current mandate's per-item limit or scope no
  longer covers is dropped and the need dispatched anew. Revoking the mandate
  drops its pending commits, as it drops holds, so a re-grant dispatches the
  need anew. A seller that refuses the order outright (a 4xx, such as 409 or
  400 for an offer it no longer knows) leaves nothing pending either, so the
  next statement of the need dispatches anew; a 5xx or a lost connection keeps
  the commit pending. A dropped commit's settlement instruction stays without
  its order. Pending commits stay in memory, like holds.
- Fulfillment advances an order to `settled` only after ledger confirmation.
  Confirmation failure returns 503 without advancing the order. Repeating the
  confirmation is safe, including after service restart or an ambiguous response.
  Previously stranded `fulfilled` rows can be retried through the same endpoint.
- A full refund is identified by match and case. The adjustment entries themselves
  are its durable replay record, committed together. An identical replay returns
  200 with the previous outcome and appends nothing. A different case, case reuse
  for another match, or inconsistent prior compensation returns 409. Historical
  duplicate refunds are never silently deleted or repaired.
- Every ledger append needs the ledger write token when ledger-svc has one: a POST
  without `Authorization: Bearer <LEDGER_WRITE_TOKEN>`, or with another value,
  answers 401 `write_token_required` and appends nothing; reads never need it.
  fabric-coordinator, seller-svc, platform-svc and slice-runtime send it on their
  ledger POSTs whenever they were started with it; slice-runtime started without
  it says so once on stderr. Sam's refund goes through platform-svc:
  `POST /v1/support/cases/refund` with a `case_id` answers 404 for
  an unknown case, otherwise posts the adjustment for the case's own match (a
  `match_id` in the body is ignored) and relays the ledger's status and body, so
  an identical replay answers 200 with the prior outcome. That route, case
  creation, the disclosure request and resolution need Sam's identity-mock
  token (`token` in the body): platform-svc verifies it with identity-mock and
  answers 401 `unverified_actor` when identity does not accept it and 403
  `support_agent_required` for another actor, before any change or ledger call;
  an unreachable identity-mock answers 503 `upstream_unavailable` and an
  unreadable answer 502 `upstream_failed`, also before any change. A route
  that names an unknown case answers 404 first; case reads stay open. The
  check binds a write to the actor `sam`, not to an authenticated person:
  identity-mock mints a token for any actor named in `POST /v1/tokens` with no
  credential, so a caller who reaches identity-mock can obtain Sam's token.
  The coordinator's delivery of a disclosure grant
  (`POST /v1/support/cases/disclosure/grant`) needs the ledger write token instead:
  when platform-svc has one, a delivery without
  `Authorization: Bearer <LEDGER_WRITE_TOKEN>`, or with another value, answers
  401 `grant_token_required` and changes nothing; without one it stays open.
  fabric-coordinator sends it on that delivery whenever it was started with it.
- Audit certification requires a well-formed chain envelope, every row's payload
  and hashes, and a matching head. Explicit empty chains with the genesis head are
  accepted; missing evidence returns 502. Each environment must contain exactly
  `created`, `attested`, `executed` or `aborted`, then `destroyed`, in that order.
  Auditing compares settlement rows with the read-only instruction inventory:
  unique parties and exact amounts must match the confirmed instruction; a refund
  must negate every original party exactly once under one unique case. Orphan,
  duplicate, partial, excessive, or contradictory monetary evidence fails certification.
  Lifecycle rows are grouped in one pass.

The ledger service exposes the ledger entry hash (`row_hash`) as `hash` and
the previous ledger entry hash (`prev_hash`) as `prev`. The `network` recipient
gets the carrier share. In a five-way split, the cost per boosted match
(`ad_cents_per_match`) funds the ad partner credit (`ad_cents`), in cents.
The seller service returns the appointment day (`slot_day`) as `day`.

## Consent chain

ledger-svc keeps one immutable consent chain for four grant types:
`participation` and `contribution` are the buyer's own consents (s003.silence),
`mandate` is the mandate a buyer grants a delegate (s006.mandate), and `disclosure` is a
scoped, time-boxed disclosure grant for a support case (s008.mediation). All four fold the same
way: the newest `grant` or `revoke` entry for a subject and grant type makes it
`granted` or `revoked`, and a subject with no entry reads `none`, which leaves
the default policy to the coordinator; the ledger only reports facts. A `use`
entry is the coordinator's execution-time record that a consent was relied on,
for a match or a disclosure delivery. It never changes the folded state, and
its chain position is what the auditor checks against the grants and revokes
before it (s010.certification).

## Localized problem messages

New problem responses carry a stable `code` and localized `error`. Clients branch
on HTTP status and `code`, never on translated text. `Accept-Language` selects
`en-US`, `pt-BR`, `zh-CN`, or `he-IL`, honoring positive quality weights and language
fallbacks. Unsupported languages fall back to English. `AMISAD_LOCALE` selects the
process default when no request language is supplied. Protocol keys, IDs, route
names, and order states remain unchanged. JSON is UTF-8, including Hebrew text;
consuming UIs are responsible for text direction and bidi isolation around IDs.

Every response carries the request ID in `X-Request-Id`. A caller's value of 1 to 64 letters,
digits, `.`, `_` or `-` is kept; anything else, or no value, is replaced by a
minted 16-character hexadecimal ID. Calls a handler makes to other services
forward it, error bodies that are JSON objects repeat it as `correlation_id`,
and each 5xx answer writes one stderr line naming the service, status, code,
method, path and ID. The ID never enters a ledger row or the edge egress log.
`Response::problem_detail` adds `detail`, an untranslated developer diagnostic;
localization replaces only a catalog problem's `error` text and keeps every
other member.

Catalogs live in `components/lib/amisad-common/locales/` and are embedded by Cargo
and Bazel. Non-English entries are machine-generated drafts with English source
hashes and provenance; they await linguistic review. `test/check_messages.py`
rejects missing, unused, empty, or stale entries. When adding or changing a problem,
regenerate all three translated entries from the new English source, retain the
stable key and description, and update its source hash. When removing a problem,
remove its unused key from all four catalogs. The validator checks usage against
Rust call sites, `Response::problem` and `Response::problem_detail` alike, and
fails on any free-text `Response::error` in fabric-coordinator or resource-svc.
Every error those two services answer keeps its HTTP status and carries a
catalog `code`, with any former free text in `detail`: `upstream_unavailable`
when a dependency could not be reached, `upstream_failed` when it answered
unexpectedly, and one code per client error, such as `unknown_handle` or
`no_compliant_edge`. Consent and mandate refusals keep their `status` and
`reason`. Store failures in ledger-svc, seller-svc and resource-svc answer 503
`store_unavailable`. The coordinator's own stderr lines name the request ID.
ads-svc, audit-svc, connect-svc, identity-mock, insights-svc, ledger-svc,
platform-svc, seller-svc and slice-runtime still answer their other errors as
free text under `error` until they move to the catalog the same way.

See [test automation](../test.md#native-service-contract-checks) for verification.

## Deployment and client bounds

Ledger, seller and resource charts require exactly one replica and retain
`Recreate` rollout strategy because the three services cache database state.
Running additional replicas outside these charts is unsupported. Container builds
copy the committed Cargo lock and use `--locked`; dependency changes must update
that lock explicitly.

If you set `DATABASE_URL`, `resource-svc` saves each allocation policy in
`resource.allocation_policies` before it uses the policy.
At startup, the service reads the policies again.
Thus, a restart does not remove the limits on regions for a jurisdiction.
If the database write fails, the service returns HTTP 503
(`store_unavailable`). It does not change the policy in memory.

The service keeps edge registrations in memory.
For a lease, set `lease_secs` to an integer from 1 to 3600.
For other values, the service returns HTTP 400 (`invalid_request`).
Before the lease ends, the edge must register again to keep its registration.
After the lease ends, the service does not select that edge.
The response to `GET /v1/edges` gives 0 for `lease_remaining_secs` for that lease.

Without a lease, the registration has no time limit.
The scenario scripts and demonstrations use this type of registration.
If `ADVERTISE_URL`, `REGION` and `RESOURCE_URL` have values at startup,
`slice-runtime` registers the edge for 30 seconds.
It renews the lease each 10 seconds.
The lab scripts do not set `ADVERTISE_URL`.

The Flutter buyer imposes a 20-second total HTTP deadline including response body
reads. It closes the transport on timeout, ignores responses from earlier actions,
and disposes text controllers on screen removal. Starting a new match invalidates
an outstanding order refresh; the previous order cannot replace the new status.

The NATS installer compares the installed binary with its pinned version, replaces
older binaries, restarts on binary or unit changes, and verifies the live `/varz`
version before reporting success. Repeating an unchanged install does not restart
an active matching service. Demo firewall helpers check native exit codes and
elevation results; an existing Windows firewall rule does not skip the separate
HTTP URL reservation. A failed operation returns false and logs a warning.

## Lab deployment secrets

The amisad-core deploy step
(`test/ubuntu.server.24/ubuntu.server.24.amisad-core.deploy.sh`) makes two
secrets for each build and publishes each only as a Kubernetes Secret in the
`amisad` namespace.

`amisad_publish_database_password` gives the application database role `amisad` a new password
and publishes it as Secret `amisad-database` (key `password`), which the ledger,
seller and resource charts read. 48 hex characters fit in `DATABASE_URL`
without escaping. It is the deploy step's first contact with the cluster and
the database, and kubectl does not retry a refused TCP dial, so it first waits,
up to its budget (300 seconds by default), for the apiserver's `/readyz` and
for `pg_isready`, and ensures the namespace, all before the ALTER: a cluster or
database that is still starting changes nothing. Only the Secret's delete and
create follow the ALTER. If either fails, the role is left on a password no
Secret carries and the step exits before helm; the next run sets a new password
and creates the Secret again unconditionally, so a re-run converges.

`amisad_publish_ledger_write_token` runs right after it and relies on its wait
for the apiserver and on the namespace. It makes a new token and publishes it
as Secret `amisad-ledger-write` (key `token`). The ledger-svc,
fabric-coordinator, seller-svc and platform-svc charts read it into
`LEDGER_WRITE_TOKEN`, and the scenario scripts read it from the Secret for the
edges' slice-runtime; ledger-svc refuses an append without it. A run that fails
exits before helm, and the next one makes a new token and creates the Secret
again.

The two values never go to a file, an argument list or the profile trace.
`kubectl` reads each Secret on standard input. `create`, which is different from
`apply`, does not write the value in a last-applied-configuration annotation. The
body of each function is a subshell, thus its `set +x` ends with it. For the
password, the session stops statement logging, then `psql` reads the ALTER on
standard input. Thus the statement log of the database does not get the password.

Every run, a transport retry included, makes a new password and a new token.
Pods read both Secrets when they start, so a re-run leaves running pods on the
previous values until the readiness step restarts them before each scenario.

## Lab edge delivery

The helpers in `test/amisad-scenario.sh` deliver each build's slice-runtime to
the edge VMs.

- `amisad_edge_addr` prints an edge's address, or nothing, and returns 0
  either way: the caller decides what an unresolved edge means. `getent`
  answers first, because the cluster VM resolves the edge without the host when it
  can. Otherwise the address comes from the host service's IP address file.
  When the host's DHCP lease expires during a scenario, the DHCP server can
  assign it a new address. The environment holds the startup coordinates.
  After a failed handoff fetch, the guest retries once if its locator succeeds,
  reloading `/etc/yuruna/host.env` first when readable.
- The edge VMs are never restored between scenarios, so the previous
  scenario's slice-runtime is still running when the next one delivers its
  binary. pkill returns as soon as SIGTERM is sent, not when the process is
  gone; until then, overwriting `/tmp/slice-runtime` fails with ETXTBSY (scp
  reports it as "dest open: Failure") and a fresh instance cannot bind the
  port. `amisad_stop_slice_runtime` therefore waits for the exit, and sends
  SIGKILL to an instance that outlives the SIGTERM allowance.
- `amisad_deliver_slice_runtime` copies the binary to an edge and starts it
  once the previous instance has exited. The cluster VM logs in as the edge admin with
  the demo keypair the users step generated in the admin home. Each step names
  the edge when it fails and returns that step's status, so the function
  behaves the same called plainly under errexit and inside `$( )`, where
  errexit does not reach. An empty region starts the runtime without a region
  identity, as an unset one does. Given an address variable, it also stores
  there the address the edge reports for itself, which can differ from the one
  it was reached at.
- The ledger write token reaches the edge on the start session's standard
  input, where the edge shell reads it into the runtime's environment.
  `amisad_ledger_write_token` writes it, then a newline, for that pipe;
  ledger-svc refuses appends without it. Without the Secret, as on a lab
  deployed by hand, the line is empty and a warning says so: the runtime then
  sends no token, which only a ledger started without one accepts.

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026-2027 by Alisson Sol et al.
