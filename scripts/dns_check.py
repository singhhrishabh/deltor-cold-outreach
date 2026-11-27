#!/usr/bin/env python3
"""
Pre-Flight PF-1: SPF / DKIM / DMARC verification for sending domains.
Usage: python3 dns_check.py domain1.com [domain2.com ...]
       python3 dns_check.py   # defaults to deltoraihq.com
"""

import subprocess
import sys
import json
from datetime import datetime, timezone


def log(phase, step, status, msg):
    ts = datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M:%S UTC")
    print(f"[{ts}] [{phase}] [{step}] {status:<10} {msg}")


def dig_txt(name: str) -> list[str]:
    """Return all TXT records for `name`."""
    try:
        r = subprocess.run(
            ["dig", "+short", "TXT", name],
            capture_output=True, text=True, timeout=10,
        )
        return [line.strip().strip('"') for line in r.stdout.splitlines() if line.strip()]
    except Exception as e:
        return [f"ERROR: {e}"]


def check_spf(domain: str) -> tuple[bool, str]:
    records = dig_txt(domain)
    for r in records:
        if "v=spf1" in r:
            return True, r
    return False, "No SPF record found"


def check_dkim(domain: str, selectors=None) -> tuple[bool, str]:
    if selectors is None:
        # Common selectors for Zoho, Google, Microsoft
        selectors = ["zoho", "zmail", "google", "selector1", "selector2", "default", "k1"]
    for sel in selectors:
        name = f"{sel}._domainkey.{domain}"
        records = dig_txt(name)
        for r in records:
            if "v=DKIM1" in r or "p=" in r:
                return True, f"{sel}._domainkey → {r[:80]}..."
    return False, f"No DKIM record found (checked selectors: {', '.join(selectors)})"


def check_dmarc(domain: str) -> tuple[bool, str]:
    records = dig_txt(f"_dmarc.{domain}")
    for r in records:
        if "v=DMARC1" in r:
            return True, r
    return False, "No DMARC record found"


def main():
    domains = sys.argv[1:] if len(sys.argv) > 1 else ["deltoraihq.com"]
    domains = list(set(domains))  # deduplicate

    log("PRE-FLIGHT", "PF-1", "START", f"DNS check started for {len(domains)} domain(s): {', '.join(domains)}")

    results = {}
    all_pass = True

    for domain in domains:
        spf_ok, spf_detail = check_spf(domain)
        dkim_ok, dkim_detail = check_dkim(domain)
        dmarc_ok, dmarc_detail = check_dmarc(domain)

        spf_icon = "✅" if spf_ok else "❌"
        dkim_icon = "✅" if dkim_ok else "❌"
        dmarc_icon = "✅" if dmarc_ok else "❌"

        log("PRE-FLIGHT", "PF-1", "PROGRESS",
            f"SPF {spf_icon} DKIM {dkim_icon} DMARC {dmarc_icon} for {domain}")

        if not spf_ok:
            log("PRE-FLIGHT", "PF-1", "ERROR",
                f"SPF missing for {domain} — Add a TXT record: v=spf1 include:zoho.com ~all")
            all_pass = False
        if not dkim_ok:
            log("PRE-FLIGHT", "PF-1", "ERROR",
                f"DKIM missing for {domain} — Enable DKIM in Zoho Admin → Email Authentication → DKIM")
            all_pass = False
        if not dmarc_ok:
            log("PRE-FLIGHT", "PF-1", "ERROR",
                f"DMARC missing for {domain} — Add TXT at _dmarc.{domain}: v=DMARC1; p=none; rua=mailto:dmarc@{domain}")
            all_pass = False

        results[domain] = {
            "spf": {"pass": spf_ok, "detail": spf_detail},
            "dkim": {"pass": dkim_ok, "detail": dkim_detail},
            "dmarc": {"pass": dmarc_ok, "detail": dmarc_detail},
        }

    if all_pass:
        log("PRE-FLIGHT", "PF-1", "DONE", f"All {len(domains)} domain(s) passed DNS checks.")
    else:
        log("PRE-FLIGHT", "PF-1", "ERROR", "HALTED — fix DNS issues above before proceeding.")

    # Output JSON for programmatic consumption
    print("\n--- DNS CHECK RESULTS (JSON) ---")
    print(json.dumps({"all_pass": all_pass, "domains": results}, indent=2))
    return 0 if all_pass else 1


if __name__ == "__main__":
    sys.exit(main())
