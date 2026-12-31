// LICENSEURI https://yuruna.link/license
// Copyright (c) 2026-2027 by Alisson Sol et al.
// GUID: 42fdd0e9-e7b7-4707-98ea-3190d3c1165d
// AmisAd POC seller-svc: the offer catalog with standing auto-close deals,
// and the order state machine (committed -> provisioning -> fulfilled). A
// closed match makes an order in the committed state. The step to fulfilled
// confirms the settlement on the ledger. Order records have no buyer identity
// field.
//
// With DATABASE_URL set, offers and orders go to PostgreSQL first
// (write-through) and reload at startup. Thus the catalog and the order
// board stay available after pod restarts. Without it, the store is in
// memory.

use amisad_common::{json, post_to_ledger, request, serve_app, Request, Response, ServiceInfo};
use postgres::Client;
use std::time::Duration;
#[path = "../../../lib/amisad-common/src/database.rs"]
mod database;

struct Order {
    match_id: String,
    offer_id: String,
    tenant: String,
    need_context: String,
    state: String,
    // In-person booking (s002.fitting): the appointment slot, empty for
    // plain fulfillment orders. Structurally identity-free like the rest.
    slot_id: String,
    appointment_day: String,
}

struct State {
    offers: Vec<json::Json>,
    orders: Vec<Order>,
    // s007.inventory: the stock of each offer. An untracked offer has no
    // value and is available. An offer with 0 is out of stock and cannot
    // match. Each value has a monotonic source timestamp and is durable with
    // DATABASE_URL set.
    stock: Vec<(String, i64, i64)>,
    db: Option<Client>,
}

fn open_db() -> Option<Client> { database::open("seller-svc") }
fn store_error(db: &Client, what: &str, e: postgres::Error) -> Response {
    database::store_error("seller-svc", db, what, e)
}

fn load_store(db: &mut Client) -> (Vec<json::Json>, Vec<Order>, Vec<(String, i64, i64)>) {
    let offers = db
        .query("SELECT document FROM seller.offers ORDER BY created_at, offer_id", &[])
        .unwrap_or_else(|e| {
            eprintln!("seller-svc: loading offers failed: {e}");
            std::process::exit(1);
        })
        .iter()
        .filter_map(|row| {
            let doc: String = row.get(0);
            match json::parse(&doc) {
                Ok(o) if o.str_of("offer_id").is_some() => Some(o),
                // e.g. a direct-SQL seed that skipped the document column.
                _ => {
                    eprintln!("seller-svc: WARNING skipping offer with unusable document: {doc}");
                    None
                }
            }
        })
        .collect();
    let orders = db
        .query(
            "SELECT match_id, offer_id, tenant, need_context, state, slot_id, slot_day FROM seller.orders ORDER BY created_at, match_id",
            &[],
        )
        .unwrap_or_else(|e| {
            eprintln!("seller-svc: loading orders failed: {e}");
            std::process::exit(1);
        })
        .iter()
        .map(|row| Order {
            match_id: row.get(0),
            offer_id: row.get(1),
            tenant: row.get(2),
            need_context: row.get(3),
            state: row.get(4),
            slot_id: row.get(5),
            appointment_day: row.get(6),
        })
        .collect();
    let stock = db.query("SELECT offer_id, stock, delta_ts FROM seller.inventory", &[])
        .unwrap_or_else(|e| {
            eprintln!("seller-svc: loading inventory failed: {e}");
            std::process::exit(1);
        }).iter().map(|row| (row.get(0), row.get(1), row.get(2))).collect();
    (offers, orders, stock)
}

fn ledger_url() -> String {
    std::env::var("LEDGER_URL").unwrap_or_else(|_| String::from("http://ledger-svc:8080"))
}
fn coordinator_url() -> String {
    std::env::var("COORDINATOR_URL")
        .unwrap_or_else(|_| String::from("http://fabric-coordinator:8080"))
}
fn connect_url() -> String {
    std::env::var("CONNECT_URL").unwrap_or_else(|_| String::from("http://connect-svc:8080"))
}
fn insights_url() -> String {
    std::env::var("INSIGHTS_URL").unwrap_or_else(|_| String::from("http://insights-svc:8080"))
}

