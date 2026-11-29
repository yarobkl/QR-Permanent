# QR Permanent · Documents par QR
Beta prototype, not deployed. No real documents, subscriptions, Apple workflows or cloud resources were used.

## Run and verify
- Node 24+ and `npm test` exercise the real Worker and coordinator code via an in-memory HTTP/storage/R2 stub using synthetic PDFs. No dependencies or cloud credentials.
- `npm run dev` serves an ephemeral demo at `http://127.0.0.1:8787` and prints its local invite. The data disappear when stopped. Use only generated demo files:
  ```sh
  curl -fsS http://127.0.0.1:8787/fixture.pdf -o /tmp/qr-fixture.pdf
  curl -fsS -X POST http://127.0.0.1:8787/api/v1/documents \
    -H "Authorization: Bearer YOUR_LOCAL_INVITE" \
    -H "Content-Type: application/pdf" -H "X-QR-Consent: share-link-v1" \
    --data-binary @/tmp/qr-fixture.pdf
  ```
  Open the returned `url` in a browser. This loopback stub does not simulate Cloudflare timeouts, cross-isolate forwarding, quota enforcement by the provider, or Safari’s native reader.
- `wrangler.toml` declares the Workers/SQLite Durable Object/R2 bindings for a future staging runtime. If Wrangler is available, exercise `wrangler dev --local` with a synthetic fixture and a local `.dev.vars`, then run a real iPhone scan/preview/download test on an authorized HTTPS staging deployment before enabling the feature. Do not create real resources until approved.

## iOS contract
| Endpoint | Headers and body | Result |
|---|---|---|
| `POST /api/v1/documents` | Invite bearer, `Content-Type: application/pdf`, `X-QR-Consent: share-link-v1`; raw PDF bytes | 201 `{id,url,ownerToken,expiresAt,maxBytes}` |
| `PUT /api/v1/documents/{id}` | Owner bearer, same PDF type/explicit consent; raw original PDF to renew or new PDF to replace | 200 `{id,url,expiresAt,maxBytes}`, unchanged URL |
| `GET /api/v1/documents/{id}` | Owner bearer | 200 `{id,url,expiresAt,maxBytes,state}`, state `active\|expired\|revoked` |
| `DELETE /api/v1/documents/{id}` | Owner bearer | 204 on revocation, including a repeated revoke |
| `GET /d/{id}` | None | Public viewer, 410 for expired/revoked |
| `GET /d/{id}/file`, `GET /d/{id}/download` | None | PDF inline or explicit attachment, respectively; 410 for expired/revoked |

Bearer form: `Authorization: Bearer <token>`. Identifiers and owner tokens are distinct opaque values; store the token only in Keychain and never in the QR, app logs, screenshots, or share sheet. Expiry is an absolute ISO 8601 UTC timestamp with milliseconds, exactly 15 × 24h after a successful upload. 2 MiB default per PDF (2,097,152 bytes). Single scoped beta invite per owner, one stable link per invite, even after expiration/revocation: PUT on the same ID. There is no self-serve owner-token recovery: do not discard the token on revocation/expiry. A lost token or an interrupted response during first creation requires manual beta support. The global 128 ID cap includes retained identity/owner digests and empty tombstones. There is no web write or document list.

API failures are JSON `{error:string}`: 401 invalid invite; 404 invalid ID/owner; 409 invite already used; 413 size cap; 415 non-PDF; 428 confirmation absent; 429 temporary/daily rate cap; 503 storage/service failure; 507 reserved storage full. Retry or check owner state on an ambiguous network failure; the API never reports success before a durable replacement. Never silently truncate or overwrite the local file.

## Quotas, storage and privacy
- R2 bucket must be dedicated to this feature, Standard storage, with no `r2.dev` link and no public bucket/custom domain. Attach the Worker to a separate QR-only HTTPS origin and pin its exact `PUBLIC_ORIGIN` (without a trailing slash). Set `BETA_UPLOAD_TOKENS` as a Worker secret with comma-separated independent CSPRNG 32-byte base64url tokens; never embed a shared beta secret in an iOS binary. Keep observability/request URL logging off for the QR host, and do not apply a Cache Everything rule.
- The app asks before every upload: “Ce PDF sera hébergé pendant 15 jours. Toute personne qui a le QR ou le lien pourra l’ouvrir et le télécharger, sans compte. Évitez les documents sensibles. Arrêter le partage ne supprime pas les copies déjà téléchargées.” Nothing leaves the device before explicit consent; the API requires its revision marker. No text indexing/AI, tracking pixels, external fonts or other third-party services on the viewer.
- Only the latest version may be opened after replacement. The prior file is detached atomically, then deleted; if physical deletion fails, retries are persisted. At expiration, new reads are blocked by timestamp regardless of alarm timing. Revocation makes new reads fail immediately. Downloads that started beforehand and copies outside this service are not recalled. Data deletion can lag expiry during an incident; an optional 17-day R2 lifecycle on the private dedicated prefix is a defense in depth for orphaned blobs, not access-control or exact read-expiry. Metadata contains an opaque ID, hashes of credentials, timestamps and blob references, no original file names.
- Hard application limits: 64 MiB aggregate, including files pending upload and physical deletion; 128 simultaneously reserved objects; 128 lifetime IDs; 300 authorized write attempts per UTC day; per-minute traffic limits (per network identity and global) and bounded concurrent queue/upload. The file stream is capped even without a declared size. Core metrics must be monitored before general launch, and rate limiting currently acts after a request reaches Workers/DO, so does not cap billing/availability exposure under public request abuse. On a real staging zone consider WAF/rate limiting and explicit budget alerting. Swapping/cleanup is a beta singleton and not an architecture for high public traffic.
- R2's published monthly free inclusion for Standard storage is 10 GB-month, 1 million Class A and 10 million Class B requests; an R2 subscription checkout is required on accounts without it, and overages can cost money. Free SQLite-backed Durable Object compute/storage has separate quotas. These are account-level allowances, not a guarantee of zero cost for this app. Sources: [R2 Pricing](https://developers.cloudflare.com/r2/pricing/), [R2 setup](https://developers.cloudflare.com/r2/get-started/), [Durable Objects pricing](https://developers.cloudflare.com/durable-objects/platform/pricing/).
- The PDF header/trailer check and restrictive headers are not full malicious-content detection. The QR ID is an unguessable link, not login protection; its holder can forward it. For a wider launch, review isolated origin, document/content security scanning and abuse controls separately. An authorized user must verify the App Store privacy disclosure and applicable jurisdiction before any production publication.
