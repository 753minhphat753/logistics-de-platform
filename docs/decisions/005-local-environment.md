# ADR-005: PostgreSQL 15 in Docker for local development

**Status:** Accepted · 2026-10-25 · Relates to NFR-7, NFR-9

## Context

Development needs a database that is quick to set up, isolated from the host and free.

## Decision

- Run `postgres:15-alpine` in a container named `logistics-postgres`.
- Use one database, `logistics`, with a schema per layer: `source`, `raw`, `staging`, `warehouse`.
- Read credentials from `.env`, which is never committed.

## Alternatives

| Option | Why not |
|---|---|
| PostgreSQL installed on the host | Versions differ between machines and it is harder to reset |
| Separate servers for source and warehouse | More realistic isolation, but unnecessary overhead on one laptop |

## Consequences

- The database can be recreated with a few commands; see the [README](../../README.md#local-setup).
- Source and warehouse share resources, so local timings do not show the effect of analytical load on an operational system.
- The container is started manually until Docker Compose is added in V8.
