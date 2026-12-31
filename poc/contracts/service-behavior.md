# Service behavior and recovery

The POC services use the same small HTTP server.
The limit is 32 KiB for the request line with the headers, and 1 MiB for the body.
A larger request gets HTTP 413.
A request that does not fully arrive in 20 seconds gets HTTP 408.
A write of the response stops after 5 seconds.

The server gives HTTP 400 (`invalid_request`) for an incorrect request format, a second `Content-Length` header or a `Transfer-Encoding` header.
It gives the same error if the body is not UTF-8 or not correct JSON.
JSON can have a maximum of 64 nested containers.
The parser rejects duplicate keys, control characters without an escape, incorrect surrogate escapes, integers with a leading zero, and incomplete fractions or exponents.

The server uses one thread for each connection, with a maximum of 32.
More connections wait in the listen backlog.
`/health` and `/version` do not use the service state.
Thus they respond while a handler runs or a different client does not complete its request.
For other requests, a handler starts after the full request arrives.
A lock on the state lets only one handler run at a time.

A handler gets the request headers in their sequence of arrival.
Header names can have uppercase or lowercase letters.
After SIGTERM, a handler that runs completes its response.
Requests that wait for a handler get HTTP 503 (`service_stopping`).
A panic in a handler stops the process with exit code 101.

If a handler does not start or complete an outbound call for 120 seconds, `/health` gives HTTP 503 (`service_stalled`).
For a handler without an outbound call, the time starts with the handler.
Only calls that the handler makes through the shared client are progress.
Calls from other threads, for example the lease renewals of `slice-runtime`, cannot hide a handler that does not continue.

The shared client stops an outbound call after 52 seconds, without the time to find the address of the peer.
Thus the limit of 120 seconds finds a handler that waits for other work, for example a database call on a half-open connection.
A slow database statement can also cause this error.
The liveness probe in each chart reads `/health`, thus Kubernetes then restarts the service.

## Ownership and retries

- For the offer catalog and inventory, the connector uses the tenant from the grant.
  If an offer has a different tenant, the gateway rejects the offer catalog before it sends the offers.
  An update cannot change the tenant of an offer. The same limit applies in SQL.
  Only the lab uses the internal API for `seller-svc`.
  Some internal endpoints do not use authentication.
- For an inventory update, send `tenant`, `offer_id`, and `stock` to `seller-svc`.
  The field `delta_ts` gives the **inventory source version** for the offer.
  This number must be 0 or more. If the field is missing, the version is 0.
  The connector sends this number without a change.
- The service accepts the same version and stock again (HTTP 200).
  It rejects a previous version, or a different stock for the same version (HTTP 409, `inventory_conflict`).
  The stock does not change after an error.
- With `DATABASE_URL`, the service saves the stock and version in `seller.inventory` and reads them after a restart.
  Before you restart `seller-svc` after an upgrade, run `db/schema.sql` to add the table.
- A new settlement instruction or order gets HTTP 201.
  A repeated instruction with the same match ID, value and splits gets HTTP 200.
  Different contents for the same match ID get HTTP 409.
  For an order, the service compares the match ID, offer, tenant, need context and appointment.
- The environment ID and offer ID give the match ID of a manual booking.
  Thus a new attempt after an error continues with the same instruction and order.
  A repeated request for a completed booking gets HTTP 200, without a new notification or attribution.
  A different selection for that handle gets HTTP 409 (`already_booked`).
  The coordinator keeps shortlists and completed bookings in memory, thus a restart removes these handles.
  With `DATABASE_URL`, the instructions and orders stay available after a restart.
- For each delegated need, the coordinator requests a shortlist (policy `manual`).
  Then it compares the price with the per-item limit and the available budget of the mandate.
  If the environment gives a match record, the response is HTTP 502 (`manual_dispatch_ignored`), without a consent use or order.
  Thus the auditor reports the settlement instruction from that environment as a match without consent.
- A mandate can have a budget for each month (`monthly_budget_cents`).
  A month has 30 days, and the first month starts at the grant.
  A new grant starts a new budget.
  The delegate workspace shows the remaining amount for this month in `available_budget_cents`.
- Each delegated match uses the budget one time, also after an approval or a new attempt.
  A pending commit also uses the budget.
  If the seller rejects the order with HTTP 4xx, the match does not use the budget.
  A refund does not change the budget.
- A match above the limit or the available budget waits for approval until its commit is complete.
  After HTTP 502 or 503, the principal can approve the match again.
  Each attempt records one mandate use and sends the same instruction and order, which get HTTP 200 if they exist.
  After the commit, a second approval gets HTTP 404 (`held_match_not_found`).
