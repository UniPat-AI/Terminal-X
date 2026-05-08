package approval;

import com.google.gson.Gson;
import com.google.gson.reflect.TypeToken;
import java.io.*;
import java.lang.reflect.Type;
import java.util.*;

public class ChainLoader {

    private final Gson gson = new Gson();

    public Types.ChainConfig loadChain(String path) throws IOException {
        String content = readFile(path);
        return gson.fromJson(content, Types.ChainConfig.class);
    }

    public List<Types.ApprovalRequest> loadRequests(String path) throws IOException {
        String content = readFile(path);
        Type listType = new TypeToken<List<Types.ApprovalRequest>>() {}.getType();
        return gson.fromJson(content, listType);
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
