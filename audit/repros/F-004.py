#!/usr/bin/env python3
"""Repro F-004: Receipt batch rejects account UUID, double-counts replaced rows in headline/checks,
and accepts invalid calendar dates like 2026-02-31."""
import json, subprocess, sys, tempfile, time, uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
BIN = ROOT / ".build/debug/unifai-mcp"

now = time.time() - 978307200
acct_id = str(uuid.uuid4())
est_id = str(uuid.uuid4())
state = {
    "schemaVersion": 1, "displayCurrency": "USD", "repositories": [],
    "accounts": [{
        "id": acct_id, "integrationID": "x-api", "label": "Personal",
        "billingScope": "", "mode": "live", "createdAt": now - 86400 * 10,
    }],
    "payments": [{
        "id": est_id, "accountID": acct_id,
        "description": "X Developer Console top-up of at least 2.51 (detected)",
        "kind": "Credit top-up", "money": {"amount": 2.51, "currency": "USD"},
        "paidAt": now - 3600, "createdAt": now - 3600,
        "reference": "DETECTED-X-API-1", "estimated": True,
    }],
    "subscriptions": [],
}

today = time.strftime("%Y-%m-%d", time.localtime())

with tempfile.TemporaryDirectory(prefix="unifai-f004-") as tmp:
    (Path(tmp) / "state.json").write_text(json.dumps(state))
    csv_uuid = f"date,description,amount,currency,kind,account,account_label,reference\n{today},X Dev top-up,5.00,USD,top-up,{acct_id},Personal,INV-1\n"
    csv_replace = f"date,description,amount,currency,kind,account,account_label,reference\n{today},X Dev top-up,5.00,USD,top-up,x-api,Personal,INV-1\n"
    csv_bad_date = f"date,description,amount,currency,kind,account,account_label,reference\n2026-02-31,Feb 31st magic,5.00,USD,top-up,x-api,Personal,INV-2\n"
    msgs = [
        {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {
            "name": "propose_receipt_batch",
            "arguments": {"idempotency_key": "uuid-test", "source_agent": "bedrock", "csv": csv_uuid}
        }},
        {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {
            "name": "propose_receipt_batch",
            "arguments": {"idempotency_key": "replace-test", "source_agent": "bedrock", "csv": csv_replace}
        }},
        {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {
            "name": "propose_receipt_batch",
            "arguments": {"idempotency_key": "baddate-test", "source_agent": "bedrock", "csv": csv_bad_date}
        }},
    ]
    proc = subprocess.run([str(BIN), "--data-directory", tmp],
                          input="".join(json.dumps(m) + "\n" for m in msgs),
                          text=True, capture_output=True, check=True, timeout=15)
    replies = {r["id"]: r["result"] for r in map(json.loads, proc.stdout.splitlines())}

    failures = []
    if replies[1]["isError"]:
        failures.append(f"UUID rejected in account column: {replies[1]['content'][0]['text']}")
    r2 = replies[2].get("structuredContent", {})
    if r2.get("headline") != "Import 1 receipt":
        failures.append(f"1-row replacing 1 estimate double-counted in headline: headline={r2.get('headline')!r}, checks={r2.get('checks')}")
    if not replies[3]["isError"]:
        failures.append(f"Invalid calendar date 2026-02-31 silently accepted in CSV: {replies[3].get('structuredContent', {}).get('headline')!r}")

    if failures:
        print("CONFIRMED F-004:")
        for f in failures:
            print(" -", f)
        sys.exit(1)
    print("PASS (fixed)")
