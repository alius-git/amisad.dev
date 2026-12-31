// LICENSEURI https://yuruna.link/license
// Copyright (c) 2026-2027 by Alisson Sol et al.
// GUID: 4211db43-989f-4894-8fb0-e7e120b5c2b5
// On the edge VM, slice-runtime creates a match environment for each correct
// POST to /v1/environments. It sends each event to the attestation log
// and to resource-svc. The egress log records the data that it sends.
// After attestation, an isolation fault stops the match environment
// before it reads the need envelope. No match record goes to the buyer.
//
// With ADVERTISE_URL, REGION and RESOURCE_URL, the process registers
// the edge with resource-svc and renews the lease.
// The test script supplies LEDGER_WRITE_TOKEN on standard input.
// See poc/read.more.md for the limits of the simulation.

use amisad_common::{four_way_split, json, ledger_write_authorization, request, request_with_headers, serve_app, sha256, Request, Response, ServiceInfo};
use std::io::Read;
use std::sync::OnceLock;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

#[cfg(test)]
type HttpSender = Box<dyn FnMut(&str, &str, Option<&str>, &[(&str, &str)]) -> Result<(u16, String), String> + Send>;

struct State {
    egress: Vec<String>,
    ingress: Vec<String>,
    armed_faults: i64,
    #[cfg(test)]
    http_sender: Option<HttpSender>,
}

fn ledger_url() -> String {
    std::env::var("LEDGER_URL").unwrap_or_else(|_| String::from("http://ledger-svc:8080"))
}
fn resource_url() -> String {
    std::env::var("RESOURCE_URL").unwrap_or_else(|_| String::from("http://resource-svc:8080"))
}
/// The operator sets REGION at startup. The region in each attestation
/// lets the auditor identify a match in an incorrect region.
fn region() -> String {
    std::env::var("REGION").unwrap_or_default()
}

/// The lease that a self-registration requests, and the interval of its
/// renewal. The lease is as long as three renewals. Thus the edge stays
/// placed after one lost POST.
const LEASE_SECONDS: i64 = 30;
const LEASE_RENEWAL: Duration = Duration::from_secs(10);

/// The registration of the edge when ADVERTISE_URL, REGION and RESOURCE_URL
/// are set: the resource-svc URL and the POST /v1/edges body, with CAPACITY or
/// 1. Without them, the runtime does not register the edge. The scenario
/// scripts then register it.
fn edge_registration() -> Option<(String, String)> {
    let setting = |name: &str| std::env::var(name).ok().filter(|value| !value.is_empty());
    let (endpoint, region, resource) = (setting("ADVERTISE_URL")?, setting("REGION")?, setting("RESOURCE_URL")?);
    let capacity = setting("CAPACITY").map_or(Ok(1), |text| text.parse::<i64>()).unwrap_or_else(|_| {
        eprintln!("CAPACITY is not an integer; registering capacity 1");
        1
    });
    let registration = json::obj(vec![
        ("region", json::s(&region)),
        ("endpoint", json::s(&endpoint)),
        ("capacity", json::n(capacity)),
        ("lease_secs", json::n(LEASE_SECONDS)),
    ]);
    Some((resource, registration.dump()))
}

/// Registers the edge and renews its lease for as long as the process runs.
/// A failure only goes to stderr: the registration is not environment egress.
fn renew_lease(resource: &str, registration: &str) {
    loop {
        match request("POST", &format!("{resource}/v1/edges"), Some(registration)) {
            Ok((201, _)) => {}
            Ok((status, body)) => eprintln!("lease renewal to {resource} returned {status}: {body}"),
            Err(e) => eprintln!("lease renewal to {resource} failed: {e}"),
        }
        std::thread::sleep(LEASE_RENEWAL);
    }
}

fn now_nanos() -> u128 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0)
}

