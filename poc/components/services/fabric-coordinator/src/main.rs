// LICENSEURI https://yuruna.link/license
// Copyright (c) 2026 by Alisson Sol et al.
// GUID: 423c095d-8b10-4f4b-bba6-9a8738d083e8
// AmisAd POC fabric-coordinator: routes need envelopes to match
// environments and relays results. By construction this service NEVER parses
// the envelope - it is carried as an opaque string from the buyer to the
// environment; only the slice-runtime opens it. Manual-policy needs
// (s002.fitting) come back as a shortlist: nothing commits until the buyer
// books, and the coordinator is the buyer's only surface, so it also keeps
// the per-handle notification log the scenarios assert on.
// s003.silence: a need with no fitting offer stays OPEN; every execution is
// gated on the subject's participation consent (checked against ledger-svc
// at execution time, absent history = granted). Pause revokes only
// participation. A matching cycle re-serves open needs when a seller publishes
// an offer or the buyer uses Resume to grant participation again.
// s010.certification: every match records a consent-ledger "use" entry
// naming the consent it relied on (participation for a buyer's own match, the
// mandate for a delegated one) before the coordinator commits anything for
// it, and a disclosure records its use once delivered, so the auditor can
// replay the chain and prove each one was allowed at the moment it executed.

use amisad_common::{ad_partner_credit_split, correlation_id, four_way_split, json, ledger_write_authorization, post_to_ledger, request, request_with_headers, serve_app, sha256, Request, Response, ServiceInfo};
use std::time::{SystemTime, UNIX_EPOCH};

struct Shortlist {
    handle: String,
    subject: String, // whose need produced it; a booking executes under this subject's consent
    environment_id: String,
    need_context: String,
    entries: Vec<json::Json>,
    booking: Option<json::Json>,
}

struct OpenNeed {
    subject: String,
    jurisdiction: String,
    envelope: String, // opaque here, like everywhere upstream
    handle: String,
}

/// A delegated-authority mandate (s006.mandate): Maya (principal) grants Pat
/// (delegate) closing authority in a scope. Scope lives here; the immutable
/// grant/revoke history lives on the consent ledger.
struct Mandate {
    principal: String, // subject hash
    delegate: String,  // subject hash
    category: String,
    per_item_limit_cents: i64,
    expiry_ts: i64,
    revoked: bool,
}

/// An over-cap match awaiting the principal's approval (s006 step 5): the
/// offer is chosen but NOTHING commits until Maya approves.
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

/// An under-cap delegated commit that failed part-way (s006 step 4), kept so
/// the delegate's retry of the same need resumes it instead of dispatching
/// anew. The same need is the same opaque envelope for the same jurisdiction,
/// stated by the same delegate for the same principal.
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

/// Pseudonymous consent subject: derived from the verified identity, stable
/// across tokens, and the only buyer key the consent ledger ever sees.
fn actor_pseudonym(actor: &str, class: &str) -> String {
    sha256::hex_digest(format!("{actor}|{class}|subject").as_bytes())[..16].to_string()
}

/// Stable handle for an open (not yet matched) need.
fn open_handle(subject: &str, envelope: &str) -> String {
    sha256::hex_digest(format!("{subject}|{envelope}|open").as_bytes())[..16].to_string()
}

fn now_secs() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

/// The id of the request being handled, for the coordinator's own stderr
/// lines: the X-Request-Id its answer carries and its calls forward.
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

/// The execution-time consent check. Absent history reads as granted (signup
/// implies participation); only an explicit ledger revoke blocks matching.
fn consent_granted(subject: &str, grant_type: &str) -> Result<bool, Response> {
    match request(
        "GET",
        &format!("{}/v1/consents/subject/{subject}", ledger_url()),
        None,
    ) {
        Ok((200, text)) => match json::parse(&text) {
            // Fail CLOSED on anything unexpected: for a kill switch, only an
            // explicit granted/none may pass, not a missing field.
            Ok(c) => Ok(matches!(c.str_of(grant_type), Some("granted") | Some("none"))),
            Err(e) => Err(Response::problem_detail(502, "upstream_failed", &format!("bad consent state: {e}"))),
        },
        Ok((status, _)) => Err(Response::problem_detail(502, "upstream_failed", &format!("consent lookup ({status})"))),
        Err(e) => Err(Response::problem_detail(503, "upstream_unavailable", &format!("ledger unavailable: {e}"))),
    }
}

