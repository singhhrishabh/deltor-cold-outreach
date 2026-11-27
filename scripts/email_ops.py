#!/usr/bin/env python3
"""
Email Operations — Send emails via Zoho SMTP with proper threading headers.

Usage:
  # Send a single email
  python3 email_ops.py send \
    --from-email "rishabh@deltoraihq.com" \
    --from-pass "PASSWORD" \
    --to "jane@acme.com" \
    --subject "Quick question about Acme's expansion" \
    --body-file /path/to/body.txt \
    --from-name "Rishabh Singh"

  # Send a follow-up (threaded reply)
  python3 email_ops.py reply \
    --from-email "rishabh@deltoraihq.com" \
    --from-pass "PASSWORD" \
    --to "jane@acme.com" \
    --subject "Re: Quick question about Acme's expansion" \
    --body-file /path/to/reply_body.txt \
    --in-reply-to "<original-message-id>" \
    --references "<original-message-id>" \
    --from-name "Rishabh Singh"

  # Check for replies via IMAP
  python3 email_ops.py check-replies \
    --email "rishabh@deltoraihq.com" \
    --password "PASSWORD" \
    --since "2026-11-28"

Output: JSON with message_id, status, timestamp
"""

import argparse
import json
import smtplib
import ssl
import imaplib
import email as email_lib
from email.mime.text import MIMEText
from email.mime.multipart import MIMEMultipart
from email.utils import formataddr, make_msgid, formatdate
from datetime import datetime, timezone
import sys
import time
import random

SMTP_HOST = "smtp.zoho.com"
SMTP_PORT = 465
IMAP_HOST = "imap.zoho.com"
IMAP_PORT = 993

SIGNATURE = """
Rishabh Singh
Presales Specialist - Deltor AI
+971 567765297
www.deltorai.com"""


def log(phase, step, status, msg):
    ts = datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M:%S UTC")
    line = f"[{ts}] [{phase}] [{step}] {status:<10} {msg}"
    print(line)
    return line


def send_email(
    from_email: str,
    from_pass: str,
    to_email: str,
    subject: str,
    body: str,
    from_name: str = "Rishabh Singh",
    in_reply_to: str = None,
    references: str = None,
    mb_num: int = 1,
) -> dict:
    """Send an email via Zoho SMTP. Returns dict with message_id, status."""

    msg = MIMEMultipart("alternative")
    msg["From"] = formataddr((from_name, from_email))
    msg["To"] = to_email
    msg["Subject"] = subject
    msg["Date"] = formatdate(localtime=True)

    # Generate a unique Message-ID
    domain = from_email.split("@")[1]
    message_id = make_msgid(domain=domain)
    msg["Message-ID"] = message_id

    # Threading headers for follow-ups
    if in_reply_to:
        msg["In-Reply-To"] = in_reply_to
    if references:
        msg["References"] = references

    # Plain text body with signature
    full_body = body.rstrip() + "\n" + SIGNATURE
    msg.attach(MIMEText(full_body, "plain", "utf-8"))

    try:
        context = ssl.create_default_context()
        with smtplib.SMTP_SSL(SMTP_HOST, SMTP_PORT, context=context, timeout=30) as server:
            server.login(from_email, from_pass)
            server.send_message(msg)

        result = {
            "status": "sent",
            "message_id": message_id,
            "from": from_email,
            "to": to_email,
            "subject": subject,
            "timestamp": datetime.now(timezone.utc).isoformat(),
            "mailbox": mb_num,
        }
        log("PHASE-2", f"STEP-10", "SEND",
            f"[MB-{mb_num}] → {to_email} | Subject: \"{subject}\" | Status: sent")
        return result

    except smtplib.SMTPAuthenticationError as e:
        log("PHASE-2", "STEP-10", "ERROR",
            f"[MB-{mb_num}] Auth failed for {from_email}: {e}")
        return {"status": "auth_error", "error": str(e), "to": to_email}

    except Exception as e:
        log("PHASE-2", "STEP-10", "WARN",
            f"[MB-{mb_num}] → {to_email} FAILED: {e}. Will retry.")
        return {"status": "failed", "error": str(e), "to": to_email}