/// A process-local secret in the environment IDs. Without it, the ID is a
/// weakly-salted commitment to the need plaintext. Operators see the IDs in
/// incidents, cases and the attestation log. With a coarse timestamp, a
/// brute-force calculation of sha256(envelope|nanos) then shows if a guessed
/// envelope is correct. The nonce stays in the process.
fn process_nonce() -> &'static str {
    static NONCE: OnceLock<String> = OnceLock::new();
    NONCE.get_or_init(|| {
        let mut buf = [0u8; 32];
        match std::fs::File::open("/dev/urandom").and_then(|mut f| f.read_exact(&mut buf)) {
            Ok(()) => sha256::hex_digest(&buf),
            // Alternative for systems other than Linux (tests on the host):
            // weaker, but also different for each process.
            Err(_) => sha256::hex_digest(
                format!("{}|{}", now_nanos(), std::process::id()).as_bytes(),
            ),
        }
    })
}

/// Attribute constraints (s002.fitting): an offer passes only with all
/// required attributes and no excluded attribute. A need without constraints
/// accepts each offer.
fn attributes_ok(need: &json::Json, offer: &json::Json) -> bool {
    let empty = Vec::new();
    let offer_attrs: Vec<&str> = offer
        .get("attributes")
        .and_then(|a| a.as_arr())
        .unwrap_or(&empty)
        .iter()
        .filter_map(|a| a.as_str())
        .collect();
    if let Some(required) = need.get("attributes").and_then(|a| a.as_arr()) {
        for want in required {
            match want.as_str() {
                Some(w) if offer_attrs.contains(&w) => {}
                _ => return false,
            }
        }
    }
    if let Some(excluded) = need.get("exclusions").and_then(|a| a.as_arr()) {
        for banned in excluded {
            if let Some(b) = banned.as_str() {
                if offer_attrs.contains(&b) {
                    return false;
                }
            }
        }
    }
    true
}

/// For a fitting requirement (day ordinal, Monday=1), the offer must have
/// a minimum of one bookable slot on an earlier day. Without a
/// requirement, there is no check.
fn fitting_ok(need: &json::Json, offer: &json::Json) -> bool {
    let before = match need.i64_of("fitting_before_ordinal") {
        Some(d) => d,
        None => return true,
    };
    offer
        .get("fitting_slots")
        .and_then(|s| s.as_arr())
        .is_some_and(|slots| {
            slots
                .iter()
                .any(|slot| slot.i64_of("day_ordinal").is_some_and(|d| d < before))
        })
}

/// An offer fits when it satisfies all constraints of the need. A
/// missing field causes a rejection, because the offer cannot prove that
/// it fits.
fn qualifies(need: &json::Json, offer: &json::Json) -> bool {
    let category_ok = match (need.str_of("category"), offer.str_of("category")) {
        (Some(n), Some(o)) => n == o,
        _ => false,
    };
    let price_ok = match (need.i64_of("budget_cents"), offer.i64_of("price_cents")) {
        (Some(budget), Some(price)) => price <= budget,
        _ => false,
    };
    let region_ok = match (need.str_of("region"), offer.str_of("region")) {
        (Some(n), Some(o)) => n == o,
        _ => false,
    };
    let deadline_ok = match (need.i64_of("deadline_days"), offer.i64_of("deliver_by_days")) {
        (Some(deadline), Some(days)) => days <= deadline,
        _ => false,
    };
    category_ok
        && price_ok
        && region_ok
        && deadline_ok
        && attributes_ok(need, offer)
        && fitting_ok(need, offer)
}

fn auto_closable(need: &json::Json, offer: &json::Json) -> bool {
    need.bool_of("auto_close") == Some(true) && offer.bool_of("auto_close") == Some(true)
}

