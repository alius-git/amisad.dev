# LICENSEURI https://yuruna.link/license
# Copyright (c) 2026-2027 by Alisson Sol et al.
# GUID: 424fc348-2c93-45e3-9164-cd72253f6d0b
# Build from the poc/ workspace root (the Rust workspace lives there):
#   docker build -f components/services/fabric-coordinator/Dockerfile -t amisad/fabric-coordinator .
FROM rust:1.99-slim-bookworm AS build
WORKDIR /src
COPY Cargo.toml Cargo.lock ./
COPY components ./components
RUN cargo build --release --locked -p fabric-coordinator

FROM debian:bookworm-slim
COPY --from=build /src/target/release/fabric-coordinator /usr/local/bin/fabric-coordinator
ENV PORT=8080
EXPOSE 8080
ENTRYPOINT ["/usr/local/bin/fabric-coordinator"]
