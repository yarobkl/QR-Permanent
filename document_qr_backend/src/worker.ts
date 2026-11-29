const DAY = 86_400_000;
export const RETENTION_MS = 15 * DAY;
const RETRY_MS = 60_000;
const STAGING_GRACE_MS = 3_600_000;
const FILE_LIMIT = 2 * 1024 * 1024;
const TOTAL_LIMIT = 64 * 1024 * 1024;
const MAX_IDS = 128;
const MAX_OBJECTS = 128;
const DAILY_WRITES = 300;
const READS_PER_MINUTE = 240;
const WRITES_PER_MINUTE = 60;
const ID = /^[A-Za-z0-9_-]{32}$/;
const TOKEN = /^[A-Za-z0-9_-]{43,128}$/;
const CONSENT = "share-link-v1";

type Artifact = { key: string; size: number; notBefore?: number };
type DocumentRecord = { ownerHash: string; inviteHash: string; expiresAt: number; file: Artifact | null; revoked: boolean };
type Ledger = { records: Record<string, DocumentRecord>; garbage: Artifact[]; pending: Artifact[]; day: number; writes: number };
type Bucket = {
  put(key: string, data: Uint8Array): Promise<unknown>;
  get(key: string): Promise<{ body: ReadableStream<Uint8Array> } | null>;
  delete(key: string): Promise<void>;
};
type Store = {
  get<T>(key: string): Promise<T | undefined>;
  put<T>(key: string, value: T): Promise<void>;
  getAlarm(): Promise<number | null>;
  setAlarm(when: number): Promise<void>;
};
type Env = {
  DOCUMENTS: Bucket;
  COORDINATOR: {
    idFromName(name: string): unknown;
    get(id: unknown): { fetch(request: Request): Promise<Response> };
  };
  PUBLIC_ORIGIN?: string;
  BETA_UPLOAD_TOKENS?: string;
  BETA_UPLOAD_TOKEN?: string;
  MAX_FILE_BYTES?: string;
  MAX_TOTAL_BYTES?: string;
};

class Problem extends Error {
  constructor(public status: number, public code: string) { super(code); }
}
function fail(status: number, code: string): never { throw new Problem(status, code); }
function bytesHex(bytes: ArrayBuffer): string {
  return [...new Uint8Array(bytes)].map(b => b.toString(16).padStart(2, "0")).join("");
}
async function digest(s: string): Promise<string> {
  return bytesHex(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s)));
}
function equal(a: string, b: string): boolean {
  let diff = a.length ^ b.length;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ (b.charCodeAt(i) || 0);
  return diff === 0;
}
function random(size: number): string {
  return btoa(String.fromCharCode(...crypto.getRandomValues(new Uint8Array(size))))
    .replaceAll("+", "-").replaceAll("/", "_").replace(/=+$/, "");
}
function limit(input: string | undefined, fallback: number): number {
  const n = Number(input);
  return Number.isInteger(n) && n > 0 && n <= fallback ? n : fallback;
}
function headers(extra: HeadersInit = {}): Headers {
  const h = new Headers({
    "Cache-Control": "private, no-store, max-age=0",
    "X-Content-Type-Options": "nosniff",
    "X-Robots-Tag": "noindex, nofollow, noarchive",
    "Referrer-Policy": "no-referrer",
    "Content-Security-Policy": "default-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'",
    "Cross-Origin-Resource-Policy": "same-origin",
    "X-Frame-Options": "DENY",
  });
  new Headers(extra).forEach((value, name) => h.set(name, value));
  return h;
}
function json(value: unknown, status = 200): Response {
  return new Response(JSON.stringify(value), { status, headers: headers({
    "Content-Type": "application/json; charset=utf-8",
    ...(status === 429 ? {"Retry-After": "60"} : {}),
  }) });
}
function html(status: number, content: string): Response {
  return new Response(`<!doctype html><html lang="fr"><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>QR Permanent · Document</title><body><main>${content}</main></body></html>`, {
    status, headers: headers({ "Content-Type": "text/html; charset=utf-8" }),
  });
}
const expired = () => html(410, "<h1>Ce document n’est plus disponible</h1><p>Le partage a expiré après 15 jours ou a été arrêté. Demandez à son auteur de republier le document.</p>");
const notFound = () => html(404, "<h1>Document introuvable</h1><p>Vérifiez le lien ou rescanez le QR code.</p>");
const INITIAL: () => Ledger = () => ({ records: {}, garbage: [], pending: [], day: -1, writes: 0 });

