# LICENSEURI https://yuruna.link/license
# Copyright (c) 2026-2027 by Alisson Sol et al.
# GUID: 42d63344-006d-4448-b401-3e9ffcf6f652
# Build from the poc/ workspace root (the Rust workspace lives there):
#   docker build -f components/services/resource-svc/Dockerfile -t amisad/resource-svc .
FROM rust:1.99-slim-bookworm AS build
WORKDIR /src
COPY Cargo.toml Cargo.lock ./
COPY components ./components
RUN cargo build --release --locked -p resource-svc

FROM debian:bookworm-slim
COPY --from=build /src/target/release/resource-svc /usr/local/bin/resource-svc
ENV PORT=8080
EXPOSE 8080
ENTRYPOINT ["/usr/local/bin/resource-svc"]