- At the time of approval, the mandate must be active and have the category of the match.
  If not, the response is HTTP 403 (`mandate_not_valid`), and the match continues to wait.
  The coordinator then records nothing, because the auditor rejects a use outside the mandate.
  The principal can approve a price above the limit or the budget, thus the coordinator does not compare the price again.
- After HTTP 502 or 503, a commit within the limit and the budget stays pending.
  It continues when the same delegate sends the same envelope for the same jurisdiction and principal.
  The coordinator uses the same environment, offer and match ID, and records one more mandate use.
  The existing instruction and order get HTTP 200.
  After the commit is complete, the same request is a new purchase.
- Before the coordinator continues a pending commit, it examines the mandate.
  If the mandate expired, the coordinator refuses the request.
  If the limit, budget or category does not include the commit, the coordinator removes the commit and sends the need to a new environment.
  If the seller rejects the order with HTTP 4xx, for example for an unknown offer, the commit does not stay pending.
  After HTTP 5xx or a lost connection, it stays pending.
- If the principal revokes the mandate, the coordinator removes its pending commits and the matches that wait for approval.
  The settlement instruction of a removed commit stays without an order.
  The coordinator keeps these commits and matches in memory.
- An order gets the state `settled` only after the ledger confirms the settlement.
  If the confirmation is not successful, the response is HTTP 503 (`settlement_unavailable`), and the state does not change.
  You can safely send the request again, also after a restart or an unknown result.
  The same request completes an order that stays in the state `fulfilled`.
- The match and the case identify a full refund.
  The ledger adds all adjustment entries in one transaction.
  A repeated request gets HTTP 200 with the previous result and adds nothing.
  A different case, a case with a different match, or incorrect previous adjustments give HTTP 409 (`refund_conflict`).
  The service does not delete or repair duplicate refunds in the ledger.
- If `ledger-svc` has a ledger write token, each POST must have the header `Authorization: Bearer <LEDGER_WRITE_TOKEN>`.
  If the header is missing or incorrect, the response is HTTP 401 (`write_token_required`), and the ledger adds nothing.
  Without a token, `ledger-svc` accepts writes from all callers. Reads never use the token.
  If `fabric-coordinator`, `seller-svc`, `platform-svc` and `slice-runtime` have the token at startup, they send it to the ledger.
  Without the token, `ledger-svc` and `slice-runtime` give a message on `stderr` at startup.
  The token does not identify the caller.
- For a refund, Sam sends the `case_id` to `POST /v1/support/cases/refund` in `platform-svc`.
  The service sends the adjustment for the match of that case and ignores a `match_id` in the body.
  It returns the status and body from the ledger.
- To create a case, request a disclosure, give a refund or resolve a case, the caller must send the token of Sam in `token`.
  An unknown case first gets HTTP 404.
  Before a change or a request to the ledger, `platform-svc` examines the token with `identity-mock`.
  An unknown token gets HTTP 401 (`unverified_actor`), and a different actor gets HTTP 403 (`support_agent_required`).
  If `identity-mock` is not available, the response is HTTP 503 (`upstream_unavailable`).
  If its response is not readable, the caller gets HTTP 502 (`upstream_failed`).
- All callers can read a case.
  The token identifies the actor `sam`, but not a person.
  `POST /v1/tokens` in `identity-mock` gives a token for each actor name without a credential.
  Thus each caller with access to `identity-mock` can get the token of Sam.
- For a disclosure grant, the coordinator sends the ledger write token to `POST /v1/support/cases/disclosure/grant` in the same header.
  If `platform-svc` has a token, a missing or incorrect header gets HTTP 401 (`grant_token_required`) and changes nothing.
  Without a token, `platform-svc` accepts a grant from each caller.
- For a certification, each chain must have its entries and head.
  Each entry must have a payload and correct hashes, and the head must agree with the last entry.
  An empty chain with the genesis head is correct.
  If the evidence is missing or has an incorrect format, the response is HTTP 502.
  Each environment must have exactly the entries `created`, `attested`, `executed` or `aborted`, then `destroyed`, in this sequence.
- The auditor calculates the budget of each mandate again from the consent chain.
  It counts only the matches with a confirmed settlement.
  If the delegate closed a match above the budget without an approval, the certification is not successful.
- The auditor compares the settlement rows with the settlement instructions.
  The parties and amounts must agree with the confirmed instruction.
  A refund must have one negative amount for each party, all with the same case.
  If a row has no instruction or the amounts are duplicate, partial, too large or contradictory, the certification is not successful.
