# Stateful Booking Engine V5 (n8n 2.x + PostgreSQL + HubSpot + Telegram/Webhook)

Production-oriented dual-channel booking workflow built for **n8n 2.x** (Community Edition safe — zero `$env` / `$vars` dependencies). Designed to eliminate double bookings at the database layer, preserve multi-step conversation state on slot conflicts, handle double-tap retries cleanly, and keep CRM sync resilient even when third-party APIs fail.

---

## Architecture Highlights

- **Atomic Slot Locking (`PostgreSQL btree_gist`):** Uses `EXCLUDE USING gist (resource_id WITH =, slot WITH &&) WHERE (status <> 'cancelled')` so concurrent bookings are caught atomically in Postgres rather than via race-prone "check-then-insert" queries.
- **Dual-Channel Intake (`Telegram + Authenticated Webhook`):** Both channels normalize into one deterministic payload (`session_key`, `idempotency_key`, `resource_id`, `service_type`, ISO-8601 UTC slot) and share the exact same Postgres state and locking engine.
- **Self-Conflict / Double-Tap Guard:** On `23P01` (exclusion) or `23505` (idempotency) conflicts, checks whether the existing active booking belongs to the same user/key and returns an idempotent `200` confirmation instead of falsely reporting the slot as taken.
- **Live Conflict Recovery Without Dropping State:** On genuine slot conflicts, queries the next 3 open slots across 14 days (respecting configurable UTC working hours) and returns either `HTTP 409 Conflict` with live `alternatives[]` JSON (Webhook) or native Telegram inline buttons (while clearing stale buttons via `editMessageText`).
- **Soft `/cancel` Without `DELETE`:** Marks `status = 'cancelled'` and sets `cancelled_at = NOW()`. The partial exclusion constraint frees the time slot immediately while keeping full audit history intact.
- **Resilient HubSpot Contact + Deal Sync:** Upserts the HubSpot Contact by email and creates an associated Deal (`associatedVids`). If HubSpot fails, the workflow records `crm_sync_status = 'failed'` + `crm_last_error` in Postgres, alerts the admin on Telegram, and **still confirms the customer's locked slot**.
- **Built-In Error Safety Net & SQL Hygiene:** 100% parameterized SQL (`$1..$10` via `queryReplacement`, zero string interpolation) plus an in-workflow `Error Trigger` -> admin alert branch.

```mermaid
flowchart LR
  IN["Telegram Trigger / Authenticated Webhook"] --> CFG["Workflow Config"] --> NORM["Normalize Input"] --> UPS["Upsert Session State (Postgres)"]
  UPS -->|/cancel| CAN["Soft-Cancel Booking -> 200 / Telegram"]
  UPS -->|Invalid| VAL["400 JSON / Telegram Prompt"]
  UPS -->|Valid| LOCK["Attempt Slot Lock (btree_gist)"]
  LOCK -->|Locked| HS["HubSpot Contact + Linked Deal"] --> SYNC["Mark Synced -> 200 / Telegram"]
  HS -.error.-> FAIL["Mark CRM Failed + Alert Admin -> Still Confirm User"]
  LOCK -.23P01 / 23505.-> SELF{"Same User / Key?"}
  SELF -->|Yes| IDEMP["Idempotent 200 / Telegram"]
  SELF -->|No| ALT["Query 3 Open Slots (14d) -> 409 JSON / Inline Buttons"]
  LOCK -.other error.-> ERR["Alert Admin -> 500 / Temp Error"]
```

---

## Files Included

| File | Description |
|---|---|
| `schema.sql` | PostgreSQL 14+ DDL (`btree_gist`, `booking_sessions`, `bookings`, exclusion constraint, partial active idempotency index). |
| `workflow-stateful-booking-v5.json` | Sanitized, importable n8n 2.x workflow JSON (47 operational nodes + 8 canvas guide sticky notes, zero hardcoded secrets). |

---

## Quick Setup (4 Steps)

1. **Initialize PostgreSQL:** Run `schema.sql` once against your PostgreSQL 14+ database (local, Docker, Neon, or Supabase).
2. **Import Workflow:** In n8n, go to **Workflows -> Import from File** and select `workflow-stateful-booking-v5.json`.
3. **Wire 4 Credentials:**
   - **Postgres:** attach to the 7 Postgres nodes.
   - **Telegram API (`@BotFather`):** attach to `Telegram Trigger` + Telegram action/alert nodes.
   - **HubSpot App Token (Private App):** attach to `Upsert CRM Contact` and `Create CRM Deal` (scopes: `crm.objects.contacts.read/write`, `crm.objects.deals.read/write`).
   - **Header Auth:** attach to `Webhook Trigger` (`POST /webhook/booking-intake`).
4. **Configure `Workflow Config` & Admin Alerts:** Replace `REPLACE_WITH_ADMIN_CHAT_ID` in `Workflow Config` and `Alert Admin on Unhandled Error` with your Telegram Admin Chat ID, adjust UTC working hours/slot duration as needed, and activate the workflow.

---

## Sample Webhook Calls

### 1. Book a Slot (`200 Confirmed` or `409 Conflict` with Live Alternatives)
```bash
curl -X POST "https://your-n8n-host/webhook/booking-intake" \
  -H "Content-Type: application/json" \
  -H "x-api-key: YOUR_SECRET_TOKEN" \
  -H "Idempotency-Key: req-2026-12-04-001" \
  -d '{
    "customer_name": "Jane Doe",
    "customer_email": "jane@example.com",
    "resource_id": "room-a",
    "service_type": "consultation",
    "requested_start": "2026-12-04T10:00:00Z",
    "requested_end": "2026-12-04T11:00:00Z"
  }'
```

### 2. Soft-Cancel Active Booking (`200 Cancelled`)
```bash
curl -X POST "https://your-n8n-host/webhook/booking-intake" \
  -H "Content-Type: application/json" \
  -H "x-api-key: YOUR_SECRET_TOKEN" \
  -d '{
    "action": "cancel",
    "customer_email": "jane@example.com"
  }'
```

---

## Verification Notes
- Static audit verified against 33 production workflow rules, n8n node schema validation, parameterized SQL checks, and canvas geometry checks (`0` overlaps, `0` schema errors).
- Exported as a credential-free reference template; live end-to-end execution requires wiring your own Postgres, Telegram, and HubSpot credentials.
