package approval;

import java.io.*;
import java.util.*;

/**
 * Minimal JSON parser - no external dependencies.
 * Handles objects, arrays, strings, numbers, booleans, null.
 */
public class JsonParser {

    private String input;
    private int pos;

    public Object parse(String json) {
        this.input = json;
        this.pos = 0;
        skipWhitespace();
        Object result = parseValue();
        return result;
    }

    private Object parseValue() {
        skipWhitespace();
        if (pos >= input.length()) return null;
        char c = input.charAt(pos);
        if (c == '"') return parseString();
        if (c == '{') return parseObject();
        if (c == '[') return parseArray();
        if (c == 't' || c == 'f') return parseBoolean();
        if (c == 'n') return parseNull();
        return parseNumber();
    }

    @SuppressWarnings("unchecked")
    private Map<String, Object> parseObject() {
        Map<String, Object> map = new LinkedHashMap<>();
        pos++; // skip '{'
        skipWhitespace();
        if (pos < input.length() && input.charAt(pos) == '}') {
            pos++;
            return map;
        }
        while (pos < input.length()) {
            skipWhitespace();
            String key = parseString();
            skipWhitespace();
            pos++; // skip ':'
            skipWhitespace();
            Object value = parseValue();
            map.put(key, value);
            skipWhitespace();
            if (pos < input.length() && input.charAt(pos) == ',') {
                pos++;
            } else {
                break;
            }
        }
        skipWhitespace();
        if (pos < input.length() && input.charAt(pos) == '}') pos++;
        return map;
    }

    @SuppressWarnings("unchecked")
    private List<Object> parseArray() {
        List<Object> list = new ArrayList<>();
        pos++; // skip '['
        skipWhitespace();
        if (pos < input.length() && input.charAt(pos) == ']') {
            pos++;
            return list;
        }
        while (pos < input.length()) {
            skipWhitespace();
            Object value = parseValue();
            list.add(value);
            skipWhitespace();
            if (pos < input.length() && input.charAt(pos) == ',') {
                pos++;
            } else {
                break;
            }
        }
        skipWhitespace();
        if (pos < input.length() && input.charAt(pos) == ']') pos++;
        return list;
    }

    private String parseString() {
        pos++; // skip opening '"'
        StringBuilder sb = new StringBuilder();
        while (pos < input.length()) {
            char c = input.charAt(pos);
            if (c == '\\') {
                pos++;
                if (pos < input.length()) {
                    char esc = input.charAt(pos);
                    switch (esc) {
                        case '"': sb.append('"'); break;
                        case '\\': sb.append('\\'); break;
                        case '/': sb.append('/'); break;
                        case 'n': sb.append('\n'); break;
                        case 't': sb.append('\t'); break;
                        case 'r': sb.append('\r'); break;
                        case 'b': sb.append('\b'); break;
                        case 'f': sb.append('\f'); break;
                        case 'u': {
                            String hex = input.substring(pos + 1, pos + 5);
                            sb.append((char) Integer.parseInt(hex, 16));
                            pos += 4;
                            break;
                        }
                        default: sb.append(esc);
                    }
                }
            } else if (c == '"') {
                pos++;
                return sb.toString();
            } else {
                sb.append(c);
            }
            pos++;
        }
        return sb.toString();
    }

    private Object parseNumber() {
        int start = pos;
        if (pos < input.length() && input.charAt(pos) == '-') pos++;
        while (pos < input.length() && Character.isDigit(input.charAt(pos))) pos++;
        boolean isDouble = false;
        if (pos < input.length() && input.charAt(pos) == '.') {
            isDouble = true;
            pos++;
            while (pos < input.length() && Character.isDigit(input.charAt(pos))) pos++;
        }
        if (pos < input.length() && (input.charAt(pos) == 'e' || input.charAt(pos) == 'E')) {
            isDouble = true;
            pos++;
            if (pos < input.length() && (input.charAt(pos) == '+' || input.charAt(pos) == '-')) pos++;
            while (pos < input.length() && Character.isDigit(input.charAt(pos))) pos++;
        }
        String numStr = input.substring(start, pos);
        if (isDouble) {
            return Double.parseDouble(numStr);
        } else {
            long val = Long.parseLong(numStr);
            if (val >= Integer.MIN_VALUE && val <= Integer.MAX_VALUE) {
                return (int) val;
            }
            return val;
        }
    }

