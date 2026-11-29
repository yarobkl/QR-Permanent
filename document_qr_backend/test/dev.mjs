import { createServer } from "node:http";
import { Readable } from "node:stream";
import { randomBytes } from "node:crypto";
import worker from "../src/worker.ts";
import { makeStub, pdf } from "./stub.mjs";

const port = Number(process.env.PORT || 8787);
const origin = "http://127.0.0.1:" + port;
const invite = randomBytes(32).toString("base64url");
const stub = makeStub({ PUBLIC_ORIGIN: origin, BETA_UPLOAD_TOKENS: invite });
const server = createServer(async (req, res) => {
  try {
    if (req.url === "/fixture.pdf") {
      return res.writeHead(200, {"Content-Type":"application/pdf"}).end(pdf("Synthetic demo only"));
    }
    stub.setTime(Date.now());
    if (stub.alarmTime() !== null && stub.alarmTime() <= stub.current()) await stub.runAlarm();
    const path = req.url?.startsWith("/") && !req.url.startsWith("//") ? req.url : "/";
    const response = await worker.fetch(new Request(origin + path, {
      method: req.method, headers: req.headers,
      ...(["GET","HEAD"].includes(req.method) ? {} : {body: Readable.toWeb(req), duplex:"half"}),
    }), stub.env);
    res.writeHead(response.status, Object.fromEntries(response.headers.entries()));
    if (response.body) Readable.fromWeb(response.body).pipe(res); else res.end();
  } catch {
    if (!res.headersSent) res.writeHead(500);
    res.end();
  }
});
server.listen(port, "127.0.0.1", () => {
  console.log("Ephemeral local demo on " + origin);
  console.log("This run’s temporary, loopback-only invite: " + invite);
});
