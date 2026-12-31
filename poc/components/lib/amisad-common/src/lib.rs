// LICENSEURI https://yuruna.link/license
// Copyright (c) 2026-2027 by Alisson Sol et al.
// GUID: 42240682-c787-42a0-bb7e-5f07d83a9b0d
//! Shared code for the AmisAd POC, without third-party crates. It contains a
//! small HTTP server (`serve_app`) and client (`request`), and a minimal JSON
//! value type with parser and serializer (`json`). It also contains SHA-256
//! (`sha256`) for the hash-chained ledgers, with a self-test against the FIPS
//! 180-4 vectors. When the POC becomes larger than the scenario work, a web
//! framework replaces these parts.

use std::cell::RefCell;
use std::io::{BufRead, BufReader, ErrorKind, Read, Write};
use std::net::{TcpListener, TcpStream, ToSocketAddrs};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Condvar, Mutex, OnceLock};
use std::thread::sleep;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

mod i18n;
#[cfg(unix)]
mod shutdown;

pub struct ServiceInfo {
    pub name: &'static str,
    pub version: &'static str,
}

pub struct Request {
    pub method: String,
    pub path: String,
    /// All header lines in arrival order: names as sent, values without the
    /// spaces and tabs around them. The 32 KiB header budget limits the list.
    pub headers: Vec<(String, String)>,
    pub body: String,
}

impl Request {
    /// The first value of the named header. Names match ignoring ASCII case,
    /// as HTTP defines them.
    pub fn header(&self, name: &str) -> Option<&str> {
        self.headers.iter()
            .find(|(candidate, _)| candidate.eq_ignore_ascii_case(name))
            .map(|(_, value)| value.as_str())
    }
}

pub struct Response {
    pub status: u16,
    pub body: String,
}

impl Response {
    /// Stable codes are protocol values. The server negotiates the message text.
    pub fn problem(status: u16, code: &str) -> Response {
        Response::json(status, &json::obj(vec![
            ("code", json::s(code)),
            ("error", json::s(&i18n::message("en-US", code))),
        ]))
    }
    /// A catalog problem plus `detail`, a developer diagnostic such as the
    /// upstream answer that caused the error. The detail is not
    /// translated.
    pub fn problem_detail(status: u16, code: &str, detail: &str) -> Response {
        Response::json(status, &json::obj(vec![
            ("code", json::s(code)),
            ("error", json::s(&i18n::message("en-US", code))),
            ("detail", json::s(detail)),
        ]))
    }
    /// Translates the `error` of a catalog problem into `locale` and keeps
    /// all other members. An error body that is a JSON object also gets
    /// `correlation_id`, the ID from the X-Request-Id response header.
    fn localized(self, locale: &str, request_id: &str) -> Response {
        let Ok(json::Json::Obj(mut members)) = json::parse(&self.body) else { return self };
        let code = members.iter()
            .find(|(name, _)| name == "code")
            .and_then(|(_, value)| value.as_str())
            .filter(|code| i18n::contains(code))
            .map(str::to_string);
        if code.is_none() && self.status < 400 {
            return self;
        }
        if let Some(code) = code {
            set_member(&mut members, "error", json::s(&i18n::message(locale, &code)));
        }
        if self.status >= 400 {
            set_member(&mut members, "correlation_id", json::s(request_id));
        }
        Response { status: self.status, body: json::Json::Obj(members).dump() }
    }

    pub fn json(status: u16, value: &json::Json) -> Response {
        Response { status, body: value.dump() }
    }
    pub fn error(status: u16, message: &str) -> Response {
        Response {
            status,
            body: json::obj(vec![("error", json::s(message))]).dump(),
        }
    }
}

/// Replaces the named member in place, or appends it.
fn set_member(members: &mut Vec<(String, json::Json)>, name: &str, value: json::Json) {
    match members.iter_mut().find(|(candidate, _)| candidate == name) {
        Some((_, current)) => *current = value,
        None => members.push((name.to_string(), value)),
    }
}

fn status_text(status: u16) -> &'static str {
    match status {
        200 => "OK",
        201 => "Created",
        400 => "Bad Request",
        401 => "Unauthorized",
        403 => "Forbidden",
        404 => "Not Found",
        408 => "Request Timeout",
        413 => "Content Too Large",
        409 => "Conflict",
        410 => "Gone",
        502 => "Bad Gateway",
        503 => "Service Unavailable",
        _ => "Internal Server Error",
    }
}

const MAX_HEADER_BYTES: usize = 32 * 1024;
const MAX_BODY_BYTES: usize = 1024 * 1024;
const REQUEST_TIMEOUT: Duration = Duration::from_secs(20);

/// The time until `deadline`, or the error TimedOut after it.
fn time_until(deadline: Instant) -> std::io::Result<Duration> {
    deadline.checked_duration_since(Instant::now())
        .filter(|time| !time.is_zero())
        .ok_or_else(|| std::io::Error::from(ErrorKind::TimedOut))
}

/// Stops each read and write at `deadline`. A read or a write also stops when
/// the peer makes no progress for `idle_limit`.
struct DeadlineStream<'a> {
    stream: &'a TcpStream,
    deadline: Instant,
    idle_limit: Duration,
}

impl Read for DeadlineStream<'_> {
    fn read(&mut self, buffer: &mut [u8]) -> std::io::Result<usize> {
        self.stream.set_read_timeout(Some(time_until(self.deadline)?.min(self.idle_limit)))?;
        self.stream.read(buffer)
    }
}

impl Write for DeadlineStream<'_> {
    fn write(&mut self, buffer: &[u8]) -> std::io::Result<usize> {
        self.stream.set_write_timeout(Some(time_until(self.deadline)?.min(self.idle_limit)))?;
        self.stream.write(buffer)
    }

    fn flush(&mut self) -> std::io::Result<()> {
        self.stream.flush()
    }
}

fn read_request(stream: &TcpStream, locale: &mut String) -> Result<Option<Request>, Response> {
    let invalid = || Response::problem(400, "invalid_request");
    let io_error = |error: std::io::Error| {
        if matches!(error.kind(), ErrorKind::TimedOut | ErrorKind::WouldBlock) {
            Response::problem(408, "request_timeout")
        } else {
            invalid()
        }
    };
    let mut reader = BufReader::new(DeadlineStream {
        stream, deadline: Instant::now() + REQUEST_TIMEOUT, idle_limit: REQUEST_TIMEOUT,
    });
    let mut budget = MAX_HEADER_BYTES;
    let mut read_line = |reader: &mut BufReader<DeadlineStream<'_>>| -> Result<String, Response> {
        let mut bytes = Vec::new();
        reader.take((budget + 1) as u64).read_until(b'\n', &mut bytes).map_err(io_error)?;
        if bytes.len() > budget {
            return Err(Response::problem(413, "request_too_large"));
        }
        budget -= bytes.len();
        if !bytes.is_empty() && !bytes.ends_with(b"\r\n") {
            return Err(invalid());
        }
        String::from_utf8(bytes).map_err(|_| invalid())
    };
    let line = read_line(&mut reader)?;
    if line.is_empty() { return Ok(None); }
    let parts: Vec<_> = line.split_whitespace().collect();
    if parts.len() != 3 || !matches!(parts[2], "HTTP/1.0" | "HTTP/1.1") {
        return Err(invalid());
    }
    let method = parts[0].to_string();
    let path = parts[1].to_string();
    let mut content_length = None;
    let mut headers = Vec::new();
    loop {
        let header = read_line(&mut reader)?;
        if header == "\r\n" { break; }
        let (name, value) = header.strip_suffix("\r\n").and_then(|h| h.split_once(':')).ok_or_else(invalid)?;
        if !is_token(name) {
            return Err(invalid());
        }
        if name.eq_ignore_ascii_case("transfer-encoding") {
            return Err(invalid());
        }
        if name.eq_ignore_ascii_case("accept-language") {
            *locale = i18n::negotiate(value.trim());
        }
        if name.eq_ignore_ascii_case("content-length") {
            let value = value.trim();
            if content_length.is_some() || value.is_empty() || !value.bytes().all(|c| c.is_ascii_digit()) {
                return Err(invalid());
            }
            let size = value.parse::<usize>().map_err(|_| Response::problem(413, "request_too_large"))?;
            if size > MAX_BODY_BYTES { return Err(Response::problem(413, "request_too_large")); }
            content_length = Some(size);
        }
        headers.push((name.to_string(), value.trim_matches([' ', '\t']).to_string()));
    }
    let mut body = vec![0; content_length.unwrap_or(0)];
    reader.read_exact(&mut body).map_err(io_error)?;
    Ok(Some(Request { method, path, headers, body: String::from_utf8(body).map_err(|_| invalid())? }))
}

