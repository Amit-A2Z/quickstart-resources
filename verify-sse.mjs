// verify-sse.mjs — Test a single MCP SSE server endpoint
// Usage: node verify-sse.mjs <port> <name>
import http from "node:http";

const port = parseInt(process.argv[2] || "8100");
const name = process.argv[3] || `port-${port}`;
const MAX_BUFFER = 8192;

function postJSON(path, data) {
  return new Promise((resolve, reject) => {
    const payload = JSON.stringify(data);
    const r = http.request(`http://localhost:${port}${path}`, {
      method: "POST",
      headers: { "Content-Type": "application/json" }
    }, (res) => {
      let body = "";
      res.on("data", (c) => body += c);
      res.on("end", () => resolve(body));
    });
    r.on("error", reject);
    r.end(payload);
  });
}

function testServer() {
  return new Promise((resolve) => {
    const timeout = setTimeout(() => {
      console.log(`  TIMEOUT — no tools response within 10s`);
      resolve(false);
    }, 10000);

    let buffer = "";
    let endpoint = null;
    let phase = "waiting-endpoint"; // waiting-endpoint -> init -> notify -> tools -> done

    const req = http.get(`http://localhost:${port}/sse`, (res) => {
      res.on("data", async (chunk) => {
        buffer = (buffer + chunk.toString()).slice(-MAX_BUFFER);

        if (phase === "waiting-endpoint") {
          const match = buffer.match(/data:\s*(\/message\S*)/);
          if (match) {
            endpoint = match[1];
            phase = "init";

            // Send initialize
            await postJSON(endpoint, {
              jsonrpc: "2.0", id: 1, method: "initialize",
              params: {
                protocolVersion: "2024-11-05",
                capabilities: {},
                clientInfo: { name: "verify", version: "1.0" }
              }
            });
          }
        }

        if (phase === "init" && buffer.includes('"serverInfo"')) {
          phase = "notify";

          // Send initialized notification (required by strict servers like Rust)
          await postJSON(endpoint, {
            jsonrpc: "2.0", method: "notifications/initialized", params: {}
          });

          // Immediately send tools/list
          phase = "tools";
          await postJSON(endpoint, {
            jsonrpc: "2.0", id: 2, method: "tools/list", params: {}
          });
        }

        if (phase === "tools" && buffer.includes("get_alerts") && buffer.includes("get_forecast")) {
          clearTimeout(timeout);
          req.destroy();
          resolve(true);
        }
      });
    });

    req.on("error", (e) => {
      clearTimeout(timeout);
      console.log(`  ERROR: ${e.message}`);
      resolve(false);
    });
  });
}

console.log(`Testing ${name} on port ${port}...`);
const ok = await testServer();
if (ok) {
  console.log(`  OK — tools found: get_alerts, get_forecast`);
  process.exit(0);
} else {
  process.exit(1);
}
