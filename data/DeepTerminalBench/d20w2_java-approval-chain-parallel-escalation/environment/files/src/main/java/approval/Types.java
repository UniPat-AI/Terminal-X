package approval;

import java.util.*;

public class Types {

    public static class ApproverNode {
        public String id;
        public String name;
        public String type = "approver"; // "approver" only in brownfield
    }

    public static class ChainConfig {
        public String id;
        public String name;
        public List<ApproverNode> nodes;
        // Map from approver_id + request_id to simulated decision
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

    public static class RequestResult {
        public String request_id;
        public String final_decision;
        public List<AuditEntry> audit_trail;

        public RequestResult() {
            this.audit_trail = new ArrayList<>();
        }
    }
}