/// Same derivation the match environment uses for auto-closed matches, so a
/// manual booking's match ID is coherent with the attestation trail of the
/// environment that produced its shortlist.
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
/// public catalog fetch, sealed dispatch, then commit - a shortlist is
/// delivered (manual policy) or an order is created (auto-close).
/// Ok(Some(response)) when something was delivered/committed, Ok(None) when
/// no offer fits (the need can stay open), Err(response) on infrastructure
/// errors. handle_override keeps an open need's handle stable across cycles.
/// manual_only dispatches with policy "manual", so the environment returns a
/// shortlist whatever the sealed envelope says; a match record that comes
/// back anyway is refused before anything is recorded or ordered for it.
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

    // 2. Offers are public; fetch the jurisdiction's catalog.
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

    // 3. Active campaigns for this region are public and travel in with the
    // offers (s005.attribution). The coordinator never sees the need category
    // (sealed), so the environment picks the campaign that fits.
    let campaigns = match request(
        "GET",
        &format!("{}/v1/campaigns/region/{jurisdiction}", ads_url()),
        None,
    ) {
        Ok((200, text)) => json::parse(&text)
            .ok()
            .and_then(|c| c.get("campaigns").cloned())
            .unwrap_or_else(|| json::arr(Vec::new())),
        // Ads are non-critical: a missing campaign feed just means no boost.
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
    // An aborted environment (isolation fault, s004.failover) retries
    // AUTOMATICALLY: a fresh environment in the same compliant placement, up
    // to three attempts total. Fail-safe is the environment's job; recovery
    // is the fabric's.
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

    // 4a. Manual policy: the environment returned a shortlist, not a match.
    // Deliver it (notification) and commit NOTHING - no seller order exists
    // until the buyer books.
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

    // A manual dispatch that comes back closed: the environment ignored the
    // policy and posted its own settlement instruction. Recording a use or
    // ordering would back a closing nobody decided; refusing leaves that
    // instruction unbacked, which the auditor reports.
    if manual_only {
        let environment_id = match_record.str_of("environment_id").unwrap_or("");
        return Err(Response::problem_detail(
            502,
            "manual_dispatch_ignored",
            &format!("environment {environment_id} returned a match record"),
        ));
    }

    // 4b. Committed order to the seller: need context only, no identity.
    // The environment already closed the match, so the consent evidence is
    // recorded before the seller sees the order.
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

/// A matching cycle over the open needs: consent-gated per subject, matched
/// needs leave the list, infrastructure errors keep the need open (a cycle
/// never drops a need). Returns how many needs matched.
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

/// A consent-ledger "use" entry: the execution-time evidence that a consent
/// was relied on. `fields` names what it was used for (match_id, or the scope
/// of a disclosure) plus any detail the auditor checks against the grant.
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

/// Record that a buyer's own match executed under their participation
/// consent, before the coordinator commits anything for it; a failed write
/// stops the commit. An auto-closed match already has the environment's
/// settlement instruction, so a failure there leaves an unbacked match that
/// the auditor reports rather than one that passes silently.
fn record_participation_use(subject: &str, match_id: &str) -> Result<String, Response> {
    record_consent(&use_entry(subject, "participation", vec![("match_id", json::s(match_id))], now_secs()))
}

/// Why a delegated commit stopped: the answer to relay, and whether the seller
/// refused the order outright (a 4xx), an answer a resumed retry would only
/// repeat.
struct CommitFailure {
    response: Response,
    order_refused: bool,
}

impl From<Response> for CommitFailure {
    fn from(response: Response) -> Self {
        CommitFailure { response, order_refused: false }
    }
}

/// Commit a delegated match: settlement instruction, seller order, dual
/// attribution on the principal's activity trail. `via` is "delegate" (Pat's
/// own authority) or "approval" (over-cap, closed by Maya). Returns match_id.
/// The match ID is deterministic, so the ledger and the seller answer an
/// identical instruction or order with 200: a retry after a failed attempt
/// (an approval, or the delegate's resumed under-cap need) records another
/// mandate use and resumes the writes that attempt made.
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
        now_secs(),
    ))?;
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
            return Err(CommitFailure {
                response: Response::problem_detail(502, "upstream_failed", &format!("order create ({status}): {body}")),
                order_refused: (400..500).contains(&status),
            })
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

/// The principal's mandate to the delegate, when it is neither revoked nor
/// expired at `now`.
fn valid_mandate<'a>(mandates: &'a [Mandate], principal: &str, delegate: &str, now: i64) -> Option<&'a Mandate> {
    mandates
        .iter()
        .find(|m| m.principal == principal && m.delegate == delegate && !m.revoked && m.expiry_ts > now)
}