/// All outbound payloads go through here, thus the egress log is complete.
/// `authorization` is the header value of the ledger write token for a ledger
/// append, and None for other peers.
fn post_out(state: &mut State, kind: &str, url: &str, body: &json::Json, authorization: Option<&str>) {
    let text = body.dump();
    state.egress.push(format!("{kind}:{text}"));
    let headers: Vec<(&str, &str)> = authorization.map(|value| ("Authorization", value)).into_iter().collect();
    #[cfg(test)]
    let result = match state.http_sender.as_mut() {
        Some(send) => send("POST", url, Some(&text), &headers),
        None => request_with_headers("POST", url, Some(&text), &headers),
    };
    #[cfg(not(test))]
    let result = request_with_headers("POST", url, Some(&text), &headers);
    match result {
        Err(e) => eprintln!("egress {kind} to {url} failed: {e}"),
        // The ledger returns 503 if its durable store is down. This message
        // is the only trace of lost attestations/instructions.
        Ok((status, resp)) if status >= 300 => {
            eprintln!("egress {kind} to {url} returned {status}: {resp}");
        }
        Ok(_) => {}
    }
}

fn attest(state: &mut State, environment_id: &str, jurisdiction: &str, lifecycle: &str) {
    attest_with(state, environment_id, jurisdiction, lifecycle, None)
}

/// Each attestation includes the region of the edge.
/// If the match environment stops because of a fault, it also gives the cause.
fn attest_with(
    state: &mut State,
    environment_id: &str,
    jurisdiction: &str,
    lifecycle: &str,
    fault: Option<&str>,
) {
    let mut pairs = vec![
        ("environment_id", json::s(environment_id)),
        ("lifecycle", json::s(lifecycle)),
        ("jurisdiction", json::s(jurisdiction)),
        ("region", json::s(&region())),
    ];
    if let Some(reason) = fault {
        pairs.push(("fault", json::s(reason)));
    }
    let payload = json::obj(pairs);
    post_out(
        state,
        "attestation",
        &format!("{}/v1/attestations", ledger_url()),
        &payload,
        ledger_write_authorization().as_deref(),
    );
    let mut telemetry_pairs = vec![
        ("environment_id", json::s(environment_id)),
        ("event", json::s(lifecycle)),
        ("region", json::s(&region())),
    ];
    if let Some(reason) = fault {
        telemetry_pairs.push(("fault", json::s(reason)));
    }
    let telemetry = json::obj(telemetry_pairs);
    post_out(
        state,
        "telemetry",
        &format!("{}/v1/telemetry", resource_url()),
        &telemetry,
        None,
    );
}

