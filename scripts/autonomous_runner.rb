#!/usr/bin/env ruby
# frozen_string_literal: true

# 24/7 Autonomous Cloud Outreach Runner (Pure Ruby Stdlib + SQLite3)
# Works on both:
#   - Ubuntu VPS (runs all 4 regions sequentially waiting for each morning window)
#   - GitHub Actions FREE (triggered per region at 05:00, 09:00, 14:00, 17:00 UTC via --region)

require "json"
require "net/http"
require "net/smtp"
require "net/imap"
require "openssl"
require "uri"
require "open3"
require "optparse"
require "tempfile"
require "fileutils"
require "time"

ROOT_DIR = File.expand_path("..", __dir__)
ENV_PATH = File.join(ROOT_DIR, ".env")
DB_PATH  = File.join(ROOT_DIR, "crm", "outreach_crm.db")
LOG_PATH = File.join(ROOT_DIR, "outreach", "pipeline.log")
CRM_CLI  = File.join(ROOT_DIR, "scripts", "crm_cli.rb")
EMAIL_OPS = File.join(ROOT_DIR, "scripts", "email_ops.rb")
STATE_MGR = File.join(ROOT_DIR, "scripts", "state_manager.rb")
DNS_CHECK = File.join(ROOT_DIR, "scripts", "dns_check.rb")

REGION_WINDOWS_UTC = {
  "MENA"    => 5,  # 9:00 AM Asia/Dubai (UTC+4)
  "UK"      => 9,  # 9:00 AM Europe/London (UTC+0)
  "US_EAST" => 14, # 9:00 AM America/New_York (UTC-5)
  "US_WEST" => 17  # 9:00 AM America/Los_Angeles (UTC-8)
}.freeze

def load_env
  env = {}
  return env unless File.exist?(ENV_PATH)
  File.readlines(ENV_PATH).each do |line|
    line = line.strip
    next if line.empty? || line.start_with?("#")
    k, v = line.split("=", 2)
    env[k.strip] = v.strip if k && v
  end
  env
end

def log_line(phase, step, status, msg)
  FileUtils.mkdir_p(File.dirname(LOG_PATH))
  ts = Time.now.utc.strftime("%Y-%m-%d %H:%M:%S UTC")
  line = "[#{ts}] [#{phase}] [#{step}] #{status.ljust(9)} #{msg}"
  puts line
  File.open(LOG_PATH, "a") { |f| f.puts(line) }
end

def run_cmd(*args)
  out, err, st = Open3.capture3(*args)
  [out, err, st.success?]
end

def query_db(sql)
  out, err, ok = Open3.capture3("sqlite3", "-json", DB_PATH, stdin_data: sql)
  abort("SQLite error: #{err}") unless ok
  out.strip.empty? ? [] : JSON.parse(out)
end

def gemini_generate(api_key, prompt, model: "gemini-3.8-flash", use_search: false)
  uri = URI("https://generativelanguage.googleapis.com/v1beta/models/#{model}:generateContent?key=#{api_key}")
  body = {
    contents: [{ parts: [{ text: prompt }] }],
    generationConfig: { temperature: 0.4 }
  }
  body[:tools] = [{ google_search: {} }] if use_search

  http = Net::HTTP.new(uri.host, uri.port)
  http.use_ssl = true
  http.read_timeout = 120

  req = Net::HTTP::Post.new(uri.request_uri, "Content-Type" => "application/json")
  req.body = JSON.generate(body)
  res = http.request(req)
  raise "Gemini API HTTP #{res.code}: #{res.body[0..300]}" unless res.is_a?(Net::HTTPSuccess)

  parsed = JSON.parse(res.body)
  text = parsed.dig("candidates", 0, "content", "parts")&.map { |p| p["text"] }&.join("\n").to_s
  text.sub(/\A\s*```(?:json)?\s*/i, "").sub(/\s*```\s*\z/, "").strip
end

def valid_mx?(email)
  domain = email.to_s.split("@").last
  return false if domain.nil? || domain.empty?
  out, _err, ok = run_cmd("nslookup", "-type=MX", domain, "8.8.8.8")
  ok && out.include?("mail exchanger")