/// Close an under-cap delegated match on the delegate's authority. A commit
/// that fails part-way stays pending, so the delegate's retry of the same need
/// resumes it with the same environment, offer and match ID: the instruction
/// and order the failed attempt wrote replay with 200, as on the approval
/// path, instead of a new dispatch leaving them without their order. A seller
/// that refuses the order outright (a 4xx, such as a conflict or an offer it
/// no longer knows) would refuse every resumed retry too, so that commit is
/// not kept and the next statement of the need dispatches anew; a 5xx or a
/// lost connection keeps it.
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
            // Opaque: read as a string, never parsed here.
            let envelope = match body.str_of("envelope") {
                Some(e) => e.to_string(),
                None => return Response::problem_detail(400, "invalid_request", "envelope required"),
            };

            // Verified subscriber only, then the execution-time consent gate:
            // no match environment is ever created for a revoked subject.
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
                    // A direct match satisfies any earlier open registration
                    // of the same need - drop it, or a later cycle would
                    // re-match it into a duplicate order.
                    let handle = open_handle(&subject, &envelope);
                    state.open_needs.retain(|n| n.handle != handle);
                    Response::json(201, &response)
                }
                Ok(None) => {
                    // No fitting offer today: the need stays open and will be
                    // re-served by a later matching cycle.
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
            // Re-granting participation re-serves the open needs immediately:
            // resumption IS a matching cycle.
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
            let expiry_ts = body.i64_of("expiry_ts").unwrap_or(now_secs() + 90 * 86400);
            if delegate_actor.is_empty() || category.is_empty() || per_item_limit_cents <= 0 {
                return Response::problem_detail(400, "invalid_request", "delegate, category, per_item_cents required");
            }
            let delegate = actor_pseudonym(delegate_actor, "person");
            let ts = now_secs();
            let entry = json::obj(vec![
                ("subject", json::s(&principal)),
                ("grant_type", json::s("mandate")),
                ("action", json::s("grant")),
                ("delegate", json::s(&delegate)),
                ("category", json::s(category)),
                ("per_item_cents", json::n(per_item_limit_cents)),
                ("expiry_ts", json::n(expiry_ts)),
                ("ts", json::n(ts)),
            ]);
            let hash = match record_consent(&entry) {
                Ok(h) => h,
                Err(resp) => return resp,
            };
            state.mandates.retain(|m| !(m.principal == principal && m.delegate == delegate));
            state.mandates.push(Mandate {
                principal: principal.clone(),
                delegate: delegate.clone(),
                category: category.to_string(),
                per_item_limit_cents,
                expiry_ts,
                revoked: false,
            });
            Response::json(
                201,
                &json::obj(vec![
                    ("principal", json::s(&principal)),
                    ("delegate", json::s(&delegate)),
                    ("category", json::s(category)),
                    ("per_item_cents", json::n(per_item_limit_cents)),
                    ("hash", json::s(&hash)),
                ]),
            )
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
            // Revocation is immediate for pending work too: any over-cap match
            // held under this mandate can no longer be approved, and an
            // under-cap commit that failed part-way is not resumed, even after
            // a re-grant.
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
        // Pat's delegate workspace: the principals + scope he can still act
        // under (empty immediately after revocation).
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
                    json::obj(vec![
                        ("principal", json::s(&m.principal)),
                        ("category", json::s(&m.category)),
                        ("per_item_cents", json::n(m.per_item_limit_cents)),
                        ("expiry_ts", json::n(m.expiry_ts)),
                    ])
                })
                .collect();
            Response::json(200, &json::obj(vec![("principals", json::arr(list))]))
        }
        // Pat states a delegated need. Scope (declared category) is checked
        // BEFORE any environment; the per-item limit is checked at match time:
        // under cap closes on Pat's authority, over cap is HELD for Maya.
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
            let (per_item, mandate_category) = match valid_mandate(&state.mandates, &principal, &delegate, now_secs()) {
                Some(m) => (m.per_item_limit_cents, m.category.clone()),
                // No mandate, revoked, or expired: nothing may happen.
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
            // Fast path: an honestly-declared out-of-scope category refuses at
            // submission with zero environments and zero ledger entries. A
            // dishonest declaration is caught post-match below (the sealed
            // need's real category is only visible via the matched offer).
            if mandate_category != category {
                return Response::json(
                    403,
                    &json::obj(vec![
                        ("status", json::s("refused")),
                        ("reason", json::s("out of mandate scope")),
                    ]),
                );
            }
            // A retry of a need whose under-cap commit failed part-way resumes
            // that commit. The mandate check above still applies, so an
            // expired mandate refuses the retry (revocation already dropped
            // the commit); a pending commit the current mandate's cap or scope
            // no longer covers (a re-grant changed them) is dropped, and the
            // need is dispatched anew.
            if let Some(index) = state.pending_commits.iter().position(|p| {
                p.principal == principal && p.delegate == delegate && p.jurisdiction == jurisdiction && p.envelope == envelope
            }) {
                let commit = state.pending_commits.remove(index);
                if commit.price_cents <= per_item && commit.category == mandate_category {
                    return commit_under_cap(state, commit);
                }
            }
            // Manual dispatch, whatever the sealed envelope says, so nothing
            // closes inside the environment; the coordinator decides
            // commit-vs-hold from the matched price against the cap.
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
            // The shortlist this dispatch delivered, found by the handle it
            // returned; take its cheapest qualifying entry.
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
            // Defense against a spoofed declaration: the coordinator cannot
            // read the sealed need, but the matched OFFER's category equals it
            // (qualifies() enforces need.category == offer.category). Bind the
            // mandate scope to the real matched category, not the delegate's
            // out-of-band claim, so an in-scope declaration around an
            // out-of-scope envelope cannot commit.
            if offer.str_of("category") != Some(mandate_category.as_str()) {
                return Response::json(
                    403,
                    &json::obj(vec![
                        ("status", json::s("refused")),
                        ("reason", json::s("out of mandate scope")),
                    ]),
                );
            }
            if price_cents <= per_item {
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
            // The hold stays until its commit succeeds: a failed commit keeps
            // it for the principal's retry, which resumes the writes. Only a
            // committed approval leaves the list of pending approvals, so its replay finds
            // nothing.
            let approval = match state
                .pending_approvals
                .iter()
                .find(|h| h.handle == handle && h.principal == principal)
            {
                Some(h) => h.clone(),
                None => return Response::problem(404, "held_match_not_found"),
            };
            // The mandate must still cover the held match when it is approved:
            // expiry and category are re-checked, the cap is not.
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
        // s008.mediation: Maya grants a scoped, time-boxed disclosure for a
        // support case. The consent ledger records the grant under her
        // PSEUDONYMOUS subject (her identity never reaches the case); the
        // artifact is delivered to the platform case, expiring after ttl.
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
            // Consent ledger: the immutable grant, scoped to the case, with
            // its expiry. Scope never exceeds this one case.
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
            // platform-svc takes the delivery only with the per-build write
            // token both services hold, sent the way ledger appends send it.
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
        // Maya's activity trail: every delegated action attributed to her.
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
            // Event from seller-svc (sent from a detached thread on its side
            // and resent after a transport error or a 5xx, so it can arrive
            // twice): a new offer may fit an open need - run a matching cycle.
            // The cycle removes each need it matches, so a repeat cannot match
            // or order a need twice; it only dispatches the needs still open
            // again, each in a new attested environment. The consent gate
            // inside the cycle is what makes revocation SILENT.
            let rematched = run_cycle(state);
            Response::json(200, &json::obj(vec![("rematched", json::n(rematched))]))
        }
        ("GET", "/v1/needs/contributions") => {
            // Aggregate-insights feed (s003 minimal): the COUNT of open needs
            // whose subject still grants aggregate contribution. Counts only,
            // no identity, no need content.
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
            // slot_id is optional: a fitting need (s002) books an appointment;
            // a plain accept (s005) commits with no slot.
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
            // A booking is an execution: the same participation gate as a
            // direct match, then the consent evidence before anything commits.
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
            // A requested slot must exist on the offer; no slot requested
            // means no appointment (fail closed only when one was asked for).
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

            // The booking IS the commitment: settlement instruction first
            // (fail closed - no instruction, no order), then the seller order
            // with the appointment. Need context only, no identity.
            // seller/carrier/platform always come from the offer price.
            let (seller, carrier_share, platform, _ads) = four_way_split(price_cents);
            // s005.attribution: a boosted offer carries campaign credit. The
            // ad commitment is advertiser money ON TOP of the price (seller
            // revenue unchanged), split agency/creator, and it decrements the
            // campaign budget on record.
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
            // Record ad attribution and decrement the campaign budget. The
            // settlement is already durable, so a failed attribution is
            // logged, not fatal (best-effort like the ledger->ads credit flow).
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
        // Must stay sha256("<environment_id>|<offer_id>") - the same formula
        // slice-runtime uses for auto-closed matches - so manual bookings
        // reference the producing environment coherently.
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
        // A hex digest prefix, so no actor-name fragment can survive in it.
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
    fn buyer_status_mapping() {
        assert_eq!(buyer_status("committed"), "in-progress");
        assert_eq!(buyer_status("provisioning"), "in-progress");
        assert_eq!(buyer_status("fulfilled"), "delivered");
        assert_eq!(buyer_status("settled"), "delivered");
        assert_eq!(buyer_status("weird"), "unknown");
    }
}