/// An HTTP token (RFC 9110), the grammar of a header name.
fn is_token(name: &str) -> bool {
    !name.is_empty() && name.bytes().all(|c| c.is_ascii_alphanumeric() || b"!#$%&'*+-.^_`|~".contains(&c))
}

fn write_response(stream: &TcpStream, response: &Response, request_id: &str) {
    let payload = format!(
        "HTTP/1.1 {} {}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nX-Request-Id: {request_id}\r\nConnection: close\r\n\r\n{}",
        response.status,
        status_text(response.status),
        response.body.len(),
        response.body
    );
    let mut writer = stream;
    let _ = writer.write_all(payload.as_bytes());
}

/// X-Request-Id values that a service accepts: 1 to 64 characters that
/// are safe in a header or a log line without quotes. The service
/// replaces all other values.
fn request_id_is_valid(id: &str) -> bool {
    (1..=64).contains(&id.len())
        && id.bytes().all(|c| c.is_ascii_alphanumeric() || matches!(c, b'.' | b'_' | b'-'))
}

/// 16 hex characters: the counter keeps them distinct within a process, and
/// the process id and the clock keep them distinct across restarts.
fn mint_request_id() -> String {
    static MINTED: AtomicU64 = AtomicU64::new(0);
    let nanos = SystemTime::now().duration_since(UNIX_EPOCH).map(|time| time.as_nanos()).unwrap_or(0);
    let seed = format!("{}|{nanos}|{}", std::process::id(), MINTED.fetch_add(1, Ordering::Relaxed));
    sha256::hex_digest(seed.as_bytes())[..16].to_string()
}

thread_local! {
    static CORRELATION_ID: RefCell<Option<String>> = const { RefCell::new(None) };
}

/// The ID of the request that the handler of this thread serves. The value
/// is None outside a handler, and also on threads that a handler starts.
/// Calls through `request` forward it as X-Request-Id. Thus one ID
/// identifies all hops of a request.
pub fn correlation_id() -> Option<String> {
    CORRELATION_ID.with(|id| id.borrow().clone())
}

fn with_correlation_id<T>(id: &str, work: impl FnOnce() -> T) -> T {
    CORRELATION_ID.with(|current| *current.borrow_mut() = Some(id.to_string()));
    let result = work();
    CORRELATION_ID.with(|current| *current.borrow_mut() = None);
    result
}

/// The maximum number of connections that a service reads and answers at
/// the same time, with one thread for each. Thus a slow client or a long
/// handler does not stop the others. More connections wait in the listen
/// backlog until a thread completes its work.
const MAX_CONNECTIONS: usize = 32;

/// The maximum time without progress before /health reports the service stalled.
/// Progress is the start of the running handler, or the start or end of an
/// outbound call through `request`. EXCHANGE_LIMIT is the maximum time of one
/// call, without the lookup of the peer address. If a handler is silent for
/// longer than STALL_LIMIT, other work blocks it until a restart, for example a
/// database call on a half-open connection.
const STALL_LIMIT: Duration = Duration::from_secs(120);

/// The start time of the running handler in `monotonic_ms` time, 0 while none
/// runs. Handlers run one at a time, thus one value is sufficient.
static HANDLER_STARTED: AtomicU64 = AtomicU64::new(0);
/// The time when an outbound call of a handler through `request` last started
/// or completed. Calls from other threads, such as the lease renewal of
/// slice-runtime, do not change it. With a change from them, a wedged handler
/// looks busy.
static LAST_PROGRESS: AtomicU64 = AtomicU64::new(0);

/// Milliseconds on a monotonic clock. The count starts at 1. Thus 0 can show
/// that there is no value.
fn monotonic_ms() -> u64 {
    static START: OnceLock<Instant> = OnceLock::new();
    START.get_or_init(Instant::now).elapsed().as_millis() as u64 + 1
}

/// True when a handler runs, and STALL_LIMIT is over since its start and
/// since the last outbound progress.
fn stalled(handler_started: u64, last_progress: u64, now: u64) -> bool {
    handler_started != 0
        && now.saturating_sub(handler_started.max(last_progress)) > STALL_LIMIT.as_millis() as u64
}

#[cfg(unix)]
fn stopping() -> bool {
    shutdown::requested()
}

#[cfg(not(unix))]
fn stopping() -> bool {
    false
}

/// Counts the connection threads and lets the accept loop wait for room.
#[derive(Default)]
struct ConnectionGate {
    open: Mutex<usize>,
    closed: Condvar,
}

impl ConnectionGate {
    /// Tells if one more connection thread can start. A full gate waits a
    /// maximum of half a second for the end of a thread. Thus the accept loop
    /// can see SIGTERM.
    fn has_room(&self) -> bool {
        let open = self.open.lock().unwrap();
        let (open, _) = self.closed
            .wait_timeout_while(open, Duration::from_millis(500), |open| *open >= MAX_CONNECTIONS)
            .unwrap();
        *open < MAX_CONNECTIONS
    }
    fn enter(&self) {
        *self.open.lock().unwrap() += 1;
    }
    fn leave(&self) {
        *self.open.lock().unwrap() -= 1;
        self.closed.notify_one();
    }
}

