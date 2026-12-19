# ADR-001: Micro-batch instead of streaming for GPS events

**Status:** Accepted · 2026-10-19 · Relates to FR-4, NFR-2, NFR-6

## Context

Drivers send about one GPS ping every 10 seconds, or roughly 290,000 events per day at baseline and 1.8 million in the V7 stress test. The events feed driver speed (KPI-9) and zone metrics. Aggregates must be ready within about 15 minutes of a window closing.

## Decision

Load GPS events as files every 5–15 minutes and aggregate them with PySpark. Do not run Kafka.

## Alternatives

| Option | Why not |
|---|---|
| Kafka with Structured Streaming | Delivers latency of seconds that no stakeholder needs, at the cost of running a broker, managing offsets and exceeding free tiers |
| Daily batch | Cannot show zone overload during the day (BQ-OPS-3) |

## Consequences

- Each file covers a fixed window, so it can be replayed and tested on its own.
- Data is at best 5–15 minutes old; alerts within seconds are not possible.
- Events can arrive after their window was processed. How to handle them is open (OQ-4).
- Moving to streaming later means replacing the file trigger. Transformation logic should therefore not depend on files.

## Revisit when

- A requirement needs GPS alerts in under a minute.
- Processing takes longer than the batch window for 3 consecutive runs.
- Late events regularly force closed windows to be reprocessed.
- The GPS source starts pushing events through a broker.
