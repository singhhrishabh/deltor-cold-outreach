-- Deltor Outreach CRM — SQLite Schema (3-Week, 300-Lead, 2-Follow-Up Pipeline)

PRAGMA foreign_keys = ON;

CREATE TABLE IF NOT EXISTS campaigns (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT NOT NULL,
    target_leads INTEGER NOT NULL DEFAULT 300,
    followups_per_lead INTEGER NOT NULL DEFAULT 2,
    status TEXT NOT NULL DEFAULT 'Active', -- Active | Paused | Completed
    start_date TEXT,
    created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
);

CREATE TABLE IF NOT EXISTS batches (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    campaign_id INTEGER NOT NULL REFERENCES campaigns(id) ON DELETE CASCADE,
    batch_number INTEGER NOT NULL UNIQUE, -- 1..6 (W1: 1-3, W2: 4-6)
    week_number INTEGER NOT NULL,         -- 1 or 2 (creation week)
    batch_date TEXT NOT NULL,
    day_name TEXT NOT NULL,
    leads_count INTEGER NOT NULL DEFAULT 0,
    email1_sent INTEGER NOT NULL DEFAULT 0,
    fu1_sent INTEGER NOT NULL DEFAULT 0,
    fu1_sent_at TEXT,
    fu2_sent INTEGER NOT NULL DEFAULT 0,
    fu2_sent_at TEXT,
    created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
);

CREATE TABLE IF NOT EXISTS companies (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT NOT NULL,
    domain TEXT NOT NULL UNIQUE,
    website TEXT,
    linkedin TEXT,
    niche TEXT NOT NULL DEFAULT 'real_estate', -- real_estate | law_firm
    region TEXT NOT NULL DEFAULT 'MENA',       -- MENA | UK | US_EAST | US_WEST
    timezone TEXT NOT NULL DEFAULT 'Asia/Dubai',
    headcount TEXT,
    arr_estimate TEXT,
    signals_json TEXT NOT NULL DEFAULT '[]',
    signal_count INTEGER NOT NULL DEFAULT 0,
    signal_tier TEXT NOT NULL DEFAULT 'COLD',  -- HOT | WARM | COLD
    workflow_pain_point TEXT,
    recommended_ai_solution TEXT,
    created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
);

CREATE TABLE IF NOT EXISTS leads (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    campaign_id INTEGER NOT NULL REFERENCES campaigns(id) ON DELETE CASCADE,
    company_id INTEGER NOT NULL REFERENCES companies(id) ON DELETE CASCADE,
    batch_number INTEGER NOT NULL,
    rank INTEGER NOT NULL DEFAULT 0,
    first_name TEXT NOT NULL,
    last_name TEXT NOT NULL DEFAULT '',
    full_name TEXT NOT NULL,
    title TEXT,
    email TEXT NOT NULL UNIQUE,
    email_verified INTEGER NOT NULL DEFAULT 0,
    linkedin TEXT,
    region TEXT NOT NULL DEFAULT 'MENA',
    timezone TEXT NOT NULL DEFAULT 'Asia/Dubai',
    mailbox_assigned INTEGER NOT NULL DEFAULT 1, -- 1..5
    from_email TEXT,
    status TEXT NOT NULL DEFAULT 'New',          -- New | Emailed | Follow-up 1 | Follow-up 2 | Replied | Bounced | Unsubscribed | Closed
    next_action TEXT NOT NULL DEFAULT 'Send Email #1',
    email_1_subject TEXT,
    email_1_body TEXT,
    email_1_message_id TEXT,
    email_1_sent_at TEXT,
    fu1_message_id TEXT,
    fu1_sent_at TEXT,
    fu2_message_id TEXT,
    fu2_sent_at TEXT,
    reply_received INTEGER NOT NULL DEFAULT 0,
    reply_date TEXT,
    notes TEXT DEFAULT '',
    created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
    updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
);

CREATE TABLE IF NOT EXISTS deals (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    campaign_id INTEGER NOT NULL REFERENCES campaigns(id) ON DELETE CASCADE,
    lead_id INTEGER NOT NULL REFERENCES leads(id) ON DELETE CASCADE,
    company_id INTEGER NOT NULL REFERENCES companies(id) ON DELETE CASCADE,
    deal_name TEXT NOT NULL,
    stage TEXT NOT NULL DEFAULT 'Prospecting', -- Prospecting | Contacted | Replied | Discovery Call | Proposal | Won | Lost
    value_usd INTEGER NOT NULL DEFAULT 3000,
    owner TEXT NOT NULL DEFAULT 'Rishabh Singh',
    notes TEXT DEFAULT '',
    created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
    updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
);

CREATE TABLE IF NOT EXISTS touchpoints (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    campaign_id INTEGER NOT NULL REFERENCES campaigns(id) ON DELETE CASCADE,
    lead_id INTEGER NOT NULL REFERENCES leads(id) ON DELETE CASCADE,
    touchpoint_type TEXT NOT NULL, -- email1 | fu1 | fu2 | reply | bounce | note
    mailbox_num INTEGER,
    from_email TEXT,
    to_email TEXT,
    subject TEXT,
    message_id TEXT,
    in_reply_to TEXT,
    references_header TEXT,
    status TEXT NOT NULL DEFAULT 'sent',
    error_message TEXT,
    created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
);

CREATE TABLE IF NOT EXISTS approval_gates (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    campaign_id INTEGER NOT NULL REFERENCES campaigns(id) ON DELETE CASCADE,
    batch_number INTEGER NOT NULL DEFAULT 0,
    sample_from_email TEXT NOT NULL,
    sample_to_email TEXT NOT NULL,
    sample_message_id TEXT,
    sample_subject TEXT NOT NULL,
    sample_body TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'PENDING', -- PENDING | APPROVED | FEEDBACK_RECEIVED
    reply_body TEXT DEFAULT '',
    reply_message_id TEXT DEFAULT '',
    reply_received_at TEXT DEFAULT '',
    created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
    updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
);

CREATE INDEX IF NOT EXISTS idx_leads_status ON leads(status);
CREATE INDEX IF NOT EXISTS idx_leads_batch ON leads(batch_number);
CREATE INDEX IF NOT EXISTS idx_leads_mailbox ON leads(mailbox_assigned);
CREATE INDEX IF NOT EXISTS idx_touchpoints_lead ON touchpoints(lead_id);
CREATE INDEX IF NOT EXISTS idx_deals_stage ON deals(stage);
CREATE INDEX IF NOT EXISTS idx_approval_status ON approval_gates(status);
