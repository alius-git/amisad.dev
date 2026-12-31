// LICENSEURI https://yuruna.link/license
// Copyright (c) 2026-2027 by Alisson Sol et al.
// GUID: 4247c005-5d25-4bf6-b5de-8ab6b13da208
// AmisAd POC platform-svc: marketplace stewardship. For s004.failover, it keeps
// the operations cases with the IDs of the environment lifecycles.

// For s008.mediation, it is the support desk. A new case has only operational
// metadata (order state, settlement) and not the identity of the buyer. Only the
// disclosure artifact has data from the buyer. Its scope is one case, and no read
// is possible after it expires.

// Sam sends a refund through this desk to ledger-svc. A new entry there must have
// the ledger write token, which this service has. To open, advance, refund or
// resolve a support case, a caller must have Sam's identity-mock token. To deliver
// a disclosure grant, the coordinator must use the ledger write token as its
// bearer token. No token is necessary for a read.

use amisad_common::{bearer_matches, json, post_to_ledger, request, serve_app, Request, Response, ServiceInfo};
use std::time::{SystemTime, UNIX_EPOCH};

struct SupportCase {
    id: String,
    match_id: String,
    metadata: json::Json,
    stage: String, // opened | disclosure-requested | disclosed | resolved
    artifact: Option<String>,
    disclosure_expiry: i64,
    lifecycle: Vec<json::Json>, // request -> grant -> delivery -> expiry
}

struct State {
    operations_cases: Vec<json::Json>,
    support_cases: Vec<SupportCase>,
    /// LEDGER_WRITE_TOKEN. None keeps the disclosure grant route open.
    ledger_write_token: Option<String>,
}

fn ledger_url() -> String {
    std::env::var("LEDGER_URL").unwrap_or_else(|_| String::from("http://ledger-svc:8080"))
}
fn identity_url() -> String {
    std::env::var("IDENTITY_URL").unwrap_or_else(|_| String::from("http://identity-mock:8080"))
}

/// The support desk's actor (s008.mediation): the only one who opens,
/// advances, refunds and resolves support cases.
const SUPPORT_AGENT: &str = "sam";

/// Examines the identity token of the request with identity-mock, as the
/// coordinator does for buyers. The actor must be the support agent: 401 if
/// identity does not accept the token, 403 for a different actor. For an
/// unknown case, a route first answers 404. This reveals no data, because
/// case records are readable without a token.
fn verify_support_agent(body: &json::Json) -> Result<(), Response> {
    let verify_body = json::obj(vec![("token", json::s(body.str_of("token").unwrap_or("")))]).dump();
    match request("POST", &format!("{}/v1/verify", identity_url()), Some(&verify_body)) {
        Ok((200, text)) => match json::parse(&text) {
            Ok(v) if v.str_of("actor") == Some(SUPPORT_AGENT) => Ok(()),
            Ok(_) => Err(Response::problem(403, "support_agent_required")),
            Err(e) => Err(Response::problem_detail(502, "upstream_failed", &format!("bad identity: {e}"))),
        },
        Ok((status, _)) => Err(Response::problem_detail(401, "unverified_actor", &format!("identity answered {status}"))),
        Err(e) => Err(Response::problem_detail(503, "upstream_unavailable", &format!("identity unavailable: {e}"))),
    }
}

fn now_secs() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

fn support_json(c: &SupportCase) -> json::Json {
    // The case record: metadata + lifecycle only. No identity, no artifact
    // content (that is fetched separately and gated on expiry).
    json::obj(vec![
        ("case_id", json::s(&c.id)),
        ("match_id", json::s(&c.match_id)),
        ("metadata", c.metadata.clone()),
        ("stage", json::s(&c.stage)),
        ("lifecycle", json::arr(c.lifecycle.clone())),
    ])
}

