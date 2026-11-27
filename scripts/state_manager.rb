#!/usr/bin/env ruby
# frozen_string_literal: true

# 3-Week Strategy State Manager (300 New Leads + 2 Follow-Ups)
#
# Weekly & 3-Week Pattern (Mon-Sat active, Sun OFF, 50 emails/day = 10/mailbox):
#   Week 1:
#     Mon (1) -> Batch 1: 50 NEW leads -> Email #1
#     Tue (2) -> Batch 2: 50 NEW leads -> Email #1
#     Wed (3) -> Batch 3: 50 NEW leads -> Email #1  (150 leads)
#     Thu (4) -> Follow-up #1 for Batch 1 (50 emails, same thread)
#     Fri (5) -> Follow-up #1 for Batch 2 (50 emails, same thread)
#     Sat (6) -> Follow-up #1 for Batch 3 (50 emails, same thread)
#     Sun (7) -> OFF
#   Week 2:
#     Mon (1) -> Batch 4: 50 NEW leads -> Email #1
#     Tue (2) -> Batch 5: 50 NEW leads -> Email #1
#     Wed (3) -> Batch 6: 50 NEW leads -> Email #1  (300 leads total!)
#     Thu (4) -> Follow-up #1 for Batch 4 (50 emails, same thread)
#     Fri (5) -> Follow-up #1 for Batch 5 (50 emails, same thread)
#     Sat (6) -> Follow-up #1 for Batch 6 (50 emails, same thread)
#     Sun (7) -> OFF
#   Week 3:
#     Mon (1) -> Follow-up #2 for Batch 1 (Week 1 Mon, 50 emails, same thread)
#     Tue (2) -> Follow-up #2 for Batch 2 (Week 1 Tue, 50 emails, same thread)
#     Wed (3) -> Follow-up #2 for Batch 3 (Week 1 Wed, 50 emails, same thread)
#     Thu (4) -> Follow-up #2 for Batch 4 (Week 2 Mon, 50 emails, same thread)
#     Fri (5) -> Follow-up #2 for Batch 5 (Week 2 Tue, 50 emails, same thread)
#     Sat (6) -> Follow-up #2 for Batch 6 (Week 2 Wed, 50 emails, same thread)
#     Sun (7) -> OFF

require "json"
require "open3"
require "optparse"
require "time"

ROOT_DIR = File.expand_path("..", __dir__)
CRM_CLI = File.join(ROOT_DIR, "scripts", "crm_cli.rb")
DB_PATH = File.join(ROOT_DIR, "crm", "outreach_crm.db")

def ensure_crm!
  Open3.capture3("ruby", CRM_CLI, "init") unless File.exist?(DB_PATH)
end

def query_json(sql)
  stdout, stderr, status = Open3.capture3("sqlite3", "-json", DB_PATH, stdin_data: sql)
  abort("SQLite error: #{stderr}") unless status.success?
  stdout.strip.empty? ? [] : JSON.parse(stdout)
end

def run_sql(sql)
  _out, stderr, status = Open3.capture3("sqlite3", DB_PATH, stdin_data: sql)
  abort("SQLite error: #{stderr}") unless status.success?
end

