import crypto from "node:crypto";
import net from "node:net";

/** Constant-time Bearer token check. */
export function isAuthorized(req, expectedToken) {
  if (!expectedToken) return false;
  const header = req.headers.authorization || "";
  const match = /^Bearer\s+(.+)$/i.exec(header.trim());
  const presented = match ? match[1].trim() : "";
  if (!presented) return false;
  const a = Buffer.from(presented, "utf8");
  const b = Buffer.from(expectedToken, "utf8");
  if (a.length !== b.length) return false;
  return crypto.timingSafeEqual(a, b);
}

/**
 * Encrypts a JSON-serializable secret object using AES-256-GCM.
 * If no 64-hex key is supplied, derives a deterministic 32-byte key from fallback (warns in logs on startup).
 */
export function normalizeEncryptionKey(hexOrSecret) {
  const clean = (hexOrSecret || "").trim();
  if (/^[0-9a-fA-F]{64}$/.test(clean)) {
    return Buffer.from(clean, "hex");
  }
  return crypto.createHash("sha256").update(clean || "nivo-dev-ephemeral-key").digest();
}

export function encryptSecret(obj, keyBuf) {
  if (!obj) return null;
  const iv = crypto.randomBytes(12);
  const cipher = crypto.createCipheriv("aes-256-gcm", keyBuf, iv);
  const plaintext = Buffer.from(JSON.stringify(obj), "utf8");
  const encrypted = Buffer.concat([cipher.update(plaintext), cipher.final()]);
  const tag = cipher.getAuthTag();
  return Buffer.concat([iv, tag, encrypted]).toString("base64");
}

export function decryptSecret(encoded, keyBuf) {
  if (!encoded) return null;
  const raw = Buffer.from(encoded, "base64");
  if (raw.length < 28) throw new Error("Encrypted payload is too short");
  const iv = raw.subarray(0, 12);
  const tag = raw.subarray(12, 28);
  const body = raw.subarray(28);
  const decipher = crypto.createDecipheriv("aes-256-gcm", keyBuf, iv);
  decipher.setAuthTag(tag);
  const plaintext = Buffer.concat([decipher.update(body), decipher.final()]);
  return JSON.parse(plaintext.toString("utf8"));
}

/**
 * Checks whether an IPv4/IPv6 literal is loopback, private, link-local, CGNAT, or metadata space.
 */
export function isPrivateIP(ip) {
  const kind = net.isIP(ip);
  if (kind === 4) {
    const parts = ip.split(".").map(Number);
    const [a, b] = parts;
    if (a === 0 || a === 10 || a === 127) return true;
    if (a === 169 && b === 254) return true; // link-local / cloud metadata
    if (a === 172 && b >= 16 && b <= 31) return true;
    if (a === 192 && b === 168) return true;
    if (a === 100 && b >= 64 && b <= 127) return true; // CGNAT / Tailscale
    if (a >= 224) return true; // multicast / reserved
    return false;
  }
  if (kind === 6) {
    const lower = ip.toLowerCase();
    if (lower === "::1" || lower === "::") return true;
    if (lower.startsWith("fc") || lower.startsWith("fd")) return true; // ULA
    if (lower.startsWith("fe8") || lower.startsWith("fe9") || lower.startsWith("fea") || lower.startsWith("feb")) return true;
    if (lower.startsWith("::ffff:")) {
      return isPrivateIP(lower.slice(7));
    }
    return false;
  }
  return false;
}

/**
 * Strict SSRF guard for external URL fetching: only public HTTPS URLs are allowed.
 */
export function assertPublicHttpsURL(rawURL) {
  let parsed;
  try {
    parsed = new URL(rawURL);
  } catch {
    throw new Error("Invalid URL");
  }
  if (parsed.protocol !== "https:") {
    throw new Error("Only HTTPS URLs are allowed");
  }
  const host = parsed.hostname.toLowerCase().replace(/^\[|\]$/g, "");
  if (!host || host === "localhost" || host.endsWith(".localhost") || host.endsWith(".local") || host.endsWith(".internal")) {
    throw new Error("Internal host is forbidden");
  }
  if (net.isIP(host) && isPrivateIP(host)) {
    throw new Error("Private IP address is forbidden");
  }
  if (parsed.username || parsed.password) {
    throw new Error("Embedded credentials are forbidden");
  }
  return parsed;
}