/// The waits before each resend of an event: 5 attempts, at most 15 s.
const EVENT_RESEND_WAITS: [Duration; 4] = [
    Duration::from_secs(1),
    Duration::from_secs(2),
    Duration::from_secs(4),
    Duration::from_secs(8),
];

/// Sends one event, a maximum of 5 times, and tells if its consumer accepted it (2xx). A
/// different status below 500 stops it, because the consumer gives the same answer to the
/// same bytes. Only a transport error or a 5xx causes a new send, after each wait in
/// EVENT_RESEND_WAITS. A second copy of an event is safe for the two consumers. send and
/// wait are parameters, thus a test runs without a network and without a clock.
/// See poc/read.more.md, "s001.fulfillment implementation notes" and "s007.inventory
/// implementation notes".
fn deliver_event(
    label: &str,
    mut send: impl FnMut() -> Result<(u16, String), String>,
    mut wait: impl FnMut(Duration),
) -> bool {
    let mut attempts = 0;
    loop {
        attempts += 1;
        let failure = match send() {
            Ok((status, _)) if (200..300).contains(&status) => return true,
            Ok((status, body)) if status < 500 => {
                eprintln!("{label} refused with {status}: {body}");
                return false;
            }
            Ok((status, body)) => format!("returned {status}: {body}"),
            Err(e) => format!("failed: {e}"),
        };
        match EVENT_RESEND_WAITS.get(attempts - 1) {
            Some(delay) => wait(*delay),
            None => {
                eprintln!("{label} {failure} (gave up after {attempts} attempts)");
                return false;
            }
        }
    }
}

/// Order webhook to the integration gateway (s007.inventory): copies each
/// order state transition to the connector ERP feed. A detached thread sends
/// it, as for the offer-published event, thus the seller does not wait for
/// connect. deliver_event repeats it only after a transport error or a 5xx,
/// with a maximum of 5 attempts.
fn send_order_webhook(match_id: String, tenant: String, state: String) {
    std::thread::spawn(move || {
        let body = json::obj(vec![
            ("match_id", json::s(&match_id)),
            ("tenant", json::s(&tenant)),
            ("state", json::s(&state)),
        ])
        .dump();
        let url = format!("{}/v1/orders/events", connect_url());
        deliver_event(
            "order-event to connect",
            || request("POST", &url, Some(&body)),
            std::thread::sleep,
        );
    });
}

/// Sends the offer-published event to the fabric in a detached thread. Do not wait for
/// the coordinator here. Its matching cycle reads the catalog of this server, and each
/// service runs one handler at a time. Thus the two services can block each other.
/// deliver_event sends the event again after a transport error or a 5xx.
/// See poc/read.more.md, "s001.fulfillment implementation notes".
fn notify_offer_published(offer: String) {
    std::thread::spawn(move || {
        let url = format!("{}/v1/offers/published", coordinator_url());
        deliver_event(
            "offer-published event",
            || request("POST", &url, Some(&offer)),
            std::thread::sleep,
        );
    });
}

/// The only permitted explicit advances. Fulfilled -> settled occurs
/// internally at the settlement confirmation, and not by request.
fn next_state(current: &str, requested: &str) -> bool {
    matches!(
        (current, requested),
        ("committed", "provisioning") | ("provisioning", "fulfilled")
    )
}

fn order_json(order: &Order) -> json::Json {
    let mut pairs = vec![
        ("match_id", json::s(&order.match_id)),
        ("offer_id", json::s(&order.offer_id)),
        ("tenant", json::s(&order.tenant)),
        ("need_context", json::s(&order.need_context)),
        ("state", json::s(&order.state)),
    ];
    if !order.slot_id.is_empty() {
        pairs.push((
            "appointment",
            json::obj(vec![
                ("slot_id", json::s(&order.slot_id)),
                ("day", json::s(&order.appointment_day)),
            ]),
        ));
    }
    json::obj(pairs)
}