end

def wait_for_region_window(region, respect_tz)
  return unless respect_tz
  target_hour = REGION_WINDOWS_UTC[region] || 5
  now = Time.now.utc
  target = Time.utc(now.year, now.month, now.day, target_hour, 0, 0)
  if now < target
    wait_secs = (target - now).to_i
    log_line("PHASE-2", "STEP-10", "PROGRESS", "Waiting #{wait_secs}s for #{region} morning window (#{target_hour}:00 UTC)...")
    sleep(wait_secs)
  end
end

def send_alert_gmail(env, subject, body)
  tmp = Tempfile.new(["alert", ".txt"])
  tmp.write(body)
  tmp.close
  run_cmd("ruby", EMAIL_OPS, "send", "--mb", "1", "--to", env["APPROVAL_GMAIL"] || "rishsingh286@gmail.com", "--subject", subject, "--body-file", tmp.path, "--no-crm")
  tmp.unlink
end

def check_bounce_kill_switch(env)
  out, _err, _ok = run_cmd("ruby", CRM_CLI, "stats")
  stats = JSON.parse(out) rescue {}
  rate = stats.dig("bounce_stats", "bounce_rate_pct").to_f
  if rate > 3.0
    log_line("PHASE-2", "STEP-10", "ERROR", "Bounce rate #{rate}% > 3% — ALL MAILBOXES HALTED.")
    send_alert_gmail(env, "URGENT: Cold Outreach HALTED (Bounce Rate #{rate}%)", "Bounce rate hit #{rate}% (>3%). All 5 mailboxes halted automatically.")
    abort("HALTED: Bounce rate #{rate}% > 3%")
  elsif rate >= 2.0
    log_line("PHASE-2", "STEP-10", "WARN", "Bounce rate #{rate}% (2-3%) — slowing jitter to 90-120s.")
    return [90, 120]
  end
  [55, 75]
end