/// Binds 0.0.0.0:$PORT (default 8080). /health and /version are built in. All
/// other requests go to `handler` with mutable service state.
///
/// Each connection has a separate thread, with a maximum of MAX_CONNECTIONS at
/// a time. /health and /version answer without the service state, thus probes
/// get an answer while a handler waits for a peer. /health answers 503
/// `service_stalled` only when the running handler showed no progress for
/// STALL_LIMIT.
///
/// All other requests take the state lock after they fully arrive. Thus
/// handlers run one at a time, and the service state has one writer. The POC
/// call graph is acyclic, thus a wait for a different service cannot cause a
/// deadlock.
///
/// Each response has X-Request-Id: the value of the caller if it is a short
/// token, or a new one. Error bodies repeat it as `correlation_id`, and each
/// 5xx answer writes one line with it to stderr.
///
/// On Unix, SIGTERM stops the intake. Running handlers complete and answer,
/// requests that did not start get 503 `service_stopping`, and the service
/// state drops before this returns. A handler panic stops the process with
/// 101, the status of a panic out of main. Thus the supervisor restarts the
/// service, and no other handler uses the state after the panic.
pub fn serve_app<S: Send>(
    info: ServiceInfo,
    state: S,
    handler: fn(&mut S, &Request) -> Response,
) -> std::io::Result<()> {
    let port = std::env::var("PORT").unwrap_or_else(|_| String::from("8080"));
    let addr = format!("0.0.0.0:{port}");
    let listener = TcpListener::bind(&addr)?;
    #[cfg(unix)]
    {
        shutdown::install()?;
        listener.set_nonblocking(true)?;
    }
    println!("{} {} listening on {addr}", info.name, info.version);
    let state = Mutex::new(state);
    let gate = ConnectionGate::default();
    std::thread::scope(|scope| -> std::io::Result<()> {
        loop {
            #[cfg(unix)]
            if shutdown::requested() { return Ok(()); }
            if !gate.has_room() { continue; }
            let stream = match listener.accept() {
                Ok((stream, _)) => stream,
                #[cfg(unix)]
                Err(error) if error.kind() == ErrorKind::WouldBlock => {
                    shutdown::wait_for_connection(&listener)?;
                    continue;
                }
                Err(error) if error.kind() == ErrorKind::Interrupted => continue,
                #[cfg(unix)]
                Err(error) if shutdown::transient_accept_error(&error) => {
                    sleep(Duration::from_millis(10));
                    continue;
                }
                #[cfg(not(unix))]
                Err(_) => continue,
                #[cfg(unix)]
                Err(error) => return Err(error),
            };
            #[cfg(unix)]
            {
                if shutdown::requested() { return Ok(()); }
                // On some Unix targets, accepted sockets inherit listener
                // flags. The request deadline reader must have blocking socket
                // reads.
                stream.set_nonblocking(false)?;
            }
            let _ = stream.set_write_timeout(Some(Duration::from_secs(5)));
            gate.enter();
            let (info, state, gate) = (&info, &state, &gate);
            let started = std::thread::Builder::new().spawn_scoped(scope, move || {
                if catch_unwind(AssertUnwindSafe(|| serve_connection(stream, info, state, handler))).is_err() {
                    eprintln!("{}: a request handler panicked; exiting so the supervisor restarts it", info.name);
                    std::process::exit(101);
                }
                gate.leave();
            });
            if let Err(error) = started {
                gate.leave();
                eprintln!("{}: dropped a connection: no thread to serve it: {error}", info.name);
            }
        }
    })
}

/// Reads one request and answers it. See serve_app.
fn serve_connection<S>(
    stream: TcpStream,
    info: &ServiceInfo,
    state: &Mutex<S>,
    handler: fn(&mut S, &Request) -> Response,
) {
    let mut locale = i18n::negotiate(&std::env::var("AMISAD_LOCALE").unwrap_or_default());
    let request = match read_request(&stream, &mut locale) {
        Ok(Some(request)) => request,
        Ok(None) => return,
        Err(response) => {
            let id = mint_request_id();
            write_response(&stream, &response.localized(&locale, &id), &id);
            return;
        }
    };
    let id = request.header("x-request-id")
        .filter(|id| request_id_is_valid(id))
        .map_or_else(mint_request_id, str::to_string);
    let response = match (request.method.as_str(), request.path.as_str()) {
        ("GET", "/health") => {
            if stalled(HANDLER_STARTED.load(Ordering::Relaxed), LAST_PROGRESS.load(Ordering::Relaxed), monotonic_ms()) {
                Response::problem(503, "service_stalled")
            } else {
                Response::json(
                    200,
                    &json::obj(vec![("status", json::s("ok")), ("service", json::s(info.name))]),
                )
            }
        }
        ("GET", "/version") => Response::json(
            200,
            &json::obj(vec![
                ("service", json::s(info.name)),
                ("version", json::s(info.version)),
            ]),
        ),
        _ => {
            let mut state = state.lock().unwrap_or_else(|_| {
                eprintln!("{}: a handler panicked while holding the service state; exiting", info.name);
                std::process::exit(101)
            });
            if stopping() {
                Response::problem(503, "service_stopping")
            } else {
                HANDLER_STARTED.store(monotonic_ms(), Ordering::Relaxed);
                let response = with_correlation_id(&id, || handler(&mut state, &request));
                HANDLER_STARTED.store(0, Ordering::Relaxed);
                response
            }
        }
    }
    .localized(&locale, &id);
    if response.status >= 500 {
        eprintln!("{}", server_error_line(info.name, &response, &request, &id));
    }
    write_response(&stream, &response, &id);
}

/// The stderr line for one 5xx answer. The method, the path and the `code` of
/// the body come from the client or the handler. Thus the function escapes
/// each of them to keep one answer on one line.
fn server_error_line(service: &str, response: &Response, request: &Request, id: &str) -> String {
    let code = json::parse(&response.body).ok().and_then(|body| body.str_of("code").map(str::to_string));
    format!(
        "{service} answered {} {} to {} {} (request {id})",
        response.status,
        code.as_deref().unwrap_or("-").escape_debug(),
        request.method.escape_debug(),
        request.path.escape_debug()
    )
}

/// Legacy skeleton entry point: /health and /version only.
pub fn serve(info: ServiceInfo) -> std::io::Result<()> {
    serve_app(info, (), |_, _| Response::error(404, "not found"))
}

/// The wait before the one dial retry. Clients connect to these services
/// through NodePorts. After a pod moves, the DNAT rule points to an address
/// that does not answer. kube-proxy corrects the rule after approximately one
/// sync interval. Two seconds is sufficient for this and keeps the wait short
/// for a service that is down.
const CONNECT_RETRY_DELAY: Duration = Duration::from_secs(2);

/// The maximum time of one connection attempt.
const CONNECT_LIMIT: Duration = Duration::from_secs(10);

/// The maximum time without progress of the peer after the connection starts.
const PEER_IDLE_LIMIT: Duration = Duration::from_secs(30);

/// The maximum time of one outbound call: two connection attempts, the pause
/// between them and one wait for the answer. One deadline applies to all these
/// steps. Thus a peer that sends its answer slowly cannot hold a handler longer.
/// The standard library has no limit for the address lookup, which occurs first.
const EXCHANGE_LIMIT: Duration = Duration::from_secs(52);

/// A new dial can correct these connect failures: the address was unroutable,
/// no process listened, or the handshake did not complete. Each shows a peer
/// that was temporarily absent and not an incorrect address.
///
/// The retry is only for the connect, because no data was written at that
/// point. If the peer has the bytes, a second send duplicates the
/// non-idempotent POSTs of this client (needs, bookings). Thus a failure after
/// the connect stays a failure.
fn connect_is_worth_retrying(error: &std::io::Error) -> bool {
    matches!(
        error.kind(),
        ErrorKind::HostUnreachable
            | ErrorKind::NetworkUnreachable
            | ErrorKind::ConnectionRefused
            | ErrorKind::TimedOut
    )
}

/// Minimal HTTP/1.1 client for plain-http service-to-service calls.
/// Returns (status, body). Only `http://host[:port]/path` URLs.
pub fn request(method: &str, url: &str, body: Option<&str>) -> Result<(u16, String), String> {
    request_with_headers(method, url, body, &[])
}

/// `request` with extra header lines, such as Authorization. The client sets
/// Host, Content-Type, Content-Length and Connection, and in a handler also
/// X-Request-Id. Before it connects, it rejects a name that is not an HTTP
/// token, or a value with a control character other than tab. The error does
/// not repeat the value.
pub fn request_with_headers(
    method: &str,
    url: &str,
    body: Option<&str>,
    headers: &[(&str, &str)],
) -> Result<(u16, String), String> {
    // The stall rule of /health uses these two stamps as the outbound progress.
    // Only the thread of a handler has a correlation ID. Thus only its calls
    // count.
    let in_handler = correlation_id().is_some();
    if in_handler { LAST_PROGRESS.store(monotonic_ms(), Ordering::Relaxed); }
    let result = exchange(method, url, body, headers, EXCHANGE_LIMIT);
    if in_handler { LAST_PROGRESS.store(monotonic_ms(), Ordering::Relaxed); }
    result
}

