# LICENSEURI https://yuruna.link/license
# Copyright (c) 2026-2027 by Alisson Sol et al.
# GUID: 420eb19e-9fd2-46ed-9a6a-760e3ac8ddaa
# Build from the poc/ workspace root (the Rust workspace lives there):
#   docker build -f components/services/seller-svc/Dockerfile -t amisad/seller-svc .
FROM rust:1.99-slim-bookworm AS build
WORKDIR /src
COPY Cargo.toml Cargo.lock ./
COPY components ./components
RUN cargo build --release --locked -p seller-svc

FROM debian:bookworm-slim
COPY --from=build /src/target/release/seller-svc /usr/local/bin/seller-svc
ENV PORT=8080
EXPOSE 8080
ENTRYPOINT ["/usr/local/bin/seller-svc"]