def ensure_today_batch_researched(batch_num, env)
  existing_batch = query_db("SELECT * FROM batches WHERE batch_number = #{batch_num};").first
  if existing_batch
    log_line("PHASE-1", "STEP-6", "PROGRESS", "Batch #{batch_num} already researched and stored in CRM; dispatching pending region.")
    return
  end

  api_key = env["GEMINI_API_KEY"].to_s.strip
  abort("GEMINI_API_KEY missing in .env — required for autonomous lead research.") if api_key.empty?

  log_line("PHASE-1", "STEP-1", "START", "Autonomous Batch #{batch_num}/6: Finding 50 RE & Law Firm leads across MENA, UK, US_EAST, US_WEST.")
  existing_domains = query_db("SELECT domain FROM companies;").map { |r| r["domain"] }

  research_prompt = <<~PROMPT
    You are a B2B lead researcher for Deltor AI (AI workflow automation agency).
    Find 50 REAL, distinct small-to-mid-scale companies split roughly evenly between:
    - Real Estate agencies/brokerages ("real_estate")
    - Law firms ("law_firm")
    Distributed across 4 regions: MENA (Asia/Dubai), UK (Europe/London), US_EAST (America/New_York), US_WEST (America/Los_Angeles).
    Exclude these already-contacted domains: #{existing_domains.first(200).join(', ')}.

    For each company, identify a decision-maker (Founder, CEO, Managing Partner, Head of Growth/Ops), their realistic business email, public intent signals (funding, hiring, expanding, leadership_change, tech_switch), workflow pain point, and a tailored Alex Hormozi cold email (55-80 words, <=7 word subject, **bold** on 2-4 key phrases, unique offer per lead, CTA: 12-min call).

    Return ONLY valid JSON array of 50 objects with exact keys:
    company, website, niche, region, timezone, contact_name, title, email, linkedin,
    signals (array), signal_tier ("HOT"|"WARM"|"COLD"), workflow_pain_point,
    recommended_ai_solution, email_subject, email_body
  PROMPT

  raw_json = gemini_generate(api_key, research_prompt, use_search: true)
  leads = JSON.parse(raw_json)
  leads.each do |l|
    r = l["region"].to_s.upcase.gsub(/[\s-]+/, "_")
    l["region"] = case r
                  when /MENA|UAE|DUBAI|SAUDI|MIDDLE_EAST/ then "MENA"
                  when /UK|UNITED_KINGDOM|LONDON|BRITAIN/  then "UK"
                  when /EAST|NY|NEW_YORK|MIAMI|BOSTON/     then "US_EAST"
                  when /WEST|CA|LA|LOS_ANGELES|SF/         then "US_WEST"
                  else %w[MENA UK US_EAST US_WEST].include?(r) ? r : "MENA"
                  end
  end
  valid_leads = leads.select { |l| l["email"].to_s.include?("@") && valid_mx?(l["email"]) }.first(50)
  abort("No MX-verified leads returned by Gemini for Batch #{batch_num}") if valid_leads.empty?
  log_line("PHASE-1", "STEP-5", "DONE", "MX-verified #{valid_leads.size} leads for Batch #{batch_num}.")

  sorted = valid_leads.sort_by { |l| { "HOT" => 0, "WARM" => 1, "COLD" => 2 }[l["signal_tier"]] || 2 }
  sorted.each_with_index do |l, idx|
    l["rank"] = idx + 1
    l["mailbox_assigned"] = (idx % 5) + 1
  end

  batch_file = File.join(ROOT_DIR, "outreach", "leads_batch_#{batch_num}.json")
  File.write(batch_file, JSON.pretty_generate(sorted))

  imp_out, imp_err, imp_ok = run_cmd("ruby", CRM_CLI, "import-leads", batch_file, "--batch", batch_num.to_s)
  abort("CRM import failed: #{imp_err}") unless imp_ok
  log_line("PHASE-1", "STEP-8", "DONE", "Imported Batch #{batch_num} to SQLite CRM: #{imp_out.strip}")

  # Persist generated Email #1 drafts onto leads in DB for region-split dispatch
  sorted.each do |l|
    email = l["email"].to_s.strip.downcase.gsub("'", "''")
    subj  = l["email_subject"].to_s.gsub("'", "''")
    body  = l["email_body"].to_s.gsub("'", "''")
    Open3.capture3("sqlite3", DB_PATH, stdin_data: "UPDATE leads SET email_1_subject='#{subj}', email_1_body='#{body}' WHERE email='#{email}';")
  end
end

def execute_new_leads(action, env, opts)
  batch_num = action["batch_number"].to_i
  ensure_today_batch_researched(batch_num, env)

  regions = opts[:region] ? [opts[:region]] : %w[MENA UK US_EAST US_WEST]
  regions.each do |region|
    region_leads = query_db(<<~SQL)
      SELECT * FROM leads
      WHERE batch_number = #{batch_num}
        AND region = '#{region}'
        AND email_1_sent_at IS NULL
        AND status = 'New'
      ORDER BY mailbox_assigned ASC, rank ASC;
    SQL
    next if region_leads.empty?
    wait_for_region_window(region, opts[:respect_tz])

    region_leads.each_with_index do |lead, i|
      jmin, jmax = check_bounce_kill_switch(env)
      tmp = Tempfile.new(["email1", ".txt"])
      tmp.write(lead["email_1_body"].to_s)
      tmp.close

      mb = lead["mailbox_assigned"].to_i
      sleep(mb * 12) if i == 0 && opts[:respect_tz]
      _out, _err, ok = run_cmd(
        "ruby", EMAIL_OPS, "send",
        "--mb", mb.to_s,
        "--to", lead["email"],
        "--subject", lead["email_1_subject"].to_s,
        "--body-file", tmp.path,
        "--touchpoint", "email1"
      )
      tmp.unlink

      unless ok
        run_cmd("ruby", CRM_CLI, "record-bounce", "--email", lead["email"], "--reason", "SMTP send failure")
      end
      sleep(rand(jmin..jmax)) if i < region_leads.size - 1
    end
  end

  remaining = query_db("SELECT COUNT(*) AS c FROM leads WHERE batch_number=#{batch_num} AND email_1_sent_at IS NULL AND status='New';").first["c"].to_i
  if remaining == 0 || opts[:region].nil? || opts[:region] == "US_WEST"
    run_cmd("ruby", STATE_MGR, "mark-done", batch_num.to_s, "email1")
    log_line("PHASE-2", "STEP-10", "DONE", "Batch #{batch_num} Email #1 complete.")
    return true
  end
  false
