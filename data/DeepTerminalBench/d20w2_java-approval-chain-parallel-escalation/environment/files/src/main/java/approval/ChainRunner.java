package approval;

import java.util.*;

public class ChainRunner {

    /**
     * Process a single request through the approval chain.
     * Current behavior: sequential chain, first-reject-stops.
     */
    public Types.RequestResult processRequest(Types.ApprovalRequest request, Types.ChainConfig chain) {
        Types.RequestResult result = new Types.RequestResult();
        result.request_id = request.request_id;

        int step = 0;
        for (Types.ApproverNode node : chain.nodes) {
            step++;
            String decisionKey = node.id + ":" + request.request_id;
            String decision = chain.decisions.getOrDefault(decisionKey, "approved");

            Types.AuditEntry entry = new Types.AuditEntry(step, node.id, decision, null);
            result.audit_trail.add(entry);

            if ("rejected".equals(decision)) {
                result.final_decision = "rejected";
                return result;
            }
        }

        result.final_decision = "approved";
        return result;
    }
}
