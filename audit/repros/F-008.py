#!/usr/bin/env python3
"""Repro F-008: Core MCP tools in main.swift skip strict date validation, coerce booleans to ints,
and ignore unknown properties despite additionalProperties:false."""
import json, subprocess, sys, tempfile, time, uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
BIN = ROOT / ".build/debug/unifai-mcp"

now = time.time() - 978307200
acct_id = str(uuid.uuid4())
state = {
    "schemaVersion": 1, "displayCurrency": "USD", "repositories": [],
    "accounts": [{
        "id": acct_id, "integrationID": "x-api", "label": "Personal",
        "billingScope": "", "mode": "manual", "createdAt": now - 86400 * 10,
    }],
    "payments": [
        {"id": str(uuid.uuid4()), "accountID": acct_id, "description": "P1", "kind": "Credit top-up",
         "money": {"amount": 10, "currency": "USD"}, "paidAt": now - 7200, "createdAt": now - 7200, "reference": ""},
        {"id": str(uuid.uuid4()), "accountID": acct_id, "description": "P2", "kind": "Credit top-up",
         "money": {"amount": 20, "currency": "USD"}, "paidAt": now - 3600, "createdAt": now - 3600, "reference": ""},
    ],
    "subscriptions": [{
        "id": str(uuid.uuid4()), "accountID": acct_id, "name": "Plan",
        "price": {"amount": 20, "currency": "USD"}, "cadence": "Monthly",
        "nextRenewal": now + 86400 * 10, "createdAt": now - 86400,
    }],
}

with tempfile.TemporaryDirectory(prefix="unifai-f008-") as tmp:
    (Path(tmp) / "state.json").write_text(json.dumps(state))
    msgs = [
        {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "get_spending_breakdown", "arguments": {"since": "2026-02-30"}}},
        {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "get_spending_breakdown", "arguments": {"limit": True}}},
        {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "get_renewals", "arguments": {"within_days": True}}},
        {"jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": {"name": "get_workspace", "arguments": {"unknown_param": "evil"}}},
        {"jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": {"name": "get_timeline", "arguments": {"since": "2026-02-30", "limit": False}}},
    ]
    proc = subprocess.run([str(BIN), "--data-directory", tmp],
                          input="".join(json.dumps(m) + "\n" for m in msgs),
                          text=True, capture_output=True, check=True, timeout=15)
    replies = {r["id"]: r["result"] for r in map(json.loads, proc.stdout.splitlines())}

    failures = []
    if not replies[1]["isError"]:
        failures.append(f"get_spending accepted invalid calendar date 2026-02-30 -> since={replies[1]['structuredContent'].get('since')}")
    if not replies[2]["isError"]:
        failures.append(f"get_spending coerced limit:true to 1 -> returned {len(replies[2]['structuredContent'].get('payments', []))} payment(s)")
    if not replies[3]["isError"]:
        failures.append(f"get_renewals coerced within_days:true to 1 -> returned {len(replies[3]['structuredContent'].get('items', []))} item(s)")
    if not replies[4]["isError"]:
        failures.append("get_overview silently ignored unknown_param despite additionalProperties:false")
    if not replies[5]["isError"]:
        failures.append("get_timeline accepted invalid date 2026-02-30 and limit:false")

    if failures:
        print("CONFIRMED F-008:")
        for f in failures:
            print(" -", f)
        sys.exit(1)
    print("PASS (fixed)")