end

def execute_followup(action, fu_num, env, opts)
  batch_num = action["batch_number"].to_i
  api_key = env["GEMINI_API_KEY"].to_s.strip
  out, err, ok = run_cmd("ruby", CRM_CLI, "due-followups", "--fu", fu_num.to_s, "--batch", batch_num.to_s)
  abort("due-followups failed: #{err}") unless ok

  due = JSON.parse(out)["leads"] || []
  regions = opts[:region] ? [opts[:region]] : %w[MENA UK US_EAST US_WEST]

  regions.each do |region|
    region_leads = due.select { |l| l["region"] == region }
    next if region_leads.empty?
    log_line("PHASE-2", "STEP-10", "START", "Follow-up ##{fu_num} Batch #{batch_num} (#{region}): #{region_leads.size} pending leads.")
    wait_for_region_window(region, opts[:respect_tz])

    region_leads.each_with_index do |lead, i|
      jmin, jmax = check_bounce_kill_switch(env)
      fu_text = if !api_key.empty?
                  gemini_generate(api_key, <<~P)
                    Write a 35-50 word Alex Hormozi follow-up ##{fu_num} email for #{lead['first_name']} at #{lead['company_name']} (#{lead['niche']}).
                    Pain point: #{lead['workflow_pain_point']}. Solution: #{lead['recommended_ai_solution']}.
                    #{fu_num == 1 ? 'Add a quick proof point (70% faster in 14 days).' : 'Soft scarcity close (2 pilot spots/month, ROI guaranteed).'}
                    Use **bold** on 2 key phrases. No subject line, no signature.
                  P
                else
                  fu_num == 1 ?
                    "#{lead['first_name']},\n\nQuick follow-up—we cut manual turnaround by **70% in 14 days** for a similar firm. Worth **12 minutes this week**?" :
                    "#{lead['first_name']},\n\nLast note—we only take **2 new pilot partners this month** with **guaranteed ROI**. Happy to leave it here if timing is off."
                end

      tmp = Tempfile.new(["fu", ".txt"])
      tmp.write(fu_text)
      tmp.close

      qtmp = Tempfile.new(["quote", ".txt"])
      qtmp.write(lead["email_1_body"].to_s)
      qtmp.close

      in_reply = fu_num == 1 ? lead["email_1_message_id"] : (lead["fu1_message_id"] || lead["email_1_message_id"])
      refs = [lead["email_1_message_id"], lead["fu1_message_id"]].compact.reject(&:empty?).join(" ")

      run_cmd(
        "ruby", EMAIL_OPS, "reply",
        "--mb", lead["mailbox_assigned"].to_s,
        "--to", lead["email"],
        "--subject", lead["email_1_subject"].to_s,
        "--body-file", tmp.path,
        "--in-reply-to", in_reply.to_s,
        "--references", refs,
        "--quote-file", qtmp.path,
        "--quote-date", lead["email_1_sent_at"].to_s,
        "--touchpoint", "fu#{fu_num}"
      )
      tmp.unlink
      qtmp.unlink
      sleep(rand(jmin..jmax)) if i < region_leads.size - 1
    end
  end

  rem_out, _, _ = run_cmd("ruby", CRM_CLI, "due-followups", "--fu", fu_num.to_s, "--batch", batch_num.to_s)
  remaining = (JSON.parse(rem_out)["count"] || 0).to_i
  if remaining == 0 || opts[:region].nil? || opts[:region] == "US_WEST"
    run_cmd("ruby", STATE_MGR, "mark-done", batch_num.to_s, "fu#{fu_num}")
    log_line("PHASE-2", "STEP-10", "DONE", "Batch #{batch_num} Follow-up ##{fu_num} complete.")
    return true
  end
  false
end

opts = { respect_tz: true, dry_run: false, region: nil }
OptionParser.new do |o|
  o.on("--no-wait") { opts[:respect_tz] = false }
  o.on("--dry-run") { opts[:dry_run] = true }
  o.on("--region R") { |v| opts[:region] = v.upcase unless v.upcase == "ALL" }
