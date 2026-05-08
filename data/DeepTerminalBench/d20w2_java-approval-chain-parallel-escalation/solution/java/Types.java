package approval;

import java.util.*;

public class Types {

    public static class EscalationConfig {
        public String type;       // "auto_approve", "delegate", "reject"
        public String reason;
        public String delegate_to;
        public String delegate_name;
    }

    public static class ApproverNode {
        public String id;
        public String name;
        public String type = "approver"; // "approver" or "parallel"
        public EscalationConfig escalation;
        // For parallel nodes:
        public List<Branch> branches;
        public int quorum;
    }

    public static class Branch {
        public String id;
        public List<ApproverNode> nodes;
    }

    public static class ChainConfig {
        public String id;
        public String name;
        public List<ApproverNode> nodes;
        public Map<String, String> decisions;
    }

    public static class ApprovalRequest {
        public String request_id;
        public String requester;
        public String description;
        public double amount;
        public Map<String, Object> metadata;
    }

    public static class AuditEntry {
        public int step;
        public String approver_id;
        public String decision;
        public String reason;

        public AuditEntry(int step, String approver_id, String decision, String reason) {
            this.step = step;
            this.approver_id = approver_id;
            this.decision = decision;
            this.reason = reason;
        }
    }

    public static class BranchOutcome {
        public String id;
        public String outcome;

        public BranchOutcome(String id, String outcome) {
            this.id = id;
            this.outcome = outcome;
        }
    }

    public static class ParallelDetail {
        public String node_id;
        public int quorum;
        public int approved_count;
        public String outcome;
        public List<BranchOutcome> branches;

        public ParallelDetail(String nodeId, int quorum) {
            this.node_id = nodeId;
            this.quorum = quorum;
            this.approved_count = 0;
            this.branches = new ArrayList<>();
        }
    }

    public static class RequestResult {
        public String request_id;
        public String final_decision;
        public List<AuditEntry> audit_trail;
        public List<ParallelDetail> parallel_details;

        public RequestResult() {
            this.audit_trail = new ArrayList<>();
            this.parallel_details = new ArrayList<>();
        }
    }
}