/// The mandatory Authorization value for appends to ledger-svc: `Bearer` and
/// the LEDGER_WRITE_TOKEN from the start of this process. None if the token
/// is unset or empty, as in unit tests and manual runs, where the ledger also
/// has none.
pub fn ledger_write_authorization() -> Option<String> {
    std::env::var("LEDGER_WRITE_TOKEN").ok()
        .filter(|token| !token.is_empty())
        .map(|token| format!("Bearer {token}"))
}

/// Tells if `authorization` is `Bearer <token>`, the check of a caller by a holder
/// of the ledger write token. The compare time does not change with the position
/// of the first incorrect character.
pub fn bearer_matches(token: &str, authorization: Option<&str>) -> bool {
    let Some((scheme, presented)) = authorization.and_then(|value| value.split_once(' ')) else { return false };
    scheme.eq_ignore_ascii_case("bearer")
        && presented.len() == token.len()
        && presented.bytes().zip(token.bytes()).fold(0u8, |difference, (a, b)| difference | (a ^ b)) == 0
}

/// POSTs `body` to an append endpoint of ledger-svc, with the Authorization header
/// if this process has the ledger write token.
pub fn post_to_ledger(url: &str, body: &str) -> Result<(u16, String), String> {
    let authorization = ledger_write_authorization();
    let headers: Vec<(&str, &str)> = authorization.iter().map(|value| ("Authorization", value.as_str())).collect();
    request_with_headers("POST", url, Some(body), &headers)
}

fn exchange(
    method: &str,
    url: &str,
    body: Option<&str>,
    headers: &[(&str, &str)],
    limit: Duration,
) -> Result<(u16, String), String> {
    let mut extra = String::new();
    if let Some(id) = correlation_id() {
        extra.push_str(&format!("X-Request-Id: {id}\r\n"));
    }
    for (name, value) in headers {
        if !is_token(name) || value.bytes().any(|c| c.is_ascii_control() && c != b'\t') {
            return Err(format!("invalid header {name:?} for {url}"));
        }
        extra.push_str(&format!("{name}: {value}\r\n"));
    }
    let rest = url
        .strip_prefix("http://")
        .ok_or_else(|| format!("unsupported url: {url}"))?;
    let (host_port, path) = match rest.find('/') {
        Some(i) => (&rest[..i], &rest[i..]),
        None => (rest, "/"),
    };
    let (host, port) = match host_port.rsplit_once(':') {
        Some((h, p)) => (h, p.parse::<u16>().map_err(|_| format!("bad port in {url}"))?),
        None => (host_port, 80),
    };
    let addr = (host, port)
        .to_socket_addrs()
        .map_err(|e| format!("resolve {host_port}: {e}"))?
        .next()
        .ok_or_else(|| format!("no address for {host_port}"))?;
    let deadline = Instant::now() + limit;
    let mut retried = false;
    let stream = loop {
        let attempt = time_until(deadline)
            .and_then(|time| TcpStream::connect_timeout(&addr, time.min(CONNECT_LIMIT)));
        match attempt {
            Ok(stream) => break stream,
            Err(e) if !retried && connect_is_worth_retrying(&e) => {
                // This line on stderr is the trace of a corrected
                // interruption. A run that passes after it used the retry. If
                // a run does not pass, the dialed address stayed unreachable.
                eprintln!(
                    "connect {host_port}: {e}; retrying once in {}s",
                    CONNECT_RETRY_DELAY.as_secs()
                );
                sleep(CONNECT_RETRY_DELAY);
                retried = true;
            }
            Err(e) => return Err(format!("connect {host_port}: {e}")),
        }
    };
    let mut peer = DeadlineStream { stream: &stream, deadline, idle_limit: PEER_IDLE_LIMIT };
    let body_text = body.unwrap_or("");
    let payload = format!(
        "{method} {path} HTTP/1.1\r\nHost: {host}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n{extra}\r\n{body_text}",
        body_text.len()
    );
    peer
        .write_all(payload.as_bytes())
        .map_err(|e| format!("send {url}: {e}"))?;
    let mut raw = Vec::new();
    peer
        .read_to_end(&mut raw)
        .map_err(|e| format!("read {url}: {e}"))?;
    let text = String::from_utf8_lossy(&raw);
    let mut lines = text.splitn(2, "\r\n");
    let status_line = lines.next().unwrap_or("");
    let status: u16 = status_line
        .split_whitespace()
        .nth(1)
        .and_then(|s| s.parse().ok())
        .ok_or_else(|| format!("bad status line from {url}: {status_line}"))?;
    let response_body = match text.find("\r\n\r\n") {
        Some(i) => text[i + 4..].to_string(),
        None => String::new(),
    };
    Ok((status, response_body))
}

/// Four-way split: carrier share 5%, platform 5%, ads 0 (campaign-free
/// scenarios), seller the remainder. The sum is accurate by construction.
/// Automatic closing (slice-runtime) and manual booking commits
/// (fabric-coordinator) share this function, thus they always agree.
pub fn four_way_split(value_cents: i64) -> (i64, i64, i64, i64) {
    let carrier_share = value_cents * 5 / 100;
    let platform = value_cents * 5 / 100;
    let ads = 0;
    let seller = value_cents - carrier_share - platform - ads;
    (seller, carrier_share, platform, ads)
}

/// Ad partner credit (s005.attribution): 60% for the agency and the remainder
/// for the creator. The sum is exactly ad_cents. The function is shared, as
/// four_way_split. Thus the ledger money (coordinator) and the attribution
/// dashboard (ads-svc) always agree.
pub fn ad_partner_credit_split(ad_cents: i64) -> (i64, i64) {
    let agency = ad_cents * 60 / 100;
    (agency, ad_cents - agency)
}

/// The month of a mandate budget (s006.mandate) that includes `ts`. Month 0
/// starts at the grant. A month has 30 days, thus the default mandate of 90
/// days has three months. The function is shared, as four_way_split. Thus the
/// coordinator, which applies the budget, and the auditor always agree.
pub fn budget_month(grant_ts: i64, ts: i64) -> i64 {
    (ts - grant_ts) / (30 * 86400)
}

pub mod sha256 {
    //! SHA-256 (FIPS 180-4), used for the hash-chained ledgers and derived ids.

