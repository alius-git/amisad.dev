# LICENSEURI https://yuruna.link/license
# Copyright (c) 2026-2027 by Alisson Sol et al.
# GUID: 42a6f97b-c0aa-4e24-a293-2f4de41feca1
# Build from the poc/ workspace root (the Rust workspace lives there):
#   docker build -f components/services/platform-svc/Dockerfile -t amisad/platform-svc .
FROM rust:1.99-slim-bookworm AS build
WORKDIR /src
COPY Cargo.toml Cargo.lock ./
COPY components ./components
RUN cargo build --release --locked -p platform-svc

FROM debian:bookworm-slim
COPY --from=build /src/target/release/platform-svc /usr/local/bin/platform-svc
ENV PORT=8080
EXPOSE 8080
ENTRYPOINT ["/usr/local/bin/platform-svc"]