    private Boolean parseBoolean() {
        if (input.startsWith("true", pos)) {
            pos += 4;
            return true;
        } else {
            pos += 5;
            return false;
        }
    }

    private Object parseNull() {
        pos += 4;
        return null;
    }

    private void skipWhitespace() {
        while (pos < input.length() && Character.isWhitespace(input.charAt(pos))) {
            pos++;
        }
    }

    // ─── JSON writer ──────────────────────────────────────────────

    @SuppressWarnings("unchecked")
    public static String toJson(Object obj, int indent) {
        StringBuilder sb = new StringBuilder();
        writeValue(sb, obj, indent, 0);
        sb.append("\n");
        return sb.toString();
    }

    @SuppressWarnings("unchecked")
    private static void writeValue(StringBuilder sb, Object obj, int indent, int level) {
        if (obj == null) {
            sb.append("null");
        } else if (obj instanceof String) {
            sb.append('"').append(escapeString((String) obj)).append('"');
        } else if (obj instanceof Boolean) {
            sb.append(obj.toString());
        } else if (obj instanceof Number) {
            Number n = (Number) obj;
            if (n instanceof Double || n instanceof Float) {
                double d = n.doubleValue();
                if (d == Math.floor(d) && !Double.isInfinite(d)) {
                    sb.append((long) d);
                } else {
                    sb.append(d);
                }
            } else {
                sb.append(n.toString());
            }
        } else if (obj instanceof List) {
            writeArray(sb, (List<Object>) obj, indent, level);
        } else if (obj instanceof Map) {
            writeObject(sb, (Map<String, Object>) obj, indent, level);
        }
    }

    private static void writeArray(StringBuilder sb, List<Object> list, int indent, int level) {
        if (list.isEmpty()) {
            sb.append("[]");
            return;
        }
        sb.append("[\n");
        for (int i = 0; i < list.size(); i++) {
            appendIndent(sb, indent, level + 1);
            writeValue(sb, list.get(i), indent, level + 1);
            if (i < list.size() - 1) sb.append(",");
            sb.append("\n");
        }
        appendIndent(sb, indent, level);
        sb.append("]");
    }

    private static void writeObject(StringBuilder sb, Map<String, Object> map, int indent, int level) {
        if (map.isEmpty()) {
            sb.append("{}");
            return;
        }
        sb.append("{\n");
        List<String> keys = new ArrayList<>(map.keySet());
        for (int i = 0; i < keys.size(); i++) {
            String key = keys.get(i);
            Object val = map.get(key);
            appendIndent(sb, indent, level + 1);
            sb.append('"').append(escapeString(key)).append("\": ");
            writeValue(sb, val, indent, level + 1);
            if (i < keys.size() - 1) sb.append(",");
            sb.append("\n");
        }
        appendIndent(sb, indent, level);
        sb.append("}");
    }

    private static String escapeString(String s) {
        StringBuilder sb = new StringBuilder();
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            switch (c) {
                case '"': sb.append("\\\""); break;
                case '\\': sb.append("\\\\"); break;
                case '\n': sb.append("\\n"); break;
                case '\r': sb.append("\\r"); break;
                case '\t': sb.append("\\t"); break;
                default: sb.append(c);
            }
        }
        return sb.toString();
    }

    private static void appendIndent(StringBuilder sb, int indent, int level) {
        for (int i = 0; i < indent * level; i++) {
            sb.append(' ');
        }
    }
}
