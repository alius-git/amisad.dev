// LICENSEURI https://yuruna.link/license
// Copyright (c) 2026-2027 by Alisson Sol et al.
// GUID: 423c095d-8b10-4f4b-bba6-9a8738d083e8
// AmisAd POC fabric-coordinator: routes need envelopes to match environments
// and relays the results. By construction, this service does not parse the
// envelope, an opaque string that only the slice-runtime opens. Manual-policy
// needs (s002.fitting) give a shortlist, and no commit occurs until the buyer
// books. As the only interface of the buyer, the coordinator also keeps the
// notification log of each handle for the scenario assertions.
//
// s003.silence: a need without a fitting offer stays open. Each execution for
// a buyer must have the participation consent of the subject, read from
// ledger-svc at execution time. Missing history is a grant. A delegated need
// must have a valid mandate. Pause revokes only participation. A matching
// cycle serves open needs again when a seller publishes an offer or the buyer
// grants participation again with Resume.
//
// s010.certification: each match records a consent-ledger "use" entry before
// the coordinator commits it. The entry gives the consent: participation for
// the match of a buyer, the mandate for a delegated match. A disclosure
// records its use after the delivery. Thus the auditor can replay the chain
// and show that each one was permitted when it executed.

use amisad_common::{ad_partner_credit_split, budget_month, correlation_id, four_way_split, json, ledger_write_authorization, post_to_ledger, request, request_with_headers, serve_app, sha256, Request, Response, ServiceInfo};
use std::time::{SystemTime, UNIX_EPOCH};

struct Shortlist {
    handle: String,
    subject: String, // the subject of the need. A booking executes with this subject's consent
    environment_id: String,
    need_context: String,
    entries: Vec<json::Json>,
    booking: Option<json::Json>,
}

struct OpenNeed {
    subject: String,
    jurisdiction: String,
    envelope: String, // opaque here, as in all upstream parts
    handle: String,
}

/// A delegated-authority mandate (s006.mandate): Maya (principal) lets Pat
/// (delegate) close matches in a scope. The scope is here, and the immutable
/// grant/revoke history is in the consent ledger.
struct Mandate {
    principal: String, // subject hash
    delegate: String,  // subject hash
    category: String,
    per_item_limit_cents: i64,
    monthly_budget_cents: Option<i64>, // None: the mandate has no budget
    grant_ts: i64,                     // the first month of the budget starts here
    expiry_ts: i64,
    revoked: bool,
    spending: Vec<Spending>,
}

/// A match that uses the monthly budget of its mandate.
struct Spending {
    match_id: String,
    price_cents: i64,
    ts: i64, // the time of the last mandate use
}

impl Mandate {
    /// The budget that is available in the month of `now`. The result does not
    /// include `match_id`, thus a retry does not count its own match. None: the
    /// mandate has no budget.
    fn available_budget_cents(&self, match_id: &str, now: i64) -> Option<i64> {
        let month = budget_month(self.grant_ts, now);
        let spent: i64 = self
            .spending
            .iter()
            .filter(|s| s.match_id != match_id && budget_month(self.grant_ts, s.ts) == month)
            .map(|s| s.price_cents)
            .sum();
        self.monthly_budget_cents.map(|budget| (budget - spent).max(0))
    }

    /// True if the delegate can close the match without an approval: its price
    /// is within the per-item limit and the available budget.
    fn permits(&self, match_id: &str, price_cents: i64, now: i64) -> bool {
        price_cents <= self.per_item_limit_cents
            && self.available_budget_cents(match_id, now).is_none_or(|available| price_cents <= available)
    }
}

/// An over-cap match that waits for the approval of the principal (s006
/// step 5). Its price is above the per-item limit or the available budget.
/// The offer is selected, but there is no commitment until Maya approves.
#[derive(Clone)]
struct PendingApproval {
    handle: String,
    principal: String,
    delegate: String,
    environment_id: String,
    offer_id: String,
    tenant: String,
    price_cents: i64,
    need_context: String,
    category: String, // the mandate scope the match was checked against
}

/// An under-cap delegated commit that stopped part-way (s006 step 4). The
/// coordinator keeps it. Thus a retry of the delegate for the same need
/// continues it and makes no new dispatch. The same need is the same opaque
/// envelope for the same jurisdiction, from the same delegate for the same
/// principal.
struct PendingCommit {
    principal: String,
    delegate: String,
    jurisdiction: String,
    envelope: String,
    environment_id: String,
    offer_id: String,
    tenant: String,
    price_cents: i64,
    need_context: String,
    category: String, // the mandate scope the match was checked against
}

struct State {
    orders: Vec<(String, String)>, // (handle, match_id)
    shortlists: Vec<Shortlist>,
    notifications: Vec<(String, String)>, // (handle, kind), in delivery order
    open_needs: Vec<OpenNeed>,
    mandates: Vec<Mandate>,
    pending_approvals: Vec<PendingApproval>,
    pending_commits: Vec<PendingCommit>,
    activity: Vec<(String, json::Json)>, // (principal subject, entry) - Maya's trail
}

fn identity_url() -> String {
    std::env::var("IDENTITY_URL").unwrap_or_else(|_| String::from("http://identity-mock:8080"))
}
fn resource_url() -> String {
    std::env::var("RESOURCE_URL").unwrap_or_else(|_| String::from("http://resource-svc:8080"))
}
fn seller_url() -> String {
    std::env::var("SELLER_URL").unwrap_or_else(|_| String::from("http://seller-svc:8080"))
}
fn ledger_url() -> String {
    std::env::var("LEDGER_URL").unwrap_or_else(|_| String::from("http://ledger-svc:8080"))
}
fn ads_url() -> String {
    std::env::var("ADS_URL").unwrap_or_else(|_| String::from("http://ads-svc:8080"))
}
fn platform_url() -> String {
    std::env::var("PLATFORM_URL").unwrap_or_else(|_| String::from("http://platform-svc:8080"))
}

fn handle_for(match_id: &str) -> String {
    sha256::hex_digest(format!("{match_id}|handle").as_bytes())[..16].to_string()
}

/// The pseudonymous consent subject. It comes from the verified identity,
/// is stable across tokens, and is the only buyer key in the consent
/// ledger.
fn actor_pseudonym(actor: &str, class: &str) -> String {
    sha256::hex_digest(format!("{actor}|{class}|subject").as_bytes())[..16].to_string()
}

/// Stable handle for an open need (without a match).
fn open_handle(subject: &str, envelope: &str) -> String {
    sha256::hex_digest(format!("{subject}|{envelope}|open").as_bytes())[..16].to_string()
}

fn now_secs() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

/// The ID of the current request, for the stderr lines of the
/// coordinator. It is the X-Request-Id of its answer and of the calls
/// that it forwards.
fn request_id() -> String {
    correlation_id().unwrap_or_else(|| String::from("-"))
}

/// Verify the actor token with identity and derive the actor pseudonym.
fn verify_actor_token(token: &str) -> Result<String, Response> {
    let verify_body = json::obj(vec![("token", json::s(token))]).dump();
    match request(
        "POST",
        &format!("{}/v1/verify", identity_url()),
        Some(&verify_body),
    ) {
        Ok((200, text)) => match json::parse(&text) {
            Ok(v) => Ok(actor_pseudonym(
                v.str_of("actor").unwrap_or(""),
                v.str_of("class").unwrap_or(""),
            )),
            Err(e) => Err(Response::problem_detail(502, "upstream_failed", &format!("bad identity: {e}"))),
        },
        Ok((status, _)) => Err(Response::problem_detail(401, "unverified_actor", &format!("identity answered {status}"))),
        Err(e) => Err(Response::problem_detail(503, "upstream_unavailable", &format!("identity unavailable: {e}"))),
    }
}