fn handle(state: &mut State, req: &Request) -> Response {
    match (req.method.as_str(), req.path.as_str()) {
        ("POST", "/v1/incidents") => {
            let body = match json::parse(&req.body) {
                Ok(b) => b,
                Err(_) => return Response::problem(400, "invalid_request"),
            };
            let summary = body.str_of("summary").unwrap_or("").to_string();
            let from = body.str_of("from").unwrap_or("").to_string();
            let raw_ids = body
                .get("environment_ids")
                .and_then(|e| e.as_arr())
                .cloned()
                .unwrap_or_default();
            let environment_ids: Vec<json::Json> = raw_ids
                .iter()
                .filter(|i| i.as_str().is_some())
                .cloned()
                .collect();
            // All links or none. An incomplete list of links without a
            // message is worse than a rejected escalation.
            if summary.is_empty()
                || from.is_empty()
                || environment_ids.is_empty()
                || environment_ids.len() != raw_ids.len()
            {
                return Response::error(
                    400,
                    "summary, from, and environment_ids (non-empty array of strings) required",
                );
            }
            let case_id = format!("case-{:04}", state.operations_cases.len() + 1);
            let case = json::obj(vec![
                ("case_id", json::s(&case_id)),
                ("summary", json::s(&summary)),
                ("from", json::s(&from)),
                ("environment_ids", json::arr(environment_ids)),
                ("status", json::s("open")),
            ]);
            state.operations_cases.push(case);
            Response::json(201, &json::obj(vec![("case_id", json::s(&case_id))]))
        }
        ("GET", "/v1/incidents") => Response::json(
            200,
            &json::obj(vec![("cases", json::arr(state.operations_cases.clone()))]),
        ),
        // s008: a new support case contains only operational metadata.
        ("POST", "/v1/support/cases") => {
            let body = match json::parse(&req.body) {
                Ok(b) => b,
                Err(_) => return Response::problem(400, "invalid_request"),
            };
            let match_id = match body.str_of("match_id") {
                Some(m) => m.to_string(),
                None => return Response::error(400, "match_id required"),
            };
            if let Err(resp) = verify_support_agent(&body) {
                return resp;
            }
            let metadata = body.get("metadata").cloned().unwrap_or(json::Json::Null);
            let id = format!("support-{:04}", state.support_cases.len() + 1);
            state.support_cases.push(SupportCase {
                id: id.clone(),
                match_id,
                metadata,
                stage: String::from("opened"),
                artifact: None,
                disclosure_expiry: 0,
                lifecycle: Vec::new(),
            });
            Response::json(201, &json::obj(vec![("case_id", json::s(&id))]))
        }
        // Sam requests a scoped disclosure for the case.
        ("POST", "/v1/support/cases/disclosure/request") => {
            let body = match json::parse(&req.body) {
                Ok(b) => b,
                Err(_) => return Response::problem(400, "invalid_request"),
            };
            let case_id = body.str_of("case_id").unwrap_or("").to_string();
            let case = match state.support_cases.iter_mut().find(|c| c.id == case_id) {
                Some(c) => c,
                None => return Response::error(404, "unknown case"),
            };
            if let Err(resp) = verify_support_agent(&body) {
                return resp;
            }
            case.stage = String::from("disclosure-requested");
            case.lifecycle.push(json::obj(vec![
                ("stage", json::s("request")),
                ("ts", json::n(now_secs())),
            ]));
            Response::json(200, &json::obj(vec![("case_id", json::s(&case_id)), ("stage", json::s("disclosure-requested"))]))
        }
        // Maya's grant delivers the artifact only for this case and with a time
        // limit. The coordinator posts it after it records the consent, for the
        // buyer and not for the support agent. Thus the bearer on this route is
        // the per-build ledger write token of the two services and not Sam's
        // token. Without a token (unit tests, manual runs), the route stays
        // open, as the ledger does.
        ("POST", "/v1/support/cases/disclosure/grant") => {
            if let Some(token) = state.ledger_write_token.as_deref() {
                if !bearer_matches(token, req.header("authorization")) {
                    return Response::problem(401, "grant_token_required");
                }
            }
            let body = match json::parse(&req.body) {
                Ok(b) => b,
                Err(_) => return Response::problem(400, "invalid_request"),
            };
            let case_id = body.str_of("case_id").unwrap_or("").to_string();
            let artifact = body.str_of("artifact").unwrap_or("").to_string();
            let expiry_ts = body.i64_of("expiry_ts").unwrap_or(0);
            let case = match state.support_cases.iter_mut().find(|c| c.id == case_id) {
                Some(c) => c,
                None => return Response::error(404, "unknown case"),
            };
            case.artifact = Some(artifact);
            case.disclosure_expiry = expiry_ts;
            case.stage = String::from("disclosed");
            case.lifecycle.push(json::obj(vec![("stage", json::s("grant")), ("ts", json::n(now_secs()))]));
            case.lifecycle.push(json::obj(vec![("stage", json::s("delivery")), ("ts", json::n(now_secs())), ("expiry_ts", json::n(expiry_ts))]));
            Response::json(200, &json::obj(vec![("case_id", json::s(&case_id)), ("stage", json::s("disclosed"))]))
        }
        // Sam refunds the match of the case: the ledger posts compensating
        // entries that refer to the case. The match is always from the case
        // record, not from the body. As for a new case, only a request with
        // Sam's token gets to the ledger call. The route relays the ledger
        // answer without a change, thus an identical replay gets 200 with the
        // previous result.
        ("POST", "/v1/support/cases/refund") => {
            let body = match json::parse(&req.body) {
                Ok(b) => b,
                Err(_) => return Response::problem(400, "invalid_request"),
            };
            let case_id = body.str_of("case_id").unwrap_or("").to_string();
            let case = match state.support_cases.iter().find(|c| c.id == case_id) {
                Some(c) => c,
                None => return Response::error(404, "unknown case"),
            };
            if let Err(resp) = verify_support_agent(&body) {
                return resp;
            }
            let adjustment = json::obj(vec![
                ("match_id", json::s(&case.match_id)),
                ("case_id", json::s(&case.id)),
            ]);
            match post_to_ledger(&format!("{}/v1/settlements/adjust", ledger_url()), &adjustment.dump()) {
                Ok((status, body)) => Response { status, body },
                Err(e) => Response::problem_detail(503, "upstream_unavailable", &format!("ledger unavailable: {e}")),
            }
        }
        ("POST", "/v1/support/cases/resolve") => {
            let body = match json::parse(&req.body) {
                Ok(b) => b,
                Err(_) => return Response::problem(400, "invalid_request"),
            };
            let case_id = body.str_of("case_id").unwrap_or("").to_string();
            let case = match state.support_cases.iter_mut().find(|c| c.id == case_id) {
                Some(c) => c,
                None => return Response::error(404, "unknown case"),
            };
            if let Err(resp) = verify_support_agent(&body) {
                return resp;
            }
            case.stage = String::from("resolved");
            Response::json(200, &json::obj(vec![("case_id", json::s(&case_id)), ("stage", json::s("resolved"))]))
        }
        _ => {
            if let ("GET", Some(case_id)) =
                (req.method.as_str(), req.path.strip_prefix("/v1/incidents/"))
            {
                return match state
                    .operations_cases
                    .iter()
                    .find(|c| c.str_of("case_id") == Some(case_id))
                {
                    Some(case) => Response::json(200, case),
                    None => Response::error(404, "unknown case"),
                };
            }
            // The disclosed artifact, read-only and with an expiry gate.
            // After the grant expires, there is no access path (s008 TVP).
            if let ("GET", Some(rest)) =
                (req.method.as_str(), req.path.strip_prefix("/v1/support/cases/"))
            {
                if let Some(case_id) = rest.strip_suffix("/disclosure") {
                    let case = match state.support_cases.iter().find(|c| c.id == case_id) {
                        Some(c) => c,
                        None => return Response::error(404, "unknown case"),
                    };
                    return match &case.artifact {
                        Some(a) if now_secs() < case.disclosure_expiry => {
                            Response::json(200, &json::obj(vec![("artifact", json::s(a))]))
                        }
                        Some(_) => Response::error(410, "disclosure grant expired"),
                        None => Response::error(404, "no disclosure for case"),
                    };
                }
                if let Some(case) = state.support_cases.iter().find(|c| c.id == rest) {
                    return Response::json(200, &support_json(case));
                }
                return Response::error(404, "unknown case");
            }
            Response::error(404, "not found")
        }
    }
}

