-- One PostgreSQL database, one schema per layer. Safe to re-run.

CREATE SCHEMA IF NOT EXISTS source;     -- simulated operational (OLTP) system
CREATE SCHEMA IF NOT EXISTS raw;        -- landing layer
CREATE SCHEMA IF NOT EXISTS staging;    -- cleaned data (V3)
CREATE SCHEMA IF NOT EXISTS warehouse;  -- star schema (V3-V4)