/// The consent check at execution time. Missing history is a grant (signup
/// implies participation). A ledger revoke, an unknown consent state, or a
/// ledger error blocks matching.
fn consent_granted(subject: &str, grant_type: &str) -> Result<bool, Response> {
    match request(
        "GET",
        &format!("{}/v1/consents/subject/{subject}", ledger_url()),
        None,
    ) {
        Ok((200, text)) => match json::parse(&text) {
            // Reject all unexpected values. For a kill switch, only an
            // explicit granted/none can pass, and not a missing field.
            Ok(c) => Ok(matches!(c.str_of(grant_type), Some("granted") | Some("none"))),
            Err(e) => Err(Response::problem_detail(502, "upstream_failed", &format!("bad consent state: {e}"))),
        },
        Ok((status, _)) => Err(Response::problem_detail(502, "upstream_failed", &format!("consent lookup ({status})"))),
        Err(e) => Err(Response::problem_detail(503, "upstream_unavailable", &format!("ledger unavailable: {e}"))),
    }
}

/// The match environment uses the same derivation for auto-closed matches.
/// Thus the match ID of a manual booking agrees with the attestation trail of
/// the environment of its shortlist.
fn booking_match_id(environment_id: &str, offer_id: &str) -> String {
    sha256::hex_digest(format!("{environment_id}|{offer_id}").as_bytes())
}

/// Pseudonymous buyer-facing view of the seller-side order state.
fn buyer_status(seller_state: &str) -> &'static str {
    match seller_state {
        "committed" | "provisioning" => "in-progress",
        "fulfilled" | "settled" => "delivered",
        other => {
            let _ = other;
            "unknown"
        }
    }
}

/// One matching attempt for one opaque envelope: jurisdiction placement,
/// public catalog request, sealed dispatch, then commit. The commit delivers
/// a shortlist (manual policy) or makes an order (auto-close). Returns
/// Ok(Some(response)) after a delivery/commit, Ok(None) when no offer fits
/// (the need can stay open), and Err(response) for infrastructure errors.
/// handle_override keeps the handle of an open need in all cycles.
///
/// manual_only dispatches with policy "manual", thus the environment returns
/// a shortlist, also for a sealed auto-close envelope. A returned match
/// record is rejected before it causes a record or an order.
fn attempt_match(
    state: &mut State,
    subject: &str,
    jurisdiction: &str,
    envelope: &str,
    handle_override: Option<&str>,
    manual_only: bool,
) -> Result<Option<json::Json>, Response> {
    // 1. Jurisdiction-compliant placement.
    let placement_body = json::obj(vec![("jurisdiction", json::s(jurisdiction))]).dump();
    let placement = match request(
        "POST",
        &format!("{}/v1/placements", resource_url()),
        Some(&placement_body),
    ) {
        Ok((200, text)) => match json::parse(&text) {
            Ok(p) => p,
            Err(e) => return Err(Response::problem_detail(502, "upstream_failed", &format!("bad placement: {e}"))),
        },
        Ok((409, _)) => return Err(Response::problem_detail(503, "no_compliant_edge", "no placement (409)")),
        Ok((status, _)) => return Err(Response::problem_detail(503, "upstream_failed", &format!("no placement ({status})"))),
        Err(e) => return Err(Response::problem_detail(503, "upstream_unavailable", &format!("resource unavailable: {e}"))),
    };
    let endpoint = placement.str_of("endpoint").unwrap_or("").to_string();

    // 2. Offers are public. Get the catalog of the jurisdiction.
    let offers = match request(
        "GET",
        &format!("{}/v1/offers/region/{jurisdiction}", seller_url()),
        None,
    ) {
        Ok((200, text)) => match json::parse(&text) {
            Ok(o) => o.get("offers").cloned().unwrap_or(json::arr(Vec::new())),
            Err(e) => return Err(Response::problem_detail(502, "upstream_failed", &format!("bad offers: {e}"))),
        },
        Ok((status, _)) => return Err(Response::problem_detail(502, "upstream_failed", &format!("offers ({status})"))),
        Err(e) => return Err(Response::problem_detail(503, "upstream_unavailable", &format!("seller unavailable: {e}"))),
    };

    // 3. The active campaigns for this region are public and go in with the
    // offers (s005.attribution). The coordinator cannot see the category of
    // the need (sealed). Thus the environment selects the campaign that fits.
    let campaigns = match request(
        "GET",
        &format!("{}/v1/campaigns/region/{jurisdiction}", ads_url()),
        None,
    ) {
        Ok((200, text)) => json::parse(&text)
            .ok()
            .and_then(|c| c.get("campaigns").cloned())
            .unwrap_or_else(|| json::arr(Vec::new())),
        // Ads are not critical. Without the campaign feed, there is no
        // boost.
        _ => json::arr(Vec::new()),
    };

    // 4. The envelope, offers, and campaigns travel INTO the environment.
    let mut dispatch = vec![
        ("jurisdiction", json::s(jurisdiction)),
        ("envelope", json::s(envelope)),
        ("offers", offers),
        ("campaigns", campaigns),
    ];
    if manual_only {
        dispatch.push(("policy", json::s("manual")));
    }
    let dispatch = json::obj(dispatch).dump();
    // An aborted environment (isolation fault, s004.failover) gets an
    // automatic retry: a new environment in the same compliant placement,
    // with a maximum of three attempts. The environment stops safely, and the
    // fabric recovers.
    let mut match_record = None;
    for attempt in 1..=3 {
        match request(
            "POST",
            &format!("{endpoint}/v1/environments"),
            Some(&dispatch),
        ) {
            Ok((201, text)) => match json::parse(&text) {
                Ok(m) => {
                    match_record = Some(m);
                    break;
                }
                Err(e) => return Err(Response::problem_detail(502, "upstream_failed", &format!("bad match record: {e}"))),
            },
            Ok((404, _)) => return Ok(None),
            Ok((503, body))
                if json::parse(&body)
                    .ok()
                    .and_then(|b| b.str_of("status").map(|s| s == "aborted"))
                    .unwrap_or(false) =>
            {
                if attempt < 3 {
                    eprintln!("environment aborted (attempt {attempt}); retrying in the same placement (request {})", request_id());
                }
            }
            Ok((status, body)) => {
                return Err(Response::problem_detail(502, "upstream_failed", &format!("environment ({status}): {body}")))
            }
            Err(e) => return Err(Response::problem_detail(503, "upstream_unavailable", &format!("slice unavailable: {e}"))),
        }
    }
    let match_record = match match_record {
        Some(m) => m,
        None => return Err(Response::problem(502, "environment_aborted")),
    };

    // 4a. Manual policy: the environment returned a shortlist and not a
    // match. Deliver it (notification) without a commitment. There is no
    // seller order until the buyer books.
    if let Some(entries) = match_record.get("shortlist").and_then(|s| s.as_arr()) {
        let environment_id = match_record.str_of("environment_id").unwrap_or("").to_string();
        let need_context = match_record.str_of("need_context").unwrap_or("").to_string();
        let entries = entries.clone();
        let handle = handle_override
            .map(str::to_string)
            .unwrap_or_else(|| handle_for(&environment_id));
        let response = json::obj(vec![
            ("handle", json::s(&handle)),
            ("environment_id", json::s(&environment_id)),
            ("shortlist", json::arr(entries.clone())),
        ]);
        state.shortlists.push(Shortlist {
            handle: handle.clone(),
            subject: subject.to_string(),
            environment_id,
            need_context,
            entries,
            booking: None,
        });
        state.notifications.push((handle, String::from("shortlist")));
        return Ok(Some(response));
    }

    // The environment closed a manual dispatch: it ignored the policy and
    // posted its settlement instruction. No person selected this closing,
    // thus it gets no use record and no order. The auditor then reports the
    // instruction without a use.
    if manual_only {
        let environment_id = match_record.str_of("environment_id").unwrap_or("");
        return Err(Response::problem_detail(
            502,
            "manual_dispatch_ignored",
            &format!("environment {environment_id} returned a match record"),
        ));
    }

    // 4b. Committed order to the seller: only the need context, no
    // identity. The environment closed the match before this step. Thus
    // the consent evidence is recorded before the seller sees the order.
    let match_id = match_record.str_of("match_id").unwrap_or("").to_string();
    record_participation_use(subject, &match_id)?;
    let offer = match_record.get("offer").cloned().unwrap_or(json::Json::Null);
    let order_body = json::obj(vec![
        ("match_id", json::s(&match_id)),
        ("offer_id", json::s(offer.str_of("offer_id").unwrap_or(""))),
        ("tenant", json::s(offer.str_of("tenant").unwrap_or(""))),
        (
            "need_context",
            json::s(match_record.str_of("need_context").unwrap_or("")),
        ),
    ])
    .dump();
    match request(
        "POST",
        &format!("{}/v1/orders", seller_url()),
        Some(&order_body),
    ) {
        Ok((201, _)) => {}
        Ok((status, body)) => {
            return Err(Response::problem_detail(502, "upstream_failed", &format!("order create ({status}): {body}")))
        }
        Err(e) => return Err(Response::problem_detail(502, "upstream_unavailable", &format!("order create failed: {e}"))),
    }

    let handle = handle_override
        .map(str::to_string)
        .unwrap_or_else(|| handle_for(&match_id));
    state.orders.push((handle.clone(), match_id.clone()));
    state.notifications.push((handle.clone(), String::from("match")));
    Ok(Some(json::obj(vec![
        ("handle", json::s(&handle)),
        ("match_id", json::s(&match_id)),
        (
            "environment_id",
            json::s(match_record.str_of("environment_id").unwrap_or("")),
        ),
        ("offer", offer),
    ])))
}

