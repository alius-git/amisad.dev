# LICENSEURI https://yuruna.link/license
# Copyright (c) 2026-2027 by Alisson Sol et al.
# GUID: 42a1478f-eca9-4618-835b-7f20a9be4943
# Build from the poc/ workspace root (the Rust workspace lives there):
#   docker build -f components/services/audit-svc/Dockerfile -t amisad/audit-svc .
FROM rust:1.99-slim-bookworm AS build
WORKDIR /src
COPY Cargo.toml Cargo.lock ./
COPY components ./components
RUN cargo build --release --locked -p audit-svc

FROM debian:bookworm-slim
COPY --from=build /src/target/release/audit-svc /usr/local/bin/audit-svc
ENV PORT=8080
EXPOSE 8080
ENTRYPOINT ["/usr/local/bin/audit-svc"]
