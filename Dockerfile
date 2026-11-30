# syntax=docker/dockerfile:1

# Container images for the application.
#
# This file builds two images:
#
#   --target runner    the Next.js standalone server
#   --target migrator  the database migration job
#
# The build stage compiles the standalone server. The runner stage contains
# only the dependencies that Next.js traced while building, so the image ships
# no compilers, no test runners and no migration tooling. The migrator stage
# keeps the full dependency tree, because drizzle-kit is a development tool.
#
# Migrations are applied by the migrator image instead of by the application
# container: running them on every container start means that two replicas of
# the same deployment can execute the same migration at the same time, and
# `CREATE TABLE` is not idempotent.

ARG NODE_VERSION=24

FROM node:${NODE_VERSION}-alpine AS base
RUN apk add --no-cache libc6-compat
WORKDIR /app

# --- dependencies -----------------------------------------------------------

FROM base AS deps
COPY package.json package-lock.json ./
RUN npm ci

# --- build ------------------------------------------------------------------

FROM base AS builder
COPY --from=deps /app/node_modules ./node_modules
COPY . .

# Next.js embeds NEXT_PUBLIC_* variables at build time, so the public Clerk
# key and the app URL must be supplied here. The server-side values are only
# needed to satisfy environment validation during the build; the real values
# are injected at runtime.
ARG NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY=pk_test_replace_me
ARG NEXT_PUBLIC_APP_URL=http://localhost:3000
ARG CLERK_SECRET_KEY=build_time_placeholder
ARG DATABASE_URL=postgresql://build:build@127.0.0.1:5432/build
ENV NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY=${NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY}
ENV NEXT_PUBLIC_APP_URL=${NEXT_PUBLIC_APP_URL}
ENV CLERK_SECRET_KEY=${CLERK_SECRET_KEY}
ENV DATABASE_URL=${DATABASE_URL}
ENV NEXT_TELEMETRY_DISABLED=1

# `npm run build` also runs the database migrations, which need a reachable
# database. Migrations are applied by the migrator image instead, so only the
# Next.js build runs here.
RUN npm run build:next

# --- migrations -------------------------------------------------------------

# The migrator image applies the pending migrations once, before the
# application is rolled out. It is meant to run as a single job: the
# migrations are applied in the order they were generated, and a second
# migrator running at the same time would fail on the same `CREATE TABLE`.
FROM deps AS migrator
ENV NODE_ENV=production
ENV NEXT_TELEMETRY_DISABLED=1
COPY . .
USER node
CMD ["npm", "run", "db:migrate"]

# --- runtime ----------------------------------------------------------------

FROM base AS runner
ENV NODE_ENV=production
ENV NEXT_TELEMETRY_DISABLED=1
ENV PORT=3000
# The standalone server binds to $HOSTNAME. It has to be a wildcard address:
# when it binds to a loopback address, Next.js normalises the request origin
# to `localhost`, which no longer matches the incoming host and turns every
# page request into a redirect loop.
ENV HOSTNAME=0.0.0.0

COPY --from=builder --chown=node:node /app/.next/standalone ./
COPY --from=builder --chown=node:node /app/.next/static ./.next/static
COPY --from=builder --chown=node:node /app/public ./public

USER node
EXPOSE 3000

HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
  CMD node -e "fetch('http://127.0.0.1:'+(process.env.PORT||3000)+'/api/health').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))"

CMD ["node", "server.js"]
