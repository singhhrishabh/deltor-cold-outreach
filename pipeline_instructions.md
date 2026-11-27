# Cold Email Outreach — 3-Week Pipeline Instructions (300 Leads + 2 Follow-Ups)

> **Single source of truth for every scheduled run.**
> Each scheduled run starts in a fresh conversation. Read this file first, then run `ruby scripts/state_manager.rb today` to get today's exact action.

---

## 📂 Workspace & CRM

```
/Users/singhrishhhhh/.gemini/antigravity/scratch/cold-email-outreach/
├── .env                              # SMTP/IMAP credentials (5 Zoho mailboxes)
├── crm/
│   ├── schema.sql                    # SQLite CRM schema
│   ├── outreach_crm.db               # Local CRM database (all companies, leads, deals, touchpoints)
│   ├── index.html                    # Interactive CRM Dashboard UI
│   ├── data.js                       # Auto-generated CRM snapshot for UI
│   └── server.rb                     # Local CRM web server (http://127.0.0.1:8787)
├── outreach/
│   ├── pipeline.log                  # Append-only live log
│   ├── leads_batch_*.json            # Raw verified batch JSON files
│   ├── crm_import.csv                # Deltor CRM import CSV
│   └── campaign_results.csv          # Full results CSV (auto-exported by crm_cli.rb)
├── scripts/
│   ├── dns_check.rb                  # PF-1: SPF/DKIM/DMARC check (native nslookup)
│   ├── crm_cli.rb                    # Local CRM CLI (SQLite + CSV + UI export)
│   ├── email_ops.rb                  # Native Ruby Net::SMTP send/reply + Net::IMAP check
│   └── state_manager.rb              # 3-Week Strategy state machine
└── pipeline_instructions.md          # THIS FILE
```

---

## 🎯 Campaign Configuration

| Setting | Value |
|---------|-------|
| **Strategy Duration** | **3 Weeks** (Mon–Sat active, Sunday OFF) |
| **Total Target Leads** | **300 new leads** (150 in Week 1 + 150 in Week 2) |
| **Follow-Ups per Lead** | **2 follow-ups** (same thread, same mailbox) |
| **Daily Send Cap** | **50 emails/day** combined (10 per mailbox) |
| **Niches** | Small-to-mid-scale **Real Estate** & **Law Firms** |
| **Regions & Timezones** | MENA (`Asia/Dubai`), UK (`Europe/London`), US East (`America/New_York`), US West (`America/Los_Angeles`) |
| **Mailboxes** | 5 × `@deltoraihq.com` (Zoho Mail, ~1 month old → 30/day safe warmup limit, using 10/day) |
| **Email Style** | Alex Hormozi — short (60–90 words), punchy, signal-based opening, workflow-tailored AI WOW offer, single CTA |
| **Approval / Test Gmail** | `rishsingh286@gmail.com` |
| **External CRM (optional mirror)** | `https://deltor-crm.pages.dev` (via `outreach/crm_import.csv`) |

---

## 📅 3-Week Strategy Schedule

| Week | Mon | Tue | Wed | Thu | Fri | Sat | Sun |
|------|-----|-----|-----|-----|-----|-----|-----|
| **Week 1** | Batch 1: 50 new leads → Email #1 | Batch 2: 50 new leads → Email #1 | Batch 3: 50 new leads → Email #1 | **FU1** → Batch 1 (same week) | **FU1** → Batch 2 (same week) | **FU1** → Batch 3 (same week) | OFF |
| **Week 2** | Batch 4: 50 new leads → Email #1 | Batch 5: 50 new leads → Email #1 | Batch 6: 50 new leads → Email #1 (**300 total**) | **FU1** → Batch 4 (same week) | **FU1** → Batch 5 (same week) | **FU1** → Batch 6 (same week) | OFF |
| **Week 3** | **FU2** → Batch 1 (W1 Mon) | **FU2** → Batch 2 (W1 Tue) | **FU2** → Batch 3 (W1 Wed) | **FU2** → Batch 4 (W2 Mon) | **FU2** → Batch 5 (W2 Tue) | **FU2** → Batch 6 (W2 Wed) | OFF |

