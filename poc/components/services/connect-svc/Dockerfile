# LICENSEURI https://yuruna.link/license
# Copyright (c) 2026-2027 by Alisson Sol et al.
# GUID: 42aedf08-1163-4cc2-bd88-35228051909b
# Build from the poc/ workspace root (the Rust workspace lives there):
#   docker build -f components/services/connect-svc/Dockerfile -t amisad/connect-svc .
FROM rust:1.99-slim-bookworm AS build
WORKDIR /src
COPY Cargo.toml Cargo.lock ./
COPY components ./components
RUN cargo build --release --locked -p connect-svc

FROM debian:bookworm-slim
COPY --from=build /src/target/release/connect-svc /usr/local/bin/connect-svc
ENV PORT=8080
EXPOSE 8080
ENTRYPOINT ["/usr/local/bin/connect-svc"]
