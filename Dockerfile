# Open Drive host in a container: for Windows (Docker Desktop / WSL2), macOS (Docker Desktop, or any Linux VM),
# NAS boxes and servers. UNTESTED in this repository (no Docker available where it was written).
FROM node:22-slim AS web
RUN apt-get update && apt-get install -y --no-install-recommends python3 && rm -rf /var/lib/apt/lists/*
WORKDIR /src
COPY web web
COPY tools tools
RUN cd web && npm install --no-audit --no-fund && npm run build && cd .. && python3 tools/pack_assets.py

FROM ubuntu:24.04 AS build
RUN apt-get update && apt-get install -y --no-install-recommends gcc libc6-dev libssl-dev libsqlite3-dev libargon2-dev libfuse3-dev pkg-config curl xz-utils ca-certificates && rm -rf /var/lib/apt/lists/*
RUN curl -fsSL https://nim-lang.org/download/nim-2.2.6-linux_x64.tar.xz | tar -xJ -C /opt && ln -s /opt/nim-2.2.6/bin/nim /usr/local/bin/nim
WORKDIR /src
COPY src src
COPY nim.cfg .
COPY --from=web /src/web/dist.bin web/dist.bin
RUN mkdir bin && nim c -d:release -o:bin/opend src/opend.nim && nim c -d:release -o:bin/odctl src/odctl.nim

FROM ubuntu:24.04
RUN apt-get update && apt-get install -y --no-install-recommends libssl3 libsqlite3-0 libargon2-1 openssl ca-certificates && rm -rf /var/lib/apt/lists/*
COPY --from=build /src/bin/opend /src/bin/odctl /usr/local/bin/
ENV OPENDRIVE_ROOT=/data OPENDRIVE_ADMIN_BIND=0.0.0.0
VOLUME /data
EXPOSE 7777 7778 7779
ENTRYPOINT ["opend"]
