-- Run once per PostgreSQL database (PostgreSQL 14+)
-- Provides GiST operator classes for scalar columns (=) combined with range overlap (&&)
CREATE EXTENSION IF NOT EXISTS btree_gist;

-- 1. Unified Session State (Telegram + Authenticated Webhook)
CREATE TABLE IF NOT EXISTS booking_sessions (
  session_key TEXT PRIMARY KEY,
  channel TEXT NOT NULL CHECK (channel IN ('telegram', 'webhook')),
  telegram_chat_id BIGINT,
  step TEXT NOT NULL DEFAULT 'intake'
    CHECK (step IN ('intake', 'awaiting_alternative_slot', 'confirmed')),
  customer_name TEXT,
  customer_email TEXT
    CHECK (customer_email IS NULL OR customer_email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  service_type TEXT NOT NULL DEFAULT 'consultation',
  resource_id TEXT NOT NULL DEFAULT 'default',
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- 2. Bookings (Atomic Exclusion Lock + Active Idempotency + Soft-Cancel + CRM Tracking)
CREATE TABLE IF NOT EXISTS bookings (
  id BIGSERIAL PRIMARY KEY,
  session_key TEXT NOT NULL,
  channel TEXT NOT NULL CHECK (channel IN ('telegram', 'webhook')),
  telegram_chat_id BIGINT,
  idempotency_key TEXT,
  customer_name TEXT NOT NULL CHECK (length(trim(customer_name)) > 0),
  customer_email TEXT NOT NULL CHECK (customer_email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  service_type TEXT NOT NULL DEFAULT 'consultation',
  resource_id TEXT NOT NULL DEFAULT 'default',
  slot TSTZRANGE NOT NULL,
  status TEXT NOT NULL DEFAULT 'confirmed'
    CHECK (status IN ('confirmed', 'cancelled')),
  cancelled_at TIMESTAMPTZ,
  crm_contact_id TEXT,
  crm_deal_id TEXT,
  crm_sync_status TEXT NOT NULL DEFAULT 'pending'
    CHECK (crm_sync_status IN ('pending', 'synced', 'failed')),
  crm_synced_at TIMESTAMPTZ,
  crm_last_error TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  -- Guard against empty, unbounded, inverted, non half-open, or out-of-range durations (15m..8h)
  CONSTRAINT bookings_slot_valid CHECK (
    NOT isempty(slot)
    AND NOT lower_inf(slot)
    AND NOT upper_inf(slot)
    AND lower_inc(slot)
    AND NOT upper_inc(slot)
    AND (upper(slot) - lower(slot)) BETWEEN INTERVAL '15 minutes' AND INTERVAL '8 hours'
  ),

  -- Atomic database-level anti-double-booking lock.
  -- Partial WHERE (status <> 'cancelled') is immutable (no NOW()), so soft-cancelled rows
  -- preserve full audit history while freeing the slot immediately.
  -- Note: PostgreSQL automatically creates the backing partial GiST index for this constraint.
  CONSTRAINT no_overlapping_active_bookings
  EXCLUDE USING gist (
    resource_id WITH =,
    slot WITH &&
  )
  WHERE (status <> 'cancelled')
);

-- Active-only idempotency index so cancelled bookings do not block legitimate re-booking
CREATE UNIQUE INDEX IF NOT EXISTS uq_bookings_idempotency_active
  ON bookings (idempotency_key)
  WHERE idempotency_key IS NOT NULL AND status <> 'cancelled';

CREATE INDEX IF NOT EXISTS idx_bookings_session_active
  ON bookings (session_key, created_at DESC)
  WHERE status = 'confirmed';

CREATE INDEX IF NOT EXISTS idx_bookings_email
  ON bookings (customer_email);

CREATE INDEX IF NOT EXISTS idx_bookings_crm_retry
  ON bookings (crm_sync_status)
  WHERE crm_sync_status <> 'synced';