- A campaign can have a start time (`start_ts`) and an end time (`end_ts`), in seconds since 1970-01-01 UTC.
  Only between these times, `ads-svc` gives the active campaign to the coordinator.
  If a time is missing, the campaign has no limit on that side.
  A buyer can accept a boosted offer after the end time.
  The campaign then pays the ad partner credit, because the settlement includes it.

The ledger service gives the ledger entry hash (`row_hash`) as `hash` and the previous ledger entry hash (`prev_hash`) as `prev`.
The party `network` gets the carrier share.
In a split with 5 parties, the cost per boosted match (`ad_cents_per_match`) pays the ad partner credit (`ad_cents`), in cents.
The seller service gives the appointment day (`slot_day`) as `day`.

## Consent chain

`ledger-svc` keeps one append-only consent chain for 4 grant types:

- `participation` and `contribution` are consents of the buyer (`s003.silence`).
- `mandate` lets a delegate act for the buyer (`s006.mandate`).
- `disclosure` gives access to data for one support case until an expiration time (`s008.mediation`).

The last `grant` or `revoke` entry for a subject and grant type gives the state `granted` or `revoked`.
Without an entry, the state is `none`.
For participation and contribution, the coordinator accepts `none` as a grant.

A `use` entry shows that a match or the delivery of a disclosure used a consent.
The coordinator records it at the time of the use. It does not change the state.
The auditor compares the use with the grants and revocations before it in the chain (`s010.certification`).

## Localized problem messages

A problem response has a stable `code` and a localized `error`.
In a client, use the HTTP status and the `code`, not the translated text, to select an operation.
`Accept-Language` selects `en-US`, `pt-BR`, `zh-CN` or `he-IL` from the languages and their quality weights.
For other languages, the text is in English.
If the request gives no language, `AMISAD_LOCALE` selects the default for the process.

Protocol keys, IDs, route names and order states have no translation.
The JSON is UTF-8.
For Hebrew, the user interface must set the text direction and isolate the IDs.

Each response gives the request ID in `X-Request-Id`.
The service keeps the ID from the caller if it has 1 to 64 letters, digits, `.`, `_` or `-`.
If not, the service makes an ID with 16 hexadecimal characters.
A handler sends the ID with its calls to other services.
If an error body is a JSON object, it contains the ID in `correlation_id`.
The ledger rows and the egress log of the edge do not contain the ID.

For each HTTP 5xx response, the service writes one line to `stderr` with the service, status, code, method, path and ID.
`Response::problem_detail` adds `detail`, a diagnostic text for developers without a translation.

The catalogs are in `components/lib/amisad-common/locales/`.
Cargo and Bazel include them in the binaries.
The entries for the other languages are machine translations without a review.
Each entry has the hash of its English source text.

If you add or change a problem, make the 3 translated entries again from the English text.
Keep the key and the description, and update the source hash.
If you remove a problem, delete its key from the 4 catalogs.
Then run `test/check_messages.py`.
It rejects entries that are missing, empty, old, or not in a Rust call of `Response::problem` or `Response::problem_detail`.

`fabric-coordinator` and `resource-svc` use a catalog `code` for each error, and `check_messages.py` rejects `Response::error` in their code.
If a different service is not available, the code is `upstream_unavailable`.
If its response is not as expected, the code is `upstream_failed`.
Each client error has its own code, for example `unknown_handle` or `no_compliant_edge`.
If the coordinator refuses a need or booking because of a consent or mandate, the response has `status` and `reason` without a `code`.

If a database write is not successful, `ledger-svc`, `seller-svc` and `resource-svc` give HTTP 503 (`store_unavailable`).
The other services also have errors with only text in `error`.

