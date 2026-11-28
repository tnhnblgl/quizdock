# syntax=docker/dockerfile:1

# ---- build ----
FROM node:24-trixie-slim AS build
RUN corepack enable
WORKDIR /app

ARG TARGETARCH
RUN if [ "$TARGETARCH" = arm64 ]; then echo linux-arm64-openssl-3.0.x; else echo debian-openssl-3.0.x; fi > /prisma-target

# Manifests d'abord (cache des couches d'install).
COPY pnpm-workspace.yaml package.json pnpm-lock.yaml .npmrc tsconfig.base.json ./
COPY packages/contracts/package.json packages/contracts/
COPY apps/backend/package.json apps/backend/
COPY apps/frontend/package.json apps/frontend/
COPY apps/backend/prisma apps/backend/prisma
COPY apps/backend/prisma.config.ts apps/backend/
RUN PRISMA_CLI_BINARY_TARGETS=$(cat /prisma-target) \
    pnpm install --filter @quiz-dock/backend... --filter @quiz-dock/frontend... --frozen-lockfile

# Sources + builds
COPY packages/contracts packages/contracts
COPY apps/backend apps/backend
COPY apps/frontend apps/frontend
ARG APP_VERSION=dev
ENV APP_VERSION=$APP_VERSION
ARG VITE_LOCALES_IN_PROGRESS=
RUN export PRISMA_CLI_BINARY_TARGETS=$(cat /prisma-target) \
 && pnpm --filter @quiz-dock/contracts build \
 && pnpm --filter @quiz-dock/frontend build \
 && pnpm --filter @quiz-dock/backend build \
 && pnpm --filter @quiz-dock/backend deploy --legacy --prod /out \
 && cp -r apps/backend/prisma /out/prisma \
 && cp -r apps/backend/prisma.config.ts /out/prisma.config.ts \
 && cp -r apps/backend/samples /out/samples \
 && (cd /out && node_modules/.bin/prisma generate --schema prisma/schema.prisma) \
 && cp -r apps/frontend/dist /out/client \
 && mkdir -p /data/media /data/store && chown -R 65532:65532 /data/media /data/store

# ---- runtime ----
FROM node:24-trixie-slim AS runtime
WORKDIR /app
ENV NODE_ENV=production
ARG APP_VERSION=dev
ENV APP_VERSION=$APP_VERSION
ENV PORT=3000
ENV CHECKPOINT_DISABLE=1
ENV CLIENT_DIR=/app/client
ENV MEDIA_DIR=/data/media \
    STORE_DIR=/data/store

COPY --from=build /out/node_modules ./node_modules
COPY --from=build /out/dist ./dist
COPY --from=build /out/client ./client
COPY --from=build /out/prisma ./prisma
COPY --from=build /out/prisma.config.ts ./prisma.config.ts
COPY --from=build /out/samples ./samples
COPY --from=build --chown=65532:65532 /data/media /data/media
COPY --from=build --chown=65532:65532 /data/store /data/store

COPY docker/qd /usr/local/bin/qd
RUN chmod 755 /usr/local/bin/qd

USER 65532:65532
EXPOSE 3000

HEALTHCHECK --interval=15s --timeout=5s --start-period=20s --retries=5 \
  CMD ["node", "-e", "fetch(`http://127.0.0.1:${process.env.PORT || 3000}/health/ready`).then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))"]

CMD ["sh", "-c", "case \"$DATABASE_URL\" in *\\?*) export DATABASE_URL=\"${DATABASE_URL}&sslmode=require\";; *) export DATABASE_URL=\"${DATABASE_URL}?sslmode=require\";; esac && ./node_modules/.bin/prisma migrate deploy && exec node dist/main.js"]
