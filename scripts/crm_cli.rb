#!/usr/bin/env ruby
# frozen_string_literal: true

# Deltor Outreach CRM CLI — Native macOS Ruby + SQLite3 (zero external gems)
# Manages Campaigns, Companies, Leads, Deals, Touchpoints, CSV Exports, and UI Data.

require "json"
require "csv"
require "open3"
require "optparse"
require "time"
require "fileutils"

ROOT_DIR = File.expand_path("..", __dir__)
CRM_DIR = File.join(ROOT_DIR, "crm")
OUTREACH_DIR = File.join(ROOT_DIR, "outreach")
DB_PATH = File.join(CRM_DIR, "outreach_crm.db")
SCHEMA_PATH = File.join(CRM_DIR, "schema.sql")
DATA_JS_PATH = File.join(CRM_DIR, "data.js")
RESULTS_CSV_PATH = File.join(OUTREACH_DIR, "campaign_results.csv")
IMPORT_CSV_PATH = File.join(OUTREACH_DIR, "crm_import.csv")

MAILBOX_EMAILS = {
  1 => "rishabh@deltoraihq.com",
  2 => "rishabh.singh@deltoraihq.com",
  3 => "s.rishabh@deltoraihq.com",
  4 => "singh@deltoraihq.com",
  5 => "rishabh.s@deltoraihq.com"
}.freeze

def now_utc
  Time.now.utc.strftime("%Y-%m-%dT%H:%M:%SZ")
end

def sql_str(val)
  return "NULL" if val.nil?
  "'#{val.to_s.gsub("'", "''")}'"
end

def run_sql(sql, json_mode: false)
  cmd = ["sqlite3"]
  cmd << "-json" if json_mode
  cmd << DB_PATH
  stdout, stderr, status = Open3.capture3(*cmd, stdin_data: sql)
  unless status.success?
    abort("SQLite error: #{stderr}\nSQL: #{sql}")
  end
  return [] if json_mode && stdout.strip.empty?
  json_mode ? JSON.parse(stdout) : stdout
end

def ensure_db!
  FileUtils.mkdir_p(CRM_DIR)
  FileUtils.mkdir_p(OUTREACH_DIR)
  schema = File.read(SCHEMA_PATH)
  run_sql(schema)
  campaigns = run_sql("SELECT id FROM campaigns LIMIT 1;", json_mode: true)
  if campaigns.empty?
    run_sql(<<~SQL)
      INSERT INTO campaigns (name, target_leads, followups_per_lead, status, start_date)
      VALUES ('3-Week RE & Law Firms Outreach', 300, 2, 'Active', '#{Time.now.utc.strftime("%Y-%m-%d")}');
    SQL
  end
end

def active_campaign_id
  rows = run_sql("SELECT id FROM campaigns WHERE status='Active' ORDER BY id DESC LIMIT 1;", json_mode: true)
  rows = run_sql("SELECT id FROM campaigns ORDER BY id DESC LIMIT 1;", json_mode: true) if rows.empty?
  rows.first["id"].to_i
end

