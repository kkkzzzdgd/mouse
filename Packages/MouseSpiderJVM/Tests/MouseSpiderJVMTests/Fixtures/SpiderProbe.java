import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.net.HttpURLConnection;
import java.net.URI;
import java.net.URL;
import java.util.HashMap;
import java.util.Map;

/**
 * Minimal CatVod-shaped spider probe run on the embedded Zero JVM.
 *
 * Implements the init / homeContent / categoryContent / detailContent / searchContent /
 * playerContent contract. `playerContent` fetches `host/playlist.m3u8` over TCP HTTP from inside
 * the JVM to verify that Java networking on iOS works against a local server.
 */
public class SpiderProbe {
    private static String host = "";

    public static String init(String ext) {
        Map<String, Object> map = parseSimpleObject(ext);
        host = String.valueOf(map.get("host"));
        return "ok:" + host;
    }

    public static String homeContent() {
        return "{\"class\":[{\"type_id\":1,\"type_name\":\"电影\"}],\"vm\":\"" + System.getProperty("java.vm.name") + "\"}";
    }

    public static String categoryContent(String tid, String pg) {
        return "{\"page\":\"" + pg + "\",\"list\":[{\"vod_id\":\"" + tid + "-1\",\"vod_name\":\"探针剧集\"}]}";
    }

    public static String detailContent(String id) {
        return "{\"list\":[{\"vod_id\":\"" + id + "\",\"vod_name\":\"详情\"}]}";
    }

    public static String searchContent(String keyword) {
        return "{\"list\":[{\"vod_id\":\"s-1\",\"vod_name\":\"" + keyword + "\"}]}";
    }

    public static String playerContent(String flag, String id) {
        long started = System.currentTimeMillis();
        HttpURLConnection connection = null;
        try {
            URL url = URI.create(host + "/playlist.m3u8").toURL();
            connection = (HttpURLConnection) url.openConnection();
            connection.setConnectTimeout(5000);
            connection.setReadTimeout(5000);
            connection.setRequestProperty("User-Agent", "SpiderProbe-JVM/1.0");
            int code = connection.getResponseCode();
            StringBuilder body = new StringBuilder();
            try (BufferedReader reader = new BufferedReader(new InputStreamReader(connection.getInputStream(), "UTF-8"))) {
                String line;
                while ((line = reader.readLine()) != null) {
                    body.append(line).append('\n');
                }
            }
            long elapsed = System.currentTimeMillis() - started;
            String firstMedia = "";
            for (String line : body.toString().split("\n")) {
                String trimmed = line.trim();
                if (!trimmed.isEmpty() && !trimmed.startsWith("#")) {
                    firstMedia = host + "/" + trimmed;
                    break;
                }
            }
            return "{\"parse\":0,\"url\":\"" + firstMedia + "\",\"code\":" + code
                + ",\"ms\":" + elapsed + ",\"hasExtm3u\":" + body.toString().contains("#EXTM3U") + "}";
        } catch (Throwable t) {
            return "{\"error\":\"" + String.valueOf(t).replace("\"", "'") + "\"}";
        } finally {
            if (connection != null) {
                connection.disconnect();
            }
        }
    }

    public static long sha256ThroughputBytesPerSecond() throws Exception {
        byte[] input = new byte[1024 * 1024];
        for (int i = 0; i < input.length; i++) {
            input[i] = (byte) (i & 0x7f);
        }
        java.security.MessageDigest digest = java.security.MessageDigest.getInstance("SHA-256");
        long start = System.nanoTime();
        for (int i = 0; i < 64; i++) {
            digest.update(input);
        }
        long nanos = System.nanoTime() - start;
        return (input.length * 64L * 1_000_000_000L) / Math.max(1L, nanos);
    }

    private static Map<String, Object> parseSimpleObject(String json) {
        Map<String, Object> map = new HashMap<>();
        String cleaned = json.replace("{", "").replace("}", "").replace("\"", "");
        for (String pair : cleaned.split(",")) {
            String[] kv = pair.split(":", 2);
            if (kv.length == 2) {
                map.put(kv[0].trim(), kv[1].trim());
            }
        }
        return map;
    }
}
