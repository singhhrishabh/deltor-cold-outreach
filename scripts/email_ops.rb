#!/usr/bin/env ruby
# frozen_string_literal: true

# Email Operations — Native macOS Ruby Net::SMTP & Net::IMAP
# Supports:
#   1. send          (Email #1)
#   2. reply         (Follow-up #1 or #2 strictly in same thread with In-Reply-To & References)
#   3. check-replies (Checks IMAP across 1 or all 5 mailboxes & auto-updates CRM)

require "net/smtp"
require "net/imap"
require "openssl"
require "json"
require "optparse"
require "securerandom"
require "time"
require "fileutils"
require "open3"
require "base64"
require "cgi"

ROOT_DIR = File.expand_path("..", __dir__)
ENV_PATH = File.join(ROOT_DIR, ".env")
LOG_PATH = File.join(ROOT_DIR, "outreach", "pipeline.log")
CRM_CLI = File.join(ROOT_DIR, "scripts", "crm_cli.rb")
DB_PATH = File.join(ROOT_DIR, "crm", "outreach_crm.db")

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
  warn line
  File.open(LOG_PATH, "a") { |f| f.puts(line) }
end

def signature_block(env)
  title = env["SENDER_TITLE"] || "Presales Specialist"
  company = env["SENDER_COMPANY"] || "Deltor AI"
  phone = env["SENDER_PHONE"] || "+971 567765297"
  web = env["SENDER_WEBSITE"] || "www.deltorai.com"
  <<~SIG.chomp
    Rishabh Singh
    #{title} - #{company}
    #{phone}
    #{web}
  SIG
end

def send_via_smtp(opts, env)
  mb = opts[:mb_num] || 1
  from_email = opts[:from_email] || env["MAILBOX_#{mb}_EMAIL"]
  from_pass  = opts[:from_pass]  || env["MAILBOX_#{mb}_PASSWORD"]
  from_name  = opts[:from_name]  || env["MAILBOX_#{mb}_SENDER_NAME"] || "Rishabh Singh"
  smtp_host  = env["SMTP_HOST"] || "smtp.zoho.com"
  smtp_port  = (env["SMTP_PORT"] || "465").to_i

  domain = from_email.split("@").last
  message_id = "<#{Time.now.to_i}.#{SecureRandom.hex(8)}@#{domain}>"
  date_hdr = Time.now.rfc2822

  full_body = opts[:body].rstrip + "\n\n" + signature_block(env)
  if opts[:quote_body] && !opts[:quote_body].strip.empty?
    quoted = opts[:quote_body].lines.map { |l| "> #{l}" }.join
    quote_date = opts[:quote_date] || "earlier"
    full_body += "\n\n─────────────────────────\nOn #{quote_date}, #{from_name} wrote:\n#{quoted}"
  end

  plain_body = full_body.gsub(/\*\*(.+?)\*\*/, '\1')
  html_escaped = CGI.escapeHTML(full_body).gsub(/\*\*(.+?)\*\*/, '<strong>\1</strong>').gsub("\n", "<br>\n")
  html_body = <<~HTML.chomp
    <!DOCTYPE html>
    <html>
    <body style="font-family: Arial, Helvetica, sans-serif; font-size: 14px; line-height: 1.55; color: #111111;">
    #{html_escaped}
    </body>
    </html>
  HTML

  boundary = "=_deltor_#{SecureRandom.hex(12)}"
  headers = [
    "From: #{from_name} <#{from_email}>",
    "To: #{opts[:to]}",
    "Subject: #{opts[:subject]}",
    "Date: #{date_hdr}",
    "Message-ID: #{message_id}",
    "MIME-Version: 1.0",
    "Content-Type: multipart/alternative; boundary=\"#{boundary}\""
  ]
  reply_to = opts[:reply_to] || env["APPROVAL_GMAIL"] || "rishsingh286@gmail.com"
  headers << "Reply-To: #{reply_to}"
  headers << "In-Reply-To: #{opts[:in_reply_to]}" if opts[:in_reply_to] && !opts[:in_reply_to].empty?
  headers << "References: #{opts[:references]}" if opts[:references] && !opts[:references].empty?

  mime_body = [
    "--#{boundary}",
    "Content-Type: text/plain; charset=UTF-8",
    "Content-Transfer-Encoding: 8bit",
    "",
    plain_body,
    "--#{boundary}",
    "Content-Type: text/html; charset=UTF-8",
    "Content-Transfer-Encoding: 8bit",
    "",
    html_body,
    "--#{boundary}--"
  ].join("\r\n")

  raw_msg = headers.join("\r\n") + "\r\n\r\n" + mime_body.gsub("\r\n", "\n").gsub("\n", "\r\n")

  ctx = OpenSSL::SSL::SSLContext.new
  ctx.set_params(verify_mode: OpenSSL::SSL::VERIFY_PEER)
  smtp = Net::SMTP.new(smtp_host, smtp_port)
  smtp.enable_tls(ctx)
  smtp.open_timeout = 20
  smtp.read_timeout = 30

  smtp.start(domain, from_email, from_pass, :login) do |s|
    s.send_message(raw_msg, from_email, opts[:to])
  end

  log_line("PHASE-2", "STEP-10", "SEND", "[MB-#{mb}] -> #{opts[:to]} | Subject: \"#{opts[:subject]}\" | Status: sent")

  if opts[:record_crm]
    body_tmp = File.join(ROOT_DIR, "outreach", ".last_body.tmp")
    File.write(body_tmp, full_body)
    crm_args = [
      "ruby", CRM_CLI, "record-send",
      "--email", opts[:to],
      "--touchpoint", opts[:touchpoint] || "email1",
      "--subject", opts[:subject],
      "--body-file", body_tmp,
      "--message-id", message_id,
      "--mailbox", mb.to_s,
      "--status", "sent"
    ]
    crm_args += ["--in-reply-to", opts[:in_reply_to]] if opts[:in_reply_to]
    crm_args += ["--references", opts[:references]] if opts[:references]
    Open3.capture3(*crm_args)
    File.delete(body_tmp) if File.exist?(body_tmp)
  end

  {
    status: "sent",
    message_id: message_id,
    from: from_email,
    to: opts[:to],
    subject: opts[:subject],
    mailbox: mb,
    timestamp: Time.now.utc.strftime("%Y-%m-%dT%H:%M:%SZ")
  }