def clean_domain(website)
  return "" if website.nil? || website.strip.empty?
  website.strip.sub(%r{\Ahttps?://}i, "").sub(/\Awww\./i, "").split("/").first.downcase
end

def split_name(full_name)
  parts = full_name.to_s.strip.split(/\s+/, 2)
  [parts[0] || "", parts[1] || ""]
end

def export_all!
  ensure_db!
  FileUtils.mkdir_p(OUTREACH_DIR)

  # 1. Export campaign_results.csv
  leads = run_sql(<<~SQL, json_mode: true)
    SELECT l.*, c.name AS company_name, c.domain, c.website, c.niche,
           c.signals_json, c.signal_count, c.signal_tier,
           c.workflow_pain_point, c.recommended_ai_solution
    FROM leads l
    JOIN companies c ON c.id = l.company_id
    ORDER BY l.batch_number ASC, l.rank ASC, l.id ASC;
  SQL

  CSV.open(RESULTS_CSV_PATH, "w") do |csv|
    csv << %w[
      id batch_number rank signal_tier signal_count signals niche company website
      contact_name title email linkedin region timezone mailbox_assigned from_email
      email_1_subject email_1_sent_at email_1_message_id
      followup_1_sent_at followup_1_message_id followup_2_sent_at followup_2_message_id
      reply_received reply_date status next_action workflow_pain_point recommended_ai_solution
    ]
    leads.each do |l|
      signals = begin
        JSON.parse(l["signals_json"] || "[]").join(";")
      rescue
        ""
      end
      csv << [
        l["id"], l["batch_number"], l["rank"], l["signal_tier"], l["signal_count"], signals,
        l["niche"], l["company_name"], l["website"] || l["domain"],
        l["full_name"], l["title"], l["email"], l["linkedin"], l["region"], l["timezone"],
        l["mailbox_assigned"], l["from_email"],
        l["email_1_subject"], l["email_1_sent_at"], l["email_1_message_id"],
        l["fu1_sent_at"], l["fu1_message_id"], l["fu2_sent_at"], l["fu2_message_id"],
        l["reply_received"], l["reply_date"], l["status"], l["next_action"],
        l["workflow_pain_point"], l["recommended_ai_solution"]
      ]
    end
  end

  # 2. Export Deltor CRM compatible crm_import.csv
  CSV.open(IMPORT_CSV_PATH, "w") do |csv|
    csv << %w[first_name last_name email company_name domain]
    leads.each do |l|
      csv << [l["first_name"], l["last_name"], l["email"], l["company_name"], l["domain"]]
    end
  end

  # 3. Export CRM dashboard data.js (for standalone viewing + instant load)
  campaigns = run_sql("SELECT * FROM campaigns ORDER BY id DESC;", json_mode: true)
  batches = run_sql("SELECT * FROM batches ORDER BY batch_number ASC;", json_mode: true)
  companies = run_sql("SELECT * FROM companies ORDER BY signal_count DESC, id ASC;", json_mode: true)
  deals = run_sql(<<~SQL, json_mode: true)
    SELECT d.*, c.name AS company_name, c.niche, c.region, c.signal_tier,
           l.full_name AS contact_name, l.email AS contact_email, l.status AS lead_status
    FROM deals d
    JOIN companies c ON c.id = d.company_id
    JOIN leads l ON l.id = d.lead_id
    ORDER BY d.id DESC;
  SQL
  touchpoints = run_sql(<<~SQL, json_mode: true)
    SELECT t.*, l.full_name AS contact_name, c.name AS company_name
    FROM touchpoints t
    JOIN leads l ON l.id = t.lead_id
    JOIN companies c ON c.id = l.company_id
    ORDER BY t.id DESC
    LIMIT 500;
  SQL

  payload = {
    generated_at: now_utc,
    campaigns: campaigns,
    batches: batches,
    companies: companies,
    leads: leads,
    deals: deals,
    touchpoints: touchpoints
  }

  File.write(DATA_JS_PATH, "window.CRM_DATA = #{JSON.pretty_generate(payload)};\n")
  payload
end

def compute_bounce_stats(cid)
  row = run_sql(<<~SQL, json_mode: true).first
    SELECT
      SUM(CASE WHEN email_1_sent_at IS NOT NULL THEN 1 ELSE 0 END) +
      SUM(CASE WHEN fu1_sent_at IS NOT NULL THEN 1 ELSE 0 END) +
      SUM(CASE WHEN fu2_sent_at IS NOT NULL THEN 1 ELSE 0 END) AS total_sent,
      SUM(CASE WHEN status = 'Bounced' THEN 1 ELSE 0 END) AS total_bounced
    FROM leads
    WHERE campaign_id = #{cid};
  SQL
  sent = row["total_sent"].to_i
  bounced = row["total_bounced"].to_i
  rate = sent > 0 ? ((bounced.to_f / sent) * 100.0).round(2) : 0.0
  { total_sent: sent, total_bounced: bounced, bounce_rate_pct: rate }
end

def cmd_init
  ensure_db!
  data = export_all!
  puts JSON.pretty_generate({
    status: "initialized",
    db_path: DB_PATH,
    campaign: data[:campaigns].first,
    leads_count: data[:leads].size
  })
end

def cmd_import_leads(args)
  ensure_db!
  file_path = args.shift or abort("Usage: crm_cli.rb import-leads <leads.json> [--batch N]")
  batch_override = nil
  OptionParser.new do |o|
    o.on("--batch N", Integer) { |v| batch_override = v }
  end.parse!(args)

  raw = JSON.parse(File.read(file_path))
  cid = active_campaign_id

  unless batch_override
    max_b = run_sql("SELECT COALESCE(MAX(batch_number), 0) AS m FROM batches WHERE campaign_id=#{cid};", json_mode: true).first["m"].to_i
    batch_override = [max_b + 1, 6].min
  end
  week_num = batch_override <= 3 ? 1 : 2
  today_str = Time.now.utc.strftime("%Y-%m-%d")
  day_name = Time.now.utc.strftime("%a")

  inserted_leads = 0
  skipped_dupes = 0
  created_companies = 0
  created_deals = 0

  raw.each_with_index do |item, idx|
    email = (item["email"] || "").strip.downcase
    next if email.empty?

    existing = run_sql("SELECT id FROM leads WHERE email=#{sql_str(email)} LIMIT 1;", json_mode: true)
    if existing.any?
      skipped_dupes += 1
      next
    end

    company_name = (item["company"] || item["company_name"] || "Unknown Company").strip
    website = (item["website"] || "").strip
    domain = clean_domain(website)
    domain = email.split("@").last.downcase if domain.empty? && email.include?("@")

    niche = (item["niche"] || "real_estate").strip
    region = (item["region"] || "MENA").strip
    tz = (item["timezone"] || "Asia/Dubai").strip
    signals = item["signals"] || []
    signal_count = item["signal_count"] ? item["signal_count"].to_i : signals.size
    signal_tier = (item["signal_tier"] || (signal_count >= 3 ? "HOT" : (signal_count >= 1 ? "WARM" : "COLD"))).upcase

    comp_rows = run_sql("SELECT id FROM companies WHERE domain=#{sql_str(domain)} LIMIT 1;", json_mode: true)
    if comp_rows.empty?
      run_sql(<<~SQL)
        INSERT INTO companies (
          name, domain, website, linkedin, niche, region, timezone,
          headcount, arr_estimate, signals_json, signal_count, signal_tier,
          workflow_pain_point, recommended_ai_solution
        ) VALUES (
          #{sql_str(company_name)}, #{sql_str(domain)}, #{sql_str(website)}, #{sql_str(item["company_linkedin"] || "")},
          #{sql_str(niche)}, #{sql_str(region)}, #{sql_str(tz)},
          #{sql_str(item["headcount"] || "")}, #{sql_str(item["arr_estimate"] || "")},
          #{sql_str(JSON.generate(signals))}, #{signal_count}, #{sql_str(signal_tier)},
          #{sql_str(item["workflow_pain_point"] || "")}, #{sql_str(item["recommended_ai_solution"] || "")}
        );
      SQL
      company_id = run_sql("SELECT id FROM companies WHERE domain=#{sql_str(domain)} LIMIT 1;", json_mode: true).first["id"].to_i
      created_companies += 1
    else
      company_id = comp_rows.first["id"].to_i
    end

    full_name = (item["contact_name"] || item["full_name"] || "").strip
    first_name, last_name = split_name(full_name)
    first_name = item["first_name"] if item["first_name"] && !item["first_name"].empty?
    last_name = item["last_name"] if item["last_name"] && !item["last_name"].empty?
    full_name = "#{first_name} #{last_name}".strip if full_name.empty?

    mb = (item["mailbox_assigned"] || ((idx % 5) + 1)).to_i
    from_email = MAILBOX_EMAILS[mb] || MAILBOX_EMAILS[1]
    rank = (item["rank"] || (idx + 1)).to_i
    verified = item["email_verified"] == false ? 0 : 1

    run_sql(<<~SQL)
      INSERT INTO leads (
        campaign_id, company_id, batch_number, rank,
        first_name, last_name, full_name, title, email, email_verified, linkedin,
        region, timezone, mailbox_assigned, from_email, status, next_action, notes
      ) VALUES (
        #{cid}, #{company_id}, #{batch_override}, #{rank},
        #{sql_str(first_name)}, #{sql_str(last_name)}, #{sql_str(full_name)},
        #{sql_str(item["title"] || "")}, #{sql_str(email)}, #{verified}, #{sql_str(item["linkedin"] || "")},
        #{sql_str(region)}, #{sql_str(tz)}, #{mb}, #{sql_str(from_email)},
        'New', 'Send Email #1', #{sql_str(item["notes"] || "")}
      );
    SQL
    lead_id = run_sql("SELECT id FROM leads WHERE email=#{sql_str(email)} LIMIT 1;", json_mode: true).first["id"].to_i
    inserted_leads += 1

    if signal_tier == "HOT"
      deal_name = "#{company_name} — AI Outreach (#{today_str})"
      run_sql(<<~SQL)
        INSERT INTO deals (campaign_id, lead_id, company_id, deal_name, stage, value_usd, owner)
        VALUES (#{cid}, #{lead_id}, #{company_id}, #{sql_str(deal_name)}, 'Prospecting', 5000, 'Rishabh Singh');
      SQL
      created_deals += 1
    end
  end

  # Upsert batch record
  batch_rows = run_sql("SELECT id FROM batches WHERE batch_number=#{batch_override};", json_mode: true)
  total_in_batch = run_sql("SELECT COUNT(*) AS c FROM leads WHERE batch_number=#{batch_override};", json_mode: true).first["c"].to_i
  if batch_rows.empty?
    run_sql(<<~SQL)
      INSERT INTO batches (campaign_id, batch_number, week_number, batch_date, day_name, leads_count)
      VALUES (#{cid}, #{batch_override}, #{week_num}, #{sql_str(today_str)}, #{sql_str(day_name)}, #{total_in_batch});
    SQL
  else
    run_sql("UPDATE batches SET leads_count=#{total_in_batch} WHERE batch_number=#{batch_override};")
  end

  export_all!
  puts JSON.pretty_generate({
    status: "imported",
    batch_number: batch_override,
    week_number: week_num,
    leads_inserted: inserted_leads,
    duplicates_skipped: skipped_dupes,
    companies_created: created_companies,
    hot_deals_created: created_deals
  })
end

def cmd_record_send(args)
  ensure_db!
  opts = { status: "sent" }
  OptionParser.new do |o|
    o.on("--email E") { |v| opts[:email] = v.strip.downcase }
    o.on("--touchpoint T") { |v| opts[:touchpoint] = v } # email1 | fu1 | fu2
    o.on("--subject S") { |v| opts[:subject] = v }
    o.on("--body B") { |v| opts[:body] = v }
    o.on("--body-file F") { |v| opts[:body] = File.read(v) }
    o.on("--message-id M") { |v| opts[:message_id] = v }
    o.on("--in-reply-to R") { |v| opts[:in_reply_to] = v }
    o.on("--references R") { |v| opts[:references] = v }
    o.on("--mailbox N", Integer) { |v| opts[:mailbox] = v }
    o.on("--status S") { |v| opts[:status] = v }
    o.on("--error E") { |v| opts[:error] = v }
  end.parse!(args)

  abort("Missing --email or --touchpoint") unless opts[:email] && opts[:touchpoint]

  lead = run_sql("SELECT * FROM leads WHERE email=#{sql_str(opts[:email])} LIMIT 1;", json_mode: true).first
  abort("Lead not found in CRM: #{opts[:email]}") unless lead

  ts = now_utc
  mb = opts[:mailbox] || lead["mailbox_assigned"].to_i
  from_email = MAILBOX_EMAILS[mb] || lead["from_email"]

  if opts[:status] == "sent"
    case opts[:touchpoint]
    when "email1"
      run_sql(<<~SQL)
        UPDATE leads SET
          status = 'Emailed',
          next_action = 'Follow-up #1 (Same Week Thu-Sat)',
          email_1_subject = #{sql_str(opts[:subject])},
          email_1_body = #{sql_str(opts[:body])},
          email_1_message_id = #{sql_str(opts[:message_id])},
          email_1_sent_at = #{sql_str(ts)},
          mailbox_assigned = #{mb},
          from_email = #{sql_str(from_email)},
          updated_at = #{sql_str(ts)}
        WHERE id = #{lead["id"]};
        UPDATE deals SET stage = 'Contacted', updated_at = #{sql_str(ts)}
        WHERE lead_id = #{lead["id"]} AND stage = 'Prospecting';
      SQL
    when "fu1"
      run_sql(<<~SQL)
        UPDATE leads SET
          status = 'Follow-up 1',
          next_action = 'Follow-up #2 (Week 3)',
          fu1_message_id = #{sql_str(opts[:message_id])},
          fu1_sent_at = #{sql_str(ts)},
          updated_at = #{sql_str(ts)}
        WHERE id = #{lead["id"]};
      SQL
    when "fu2"
      run_sql(<<~SQL)
        UPDATE leads SET
          status = 'Follow-up 2',
          next_action = 'Review / Close',
          fu2_message_id = #{sql_str(opts[:message_id])},
          fu2_sent_at = #{sql_str(ts)},
          updated_at = #{sql_str(ts)}
        WHERE id = #{lead["id"]};
      SQL
    else
      abort("Unknown touchpoint: #{opts[:touchpoint]} (use email1, fu1, or fu2)")
    end
  end

  run_sql(<<~SQL)
    INSERT INTO touchpoints (
      campaign_id, lead_id, touchpoint_type, mailbox_num, from_email, to_email,
      subject, message_id, in_reply_to, references_header, status, error_message
    ) VALUES (
      #{lead["campaign_id"]}, #{lead["id"]}, #{sql_str(opts[:touchpoint])}, #{mb},
      #{sql_str(from_email)}, #{sql_str(opts[:email])}, #{sql_str(opts[:subject])},
      #{sql_str(opts[:message_id])}, #{sql_str(opts[:in_reply_to])}, #{sql_str(opts[:references])},
      #{sql_str(opts[:status])}, #{sql_str(opts[:error])}
    );
  SQL

  puts JSON.pretty_generate({ status: "recorded", email: opts[:email], touchpoint: opts[:touchpoint], message_id: opts[:message_id] })
end

def cmd_record_reply(args)
  ensure_db!
  opts = { date: now_utc, notes: "" }
  OptionParser.new do |o|
    o.on("--email E") { |v| opts[:email] = v.strip.downcase }
    o.on("--date D") { |v| opts[:date] = v }
    o.on("--notes N") { |v| opts[:notes] = v }
  end.parse!(args)

  abort("Missing --email") unless opts[:email]
  lead = run_sql("SELECT * FROM leads WHERE email=#{sql_str(opts[:email])} LIMIT 1;", json_mode: true).first
  abort("Lead not found: #{opts[:email]}") unless lead

  ts = now_utc
  run_sql(<<~SQL)
    UPDATE leads SET
      status = 'Replied',
      next_action = 'Book call',
      reply_received = 1,
      reply_date = #{sql_str(opts[:date])},
      notes = CASE WHEN notes = '' THEN #{sql_str(opts[:notes])} ELSE notes || '\n' || #{sql_str(opts[:notes])} END,
      updated_at = #{sql_str(ts)}
    WHERE id = #{lead["id"]};
  SQL

  deal = run_sql("SELECT id FROM deals WHERE lead_id=#{lead["id"]} LIMIT 1;", json_mode: true).first
  if deal
    run_sql("UPDATE deals SET stage='Replied', updated_at=#{sql_str(ts)} WHERE id=#{deal["id"]};")
  else
    comp = run_sql("SELECT name FROM companies WHERE id=#{lead["company_id"]};", json_mode: true).first
    run_sql(<<~SQL)
      INSERT INTO deals (campaign_id, lead_id, company_id, deal_name, stage, value_usd, owner)
      VALUES (#{lead["campaign_id"]}, #{lead["id"]}, #{lead["company_id"]}, #{sql_str("#{comp["name"]} — Replied Lead")}, 'Replied', 5000, 'Rishabh Singh');
    SQL
  end

  run_sql(<<~SQL)
    INSERT INTO touchpoints (campaign_id, lead_id, touchpoint_type, from_email, to_email, subject, status)
    VALUES (#{lead["campaign_id"]}, #{lead["id"]}, 'reply', #{sql_str(opts[:email])}, #{sql_str(lead["from_email"])}, 'Reply detected', 'received');
  SQL

  puts JSON.pretty_generate({ status: "reply_recorded", email: opts[:email] })
end

def cmd_record_bounce(args)
  ensure_db!
  opts = { reason: "Hard bounce" }
  OptionParser.new do |o|
    o.on("--email E") { |v| opts[:email] = v.strip.downcase }
    o.on("--reason R") { |v| opts[:reason] = v }
  end.parse!(args)

  abort("Missing --email") unless opts[:email]
  lead = run_sql("SELECT * FROM leads WHERE email=#{sql_str(opts[:email])} LIMIT 1;", json_mode: true).first
  abort("Lead not found: #{opts[:email]}") unless lead

  ts = now_utc
  run_sql(<<~SQL)
    UPDATE leads SET
      status = 'Bounced',
      next_action = 'Find new contact',
      updated_at = #{sql_str(ts)}
    WHERE id = #{lead["id"]};
    INSERT INTO touchpoints (campaign_id, lead_id, touchpoint_type, to_email, status, error_message)
    VALUES (#{lead["campaign_id"]}, #{lead["id"]}, 'bounce', #{sql_str(opts[:email])}, 'bounced', #{sql_str(opts[:reason])});
  SQL

  bstats = compute_bounce_stats(lead["campaign_id"])
  action = bstats[:bounce_rate_pct] > 3.0 ? "HALT_ALL_MAILBOXES" : (bstats[:bounce_rate_pct] >= 2.0 ? "SLOW_JITTER_90_120S" : "CONTINUE")
  puts JSON.pretty_generate(bstats.merge(email: opts[:email], action: action))
  exit(2) if action == "HALT_ALL_MAILBOXES"
end

def cmd_due_followups(args)
  ensure_db!
  opts = {}
  OptionParser.new do |o|
    o.on("--fu N", Integer) { |v| opts[:fu] = v }
    o.on("--batch N", Integer) { |v| opts[:batch] = v }
    o.on("--region R") { |v| opts[:region] = v }
  end.parse!(args)

  fu = opts[:fu] or abort("Missing --fu (1 or 2)")
  where_batch = opts[:batch] ? "AND l.batch_number = #{opts[:batch]}" : ""
  where_batch += " AND l.region = #{sql_str(opts[:region])}" if opts[:region]

  extra_cond = case fu
               when 1 then "AND l.email_1_sent_at IS NOT NULL AND l.fu1_sent_at IS NULL"
               when 2 then "AND l.fu1_sent_at IS NOT NULL AND l.fu2_sent_at IS NULL"
               else abort("--fu must be 1 or 2")
               end

  rows = run_sql(<<~SQL, json_mode: true)
    SELECT l.*, c.name AS company_name, c.niche, c.signal_tier, c.workflow_pain_point, c.recommended_ai_solution
    FROM leads l
    JOIN companies c ON c.id = l.company_id
    WHERE l.reply_received = 0
      AND l.status NOT IN ('Replied', 'Bounced', 'Unsubscribed', 'Closed')
      #{where_batch}
      #{extra_cond}
    ORDER BY l.timezone ASC, l.mailbox_assigned ASC, l.rank ASC;
  SQL

  puts JSON.pretty_generate({ fu: fu, batch: opts[:batch], count: rows.size, leads: rows })
end

def cmd_update_lead(args)
  ensure_db!
  opts = {}
  OptionParser.new do |o|
    o.on("--email E") { |v| opts[:email] = v.strip.downcase }
    o.on("--status S") { |v| opts[:status] = v }
    o.on("--next-action A") { |v| opts[:next_action] = v }
    o.on("--notes N") { |v| opts[:notes] = v }
  end.parse!(args)

  abort("Missing --email") unless opts[:email]
  sets = ["updated_at = #{sql_str(now_utc)}"]
  sets << "status = #{sql_str(opts[:status])}" if opts[:status]
  sets << "next_action = #{sql_str(opts[:next_action])}" if opts[:next_action]
  sets << "notes = #{sql_str(opts[:notes])}" if opts[:notes]
  run_sql("UPDATE leads SET #{sets.join(", ")} WHERE email = #{sql_str(opts[:email])};")
  export_all!
  puts JSON.pretty_generate({ status: "updated", email: opts[:email] })
end

def cmd_update_deal(args)
  ensure_db!
  opts = {}
  OptionParser.new do |o|
    o.on("--id ID", Integer) { |v| opts[:id] = v }
    o.on("--stage S") { |v| opts[:stage] = v }
    o.on("--value V", Integer) { |v| opts[:value] = v }
  end.parse!(args)

  abort("Missing --id") unless opts[:id]
  sets = ["updated_at = #{sql_str(now_utc)}"]
  sets << "stage = #{sql_str(opts[:stage])}" if opts[:stage]
  sets << "value_usd = #{opts[:value]}" if opts[:value]
  run_sql("UPDATE deals SET #{sets.join(", ")} WHERE id = #{opts[:id]};")
  export_all!
  puts JSON.pretty_generate({ status: "deal_updated", id: opts[:id] })
end

def cmd_stats
  ensure_db!
  cid = active_campaign_id
  total_leads = run_sql("SELECT COUNT(*) AS c FROM leads WHERE campaign_id=#{cid};", json_mode: true).first["c"].to_i
  by_status = run_sql("SELECT status, COUNT(*) AS c FROM leads WHERE campaign_id=#{cid} GROUP BY status;", json_mode: true)
  by_tier = run_sql("SELECT c.signal_tier, COUNT(*) AS count FROM leads l JOIN companies c ON c.id=l.company_id WHERE l.campaign_id=#{cid} GROUP BY c.signal_tier;", json_mode: true)
  by_niche = run_sql("SELECT c.niche, COUNT(*) AS count FROM leads l JOIN companies c ON c.id=l.company_id WHERE l.campaign_id=#{cid} GROUP BY c.niche;", json_mode: true)
  by_mailbox = run_sql("SELECT mailbox_assigned, from_email, COUNT(*) AS assigned, SUM(CASE WHEN email_1_sent_at IS NOT NULL THEN 1 ELSE 0 END) AS email1, SUM(CASE WHEN fu1_sent_at IS NOT NULL THEN 1 ELSE 0 END) AS fu1, SUM(CASE WHEN fu2_sent_at IS NOT NULL THEN 1 ELSE 0 END) AS fu2 FROM leads WHERE campaign_id=#{cid} GROUP BY mailbox_assigned ORDER BY mailbox_assigned;", json_mode: true)
  batches = run_sql("SELECT * FROM batches WHERE campaign_id=#{cid} ORDER BY batch_number;", json_mode: true)
  deals = run_sql("SELECT stage, COUNT(*) AS c, COALESCE(SUM(value_usd),0) AS value_usd FROM deals WHERE campaign_id=#{cid} GROUP BY stage;", json_mode: true)

  puts JSON.pretty_generate({
    campaign_id: cid,
    target_leads: 300,
    total_leads: total_leads,
    bounce_stats: compute_bounce_stats(cid),
    by_status: by_status,
    by_tier: by_tier,
    by_niche: by_niche,
    by_mailbox: by_mailbox,
    batches: batches,
    deals: deals
  })
end

cmd = ARGV.shift
case cmd
when "init" then cmd_init
when "import-leads" then cmd_import_leads(ARGV)
when "record-send" then cmd_record_send(ARGV)
when "record-reply" then cmd_record_reply(ARGV)
when "record-bounce" then cmd_record_bounce(ARGV)
when "due-followups" then cmd_due_followups(ARGV)
when "update-lead" then cmd_update_lead(ARGV)
when "update-deal" then cmd_update_deal(ARGV)
when "stats" then cmd_stats
when "export"
  export_all!
  puts JSON.pretty_generate({ status: "exported", results_csv: RESULTS_CSV_PATH, import_csv: IMPORT_CSV_PATH, data_js: DATA_JS_PATH })
else
  warn <<~USAGE
    Deltor Outreach CRM CLI
    Usage:
      ruby scripts/crm_cli.rb init
      ruby scripts/crm_cli.rb import-leads <leads.json> [--batch 1..6]
      ruby scripts/crm_cli.rb record-send --email E --touchpoint email1|fu1|fu2 --subject S --body-file F --message-id M --mailbox 1..5
      ruby scripts/crm_cli.rb record-reply --email E [--date ISO] [--notes N]
      ruby scripts/crm_cli.rb record-bounce --email E [--reason R]
      ruby scripts/crm_cli.rb due-followups --fu 1|2 [--batch 1..6]
      ruby scripts/crm_cli.rb update-lead --email E [--status S] [--next-action A] [--notes N]
      ruby scripts/crm_cli.rb update-deal --id ID [--stage S] [--value USD]
      ruby scripts/crm_cli.rb stats
      ruby scripts/crm_cli.rb export
  USAGE
  exit 1
end