    const K: [u32; 64] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4,
        0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe,
        0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f,
        0x4a7484aa, 0x5cb0a9dc, 0x76f988da, 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7,
        0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc,
        0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b,
        0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070, 0x19a4c116,
        0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7,
        0xc67178f2,
    ];

    pub fn digest(data: &[u8]) -> [u8; 32] {
        let mut h: [u32; 8] = [
            0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab,
            0x5be0cd19,
        ];
        let bit_len = (data.len() as u64).wrapping_mul(8);
        let mut msg = data.to_vec();
        msg.push(0x80);
        while msg.len() % 64 != 56 {
            msg.push(0);
        }
        msg.extend_from_slice(&bit_len.to_be_bytes());
        for chunk in msg.chunks(64) {
            let mut w = [0u32; 64];
            for i in 0..16 {
                w[i] = u32::from_be_bytes([
                    chunk[4 * i],
                    chunk[4 * i + 1],
                    chunk[4 * i + 2],
                    chunk[4 * i + 3],
                ]);
            }
            for i in 16..64 {
                let s0 = w[i - 15].rotate_right(7) ^ w[i - 15].rotate_right(18) ^ (w[i - 15] >> 3);
                let s1 = w[i - 2].rotate_right(17) ^ w[i - 2].rotate_right(19) ^ (w[i - 2] >> 10);
                w[i] = w[i - 16]
                    .wrapping_add(s0)
                    .wrapping_add(w[i - 7])
                    .wrapping_add(s1);
            }
            let (mut a, mut b, mut c, mut d, mut e, mut f, mut g, mut hh) =
                (h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7]);
            for i in 0..64 {
                let s1 = e.rotate_right(6) ^ e.rotate_right(11) ^ e.rotate_right(25);
                let ch = (e & f) ^ ((!e) & g);
                let t1 = hh
                    .wrapping_add(s1)
                    .wrapping_add(ch)
                    .wrapping_add(K[i])
                    .wrapping_add(w[i]);
                let s0 = a.rotate_right(2) ^ a.rotate_right(13) ^ a.rotate_right(22);
                let maj = (a & b) ^ (a & c) ^ (b & c);
                let t2 = s0.wrapping_add(maj);
                hh = g;
                g = f;
                f = e;
                e = d.wrapping_add(t1);
                d = c;
                c = b;
                b = a;
                a = t1.wrapping_add(t2);
            }
            h[0] = h[0].wrapping_add(a);
            h[1] = h[1].wrapping_add(b);
            h[2] = h[2].wrapping_add(c);
            h[3] = h[3].wrapping_add(d);
            h[4] = h[4].wrapping_add(e);
            h[5] = h[5].wrapping_add(f);
            h[6] = h[6].wrapping_add(g);
            h[7] = h[7].wrapping_add(hh);
        }
        let mut out = [0u8; 32];
        for (i, word) in h.iter().enumerate() {
            out[4 * i..4 * i + 4].copy_from_slice(&word.to_be_bytes());
        }
        out
    }

    pub fn hex_digest(data: &[u8]) -> String {
        digest(data).iter().map(|b| format!("{b:02x}")).collect()
    }
}

pub mod json {
    //! Minimal JSON value with parser and serializer. Numbers are f64
    //! internally. `as_i64` answers only for integral values, which is
    //! sufficient for the integer-cents money model of the POC.

    #[derive(Clone, Debug, PartialEq)]
    pub enum Json {
        Null,
        Bool(bool),
        Num(f64),
        Str(String),
        Arr(Vec<Json>),
        Obj(Vec<(String, Json)>),
    }

    pub fn s(value: &str) -> Json {
        Json::Str(value.to_string())
    }
    pub fn n(value: i64) -> Json {
        Json::Num(value as f64)
    }
    pub fn b(value: bool) -> Json {
        Json::Bool(value)
    }
    pub fn arr(items: Vec<Json>) -> Json {
        Json::Arr(items)
    }
    pub fn obj(pairs: Vec<(&str, Json)>) -> Json {
        Json::Obj(pairs.into_iter().map(|(k, v)| (k.to_string(), v)).collect())
    }

    impl Json {
        pub fn get(&self, key: &str) -> Option<&Json> {
            match self {
                Json::Obj(pairs) => pairs.iter().find(|(k, _)| k == key).map(|(_, v)| v),
                _ => None,
            }
        }
        pub fn as_str(&self) -> Option<&str> {
            match self {
                Json::Str(v) => Some(v),
                _ => None,
            }
        }
        pub fn as_bool(&self) -> Option<bool> {
            match self {
                Json::Bool(v) => Some(*v),
                _ => None,
            }
        }
        pub fn as_i64(&self) -> Option<i64> {
            match self {
                Json::Num(v) if v.fract() == 0.0 && v.abs() < 9.0e15 => Some(*v as i64),
                _ => None,
            }
        }
        pub fn as_arr(&self) -> Option<&Vec<Json>> {
            match self {
                Json::Arr(v) => Some(v),
                _ => None,
            }
        }
        pub fn str_of(&self, key: &str) -> Option<&str> {
            self.get(key)?.as_str()
        }
        pub fn i64_of(&self, key: &str) -> Option<i64> {
            self.get(key)?.as_i64()
        }
        pub fn bool_of(&self, key: &str) -> Option<bool> {
            self.get(key)?.as_bool()
        }

        pub fn dump(&self) -> String {
            let mut out = String::new();
            self.write(&mut out);
            out
        }

        fn write(&self, out: &mut String) {
            match self {
                Json::Null => out.push_str("null"),
                Json::Bool(v) => out.push_str(if *v { "true" } else { "false" }),
                Json::Num(v) => {
                    if v.fract() == 0.0 && v.abs() < 9.0e15 {
                        out.push_str(&format!("{}", *v as i64));
                    } else {
                        out.push_str(&format!("{v}"));
                    }
                }
                Json::Str(v) => write_string(v, out),
                Json::Arr(items) => {
                    out.push('[');
                    for (i, item) in items.iter().enumerate() {
                        if i > 0 {
                            out.push(',');
                        }
                        item.write(out);
                    }
                    out.push(']');
                }
                Json::Obj(pairs) => {
                    out.push('{');
                    for (i, (k, v)) in pairs.iter().enumerate() {
                        if i > 0 {
                            out.push(',');
                        }
                        write_string(k, out);
                        out.push(':');
                        v.write(out);
                    }
                    out.push('}');
                }
            }
        }
    }

    fn write_string(value: &str, out: &mut String) {
        out.push('"');
        for c in value.chars() {
            match c {
                '"' => out.push_str("\\\""),
                '\\' => out.push_str("\\\\"),
                '\n' => out.push_str("\\n"),
                '\r' => out.push_str("\\r"),
                '\t' => out.push_str("\\t"),
                c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
                c => out.push(c),
            }
        }
        out.push('"');
    }

    pub fn parse(text: &str) -> Result<Json, String> {
        let bytes: Vec<char> = text.chars().collect();
        let mut parser = Parser { chars: bytes, pos: 0, depth: 0 };
        parser.skip_ws();
        let value = parser.value()?;
        parser.skip_ws();
        if parser.pos != parser.chars.len() {
            return Err(format!("trailing characters at {}", parser.pos));
        }
        Ok(value)
    }

    struct Parser {
        chars: Vec<char>,
        pos: usize,
        depth: usize,
    }

    impl Parser {
        fn peek(&self) -> Option<char> {
            self.chars.get(self.pos).copied()
        }
        fn next(&mut self) -> Option<char> {
            let c = self.peek();
            if c.is_some() {
                self.pos += 1;
            }
            c
        }
        fn skip_ws(&mut self) {
            while matches!(self.peek(), Some(' ' | '\t' | '\n' | '\r')) {
                self.pos += 1;
            }
        }
        fn expect(&mut self, c: char) -> Result<(), String> {
            if self.next() == Some(c) {
                Ok(())
            } else {
                Err(format!("expected '{c}' at {}", self.pos))
            }
        }
        fn literal(&mut self, word: &str, value: Json) -> Result<Json, String> {
            for c in word.chars() {
                if self.next() != Some(c) {
                    return Err(format!("bad literal at {}", self.pos));
                }
            }
            Ok(value)
        }

        fn value(&mut self) -> Result<Json, String> {
            self.skip_ws();
            match self.peek() {
                Some('{' | '[') => {
                    if self.depth >= 64 { return Err(String::from("JSON nesting exceeds 64 containers")); }
                    self.depth += 1;
                    let result = if self.peek() == Some('{') { self.object() } else { self.array() };
                    self.depth -= 1;
                    result
                },
                Some('"') => Ok(Json::Str(self.string()?)),
                Some('t') => self.literal("true", Json::Bool(true)),
                Some('f') => self.literal("false", Json::Bool(false)),
                Some('n') => self.literal("null", Json::Null),
                Some(c) if c == '-' || c.is_ascii_digit() => self.number(),
                other => Err(format!("unexpected {other:?} at {}", self.pos)),
            }
        }