rescue Net::SMTPAuthenticationError => e
  log_line("PHASE-2", "STEP-10", "ERROR", "[MB-#{mb}] Auth failed for #{from_email}: #{e.message}")
  { status: "auth_error", error: e.message, to: opts[:to], mailbox: mb }
rescue Net::SMTPFatalError => e
  log_line("PHASE-2", "STEP-10", "ERROR", "[MB-#{mb}] -> #{opts[:to]} BOUNCED (5xx): #{e.message}")
  { status: "bounce", error: e.message, to: opts[:to], mailbox: mb }
rescue => e
  log_line("PHASE-2", "STEP-10", "WARN", "[MB-#{mb}] -> #{opts[:to]} FAILED: #{e.message}")
  { status: "failed", error: e.message, to: opts[:to], mailbox: mb }
end

def check_imap_replies(opts, env)
  since_date = opts[:since] || (Time.now - 14 * 86400).strftime("%d-%b-%Y")
  found = []

  # Fix #2: Use Gmail IMAP (Zoho IMAP blocked on free plan)
  # Only match replies from known CRM leads to ignore personal Gmail inbox traffic.
  gmail_pass = env["APPROVAL_GMAIL_APP_PASSWORD"].to_s.strip
  if !gmail_pass.empty?
    lead_rows = run_db_json("SELECT LOWER(email) AS email FROM leads WHERE status NOT IN ('Replied', 'Bounced', 'Unsubscribed', 'Closed');")
    active_leads = {}
    lead_rows.each { |r| active_leads[r["email"]] = true }
    return found if active_leads.empty?

    gmail_addr = (env["APPROVAL_GMAIL"] || "rishsingh286@gmail.com").downcase
    imap_host = env["GMAIL_IMAP_HOST"] || "imap.gmail.com"
    imap_port = (env["GMAIL_IMAP_PORT"] || "993").to_i

    begin
      imap = Net::IMAP.new(imap_host, port: imap_port, ssl: true)
      imap.login(gmail_addr, gmail_pass)
      ["[Gmail]/All Mail", "INBOX"].each do |folder|
        begin
          imap.examine(folder)
        rescue Net::IMAP::NoResponseError
          next
        end
        ids = imap.search(["SINCE", since_date])
        if ids.any?
          fetches = imap.fetch(ids, "ENVELOPE")
          fetches.each do |fetch|
            env_data = fetch.attr["ENVELOPE"]
            from_addr = env_data.from&.first ? "#{env_data.from.first.mailbox}@#{env_data.from.first.host}".downcase : ""
            next unless active_leads.key?(from_addr)
            subj = env_data.subject.to_s
            in_reply = env_data.in_reply_to.to_s
            msg_id = env_data.message_id.to_s
            date_str = env_data.date.to_s

            found << { type: "message", from: from_addr, subject: subj, in_reply_to: in_reply, message_id: msg_id, date: date_str }
            if opts[:sync_crm]
              Open3.capture3("ruby", CRM_CLI, "record-reply", "--email", from_addr, "--date", date_str, "--notes", "Gmail reply: #{subj}")
            end
          end
        end
        break # All Mail covers Inbox + Archived; only fall back to INBOX if All Mail failed to examine
      end
      imap.logout
      imap.disconnect
    rescue => e
      log_line("PHASE-2", "STEP-10", "WARN", "Gmail IMAP reply check error: #{e.message}")
    end
    return found
  end

  # Fallback: Zoho IMAP per-mailbox (may not work on free plan)
  imap_host = env["IMAP_HOST"] || "imap.zoho.com"
  imap_port = (env["IMAP_PORT"] || "993").to_i
  mailboxes = opts[:mb_num] ? [opts[:mb_num]] : [1, 2, 3, 4, 5]
  mailboxes.each do |mb|
    email = env["MAILBOX_#{mb}_EMAIL"]
    pass  = env["MAILBOX_#{mb}_PASSWORD"]
    next unless email && pass
    begin
      imap = Net::IMAP.new(imap_host, port: imap_port, ssl: true)
      imap.login(email, pass)
      imap.select("INBOX")
      ids = imap.search(["SINCE", since_date])
      ids.each do |seq|
        env_data = imap.fetch(seq, "ENVELOPE")[0].attr["ENVELOPE"]
        from_addr = env_data.from&.first ? "#{env_data.from.first.mailbox}@#{env_data.from.first.host}".downcase : ""
        subj = env_data.subject.to_s
        in_reply = env_data.in_reply_to.to_s
        msg_id = env_data.message_id.to_s
        date_str = env_data.date.to_s
        if from_addr.include?("mailer-daemon") || subj.downcase.include?("undelivered") || subj.downcase.include?("delivery status")
          found << { type: "bounce_notice", mailbox: mb, from: from_addr, subject: subj, date: date_str }
        else
          found << { type: "message", mailbox: mb, from: from_addr, subject: subj, in_reply_to: in_reply, message_id: msg_id, date: date_str }
          if opts[:sync_crm] && !from_addr.empty? && !from_addr.end_with?("@deltoraihq.com")
            Open3.capture3("ruby", CRM_CLI, "record-reply", "--email", from_addr, "--date", date_str, "--notes", "IMAP reply: #{subj}")
          end
        end
      end
      imap.logout
      imap.disconnect
    rescue => e
      log_line("PHASE-2", "STEP-10", "WARN", "[MB-#{mb}] IMAP check error: #{e.message}")
    end
  end
  found
