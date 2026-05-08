package approval;

import com.google.gson.Gson;
import com.google.gson.GsonBuilder;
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

        Gson gson = new GsonBuilder().setPrettyPrinting().create();
        String output = gson.toJson(results);

        try (FileWriter writer = new FileWriter(outputPath)) {
            writer.write(output);
        }

        System.out.println("Approval engine completed. Output: " + outputPath);
    }
}
