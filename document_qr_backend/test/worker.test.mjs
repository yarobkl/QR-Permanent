import { test } from "node:test";
import assert from "node:assert/strict";
import worker, { RETENTION_MS } from "../src/worker.ts";
import { makeStub, firstInvite, secondInvite, pdf } from "./stub.mjs";
const createRoute = "/api/v1/documents";
const ownerRoute = id => createRoute + "/" + id;
function request(box, path, method = "GET", token, body, other = {}) {
  const headers = {
    ...(token ? {Authorization: "Bearer " + token} : {}),
    ...(body === undefined ? {} : {"Content-Type":"application/pdf", "X-QR-Consent":"share-link-v1"}),
    ...other,
  };
  return worker.fetch(new Request(box.env.PUBLIC_ORIGIN + path,
    {method, headers, ...(body === undefined ? {} : {body, duplex:"half"})}), box.env);
}
async function create(box, body = pdf(), token = firstInvite) {
  const res = await request(box, createRoute, "POST", token, body);
  assert.equal(res.status, 201, await res.clone().text());
  return await res.json();
}
test("create, public viewer and read/download with no owner exposed; exactly 15 days", async () => {
  const b = makeStub();
  const doc = await create(b);
  assert.match(doc.id, /^[\w-]{32}$/);
  assert.match(doc.ownerToken, /^[\w-]{43}$/);
  assert.equal(doc.maxBytes, 2_097_152);
  const page = await request(b, "/d/" + doc.id);
  assert.equal(page.status, 200);
  const pageText = await page.text();
  assert.match(pageText, /Ouvrir le PDF.*Télécharger le PDF/);
  assert.ok(!pageText.includes(doc.ownerToken));
  const inline = await request(b, "/d/" + doc.id + "/file");
  assert.match(inline.headers.get("Content-Disposition"), /^inline/);
  assert.equal(await inline.text(), pdf());
  const download = await request(b, "/d/" + doc.id + "/download");
  assert.match(download.headers.get("Content-Disposition"), /^attachment/);
  assert.equal(download.headers.get("Cache-Control"), "private, no-store, max-age=0");
  assert.equal(download.headers.get("X-Content-Type-Options"), "nosniff");
  assert.equal(download.headers.get("Referrer-Policy"), "no-referrer");
  assert.equal(download.headers.has("Access-Control-Allow-Origin"), false);
  assert.equal(await download.text(), pdf());
  assert.equal(Date.parse(doc.expiresAt) - b.day, RETENTION_MS);
  b.setTime(Date.parse(doc.expiresAt) - 1);
  assert.equal((await request(b, "/d/" + doc.id + "/file")).status, 200);
  b.advance(1);
  const expired = await request(b, "/d/" + doc.id + "/file");
  assert.equal(expired.status, 410);
  assert.match(await expired.text(), /n’est plus disponible/);
  assert.equal((await request(b, "/d/" + doc.id + "/download")).status, 410);
  assert.equal((await (await request(b, ownerRoute(doc.id), "GET", doc.ownerToken)).json()).state, "expired");
  await b.runAlarm();
  assert.equal(b.objects.size, 0);
});
test("upload requires scoped invitation, explicit consent, PDF content signature and bounded body", async () => {
  const b = makeStub({MAX_FILE_BYTES: "1024"});
  assert.equal((await request(b, createRoute, "POST", undefined, pdf())).status, 401);
  assert.equal((await request(b, createRoute, "POST", firstInvite, pdf(), {"X-QR-Consent":"no"})).status, 428);
  assert.equal((await request(b, createRoute, "POST", firstInvite, "<html>fake</html>")).status, 415);
  assert.equal((await request(b, createRoute, "POST", firstInvite, pdf(), {"Content-Encoding":"gzip"})).status, 415);
  assert.equal((await request(b, createRoute, "POST", firstInvite, pdf(), {"Content-Length":"1025"})).status, 413);
  const stream = new ReadableStream({start(c) { c.enqueue(new Uint8Array(1025)); c.close(); }});
  assert.equal((await request(b, createRoute, "POST", firstInvite, stream)).status, 413);
  assert.equal(b.objects.size, 0);
  assert.equal((await create(b)).maxBytes, 1024);
  const disabled = makeStub({BETA_UPLOAD_TOKENS:""});
  assert.equal((await request(disabled, createRoute, "POST", firstInvite, pdf())).status, 503);
});
test("two invited identities get separate stable links; only owner controls one", async () => {
  const b = makeStub();
  const docs = await Promise.all([create(b), create(b, pdf("Second owner"), secondInvite)]);
  const [a,c] = docs;
  assert.notEqual(a.id,c.id);
  const repeated = await request(b, createRoute, "POST", firstInvite, pdf());
  assert.equal(repeated.status, 409);
  assert.equal((await request(b, ownerRoute(a.id), "PUT", c.ownerToken, pdf())).status, 404);
  assert.equal((await request(b, ownerRoute(a.id), "DELETE", firstInvite)).status, 404);
  assert.equal((await request(b, "/d/" + a.id, "PUT", null, pdf())).status, 405);
  const removed = await request(b, ownerRoute(a.id), "DELETE", a.ownerToken);
  assert.equal(removed.status, 204);
  assert.equal(await removed.text(), "");
  assert.equal((await request(b, "/d/" + a.id)).status, 410);
  await b.runAlarm();
  assert.equal(b.objects.size, 1);
  b.advance(12345);
  const renewed = await request(b, ownerRoute(a.id), "PUT", a.ownerToken, pdf("Reactivated"));
  assert.equal(renewed.status, 200);
  const response = await renewed.json();
  assert.equal(response.url, a.url);
  assert.equal(Object.hasOwn(response, "ownerToken"), false);
  assert.equal(Date.parse(response.expiresAt) - b.current(), RETENTION_MS);
  assert.equal(await (await request(b, "/d/" + a.id + "/file")).text(), pdf("Reactivated"));
});
test("replacement is atomic and failure leaves the old PDF; uncertain upload is later cleaned", async () => {
  const b = makeStub();
  const doc = await create(b);
  b.failure.ambiguousPut = true;
  const fail = await request(b, ownerRoute(doc.id), "PUT", doc.ownerToken, pdf("Uncertain"));
  assert.equal(fail.status, 503);
  assert.equal(b.objects.size, 2);
  b.failure.ambiguousPut = false;
  assert.equal(await (await request(b, "/d/" + doc.id + "/file")).text(), pdf());
  b.reboot();
  const times = await Promise.all([request(b, ownerRoute(doc.id), "PUT", doc.ownerToken, pdf("First")),
    request(b, ownerRoute(doc.id), "PUT", doc.ownerToken, pdf("Second"))]);
  assert.deepEqual(times.map(r => r.status), [200,200]);
  assert.equal(await (await request(b, "/d/" + doc.id + "/file")).text(), pdf("Second"));
  assert.equal(b.objects.size, 2, "current and ambiguous objects; old versions already deleted");
  b.setTime(b.day + 3_600_000);
  await b.runAlarm();
  assert.equal(b.objects.size, 1);
  assert.equal(await (await request(b, "/d/" + doc.id + "/file")).text(), pdf("Second"));
});
test("temporary versions count toward hard quota and failed deletes retry", async () => {
  const orig = pdf("Original");
  const next = pdf("Newer___");
  const b = makeStub({MAX_TOTAL_BYTES: String(orig.length + next.length)});
  const doc = await create(b, orig);
  b.failure.delete = true;
  assert.equal((await request(b, ownerRoute(doc.id), "PUT", doc.ownerToken, next)).status, 200);
  const full = await request(b, ownerRoute(doc.id), "PUT", doc.ownerToken, pdf("Some file"));
  assert.equal(full.status, 507);
  await b.runAlarm();
  assert.equal(b.objects.size, 2);
  assert.ok(b.alarmTime() > b.current());
  b.failure.delete = false;
  b.setTime(b.alarmTime());
  await b.runAlarm();
  assert.equal(b.objects.size, 1);
  assert.equal((await request(b, ownerRoute(doc.id), "PUT", doc.ownerToken, next)).status, 200);
  assert.equal(b.objects.size, 1);
});
test("same-IP bursts are bounded and Origin is pinned", async () => {
  const b = makeStub();
  for (let i = 0; i < 12; i++) assert.equal((await request(b, createRoute, "POST", null, pdf())).status, 401);
  const limited = await request(b, createRoute, "POST", firstInvite, pdf());
  assert.equal(limited.status, 429);
  assert.equal(limited.headers.get("Retry-After"), "60");
  b.advance(60000);
  await create(b);
  assert.equal((await worker.fetch(new Request("https://other.example.test" + createRoute), b.env)).status, 404);
});
test("durable metadata commit interruption preserves previous link and recovers orphan", async () => {
  const b = makeStub();
  const d = await create(b);
  b.failure.commit = true;
  const failed = await request(b, ownerRoute(d.id), "PUT", d.ownerToken, pdf("Uncommitted"));
  assert.equal(failed.status, 503);
  assert.equal(b.objects.size, 2);
  b.failure.commit = false;
  b.reboot();
  assert.equal(await (await request(b, "/d/" + d.id + "/file")).text(), pdf());
  b.advance(3_600_000);
  await b.runAlarm();
  assert.equal(b.objects.size, 1);
});
test("authorized daily attempt limit survives a coordinator reboot", async () => {
  const b = makeStub();
  for(let i=0;i<300;i++) {
    if(i%12 === 0) b.advance(60_000);
    assert.equal((await request(b, createRoute, "POST", firstInvite, "invalid")).status, 415);
  }
  b.reboot();
  const full = await request(b, createRoute, "POST", firstInvite, pdf());
  assert.equal(full.status, 429);
  assert.equal((await full.json()).error, "daily_write_limit");
  b.setTime(Date.UTC(2026, 10, 30, 0));
  await create(b);
});