fn handle(state: &mut State, req: &Request) -> Response {
    match (req.method.as_str(), req.path.as_str()) {
        ("POST", "/v1/environments") => {
            let body = match json::parse(&req.body) {
                Ok(b) => b,
                Err(_) => return Response::problem(400, "invalid_request"),
            };
            let jurisdiction = body.str_of("jurisdiction").unwrap_or("").to_string();
            let envelope = match body.str_of("envelope") {
                Some(e) => e.to_string(),
                None => return Response::error(400, "envelope required"),
            };
            // The closing policy of the dispatcher can only make the sealed
            // policy more strict: "manual" returns a shortlist also for an
            // auto-close need. The runtime rejects all other values before it
            // makes an environment. Thus there is no attestation for them.
            let manual = match body.get("policy") {
                None => false,
                Some(policy) if policy.as_str() == Some("manual") => true,
                Some(_) => return Response::problem_detail(400, "invalid_request", "policy must be \"manual\" when present"),
            };
            let empty = Vec::new();
            let offers = body.get("offers").and_then(|o| o.as_arr()).unwrap_or(&empty).clone();
            // s005.attribution: the campaigns for this region go into the
            // environment. The creative is rendered only here.
            let campaigns = body.get("campaigns").and_then(|c| c.as_arr()).unwrap_or(&empty).clone();

            let environment_id = sha256::hex_digest(
                format!("{envelope}|{}|{}", now_nanos(), process_nonce()).as_bytes(),
            );
            attest(state, &environment_id, &jurisdiction, "created");
            attest(state, &environment_id, &jurisdiction, "attested");

            // With an armed isolation fault (s004.failover), the environment
            // stops before it opens the envelope. Its partial state is
            // destroyed, the abort and its cause are attested, and there is
            // no match record to send.
            if state.armed_faults > 0 {
                state.armed_faults -= 1;
                attest_with(state, &environment_id, &jurisdiction, "aborted", Some("isolation"));
                attest(state, &environment_id, &jurisdiction, "destroyed");
                return Response::json(
                    503,
                    &json::obj(vec![
                        ("status", json::s("aborted")),
                        ("environment_id", json::s(&environment_id)),
                        ("fault", json::s("isolation")),
                    ]),
                );
            }

            // The envelope is opened only inside this environment.
            let need = match json::parse(&envelope) {
                Ok(n) => n,
                Err(e) => {
                    // Each abort gives a fault reason. Thus the incident schema is
                    // uniform for the operator queue.
                    attest_with(state, &environment_id, &jurisdiction, "aborted", Some("bad-envelope"));
                    attest(state, &environment_id, &jurisdiction, "destroyed");
                    return Response::error(400, &format!("bad envelope: {e}"));
                }
            };

            if manual || need.bool_of("auto_close") != Some(true) {
                // Manual policy or a manual dispatch: return a shortlist of all offers
                // that fit fully, without a commitment (no match ID, no settlement
                // instruction, no order).
                // Only slots that agree with the fitting constraint of the need can go
                // out of the environment. The coordinator does not parse the sealed
                // need. Thus it cannot examine them again.
                // See plan/design/02-buyer.md, "Closing policy travels with the need".
                let before = need.i64_of("fitting_before_ordinal");
                // A campaign for the category of this need boosts its offers
                // with Kai's creative. (The coordinator selected the region.)
                let campaign = campaigns
                    .iter()
                    .find(|c| c.str_of("category") == need.str_of("category"));
                let entries: Vec<json::Json> = offers
                    .iter()
                    .filter(|offer| qualifies(&need, offer))
                    .map(|offer| {
                        let allowed_slots: Vec<json::Json> = offer
                            .get("fitting_slots")
                            .and_then(|s| s.as_arr())
                            .map(|slots| {
                                slots
                                    .iter()
                                    .filter(|slot| match before {
                                        Some(b) => slot
                                            .i64_of("day_ordinal")
                                            .is_some_and(|d| d < b),
                                        None => true,
                                    })
                                    .cloned()
                                    .collect()
                            })
                            .unwrap_or_default();
                        let mut pairs = vec![
                            ("offer_id", json::s(offer.str_of("offer_id").unwrap_or(""))),
                            ("tenant", json::s(offer.str_of("tenant").unwrap_or(""))),
                            ("title", json::s(offer.str_of("title").unwrap_or(""))),
                            // The category of the offer is equal to the category of the
                            // sealed need, because qualifies() makes sure of it. The
                            // coordinator uses it to enforce a mandate scope that it
                            // cannot see.
                            ("category", json::s(offer.str_of("category").unwrap_or(""))),
                            ("price_cents", json::n(offer.i64_of("price_cents").unwrap_or(0))),
                            ("fitting_slots", json::arr(allowed_slots)),
                        ];
                        // Boosted presentation: the offer has the campaign creative
                        // and the ad partner credit that the booking settles.
                        if let Some(c) = campaign {
                            let creative = c.str_of("creative").unwrap_or("");
                            state.ingress.push(format!(
                                "creative:{}:{creative}",
                                c.str_of("campaign_id").unwrap_or("")
                            ));
                            pairs.push((
                                "campaign",
                                json::obj(vec![
                                    ("campaign_id", json::s(c.str_of("campaign_id").unwrap_or(""))),
                                    ("asset_id", json::s(c.str_of("asset_id").unwrap_or(""))),
                                    ("creator", json::s(c.str_of("creator").unwrap_or(""))),
                                    ("creative", json::s(creative)),
                                    ("ad_cents", json::n(c.i64_of("ad_cents_per_match").unwrap_or(0))),
                                ]),
                            ));
                        }
                        json::obj(pairs)
                    })
                    .collect();
                let shortlist = json::obj(vec![
                    ("environment_id", json::s(&environment_id)),
                    ("shortlist", json::arr(entries)),
                    (
                        "need_context",
                        json::s(need.str_of("context").unwrap_or("")),
                    ),
                ]);
                state.egress.push(format!("shortlist-record:{}", shortlist.dump()));
                attest(state, &environment_id, &jurisdiction, "executed");
                attest(state, &environment_id, &jurisdiction, "destroyed");
                return Response::json(201, &shortlist);
            }

            let best = offers
                .iter()
                .filter(|offer| qualifies(&need, offer) && auto_closable(&need, offer))
                .min_by_key(|offer| offer.i64_of("price_cents").unwrap_or(i64::MAX));

            let offer = match best {
                Some(o) => o.clone(),
                None => {
                    attest(state, &environment_id, &jurisdiction, "executed");
                    attest(state, &environment_id, &jurisdiction, "destroyed");
                    return Response::error(404, "no fitting offer");
                }
            };

            let offer_id = offer.str_of("offer_id").unwrap_or("").to_string();
            let value_cents = offer.i64_of("price_cents").unwrap_or(0);
            let match_id =
                sha256::hex_digest(format!("{environment_id}|{offer_id}").as_bytes());
            let (seller, carrier_share, platform, ads) = four_way_split(value_cents);
            let instruction = json::obj(vec![
                ("match_id", json::s(&match_id)),
                ("value_cents", json::n(value_cents)),
                (
                    "splits",
                    json::obj(vec![
                        ("seller_cents", json::n(seller)),
                        ("network_cents", json::n(carrier_share)),
                        ("platform_cents", json::n(platform)),
                        ("ads_cents", json::n(ads)),
                    ]),
                ),
            ]);
            post_out(
                state,
                "settlement-instruction",
                &format!("{}/v1/settlements/instructions", ledger_url()),
                &instruction,
                ledger_write_authorization().as_deref(),
            );
            attest(state, &environment_id, &jurisdiction, "executed");

            // In the match record, need_context is the summary that the buyer
            // selected to share. No other need data goes out.
            let match_record = json::obj(vec![
                ("match_id", json::s(&match_id)),
                ("environment_id", json::s(&environment_id)),
                (
                    "offer",
                    json::obj(vec![
                        ("offer_id", json::s(&offer_id)),
                        ("tenant", json::s(offer.str_of("tenant").unwrap_or(""))),
                        ("title", json::s(offer.str_of("title").unwrap_or(""))),
                        ("price_cents", json::n(value_cents)),
                    ]),
                ),
                (
                    "need_context",
                    json::s(need.str_of("context").unwrap_or("")),
                ),
            ]);
            state.egress.push(format!("match-record:{}", match_record.dump()));
            attest(state, &environment_id, &jurisdiction, "destroyed");
            // Environment state (need, offers) drops here with the locals.
            Response::json(201, &match_record)
        }
        ("POST", "/v1/faults") => {
            // Harness-only fault injection: arm the next N environments to
            // abort with an isolation fault.
            let body = match json::parse(&req.body) {
                Ok(b) => b,
                Err(_) => return Response::problem(400, "invalid_request"),
            };
            if body.str_of("mode") != Some("isolation") {
                return Response::error(400, "mode 'isolation' required");
            }
            if body.get("count").is_some() && body.i64_of("count").is_none() {
                return Response::error(400, "count must be an integer");
            }
            let count = body.i64_of("count").unwrap_or(1);
            if !(0..=16).contains(&count) {
                return Response::error(400, "count must be 0..=16");
            }
            state.armed_faults = count;
            Response::json(200, &json::obj(vec![("armed", json::n(count))]))
        }
        ("GET", "/v1/egress") => {
            let entries: Vec<json::Json> =
                state.egress.iter().map(|e| json::s(e)).collect();
            Response::json(200, &json::obj(vec![("entries", json::arr(entries))]))
        }
        // All items that went into an environment (s005: the campaign
        // creative). This is the counterpart of the egress log, without
        // buyer signals.
        ("GET", "/v1/ingress") => {
            let entries: Vec<json::Json> =
                state.ingress.iter().map(|e| json::s(e)).collect();
            Response::json(200, &json::obj(vec![("entries", json::arr(entries))]))
        }
        _ => Response::error(404, "not found"),
    }
}

