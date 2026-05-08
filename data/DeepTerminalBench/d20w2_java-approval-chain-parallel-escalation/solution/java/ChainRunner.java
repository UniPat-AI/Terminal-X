package approval;

import java.util.*;

public class ChainRunner {

    private int stepCounter;

    public Types.RequestResult processRequest(Types.ApprovalRequest request, Types.ChainConfig chain) {
        Types.RequestResult result = new Types.RequestResult();
        result.request_id = request.request_id;
        stepCounter = 0;

        boolean chainApproved = processNodes(request, chain.nodes, chain.decisions, result);
        result.final_decision = chainApproved ? "approved" : "rejected";
        return result;
    }

    private boolean processNodes(Types.ApprovalRequest request, List<Types.ApproverNode> nodes,
                                  Map<String, String> decisions, Types.RequestResult result) {
        for (Types.ApproverNode node : nodes) {
            if ("parallel".equals(node.type)) {
                if (!processParallelNode(request, node, decisions, result)) {
                    return false;
                }
            } else {
                if (!processApproverNode(request, node, decisions, result)) {
                    return false;
                }
            }
        }
        return true;
    }

    private boolean processApproverNode(Types.ApprovalRequest request, Types.ApproverNode node,
                                         Map<String, String> decisions, Types.RequestResult result) {
        String decisionKey = node.id + ":" + request.request_id;
        String decision = decisions.getOrDefault(decisionKey, "approved");

        // Handle escalation for pending decisions
        if ("pending".equals(decision) && node.escalation != null) {
            return handleEscalation(request, node, decisions, result);
        }

        stepCounter++;
        result.audit_trail.add(new Types.AuditEntry(stepCounter, node.id, decision, null));
        return "approved".equals(decision);
    }

    private boolean handleEscalation(Types.ApprovalRequest request, Types.ApproverNode node,
                                      Map<String, String> decisions, Types.RequestResult result) {
        Types.EscalationConfig esc = node.escalation;

        switch (esc.type) {
            case "auto_approve": {
                stepCounter++;
                result.audit_trail.add(new Types.AuditEntry(
                    stepCounter, node.id, "approved", esc.reason));
                return true;
            }
            case "delegate": {
                // Record original as pending, then delegate
                stepCounter++;
                result.audit_trail.add(new Types.AuditEntry(
                    stepCounter, node.id, "pending",
                    "Escalated: delegating to " + esc.delegate_to));

                // Process delegate
                String delegateKey = esc.delegate_to + ":" + request.request_id;
                String delegateDecision = decisions.getOrDefault(delegateKey, "approved");
                stepCounter++;
                result.audit_trail.add(new Types.AuditEntry(
                    stepCounter, esc.delegate_to, delegateDecision, "Delegated from " + node.id));
                return "approved".equals(delegateDecision);
            }
            case "reject": {
                stepCounter++;
                result.audit_trail.add(new Types.AuditEntry(
                    stepCounter, node.id, "rejected", esc.reason));
                return false;
            }
            default: {
                stepCounter++;
                result.audit_trail.add(new Types.AuditEntry(
                    stepCounter, node.id, "pending", "Unknown escalation type"));
                return false;
            }
        }
    }

    private boolean processParallelNode(Types.ApprovalRequest request, Types.ApproverNode node,
                                         Map<String, String> decisions, Types.RequestResult result) {
        Types.ParallelDetail detail = new Types.ParallelDetail(node.id, node.quorum);

        int approvedCount = 0;
        for (Types.Branch branch : node.branches) {
            boolean branchApproved = processBranch(request, branch, decisions, result);
            String outcome = branchApproved ? "approved" : "rejected";
            detail.branches.add(new Types.BranchOutcome(branch.id, outcome));
            if (branchApproved) {
                approvedCount++;
            }
        }

        detail.approved_count = approvedCount;
        boolean quorumMet = approvedCount >= node.quorum;
        detail.outcome = quorumMet ? "approved" : "rejected";
        result.parallel_details.add(detail);

        return quorumMet;
    }

    private boolean processBranch(Types.ApprovalRequest request, Types.Branch branch,
                                   Map<String, String> decisions, Types.RequestResult result) {
        for (Types.ApproverNode node : branch.nodes) {
            if ("parallel".equals(node.type)) {
                if (!processParallelNode(request, node, decisions, result)) {
                    return false;
                }
            } else {
                if (!processApproverNode(request, node, decisions, result)) {
                    return false;
                }
            }
        }
        return true;
    }
}