end.parse!(ARGV)

env = load_env
run_cmd("ruby", CRM_CLI, "init")

dns_out, _err, dns_ok = run_cmd("ruby", DNS_CHECK, "deltoraihq.com")
abort("DNS Pre-Flight failed:\n#{dns_out}") unless dns_ok

appr_out, _, _ = run_cmd("ruby", EMAIL_OPS, "check-approval", "--mb", "1")
appr = JSON.parse(appr_out) rescue {}
unless appr["status"] == "APPROVED"
  log_line("PHASE-2", "STEP-9", "GATE", "Approval gate is #{appr['status']}. Skipping send until APPROVED.")
  exit 0
end

def verify_live_connections!(env)
  api_key = env["GEMINI_API_KEY"].to_s.strip
  abort("GEMINI_API_KEY missing in .env") if api_key.empty?
  uri = URI("https://generativelanguage.googleapis.com/v1beta/models/gemini-3.8-flash?key=#{api_key}")
  http = Net::HTTP.new(uri.host, uri.port)
  http.use_ssl = true
  http.read_timeout = 20
  res = http.get(uri.request_uri)
  abort("Gemini API check failed (HTTP #{res.code})") unless res.is_a?(Net::HTTPSuccess)

  gmail_user = env["APPROVAL_GMAIL"] || "rishsingh286@gmail.com"
  gmail_pass = env["APPROVAL_GMAIL_APP_PASSWORD"].to_s
  abort("APPROVAL_GMAIL_APP_PASSWORD missing in .env") if gmail_pass.empty?
  imap = Net::IMAP.new(env["GMAIL_IMAP_HOST"] || "imap.gmail.com", port: (env["GMAIL_IMAP_PORT"] || "993").to_i, ssl: true)
  imap.login(gmail_user, gmail_pass)
  imap.logout
  imap.disconnect

  smtp_host = env["SMTP_HOST"] || "smtp.zoho.com"
  smtp_port = (env["SMTP_PORT"] || "465").to_i
  (1..5).each do |mb|
    email = env["MAILBOX_#{mb}_EMAIL"].to_s
    pass  = env["MAILBOX_#{mb}_PASSWORD"].to_s
    abort("MAILBOX_#{mb}_PASSWORD missing in .env") if pass.empty?
    domain = email.split("@").last
    ctx = OpenSSL::SSL::SSLContext.new
    ctx.set_params(verify_mode: OpenSSL::SSL::VERIFY_PEER)
    smtp = Net::SMTP.new(smtp_host, smtp_port)
    smtp.enable_tls(ctx)
    smtp.open_timeout = 20
    smtp.read_timeout = 20
    smtp.start(domain, email, pass, :login) { |_s| }
  end

  log_line("PREFLIGHT", "AUTH", "OK", "Verified Gemini API + Gmail IMAP + 5/5 Zoho SMTP logins (0 emails sent).")
end

today_out, _, _ = run_cmd("ruby", STATE_MGR, "today")
today = JSON.parse(today_out)
action = (today["actions"] || []).first || {}
puts JSON.pretty_generate(today.merge(region_filter: opts[:region] || "ALL"))
if opts[:dry_run]
  verify_live_connections!(env)
  exit 0
end

day_finished = false
case action["type"]
when "NEW_LEADS"
  day_finished = execute_new_leads(action, env, opts)
when "FOLLOW_UP_1"
  day_finished = execute_followup(action, 1, env, opts)
when "FOLLOW_UP_2"
  day_finished = execute_followup(action, 2, env, opts)
when "OFF", "NONE", "CAMPAIGN_COMPLETE"
  log_line("PHASE-3", "STEP-12", "DONE", "Today (#{today['day_name']}): #{action['reason'] || action['type']}")
end

if day_finished && action["type"] != "OFF"
  stats_out, _, _ = run_cmd("ruby", CRM_CLI, "stats")
  send_alert_gmail(env, "Daily Outreach Summary — #{today['date']} (#{action['type']})", "CRM Stats:\n\n#{stats_out}")
end