/// A matching cycle for the open needs. It examines the consent of each
/// subject and removes the matched needs from the list. After an
/// infrastructure error, the need stays open (a cycle does not drop a
/// need). Returns the number of matched needs.
fn run_cycle(state: &mut State) -> i64 {
    let mut matched = 0;
    let mut index = 0;
    while index < state.open_needs.len() {
        let (subject, jurisdiction, envelope, handle) = {
            let n = &state.open_needs[index];
            (
                n.subject.clone(),
                n.jurisdiction.clone(),
                n.envelope.clone(),
                n.handle.clone(),
            )
        };
        match consent_granted(&subject, "participation") {
            Ok(true) => {}
            Ok(false) => {
                index += 1;
                continue;
            }
            Err(resp) => {
                eprintln!("cycle: consent lookup failed ({}); need stays open (request {})", resp.status, request_id());
                index += 1;
                continue;
            }
        }
        match attempt_match(state, &subject, &jurisdiction, &envelope, Some(&handle), false) {
            Ok(Some(_)) => {
                state.open_needs.remove(index);
                matched += 1;
            }
            Ok(None) => index += 1,
            Err(resp) => {
                eprintln!("cycle: match attempt failed ({}); need stays open (request {})", resp.status, request_id());
                index += 1;
            }
        }
    }
    matched
}

/// Record a consent-ledger entry (s006 mandates ride the same chain as buyer
/// consents). Returns the entry hash.
fn record_consent(entry: &json::Json) -> Result<String, Response> {
    match post_to_ledger(
        &format!("{}/v1/consents", ledger_url()),
        &entry.dump(),
    ) {
        Ok((201, text)) => Ok(json::parse(&text)
            .ok()
            .and_then(|r| r.str_of("hash").map(|h| h.to_string()))
            .unwrap_or_default()),
        Ok((status, body)) => Err(Response::problem_detail(502, "upstream_failed", &format!("consent record ({status}): {body}"))),
        Err(e) => Err(Response::problem_detail(503, "upstream_unavailable", &format!("ledger unavailable: {e}"))),
    }
}

/// A "use" entry in the consent ledger: evidence, at execution time, that a
/// match or a disclosure relied on a consent. `fields` gives the purpose
/// (match_id, or the scope of a disclosure) and the details that the auditor
/// compares with the grant.
fn use_entry(subject: &str, grant_type: &str, fields: Vec<(&str, json::Json)>, ts: i64) -> json::Json {
    let mut entry = vec![
        ("subject", json::s(subject)),
        ("grant_type", json::s(grant_type)),
        ("action", json::s("use")),
    ];
    entry.extend(fields);
    entry.push(("ts", json::n(ts)));
    json::obj(entry)
}

/// Records that the match of a buyer executed with their participation
/// consent, before the coordinator commits it. A write failure stops the
/// commit. An auto-closed match then has the settlement instruction of the
/// environment but no consent use, which the auditor reports.
fn record_participation_use(subject: &str, match_id: &str) -> Result<String, Response> {
    record_consent(&use_entry(subject, "participation", vec![("match_id", json::s(match_id))], now_secs()))
}

/// The cause of a stopped delegated commit: the answer to relay, and if the
/// seller rejected the order (a 4xx). A resumed retry gets the same 4xx
/// answer.
struct CommitFailure {
    response: Response,
    order_refused: bool,
}

impl From<Response> for CommitFailure {
    fn from(response: Response) -> Self {
        CommitFailure { response, order_refused: false }
    }
}

/// Commits a delegated match: settlement instruction, seller order, dual
/// attribution on the principal's activity trail. `via` is "delegate" (Pat's
/// authority) or "approval" (over-cap, closed by Maya). Returns match_id.
///
/// The match ID is deterministic, thus the ledger and the seller answer an
/// identical instruction or order with 200. A retry (an approval, or the
/// resumed under-cap need of the delegate) records a new mandate use and
/// resumes the writes of the stopped attempt.
fn commit_delegated(
    state: &mut State,
    principal: &str,
    delegate: &str,
    environment_id: &str,
    offer_id: &str,
    tenant: &str,
    price_cents: i64,
    need_context: &str,
    category: &str,
    via: &str,
) -> Result<String, CommitFailure> {
    let match_id = booking_match_id(environment_id, offer_id);
    let ts = now_secs();
    // The mandate is the consent this match executes under: record the use
    // with the scope and price the auditor re-checks against the grant.
    record_consent(&use_entry(
        principal,
        "mandate",
        vec![
            ("delegate", json::s(delegate)),
            ("match_id", json::s(&match_id)),
            ("category", json::s(category)),
            ("price_cents", json::n(price_cents)),
            ("via", json::s(via)),
        ],
        ts,
    ))?;
    // The match now uses the monthly budget, also if the commit stops
    // part-way. A retry replaces the entry of its match.
    release_budget(state, &match_id);
    if let Some(mandate) = state.mandates.iter_mut().find(|m| m.principal == principal && m.delegate == delegate) {
        mandate.spending.push(Spending { match_id: match_id.clone(), price_cents, ts });
    }
    let (seller, carrier_share, platform, ads) = four_way_split(price_cents);
    let instruction = json::obj(vec![
        ("match_id", json::s(&match_id)),
        ("value_cents", json::n(price_cents)),
        (
            "splits",
            json::obj(vec![
                ("seller_cents", json::n(seller)),
                ("network_cents", json::n(carrier_share)),
                ("platform_cents", json::n(platform)),
                ("ads_cents", json::n(ads)),
            ]),
        ),
    ])
    .dump();
    match post_to_ledger(
        &format!("{}/v1/settlements/instructions", ledger_url()),
        &instruction,
    ) {
        Ok((200 | 201, _)) => {}
        Ok((status, body)) => {
            return Err(Response::problem_detail(502, "upstream_failed", &format!("settlement instruction ({status}): {body}")).into())
        }
        Err(e) => return Err(Response::problem_detail(503, "upstream_unavailable", &format!("ledger unavailable: {e}")).into()),
    }
    let order_body = json::obj(vec![
        ("match_id", json::s(&match_id)),
        ("offer_id", json::s(offer_id)),
        ("tenant", json::s(tenant)),
        ("need_context", json::s(need_context)),
    ])
    .dump();
    match request(
        "POST",
        &format!("{}/v1/orders", seller_url()),
        Some(&order_body),
    ) {
        Ok((200 | 201, _)) => {}
        Ok((status, body)) => {
            let order_refused = (400..500).contains(&status);
            if order_refused {
                release_budget(state, &match_id);
            }
            return Err(CommitFailure {
                response: Response::problem_detail(502, "upstream_failed", &format!("order create ({status}): {body}")),
                order_refused,
            });
        }
        Err(e) => return Err(Response::problem_detail(502, "upstream_unavailable", &format!("order create failed: {e}")).into()),
    }
    // Dual attribution on the principal's trail: actor, principal, mandate ref.
    state.activity.push((
        principal.to_string(),
        json::obj(vec![
            ("kind", json::s("delegated-match")),
            ("actor", json::s(delegate)),
            ("principal", json::s(principal)),
            ("mandate", json::b(true)),
            ("via", json::s(via)),
            ("match_id", json::s(&match_id)),
        ]),
    ));
    Ok(match_id)
}