def cmd_today(date_override = nil)
  ensure_crm!
  now = date_override ? Time.parse(date_override) : Time.now
  wday = now.wday == 0 ? 7 : now.wday # Mon=1 .. Sun=7
  day_name = %w[Mon Tue Wed Thu Fri Sat Sun][wday - 1]
  today_str = now.strftime("%Y-%m-%d")

  batches = query_json("SELECT * FROM batches ORDER BY batch_number ASC;")
  total_leads = query_json("SELECT COUNT(*) AS c FROM leads;").first["c"].to_i

  result = {
    date: today_str,
    weekday: wday,
    day_name: day_name,
    total_leads_in_crm: total_leads,
    target_leads: 300,
    batches_created: batches.size,
    actions: []
  }

  if wday == 7
    result[:phase] = "OFF"
    result[:actions] << { type: "OFF", reason: "Sunday — rest day, no emails sent." }
    puts JSON.pretty_generate(result)
    return
  end

  # Check if all 6 batches exist and all FU1 & FU2 are done
  if batches.size >= 6 && batches.all? { |b| b["fu1_sent"].to_i == 1 && b["fu2_sent"].to_i == 1 }
    result[:phase] = "COMPLETED"
    result[:actions] << { type: "CAMPAIGN_COMPLETE", reason: "All 300 leads across 6 batches received Email #1, Follow-up #1, and Follow-up #2." }
    puts JSON.pretty_generate(result)
    return
  end

  if wday <= 3 # Mon, Tue, Wed
    pending_new = batches.find { |b| b["email1_sent"].to_i == 0 }
    if pending_new
      bnum = pending_new["batch_number"].to_i
      wnum = pending_new["week_number"].to_i
      result[:phase] = "WEEK_#{wnum}_NEW_LEADS"
      result[:actions] << {
        type: "NEW_LEADS",
        batch_number: bnum,
        week_number: wnum,
        count: 50,
        description: "Continue Batch #{bnum}/6 (Week #{wnum}) pending Email #1 sends across remaining regions."
      }
    elsif batches.size < 6
      # Week 1 (batches 1-3) or Week 2 (batches 4-6): New 50 leads
      next_batch = batches.size + 1
      week_num = next_batch <= 3 ? 1 : 2
      result[:phase] = "WEEK_#{week_num}_NEW_LEADS"
      result[:actions] << {
        type: "NEW_LEADS",
        batch_number: next_batch,
        week_number: week_num,
        count: 50,
        description: "Find 50 new leads (Batch #{next_batch}/6, Week #{week_num}) across Real Estate & Law Firms, import to CRM, and send Email #1 (10/mailbox)."
      }
    else
      # Week 3 Mon-Wed: Follow-up #2 for Week 1 batches (1, 2, 3)
      pending_w1 = batches.select { |b| b["batch_number"].to_i <= 3 && b["fu2_sent"].to_i == 0 }
      if pending_w1.any?
        target = pending_w1.find { |b| b["batch_number"].to_i == wday } || pending_w1.first
        result[:phase] = "WEEK_3_FOLLOW_UP_2"
        result[:actions] << {
          type: "FOLLOW_UP_2",
          batch_number: target["batch_number"].to_i,
          for_batch_date: target["batch_date"],
          description: "Week 3 (Day #{wday}): Send Follow-up #2 in same thread for Week 1 Batch #{target['batch_number']} (#{target['batch_date']})."
        }
      else
        result[:phase] = "WAITING"
        result[:actions] << { type: "NONE", reason: "Week 1 Follow-up #2 batches already completed; Week 2 Follow-up #2 runs Thu–Sat." }
      end
    end
  else # Thu (4), Fri (5), Sat (6)
    # First check if any current-week batches still need Follow-up #1 (within-week follow-up!)
    pending_fu1 = batches.select { |b| b["fu1_sent"].to_i == 0 }
    if pending_fu1.any?
      # Match Thu->1st batch of week, Fri->2nd, Sat->3rd, or fallback to earliest pending
      target_num = (batches.size <= 3) ? (wday - 3) : (wday - 3 + 3)
      target = pending_fu1.find { |b| b["batch_number"].to_i == target_num } || pending_fu1.first
      result[:phase] = "WEEK_#{target['week_number']}_FOLLOW_UP_1"
      result[:actions] << {
        type: "FOLLOW_UP_1",
        batch_number: target["batch_number"].to_i,
        for_batch_date: target["batch_date"],
        description: "Send Follow-up #1 (within-week) in same thread for Batch #{target['batch_number']} (#{target['batch_date']})."
      }
    elsif batches.size >= 6
      # Week 3 Thu-Sat: Follow-up #2 for Week 2 batches (4, 5, 6)
      pending_w2 = batches.select { |b| b["batch_number"].to_i >= 4 && b["fu2_sent"].to_i == 0 }
      if pending_w2.any?
        target = pending_w2.find { |b| b["batch_number"].to_i == wday } || pending_w2.first
        result[:phase] = "WEEK_3_FOLLOW_UP_2"
        result[:actions] << {
          type: "FOLLOW_UP_2",
          batch_number: target["batch_number"].to_i,
          for_batch_date: target["batch_date"],
          description: "Week 3 (Day #{wday}): Send Follow-up #2 in same thread for Week 2 Batch #{target['batch_number']} (#{target['batch_date']})."
        }
      else
        result[:phase] = "COMPLETED"
        result[:actions] << { type: "CAMPAIGN_COMPLETE", reason: "All batches completed!" }
      end
    else
      result[:phase] = "WAITING"
      result[:actions] << { type: "NONE", reason: "No Week 1/2 batches pending Follow-up #1 yet. Next new-lead batch runs Mon–Wed." }
    end
  end

  puts JSON.pretty_generate(result)
end

def cmd_mark_batch(batch_num, field)
  ensure_crm!
  ts = Time.now.utc.strftime("%Y-%m-%dT%H:%M:%SZ")
  case field
  when "email1"
    run_sql("UPDATE batches SET email1_sent = 1 WHERE batch_number = #{batch_num};")
  when "fu1"
    run_sql("UPDATE batches SET fu1_sent = 1, fu1_sent_at = '#{ts}' WHERE batch_number = #{batch_num};")
  when "fu2"
    run_sql("UPDATE batches SET fu2_sent = 1, fu2_sent_at = '#{ts}' WHERE batch_number = #{batch_num};")
  else
    abort("Field must be email1, fu1, or fu2")
  end
  Open3.capture3("ruby", CRM_CLI, "export")
  puts JSON.pretty_generate({ status: "marked_done", batch_number: batch_num, field: field, timestamp: ts })
end

cmd = ARGV.shift
case cmd
when "today"
  date_override = nil
  OptionParser.new { |o| o.on("--date D") { |v| date_override = v } }.parse!(ARGV)
  cmd_today(date_override)
when "mark-done"
  batch_num = (ARGV.shift or abort("Usage: state_manager.rb mark-done <1..6> <email1|fu1|fu2>")).to_i
  field = ARGV.shift or abort("Usage: state_manager.rb mark-done <1..6> <email1|fu1|fu2>")
  cmd_mark_batch(batch_num, field)
else
  warn "Usage: ruby scripts/state_manager.rb [today [--date YYYY-MM-DD] | mark-done <batch 1..6> <email1|fu1|fu2>]"
  exit 1
end