        fn object(&mut self) -> Result<Json, String> {
            self.expect('{')?;
            let mut pairs = Vec::new();
            self.skip_ws();
            if self.peek() == Some('}') {
                self.pos += 1;
                return Ok(Json::Obj(pairs));
            }
            loop {
                self.skip_ws();
                let key = self.string()?;
                if pairs.iter().any(|(existing, _)| existing == &key) {
                    return Err(String::from("duplicate JSON object key"));
                }
                self.skip_ws();
                self.expect(':')?;
                let value = self.value()?;
                pairs.push((key, value));
                self.skip_ws();
                match self.next() {
                    Some(',') => continue,
                    Some('}') => return Ok(Json::Obj(pairs)),
                    other => return Err(format!("expected ',' or '}}', got {other:?}")),
                }
            }
        }

        fn array(&mut self) -> Result<Json, String> {
            self.expect('[')?;
            let mut items = Vec::new();
            self.skip_ws();
            if self.peek() == Some(']') {
                self.pos += 1;
                return Ok(Json::Arr(items));
            }
            loop {
                let value = self.value()?;
                items.push(value);
                self.skip_ws();
                match self.next() {
                    Some(',') => continue,
                    Some(']') => return Ok(Json::Arr(items)),
                    other => return Err(format!("expected ',' or ']', got {other:?}")),
                }
            }
        }

        fn string(&mut self) -> Result<String, String> {
            self.expect('"')?;
            let mut out = String::new();
            loop {
                match self.next() {
                    None => return Err(String::from("unterminated string")),
                    Some('"') => return Ok(out),
                    Some('\\') => match self.next() {
                        Some('"') => out.push('"'),
                        Some('\\') => out.push('\\'),
                        Some('/') => out.push('/'),
                        Some('n') => out.push('\n'),
                        Some('r') => out.push('\r'),
                        Some('t') => out.push('\t'),
                        Some('b') => out.push('\u{0008}'),
                        Some('f') => out.push('\u{000c}'),
                        Some('u') => {
                            let first = self.hex4()?;
                            let code = if (0xd800..0xdc00).contains(&first) {
                                if self.next() != Some('\\') || self.next() != Some('u') {
                                    return Err(String::from("missing low surrogate"));
                                }
                                let low = self.hex4()?;
                                if !(0xdc00..0xe000).contains(&low) {
                                    return Err(String::from("invalid low surrogate"));
                                }
                                0x10000 + ((first - 0xd800) << 10) + (low - 0xdc00)
                            } else {
                                first
                            };
                            out.push(char::from_u32(code).ok_or("invalid Unicode surrogate")?);
                        }
                        other => return Err(format!("bad escape {other:?}")),
                    },
                    Some(c) if c < '\u{0020}' => return Err(String::from("unescaped control character")),
                    Some(c) => out.push(c),
                }
            }
        }

        fn hex4(&mut self) -> Result<u32, String> {
            let mut value = 0u32;
            for _ in 0..4 {
                let c = self.next().ok_or("truncated \\u escape")?;
                value = value * 16
                    + c.to_digit(16).ok_or_else(|| format!("bad hex digit {c}"))?;
            }
            Ok(value)
        }

        fn number(&mut self) -> Result<Json, String> {
            let start = self.pos;
            if self.peek() == Some('-') { self.pos += 1; }
            match self.next() {
                Some('0') => {},
                Some('1'..='9') => while matches!(self.peek(), Some('0'..='9')) { self.pos += 1; },
                _ => return Err(String::from("invalid JSON number")),
            }
            if self.peek() == Some('.') {
                self.pos += 1;
                if !matches!(self.peek(), Some('0'..='9')) { return Err(String::from("missing fractional digits")); }
                while matches!(self.peek(), Some('0'..='9')) { self.pos += 1; }
            }
            if matches!(self.peek(), Some('e' | 'E')) {
                self.pos += 1;
                if matches!(self.peek(), Some('+' | '-')) { self.pos += 1; }
                if !matches!(self.peek(), Some('0'..='9')) { return Err(String::from("missing exponent digits")); }
                while matches!(self.peek(), Some('0'..='9')) { self.pos += 1; }
            }
            let text: String = self.chars[start..self.pos].iter().collect();
            // On overflow, Rust float parsing gives infinity. dump() then
            // writes non-JSON ("inf"), which corrupts persisted payloads.
            match text.parse::<f64>() {
                Ok(v) if v.is_finite() => Ok(Json::Num(v)),
                _ => Err(format!("bad number '{text}'")),
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sha256_fips_vectors() {
        assert_eq!(
            sha256::hex_digest(b"abc"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
        assert_eq!(
            sha256::hex_digest(b""),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        );
    }

    #[test]
    fn connect_retries_only_where_another_dial_helps() {
        // After a pod moved, the NodePort DNAT points to an address that
        // does not answer: EHOSTUNREACH, "No route to host".
        assert!(connect_is_worth_retrying(&std::io::Error::from(
            ErrorKind::HostUnreachable
        )));
        assert!(connect_is_worth_retrying(&std::io::Error::from(
            ErrorKind::ConnectionRefused
        )));
        assert!(connect_is_worth_retrying(&std::io::Error::from(
            ErrorKind::TimedOut
        )));
        // A malformed or forbidden address is not a timing problem. A
        // new dial to it only uses the delay.
        assert!(!connect_is_worth_retrying(&std::io::Error::from(
            ErrorKind::InvalidInput
        )));
        assert!(!connect_is_worth_retrying(&std::io::Error::from(
            ErrorKind::PermissionDenied
        )));
    }

    /// Each test that calls `request` or runs a handler holds this lock.
    /// Thus a different test cannot move the shared stall stamps that
    /// one test reads.
    static STALL_STAMPS: Mutex<()> = Mutex::new(());

    fn hold_stall_stamps() -> std::sync::MutexGuard<'static, ()> {
        STALL_STAMPS.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    #[test]
    fn spent_retry_keeps_the_original_connect_error() {
        let _stamps = hold_stall_stamps();
        // No process listens on port 1, thus each dial is rejected. The call
        // takes CONNECT_RETRY_DELAY and must report the failure verbatim.
        let error = request("GET", "http://127.0.0.1:1/health", None).unwrap_err();
        assert!(error.starts_with("connect 127.0.0.1:1: "), "{error}");
    }

    #[test]
    fn json_roundtrip() {
        let value = json::obj(vec![
            ("name", json::s("serving set")),
            ("price_cents", json::n(12000)),
            ("auto_close", json::b(true)),
            ("tags", json::arr(vec![json::s("gift"), json::s("wish-list")])),
            ("note", json::Json::Null),
        ]);
        let text = value.dump();
        let parsed = json::parse(&text).expect("parse");
        assert_eq!(parsed, value);
        assert_eq!(parsed.i64_of("price_cents"), Some(12000));
        assert_eq!(parsed.bool_of("auto_close"), Some(true));
        assert_eq!(parsed.str_of("name"), Some("serving set"));
    }

    #[test]
    fn json_escapes() {
        let value = json::s("line\nquote\" slash\\ tab\t");
        let parsed = json::parse(&value.dump()).expect("parse");
        assert_eq!(parsed, value);
        let unicode = json::parse("\"\\u0041\\u00e9\"").expect("unicode");
        assert_eq!(unicode.as_str(), Some("Aé"));
    }

    #[test]
    fn json_rejects_unrepresentable_input() {
        // Without this check, an overflowing number becomes "inf" in
        // the dump (not JSON) and corrupts persisted hash-chained
        // payloads at the reload.
        assert!(json::parse("{\"x\":1e309}").is_err());
        assert!(json::parse("1e309").is_err());
        // A high surrogate must have a low surrogate. With an unpaired one,
        // the pairing subtraction underflows and causes a panic in debug
        // builds.
        assert!(json::parse("\"\\ud800\\u0041\"").is_err());
        let paired = json::parse("\"\\ud83d\\ude00\"").expect("surrogate pair");
        assert_eq!(paired.as_str(), Some("😀"));
    }

    #[test]
    fn request_keeps_its_headers_for_the_handler() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let mut client = TcpStream::connect(listener.local_addr().unwrap()).unwrap();
        client.write_all(b"POST /x HTTP/1.1\r\nAuthorization: Bearer t\r\nX-Request-Id:  abc \t\r\n\
            X-Trace: first\r\nX-Trace: second\r\nContent-Length: 2\r\n\r\n{}").unwrap();
        let (server, _) = listener.accept().unwrap();
        let mut locale = String::from("en-US");
        let Ok(Some(request)) = read_request(&server, &mut locale) else { panic!("the request was refused") };
        assert_eq!(request.header("authorization"), Some("Bearer t"));
        assert_eq!(request.header("X-REQUEST-ID"), Some("abc"));
        assert_eq!(request.header("x-trace"), Some("first"));
        assert_eq!(request.header("missing"), None);
        assert_eq!(request.headers.len(), 5);
        assert_eq!(request.headers[3], (String::from("X-Trace"), String::from("second")));
        assert_eq!(request.body, "{}");
    }

    /// Gives the result and the time of one call to a peer that does `work`.
    fn call_peer(body: &str, limit: Duration, work: fn(TcpStream)) -> (Result<(u16, String), String>, Duration) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}/x", listener.local_addr().unwrap());
        std::thread::scope(|scope| {
            scope.spawn(|| work(listener.accept().unwrap().0));
            let start = Instant::now();
            let result = exchange("POST", &url, Some(body), &[], limit);
            (result, start.elapsed())
        })
    }

    #[test]
    fn a_slow_answer_stops_at_the_limit_of_the_call() {
        // Each byte comes before a limit for one read stops the call.
        let (result, time) = call_peer("{}", Duration::from_millis(400), |mut peer| {
            let _ = peer.write_all(b"HTTP/1.1 200 OK\r\n\r\n");
            for _ in 0..60 {
                if peer.write_all(b"x").is_err() { break; }
                sleep(Duration::from_millis(50));
            }
        });
        assert!(result.as_ref().is_err_and(|error| error.starts_with("read ")), "{result:?}");
        assert!(time < Duration::from_secs(2), "{time:?}");
    }

    #[test]
    fn a_peer_that_does_not_read_stops_at_the_limit_of_the_call() {
        // The body is larger than the socket buffers.
        let body = "x".repeat(64 * 1024 * 1024);
        let (result, time) = call_peer(&body, Duration::from_millis(400), |peer| {
            sleep(Duration::from_secs(3));
            drop(peer);
        });
        assert!(result.as_ref().is_err_and(|error| error.starts_with("send ")), "{result:?}");
        assert!(time < Duration::from_secs(2), "{time:?}");
    }

    #[test]
    fn an_answer_before_the_limit_is_complete() {
        let (result, _) = call_peer("{}", EXCHANGE_LIMIT, |mut peer| {
            let mut request = [0; 1024];
            let _ = peer.read(&mut request);
            let _ = peer.write_all(b"HTTP/1.1 201 Created\r\n\r\n{}");
        });
        assert_eq!(result, Ok((201, String::from("{}"))));
    }

    #[test]
    fn the_limit_of_a_call_includes_each_step() {
        assert_eq!(EXCHANGE_LIMIT, CONNECT_LIMIT * 2 + CONNECT_RETRY_DELAY + PEER_IDLE_LIMIT);
        assert!(EXCHANGE_LIMIT < STALL_LIMIT);
    }

    #[test]
    fn an_expired_grant_answers_410_gone() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let mut client = TcpStream::connect(listener.local_addr().unwrap()).unwrap();
        let (server, _) = listener.accept().unwrap();
        write_response(&server, &Response::error(410, "disclosure grant expired"), "unit");
        drop(server);
        let mut reply = String::new();
        client.read_to_string(&mut reply).unwrap();
        assert!(reply.starts_with("HTTP/1.1 410 Gone\r\n"), "{reply}");
    }