def check_replies(email_addr: str, password: str, since_date: str) -> list[dict]:
    """Check IMAP inbox for replies since a given date."""
    replies = []
    try:
        mail = imaplib.IMAP4_SSL(IMAP_HOST, IMAP_PORT)
        mail.login(email_addr, password)
        mail.select("INBOX")

        # Search for emails since the given date
        status, data = mail.search(None, f'(SINCE "{since_date}")')
        if status != "OK":
            return replies

        for num in data[0].split():
            status, msg_data = mail.fetch(num, "(RFC822)")
            if status != "OK":
                continue
            msg = email_lib.message_from_bytes(msg_data[0][1])
            replies.append({
                "from": msg.get("From", ""),
                "subject": msg.get("Subject", ""),
                "date": msg.get("Date", ""),
                "in_reply_to": msg.get("In-Reply-To", ""),
                "message_id": msg.get("Message-ID", ""),
            })

        mail.logout()
    except Exception as e:
        log("PHASE-2", "STEP-10", "ERROR", f"IMAP check failed for {email_addr}: {e}")

    return replies


def send_with_jitter(
    from_email, from_pass, to_email, subject, body,
    from_name="Rishabh Singh", in_reply_to=None, references=None,
    mb_num=1, jitter_min=55, jitter_max=75
):
    """Send email then wait a random jitter period (55-75s default)."""
    result = send_email(
        from_email, from_pass, to_email, subject, body,
        from_name, in_reply_to, references, mb_num,
    )
    jitter = random.randint(jitter_min, jitter_max)
    log("PHASE-2", "STEP-10", "PROGRESS",
        f"[MB-{mb_num}] ⏱ Jitter: {jitter}s before next send")
    time.sleep(jitter)
    return result


def main():
    parser = argparse.ArgumentParser(description="Email operations for cold outreach")
    sub = parser.add_subparsers(dest="command")

    # send command
    send_p = sub.add_parser("send")
    send_p.add_argument("--from-email", required=True)
    send_p.add_argument("--from-pass", required=True)
    send_p.add_argument("--to", required=True)
    send_p.add_argument("--subject", required=True)
    send_p.add_argument("--body", default=None)
    send_p.add_argument("--body-file", default=None)
    send_p.add_argument("--from-name", default="Rishabh Singh")
    send_p.add_argument("--in-reply-to", default=None)
    send_p.add_argument("--references", default=None)
    send_p.add_argument("--mb-num", type=int, default=1)

    # reply command (same as send but requires threading headers)
    reply_p = sub.add_parser("reply")
    reply_p.add_argument("--from-email", required=True)
    reply_p.add_argument("--from-pass", required=True)
    reply_p.add_argument("--to", required=True)
    reply_p.add_argument("--subject", required=True)
    reply_p.add_argument("--body", default=None)
    reply_p.add_argument("--body-file", default=None)
    reply_p.add_argument("--from-name", default="Rishabh Singh")
    reply_p.add_argument("--in-reply-to", required=True)
    reply_p.add_argument("--references", required=True)
    reply_p.add_argument("--mb-num", type=int, default=1)

    # check-replies command
    check_p = sub.add_parser("check-replies")
    check_p.add_argument("--email", required=True)
    check_p.add_argument("--password", required=True)
    check_p.add_argument("--since", required=True, help="Date string e.g. 28-Nov-2026")

    args = parser.parse_args()

    if args.command in ("send", "reply"):
        body = args.body
        if args.body_file:
            with open(args.body_file, "r") as f:
                body = f.read()
        if not body:
            print("ERROR: --body or --body-file required")
            sys.exit(1)

        result = send_email(
            from_email=args.from_email,
            from_pass=args.from_pass,
            to_email=args.to,
            subject=args.subject,
            body=body,
            from_name=args.from_name,
            in_reply_to=getattr(args, "in_reply_to", None),
            references=getattr(args, "references", None),
            mb_num=args.mb_num,
        )
        print(json.dumps(result, indent=2))

    elif args.command == "check-replies":
        replies = check_replies(args.email, args.password, args.since)
        print(json.dumps(replies, indent=2))

    else:
        parser.print_help()


if __name__ == "__main__":
    main()