> Run `ruby scripts/state_manager.rb today` at the start of every session to get today's exact task (`NEW_LEADS`, `FOLLOW_UP_1`, `FOLLOW_UP_2`, `OFF`, or `CAMPAIGN_COMPLETE`).

---

## 🛡️ PRE-FLIGHT

1. **DNS Check (`PF-1`)**:
   ```bash
   ruby scripts/dns_check.rb deltoraihq.com
   ```
   If SPF, DKIM, or DMARC fails → **HARD STOP**.
2. **CRM Init**:
   ```bash
   ruby scripts/crm_cli.rb init
   ```

---

## PHASE 1 — Lead Generation + Workflow Analysis (Week 1 & Week 2 Mon–Wed)

1. **Research (2 Parallel Agents)**:
   - **Agent A (Company Finder)**: Find 50 small-to-mid-scale Real Estate & Law Firm companies across MENA, UK, US East, US West. Include `workflow_pain_point` and `recommended_ai_solution` tailored to their firm (e.g., Speed-to-Lead AI, AI Intake Qualifier, Legal Document Analyzer, Contract Review AI).
   - **Agent B (Contact Finder)**: Find decision-maker (CEO / Founder / Managing Partner / Head of Operations), verified email, title, LinkedIn, city, and timezone.
2. **Detect Intent Signals & Rank**:
   - Signals: Funding, Hiring (5+ roles), Expanding, Leadership change (past 90 days), Competitor/Tech switch.
   - `HOT` (3+ signals) → MB1 & MB2 | `WARM` (1–2 signals) → MB3 & MB4 | `COLD` (0 signals) → MB5.
3. **Import into Local CRM**:
   Save batch JSON (e.g. `outreach/leads_batch_1.json`) and run:
   ```bash
   ruby scripts/crm_cli.rb import-leads outreach/leads_batch_1.json --batch 1
   ```
   This deduplicates emails, creates Companies + Leads, auto-creates Deals for HOT leads, and updates `outreach/crm_import.csv`, `outreach/campaign_results.csv`, and `crm/data.js`.

---

## PHASE 2 — Email Creation & Sending

### Alex Hormozi Email Rules (Email #1)
- **Length**: **55–80 words max** (short, punchy, simple). Peer-to-peer, no fluff, no emoji.
- **Per-Lead Customization (NON-NEGOTIABLE)**: Every lead gets a **unique angle, workflow problem statement, and tailored AI WOW offer** matched to their firm's workflow (e.g. Speed-to-Lead AI, Dead-Lead Reactivator, Legal Document Analyzer, or 24/7 AI Intake Qualifier) — never send identical copy/offers to everyone.
- **Bold Highlights**: Use `**bold**` on 2–4 key numbers/phrases (`email_ops.rb` renders clean `<strong>` HTML + plain text).
- **Subject**: ≤ 7 words (curiosity or pain).
- **Opening**: Reference their specific signal or call ("Congrats on..." / "I called earlier but missed you...").
- **WOW Offer (custom to their workflow)**:
  - *Real Estate*: "Cut lead response time under 60 seconds in 14 days — or we work for free."
  - *Law Firms*: "Review 100 contracts in the time it takes to read 5 — 30-day pilot, no commitment."
  - *General AI Workflow*: "Automate your highest-ROI bottleneck in 14 days — measurable ROI or you don't pay."
- **Single CTA**: e.g., "Open to a 15-min call this week?"
- **Signature (automatically appended by `email_ops.rb`)**:
  ```
  Rishabh Singh
  Presales Specialist - Deltor AI
  +971 567765297
  www.deltorai.com
  ```

### Timezone-Aware Dispatch & Jitter
- Send in order of recipient morning (`9:00–11:00 AM` local): MENA first, then UK (`Europe/London`), US East (`America/New_York`), US West (`America/Los_Angeles`).

