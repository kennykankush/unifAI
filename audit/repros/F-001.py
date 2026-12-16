#!/usr/bin/env python3
"""Repro F-001: get_renewals, get_account_details, get_payment, get_spending omit scheduleID;
get_renewals hides paused/cancelled schedules."""
import json, subprocess, sys, tempfile, time, uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
BIN = ROOT / ".build/debug/unifai-mcp"

now = time.time() - 978307200
acct_id = str(uuid.uuid4()).upper()
active_sub_id = str(uuid.uuid4()).upper()
paused_sub_id = str(uuid.uuid4()).upper()
auto_pay_id = str(uuid.uuid4()).upper()

state = {
    "schemaVersion": 1, "displayCurrency": "SGD", "repositories": [],
    "accounts": [{
        "id": acct_id, "integrationID": "gemini-consumer", "label": "Personal",
        "billingScope": "", "mode": "manual", "createdAt": now - 86400 * 30,
    }],
    "payments": [{
        "id": auto_pay_id, "accountID": acct_id, "description": "Google AI",
        "kind": "Subscription payment", "money": {"amount": 140, "currency": "SGD"},
        "paidAt": now - 86400 * 10, "createdAt": now - 86400 * 10,
        "reference": "auto-google", "scheduleID": active_sub_id,
    }],
    "subscriptions": [
        {
            "id": active_sub_id, "accountID": acct_id, "name": "Google AI Ultra",
            "price": {"amount": 289, "currency": "SGD"}, "cadence": "Monthly",
            "nextRenewal": now + 86400 * 45, "createdAt": now - 86400 * 30,
            "status": "Active", "autoRecord": False,
        },
        {
            "id": paused_sub_id, "accountID": acct_id, "name": "Legacy Plan",
            "price": {"amount": 20, "currency": "USD"}, "cadence": "Monthly",
            "nextRenewal": now + 86400 * 10, "createdAt": now - 86400 * 60,
            "status": "Paused", "pausedAt": now - 86400 * 5, "autoRecord": False,
        },
    ],
}

with tempfile.TemporaryDirectory(prefix="unifai-f001-") as tmp:
    (Path(tmp) / "state.json").write_text(json.dumps(state))
    msgs = [
        {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "get_renewals", "arguments": {}}},
        {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "get_account_details", "arguments": {"account_id": acct_id}}},
        {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "get_payment", "arguments": {"payment_id": auto_pay_id}}},
        {"jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": {"name": "get_workspace", "arguments": {}}},
    ]
    proc = subprocess.run([str(BIN), "--data-directory", tmp],
                          input="".join(json.dumps(m) + "\n" for m in msgs),
                          text=True, capture_output=True, check=True, timeout=15)
    replies = {r["id"]: r["result"]["structuredContent"] for r in map(json.loads, proc.stdout.splitlines())}

    renewals = replies[1]["items"]
    acct_renewals = replies[2]["renewals"]
    payment = replies[3]
    workspace = replies[4]

    failures = []
    if len(renewals) != 2:
        failures.append(f"get_renewals hid paused schedule: returned {len(renewals)} item(s) instead of 2")
    if active_sub_id not in json.dumps(renewals):
        failures.append(f"get_renewals omitted active scheduleID; keys={list(renewals[0].keys()) if renewals else []}")
    if paused_sub_id not in json.dumps(renewals):
        failures.append("get_renewals omitted paused scheduleID")
    if active_sub_id not in json.dumps(acct_renewals):
        failures.append("get_account_details.renewals omitted scheduleID")
    if active_sub_id not in json.dumps(payment):
        failures.append(f"get_payment omitted scheduleID; keys={sorted(payment.keys())}")
    if paused_sub_id not in json.dumps(workspace["subscriptions"]):
        failures.append("paused_sub_id unreachable in get_workspace.subscriptions")

    if failures:
        print("CONFIRMED F-001:")
        for f in failures:
            print(" -", f)
        sys.exit(1)
    print("PASS (fixed)")
