# LICENSEURI https://yuruna.link/license
# Copyright (c) 2026-2027 by Alisson Sol et al.
# GUID: 42a4b2ab-a3bc-4cd2-8a32-1b61ce033e39
# Build from the poc/ workspace root (the Rust workspace lives there):
#   docker build -f components/edge/slice-runtime/Dockerfile -t amisad/slice-runtime .
FROM rust:1.99-slim-bookworm AS build
WORKDIR /src
COPY Cargo.toml Cargo.lock ./
COPY components ./components
RUN cargo build --release --locked -p slice-runtime

FROM debian:bookworm-slim
COPY --from=build /src/target/release/slice-runtime /usr/local/bin/slice-runtime
ENV PORT=8080
EXPOSE 8080
ENTRYPOINT ["/usr/local/bin/slice-runtime"]
