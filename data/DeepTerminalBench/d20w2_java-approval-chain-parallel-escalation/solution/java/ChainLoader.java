package approval;

import java.io.*;
import java.util.*;

public class ChainLoader {

    private final JsonParser parser = new JsonParser();

    public Types.ChainConfig loadChain(String path) throws IOException {
        String content = readFile(path);
        @SuppressWarnings("unchecked")
        Map<String, Object> raw = (Map<String, Object>) parser.parse(content);
        return buildChainConfig(raw);
    }

    public List<Types.ApprovalRequest> loadRequests(String path) throws IOException {
        String content = readFile(path);
        @SuppressWarnings("unchecked")
        List<Object> rawList = (List<Object>) parser.parse(content);
        List<Types.ApprovalRequest> requests = new ArrayList<>();
        for (Object item : rawList) {
            @SuppressWarnings("unchecked")
            Map<String, Object> map = (Map<String, Object>) item;
            requests.add(buildRequest(map));
        }
        return requests;
    }

    @SuppressWarnings("unchecked")
    private Types.ChainConfig buildChainConfig(Map<String, Object> raw) {
        Types.ChainConfig config = new Types.ChainConfig();
        config.id = (String) raw.get("id");
        config.name = (String) raw.get("name");

        config.nodes = new ArrayList<>();
        List<Object> nodeList = (List<Object>) raw.get("nodes");
        if (nodeList != null) {
            for (Object n : nodeList) {
                config.nodes.add(buildApproverNode((Map<String, Object>) n));
            }
        }

        config.decisions = new LinkedHashMap<>();
        Map<String, Object> decMap = (Map<String, Object>) raw.get("decisions");
        if (decMap != null) {
            for (Map.Entry<String, Object> entry : decMap.entrySet()) {
                config.decisions.put(entry.getKey(), (String) entry.getValue());
            }
        }

        return config;
    }

    @SuppressWarnings("unchecked")
    private Types.ApproverNode buildApproverNode(Map<String, Object> raw) {
        Types.ApproverNode node = new Types.ApproverNode();
        node.id = (String) raw.get("id");
        node.name = (String) raw.get("name");
        node.type = raw.containsKey("type") ? (String) raw.get("type") : "approver";

        if (raw.containsKey("escalation")) {
            Map<String, Object> escRaw = (Map<String, Object>) raw.get("escalation");
            node.escalation = buildEscalation(escRaw);
        }

        if (raw.containsKey("branches")) {
            node.branches = new ArrayList<>();
            List<Object> branchList = (List<Object>) raw.get("branches");
            for (Object b : branchList) {
                node.branches.add(buildBranch((Map<String, Object>) b));
            }
        }

        if (raw.containsKey("quorum")) {
            Object q = raw.get("quorum");
            if (q instanceof Number) {
                node.quorum = ((Number) q).intValue();
            }
        }

        return node;
    }

    @SuppressWarnings("unchecked")
    private Types.Branch buildBranch(Map<String, Object> raw) {
        Types.Branch branch = new Types.Branch();
        branch.id = (String) raw.get("id");
        branch.nodes = new ArrayList<>();
        List<Object> nodeList = (List<Object>) raw.get("nodes");
        if (nodeList != null) {
            for (Object n : nodeList) {
                branch.nodes.add(buildApproverNode((Map<String, Object>) n));
            }
        }
        return branch;
    }

    private Types.EscalationConfig buildEscalation(Map<String, Object> raw) {
        Types.EscalationConfig esc = new Types.EscalationConfig();
        esc.type = (String) raw.get("type");
        esc.reason = (String) raw.get("reason");
        esc.delegate_to = (String) raw.get("delegate_to");
        esc.delegate_name = (String) raw.get("delegate_name");
        return esc;
    }

    @SuppressWarnings("unchecked")
    private Types.ApprovalRequest buildRequest(Map<String, Object> raw) {
        Types.ApprovalRequest req = new Types.ApprovalRequest();
        req.request_id = (String) raw.get("request_id");
        req.requester = (String) raw.get("requester");
        req.description = (String) raw.get("description");
        Object amt = raw.get("amount");
        if (amt instanceof Number) {
            req.amount = ((Number) amt).doubleValue();
        }
        if (raw.containsKey("metadata")) {
            req.metadata = (Map<String, Object>) raw.get("metadata");
        }
        return req;
    }

    private String readFile(String path) throws IOException {
        StringBuilder sb = new StringBuilder();
        try (BufferedReader reader = new BufferedReader(new FileReader(path))) {
            String line;
            while ((line = reader.readLine()) != null) {
                sb.append(line).append("\n");
            }
        }
        return sb.toString();
    }
}
