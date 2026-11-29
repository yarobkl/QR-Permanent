import { DocumentCoordinator } from "../src/worker.ts";
export const firstInvite = "A".repeat(43);
export const secondInvite = "B".repeat(43);
export function makeStub(config = {}) {
  const kv = new Map(), objects = new Map();
  const day = Date.UTC(2026, 10, 29, 10);
  let current = day, alarmTime = null;
  let failure = { put: false, ambiguousPut: false, delete: false, commit: false };
  const stats = { puts: 0, deletes: 0 };
  const storage = {
    async get(k) { return kv.has(k) ? structuredClone(kv.get(k)) : undefined; },
    async put(k,v) {
      if (failure.commit && kv.get(k)?.pending.length && v.pending.length === 0 && Object.keys(v.records).length) throw Error("synthetic commit failure");
      kv.set(k, structuredClone(v));
    },
    async getAlarm() { return alarmTime; },
    async setAlarm(n) { alarmTime = n; }
  };
  const env = {
    ...(config.BETA_UPLOAD_TOKENS === undefined ? {BETA_UPLOAD_TOKENS: [firstInvite,secondInvite].join(",")} : {}),
    PUBLIC_ORIGIN: "https://qr.example.test",
    ...config,
    DOCUMENTS: {
      async put(k, bytes) {
        stats.puts++;
        if (failure.put) throw Error("synthetic R2 put failure");
        objects.set(k, bytes.slice());
        if (failure.ambiguousPut) throw Error("synthetic R2 ambiguous put");
      },
      async get(k) {
        const body = objects.get(k);
        return body ? {body: new Blob([body]).stream()} : null;
      },
      async delete(k) {
        stats.deletes++;
        if (failure.delete) throw Error("synthetic R2 delete failure");
        objects.delete(k);
      }
    },
  };
  class Sim extends DocumentCoordinator {
    now() { return current; }
  }
  let object = new Sim({storage}, env);
  env.COORDINATOR = {idFromName(name) { return name; }, get() { return object; }};
  return {
    env, stats, failure, day, objects, kv,
    current: () => current,
    advance(n) { current += n; },
    setTime(n) { current = n; },
    alarmTime: () => alarmTime,
    async runAlarm() { alarmTime = null; await object.alarm(); },
    reboot() { object = new Sim({storage}, env); },
  };
}
export function pdf(title = "QA PDF") {
  const stream = `BT /F1 18 Tf 20 100 Td (${title}) Tj ET\n`;
  const objects = [
    "<< /Type /Catalog /Pages 2 0 R >>",
    "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
    "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] /Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>",
    `<< /Length ${stream.length} >>\nstream\n${stream}endstream`,
    "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
  ];
  let out = "%PDF-1.4\n";
  const offsets = [0];
  for (const [i,obj] of objects.entries()) {
    offsets.push(out.length);
    out += `${i+1} 0 obj\n${obj}\nendobj\n`;
  }
  const xref = out.length;
  out += `xref\n0 ${offsets.length}\n0000000000 65535 f \n`;
  for (const offset of offsets.slice(1)) out += `${String(offset).padStart(10, "0")} 00000 n \n`;
  return out + `trailer\n<< /Size ${offsets.length} /Root 1 0 R >>\nstartxref\n${xref}\n%%EOF\n`;
}
