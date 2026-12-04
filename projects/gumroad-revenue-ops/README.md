# Order & Refund Tracking with VIP Alerts (Gumroad → Airtable)

**Status: architecture sample — not production-tested.**

This 28-node workflow shows the design: real-time Gumroad Ping plus an hourly reconciliation run,
upsert by `sale_id`, separate Sales and Customers tables, lifecycle alerts, and a daily recap
with a rules-based fallback when the AI call fails.

## What was tested (Dec 2026, simulated data + one live Airtable call)
- Works: normalizing Gumroad Ping/API payloads, VIP segmenting for a single buyer, daily recap with AI fallback.
- Known issues to fix before production use:
  1. After the Airtable upsert, the next node reads `email` but Airtable returns it under `fields.email`, so the customer lookup comes back empty and later steps don't run.
  2. The lifecycle router reads `event_type` from the Customers upsert output, where it doesn't exist, so no emails are sent.
  3. Hourly reconciliation with more than one sale merges buyers into one result (the LTV step uses only the first item).
  4. Reconciliation has no "already emailed" flag, so buyers could get repeat emails each hour.
  5. The webhook has no authentication, and invalid payloads are dropped silently instead of raising an error.

Use it as a reference design, not as a drop-in workflow.
