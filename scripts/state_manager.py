#!/usr/bin/env python3
"""
State Manager — Tracks weekly outreach cycle and determines today's action.

Weekly Pattern:
  Mon (1): New 50 leads → Email #1
  Tue (2): New 50 leads → Email #1
  Wed (3): New 50 leads → Email #1
  Thu (4): Follow-up #1 for Mon's leads
  Fri (5): Follow-up #1 for Tue's leads
  Sat (6): Follow-up #1 for Wed's leads
  Sun (0): OFF

Plus rolling follow-ups from previous weeks:
  - FU2 (Day 7): Thu also sends FU2 for leads from LAST week's Mon
  - FU3 (Day 14): Thu also sends FU3 for leads from 2 weeks ago Mon
  etc.

Usage:
  python3 state_manager.py today          # What should today's run do?
  python3 state_manager.py record-batch   # Record a new batch of leads sent today
  python3 state_manager.py pending-fus    # List all pending follow-ups due today
  python3 state_manager.py mark-fu-done <batch_id> <fu_num>  # Mark a follow-up as sent

State file: ./outreach/state.json
"""

import json
import sys
import os
from datetime import datetime, timezone, timedelta

STATE_FILE = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                          "outreach", "state.json")


def load_state() -> dict:
    if os.path.exists(STATE_FILE):
        with open(STATE_FILE, "r") as f:
            return json.load(f)
    return {"batches": [], "total_sent": 0, "total_bounced": 0, "last_run": None}


def save_state(state: dict):
    os.makedirs(os.path.dirname(STATE_FILE), exist_ok=True)
    with open(STATE_FILE, "w") as f:
        json.dump(state, f, indent=2, default=str)


def today_action():
    """Determine what today's run should do."""
    now = datetime.now(timezone.utc)
    weekday = now.isoweekday()  # Mon=1 .. Sun=7
    today_str = now.strftime("%Y-%m-%d")
    state = load_state()

    result = {
        "date": today_str,
        "weekday": weekday,
        "day_name": ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"][weekday - 1],
        "actions": [],
    }

    if weekday == 7:  # Sunday
        result["actions"].append({"type": "OFF", "reason": "Sunday — no emails."})
        print(json.dumps(result, indent=2))
        return

    if weekday in (1, 2, 3):  # Mon, Tue, Wed → New leads
        result["actions"].append({
            "type": "NEW_LEADS",
            "count": 50,
            "description": f"Find 50 new leads and send Email #1 (split 10/mailbox).",
        })

    if weekday in (4, 5, 6):  # Thu, Fri, Sat → Follow-ups
        # Map: Thu→Mon (3 days ago), Fri→Tue (3 days ago), Sat→Wed (3 days ago)
        fu1_target_date = (now - timedelta(days=3)).strftime("%Y-%m-%d")
        result["actions"].append({
            "type": "FOLLOW_UP_1",
            "for_batch_date": fu1_target_date,
            "description": f"Send Follow-up #1 for leads from {fu1_target_date} (3 days ago).",
        })

    # Check for FU2 (Day 7) and FU3 (Day 14) from previous weeks
    for batch in state.get("batches", []):
        batch_date = datetime.strptime(batch["date"], "%Y-%m-%d").replace(tzinfo=timezone.utc)
        days_since = (now - batch_date).days

        if days_since == 7 and not batch.get("fu2_sent", False):
            result["actions"].append({
                "type": "FOLLOW_UP_2",
                "for_batch_date": batch["date"],
                "batch_id": batch["id"],
                "description": f"Send Follow-up #2 for leads from {batch['date']} (7 days ago).",
            })

        if days_since == 14 and not batch.get("fu3_sent", False):
            result["actions"].append({
                "type": "FOLLOW_UP_3",
                "for_batch_date": batch["date"],
                "batch_id": batch["id"],
                "description": f"Send Follow-up #3 for leads from {batch['date']} (14 days ago).",
            })

    if not result["actions"]:
        result["actions"].append({"type": "NONE", "reason": "No pending actions today."})

    print(json.dumps(result, indent=2))


def record_batch():
    """Record that a new batch of leads was sent today."""
    state = load_state()
    now = datetime.now(timezone.utc)
    batch_id = f"batch_{now.strftime('%Y%m%d_%H%M%S')}"

    batch = {
        "id": batch_id,
        "date": now.strftime("%Y-%m-%d"),
        "day_name": ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"][now.isoweekday() - 1],
        "leads_count": 50,
        "email1_sent": True,
        "fu1_sent": False,
        "fu1_due": (now + timedelta(days=3)).strftime("%Y-%m-%d"),
        "fu2_sent": False,
        "fu2_due": (now + timedelta(days=7)).strftime("%Y-%m-%d"),
        "fu3_sent": False,
        "fu3_due": (now + timedelta(days=14)).strftime("%Y-%m-%d"),
        "created_at": now.isoformat(),
    }

    state["batches"].append(batch)
    state["total_sent"] = state.get("total_sent", 0) + 50
    state["last_run"] = now.isoformat()
    save_state(state)
    print(json.dumps({"status": "recorded", "batch": batch}, indent=2))


def pending_fus():
    """List all pending follow-ups."""
    state = load_state()
    now = datetime.now(timezone.utc)
    pending = []

    for batch in state.get("batches", []):
        batch_date = datetime.strptime(batch["date"], "%Y-%m-%d").replace(tzinfo=timezone.utc)
        days_since = (now - batch_date).days

        if days_since >= 3 and not batch.get("fu1_sent", False):
            pending.append({"batch_id": batch["id"], "batch_date": batch["date"],
                            "fu_num": 1, "days_since": days_since})
        if days_since >= 7 and not batch.get("fu2_sent", False):
            pending.append({"batch_id": batch["id"], "batch_date": batch["date"],
                            "fu_num": 2, "days_since": days_since})
        if days_since >= 14 and not batch.get("fu3_sent", False):
            pending.append({"batch_id": batch["id"], "batch_date": batch["date"],
                            "fu_num": 3, "days_since": days_since})

    print(json.dumps({"pending_followups": pending, "count": len(pending)}, indent=2))


def mark_fu_done(batch_id: str, fu_num: int):
    """Mark a follow-up as sent for a batch."""
    state = load_state()
    for batch in state.get("batches", []):
        if batch["id"] == batch_id:
            batch[f"fu{fu_num}_sent"] = True
            batch[f"fu{fu_num}_sent_at"] = datetime.now(timezone.utc).isoformat()
            save_state(state)
            print(json.dumps({"status": "marked_done", "batch_id": batch_id,
                              "fu_num": fu_num}, indent=2))
            return
    print(json.dumps({"status": "error", "message": f"Batch {batch_id} not found"}))


def main():
    if len(sys.argv) < 2:
        print("Usage: state_manager.py [today|record-batch|pending-fus|mark-fu-done]")
        sys.exit(1)

    cmd = sys.argv[1]
    if cmd == "today":
        today_action()
    elif cmd == "record-batch":
        record_batch()
    elif cmd == "pending-fus":
        pending_fus()
    elif cmd == "mark-fu-done":
        if len(sys.argv) < 4:
            print("Usage: state_manager.py mark-fu-done <batch_id> <fu_num>")
            sys.exit(1)
        mark_fu_done(sys.argv[2], int(sys.argv[3]))
    else:
        print(f"Unknown command: {cmd}")
        sys.exit(1)


if __name__ == "__main__":
    main()