    #[test]
    fn health_and_version_answer_while_the_state_is_locked() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let address = listener.local_addr().unwrap();
        let info = ServiceInfo { name: "unit", version: "test" };
        let state = Mutex::new(());
        let held = state.lock().unwrap();
        let replies = std::thread::scope(|scope| {
            let replies: Vec<String> = ["/health", "/version"].iter().map(|path| {
                let mut client = TcpStream::connect(address).unwrap();
                client.set_read_timeout(Some(Duration::from_secs(2))).unwrap();
                client.write_all(format!("GET {path} HTTP/1.1\r\n\r\n").as_bytes()).unwrap();
                let (server, _) = listener.accept().unwrap();
                let (info, state) = (&info, &state);
                scope.spawn(move || {
                    serve_connection(server, info, state, |_, _| Response::error(500, "the handler ran"))
                });
                let mut reply = Vec::new();
                // A timeout causes a short reply. The assertions below report it.
                let _ = client.read_to_end(&mut reply);
                String::from_utf8_lossy(&reply).into_owned()
            }).collect();
            // The test releases the state before the scope joins. Thus, with
            // a server that incorrectly waits for the state, the assertions
            // give an error and the test does not hang.
            drop(held);
            replies
        });
        assert!(replies[0].starts_with("HTTP/1.1 200 OK\r\n"), "{}", replies[0]);
        assert!(replies[0].ends_with("\r\n\r\n{\"status\":\"ok\",\"service\":\"unit\"}"), "{}", replies[0]);
        assert!(replies[1].starts_with("HTTP/1.1 200 OK\r\n"), "{}", replies[1]);
        assert!(replies[1].ends_with("\r\n\r\n{\"service\":\"unit\",\"version\":\"test\"}"), "{}", replies[1]);
    }

    #[test]
    fn stall_rule_needs_an_in_flight_request_without_recent_progress() {
        let second = 1000;
        let now = 1000 * second;
        assert!(!stalled(0, 0, now), "idle");
        assert!(!stalled(0, now - 500 * second, now), "idle after an old call");
        assert!(!stalled(now - 300 * second, now - 10 * second, now), "a handler still making calls");
        assert!(!stalled(now - 119 * second, now - 500 * second, now), "a handler inside the limit");
        assert!(stalled(now - 121 * second, 0, now), "silent since it started");
        assert!(stalled(now - 300 * second, now - 121 * second, now), "silent since its last call");
    }

    #[test]
    fn handlers_and_their_outbound_calls_feed_the_stall_rule() {
        static SEEN: Mutex<Vec<(u64, u64)>> = Mutex::new(Vec::new());
        let _stamps = hold_stall_stamps();
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let mut client = TcpStream::connect(listener.local_addr().unwrap()).unwrap();
        client.write_all(b"POST /x HTTP/1.1\r\nContent-Length: 0\r\n\r\n").unwrap();
        let (server, _) = listener.accept().unwrap();
        let (info, state) = (ServiceInfo { name: "unit", version: "test" }, Mutex::new(()));
        serve_connection(server, &info, &state, |_, _| {
            let started = HANDLER_STARTED.load(Ordering::Relaxed);
            // The stamps count milliseconds. With the pause, a progress stamp
            // from this call is after the handler start.
            sleep(Duration::from_millis(5));
            // The call is rejected before the connection. Thus it uses no
            // network, and only the progress stamps before and after the
            // exchange run.
            let refused = request_with_headers("GET", "http://127.0.0.1:1/", None, &[("bad name", "")]);
            assert!(refused.is_err());
            SEEN.lock().unwrap().push((started, LAST_PROGRESS.load(Ordering::Relaxed)));
            Response::json(200, &json::obj(vec![]))
        });
        let (started, progress) = SEEN.lock().unwrap()[0];
        assert_ne!(started, 0, "the handler start is stamped");
        assert!(progress > started, "an outbound call inside the handler stamps progress: {progress} <= {started}");
        assert_eq!(HANDLER_STARTED.load(Ordering::Relaxed), 0, "the start stamp clears when the handler returns");
    }