fn handle(state: &mut State, req: &Request) -> Response {
    let path = req.path.as_str();
    match (req.method.as_str(), path) {
        ("POST", "/v1/offers") => {
            let body = match json::parse(&req.body) {
                Ok(b) => b,
                Err(_) => return Response::problem(400, "invalid_request"),
            };
            for field in ["offer_id", "tenant", "title", "category", "region"] {
                if body.str_of(field).is_none() {
                    return Response::error(400, &format!("{field} required"));
                }
            }
            if body.i64_of("price_cents").is_none() {
                return Response::error(400, "price_cents required");
            }
            let offer_id = body.str_of("offer_id").unwrap().to_string();
            if state.offers.iter().any(|offer| offer.str_of("offer_id") == Some(&offer_id)
                && offer.str_of("tenant") != body.str_of("tenant")) {
                return Response::problem(403, "tenant_mismatch");
            }
            if let Some(db) = state.db.as_mut() {
                match db.execute(
                    "INSERT INTO seller.offers (offer_id, tenant, title, category, region, price_cents, deliver_by_days, auto_close, document) \
                     VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9) \
                     ON CONFLICT (offer_id) DO UPDATE SET tenant = $2, title = $3, category = $4, region = $5, price_cents = $6, deliver_by_days = $7, auto_close = $8, document = $9 WHERE seller.offers.tenant = EXCLUDED.tenant",
                    &[
                        &offer_id,
                        &body.str_of("tenant").unwrap_or(""),
                        &body.str_of("title").unwrap_or(""),
                        &body.str_of("category").unwrap_or(""),
                        &body.str_of("region").unwrap_or(""),
                        &body.i64_of("price_cents").unwrap_or(0),
                        &body.i64_of("deliver_by_days").and_then(|d| i32::try_from(d).ok()),
                        &body.bool_of("auto_close").unwrap_or(false),
                        &body.dump(),
                    ],
                ) {
                    Ok(0) => return Response::problem(403, "tenant_mismatch"),
                    Ok(_) => {},
                    Err(e) => return store_error(db, "catalog store", e),
                }
            }
            // Upsert in memory too, matching the database's primary key.
            let offer_text = body.dump();
            match state
                .offers
                .iter_mut()
                .find(|o| o.str_of("offer_id") == Some(&offer_id))
            {
                Some(existing) => *existing = body,
                None => state.offers.push(body),
            }
            notify_offer_published(offer_text);
            Response::json(201, &json::obj(vec![("offer_id", json::s(&offer_id))]))
        }
        ("POST", "/v1/orders") => {
            let body = match json::parse(&req.body) {
                Ok(b) => b,
                Err(_) => return Response::problem(400, "invalid_request"),
            };
            let (match_id, offer_id, tenant) = match (
                body.str_of("match_id"),
                body.str_of("offer_id"),
                body.str_of("tenant"),
            ) {
                (Some(m), Some(o), Some(t)) => (m.to_string(), o.to_string(), t.to_string()),
                _ => return Response::error(400, "match_id, offer_id, tenant required"),
            };
            if let Some(order) = state.orders.iter().find(|o| o.match_id == match_id) {
                if order.offer_id == offer_id && order.tenant == tenant
                    && order.need_context == body.str_of("need_context").unwrap_or("")
                    && order.slot_id == body.str_of("slot_id").unwrap_or("")
                    && order.appointment_day == body.str_of("slot_day").unwrap_or("") {
                    return Response::json(200, &order_json(order));
                }
                return Response::error(409, "order exists for match_id");
            }
            // With this check, the two storage modes agree. Without it, the
            // database FK reports this client error as a 503 outage.
            if !state
                .offers
                .iter()
                .any(|o| o.str_of("offer_id") == Some(offer_id.as_str())
                    && o.str_of("tenant") == Some(tenant.as_str()))
            {
                return Response::error(400, "unknown offer_id");
            }
            let order = Order {
                match_id: match_id.clone(),
                offer_id,
                tenant,
                need_context: body.str_of("need_context").unwrap_or("").to_string(),
                state: String::from("committed"),
                slot_id: body.str_of("slot_id").unwrap_or("").to_string(),
                appointment_day: body.str_of("slot_day").unwrap_or("").to_string(),
            };
            if let Some(db) = state.db.as_mut() {
                if let Err(e) = db.execute(
                    "INSERT INTO seller.orders (match_id, offer_id, tenant, need_context, state, slot_id, slot_day) \
                     VALUES ($1, $2, $3, $4, $5, $6, $7)",
                    &[
                        &order.match_id,
                        &order.offer_id,
                        &order.tenant,
                        &order.need_context,
                        &order.state,
                        &order.slot_id,
                        &order.appointment_day,
                    ],
                ) {
                    return store_error(db, "order store", e);
                }
            }
            let tenant = order.tenant.clone();
            state.orders.push(order);
            send_order_webhook(match_id.clone(), tenant, String::from("committed"));
            Response::json(
                201,
                &json::obj(vec![
                    ("match_id", json::s(&match_id)),
                    ("state", json::s("committed")),
                ]),
            )
        }
        ("GET", "/v1/orders") => {
            // The order board with all its entries, which include the
            // appointment. The harness also uses it to prove "zero commitments
            // before the buyer acts".
            let orders: Vec<json::Json> = state.orders.iter().map(order_json).collect();
            Response::json(
                200,
                &json::obj(vec![
                    ("count", json::n(state.orders.len() as i64)),
                    ("orders", json::arr(orders)),
                ]),
            )
        }
        ("POST", "/v1/orders/advance") => {
            let body = match json::parse(&req.body) {
                Ok(b) => b,
                Err(_) => return Response::problem(400, "invalid_request"),
            };
            let match_id = body.str_of("match_id").unwrap_or("").to_string();
            let requested = body.str_of("state").unwrap_or("").to_string();
            let index = match state.orders.iter().position(|o| o.match_id == match_id) {
                Some(i) => i,
                None => return Response::error(404, "no order for match_id"),
            };
            if requested == "fulfilled" && state.orders[index].state == "settled" {
                return Response::json(200, &order_json(&state.orders[index]));
            }
            if !next_state(&state.orders[index].state, &requested)
                && !(state.orders[index].state == "fulfilled" && requested == "fulfilled") {
                return Response::error(
                    409,
                    &format!("illegal transition {} -> {requested}", state.orders[index].state),
                );
            }
            // Find the final state first, store it in one write, and change
            // the memory last. Thus a store failure (503, memory not changed)
            // always permits a retry, and a crash cannot stop the database
            // mid-transition.
            let mut final_state = requested.clone();
            if requested == "fulfilled" {
                let confirm_body =
                    json::obj(vec![("match_id", json::s(&match_id))]).dump();
                match post_to_ledger(
                    &format!("{}/v1/settlements/confirm", ledger_url()),
                    &confirm_body,
                ) {
                    // The ledger gives 200 if a previous attempt confirmed this
                    // settlement before the service recorded the order state.
                    Ok((200 | 201, _)) => final_state = String::from("settled"),
                    Ok((status, body)) => {
                        eprintln!("settlement confirm returned {status}: {body}");
                        return Response::problem(503, "settlement_unavailable");
                    }
                    Err(e) => {
                        eprintln!("settlement confirm failed: {e}");
                        return Response::problem(503, "settlement_unavailable");
                    }
                }
            }
            if let Some(db) = state.db.as_mut() {
                if let Err(e) = db.execute(
                    "UPDATE seller.orders SET state = $1, updated_at = now() WHERE match_id = $2",
                    &[&final_state, &match_id],
                ) {
                    return store_error(db, "order store", e);
                }
            }
            state.orders[index].state = final_state.clone();
            let tenant = state.orders[index].tenant.clone();
            send_order_webhook(match_id.clone(), tenant, final_state);
            Response::json(
                200,
                &json::obj(vec![
                    ("match_id", json::s(&match_id)),
                    ("state", json::s(&state.orders[index].state)),
                ]),
            )
        }
        // If the stock is 0, this offer cannot be a match.
        // For the same inventory source version (delta_ts), the stock must agree.
        ("POST", "/v1/offers/inventory") => {
            let body = match json::parse(&req.body) {
                Ok(b) => b,
                Err(_) => return Response::problem(400, "invalid_request"),
            };
            let offer_id = match body.str_of("offer_id") {
                Some(o) => o.to_string(),
                None => return Response::error(400, "offer_id required"),
            };
            let stock = match body.i64_of("stock") {
                Some(s) if s >= 0 => s,
                _ => return Response::error(400, "stock (>= 0) required"),
            };
            if !state.offers.iter().any(|o| o.str_of("offer_id") == Some(offer_id.as_str())) {
                return Response::error(404, "unknown offer_id");
            }
            if !state.offers.iter().any(|offer| offer.str_of("offer_id") == Some(offer_id.as_str())
                && body.str_of("tenant").is_some()
                && offer.str_of("tenant") == body.str_of("tenant")) {
                return Response::problem(403, "tenant_mismatch");
            }
            let source_version = match body.i64_of("delta_ts") {
                Some(ts) if ts >= 0 => ts,
                None if body.get("delta_ts").is_none() => 0,
                _ => return Response::problem(400, "invalid_request"),
            };
            if let Some(db) = state.db.as_mut() {
                match db.execute("INSERT INTO seller.inventory (offer_id, stock, delta_ts) VALUES ($1, $2, $3)
                    ON CONFLICT (offer_id) DO UPDATE SET stock = EXCLUDED.stock, delta_ts = EXCLUDED.delta_ts
                    WHERE seller.inventory.delta_ts < EXCLUDED.delta_ts
                       OR (seller.inventory.delta_ts = EXCLUDED.delta_ts AND seller.inventory.stock = EXCLUDED.stock)",
                    &[&offer_id, &stock, &source_version]) {
                    Ok(0) => return Response::problem(409, "inventory_conflict"),
                    Ok(_) => {},
                    Err(e) => return store_error(db, "inventory", e),
                }
            } else if state.stock.iter().any(|(id, old_stock, old_version)| id == &offer_id
                && (source_version < *old_version || source_version == *old_version && stock != *old_stock)) {
                return Response::problem(409, "inventory_conflict");
            }
            state.stock.retain(|(id, _, _)| *id != offer_id);
            state.stock.push((offer_id.clone(), stock, source_version));
            Response::json(
                200,
                &json::obj(vec![("offer_id", json::s(&offer_id)), ("stock", json::n(stock))]),
            )
        }
        _ => {
            if let ("GET", Some(region)) =
                (req.method.as_str(), path.strip_prefix("/v1/offers/region/"))
            {
                // An offer whose stock was zeroed (s007) is NOT matchable -
                // external inventory truth governs matching. Untracked offers
                // (no stock entry) stay available.
                let offers: Vec<json::Json> = state
                    .offers
                    .iter()
                    .filter(|o| o.str_of("region") == Some(region))
                    .filter(|o| {
                        let id = o.str_of("offer_id").unwrap_or("");
                        !state.stock.iter().any(|(sid, s, _)| sid == id && *s == 0)
                    })
                    .cloned()
                    .collect();
                return Response::json(200, &json::obj(vec![("offers", json::arr(offers))]));
            }
            if let ("GET", Some(match_id)) =
                (req.method.as_str(), path.strip_prefix("/v1/orders/match/"))
            {
                return match state.orders.iter().find(|o| o.match_id == match_id) {
                    Some(order) => Response::json(200, &order_json(order)),
                    None => Response::error(404, "no order for match_id"),
                };
            }
            // s009.suppression: Elena's demand-outlook view is a read of the
            // published insights outlook (identical to Marcel's ads view by
            // construction).
            if let ("GET", Some(version)) =
                (req.method.as_str(), path.strip_prefix("/v1/demand-outlook/"))
            {
                return match request(
                    "GET",
                    &format!("{}/v1/outlooks/{version}", insights_url()),
                    None,
                ) {
                    Ok((200, text)) => match json::parse(&text) {
                        Ok(o) => Response::json(200, &o),
                        Err(e) => Response::error(502, &format!("bad outlook: {e}")),
                    },
                    Ok((status, _)) => Response::error(status, "outlook unavailable"),
                    Err(e) => Response::error(503, &format!("insights unavailable: {e}")),
                };
            }
            Response::error(404, "not found")
        }
    }
}