/** Canonicalizes a URL for deduplication (strips tracking parameters and fragment). */
export function canonicalizeURL(rawURL) {
  const parsed = new URL(rawURL);
  parsed.hash = "";
  const drop = ["utm_source", "utm_medium", "utm_campaign", "utm_term", "utm_content", "spm", "fbclid", "gclid", "ref"];
  for (const k of [...parsed.searchParams.keys()]) {
    if (drop.includes(k.toLowerCase()) || k.toLowerCase().startsWith("utm_")) {
      parsed.searchParams.delete(k);
    }
  }
  parsed.searchParams.sort();
  let out = parsed.toString();
  if (out.endsWith("/") && parsed.pathname !== "/") out = out.slice(0, -1);
  return out;
}

/** Filters obvious secrets/PII lines from incoming Senses summaries before storing. */
const PRIVATE_PATTERNS = [
  /\b(password|passcode|otp|verification code|2fa|cvv|iban|api[_-]?key|bearer\s+[a-z0-9\-._~+/]+=*)\b/i,
  /(密码|验证码|口令|私钥|银行卡|身份证)/,
  /\bsk-[a-zA-Z0-9]{16,}\b/,
];

export function sanitizeSummaryLine(text, maxLen = 240) {
  const clean = String(text || "").replace(/\s+/g, " ").trim();
  if (clean.length < 2) return null;
  if (PRIVATE_PATTERNS.some((re) => re.test(clean))) return null;
  return clean.slice(0, maxLen);
}

const SVG_EXT_RE = /\.svg(?:$|[?#&/])/i;
const SVG_QUERY_RE = /(?:^|[?&])(?:format|fmt|fm|type|ext)=svg(?:$|[&#])/i;
const TRACKING_IMAGE_RE = /(?:^|[^a-z0-9])(1x1|pixel|tracker|spacer)(?:$|[^a-z0-9])/i;
const NOISE_IMAGE_RE = /(?:^|[^a-z0-9])(favicon|icon|logo|avatar)(?:$|[^a-z0-9])/i;

function decodeBasicEntities(str) {
  return String(str || "")
    .replace(/&amp;/g, "&")
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">")
    .replace(/&quot;/g, '"')
    .replace(/&#39;|&#x27;/gi, "'");
}

/**
 * Resolves a candidate image URL against `baseURL` and enforces public HTTPS only.
 * Rejects data:/blob:/javascript:/about:, SVG assets (including `.svg?...`),
 * tracking pixels, and optionally icon/logo/avatar assets for `<img>` fallback.
 */
export function resolveSafeImageURL(rawURL, baseURL = "", { skipNoiseTokens = false } = {}) {
  const decoded = decodeBasicEntities(rawURL).trim();
  if (!decoded) return null;
  if (/^(?:data|javascript|blob|about|file):/i.test(decoded)) return null;

  let candidate = decoded;
  if (!/^https?:\/\//i.test(candidate)) {
    if (candidate.startsWith("//")) {
      candidate = `https:${candidate}`;
    } else if (baseURL) {
      try {
        candidate = new URL(candidate, baseURL).toString();
      } catch {
        return null;
      }
    } else {
      return null;
    }
  }

  let parsed;
  try {
    parsed = assertPublicHttpsURL(candidate);
  } catch {
    return null;
  }

  const pathAndQuery = `${parsed.pathname}${parsed.search}${parsed.hash}`.toLowerCase();
  if (SVG_EXT_RE.test(pathAndQuery) || pathAndQuery.includes("svg+xml") || SVG_QUERY_RE.test(parsed.search)) {
    return null;
  }
  if (TRACKING_IMAGE_RE.test(pathAndQuery)) {
    return null;
  }
  if (skipNoiseTokens && NOISE_IMAGE_RE.test(pathAndQuery)) {
    return null;
  }

  return parsed.toString();
}