    #[test]
    fn outbound_calls_outside_a_handler_leave_the_progress_stamp_alone() {
        let _stamps = hold_stall_stamps();
        const MARK: u64 = 7;
        LAST_PROGRESS.store(MARK, Ordering::Relaxed);
        // Each call is rejected before the connection. Thus it uses no
        // network, and only the progress stamps before and after the exchange
        // can run. One call comes from this thread, and one comes from a
        // thread like the lease renewal of slice-runtime.
        assert!(request_with_headers("GET", "http://127.0.0.1:1/", None, &[("bad name", "")]).is_err());
        std::thread::spawn(|| request_with_headers("GET", "http://127.0.0.1:1/", None, &[("bad name", "")]))
            .join().unwrap().unwrap_err();
        assert_eq!(LAST_PROGRESS.load(Ordering::Relaxed), MARK, "a call made outside a handler stamped progress");
        LAST_PROGRESS.store(0, Ordering::Relaxed);
    }

    #[test]
    fn server_error_line_stays_on_one_line() {
        let request = Request {
            method: String::from("PO\nST"),
            path: String::from("/x\r\ny"),
            headers: Vec::new(),
            body: String::new(),
        };
        let response = Response::json(500, &json::obj(vec![("code", json::s("bad\ncode"))]));
        assert_eq!(
            server_error_line("unit", &response, &request, "contract-7"),
            "unit answered 500 bad\\ncode to PO\\nST /x\\r\\ny (request contract-7)"
        );
        let uncoded = Response::error(502, "identity unavailable");
        assert_eq!(
            server_error_line("unit", &uncoded, &request, "contract-8"),
            "unit answered 502 - to PO\\nST /x\\r\\ny (request contract-8)"
        );
    }

    #[test]
    fn request_ids_are_bounded_tokens_or_minted() {
        assert!(request_id_is_valid("abc-123.X_9"));
        assert!(request_id_is_valid(&"a".repeat(64)));
        let too_long = "a".repeat(65);
        for rejected in ["", too_long.as_str(), "two words", "line\r\nbreak", "caf\u{e9}"] {
            assert!(!request_id_is_valid(rejected), "{rejected:?}");
        }
        let (first, second) = (mint_request_id(), mint_request_id());
        assert_ne!(first, second);
        for minted in [&first, &second] {
            assert_eq!(minted.len(), 16, "{minted}");
            assert!(minted.bytes().all(|c| c.is_ascii_hexdigit()), "{minted}");
            assert!(request_id_is_valid(minted));
        }
    }

    #[test]
    fn problem_detail_keeps_detail_and_adds_the_correlation_id() {
        let response = Response::problem_detail(400, "invalid_request", "budget_cents is missing")
            .localized("pt-BR", "contract-1");
        assert_eq!(response.status, 400);
        let expected = i18n::message("pt-BR", "invalid_request");
        assert_ne!(expected, i18n::message("en-US", "invalid_request"));
        assert_eq!(json::parse(&response.body).unwrap(), json::obj(vec![
            ("code", json::s("invalid_request")),
            ("error", json::s(&expected)),
            ("detail", json::s("budget_cents is missing")),
            ("correlation_id", json::s("contract-1")),
        ]));
    }

    #[test]
    fn error_bodies_gain_the_correlation_id() {
        let refusal = Response::json(403, &json::obj(vec![
            ("status", json::s("refused")),
            ("reason", json::s("participation revoked")),
        ]));
        assert_eq!(json::parse(&refusal.localized("en-US", "contract-2").body).unwrap(), json::obj(vec![
            ("status", json::s("refused")),
            ("reason", json::s("participation revoked")),
            ("correlation_id", json::s("contract-2")),
        ]));
        let legacy = Response::error(502, "identity unavailable").localized("he-IL", "contract-3");
        assert_eq!(json::parse(&legacy.body).unwrap(), json::obj(vec![
            ("error", json::s("identity unavailable")),
            ("correlation_id", json::s("contract-3")),
        ]));
        let created = Response::json(201, &json::obj(vec![("committed", json::b(true))]));
        let unchanged = created.body.clone();
        assert_eq!(created.localized("pt-BR", "contract-4").body, unchanged);
        let not_an_object = Response { status: 500, body: String::from("[\"x\"]") };
        assert_eq!(not_an_object.localized("en-US", "contract-5").body, "[\"x\"]");
    }

    #[test]
    fn client_sends_extra_headers_and_forwards_the_request_id() {
        let _stamps = hold_stall_stamps();
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}/v1/append", listener.local_addr().unwrap());
        let peer = std::thread::spawn(move || {
            let mut seen = Vec::new();
            for _ in 0..2 {
                let (stream, _) = listener.accept().unwrap();
                let mut locale = String::new();
                let Ok(Some(request)) = read_request(&stream, &mut locale) else { panic!("the request was refused") };
                write_response(&stream, &Response::json(201, &json::obj(vec![])), "peer");
                seen.push(request.headers);
            }
            seen
        });
        let sent = with_correlation_id("contract-6", || {
            request_with_headers("POST", &url, Some("{}"), &[("Authorization", "Bearer t")])
        });
        assert_eq!(sent, Ok((201, String::from("{}"))));
        assert_eq!(correlation_id(), None, "the id belongs to the handler call only");
        assert_eq!(request("GET", &url, None), Ok((201, String::from("{}"))));
        let seen = peer.join().unwrap();
        assert!(seen[0].contains(&(String::from("Authorization"), String::from("Bearer t"))), "{:?}", seen[0]);
        assert!(seen[0].contains(&(String::from("X-Request-Id"), String::from("contract-6"))), "{:?}", seen[0]);
        assert!(!seen[1].iter().any(|(name, _)| name.eq_ignore_ascii_case("x-request-id")), "{:?}", seen[1]);
        for (name, value) in [("Bad Name", "v"), ("X-Token", "secret\r\nInjected: 1"), ("X-Token", "secret\0")] {
            let refused = request_with_headers("GET", &url, None, &[(name, value)]).unwrap_err();
            assert!(refused.starts_with("invalid header"), "{refused}");
            assert!(!refused.contains("secret"), "{refused}");
        }
    }
}

#[cfg(test)]
mod json_boundary_tests {
    use super::json;
    #[test]
    fn nested_input_is_bounded_before_descent() {
        let at_limit = format!("{}0{}", "[".repeat(64), "]".repeat(64));
        let value = json::parse(&at_limit).unwrap();
        assert_eq!(value.dump(), at_limit);
        for depth in [65, 4096] {
            assert!(json::parse(&format!("{}0{}", "[".repeat(depth), "]".repeat(depth))).is_err());
        }
    }
    #[test]
    fn strict_json_grammar_and_unique_keys() {
        for text in ["01", "-01", "1.", "1e", "1e+", "[1,]", "{\"a\":1,\"a\":2}", "\"raw\nline\"", "\"\\uDC00\""] {
            assert!(json::parse(text).is_err(), "accepted {text:?}");
        }
        for text in ["0", "-0", "1.0", "1e+2", "-0.1E-2", "\"\\uD83D\\uDE00\"", "\"escaped\\nline\""] {
            assert!(json::parse(text).is_ok(), "rejected {text:?}");
        }
    }
}
