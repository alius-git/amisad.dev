# LICENSEURI https://yuruna.link/license
# Copyright (c) 2026-2027 by Alisson Sol et al.
# GUID: 4205ac82-f268-4339-b5db-8218809a5256
# Build from the poc/ workspace root (the Rust workspace lives there):
#   docker build -f components/services/insights-svc/Dockerfile -t amisad/insights-svc .
FROM rust:1.99-slim-bookworm AS build
WORKDIR /src
COPY Cargo.toml Cargo.lock ./
COPY components ./components
RUN cargo build --release --locked -p insights-svc

FROM debian:bookworm-slim
COPY --from=build /src/target/release/insights-svc /usr/local/bin/insights-svc
ENV PORT=8080
EXPOSE 8080
ENTRYPOINT ["/usr/local/bin/insights-svc"]