/// Removes a match from the spending of its mandate.
fn release_budget(state: &mut State, match_id: &str) {
    for mandate in state.mandates.iter_mut() {
        mandate.spending.retain(|s| s.match_id != match_id);
    }
}

/// The mandate from the principal to the delegate, if it is not revoked
/// and not expired at `now`.
fn valid_mandate<'a>(mandates: &'a [Mandate], principal: &str, delegate: &str, now: i64) -> Option<&'a Mandate> {
    mandates
        .iter()
        .find(|m| m.principal == principal && m.delegate == delegate && !m.revoked && m.expiry_ts > now)
}

/// True if the mandate lets the delegate close this match now without an approval.
fn delegate_can_close(
    state: &State,
    principal: &str,
    delegate: &str,
    environment_id: &str,
    offer_id: &str,
    price_cents: i64,
) -> bool {
    let now = now_secs();
    valid_mandate(&state.mandates, principal, delegate, now)
        .is_some_and(|m| m.permits(&booking_match_id(environment_id, offer_id), price_cents, now))
}

/// Closes an under-cap delegated match on the authority of the delegate. A commit that
/// stops part-way stays pending, thus the retry of the same need continues with the same
/// environment, offer and match ID. When the seller gives a 4xx for the order, no commit
/// stays pending, and the next statement of the need makes a new dispatch.
/// See poc/contracts/service-behavior.md, "Ownership and retries".
fn commit_under_cap(state: &mut State, commit: PendingCommit) -> Response {
    match commit_delegated(
        state, &commit.principal, &commit.delegate, &commit.environment_id, &commit.offer_id, &commit.tenant,
        commit.price_cents, &commit.need_context, &commit.category, "delegate",
    ) {
        Ok(match_id) => Response::json(
            201,
            &json::obj(vec![
                ("status", json::s("committed")),
                ("match_id", json::s(&match_id)),
                ("via", json::s("delegate")),
            ]),
        ),
        Err(failure) => {
            if !failure.order_refused {
                state.pending_commits.push(commit);
            }
            failure.response
        }
    }
}

