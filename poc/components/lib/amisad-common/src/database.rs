// LICENSEURI https://yuruna.link/license
// Copyright (c) 2026-2027 by Alisson Sol et al.
// GUID: 429622cf-a4da-4b51-be1e-69d66c3b871e

// Optional PostgreSQL policy, compiled only by services that own a database.
use amisad_common::Response;
use postgres::{Client, NoTls};

pub fn connect(url: Option<&str>) -> Result<Option<Client>, postgres::Error> {
    match url.filter(|u| !u.is_empty()) {
        None => Ok(None),
        Some(url) => Client::connect(url, NoTls).map(Some),
    }
}

pub fn open(service: &str) -> Option<Client> {
    connect(std::env::var("DATABASE_URL").ok().as_deref()).unwrap_or_else(|e| {
        eprintln!("{service}: DATABASE_URL set but connection failed: {e}");
        std::process::exit(1);
    })
}

// This synchronous store cannot recover a lost connection: the supervisor
// restarts and reloads it. After SQL errors, the process stays available for
// a retry.
pub fn store_error(service: &str, db: &Client, what: &str, e: postgres::Error) -> Response {
    if db.is_closed() {
        eprintln!("{service}: {what}: connection lost ({e}); exiting to reload");
        std::process::exit(1);
    }
    Response::problem_detail(503, "store_unavailable", &format!("{what} unavailable: {e}"))
}

#[cfg(test)]
mod tests {
    #[test]
    fn optional_and_invalid_configuration() {
        assert!(super::connect(None).unwrap().is_none());
        assert!(super::connect(Some("")).unwrap().is_none());
        assert!(super::connect(Some("invalid option")).is_err());
    }
}
