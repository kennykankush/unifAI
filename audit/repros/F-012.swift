import Foundation
import UnifaiCore

// Repro F-012: ProposalOutbox.enqueue TOCTOU concurrency race + StateRepository.save concurrent lost updates.
// Strictly isolated in disposable temp dirs; cleaned up on exit.

let dir = FileManager.default.temporaryDirectory.appendingPathComponent("unifai-f012-outbox-\(UUID().uuidString)", isDirectory: true)
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: dir) }

let outbox = ProposalOutbox(dataDirectory: dir)
var nonDedupCount = 0
var distinctIDs = Set<UUID>()
let lock = NSLock()
let g1 = DispatchGroup()
for i in 0..<16 {
    DispatchQueue.global(qos: .userInitiated).async(group: g1) {
        let p = AgentProposal(idempotencyKey: "race-key-1", sourceAgent: "agent-\(i)",
                              action: .recordPayment(accountID: nil, description: "Race identical", kind: .topUp, money: Money(10, "USD"), paidAt: Date(timeIntervalSinceReferenceDate: 800_000_000), reference: ""))
        if let res = try? outbox.enqueue(p) {
            lock.lock()
            if !res.deduplicated { nonDedupCount += 1 }
            distinctIDs.insert(res.proposal.id)
            lock.unlock()
        }
    }
}
g1.wait()

let repoDir = FileManager.default.temporaryDirectory.appendingPathComponent("unifai-f012-repo-\(UUID().uuidString)", isDirectory: true)
try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: repoDir) }
let repo = StateRepository(directory: repoDir)
try repo.save(PersistentState())
let g2 = DispatchGroup()
for i in 0..<8 {
    DispatchQueue.global().async(group: g2) {
        _ = try? repo.update { st in
            st.accounts.append(ConnectedAccount(integrationID: "x-api", label: "W\(i)", mode: .manual))
        }
    }
}
g2.wait()
let finalAccounts = (try? repo.load().accounts.count) ?? -1

print("F-012 RESULTS: outboxNonDedup=\(nonDedupCount)/16 distinctIDs=\(distinctIDs.count) repoFinalAccounts=\(finalAccounts)/8")
if nonDedupCount != 1 || distinctIDs.count != 1 || finalAccounts != 8 {
    print("CONFIRMED F-012")
    exit(1)
}
print("PASS (fixed)")