fn handle(state: &mut State, req: &Request) -> Response {
    match (req.method.as_str(), req.path.as_str()) {
        ("POST", "/v1/needs") => {
            let body = match json::parse(&req.body) {
                Ok(b) => b,
                Err(_) => return Response::problem(400, "invalid_request"),
            };
            let token = body.str_of("token").unwrap_or("");
            let jurisdiction = body.str_of("jurisdiction").unwrap_or("").to_string();
            // Opaque: read as a string and not parsed here.
            let envelope = match body.str_of("envelope") {
                Some(e) => e.to_string(),
                None => return Response::problem_detail(400, "invalid_request", "envelope required"),
            };

            // Only a verified subscriber, then the consent gate at execution
            // time. A revoked subject gets no match environment.
            let subject = match verify_actor_token(token) {
                Ok(s) => s,
                Err(resp) => return resp,
            };
            match consent_granted(&subject, "participation") {
                Ok(true) => {}
                Ok(false) => {
                    return Response::json(
                        403,
                        &json::obj(vec![
                            ("status", json::s("refused")),
                            ("reason", json::s("participation revoked")),
                        ]),
                    )
                }
                Err(resp) => return resp,
            }

            match attempt_match(state, &subject, &jurisdiction, &envelope, None, false) {
                Ok(Some(response)) => {
                    // A direct match satisfies an earlier open registration of the
                    // same need. Drop that registration. If not, a subsequent
                    // cycle matches it again and makes a duplicate order.
                    let handle = open_handle(&subject, &envelope);
                    state.open_needs.retain(|n| n.handle != handle);
                    Response::json(201, &response)
                }
                Ok(None) => {
                    // No offer fits now. The need stays open, and a subsequent
                    // matching cycle serves it again.
                    let handle = open_handle(&subject, &envelope);
                    if !state.open_needs.iter().any(|n| n.handle == handle) {
                        state.open_needs.push(OpenNeed {
                            subject,
                            jurisdiction,
                            envelope,
                            handle: handle.clone(),
                        });
                    }
                    Response::json(
                        201,
                        &json::obj(vec![
                            ("handle", json::s(&handle)),
                            ("status", json::s("open")),
                        ]),
                    )
                }
                Err(resp) => resp,
            }
        }
        ("POST", "/v1/consents") => {
            let body = match json::parse(&req.body) {
                Ok(b) => b,
                Err(_) => return Response::problem(400, "invalid_request"),
            };
            let token = body.str_of("token").unwrap_or("");
            let grant_type = body.str_of("grant_type").unwrap_or("").to_string();
            let action = body.str_of("action").unwrap_or("").to_string();
            if !matches!(grant_type.as_str(), "participation" | "contribution")
                || !matches!(action.as_str(), "grant" | "revoke")
            {
                return Response::problem_detail(
                    400,
                    "invalid_request",
                    "grant_type (participation|contribution) and action (grant|revoke) required",
                );
            }
            let subject = match verify_actor_token(token) {
                Ok(s) => s,
                Err(resp) => return resp,
            };
            let ts = now_secs();
            let entry = json::obj(vec![
                ("subject", json::s(&subject)),
                ("grant_type", json::s(&grant_type)),
                ("action", json::s(&action)),
                ("ts", json::n(ts)),
            ])
            .dump();
            let hash = match post_to_ledger(
                &format!("{}/v1/consents", ledger_url()),
                &entry,
            ) {
                Ok((201, text)) => match json::parse(&text)
                    .ok()
                    .and_then(|r| r.str_of("hash").map(|h| h.to_string()))
                {
                    Some(h) => h,
                    None => return Response::problem_detail(502, "upstream_failed", "consent record unreadable"),
                },
                Ok((status, body)) => {
                    return Response::problem_detail(502, "upstream_failed", &format!("consent record ({status}): {body}"))
                }
                Err(e) => return Response::problem_detail(503, "upstream_unavailable", &format!("ledger unavailable: {e}")),
            };
            // A new participation grant serves the open needs again
            // immediately. The resumption IS a matching cycle.
            let mut rematched = 0;
            if grant_type == "participation" && action == "grant" {
                rematched = run_cycle(state);
            }
            Response::json(
                201,
                &json::obj(vec![
                    ("subject", json::s(&subject)),
                    ("grant_type", json::s(&grant_type)),
                    ("action", json::s(&action)),
                    ("ts", json::n(ts)),
                    ("hash", json::s(&hash)),
                    ("rematched", json::n(rematched)),
                ]),
            )
        }
        ("POST", "/v1/consents/state") => {
            let body = match json::parse(&req.body) {
                Ok(b) => b,
                Err(_) => return Response::problem(400, "invalid_request"),
            };
            let subject = match verify_actor_token(body.str_of("token").unwrap_or("")) {
                Ok(s) => s,
                Err(resp) => return resp,
            };
            match request(
                "GET",
                &format!("{}/v1/consents/subject/{subject}", ledger_url()),
                None,
            ) {
                Ok((200, text)) => match json::parse(&text) {
                    Ok(c) => Response::json(200, &c),
                    Err(e) => Response::problem_detail(502, "upstream_failed", &format!("bad consent state: {e}")),
                },
                Ok((status, _)) => Response::problem_detail(502, "upstream_failed", &format!("consent lookup ({status})")),
                Err(e) => Response::problem_detail(503, "upstream_unavailable", &format!("ledger unavailable: {e}")),
            }
        }
        // s006.mandate: Maya grants Pat a scoped mandate. Recorded on the
        // consent ledger (immutable history) and held in memory (scope).
        ("POST", "/v1/mandates") => {
            let body = match json::parse(&req.body) {
                Ok(b) => b,
                Err(_) => return Response::problem(400, "invalid_request"),
            };
            let principal = match verify_actor_token(body.str_of("token").unwrap_or("")) {
                Ok(s) => s,
                Err(resp) => return resp,
            };
            let delegate_actor = body.str_of("delegate").unwrap_or("");
            let category = body.str_of("category").unwrap_or("");
            let per_item_limit_cents = body.i64_of("per_item_cents").unwrap_or(0);
            let monthly_budget_cents = body.i64_of("monthly_budget_cents");
            let expiry_ts = body.i64_of("expiry_ts").unwrap_or(now_secs() + 90 * 86400);
            if delegate_actor.is_empty() || category.is_empty() || per_item_limit_cents <= 0 {
                return Response::problem_detail(400, "invalid_request", "delegate, category, per_item_cents required");
            }
            // The budget is optional. But an incorrect value must not give a
            // mandate without a budget.
            if body.get("monthly_budget_cents").is_some() && !monthly_budget_cents.is_some_and(|budget| budget > 0) {
                return Response::problem_detail(400, "invalid_request", "monthly_budget_cents must be a positive integer");
            }
            let delegate = actor_pseudonym(delegate_actor, "person");
            let ts = now_secs();
            let budget_field = monthly_budget_cents.map(|budget| ("monthly_budget_cents", json::n(budget)));
            let mut entry = vec![
                ("subject", json::s(&principal)),
                ("grant_type", json::s("mandate")),
                ("action", json::s("grant")),
                ("delegate", json::s(&delegate)),
                ("category", json::s(category)),
                ("per_item_cents", json::n(per_item_limit_cents)),
            ];
            entry.extend(budget_field.clone());
            entry.extend([("expiry_ts", json::n(expiry_ts)), ("ts", json::n(ts))]);
            let hash = match record_consent(&json::obj(entry)) {
                Ok(h) => h,
                Err(resp) => return resp,
            };
            state.mandates.retain(|m| !(m.principal == principal && m.delegate == delegate));
            state.mandates.push(Mandate {
                principal: principal.clone(),
                delegate: delegate.clone(),
                category: category.to_string(),
                per_item_limit_cents,
                monthly_budget_cents,
                grant_ts: ts,
                expiry_ts,
                revoked: false,
                spending: Vec::new(),
            });
            let mut granted = vec![
                ("principal", json::s(&principal)),
                ("delegate", json::s(&delegate)),
                ("category", json::s(category)),
                ("per_item_cents", json::n(per_item_limit_cents)),
            ];
            granted.extend(budget_field);
            granted.push(("hash", json::s(&hash)));
            Response::json(201, &json::obj(granted))
        }
        ("POST", "/v1/mandates/revoke") => {
            let body = match json::parse(&req.body) {
                Ok(b) => b,
                Err(_) => return Response::problem(400, "invalid_request"),
            };
            let principal = match verify_actor_token(body.str_of("token").unwrap_or("")) {
                Ok(s) => s,
                Err(resp) => return resp,
            };
            let delegate = actor_pseudonym(body.str_of("delegate").unwrap_or(""), "person");
            let entry = json::obj(vec![
                ("subject", json::s(&principal)),
                ("grant_type", json::s("mandate")),
                ("action", json::s("revoke")),
                ("delegate", json::s(&delegate)),
                ("ts", json::n(now_secs())),
            ]);
            let hash = match record_consent(&entry) {
                Ok(h) => h,
                Err(resp) => return resp,
            };
            for m in state.mandates.iter_mut() {
                if m.principal == principal && m.delegate == delegate {
                    m.revoked = true;
                }
            }
            // A revocation also applies immediately to pending work. Held
            // over-cap matches of this mandate cannot get an approval. An
            // incomplete under-cap commit does not resume, also after a new
            // grant.
            state
                .pending_approvals
                .retain(|h| !(h.principal == principal && h.delegate == delegate));
            state
                .pending_commits
                .retain(|p| !(p.principal == principal && p.delegate == delegate));
            Response::json(
                201,
                &json::obj(vec![("revoked", json::b(true)), ("hash", json::s(&hash))]),
            )
        }
        // Pat's delegate workspace: the principals and the scope for which
        // Pat can act (empty immediately after revocation).
        ("POST", "/v1/delegate/workspace") => {
            let body = match json::parse(&req.body) {
                Ok(b) => b,
                Err(_) => return Response::problem(400, "invalid_request"),
            };
            let delegate = match verify_actor_token(body.str_of("token").unwrap_or("")) {
                Ok(s) => s,
                Err(resp) => return resp,
            };
            let now = now_secs();
            let list: Vec<json::Json> = state
                .mandates
                .iter()
                .filter(|m| m.delegate == delegate && !m.revoked && m.expiry_ts > now)
                .map(|m| {
                    let mut scope = vec![
                        ("principal", json::s(&m.principal)),
                        ("category", json::s(&m.category)),
                        ("per_item_cents", json::n(m.per_item_limit_cents)),
                    ];
                    scope.extend(m.monthly_budget_cents.map(|budget| ("monthly_budget_cents", json::n(budget))));
                    scope.extend(m.available_budget_cents("", now).map(|available| ("available_budget_cents", json::n(available))));
                    scope.push(("expiry_ts", json::n(m.expiry_ts)));
                    json::obj(scope)
                })
                .collect();
            Response::json(200, &json::obj(vec![("principals", json::arr(list))]))
        }
        // Pat states a delegated need. The scope check (declared category) is
        // before the environment, and the check of the per-item limit and the
        // monthly budget is at match time. An under-cap match closes on Pat's
        // authority. An over-cap match is held for Maya.
        ("POST", "/v1/delegate/needs") => {
            let body = match json::parse(&req.body) {
                Ok(b) => b,
                Err(_) => return Response::problem(400, "invalid_request"),
            };
            let delegate = match verify_actor_token(body.str_of("token").unwrap_or("")) {
                Ok(s) => s,
                Err(resp) => return resp,
            };
            let principal = actor_pseudonym(body.str_of("principal").unwrap_or(""), "person");
            let category = body.str_of("category").unwrap_or("").to_string();
            let jurisdiction = body.str_of("jurisdiction").unwrap_or("").to_string();
            let envelope = match body.str_of("envelope") {
                Some(e) => e.to_string(),
                None => return Response::problem_detail(400, "invalid_request", "envelope required"),
            };
            let mandate_category = match valid_mandate(&state.mandates, &principal, &delegate, now_secs()) {
                Some(m) => m.category.clone(),
                // No mandate, a revoked mandate, or an expired mandate: the
                // coordinator takes no action.
                None => {
                    return Response::json(
                        403,
                        &json::obj(vec![
                            ("status", json::s("refused")),
                            ("reason", json::s("no valid mandate")),
                        ]),
                    )
                }
            };
            // Fast path: for a declared category that is out of scope, the
            // coordinator rejects the need at submission, with zero
            // environments and zero ledger entries. The check after the match
            // below finds an incorrect declaration, because only the matched
            // offer shows the real category of the sealed need.
            if mandate_category != category {
                return Response::json(
                    403,
                    &json::obj(vec![
                        ("status", json::s("refused")),
                        ("reason", json::s("out of mandate scope")),
                    ]),
                );
            }
            // If the under-cap commit of a need is incomplete, a retry resumes
            // that commit. The mandate check above also applies: an expired
            // mandate rejects the retry (a revocation drops the commit). If
            // the cap, the budget or the scope excludes the pending commit,
            // the commit is dropped and the need gets a new dispatch.
            if let Some(index) = state.pending_commits.iter().position(|p| {
                p.principal == principal && p.delegate == delegate && p.jurisdiction == jurisdiction && p.envelope == envelope
            }) {
                let commit = state.pending_commits.remove(index);
                if commit.category == mandate_category
                    && delegate_can_close(state, &principal, &delegate, &commit.environment_id, &commit.offer_id, commit.price_cents)
                {
                    return commit_under_cap(state, commit);
                }
            }
            // The dispatch is manual, also for a sealed auto-close envelope,
            // thus no match closes in the environment. The coordinator
            // compares the matched price with the cap and the budget, then
            // commits or holds.
            let shortlist = match attempt_match(state, &principal, &jurisdiction, &envelope, None, true) {
                Ok(Some(r)) => r,
                Ok(None) => {
                    return Response::json(
                        201,
                        &json::obj(vec![("status", json::s("no-match"))]),
                    )
                }
                Err(resp) => return resp,
            };
            // The returned handle identifies the shortlist of this dispatch.
            // Use its qualifying entry with the lowest price.
            let Some(sl) = shortlist
                .str_of("handle")
                .and_then(|handle| state.shortlists.iter().rev().find(|s| s.handle == handle))
            else {
                return Response::problem(502, "manual_dispatch_ignored");
            };
            let environment_id = sl.environment_id.clone();
            let need_context = sl.need_context.clone();
            let best = sl
                .entries
                .iter()
                .min_by_key(|e| e.i64_of("price_cents").unwrap_or(i64::MAX))
                .cloned();
            let offer = match best {
                Some(o) => o,
                None => {
                    return Response::json(
                        201,
                        &json::obj(vec![("status", json::s("no-match"))]),
                    )
                }
            };
            let offer_id = offer.str_of("offer_id").unwrap_or("").to_string();
            let tenant = offer.str_of("tenant").unwrap_or("").to_string();
            let price_cents = offer.i64_of("price_cents").unwrap_or(0);
            // Defense against an incorrect declaration. The coordinator cannot
            // read the sealed need, but the category of the matched OFFER is
            // the same (qualifies() makes sure of need.category ==
            // offer.category). Compare the scope of the mandate with this real
            // category, and not with the claim of the delegate. Thus a
            // declaration in scope cannot commit an envelope that is out of
            // scope.
            if offer.str_of("category") != Some(mandate_category.as_str()) {
                return Response::json(
                    403,
                    &json::obj(vec![
                        ("status", json::s("refused")),
                        ("reason", json::s("out of mandate scope")),
                    ]),
                );
            }
            if delegate_can_close(state, &principal, &delegate, &environment_id, &offer_id, price_cents) {
                commit_under_cap(
                    state,
                    PendingCommit {
                        principal,
                        delegate,
                        jurisdiction,
                        envelope,
                        environment_id,
                        offer_id,
                        tenant,
                        price_cents,
                        need_context,
                        category: mandate_category,
                    },
                )
            } else {
                // Over cap: match permitted, closing WITHHELD for approval.
                let handle = handle_for(&format!("{environment_id}|{offer_id}"));
                state.pending_approvals.push(PendingApproval {
                    handle: handle.clone(),
                    principal: principal.clone(),
                    delegate: delegate.clone(),
                    environment_id,
                    offer_id,
                    tenant,
                    price_cents,
                    need_context,
                    category: mandate_category,
                });
                state.activity.push((
                    principal.clone(),
                    json::obj(vec![
                        ("kind", json::s("approval-requested")),
                        ("actor", json::s(&delegate)),
                        ("principal", json::s(&principal)),
                        ("handle", json::s(&handle)),
                    ]),
                ));
                Response::json(
                    201,
                    &json::obj(vec![
                        ("status", json::s("held-for-approval")),
                        ("handle", json::s(&handle)),
                    ]),
                )
            }
        }
        ("POST", "/v1/mandates/approve") => {
            let body = match json::parse(&req.body) {
                Ok(b) => b,
                Err(_) => return Response::problem(400, "invalid_request"),
            };
            let principal = match verify_actor_token(body.str_of("token").unwrap_or("")) {
                Ok(s) => s,
                Err(resp) => return resp,
            };
            let handle = body.str_of("handle").unwrap_or("").to_string();
            // The hold stays until its commit is successful. After an incomplete commit,
            // the retry of the principal continues the writes. Only a committed approval
            // goes out of the list of pending approvals. Thus its replay finds no entry.
            let approval = match state
                .pending_approvals
                .iter()
                .find(|h| h.handle == handle && h.principal == principal)
            {
                Some(h) => h.clone(),
                None => return Response::problem(404, "held_match_not_found"),
            };
            // At the approval, the mandate must apply to the held match. The
            // coordinator examines the expiry and the category again, but not
            // the cap or the budget.
            // See poc/contracts/service-behavior.md, "Ownership and retries".
            if valid_mandate(&state.mandates, &approval.principal, &approval.delegate, now_secs())
                .filter(|m| m.category == approval.category)
                .is_none()
            {
                return Response::problem(403, "mandate_not_valid");
            }
            let match_id = match commit_delegated(
                state, &approval.principal, &approval.delegate, &approval.environment_id,
                &approval.offer_id, &approval.tenant, approval.price_cents, &approval.need_context, &approval.category, "approval",
            ) {
                Ok(m) => m,
                Err(failure) => return failure.response,
            };
            state
                .pending_approvals
                .retain(|h| !(h.handle == handle && h.principal == principal));
            Response::json(
                201,
                &json::obj(vec![
                    ("status", json::s("committed")),
                    ("match_id", json::s(&match_id)),
                    ("via", json::s("approval")),
                ]),
            )
        }
        // s008.mediation: Maya grants a scoped disclosure with a time limit
        // for a support case. The consent ledger records the grant with her
        // pseudonymous subject. The platform case gets the artifact, which
        // expires after ttl, but not her identity.
        ("POST", "/v1/disclosures") => {
            let body = match json::parse(&req.body) {
                Ok(b) => b,
                Err(_) => return Response::problem(400, "invalid_request"),
            };
            let subject = match verify_actor_token(body.str_of("token").unwrap_or("")) {
                Ok(s) => s,
                Err(resp) => return resp,
            };
            let case_id = body.str_of("case_id").unwrap_or("").to_string();
            let artifact = body.str_of("artifact").unwrap_or("").to_string();
            let ttl = body.i64_of("ttl_secs").unwrap_or(2).clamp(1, 3600);
            if case_id.is_empty() || artifact.is_empty() {
                return Response::problem_detail(400, "invalid_request", "case_id and artifact required");
            }
            let ts = now_secs();
            let expiry_ts = ts + ttl;
            // Consent ledger: the immutable grant for this case, with its
            // expiry. The scope is only this one case.
            let entry = json::obj(vec![
                ("subject", json::s(&subject)),
                ("grant_type", json::s("disclosure")),
                ("action", json::s("grant")),
                ("scope", json::s(&case_id)),
                ("expiry_ts", json::n(expiry_ts)),
                ("ts", json::n(ts)),
            ]);
            let hash = match record_consent(&entry) {
                Ok(h) => h,
                Err(resp) => return resp,
            };
            // Deliver the artifact to the case (read-only, time-boxed).
            let deliver = json::obj(vec![
                ("case_id", json::s(&case_id)),
                ("artifact", json::s(&artifact)),
                ("expiry_ts", json::n(expiry_ts)),
            ])
            .dump();
            // platform-svc accepts the delivery only with the per-build
            // ledger write token of the two services, in the header that
            // ledger appends use.
            let authorization = ledger_write_authorization();
            let headers: Vec<(&str, &str)> = authorization.iter().map(|value| ("Authorization", value.as_str())).collect();
            match request_with_headers(
                "POST",
                &format!("{}/v1/support/cases/disclosure/grant", platform_url()),
                Some(&deliver),
                &headers,
            ) {
                Ok((200, _)) => {}
                Ok((status, body)) => {
                    return Response::problem_detail(502, "upstream_failed", &format!("disclosure delivery ({status}): {body}"))
                }
                Err(e) => return Response::problem_detail(503, "upstream_unavailable", &format!("platform unavailable: {e}")),
            }
            // The delivery is the use of this grant, inside its one-case scope.
            if let Err(resp) = record_consent(&use_entry(
                &subject,
                "disclosure",
                vec![("scope", json::s(&case_id))],
                now_secs(),
            )) {
                return resp;
            }
            Response::json(
                201,
                &json::obj(vec![
                    ("case_id", json::s(&case_id)),
                    ("scope", json::s(&case_id)),
                    ("expiry_ts", json::n(expiry_ts)),
                    ("hash", json::s(&hash)),
                ]),
            )
        }
        // Maya's activity trail: all delegated actions in her name.
        ("POST", "/v1/activity") => {
            let body = match json::parse(&req.body) {
                Ok(b) => b,
                Err(_) => return Response::problem(400, "invalid_request"),
            };
            let principal = match verify_actor_token(body.str_of("token").unwrap_or("")) {
                Ok(s) => s,
                Err(resp) => return resp,
            };
            let list: Vec<json::Json> = state
                .activity
                .iter()
                .filter(|(p, _)| *p == principal)
                .map(|(_, e)| e.clone())
                .collect();
            Response::json(200, &json::obj(vec![("activity", json::arr(list))]))
        }
        ("POST", "/v1/offers/published") => {
            // A new offer can fit an open need, thus this event from
            // seller-svc starts a matching cycle. seller-svc sends it from a
            // detached thread, and again after a transport error or a 5xx. The
            // cycle removes each need that it matches, thus a repeated event
            // cannot match or order a need again. It only dispatches the open
            // needs again, each in a new attested environment. The consent
            // gate in the cycle makes a revocation silent.
            let rematched = run_cycle(state);
            Response::json(200, &json::obj(vec![("rematched", json::n(rematched))]))
        }
        ("GET", "/v1/needs/contributions") => {
            // Aggregate-insights feed (s003 minimal): the COUNT of open needs
            // with a subject that grants aggregate contribution at this time.
            // It contains only counts, no identity and no need content.
            let mut contributions = 0i64;
            for need in &state.open_needs {
                match consent_granted(&need.subject, "contribution") {
                    Ok(true) => contributions += 1,
                    Ok(false) => {}
                    Err(resp) => return resp,
                }
            }
            Response::json(
                200,
                &json::obj(vec![("contributions", json::n(contributions))]),
            )
        }
        ("POST", "/v1/bookings") => {
            let body = match json::parse(&req.body) {
                Ok(b) => b,
                Err(_) => return Response::problem(400, "invalid_request"),
            };
            let (handle, offer_id) = match (body.str_of("handle"), body.str_of("offer_id")) {
                (Some(h), Some(o)) => (h.to_string(), o.to_string()),
                _ => return Response::problem_detail(400, "invalid_request", "handle, offer_id required"),
            };
            // slot_id is optional. A fitting need (s002) books an appointment.
            // A plain accept (s005) commits with no slot.
            let slot_id = body.str_of("slot_id").unwrap_or("").to_string();
            let index = match state.shortlists.iter().position(|s| s.handle == handle) {
                Some(i) => i,
                None => return Response::problem(404, "unknown_handle"),
            };
            if let Some(booking) = &state.shortlists[index].booking {
                if booking.str_of("offer_id") == Some(offer_id.as_str())
                    && booking.str_of("slot_id") == Some(slot_id.as_str()) {
                    return Response::json(200, booking);
                }
                return Response::problem(409, "already_booked");
            }
            // A booking is an execution. It has the same participation gate as
            // a direct match, and then the consent evidence before the
            // commitment.
            let subject = state.shortlists[index].subject.clone();
            match consent_granted(&subject, "participation") {
                Ok(true) => {}
                Ok(false) => {
                    return Response::json(
                        403,
                        &json::obj(vec![
                            ("status", json::s("refused")),
                            ("reason", json::s("participation revoked")),
                        ]),
                    )
                }
                Err(resp) => return resp,
            }
            let (environment_id, need_context, entry) = {
                let sl = &state.shortlists[index];
                let entry = match sl
                    .entries
                    .iter()
                    .find(|e| e.str_of("offer_id") == Some(offer_id.as_str()))
                {
                    Some(e) => e.clone(),
                    None => return Response::problem(404, "offer_not_on_shortlist"),
                };
                (sl.environment_id.clone(), sl.need_context.clone(), entry)
            };
            // The offer must have the requested slot. Without a requested
            // slot, there is no appointment and no rejection.
            let appointment_day = if slot_id.is_empty() {
                String::new()
            } else {
                match entry
                    .get("fitting_slots")
                    .and_then(|s| s.as_arr())
                    .and_then(|slots| {
                        slots
                            .iter()
                            .find(|s| s.str_of("slot_id") == Some(slot_id.as_str()))
                            .and_then(|s| s.str_of("day").map(|d| d.to_string()))
                    }) {
                    Some(d) => d,
                    None => return Response::problem(404, "slot_not_offered"),
                }
            };
            let tenant = entry.str_of("tenant").unwrap_or("").to_string();
            let price_cents = entry.i64_of("price_cents").unwrap_or(0);
            let match_id = booking_match_id(&environment_id, &offer_id);
            if let Err(resp) = record_participation_use(&subject, &match_id) {
                return resp;
            }

            // The booking IS the commitment. The settlement instruction is
            // first, and without it there is no order. Then the seller order
            // comes with the appointment. It contains only the need context
            // and no identity.
            // The seller/carrier/platform values always come from the offer
            // price.
            let (seller, carrier_share, platform, _ads) = four_way_split(price_cents);
            // s005.attribution: a boosted offer includes campaign credit. The
            // ad commitment is money from the advertiser in addition to the
            // price (the seller revenue does not change). The agency and the
            // creator each get a part, and the recorded campaign budget
            // decreases.
            let campaign = entry.get("campaign");
            let ad_cents = campaign.and_then(|c| c.i64_of("ad_cents")).unwrap_or(0);
            let value_cents = price_cents + ad_cents;
            let splits = if ad_cents > 0 {
                let (agency, creator) = ad_partner_credit_split(ad_cents);
                json::obj(vec![
                    ("seller_cents", json::n(seller)),
                    ("network_cents", json::n(carrier_share)),
                    ("platform_cents", json::n(platform)),
                    ("agency_cents", json::n(agency)),
                    ("creator_cents", json::n(creator)),
                ])
            } else {
                json::obj(vec![
                    ("seller_cents", json::n(seller)),
                    ("network_cents", json::n(carrier_share)),
                    ("platform_cents", json::n(platform)),
                    ("ads_cents", json::n(0)),
                ])
            };
            let instruction = json::obj(vec![
                ("match_id", json::s(&match_id)),
                ("value_cents", json::n(value_cents)),
                ("splits", splits),
            ])
            .dump();
            match post_to_ledger(
                &format!("{}/v1/settlements/instructions", ledger_url()),
                &instruction,
            ) {
                Ok((200 | 201, _)) => {}
                Ok((status, body)) => {
                    return Response::problem_detail(502, "upstream_failed", &format!("settlement instruction ({status}): {body}"))
                }
                Err(e) => return Response::problem_detail(503, "upstream_unavailable", &format!("ledger unavailable: {e}")),
            }
            let order_body = json::obj(vec![
                ("match_id", json::s(&match_id)),
                ("offer_id", json::s(&offer_id)),
                ("tenant", json::s(&tenant)),
                ("need_context", json::s(&need_context)),
                ("slot_id", json::s(&slot_id)),
                ("slot_day", json::s(&appointment_day)),
            ])
            .dump();
            match request(
                "POST",
                &format!("{}/v1/orders", seller_url()),
                Some(&order_body),
            ) {
                Ok((200 | 201, _)) => {}
                Ok((status, body)) => {
                    return Response::problem_detail(502, "upstream_failed", &format!("order create ({status}): {body}"))
                }
                Err(e) => return Response::problem_detail(502, "upstream_unavailable", &format!("order create failed: {e}")),
            }
            // Record the ad attribution and decrease the campaign budget. The
            // settlement is durable at this point. Thus an attribution error
            // gives a log entry and does not stop the commit (best-effort, like
            // the ledger->ads credit flow).
            if ad_cents > 0 {
                if let Some(c) = campaign {
                    let attribution = json::obj(vec![
                        ("campaign_id", json::s(c.str_of("campaign_id").unwrap_or(""))),
                        ("asset_id", json::s(c.str_of("asset_id").unwrap_or(""))),
                        ("match_id", json::s(&match_id)),
                    ])
                    .dump();
                    match request(
                        "POST",
                        &format!("{}/v1/attributions", ads_url()),
                        Some(&attribution),
                    ) {
                        Ok((201, _)) => {}
                        Ok((status, body)) => eprintln!("attribution ({status}): {body} (request {})", request_id()),
                        Err(e) => eprintln!("attribution failed: {e} (request {})", request_id()),
                    }
                }
            }
            state.orders.push((handle.clone(), match_id.clone()));
            state
                .notifications
                .push((handle.clone(), String::from("booking-confirmed")));
            let mut resp = vec![
                ("handle", json::s(&handle)),
                ("match_id", json::s(&match_id)),
                ("offer_id", json::s(&offer_id)),
                ("slot_id", json::s(&slot_id)),
                ("slot_day", json::s(&appointment_day)),
                ("state", json::s("committed")),
            ];
            if ad_cents > 0 {
                resp.push(("boosted", json::b(true)));
            }
            let booking = json::obj(resp);
            state.shortlists[index].booking = Some(booking.clone());
            Response::json(201, &booking)
        }
        _ => {
            if let ("GET", Some(handle)) =
                (req.method.as_str(), req.path.strip_prefix("/v1/notifications/"))
            {
                let list: Vec<json::Json> = state
                    .notifications
                    .iter()
                    .filter(|(h, _)| h == handle)
                    .map(|(_, kind)| json::obj(vec![("kind", json::s(kind))]))
                    .collect();
                return Response::json(
                    200,
                    &json::obj(vec![("notifications", json::arr(list))]),
                );
            }
            if let ("GET", Some(handle)) =
                (req.method.as_str(), req.path.strip_prefix("/v1/orders/"))
            {
                let match_id = match state.orders.iter().find(|(h, _)| h == handle) {
                    Some((_, m)) => m.clone(),
                    None => return Response::problem(404, "unknown_handle"),
                };
                return match request(
                    "GET",
                    &format!("{}/v1/orders/match/{match_id}", seller_url()),
                    None,
                ) {
                    Ok((200, text)) => match json::parse(&text) {
                        Ok(order) => {
                            let seller_state = order.str_of("state").unwrap_or("unknown");
                            Response::json(
                                200,
                                &json::obj(vec![
                                    ("handle", json::s(handle)),
                                    ("status", json::s(buyer_status(seller_state))),
                                ]),
                            )
                        }
                        Err(e) => Response::problem_detail(502, "upstream_failed", &format!("bad order: {e}")),
                    },
                    Ok((status, _)) => Response::problem_detail(502, "upstream_failed", &format!("order lookup ({status})")),
                    Err(e) => Response::problem_detail(503, "upstream_unavailable", &format!("seller unavailable: {e}")),
                };
            }
            Response::problem(404, "not_found")
        }
    }
}