async function pdfBytes(request: Request, max: number): Promise<Uint8Array> {
  if (request.headers.get("X-QR-Consent") !== CONSENT) fail(428, "share_consent_required");
  if (request.headers.get("content-type")?.split(";", 1)[0].trim().toLowerCase() !== "application/pdf"
    || ![null, "identity"].includes(request.headers.get("content-encoding"))) fail(415, "pdf_required");
  const declared = request.headers.get("content-length");
  if (declared !== null && (!/^\d+$/.test(declared) || Number(declared) > max)) fail(413, "file_too_large");
  const reader = request.body?.getReader();
  if (!reader) fail(400, "empty_file");
  const buffer = new Uint8Array(max);
  let size = 0, done = false;
  let timer: ReturnType<typeof setTimeout> | undefined;
  const deadline = new Promise<never>((_resolve, reject) => {
    timer = setTimeout(() => reject(new Problem(408, "upload_timeout")), 5000);
  });
  try {
    while (true) {
      const item = await Promise.race([reader.read(), deadline]);
      if (item.done) { done = true; break; }
      if (item.value.length > max - size) fail(413, "file_too_large");
      buffer.set(item.value, size);
      size += item.value.length;
    }
  } finally {
    if (timer !== undefined) clearTimeout(timer);
    if (!done) void reader.cancel().catch(() => {});
  }
  if (declared !== null && Number(declared) !== size) fail(400, "incorrect_content_length");
  const decoder = new TextDecoder("latin1");
  if (!/^%PDF-[12]\.\d(?:\r\n|\r|\n)/.test(decoder.decode(buffer.subarray(0, Math.min(12, size))))
      || !/%%EOF[\r\n\t ]*$/.test(decoder.decode(buffer.subarray(Math.max(0, size - 128), size)))) fail(415, "invalid_pdf_signature");
  return buffer.subarray(0, size);
}