end

def sql_str(val)
  return "NULL" if val.nil?
  "'#{val.to_s.gsub("'", "''")}'"
end

def run_db_json(sql)
  Open3.capture3("ruby", CRM_CLI, "init") unless File.exist?(DB_PATH)
  out, err, st = Open3.capture3("sqlite3", "-json", DB_PATH, stdin_data: sql)
  abort("SQLite error: #{err}") unless st.success?
  out.strip.empty? ? [] : JSON.parse(out)
end

def run_db_exec(sql)
  Open3.capture3("ruby", CRM_CLI, "init") unless File.exist?(DB_PATH)
  _out, err, st = Open3.capture3("sqlite3", DB_PATH, stdin_data: sql)
  abort("SQLite error: #{err}") unless st.success?
end

def extract_plain_reply(raw_rfc822)
  # Extract first text/plain section if multipart, decode base64/quoted-printable, strip quoted reply lines
  text = raw_rfc822.to_s
  if text =~ /Content-Type:\s*text\/plain[^\r\n]*\r?\n(.*?)(?:\r?\n--[A-Za-z0-9'()+_,\-.\/:=? ]+|\z)/im
    section = Regexp.last_match(1)
    hdrs, body = section.split(/\r?\n\r?\n/, 2)
    body ||= section
    if hdrs =~ /Content-Transfer-Encoding:\s*base64/i
      body = Base64.decode64(body.gsub(/\s+/, "")) rescue body
    elsif hdrs =~ /Content-Transfer-Encoding:\s*quoted-printable/i
      body = body.unpack1("M") rescue body
    end
  else
    _hdrs, body = text.split(/\r?\n\r?\n/, 2)
    body ||= text
    if text =~ /Content-Transfer-Encoding:\s*base64/i
      body = Base64.decode64(body.gsub(/\s+/, "")) rescue body
    elsif text =~ /Content-Transfer-Encoding:\s*quoted-printable/i
      body = body.unpack1("M") rescue body
    end
  end

  cleaned_lines = []
  body.force_encoding("UTF-8").encode("UTF-8", invalid: :replace, undef: :replace, replace: "").lines.each do |line|
    s = line.strip
    break if s =~ /\AOn .+ wrote:\z/i || s =~ /\A-{3,}\s*Original Message/i || s.start_with?("─────────────────────────")
    next if s.start_with?(">")
    cleaned_lines << line.rstrip
  end
  cleaned_lines.join("\n").strip
end

def classify_approval_reply(reply_text)
  norm = reply_text.to_s.strip.downcase
  return "FEEDBACK_RECEIVED" if norm.empty?
  has_revision = norm.match?(/\b(rewrite|re-write|change|fix|edit|redo|no|not|shorten|shorter|longer|feedback|problem|competitive|instead|add|remove|improve|tweak|modify)\b/)
  is_yes = norm.match?(/\A(yes|yep|yeah|go|ok|okay|approved?|start|launch|send|lgtm|proceed|looks good|good to go|start campaign)[\s!.,]*\z/) ||
           (!has_revision && norm.match?(/\A(yes|go ahead|looks good|approved|start)\b/))
  is_yes ? "APPROVED" : "FEEDBACK_RECEIVED"
end

def cmd_send_sample(opts, env)
  mb = opts[:mb_num] || 1
  approval_gmail = env["APPROVAL_GMAIL"] || "rishsingh286@gmail.com"
  batch_num = opts[:batch] || 0
  send_opts = opts.merge(
    mb_num: mb,
    to: approval_gmail,
    reply_to: approval_gmail,
    record_crm: false
  )
  res = send_via_smtp(send_opts, env)
  abort("Failed to send approval sample: #{res[:error]}") unless res[:status] == "sent"

  # Mark older pending gates for this batch as superseded if needed, insert new PENDING gate
  run_db_exec(<<~SQL)
    INSERT INTO approval_gates (
      campaign_id, batch_number, sample_from_email, sample_to_email,
      sample_message_id, sample_subject, sample_body, status
    ) VALUES (
      COALESCE((SELECT id FROM campaigns WHERE status='Active' ORDER BY id DESC LIMIT 1), 1),
      #{batch_num.to_i},
      #{sql_str(res[:from])},
      #{sql_str(approval_gmail)},
      #{sql_str(res[:message_id])},
      #{sql_str(opts[:subject])},
      #{sql_str(opts[:body])},
      'PENDING'
    );
  SQL
  log_line("PHASE-2", "STEP-9", "GATE", "Sample sent to #{approval_gmail} (#{res[:message_id]}). Awaiting reply ('yes' to launch or feedback to rewrite).")
  res.merge(gate_status: "PENDING", approval_gmail: approval_gmail)
end

def cmd_check_approval(opts, env)
  mb = opts[:mb_num] || 1
  approval_gmail = (env["APPROVAL_GMAIL"] || "rishsingh286@gmail.com").downcase
  gmail_pass = env["APPROVAL_GMAIL_APP_PASSWORD"].to_s.strip

  if !gmail_pass.empty?
    email = approval_gmail
    pass = gmail_pass
    imap_host = env["GMAIL_IMAP_HOST"] || "imap.gmail.com"
    imap_port = (env["GMAIL_IMAP_PORT"] || "993").to_i
    folders = ["[Gmail]/All Mail", "[Gmail]/Sent Mail", "INBOX"]
  else
    email = env["MAILBOX_#{mb}_EMAIL"]
    pass  = env["MAILBOX_#{mb}_PASSWORD"]
    imap_host = env["IMAP_HOST"] || "imap.zoho.com"
    imap_port = (env["IMAP_PORT"] || "993").to_i
    folders = ["INBOX"]
  end

  gate = run_db_json("SELECT * FROM approval_gates ORDER BY id DESC LIMIT 1;").first
  unless gate
    return { status: "NO_SAMPLE_SENT", message: "No approval sample has been sent yet. Run send-sample first." }
  end
  if gate["status"] == "APPROVED"
    return { status: "APPROVED", gate_id: gate["id"], reply_body: gate["reply_body"], approved_at: gate["reply_received_at"] }
  end

  begin
    imap = Net::IMAP.new(imap_host, port: imap_port, ssl: true)
    imap.login(email, pass)

    matched_reply = nil
    since_date = (Time.now - 7 * 86400).strftime("%d-%b-%Y")
    gate_time = Time.parse(gate["created_at"]) rescue (Time.now - 86400)

    folders.each do |folder|
      begin
        imap.examine(folder)
      rescue Net::IMAP::NoResponseError
        next
      end
      ids = imap.search(["FROM", approval_gmail, "SINCE", since_date])
      ids.reverse_each do |seq|
        fetch = imap.fetch(seq, ["ENVELOPE", "RFC822"])[0]
        env_data = fetch.attr["ENVELOPE"]
        in_reply = env_data.in_reply_to.to_s
        subj = env_data.subject.to_s
        msg_id = env_data.message_id.to_s
        next if !gate["sample_message_id"].to_s.empty? && msg_id == gate["sample_message_id"]

        msg_time = Time.parse(env_data.date.to_s) rescue Time.now
        is_thread_match = (!gate["sample_message_id"].to_s.empty? && in_reply.include?(gate["sample_message_id"])) ||
                          (subj.downcase.include?(gate["sample_subject"].to_s.downcase) && subj.downcase.include?("re:")) ||
                          (msg_time >= gate_time && subj.downcase.include?("approval sample"))
        next unless is_thread_match

        reply_text = extract_plain_reply(fetch.attr["RFC822"])
        matched_reply = {
          message_id: msg_id,
          subject: subj,
          date: env_data.date.to_s,
          reply_text: reply_text
        }
        break
      end
      break if matched_reply
    end

    imap.logout
    imap.disconnect
  rescue Net::IMAP::NoResponseError => e
    log_line("PHASE-2", "STEP-9", "ERROR", "IMAP error (#{imap_host}): #{e.message}")
    return {
      status: "IMAP_ERROR",
      gate_id: gate["id"],
      mailbox: email,
      error: e.message.strip
    }
  end

  unless matched_reply
    return {
      status: gate["status"],
      gate_id: gate["id"],
      sample_subject: gate["sample_subject"],
      sent_to: approval_gmail,
      message: "Waiting for reply from #{approval_gmail}."
    }
  end

  new_status = classify_approval_reply(matched_reply[:reply_text])
  ts = Time.now.utc.strftime("%Y-%m-%dT%H:%M:%SZ")
  run_db_exec(<<~SQL)
    UPDATE approval_gates SET
      status = #{sql_str(new_status)},
      reply_body = #{sql_str(matched_reply[:reply_text])},
      reply_message_id = #{sql_str(matched_reply[:message_id])},
      reply_received_at = #{sql_str(matched_reply[:date])},
      updated_at = #{sql_str(ts)}
    WHERE id = #{gate["id"]};
  SQL

  if new_status == "APPROVED"
    log_line("PHASE-2", "STEP-9", "RESUME", "User replied '#{matched_reply[:reply_text]}' from #{approval_gmail} — APPROVED to launch campaign!")
  else
    log_line("PHASE-2", "STEP-9", "GATE", "Feedback received from #{approval_gmail}: #{matched_reply[:reply_text][0..120]}")
  end

  {
    status: new_status,
    gate_id: gate["id"],
    from: approval_gmail,
    received_at: matched_reply[:date],
    feedback: matched_reply[:reply_text]
  }
end

def cmd_watch_approval(opts, env)
  interval = opts[:interval] || 30
  timeout = opts[:timeout] || 1800
  deadline = Time.now + timeout

  loop do
    res = cmd_check_approval(opts, env)
    if %w[APPROVED FEEDBACK_RECEIVED IMAP_ERROR NO_SAMPLE_SENT].include?(res[:status].to_s)
      return res
    end
    break if Time.now >= deadline
    sleep interval
  end

  { status: "TIMEOUT", message: "No reply received within #{timeout}s." }
end

env = load_env
cmd = ARGV.shift

case cmd
when "send", "reply"
  opts = { record_crm: true }
  OptionParser.new do |o|
    o.on("--mb N", Integer) { |v| opts[:mb_num] = v }
    o.on("--from-email E") { |v| opts[:from_email] = v }
    o.on("--from-pass P") { |v| opts[:from_pass] = v }
    o.on("--from-name N") { |v| opts[:from_name] = v }
    o.on("--to T") { |v| opts[:to] = v }
    o.on("--subject S") { |v| opts[:subject] = v }
    o.on("--body B") { |v| opts[:body] = v }
    o.on("--body-file F") { |v| opts[:body] = File.read(v) }
    o.on("--quote-body Q") { |v| opts[:quote_body] = v }
    o.on("--quote-file F") { |v| opts[:quote_body] = File.read(v) }
    o.on("--quote-date D") { |v| opts[:quote_date] = v }
    o.on("--in-reply-to R") { |v| opts[:in_reply_to] = v }
    o.on("--references R") { |v| opts[:references] = v }
    o.on("--touchpoint T") { |v| opts[:touchpoint] = v }
    o.on("--no-crm") { opts[:record_crm] = false }
  end.parse!(ARGV)

  abort("Missing --to, --subject, or --body/--body-file") unless opts[:to] && opts[:subject] && opts[:body]
  if cmd == "reply"
    abort("Follow-up replies MUST specify --in-reply-to and --references") unless opts[:in_reply_to] && opts[:references]
    opts[:subject] = "Re: #{opts[:subject]}" unless opts[:subject].start_with?("Re:")
    opts[:touchpoint] ||= "fu1"
  end

  res = send_via_smtp(opts, env)
  puts JSON.pretty_generate(res)
  exit(res[:status] == "sent" ? 0 : 1)

when "send-sample"
  opts = { mb_num: 1, batch: 0 }
  OptionParser.new do |o|
    o.on("--mb N", Integer) { |v| opts[:mb_num] = v }
    o.on("--batch N", Integer) { |v| opts[:batch] = v }
    o.on("--subject S") { |v| opts[:subject] = v }
    o.on("--body B") { |v| opts[:body] = v }
    o.on("--body-file F") { |v| opts[:body] = File.read(v) }
  end.parse!(ARGV)
  abort("Missing --subject or --body/--body-file") unless opts[:subject] && opts[:body]
  puts JSON.pretty_generate(cmd_send_sample(opts, env))

when "check-approval"
  opts = { mb_num: 1 }
  OptionParser.new { |o| o.on("--mb N", Integer) { |v| opts[:mb_num] = v } }.parse!(ARGV)
  puts JSON.pretty_generate(cmd_check_approval(opts, env))

when "watch-approval"
  opts = { mb_num: 1, interval: 30, timeout: 1800 }
  OptionParser.new do |o|
    o.on("--mb N", Integer) { |v| opts[:mb_num] = v }
    o.on("--interval S", Integer) { |v| opts[:interval] = v }
    o.on("--timeout S", Integer) { |v| opts[:timeout] = v }
  end.parse!(ARGV)
  puts JSON.pretty_generate(cmd_watch_approval(opts, env))

when "check-replies"
  opts = { sync_crm: false }
  OptionParser.new do |o|
    o.on("--mb N", Integer) { |v| opts[:mb_num] = v }
    o.on("--since D") { |v| opts[:since] = v }
    o.on("--sync-crm") { opts[:sync_crm] = true }
  end.parse!(ARGV)

  res = check_imap_replies(opts, env)
  puts JSON.pretty_generate({ count: res.size, messages: res })

else
  warn <<~USAGE
    Email Operations (Native Ruby SMTP/IMAP)
    Usage:
      ruby scripts/email_ops.rb send-sample --mb 1 --subject "..." --body-file sample.txt [--batch 1]
      ruby scripts/email_ops.rb check-approval [--mb 1]
      ruby scripts/email_ops.rb send --mb 1 --to lead@co.com --subject "..." --body-file body.txt
      ruby scripts/email_ops.rb reply --mb 1 --to lead@co.com --subject "Re: ..." --body-file fu1.txt --in-reply-to "<id>" --references "<id>" --touchpoint fu1
      ruby scripts/email_ops.rb check-replies [--mb 1] [--since 28-Nov-2026] [--sync-crm]
  USAGE
  exit 1
end
