#!/usr/bin/env python3
"""Exercise the real unifai-mcp v0.5.0 executable against disposable data; no provider access."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import uuid


def main():
    binary = Path(sys.argv[1] if len(sys.argv) > 1 else ".build/debug/unifai-mcp").resolve()
    now = time.time() - 978307200  # Foundation's reference date.
    account_id, payment_id, sub_id = str(uuid.uuid4()).upper(), str(uuid.uuid4()).upper(), str(uuid.uuid4()).upper()
    paused_sub_id = str(uuid.uuid4()).upper()
    state = {
        "schemaVersion": 1, "displayCurrency": "USD", "repositories": [],
        "accounts": [{
            "id": account_id, "integrationID": "deepseek", "label": "Synthetic",
            "billingScope": "Synthetic", "mode": "live", "createdAt": now - 7200,
            "snapshot": {
                "balances": [{"amount": 13.43, "currency": "USD"}],
                "details": [], "reportedConsumption": [], "observedAt": now,
                "source": "https://example.invalid", "coverage": "Synthetic only",
            },
        }],
        "payments": [{
            "id": payment_id, "accountID": account_id, "description": "Synthetic top-up",
            "kind": "Credit top-up", "money": {"amount": 10, "currency": "USD"},
            "paidAt": now - 3600, "createdAt": now - 3600, "reference": "SYNTHETIC-1", "estimated": True,
        }],
        "subscriptions": [
            {
                "id": sub_id, "accountID": account_id, "name": "Synthetic monthly plan",
                "price": {"amount": 20, "currency": "USD"}, "cadence": "Monthly",
                "nextRenewal": now + 86400, "createdAt": now - 7200, "status": "Active",
            },
            {
                "id": paused_sub_id, "accountID": account_id, "name": "Synthetic paused plan",
                "price": {"amount": 15, "currency": "USD"}, "cadence": "Monthly",
                "nextRenewal": now + 86400 * 10, "createdAt": now - 86400 * 30,
                "status": "Paused", "pausedAt": now - 86400,
            },
        ],
    }
    with tempfile.TemporaryDirectory(prefix="unifai-mcp-check-") as directory:
        root = Path(directory)
        source = root / "state.json"
        source.write_text(json.dumps(state))
        initial = hashlib.sha256(source.read_bytes()).hexdigest()

        def exchange(messages):
            process = subprocess.run(
                [str(binary), "--data-directory", directory],
                input="".join(json.dumps(message) + "\n" for message in messages),
                text=True, capture_output=True, timeout=15, check=True,
            )
            assert not process.stderr, process.stderr
            replies = [json.loads(line) for line in process.stdout.splitlines()]
            return {reply["id"]: reply for reply in replies}

        discovery = exchange([
            {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-11-25"}},
            {"jsonrpc": "2.0", "method": "notifications/initialized"},
            {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
        ])
        assert discovery[1]["result"]["protocolVersion"] == "2025-11-25"
        assert discovery[1]["result"]["serverInfo"]["version"] == "0.5.0"
        tools = discovery[2]["result"]["tools"]
        assert len(tools) == 19, f"expected 19 tools, got {len(tools)}: {[t['name'] for t in tools]}"
        read_tools = [t for t in tools if t["annotations"].get("readOnlyHint") is True]
        proposal_tools = [t for t in tools if t["annotations"].get("readOnlyHint") is False]
        assert len(read_tools) == 11, f"expected 11 read tools, got {len(read_tools)}"
        assert len(proposal_tools) == 8, f"expected 8 proposal tools, got {len(proposal_tools)}"
        assert all(t["annotations"].get("destructiveHint") is False for t in proposal_tools)
        assert all(t["annotations"].get("idempotentHint") is True for t in proposal_tools)
        assert all(t["annotations"].get("openWorldHint") is False for t in tools)

        # Call every read tool + strict validation negative checks (F-008)
        requests, names = [], {}
        for index, tool in enumerate(read_tools, 10):
            name = tool["name"]
            names[name] = index
            arguments = {}
            if name == "get_account_details":
                arguments["account"] = "deepseek:synthetic"  # Canonical handle resolution!
            if name == "get_payment":
                arguments["payment_id"] = payment_id
            requests.append({"jsonrpc": "2.0", "id": index, "method": "tools/call", "params": {"name": name, "arguments": arguments}})
        requests += [
            {"jsonrpc": "2.0", "id": 90, "method": "tools/call", "params": {"name": "get_spending_breakdown", "arguments": {"limit": True}}},
            {"jsonrpc": "2.0", "id": 91, "method": "tools/call", "params": {"name": "delete_payment", "arguments": {}}},
            {"jsonrpc": "2.0", "id": 92, "method": "tools/call", "params": {"name": "get_renewals", "arguments": {"within_days": True}}},
            {"jsonrpc": "2.0", "id": 93, "method": "tools/call", "params": {"name": "get_workspace", "arguments": {"unknown_param": "evil"}}},
            {"jsonrpc": "2.0", "id": 94, "method": "tools/call", "params": {"name": "get_timeline", "arguments": {"since": "2026-02-30"}}},
        ]
        replies = exchange(requests)
        for name, index in names.items():
            result = replies[index]["result"]
            assert result["isError"] is False, (name, result)
            assert isinstance(result.get("structuredContent"), dict), f"{name} structuredContent must be object"

        ws = replies[names["get_workspace"]]["result"]["structuredContent"]
        assert ws["ledgerStateHash"]
        assert len(ws["wallets"]) == 1 and ws["wallets"][0]["handle"] == "deepseek:synthetic"
        assert len(ws["subscriptions"]) == 2
        assert sub_id in json.dumps(ws["subscriptions"]) and paused_sub_id in json.dumps(ws["subscriptions"])

        renewals = replies[names["get_renewals"]]["result"]["structuredContent"]
        assert renewals["count"] == 2 and sub_id in json.dumps(renewals["items"]) and paused_sub_id in json.dumps(renewals["items"])

        breakdown = replies[names["get_spending_breakdown"]]["result"]["structuredContent"]["breakdown"]
        assert breakdown["total"]["amount"] == 10
        assert breakdown["estimatedPayments"]["amount"] == 10
        assert replies[names["get_payment"]]["result"]["structuredContent"]["status"] == "estimate"
        assert replies[names["get_monthly_close"]]["result"]["structuredContent"]["unconfirmedTotal"] == 1
        assert replies[names["list_catalogue"]]["result"]["structuredContent"]["total"] > 10
        assert replies[90]["result"]["isError"] is True
        assert replies[91]["error"]["code"] == -32602
        assert replies[92]["result"]["isError"] is True
        assert replies[93]["result"]["isError"] is True
        assert replies[94]["result"]["isError"] is True
        assert hashlib.sha256(source.read_bytes()).hexdigest() == initial
        assert sorted(path.name for path in root.iterdir()) == ["state.json"]

        # Exercise additive proposal outbox: dry_run, enqueue, identical retry dedup, different payload conflict (F-009),
        # atomic stage_changeset, list_proposals, and append-only withdraw_proposal.
        prop_args = {
            "idempotency_key": "check-mcp-topup-1",
            "source_agent": "antigravity",
            "account": "deepseek:synthetic",
            "description": "Synthetic API top-up",
            "kind": "top_up",
            "amount": 15,
            "currency": "USD",
            "base_ledger_hash": ws["ledgerStateHash"],
        }
        prop_replies = exchange([
            {"jsonrpc": "2.0", "id": 199, "method": "tools/call", "params": {"name": "propose_payment", "arguments": {**prop_args, "dry_run": True}}},
            {"jsonrpc": "2.0", "id": 200, "method": "tools/call", "params": {"name": "propose_payment", "arguments": prop_args}},
            {"jsonrpc": "2.0", "id": 201, "method": "tools/call", "params": {"name": "propose_payment", "arguments": prop_args}},
            {"jsonrpc": "2.0", "id": 202, "method": "tools/call", "params": {"name": "propose_payment", "arguments": {**prop_args, "amount": 99}}},
            {"jsonrpc": "2.0", "id": 203, "method": "tools/call", "params": {"name": "propose_payment", "arguments": {**prop_args, "idempotency_key": "bad", "amount": -10}}},
            {"jsonrpc": "2.0", "id": 204, "method": "tools/call", "params": {"name": "stage_changeset", "arguments": {
                "idempotency_key": "check-changeset-1",
                "source_agent": "antigravity",
                "title": "Voucher + label polish",
                "dry_run": False,
                "operations": [
                    {"op": "wire_account", "account": "deepseek:synthetic", "label": "DeepSeek Main"},
                    {"op": "record_credit_grant", "account": "deepseek:deepseek-main", "description": "$5 promo voucher", "amount": 5, "currency": "USD", "source": "Promo"},
                ],
            }}},
            {"jsonrpc": "2.0", "id": 205, "method": "tools/call", "params": {"name": "list_proposals", "arguments": {}}},
        ])
        assert prop_replies[199]["result"]["isError"] is False and prop_replies[199]["result"]["structuredContent"]["queued"] is False
        first_prop = prop_replies[200]["result"]["structuredContent"]
        retry_prop = prop_replies[201]["result"]["structuredContent"]
        assert prop_replies[200]["result"]["isError"] is False and first_prop["queued"] is True and first_prop["deduplicated"] is False
        assert prop_replies[201]["result"]["isError"] is False and retry_prop["deduplicated"] is True and retry_prop["proposalID"] == first_prop["proposalID"]
        assert prop_replies[202]["result"]["isError"] is True  # F-009 payload mismatch conflict!
        assert prop_replies[203]["result"]["isError"] is True
        cs_prop = prop_replies[204]["result"]["structuredContent"]
        assert prop_replies[204]["result"]["isError"] is False and cs_prop["queued"] is True and cs_prop["isZeroCash"] is True
        listed = prop_replies[205]["result"]["structuredContent"]
        assert listed["pendingCount"] == 2

        # Withdraw first proposal via append-only tombstone and verify list_proposals drops it to 1
        withdraw_replies = exchange([
            {"jsonrpc": "2.0", "id": 206, "method": "tools/call", "params": {"name": "withdraw_proposal", "arguments": {
                "proposal_id": first_prop["proposalID"], "source_agent": "antigravity", "reason": "Test withdrawal"
            }}},
            {"jsonrpc": "2.0", "id": 207, "method": "tools/call", "params": {"name": "list_proposals", "arguments": {}}},
        ])
        assert withdraw_replies[206]["result"]["isError"] is False and withdraw_replies[206]["result"]["structuredContent"]["withdrawn"] is True
        assert withdraw_replies[207]["result"]["structuredContent"]["pendingCount"] == 1

        assert hashlib.sha256(source.read_bytes()).hexdigest() == initial
        proposal_files = [p for p in (root / "proposals").glob("*.json")]
        assert len(proposal_files) == 3  # 2 proposals + 1 append-only withdraw tombstone
        assert all((p.stat().st_mode & 0o777) == 0o600 for p in proposal_files)

        source.write_text("corrupt synthetic state")
        failure = exchange([requests[0]])
        assert failure[requests[0]["id"]]["result"]["isError"] is True
        assert source.read_text() == "corrupt synthetic state"
    print("PASS: 19 tools (11 read + 8 write/queue) over stdio (v0.5.0); canonical handles, Change Sets, withdrawals, idempotency conflict checks, 0600 permissions, and unchanged state.json.")


if __name__ == "__main__":
    main()