For the tests, see [test automation](../test.md#native-service-contract-checks).

## Deployment and client bounds

The ledger, seller and resource services keep database data in memory. Do not run more than one replica.
Their charts accept only one replica and use the `Recreate` strategy.
The container builds use `Cargo.lock` with `--locked`. After a change to a dependency, update this file.

If you set `DATABASE_URL`, `resource-svc` saves each allocation policy in
`resource.allocation_policies` before it uses the policy.
Thus a restart does not remove the limits on regions for a jurisdiction.
If the database write is not successful, the service does not change the policy in memory.

The service keeps edge registrations in memory.
For a lease, set `lease_secs` to an integer from 1 to 3600.
For other values, the service returns HTTP 400 (`invalid_request`).
Before the lease ends, the edge must register again.
After the lease ends, the service does not select that edge, and `GET /v1/edges` gives 0 for `lease_remaining_secs`.

If `ADVERTISE_URL`, `REGION` and `RESOURCE_URL` have values at startup,
`slice-runtime` registers the edge for 30 seconds.
It renews the lease each 10 seconds.
The scenario scripts and demonstrations do not set `ADVERTISE_URL`.
They register the edge without a lease, and this registration has no time limit.

In the Flutter application for the buyer, each HTTP request has a time limit of 20 seconds, which includes the response body.
After this time, the application closes the connection.
It ignores responses to previous actions.
Thus the status of a previous order cannot replace the status of a new match.

The NATS installer replaces a binary that does not have the pinned version.
It restarts the service only after a change to the binary or the systemd unit.
Before it reports success, it makes sure that `/varz` gives the pinned version.

The firewall functions for the demonstrations examine the exit code of each command and of the process with administrator rights.
On Windows, they also reserve the HTTP URL if the firewall rule exists.
If an operation is not successful, the function gives a warning and returns `$false`.

## Lab deployment secrets

The deployment script (`test/ubuntu.server.24/ubuntu.server.24.amisad-core.deploy.sh`) makes a new password and a new token in each run.
It publishes each value only as a Kubernetes Secret in the `amisad` namespace.

`amisad_publish_database_password` sets a new password for the database role `amisad`.
It publishes the password in the Secret `amisad-database` (key `password`) for the ledger, seller and resource charts.
The password has 48 hexadecimal characters, thus `DATABASE_URL` can contain it without an escape.

`kubectl` does not try a refused TCP connection again.
Thus the function first waits a maximum of 300 seconds (default) for `/readyz` of the API server and for `pg_isready`.
Then it creates the namespace if it is missing.
Keep these steps before `ALTER ROLE`, because a cluster or database that is not ready must not cause a change.

After `ALTER ROLE`, the function only deletes the Secret and creates it again.
If one of these steps is not successful, no Secret contains the new password, and the script stops before Helm.
The next run sets a new password and creates the Secret again, which corrects this condition.

Then `amisad_publish_ledger_write_token` publishes a new ledger write token in the Secret `amisad-ledger-write` (key `token`).
Keep this sequence, because the second function does not wait for the API server or create the namespace.
The charts for `ledger-svc`, `fabric-coordinator`, `seller-svc` and `platform-svc` put the token in `LEDGER_WRITE_TOKEN`.
The scenario scripts read the Secret for `slice-runtime` on the edges.
If this step is not successful, the script stops before Helm, and the next run makes a new token.

The 2 values do not go to a file, an argument list or the profile trace.
`kubectl` reads each Secret on standard input.
Use `create`, because `apply` also writes the value in the annotation `last-applied-configuration`.
The body of each function is a subshell, thus its `set +x` ends with the function.
For the password, `psql` reads its commands on standard input.
The first commands stop the statement log for the session, thus the log does not get the password.

A repeated run after a transport error also makes new values.
A pod reads the Secrets only at startup.
Thus the pods keep the previous values until `ubuntu.server.24.amisad-core.ready.sh` restarts them before the next scenario.

## Lab edge delivery

The functions in `test/amisad-scenario.sh` copy `slice-runtime` from each build to the edge VMs.

- `amisad_edge_addr` writes the address of an edge.
  Without an address, it writes nothing and also returns 0. Thus the caller must examine the output.
  It first uses `getent`, which does not use the host.
  Then it reads the IP address file from the host service.
  The address of the host can change during a scenario when its DHCP lease expires.
  Thus, after an unsuccessful download, the function starts `yuruna-host-locate.sh`, reads `/etc/yuruna/host.env` again and tries one more time.
- The test does not restore the edge VMs between scenarios, thus `slice-runtime` from the previous scenario continues to run.
  While it runs, `scp` cannot replace `/tmp/slice-runtime`, and a new process cannot use the port.
  The error is ETXTBSY, which `scp` shows as "dest open: Failure".
  `pkill` does not wait for the end of the process.
  Thus `amisad_stop_slice_runtime` waits approximately 10 seconds after SIGTERM and then sends SIGKILL.
- After the previous process stops, `amisad_deliver_slice_runtime` copies the binary to an edge and starts it.
  The cluster VM connects as the administrator of the edge with the key `~/.ssh/amisad-demo-key`.
  If a step is not successful, the function gives the name of the edge and returns the exit code of the step.
  Thus the function also works inside `$( )`, where `errexit` has no effect.
  If the region is empty, the runtime has no region identity.
  The last argument can be the name of a variable for the address that the edge gives for itself.
  This address can be different from the address of the connection.
- `amisad_ledger_write_token` writes the ledger write token and a newline to the standard input of the SSH session that starts the runtime.
  The shell on the edge puts the token in the environment of the runtime.
  If the Secret is missing, for example after a manual deployment, the line is empty and the function gives a warning.
  The runtime then sends no token, and only a ledger without a token accepts its entries.

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026-2027 by Alisson Sol et al.
