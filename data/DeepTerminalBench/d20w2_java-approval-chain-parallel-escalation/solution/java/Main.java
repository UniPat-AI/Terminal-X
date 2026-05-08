package approval;

import java.io.*;
import java.util.*;

public class Main {
    public static void main(String[] args) throws Exception {
        if (args.length < 3) {
            System.err.println("Usage: Main <chain.json> <requests.json> <output.json>");
            System.exit(1);
        }

        String chainPath = args[0];
        String requestsPath = args[1];
        String outputPath = args[2];

        ChainLoader loader = new ChainLoader();
        Types.ChainConfig chain = loader.loadChain(chainPath);
        List<Types.ApprovalRequest> requests = loader.loadRequests(requestsPath);

        ChainRunner runner = new ChainRunner();
        List<Types.RequestResult> results = new ArrayList<>();

        for (Types.ApprovalRequest req : requests) {
            Types.RequestResult result = runner.processRequest(req, chain);
            results.add(result);
        }

        // Convert results to generic Map/List structure for JSON output
        List<Object> outputList = new ArrayList<>();
        for (Types.RequestResult r : results) {
            outputList.add(resultToMap(r));
        }

        String output = JsonParser.toJson(outputList, 2);

        // Ensure parent directory exists
        File outFile = new File(outputPath);
        if (outFile.getParentFile() != null) {
            outFile.getParentFile().mkdirs();
        }

        try (FileWriter writer = new FileWriter(outputPath)) {
            writer.write(output);
        }

        System.out.println("Approval engine completed. Output: " + outputPath);
    }

    private static Map<String, Object> resultToMap(Types.RequestResult r) {
        Map<String, Object> map = new LinkedHashMap<>();
        map.put("request_id", r.request_id);
        map.put("final_decision", r.final_decision);

        List<Object> auditList = new ArrayList<>();
        for (Types.AuditEntry e : r.audit_trail) {
            Map<String, Object> entry = new LinkedHashMap<>();
            entry.put("step", e.step);
            entry.put("approver_id", e.approver_id);
            entry.put("decision", e.decision);
            if (e.reason != null) {
                entry.put("reason", e.reason);
            }
            auditList.add(entry);
        }
        map.put("audit_trail", auditList);

        if (r.parallel_details != null && !r.parallel_details.isEmpty()) {
            List<Object> pdList = new ArrayList<>();
            for (Types.ParallelDetail pd : r.parallel_details) {
                Map<String, Object> pdMap = new LinkedHashMap<>();
                pdMap.put("node_id", pd.node_id);
                pdMap.put("quorum", pd.quorum);
                pdMap.put("approved_count", pd.approved_count);
                pdMap.put("outcome", pd.outcome);
                List<Object> branchList = new ArrayList<>();
                for (Types.BranchOutcome bo : pd.branches) {
                    Map<String, Object> boMap = new LinkedHashMap<>();
                    boMap.put("id", bo.id);
                    boMap.put("outcome", bo.outcome);
                    branchList.add(boMap);
                }
                pdMap.put("branches", branchList);
                pdList.add(pdMap);
            }
            map.put("parallel_details", pdList);
        }

        return map;
    }
}