export class DocumentCoordinator {
  private queue: Promise<unknown> = Promise.resolve();
  private clients = new Map<string, number>();
  private rateMinute = -1;
  private globalRead = 0;
  private globalWrite = 0;
  private waiting = 0;
  private readonly maxFile: number;
  private readonly maxTotal: number;
  private readonly storage: Store;
  private readonly env: Env;
  protected now(): number { return Date.now(); }
  constructor(ctx: { storage: Store }, env: Env) {
    this.storage = ctx.storage;
    this.env = env;
    this.maxFile = limit(env.MAX_FILE_BYTES, FILE_LIMIT);
    this.maxTotal = limit(env.MAX_TOTAL_BYTES, TOTAL_LIMIT);
  }
  private exclusive<T>(f: () => Promise<T>): Promise<T> {
    const work = this.queue.then(f);
    this.queue = work.catch(() => {});
    return work;
  }
  private async ledger(): Promise<Ledger> { return await this.storage.get<Ledger>("ledger") ?? INITIAL(); }
  private save(data: Ledger): Promise<void> { return this.storage.put("ledger", data); }
  private async arm(when: number): Promise<void> {
    const earliest = await this.storage.getAlarm();
    if (earliest === null || when < earliest) await this.storage.setAlarm(when);
  }
  private async rate(request: Request, write: boolean): Promise<void> {
    const current = Math.floor(this.now() / 60_000);
    if (current !== this.rateMinute) {
      this.rateMinute = current;
      this.clients.clear();
      this.globalRead = 0;
      this.globalWrite = 0;
    }
    const key = (write ? "w:" : "r:") + (await digest(request.headers.get("CF-Connecting-IP") ?? "local")).slice(0, 24);
    const n = this.clients.get(key) ?? 0;
    if (n >= (write ? 12 : 60)
        || (write ? this.globalWrite >= WRITES_PER_MINUTE : this.globalRead >= READS_PER_MINUTE)) fail(429, "rate_limited");
    this.clients.set(key, n + 1);
    if (write) this.globalWrite++; else this.globalRead++;
  }
  private url(request: Request, id: string): string {
    return new URL(`/d/${id}`, this.env.PUBLIC_ORIGIN ?? request.url).toString();
  }
  private info(request: Request, id: string, record: DocumentRecord) {
    return { id, url: this.url(request, id), expiresAt: new Date(record.expiresAt).toISOString(), maxBytes: this.maxFile };
  }
  private async invite(request: Request): Promise<string> {
    const invites = (this.env.BETA_UPLOAD_TOKENS ?? this.env.BETA_UPLOAD_TOKEN ?? "")
      .split(",").map(t => t.trim()).filter(t => TOKEN.test(t)).slice(0, MAX_IDS);
    if (!invites.length) fail(503, "beta_not_configured");
    const token = this.bearer(request);
    if (!TOKEN.test(token)) fail(401, "invalid_beta_invite");
    const hash = await digest(token);
    const allowed = await Promise.all(invites.map(digest));
    if (!allowed.some(candidate => equal(hash, candidate))) fail(401, "invalid_beta_invite");
    return hash;
  }
  private bearer(request: Request): string {
    return /^Bearer ([A-Za-z0-9_-]+)$/i.exec(request.headers.get("Authorization") ?? "")?.[1] ?? "";
  }
  private async authorize(request: Request, record?: DocumentRecord): Promise<void> {
    const token = this.bearer(request);
    if (!record || !TOKEN.test(token) || !equal(await digest(token), record.ownerHash)) fail(404, "document_not_found");
  }
  private async writeLimit(data: Ledger): Promise<void> {
    const day = Math.floor(this.now() / DAY);
    if (day !== data.day) { data.day = day; data.writes = 0; }
    if (data.writes >= DAILY_WRITES) fail(429, "daily_write_limit");
    data.writes++;
    await this.save(data);
  }
  private async upload(request: Request, data: Ledger, id: string, inviteHash: string, record?: DocumentRecord): Promise<Response> {
    await this.writeLimit(data);
    const bytes = await pdfBytes(request, this.maxFile);
    const existing = Object.values(data.records).flatMap(r => r.file ? [r.file] : []);
    const held = [...existing, ...data.garbage, ...data.pending];
    if (held.length >= MAX_OBJECTS || held.reduce((n, item) => n + item.size, 0) + bytes.length > this.maxTotal
       || (!record && Object.keys(data.records).length >= MAX_IDS)) fail(507, "storage_quota_reached");
    const ownerToken = record ? undefined : random(32);
    const ownerHash = record?.ownerHash ?? await digest(ownerToken!);
    const staged = { key: `doc-v1/${random(32)}`, size: bytes.length, notBefore: this.now() + STAGING_GRACE_MS };
    // Schedule recovery before recording the reservation or talking to R2.
    await this.arm(staged.notBefore);
    data.pending.push(staged);
    await this.save(data);
    await this.env.DOCUMENTS.put(staged.key, bytes);
    // The old object stays linked until the new object is fully stored.
    const expiresAt = this.now() + RETENTION_MS;
    const next: DocumentRecord = { ownerHash, inviteHash, expiresAt, file: { key: staged.key, size: staged.size }, revoked: false };
    if (record?.file) data.garbage.push(record.file);
    data.pending = data.pending.filter(item => item.key !== staged.key);
    data.records[id] = next;
    await this.arm(record?.file ? this.now() + 1000 : expiresAt);
    await this.save(data);
    if (record?.file) {
      try {
        await this.env.DOCUMENTS.delete(record.file.key);
        data.garbage = data.garbage.filter(item => item.key !== record.file!.key);
        await this.save(data);
      } catch { /* Atomically switched already; alarm retries cleanup. */ }
    }
    return json({ ...this.info(request, id, next), ...(ownerToken ? { ownerToken } : {}) }, record ? 200 : 201);
  }
  fetch(request: Request): Promise<Response> {
    if (this.waiting >= 24) return Promise.resolve(json({error: "busy"}, 429));
    this.waiting++;
    return this.exclusive(async () => {
      const { pathname } = new URL(request.url);
      const docs = /^\/api\/v1\/documents(?:\/([^/]+))?$/.exec(pathname);
      const publicMatch = /^\/d\/([^/]+)(?:\/(file|download))?$/.exec(pathname);
      const write = !!docs && ["POST", "PUT", "DELETE"].includes(request.method);
      try {
        await this.rate(request, write);
        if (docs) {
          const create = !docs[1] && request.method === "POST";
          if (!create && !docs[1]) fail(405, "method_not_allowed");
          const data = await this.ledger();
          if (create) {
            const inviteHash = await this.invite(request);
            if (Object.values(data.records).some(doc => doc.inviteHash === inviteHash)) fail(409, "invite_has_document");
            let id: string;
            do { id = random(24); } while (data.records[id]);
            return await this.upload(request, data, id, inviteHash);
          }
          const id = docs[1];
          if (!ID.test(id)) fail(404, "document_not_found");
          const record = data.records[id];
          await this.authorize(request, record);
          if (request.method === "GET") {
            const state = record.revoked ? "revoked" : this.now() >= record.expiresAt ? "expired" : "active";
            return json({ ...this.info(request, id, record), state });
          }
          if (request.method === "PUT") return await this.upload(request, data, id, record.inviteHash, record);
          if (request.method === "DELETE") {
            if (!record.revoked) {
              if (record.file) data.garbage.push(record.file);
              record.file = null; record.revoked = true;
              await this.arm(this.now() + 1000);
              await this.save(data);
            }
            return new Response(null, { status: 204, headers: headers() });
          }
          fail(405, "method_not_allowed");
        }
        if (publicMatch && ID.test(publicMatch[1])) {
          if (request.method !== "GET") return html(405, "<h1>Méthode non autorisée</h1>");
          const id = publicMatch[1];
          const record = (await this.ledger()).records[id];
          if (!record) return notFound();
          if (record.revoked || !record.file || this.now() >= record.expiresAt) return expired();
          if (!publicMatch[2]) {
            return html(200, `<h1>Document partagé</h1><p><a href="/d/${id}/file">Ouvrir le PDF</a> · <a href="/d/${id}/download">Télécharger le PDF</a></p><p>Ce partage est temporaire et peut être arrêté à tout moment.</p>`);
          }
          const object = await this.env.DOCUMENTS.get(record.file.key);
          if (this.now() >= record.expiresAt) { if (object) void object.body.cancel().catch(() => {}); return expired(); }
          if (!object) return html(503, "<h1>Le document est temporairement indisponible</h1>");
          return new Response(object.body, { headers: headers({
            "Content-Type": "application/pdf",
            "Content-Disposition": publicMatch[2] === "download"
              ? 'attachment; filename="document.pdf"' : 'inline; filename="document.pdf"', 
            "Content-Length": String(record.file.size),
            "Content-Security-Policy": "sandbox; default-src 'none'; frame-ancestors 'none'",
          }) });
        }
        return notFound();
      } catch (e) {
        if (e instanceof Problem) {
          if (docs) return json({ error: e.code }, e.status);
          return html(e.status, "<h1>Trop de requêtes</h1><p>Réessayez dans un instant.</p>");
        }
        // Do not log URLs, tokens, file names, or document contents.
        return docs ? json({ error: "service_unavailable" }, 503)
          : html(503, "<h1>Le service est temporairement indisponible</h1>");
      }
    }).finally(() => { this.waiting--; });
  }
  alarm(): Promise<void> {
    return this.exclusive(async () => {
      const data = await this.ledger();
      const now = this.now();
      for (const record of Object.values(data.records)) {
        if (record.file && record.expiresAt <= now) {
          data.garbage.push(record.file);
          record.file = null;
        }
      }
      const due = data.pending.filter(item => item.notBefore! <= now);
      data.pending = data.pending.filter(item => item.notBefore! > now);
      data.garbage.push(...due);
      // Persist detachment before any delete. Failed or interrupted deletes remain charged.
      await this.save(data);
      const remaining: Artifact[] = [];
      for (const item of data.garbage) {
        try { await this.env.DOCUMENTS.delete(item.key); }
        catch { remaining.push(item); }
      }
      data.garbage = remaining;
      await this.save(data);
      const next = Math.min(...Object.values(data.records).flatMap(r => r.file ? [r.expiresAt] : []),
        ...data.pending.map(p => p.notBefore!), ...(remaining.length ? [now + RETRY_MS] : []));
      if (Number.isFinite(next)) await this.storage.setAlarm(Math.max(this.now() + 1000, next));
    });
  }
}

export default {
  fetch(request: Request, env: Env): Promise<Response> {
    const { pathname } = new URL(request.url);
    if (!/^\/(?:api\/v1\/documents|d)(?:\/|$)/.test(pathname)) return Promise.resolve(notFound());
    if (env.PUBLIC_ORIGIN && new URL(request.url).origin !== env.PUBLIC_ORIGIN) {
      return Promise.resolve(notFound());
    }
    return env.COORDINATOR.get(env.COORDINATOR.idFromName("qr-documents-beta-v1")).fetch(request);
  },
};
