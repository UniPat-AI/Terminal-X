Under `/app/src/main/java/approval/` there's a Java approval chain engine that processes approval requests through a configured chain of approvers. It reads a chain configuration (JSON) and a set of pending requests (JSON), runs each request through the chain, and writes the results.

Currently the engine only supports sequential chains — each request goes to approver A, then B, then C, one after another. An approver either approves (the request moves to the next approver) or rejects (the chain stops). The engine is simple and works fine for basic cases.

It needs these changes:

**Parallel approval branches** — The chain config should support a `parallel` node type that contains multiple sub-chains. All sub-chains evaluate independently. The parallel node passes if a configurable quorum is met (e.g., `"quorum": 2` means at least 2 of 3 branches must approve). If the quorum isn't met, the parallel node counts as rejected.

**Escalation rules** — Each approver node can have an optional `escalation` block. If the approver's simulated decision is `"pending"` (neither approve nor reject), the escalation rule kicks in: it either auto-approves after a timeout, delegates to a different approver, or rejects with a reason. The escalation type is specified in the config.

**Audit trail** — The output must include a detailed audit trail for each request showing every approver decision, escalation events, and the final outcome. Each audit entry has a timestamp (sequential integer starting from 1), the approver id, the decision, and an optional reason.

Source files:
- `/app/src/main/java/approval/Main.java` — entry point
- `/app/src/main/java/approval/ChainLoader.java` — loads chain config and requests from JSON
- `/app/src/main/java/approval/ChainRunner.java` — runs requests through the chain
- `/app/src/main/java/approval/Types.java` — data classes

Chain configs: `/app/config/` (JSON)
Test requests: `/app/testdata/` (JSON)

Build and run:
```
cd /app/src && javac -cp "lib/*" -d ../classes main/java/approval/*.java
java -cp "../classes:lib/*" approval.Main /app/config/expense_chain.json /app/testdata/expense_requests.json /app/output/expense_result.json
java -cp "../classes:lib/*" approval.Main /app/config/access_chain.json /app/testdata/access_requests.json /app/output/access_result.json
```

Output JSON per request:
- `request_id`: the original request ID
- `final_decision`: "approved" or "rejected"
- `audit_trail`: array of `{step, approver_id, decision, reason}` entries
- `parallel_details`: for requests that went through parallel nodes, shows per-branch outcomes