### Step 9 · Gmail Approval & Feedback Gate (`rishsingh286@gmail.com`)
Before sending **any** new campaign/template batch live:
1. Check current approval state:
   ```bash
   ruby scripts/email_ops.rb check-approval --mb 1
   ```
2. **`NO_SAMPLE_SENT`**:
   - Draft the Real Estate & Law Firm sample emails using `templates/real_estate_email1.txt` and `templates/law_firm_email1.txt` (short, concise, Alex Hormozi style: Problem Statement + Competitive Analysis edge + Tailored AI WOW Offer + Single CTA).
   - Send the sample to `rishsingh286@gmail.com` via:
     ```bash
     ruby scripts/email_ops.rb send-sample --mb 1 --subject "Approval Sample — RE & Law Firm Cold Outreach" --body-file /tmp/sample.txt
     ```
   - **WAIT** — do not send live emails until Rishabh replies.
3. **`PENDING`**:
   - Automatically poll Gmail in the background (no user chat reply needed!) using:
     ```bash
     ruby scripts/email_ops.rb watch-approval --mb 1 --interval 30 --timeout 1800
     ```
     This returns as soon as `APPROVED` or `FEEDBACK_RECEIVED` arrives in `rishsingh286@gmail.com`. Do not send live emails until `APPROVED`.
4. **`FEEDBACK_RECEIVED`**:
   - Read the exact `feedback` returned by `check-approval`.
   - Rewrite `templates/real_estate_email1.txt`, `templates/law_firm_email1.txt` (and follow-ups if requested) applying every point of feedback (shorter/more concise, sharper problem statement, stronger competitive analysis, better tailored AI offer).
   - Send the revised sample with `send-sample` and wait for `"yes"`.
5. **`APPROVED`**:
   - Rishabh replied `"yes"` / `"go"` / `"approved"`. Proceed immediately to live sending!
- Staggered 5 mailboxes: MB1 `@0s`, MB2 `@12s`, MB3 `@24s`, MB4 `@36s`, MB5 `@48s`, with **55–75s random jitter** between sends on each mailbox.
- Send command:
  ```bash
  ruby scripts/email_ops.rb send --mb 1 --to "lead@company.com" --subject "..." --body-file /tmp/body.txt
  ```
  (`email_ops.rb` automatically logs to `pipeline.log` and records the `Message-ID` into `outreach_crm.db` + `campaign_results.csv`!)

### Bounce Kill Switch
- Monitor bounces via `ruby scripts/crm_cli.rb stats`.
- `< 2%`: Normal | `2–3%`: Slow jitter to 90–120s | `> 3%`: **HARD STOP all 5 mailboxes** and alert user.

---

## PHASE 2B — Follow-Up #1 (Same Week Thu–Sat) & Follow-Up #2 (Week 3 Mon–Sat)

1. **Check for replies first**:
   ```bash
   ruby scripts/email_ops.rb check-replies --sync-crm
   ```
2. **Fetch pending leads for the batch** (excludes Replied / Bounced / Unsubscribed):
   ```bash
   ruby scripts/crm_cli.rb due-followups --fu 1 --batch 1
   ```
3. **Send strictly in the SAME THREAD from the SAME MAILBOX**:
   ```bash
   ruby scripts/email_ops.rb reply \
     --mb 1 \
     --to "lead@company.com" \
     --subject "Re: Original Subject" \
     --body-file /tmp/fu_body.txt \
     --in-reply-to "<email_1_message_id>" \
     --references "<email_1_message_id>" \
     --quote-file /tmp/original_body.txt \
     --touchpoint fu1
   ```
   *(For Follow-up #2 in Week 3, pass `--touchpoint fu2`, `--in-reply-to "<fu1_message_id>"`, and `--references "<email_1_message_id> <fu1_message_id>"`.)*
4. **Mark batch done in state manager**:
   ```bash
   ruby scripts/state_manager.rb mark-done <batch_1..6> <email1|fu1|fu2>
   ```

---

## PHASE 3 — Reporting

Run:
```bash
ruby scripts/crm_cli.rb stats
```
And print the campaign summary + last 5 lines of `outreach/pipeline.log` in chat.
