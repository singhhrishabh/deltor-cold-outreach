#!/usr/bin/env ruby
# frozen_string_literal: true

# Pre-Flight PF-1: SPF / DKIM / DMARC verification using native macOS `nslookup`.
# Usage: ruby scripts/dns_check.rb [domain1.com ...]

require "json"
require "open3"
require "fileutils"
require "time"

ROOT_DIR = File.expand_path("..", __dir__)
LOG_PATH = File.join(ROOT_DIR, "outreach", "pipeline.log")

def log_line(phase, step, status, msg)
  FileUtils.mkdir_p(File.dirname(LOG_PATH))
  ts = Time.now.utc.strftime("%Y-%m-%d %H:%M:%S UTC")
  line = "[#{ts}] [#{phase}] [#{step}] #{status.ljust(9)} #{msg}"
  puts line
  File.open(LOG_PATH, "a") { |f| f.puts(line) }
end

def lookup_txt(name)
  stdout, _stderr, _status = Open3.capture3("nslookup", "-type=TXT", name, "8.8.8.8")
  stdout.scan(/text\s*=\s*"([^"]+)"/).flatten
end

def check_spf(domain)
  records = lookup_txt(domain)
  spf = records.find { |r| r.include?("v=spf1") }
  spf ? [true, spf] : [false, "No SPF TXT record found"]
end

def check_dkim(domain)
  selectors = %w[zmail zoho default google selector1 selector2 k1]
  selectors.each do |sel|
    records = lookup_txt("#{sel}._domainkey.#{domain}")
    dkim = records.find { |r| r.include?("v=DKIM1") || r.include?("p=") }
    return [true, "#{sel}._domainkey -> #{dkim[0..70]}..."] if dkim
  end
  [false, "No DKIM TXT record found (checked: #{selectors.join(', ')})"]
end

def check_dmarc(domain)
  records = lookup_txt("_dmarc.#{domain}")
  dmarc = records.find { |r| r.include?("v=DMARC1") }
  dmarc ? [true, dmarc] : [false, "No DMARC TXT record found"]
end

domains = ARGV.empty? ? ["deltoraihq.com"] : ARGV.uniq
log_line("PRE-FLIGHT", "PF-1", "START", "DNS check started for #{domains.join(', ')}")

results = {}
all_pass = true

domains.each do |domain|
  spf_ok, spf_detail = check_spf(domain)
  dkim_ok, dkim_detail = check_dkim(domain)
  dmarc_ok, dmarc_detail = check_dmarc(domain)

  log_line(
    "PRE-FLIGHT", "PF-1", "PROGRESS",
    "SPF #{spf_ok ? 'PASS' : 'FAIL'} | DKIM #{dkim_ok ? 'PASS' : 'FAIL'} | DMARC #{dmarc_ok ? 'PASS' : 'FAIL'} for #{domain}"
  )

  unless spf_ok && dkim_ok && dmarc_ok
    all_pass = false
    log_line("PRE-FLIGHT", "PF-1", "ERROR", "DNS check failed for #{domain} — HALTED.")
  end

  results[domain] = {
    spf: { pass: spf_ok, detail: spf_detail },
    dkim: { pass: dkim_ok, detail: dkim_detail },
    dmarc: { pass: dmarc_ok, detail: dmarc_detail }
  }
end

if all_pass
  log_line("PRE-FLIGHT", "PF-1", "DONE", "All #{domains.size} domain(s) passed DNS checks.")
end

puts JSON.pretty_generate({ all_pass: all_pass, domains: results })
exit(all_pass ? 0 : 1)