fn main() -> std::io::Result<()> {
    let ledger_write_token = std::env::var("LEDGER_WRITE_TOKEN").ok().filter(|token| !token.is_empty());
    serve_app(
        ServiceInfo {
            name: "platform-svc",
            version: env!("CARGO_PKG_VERSION"),
        },
        State { operations_cases: Vec::new(), support_cases: Vec::new(), ledger_write_token },
        handle,
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    fn req(method: &str, path: &str, body: &str) -> Request {
        Request {
            method: method.to_string(),
            path: path.to_string(),
            headers: Vec::new(),
            body: body.to_string(),
        }
    }

    #[test]
    fn case_links_environment_lifecycles_and_rejects_empty() {
        let mut state = State { operations_cases: Vec::new(), support_cases: Vec::new(), ledger_write_token: None };
        let missing = handle(
            &mut state,
            &req("POST", "/v1/incidents", "{\"summary\":\"x\",\"from\":\"resource-ops\"}"),
        );
        assert_eq!(missing.status, 400);
        let opened = handle(
            &mut state,
            &req(
                "POST",
                "/v1/incidents",
                "{\"summary\":\"systemic isolation faults\",\"from\":\"resource-ops\",\"environment_ids\":[\"env-1\",\"env-2\"]}",
            ),
        );
        assert_eq!(opened.status, 201);
        let case_id = json::parse(&opened.body)
            .unwrap()
            .str_of("case_id")
            .unwrap()
            .to_string();
        let fetched = handle(&mut state, &req("GET", &format!("/v1/incidents/{case_id}"), ""));
        assert_eq!(fetched.status, 200);
        let case = json::parse(&fetched.body).unwrap();
        let ids: Vec<String> = case
            .get("environment_ids")
            .and_then(|e| e.as_arr())
            .unwrap()
            .iter()
            .filter_map(|i| i.as_str().map(str::to_string))
            .collect();
        assert_eq!(ids, vec!["env-1", "env-2"]);
        for marker in ["maya", "need", "envelope", "buyer"] {
            assert!(!fetched.body.contains(marker), "case leaked: {marker}");
        }
    }

    #[test]
    fn refund_needs_a_known_case() {
        let mut state = State { operations_cases: Vec::new(), support_cases: Vec::new(), ledger_write_token: None };
        // The answer comes before a call to the ledger. No process listens on the default
        // ledger host here.
        for body in ["{\"case_id\":\"support-0001\"}", "{}"] {
            assert_eq!(handle(&mut state, &req("POST", "/v1/support/cases/refund", body)).status, 404, "{body}");
        }
        assert_eq!(handle(&mut state, &req("POST", "/v1/support/cases/refund", "not json")).status, 400);
    }
}
