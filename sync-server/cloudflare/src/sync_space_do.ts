import { DurableObject } from "cloudflare:workers";

export interface Env {
  SYNC_SCOPE: DurableObjectNamespace<SyncSpaceDO>;
  SYNC_BLOBS: R2Bucket;
  SYNC_API_TOKENS?: string;
}

const MAX_OP_BYTES = 4 * 1024 * 1024;
const MAX_PULL_LIMIT = 200;

interface IncomingOp {
  clientOpId: string;
  hlc: string;
  cipherBase64: string;
}

interface PushBody {
  expectedSeq: number;
  ops: IncomingOp[];
}

interface WsAttachment {
  deviceId: string;
  authenticated: boolean;
  since: number;
}

function base64ToBytes(b64: string): Uint8Array {
  const binary = atob(b64);
  const out = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) {
    out[i] = binary.charCodeAt(i);
  }
  return out;
}

function bytesToBase64(bytes: Uint8Array): string {
  let binary = "";
  const chunk = 0x8000;
  for (let i = 0; i < bytes.length; i += chunk) {
    binary += String.fromCharCode(...bytes.subarray(i, i + chunk));
  }
  return btoa(binary);
}

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8" },
  });
}

/**
 * 单个同步作用域（空间级或全局级）对应的 SQLite Durable Object。
 * 仅存储加密信封与单调递增 `server_seq`，不接触明文与密钥。
 */
