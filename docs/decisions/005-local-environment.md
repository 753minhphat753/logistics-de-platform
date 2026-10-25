# ADR-005 — Local Development Environment & PostgreSQL 15 Engine Configuration

**Status:** Accepted  
**Date:** 2026-10-25  
**Deciders:** Solo developer (portfolio project)  
**Related requirements:** Section 10 (Logical Architecture Layering), Section 9 (Local Setup), Checklist Ngày 7

---

## 1. Context

To develop, execute, and validate all data pipelines locally before cloud migration (V9), an isolated, standardized database environment is required.

Key requirements:
- **Portability:** Fast setup across different host machines without conflicting with existing host software.
- **Feature Completeness:** Support for modern SQL capabilities (e.g., `MERGE`, enhanced JSON/B-Tree indexing, window functions, trigger mechanics).
- **Cost & Resource Footprint:** Capable of running smoothly on a personal development machine alongside IDE and background processes.

---

## 2. Decision

We standardize the local data platform environment on **PostgreSQL 15** running inside a Docker container:

1. **Docker Container Image:** `postgres:15-alpine`
   - Container name: `logistics-postgres`
   - Port mapping: `5432:5432`
   - Default superuser: `postgres`
   - Database name: `logistics`
2. **Logical Schema Separation within a Single Database Instance:**
   - Instead of maintaining multiple database servers for OLTP, Raw, Staging, and Data Warehouse, we use a single PostgreSQL database instance partitioned into distinct schemas:
     - `source`: Simulated OLTP operational system.
     - `raw`: High-fidelity, unconstrained landing layer.
     - `staging`: Cleaned, validated, and typed intermediate layer (V3).
     - `warehouse`: Dimensional star-schema layer (V3/V4).
3. **Connection Management:**
   - Managed via standard `.env` configuration file (`POSTGRES_HOST`, `POSTGRES_PORT`, `POSTGRES_DB`, `POSTGRES_USER`, `POSTGRES_PASSWORD`).
   - `.env` is strictly gitignored; template provided in `.env.example`.

---

## 3. Rationale

- **PostgreSQL 15 Stability & Features:** Introduces native SQL `MERGE` statement, improved sorting/indexing performance, and memory optimization for analytical queries.
- **Schema Separation as a Teaching & Portfolio Asset:** Demonstrates clear data engineering architectural boundaries (Medallion / Inmon / Kimball layering) while keeping local resource consumption minimal (~50MB RAM footprint for PostgreSQL Alpine).
- **Alpine Linux Footprint:** Minimal disk space (<40MB base image) and minimal attack surface.

---

## 4. Consequences

### Positive Consequences
- Setup is fully automated in seconds via `docker run` or Docker Compose.
- Complete parity across environments for testing SQL DDL, DML, triggers, and procedures.
- Safe testing of failure modes (e.g. killing container, network interruption simulation).

### Known Limitations
- A single physical instance means `source` and `warehouse` share CPU/memory resources in local dev. This is acceptable for local development and teaching purposes; true physical isolation occurs in cloud deployment (V9).
