#!/usr/bin/env ruby
# frozen_string_literal: true

# Deltor Outreach CRM — Local Web Server (WEBrick + SQLite3)
# Serves the interactive CRM UI on http://127.0.0.1:8787
# Usage: ruby crm/server.rb [port]

require "webrick"
require "json"
require "open3"
require "tempfile"
require "base64"

ROOT_DIR = File.expand_path("..", __dir__)
CRM_DIR = __dir__
CRM_CLI = File.join(ROOT_DIR, "scripts", "crm_cli.rb")
DB_PATH = File.join(CRM_DIR, "outreach_crm.db")
RESULTS_CSV = File.join(ROOT_DIR, "outreach", "campaign_results.csv")

ENV_PATH = File.join(ROOT_DIR, ".env")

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

env = load_env
port = (ARGV[0] || env["CRM_PORT"] || 8787).to_i
bind_addr = env["CRM_BIND"] || "127.0.0.1"
admin_user = env["CRM_ADMIN_USER"].to_s.strip
admin_pass = env["CRM_ADMIN_PASSWORD"].to_s.strip

# Ensure DB and data.js exist before serving
Open3.capture3("ruby", CRM_CLI, "init") unless File.exist?(DB_PATH)
Open3.capture3("ruby", CRM_CLI, "export")

def query_json(sql)
  stdout, stderr, status = Open3.capture3("sqlite3", "-json", DB_PATH, stdin_data: sql)
  raise stderr unless status.success?
  stdout.strip.empty? ? [] : JSON.parse(stdout)
end

def fetch_all_data
  campaigns = query_json("SELECT * FROM campaigns ORDER BY id DESC;")
  batches   = query_json("SELECT * FROM batches ORDER BY batch_number ASC;")
  companies = query_json("SELECT * FROM companies ORDER BY signal_count DESC, id ASC;")
  leads     = query_json(<<~SQL)
    SELECT l.*, c.name AS company_name, c.domain, c.website, c.niche,
           c.signals_json, c.signal_count, c.signal_tier,
           c.workflow_pain_point, c.recommended_ai_solution
    FROM leads l
    JOIN companies c ON c.id = l.company_id
    ORDER BY l.batch_number ASC, l.rank ASC, l.id ASC;
  SQL
  deals = query_json(<<~SQL)
    SELECT d.*, c.name AS company_name, c.niche, c.region, c.signal_tier,
           l.full_name AS contact_name, l.email AS contact_email, l.status AS lead_status
    FROM deals d
    JOIN companies c ON c.id = d.company_id
    JOIN leads l ON l.id = d.lead_id
    ORDER BY d.id DESC;
  SQL
  touchpoints = query_json(<<~SQL)
    SELECT t.*, l.full_name AS contact_name, c.name AS company_name
    FROM touchpoints t
    JOIN leads l ON l.id = t.lead_id
    JOIN companies c ON c.id = l.company_id
    ORDER BY t.id DESC
    LIMIT 500;
  SQL
  {
    generated_at: Time.now.utc.strftime("%Y-%m-%dT%H:%M:%SZ"),
    mode: "live_server",
    campaigns: campaigns,
    batches: batches,
    companies: companies,
    leads: leads,
    deals: deals,
    touchpoints: touchpoints
  }
end

server = WEBrick::HTTPServer.new(
  Port: port,
  BindAddress: bind_addr,
  Logger: WEBrick::Log.new($stderr, WEBrick::Log::WARN),
  AccessLog: []
)

def authorize!(req, res, user, pass)
  return true if pass.empty?
  expected_user = user.empty? ? "rishabh" : user
  hdr = req["Authorization"].to_s
  if hdr.start_with?("Basic ")
    decoded = Base64.decode64(hdr.sub("Basic ", "")).force_encoding("UTF-8")
    u, p = decoded.split(":", 2)
    return true if u == expected_user && p == pass
  end
  res.status = 401
  res["WWW-Authenticate"] = 'Basic realm="Deltor Outreach CRM"'
  res.body = "Unauthorized"
  false
end

server.mount_proc "/" do |req, res|
  next unless authorize!(req, res, admin_user, admin_pass)
  path = req.path
  if path == "/" || path == "/index.html"
    res.content_type = "text/html; charset=utf-8"
    res.body = File.read(File.join(CRM_DIR, "index.html"))
  elsif path == "/data.js"
    res.content_type = "application/javascript; charset=utf-8"
    res.body = File.read(File.join(CRM_DIR, "data.js"))
  else
    res.status = 404
    res.body = "Not Found"
  end
end

server.mount_proc "/api/data" do |req, res|
  next unless authorize!(req, res, admin_user, admin_pass)
  res.content_type = "application/json; charset=utf-8"
  res.body = JSON.generate(fetch_all_data)
end

server.mount_proc "/api/leads" do |req, res|
  next unless authorize!(req, res, admin_user, admin_pass)
  res.content_type = "application/json; charset=utf-8"
  if req.request_method == "POST"
    payload = JSON.parse(req.body)
    batch_num = (payload.delete("batch_number") || 1).to_i
    tmp = Tempfile.new(["lead_import", ".json"])
    tmp.write(JSON.generate([payload]))
    tmp.close
    out, err, st = Open3.capture3("ruby", CRM_CLI, "import-leads", tmp.path, "--batch", batch_num.to_s)
    tmp.unlink
    res.status = st.success? ? 200 : 400
    res.body = st.success? ? out : JSON.generate({ error: err })
  else
    res.status = 405
    res.body = JSON.generate({ error: "Method not allowed" })
  end
end

server.mount_proc "/api/leads/update" do |req, res|
  next unless authorize!(req, res, admin_user, admin_pass)
  res.content_type = "application/json; charset=utf-8"
  if req.request_method == "POST"
    p = JSON.parse(req.body)
    args = ["ruby", CRM_CLI, "update-lead", "--email", p["email"].to_s]
    args += ["--status", p["status"].to_s] if p["status"]
    args += ["--next-action", p["next_action"].to_s] if p["next_action"]
    args += ["--notes", p["notes"].to_s] if p.key?("notes")
    out, err, st = Open3.capture3(*args)
    res.status = st.success? ? 200 : 400
    res.body = st.success? ? out : JSON.generate({ error: err })
  else
    res.status = 405
    res.body = JSON.generate({ error: "Method not allowed" })
  end
end

server.mount_proc "/api/deals/update" do |req, res|
  next unless authorize!(req, res, admin_user, admin_pass)
  res.content_type = "application/json; charset=utf-8"
  if req.request_method == "POST"
    p = JSON.parse(req.body)
    args = ["ruby", CRM_CLI, "update-deal", "--id", p["id"].to_s, "--stage", p["stage"].to_s]
    args += ["--value", p["value_usd"].to_s] if p["value_usd"]
    out, err, st = Open3.capture3(*args)
    res.status = st.success? ? 200 : 400
    res.body = st.success? ? out : JSON.generate({ error: err })
  else
    res.status = 405
    res.body = JSON.generate({ error: "Method not allowed" })
  end
end

server.mount_proc "/api/export.csv" do |req, res|
  next unless authorize!(req, res, admin_user, admin_pass)
  Open3.capture3("ruby", CRM_CLI, "export")
  res.content_type = "text/csv; charset=utf-8"
  res["Content-Disposition"] = 'attachment; filename="campaign_results.csv"'
  res.body = File.exist?(RESULTS_CSV) ? File.read(RESULTS_CSV) : ""
end

trap("INT") { server.shutdown }
trap("TERM") { server.shutdown }

puts "Deltor Outreach CRM running at http://127.0.0.1:#{port}"
server.start