fn main() -> std::io::Result<()> {
    // Some tests use a ledger without a token. Other ledgers can reject
    // each request with HTTP 401. Give the cause only at startup.
    if ledger_write_authorization().is_none() {
        eprintln!("slice-runtime: LEDGER_WRITE_TOKEN is not set. Requests to add entries to the ledger have no ledger write token.");
    }
    if let Some((resource, registration)) = edge_registration() {
        std::thread::spawn(move || renew_lease(&resource, &registration));
    }
    serve_app(
        ServiceInfo {
            name: "slice-runtime",
            version: env!("CARGO_PKG_VERSION"),
        },
        State {
            egress: Vec::new(),
            ingress: Vec::new(),
            armed_faults: 0,
            #[cfg(test)]
            http_sender: None,
        },
        handle,
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    fn need() -> json::Json {
        json::parse(
            "{\"category\":\"housewares\",\"budget_cents\":12000,\"region\":\"region-a\",\"deadline_days\":14,\"auto_close\":true,\"context\":\"wedding gift\"}",
        )
        .unwrap()
    }

    fn offer(price: i64, category: &str, region: &str, days: i64, auto: bool) -> json::Json {
        json::obj(vec![
            ("offer_id", json::s("o1")),
            ("tenant", json::s("elena-atelier")),
            ("title", json::s("serving set")),
            ("category", json::s(category)),
            ("region", json::s(region)),
            ("price_cents", json::n(price)),
            ("deliver_by_days", json::n(days)),
            ("auto_close", json::b(auto)),
        ])
    }

    #[test]
    fn qualification_checks_every_constraint() {
        let n = need();
        assert!(qualifies(&n, &offer(11000, "housewares", "region-a", 10, true)));
        assert!(!qualifies(&n, &offer(13000, "housewares", "region-a", 10, true))); // over budget
        assert!(!qualifies(&n, &offer(11000, "dresses", "region-a", 10, true))); // wrong category
        assert!(!qualifies(&n, &offer(11000, "housewares", "region-b", 10, true))); // wrong region
        assert!(!qualifies(&n, &offer(11000, "housewares", "region-a", 20, true))); // too slow
    }

    #[test]
    fn auto_close_requires_both_sides() {
        let n = need();
        assert!(auto_closable(&n, &offer(11000, "housewares", "region-a", 10, true)));
        assert!(!auto_closable(&n, &offer(11000, "housewares", "region-a", 10, false)));
    }

    #[test]
    fn splits_sum_exactly() {
        for value in [1i64, 99, 100, 101, 11999, 12000] {
            let (seller, carrier_share, platform, ads) = four_way_split(value);
            assert_eq!(seller + carrier_share + platform + ads, value);
            assert!(seller >= 0 && carrier_share >= 0 && platform >= 0 && ads >= 0);
        }
    }

    fn dress_need() -> json::Json {
        json::parse(
            "{\"category\":\"dresses\",\"budget_cents\":20000,\"region\":\"region-a\",\"deadline_days\":4,\"auto_close\":false,\"attributes\":[\"midi\",\"sleeves\",\"warm-fabric\"],\"exclusions\":[\"dusty-blue\"],\"fitting_before_ordinal\":5,\"context\":\"midi dress, fitting before Friday\"}",
        )
        .unwrap()
    }

    fn dress_offer(attrs: &str, slot_ordinal: Option<i64>) -> json::Json {
        let slots = match slot_ordinal {
            Some(d) => format!(
                "[{{\"slot_id\":\"s1\",\"day\":\"thursday\",\"day_ordinal\":{d}}}]"
            ),
            None => String::from("[]"),
        };
        json::parse(&format!(
            "{{\"offer_id\":\"d1\",\"tenant\":\"elena-atelier\",\"title\":\"dress\",\"category\":\"dresses\",\"region\":\"region-a\",\"price_cents\":18000,\"deliver_by_days\":3,\"auto_close\":false,\"attributes\":{attrs},\"fitting_slots\":{slots}}}"
        ))
        .unwrap()
    }

    #[test]
    fn attribute_constraints_and_exclusions_gate_the_shortlist() {
        let n = dress_need();
        // Fully fitting: all required attributes, no excluded one, Thursday slot.
        assert!(qualifies(&n, &dress_offer("[\"midi\",\"sleeves\",\"warm-fabric\"]", Some(4))));
        // An excluded attribute (dusty-blue) disqualifies an offer that fits in
        // all other parts.
        assert!(!qualifies(
            &n,
            &dress_offer("[\"midi\",\"sleeves\",\"warm-fabric\",\"dusty-blue\"]", Some(4))
        ));
        // A missing required attribute causes a rejection.
        assert!(!qualifies(&n, &dress_offer("[\"midi\",\"sleeves\"]", Some(4))));
        // Without a slot before Friday (ordinal 5), the offer does not satisfy
        // the fitting constraint.
        assert!(!qualifies(&n, &dress_offer("[\"midi\",\"sleeves\",\"warm-fabric\"]", Some(6))));
        assert!(!qualifies(&n, &dress_offer("[\"midi\",\"sleeves\",\"warm-fabric\"]", None)));
    }

    #[test]
    fn s001_needs_state_no_attribute_constraints() {
        // The s001 need has no attributes, exclusions or fitting fields.
        // Thus the additional checks have no effect, and the base
        // constraints give the result.
        let n = need();
        assert!(qualifies(&n, &offer(11000, "housewares", "region-a", 10, true)));
    }

    #[test]
    fn armed_environment_aborts_without_opening_the_envelope() {
        // The sender is a part of this state. Thus parallel tests cannot
        // change its peers, and the test uses no external resolver to
        // reject a hostname.
        let attempts = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let recorded = attempts.clone();
        let mut state = State {
            egress: Vec::new(),
            ingress: Vec::new(),
            armed_faults: 1,
            http_sender: Some(Box::new(move |method, url, body, _| {
                recorded.lock().unwrap().push((method.to_string(), url.to_string(), body.unwrap().to_string()));
                Err(String::from("fixture peer unavailable"))
            })),
        };
        let response = handle(
            &mut state,
            &Request {
                method: "POST".to_string(),
                path: "/v1/environments".to_string(),
                headers: Vec::new(),
                body: "{\"jurisdiction\":\"region-a\",\"envelope\":\"{\\\"category\\\":\\\"housewares\\\"}\",\"offers\":[]}".to_string(),
            },
        );
        assert_eq!(response.status, 503);
        let body = json::parse(&response.body).unwrap();
        assert_eq!(body.str_of("status"), Some("aborted"));
        assert_eq!(body.str_of("fault"), Some("isolation"));
        assert!(body.str_of("environment_id").is_some());
        assert_eq!(state.armed_faults, 0, "the fault must be consumed");
        // No data from the need goes out. The envelope was not opened. Thus
        // there is no match or shortlist record, and the egress log
        // contains only the attestation and telemetry entries.
        let egress = state.egress.join("\n");
        assert!(!egress.contains("match-record"));
        assert!(!egress.contains("housewares"));
        assert!(!egress.contains("shortlist-record"));
        let attempts = attempts.lock().unwrap();
        assert_eq!(attempts.len(), 8, "every lifecycle attempts attestation and telemetry");
        for (index, lifecycle) in ["created", "attested", "aborted", "destroyed"].iter().enumerate() {
            for (offset, endpoint, field) in [(0, "/v1/attestations", "lifecycle"), (1, "/v1/telemetry", "event")] {
                let (method, url, payload) = &attempts[index * 2 + offset];
                assert_eq!(method, "POST");
                assert!(url.ends_with(endpoint), "{url}");
                let payload = json::parse(payload).unwrap();
                assert_eq!(payload.str_of(field), Some(*lifecycle));
                assert_eq!(payload.str_of("environment_id"), body.str_of("environment_id"));
                assert_eq!(payload.str_of("fault"), if *lifecycle == "aborted" { Some("isolation") } else { None });
                assert!(!payload.dump().contains("housewares"));
            }
        }
    }

    #[test]
    fn fault_arming_validates_mode_and_count() {
        let mut state = State {
            egress: Vec::new(),
            ingress: Vec::new(),
            armed_faults: 0,
            http_sender: None,
        };
        let req = |body: &str| Request {
            method: "POST".to_string(),
            path: "/v1/faults".to_string(),
            headers: Vec::new(),
            body: body.to_string(),
        };
        assert_eq!(handle(&mut state, &req("{\"mode\":\"chaos\"}")).status, 400);
        assert_eq!(handle(&mut state, &req("{\"mode\":\"isolation\",\"count\":99}")).status, 400);
        let ok = handle(&mut state, &req("{\"mode\":\"isolation\",\"count\":2}"));
        assert_eq!(ok.status, 200);
        assert_eq!(state.armed_faults, 2);
    }

    /// A state with a sender that records each outbound URL and answers
    /// 201.
    fn recording_state() -> (State, std::sync::Arc<std::sync::Mutex<Vec<String>>>) {
        let sent = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let recorded = sent.clone();
        let state = State {
            egress: Vec::new(),
            ingress: Vec::new(),
            armed_faults: 0,
            http_sender: Some(Box::new(move |_, url, _, _| {
                recorded.lock().unwrap().push(url.to_string());
                Ok((201, String::from("{}")))
            })),
        };
        (state, sent)
    }

    /// An auto-close need with one offer that can close it. If `policy`
    /// has a value, the body of the dispatch contains it as the policy
    /// member.
    fn dispatch(state: &mut State, policy: Option<&str>) -> Response {
        let mut body = vec![
            ("jurisdiction", json::s("region-a")),
            ("envelope", json::s(&need().dump())),
            ("offers", json::arr(vec![offer(11000, "housewares", "region-a", 10, true)])),
        ];
        if let Some(policy) = policy {
            body.push(("policy", json::parse(policy).unwrap()));
        }
        handle(state, &Request {
            method: "POST".to_string(),
            path: "/v1/environments".to_string(),
            headers: Vec::new(),
            body: json::obj(body).dump(),
        })
    }

    #[test]
    fn manual_dispatch_policy_overrides_an_auto_close_envelope() {
        let (mut state, sent) = recording_state();
        let response = dispatch(&mut state, Some("\"manual\""));
        assert_eq!(response.status, 201, "{}", response.body);
        let body = json::parse(&response.body).unwrap();
        assert_eq!(body.get("shortlist").and_then(|s| s.as_arr()).map(Vec::len), Some(1), "{}", response.body);
        assert_eq!(body.str_of("match_id"), None);
        let sent = sent.lock().unwrap();
        assert_eq!(sent.len(), 8, "four lifecycle events, each attested and mirrored: {sent:?}");
        assert!(sent.iter().all(|url| url.ends_with("/v1/attestations") || url.ends_with("/v1/telemetry")), "{sent:?}");
        let egress = state.egress.join("\n");
        assert!(egress.contains("shortlist-record:"), "{egress}");
        assert!(!egress.contains("match-record:") && !egress.contains("settlement-instruction:"), "{egress}");
    }

    #[test]
    fn unknown_dispatch_policy_is_refused_before_an_environment_exists() {
        for policy in ["\"auto\"", "\"MANUAL\"", "\"\"", "null", "true"] {
            let (mut state, sent) = recording_state();
            let response = dispatch(&mut state, Some(policy));
            assert_eq!(response.status, 400, "{policy}: {}", response.body);
            assert_eq!(json::parse(&response.body).unwrap().str_of("code"), Some("invalid_request"), "{policy}");
            assert!(sent.lock().unwrap().is_empty(), "{policy}: nothing may be attested");
            assert!(state.egress.is_empty(), "{policy}");
        }
        // Without a policy member, the policy of the sealed need
        // applies, and the need closes.
        let (mut state, _) = recording_state();
        let closed = dispatch(&mut state, None);
        assert_eq!(closed.status, 201);
        assert!(json::parse(&closed.body).unwrap().str_of("match_id").is_some(), "{}", closed.body);
    }
}