fn main() -> std::io::Result<()> {
    let mut db = open_db();
    let (offers, orders, stock) = match db.as_mut() {
        Some(client) => load_store(client),
        None => (Vec::new(), Vec::new(), Vec::new()),
    };
    serve_app(
        ServiceInfo {
            name: "seller-svc",
            version: env!("CARGO_PKG_VERSION"),
        },
        State { offers, orders, stock, db },
        handle,
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn transitions_are_gated() {
        assert!(next_state("committed", "provisioning"));
        assert!(next_state("provisioning", "fulfilled"));
        assert!(!next_state("committed", "fulfilled"));
        assert!(!next_state("committed", "settled"));
        assert!(!next_state("fulfilled", "settled"));
        assert!(!next_state("settled", "provisioning"));
    }

    #[test]
    fn order_record_has_no_identity_field() {
        let order = Order {
            match_id: "m1".to_string(),
            offer_id: "o1".to_string(),
            tenant: "elena-atelier".to_string(),
            need_context: "wish-list serving set, deliver by day 14".to_string(),
            state: "committed".to_string(),
            slot_id: String::new(),
            appointment_day: String::new(),
        };
        let text = order_json(&order).dump();
        for marker in ["buyer", "identity", "subscriber", "maya", "token"] {
            assert!(!text.contains(marker), "order leaked marker: {marker}");
        }
        assert!(!text.contains("appointment"), "no appointment without a slot");
    }

    #[test]
    fn booked_order_carries_an_identity_free_appointment() {
        let order = Order {
            match_id: "m2".to_string(),
            offer_id: "linen-midi-04".to_string(),
            tenant: "elena-atelier".to_string(),
            need_context: "midi dress fitting before Friday".to_string(),
            state: "committed".to_string(),
            slot_id: "thu-1".to_string(),
            appointment_day: "thursday".to_string(),
        };
        let record = order_json(&order);
        let appointment = record.get("appointment").expect("appointment present");
        assert_eq!(appointment.str_of("slot_id"), Some("thu-1"));
        assert_eq!(appointment.str_of("day"), Some("thursday"));
        let text = record.dump();
        for marker in ["buyer", "identity", "subscriber", "maya", "token"] {
            assert!(!text.contains(marker), "appointment leaked marker: {marker}");
        }
    }

    /// Runs deliver_event with scripted answers. Returns if it delivered, the
    /// number of sends and the waits that it requested.
    fn deliver_with(answers: Vec<Result<(u16, String), String>>) -> (bool, usize, Vec<u64>) {
        let mut answers = answers.into_iter();
        let mut sends = 0;
        let mut waits = Vec::new();
        let delivered = deliver_event(
            "fixture event",
            || {
                sends += 1;
                answers.next().unwrap_or_else(|| Err(String::from("fixture: no answer left")))
            },
            |delay| waits.push(delay.as_secs()),
        );
        (delivered, sends, waits)
    }

    #[test]
    fn event_delivery_resends_server_errors_and_transport_failures_then_stops() {
        let answers = vec![
            Err(String::from("connect fixture: Connection refused")),
            Ok((503, String::from("{}"))),
            Ok((200, String::from("{}"))),
        ];
        assert_eq!(deliver_with(answers), (true, 3, vec![1, 2]));
    }

    #[test]
    fn event_delivery_is_bounded() {
        let answers = (0..10).map(|_| Err(String::from("connect fixture: timed out"))).collect();
        assert_eq!(deliver_with(answers), (false, 5, vec![1, 2, 4, 8]));
    }

    #[test]
    fn a_refused_event_is_not_resent() {
        let answers = vec![Ok((400, String::from("{}"))), Ok((200, String::from("{}")))];
        assert_eq!(deliver_with(answers), (false, 1, vec![]));
    }
}
