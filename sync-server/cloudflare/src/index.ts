import { Env, SyncSpaceDO, verifyToken } from "./sync_space_do";

export { SyncSpaceDO };

const MAX_BLOB_BYTES = 90 * 1024 * 1024;
const SHA256_RE = /^[a-f0-9]{64}$/;
const SCOPE_ID_RE = /^[a-zA-Z0-9._:-]{1,128}$/;

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8" },
  });
}

function blobKey(scopeId: string, sha256: string): string {
  return `${scopeId}/${sha256.slice(0, 2)}/${sha256}.enc`;
}

function extractBearer(request: Request): string {
  const header = request.headers.get("Authorization") ?? "";
  const match = header.match(/^Bearer\s+(.+)$/i);
  return match ? match[1].trim() : "";
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);
    const parts = url.pathname.split("/").filter(Boolean);

    if (parts.length === 2 && parts[0] === "v1" && parts[1] === "health") {
      return json({ ok: true, protocol: 1, serverTimeMs: Date.now() });
    }

    if (parts.length < 4 || parts[0] !== "v1" || parts[1] !== "scopes") {
      return json({ error: "not_found" }, 404);
    }

    const scopeId = decodeURIComponent(parts[2]);
    if (!SCOPE_ID_RE.test(scopeId)) {
      return json({ error: "invalid_scope_id" }, 400);
    }
    const action = parts[3];
    const isWsUpgrade =
      action === "stream" && request.headers.get("Upgrade") === "websocket";

    // HTTP 请求统一走 Bearer 鉴权；WS 允许首帧 auth 以避免 Token 落入 URL 日志。
    const bearer = extractBearer(request);
    let authOk = false;
    if (bearer) {
      authOk = await verifyToken(bearer, env.SYNC_API_TOKENS);
      if (!authOk) return json({ error: "unauthorized" }, 401);
    } else if (!isWsUpgrade) {
      return json({ error: "unauthorized" }, 401);
    }

    // 附件流式接口：直接透传到 R2 Binding，不经过 DO 内存。
    if (action === "blobs") {
      if (parts.length === 5 && parts[4] === "check" && request.method === "POST") {
        let body: { sha256List?: string[] };
        try {
          body = (await request.json()) as { sha256List?: string[] };
        } catch {
          return json({ error: "invalid_json" }, 400);
        }
        const list = body?.sha256List;
        if (!Array.isArray(list) || list.length > 200) {
          return json({ error: "invalid_sha_list" }, 400);
        }
        const missing: string[] = [];
        for (const sha of list) {
          if (typeof sha !== "string" || !SHA256_RE.test(sha)) continue;
          const head = await env.SYNC_BLOBS.head(blobKey(scopeId, sha));
          if (!head) missing.push(sha);
        }
        return json({ missing });
      }

      if (parts.length === 5 && SHA256_RE.test(parts[4])) {
        const sha = parts[4];
        const key = blobKey(scopeId, sha);
        if (request.method === "PUT") {
          const contentLength = Number(request.headers.get("content-length") ?? "0");
          if (contentLength > MAX_BLOB_BYTES) {
            return json({ error: "blob_too_large", maxBytes: MAX_BLOB_BYTES }, 413);
          }
          if (!request.body) {
            return json({ error: "empty_body" }, 400);
          }
          const obj = await env.SYNC_BLOBS.put(key, request.body, {
            httpMetadata: { contentType: "application/octet-stream" },
          });
          return json({ sha256: sha, bytes: obj?.size ?? contentLength }, 201);
        }
        if (request.method === "GET") {
          const obj = await env.SYNC_BLOBS.get(key);
          if (!obj) return json({ error: "blob_not_found" }, 404);
          return new Response(obj.body, {
            status: 200,
            headers: {
              "content-type": "application/octet-stream",
              "etag": obj.httpEtag,
            },
          });
        }
      }
      return json({ error: "invalid_blob_request" }, 400);
    }

    // 其余元数据、ops 与 WebSocket 流路由到作用域对应的 SQLite Durable Object。
    const stub = env.SYNC_SCOPE.get(env.SYNC_SCOPE.idFromName(scopeId));
    const forwardedHeaders = new Headers(request.headers);
    forwardedHeaders.set("X-Cubird-Auth-Ok", authOk ? "1" : "0");
    return stub.fetch(
      new Request(request.url, {
        method: request.method,
        headers: forwardedHeaders,
        body: request.method === "GET" || request.method === "HEAD" ? undefined : request.body,
      }),
    );
  },
} satisfies ExportedHandler<Env>;