fn main() -> std::io::Result<()> {
    serve_app(
        ServiceInfo {
            name: "fabric-coordinator",
            version: env!("CARGO_PKG_VERSION"),
        },
        State {
            orders: Vec::new(),
            shortlists: Vec::new(),
            notifications: Vec::new(),
            open_needs: Vec::new(),
            mandates: Vec::new(),
            pending_approvals: Vec::new(),
            pending_commits: Vec::new(),
            activity: Vec::new(),
        },
        handle,
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn handle_is_deterministic_and_short() {
        let a = handle_for("match-1");
        let b = handle_for("match-1");
        let c = handle_for("match-2");
        assert_eq!(a, b);
        assert_ne!(a, c);
        assert_eq!(a.len(), 16);
    }

    #[test]
    fn booking_match_id_matches_the_sealed_derivation() {
        // Must stay sha256("<environment_id>|<offer_id>"), the formula that
        // slice-runtime uses for auto-closed matches. Thus manual bookings
        // refer to the environment that made them.
        let a = booking_match_id("env-1", "offer-1");
        let b = sha256::hex_digest("env-1|offer-1".as_bytes());
        assert_eq!(a, b);
        assert_ne!(a, booking_match_id("env-1", "offer-2"));
    }

    #[test]
    fn subject_is_pseudonymous_and_stable() {
        let a = actor_pseudonym("maya", "person");
        let b = actor_pseudonym("maya", "person");
        let c = actor_pseudonym("elena", "person");
        assert_eq!(a, b);
        assert_ne!(a, c);
        assert_eq!(a.len(), 16);
        // A prefix of a hex digest. Thus it cannot contain a part of an
        // actor name.
        assert!(a.chars().all(|ch| ch.is_ascii_hexdigit()), "not a hex digest: {a}");
    }

    #[test]
    fn open_handle_is_stable_per_subject_and_envelope() {
        let a = open_handle("subj1", "{\"category\":\"dresses\"}");
        let b = open_handle("subj1", "{\"category\":\"dresses\"}");
        let c = open_handle("subj1", "{\"category\":\"decanters\"}");
        assert_eq!(a, b);
        assert_ne!(a, c);
        assert_eq!(a.len(), 16);
    }

    #[test]
    fn the_monthly_budget_counts_each_match_of_the_month_one_time() {
        const MONTH: i64 = 30 * 86400;
        let spending = |id: &str, price_cents: i64, ts: i64| Spending { match_id: id.to_string(), price_cents, ts };
        let mut mandate = Mandate {
            principal: String::from("maya"),
            delegate: String::from("pat"),
            category: String::from("housewares"),
            per_item_limit_cents: 14000,
            monthly_budget_cents: Some(25000),
            grant_ts: 1000,
            expiry_ts: 1000 + 3 * MONTH,
            revoked: false,
            spending: vec![spending("m1", 12000, 1000), spending("m2", 12000, 1001)],
        };
        assert_eq!(mandate.available_budget_cents("", 1002), Some(1000));
        assert!(mandate.permits("m3", 1000, 1002) && !mandate.permits("m3", 1001, 1002));
        // A retry does not count its own match.
        assert_eq!(mandate.available_budget_cents("m2", 1002), Some(13000));
        assert!(mandate.permits("m2", 12000, 1002));
        // The budget starts again after 30 days, and not before.
        assert_eq!(mandate.available_budget_cents("", 1000 + MONTH - 1), Some(1000));
        assert_eq!(mandate.available_budget_cents("", 1000 + MONTH), Some(25000));
        // The per-item limit applies also when the budget is sufficient.
        assert!(!mandate.permits("m3", 14001, 1000 + MONTH));
        // The approvals of the principal can go above the budget.
        mandate.spending.push(spending("m3", 18000, 1002));
        assert_eq!(mandate.available_budget_cents("", 1002), Some(0));
        // Without a budget, only the per-item limit applies.
        mandate.monthly_budget_cents = None;
        assert_eq!(mandate.available_budget_cents("", 1002), None);
        assert!(mandate.permits("m4", 14000, 1002));
    }

    #[test]
    fn buyer_status_mapping() {
        assert_eq!(buyer_status("committed"), "in-progress");
        assert_eq!(buyer_status("provisioning"), "in-progress");
        assert_eq!(buyer_status("fulfilled"), "delivered");
        assert_eq!(buyer_status("settled"), "delivered");
        assert_eq!(buyer_status("weird"), "unknown");
    }
}