export class SyncSpaceDO extends DurableObject<Env> {
  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    this.ctx.blockConcurrencyWhile(async () => {
      this.ctx.storage.sql.exec(`
        CREATE TABLE IF NOT EXISTS space_meta (
          id INTEGER PRIMARY KEY CHECK(id = 1),
          cipher_bytes BLOB NOT NULL,
          created_ms INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS sync_ops (
          server_seq INTEGER PRIMARY KEY AUTOINCREMENT,
          client_op_id TEXT NOT NULL UNIQUE,
          device_id TEXT NOT NULL,
          hlc TEXT NOT NULL,
          cipher_bytes BLOB NOT NULL,
          created_ms INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS sync_ops_seq_idx ON sync_ops(server_seq);
      `);
      // 休眠期间自动应答 ping，不计入唤醒 CPU。
      this.ctx.setWebSocketAutoResponse(
        new WebSocketRequestResponsePair("ping", "pong"),
      );
    });
  }

  private latestSeq(): number {
    const row = this.ctx.storage.sql
      .exec<{ seq: number }>(
        "SELECT COALESCE(MAX(server_seq), 0) AS seq FROM sync_ops",
      )
      .one();
    return Number(row.seq ?? 0);
  }

  async fetch(request: Request): Promise<Response> {
    const url = new URL(request.url);
    const parts = url.pathname.split("/").filter(Boolean);
    // /v1/scopes/:scopeId/<action>
    const action = parts[3] ?? "";
    const deviceId = request.headers.get("X-Cubird-Device-Id") ?? "unknown";

    if (action === "stream") {
      return this.handleWebSocket(request, url, deviceId);
    }
    if (action === "meta" && request.method === "GET") {
      return this.handleGetMeta();
    }
    if (action === "init" && request.method === "POST") {
      return this.handleInitMeta(request);
    }
    if (action === "ops" && request.method === "GET") {
      return this.handlePullOps(url);
    }
    if (action === "ops" && request.method === "POST") {
      return this.handlePushOps(request, deviceId);
    }
    return jsonResponse({ error: "not_found" }, 404);
  }

  private handleGetMeta(): Response {
    const rows = this.ctx.storage.sql
      .exec<{ cipher_bytes: ArrayBuffer }>(
        "SELECT cipher_bytes FROM space_meta WHERE id = 1",
      )
      .toArray();
    if (rows.length === 0) {
      return jsonResponse({ error: "meta_not_found" }, 404);
    }
    return new Response(new Uint8Array(rows[0].cipher_bytes), {
      status: 200,
      headers: { "content-type": "application/octet-stream" },
    });
  }

  private async handleInitMeta(request: Request): Promise<Response> {
    const existing = this.ctx.storage.sql
      .exec<{ c: number }>("SELECT COUNT(*) AS c FROM space_meta")
      .one();
    if (Number(existing.c ?? 0) > 0) {
      return jsonResponse(
        { error: "meta_already_exists", serverSeq: this.latestSeq() },
        409,
      );
    }
    const bytes = new Uint8Array(await request.arrayBuffer());
    if (bytes.byteLength === 0 || bytes.byteLength > 256 * 1024) {
      return jsonResponse({ error: "invalid_meta_size" }, 400);
    }
    this.ctx.storage.sql.exec(
      "INSERT INTO space_meta(id, cipher_bytes, created_ms) VALUES (1, ?, ?)",
      bytes,
      Date.now(),
    );
    return jsonResponse({ serverSeq: this.latestSeq() }, 201);
  }

  private handlePullOps(url: URL): Response {
    const sinceRaw = url.searchParams.get("since") ?? "0";
    const limitRaw = url.searchParams.get("limit") ?? String(MAX_PULL_LIMIT);
    const since = Number(sinceRaw);
    const limit = Math.min(
      MAX_PULL_LIMIT,
      Math.max(1, Number(limitRaw) || MAX_PULL_LIMIT),
    );
    if (!Number.isInteger(since) || since < 0) {
      return jsonResponse({ error: "invalid_since" }, 400);
    }

    const rows = this.ctx.storage.sql
      .exec<{
        server_seq: number;
        client_op_id: string;
        device_id: string;
        hlc: string;
        cipher_bytes: ArrayBuffer;
        created_ms: number;
      }>(
        "SELECT server_seq, client_op_id, device_id, hlc, cipher_bytes, created_ms " +
          "FROM sync_ops WHERE server_seq > ? ORDER BY server_seq ASC LIMIT ?",
        since,
        limit + 1,
      )
      .toArray();

    const hasMore = rows.length > limit;
    const page = hasMore ? rows.slice(0, limit) : rows;
    const nextSeq =
      page.length > 0 ? Number(page[page.length - 1].server_seq) : since;

    return jsonResponse({
      ops: page.map((row) => ({
        serverSeq: Number(row.server_seq),
        clientOpId: row.client_op_id,
        deviceId: row.device_id,
        hlc: row.hlc,
        cipherBase64: bytesToBase64(new Uint8Array(row.cipher_bytes)),
        createdMs: Number(row.created_ms),
      })),
      nextSeq,
      hasMore,
    });
  }

  private async handlePushOps(
    request: Request,
    deviceId: string,
  ): Promise<Response> {
    let body: PushBody;
    try {
      body = (await request.json()) as PushBody;
    } catch {
      return jsonResponse({ error: "invalid_json" }, 400);
    }
    if (
      !body ||
      !Number.isInteger(body.expectedSeq) ||
      !Array.isArray(body.ops)
    ) {
      return jsonResponse({ error: "invalid_payload" }, 400);
    }

    const currentSeq = this.latestSeq();
    if (body.expectedSeq !== currentSeq) {
      return jsonResponse({ error: "version_conflict", currentSeq }, 409);
    }

    let acceptedCount = 0;
    let deduplicatedCount = 0;
    const nowMs = Date.now();

    for (const op of body.ops) {
      if (!op?.clientOpId || typeof op.cipherBase64 !== "string") {
        return jsonResponse({ error: "invalid_op" }, 400);
      }
      const cipherBytes = base64ToBytes(op.cipherBase64);
      if (cipherBytes.byteLength > MAX_OP_BYTES) {
        return jsonResponse(
          { error: "op_too_large", maxBytes: MAX_OP_BYTES },
          413,
        );
      }
      const exists = this.ctx.storage.sql
        .exec<{ c: number }>(
          "SELECT COUNT(*) AS c FROM sync_ops WHERE client_op_id = ?",
          op.clientOpId,
        )
        .one();
      if (Number(exists.c ?? 0) > 0) {
        deduplicatedCount++;
        continue;
      }
      this.ctx.storage.sql.exec(
        "INSERT INTO sync_ops(client_op_id, device_id, hlc, cipher_bytes, created_ms) VALUES (?, ?, ?, ?, ?)",
        op.clientOpId,
        deviceId,
        op.hlc ?? "",
        cipherBytes,
        nowMs,
      );
      acceptedCount++;
    }

    const nextSeq = this.latestSeq();
    if (acceptedCount > 0) {
      this.broadcastCursor(nextSeq, deviceId);
    }
    return jsonResponse({
      serverSeq: nextSeq,
      acceptedCount,
      deduplicatedCount,
    });
  }

  private handleWebSocket(
    request: Request,
    url: URL,
    deviceId: string,
  ): Response {
    if (request.headers.get("Upgrade") !== "websocket") {
      return jsonResponse({ error: "expected_websocket" }, 426);
    }
    const since = Math.max(0, Number(url.searchParams.get("since") ?? "0") || 0);
    const pair = new WebSocketPair();
    const [client, server] = Object.values(pair);

    // Worker 入口已校验证书/Bearer；此处标记为已鉴权（若无头鉴权则在首帧校验）。
    const preAuth = request.headers.get("X-Cubird-Auth-Ok") === "1";
    const attachment: WsAttachment = {
      deviceId,
      authenticated: preAuth,
      since,
    };
    server.serializeAttachment(attachment);
    this.ctx.acceptWebSocket(server);

    if (preAuth) {
      const seq = this.latestSeq();
      if (seq > since) {
        server.send(JSON.stringify({ type: "cursor", seq, originDeviceId: null }));
      }
    }

    return new Response(null, { status: 101, webSocket: client });
  }

  async webSocketMessage(
    ws: WebSocket,
    message: string | ArrayBuffer,
  ): Promise<void> {
    if (typeof message !== "string") return;
    const att = (ws.deserializeAttachment() as WsAttachment | null) ?? {
      deviceId: "unknown",
      authenticated: false,
      since: 0,
    };
    let parsed: { type?: string; token?: string; since?: number; deviceId?: string };
    try {
      parsed = JSON.parse(message);
    } catch {
      return;
    }

    if (parsed.type === "auth" && !att.authenticated) {
      const ok = await verifyToken(parsed.token ?? "", this.env.SYNC_API_TOKENS);
      if (!ok) {
        ws.close(4401, "unauthorized");
        return;
      }
      const nextSince =
        typeof parsed.since === "number" && parsed.since >= 0
          ? parsed.since
          : att.since;
      ws.serializeAttachment({
        deviceId: parsed.deviceId || att.deviceId,
        authenticated: true,
        since: nextSince,
      } satisfies WsAttachment);
      ws.send(JSON.stringify({ type: "auth_ok", seq: this.latestSeq() }));
      const seq = this.latestSeq();
      if (seq > nextSince) {
        ws.send(JSON.stringify({ type: "cursor", seq, originDeviceId: null }));
      }
      return;
    }

    if (!att.authenticated) {
      ws.close(4401, "unauthorized");
      return;
    }

    if (parsed.type === "ping") {
      ws.send(JSON.stringify({ type: "pong", serverTimeMs: Date.now() }));
    }
  }

  async webSocketClose(ws: WebSocket, code: number, reason: string): Promise<void> {
    ws.close(code, reason);
  }

  private broadcastCursor(seq: number, originDeviceId: string): void {
    const payload = JSON.stringify({ type: "cursor", seq, originDeviceId });
    for (const ws of this.ctx.getWebSockets()) {
      const att = ws.deserializeAttachment() as WsAttachment | null;
      if (!att?.authenticated) continue;
      try {
        ws.send(payload);
      } catch {
        // 失效连接由运行时关闭。
      }
    }
  }
}

export async function sha256Hex(input: string): Promise<string> {
  const data = new TextEncoder().encode(input);
  const digest = await crypto.subtle.digest("SHA-256", data);
  return [...new Uint8Array(digest)]
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

function timingSafeEqual(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) {
    diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  }
  return diff === 0;
}

export async function verifyToken(
  presented: string,
  configured: string | undefined,
): Promise<boolean> {
  if (!presented || !configured) return false;
  const presentedHash = await sha256Hex(presented);
  const candidates = configured
    .split(",")
    .map((s) => s.trim())
    .filter(Boolean);
  for (const item of candidates) {
    const expectedHash = /^[a-f0-9]{64}$/i.test(item)
      ? item.toLowerCase()
      : await sha256Hex(item);
    if (timingSafeEqual(presentedHash, expectedHash)) {
      return true;
    }
  }
  return false;
}
