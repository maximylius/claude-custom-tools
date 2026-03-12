#!/usr/bin/env node
/**
 * Thunderbird Email MCP Server — pure Node.js, no Python subprocess.
 *
 * Mbox parsing is done inline, eliminating ~200ms Python startup overhead.
 *
 * Stdio MCP tools:
 *   run_fetch_emails  — parses Thunderbird mbox files, returns JSON
 *   read_file         — reads any file in the email-tool directory
 *
 * HTTP sidecar on localhost:37542:
 *   GET  /ping        — health check
 *   GET  /selection   — read active_mail_account_folders.json
 *   POST /selection   — write active_mail_account_folders.json (called by artifact.html)
 */

import { Server } from "@modelcontextprotocol/sdk/server/index.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import {
  CallToolRequestSchema,
  ListToolsRequestSchema,
} from "@modelcontextprotocol/sdk/types.js";
import { readFileSync, existsSync, readdirSync, statSync } from "fs";
import { join, resolve, dirname, sep } from "path";
import { fileURLToPath } from "url";

const __dirname = dirname(fileURLToPath(import.meta.url));
const TOOL_DIR  = resolve(__dirname, "..");

// ═══════════════════════════════════════════════════════════════════════════════
//  THUNDERBIRD PARSING — INLINE (no subprocess)
// ═══════════════════════════════════════════════════════════════════════════════

// ─── Profile Discovery ────────────────────────────────────────────────────────

function findDefaultProfile() {
  const tbBase = join(process.env.APPDATA || "", "Thunderbird");
  const iniPath = join(tbBase, "profiles.ini");
  if (existsSync(iniPath)) {
    const ini = readFileSync(iniPath, "utf8");
    const m   = ini.match(/^\[Install[A-F0-9]+\]\r?\nDefault=([^\r\n]+)/mi);
    if (m) {
      const p = join(tbBase, m[1].trim());
      if (existsSync(p)) return p;
    }
  }
  const profDir = join(tbBase, "Profiles");
  if (existsSync(profDir)) {
    const dirs = readdirSync(profDir).filter(d => d.includes(".default")).sort();
    const pref = dirs.find(d => d.includes("default-release")) || dirs[0];
    if (pref) return join(profDir, pref);
  }
  return null;
}

// ─── Account Map (from prefs.js) ─────────────────────────────────────────────

function getAccountMap(profileDir) {
  const prefsFile = join(profileDir, "prefs.js");
  if (!existsSync(prefsFile)) return {};
  const content = readFileSync(prefsFile, "utf8");

  // Parse server properties
  const servers = {};
  for (const m of content.matchAll(/user_pref\("mail\.server\.(server\d+)\.(\w[\w-]*)"\s*,\s*"([^"]+)"\)/g)) {
    const [, sid, key, val] = m;
    servers[sid] ??= {};
    servers[sid][key] = val;
  }

  // Parse identity emails
  const identityEmail = {};
  for (const m of content.matchAll(/user_pref\("mail\.identity\.(id\d+)\.useremail"\s*,\s*"([^"]+)"\)/g)) {
    identityEmail[m[1]] = m[2].toLowerCase();
  }

  // Build account → dir map
  const accountMap = {};
  for (const m of content.matchAll(/user_pref\("mail\.account\.(account\d+)\.server"\s*,\s*"([^"]+)"\)/g)) {
    const [, accId, srvId] = m;

    let email = null;
    const idm = content.match(new RegExp(`mail\\.account\\.${accId}\\.identities",\\s*"([^"]+)"`));
    if (idm) email = identityEmail[idm[1].split(",")[0].trim()];

    const s = servers[srvId] || {};
    if (!email && s.userName?.includes("@")) email = s.userName.toLowerCase();
    if (!email || !["imap", "pop3"].includes(s.type)) continue;

    let dirPath = null;
    if (s["directory-rel"]) {
      const rel = s["directory-rel"].replace(/^\[ProfD\]/, "").replace(/\//g, sep).replace(/^[/\\]/, "");
      dirPath = join(profileDir, rel);
    } else if (s.hostname) {
      dirPath = join(profileDir, s.type === "imap" ? "ImapMail" : "Mail", s.hostname);
    }
    if (dirPath) accountMap[email] = { dir: dirPath, hostname: s.hostname || "", type: s.type };
  }
  return accountMap;
}

// ─── Folder List ──────────────────────────────────────────────────────────────

const SKIP_EXTS  = new Set([".msf",".dat",".log",".sqlite",".db",".bin",".json",".html",".lz4",".txt"]);
const SKIP_NAMES = new Set(["locker","lock","rules.dat","filterlog.html","msgfilterrules.dat"]);

function getFolderList(dir, prefix = "") {
  if (!existsSync(dir)) return [];
  const folders = [];
  for (const item of readdirSync(dir).sort()) {
    const full = join(dir, item);
    const st   = statSync(full);
    if (st.isFile()) {
      const ext = item.includes(".") ? "." + item.split(".").pop().toLowerCase() : "";
      if (!SKIP_EXTS.has(ext) && !SKIP_NAMES.has(item.toLowerCase()) && !item.startsWith("."))
        folders.push(prefix ? `${prefix}/${item}` : item);
    } else if (st.isDirectory() && item.endsWith(".sbd")) {
      const parent = item.slice(0, -4);
      folders.push(...getFolderList(full, prefix ? `${prefix}/${parent}` : parent));
    }
  }
  return folders;
}

function resolveMboxPath(serverDir, folderName) {
  const parts = folderName.split("/");
  let p = serverDir;
  for (let i = 0; i < parts.length - 1; i++) p = join(p, parts[i] + ".sbd");
  return join(p, parts[parts.length - 1]);
}

// ─── MIME Header Decoding ─────────────────────────────────────────────────────

function decodeMimeWords(str) {
  if (!str) return "";
  return str.replace(/=\?([^?]+)\?([BQbq])\?([^?]*)\?=/g, (_, charset, enc, encoded) => {
    try {
      let buf;
      if (enc.toUpperCase() === "B") {
        buf = Buffer.from(encoded, "base64");
      } else {
        const bytes = [];
        let i = 0;
        const s = encoded.replace(/_/g, " ");
        while (i < s.length) {
          if (s[i] === "=" && i + 2 < s.length) {
            bytes.push(parseInt(s.slice(i + 1, i + 3), 16));
            i += 3;
          } else { bytes.push(s.charCodeAt(i++)); }
        }
        buf = Buffer.from(bytes);
      }
      const cs = charset.toLowerCase().replace(/[-]/g, "");
      return buf.toString(cs.startsWith("utf") ? "utf8" : "latin1");
    } catch { return encoded; }
  }).trim();
}

// ─── Date Parsing ─────────────────────────────────────────────────────────────

function parseEmailDate(str) {
  if (!str) return null;
  const cleaned = str.replace(/\([^)]*\)/g, "").replace(/^[A-Za-z]{2,3},\s*/, "").trim();
  const d = new Date(cleaned);
  return isNaN(d.getTime()) ? null : d;
}

// ─── ID Encoding ──────────────────────────────────────────────────────────────

function buildId(account, folder, msgId) {
  return Buffer.from(`${account}\t${folder}\t${msgId}`, "utf8").toString("base64");
}

function parseId(composite) {
  try {
    const parts = Buffer.from(composite, "base64").toString("utf8").split("\t");
    return { account: parts[0] || "", folder: parts[1] || "", msgId: parts[2] || "" };
  } catch { return { account: "", folder: "", msgId: "" }; }
}

// ─── mbox Line-by-Line Iterator ───────────────────────────────────────────────
// Yields { headers, getBody } for each message.
// getBody() is lazy — only call it for Stage 2 to avoid reading body lines.

function* iterMbox(mboxPath, wantBody = false) {
  const text  = readFileSync(mboxPath, "latin1");
  const lines = text.split("\n");
  const n     = lines.length;
  let   i     = 0;

  while (i < n) {
    // Find "From " separator (mbox envelope line)
    const line0 = lines[i].replace(/\r$/, "");
    if (!line0.startsWith("From ") || (line0.length > 5 && line0[5] === ":")) {
      i++; continue;
    }
    i++;

    // Parse headers (fold continuation lines)
    const headers = {};
    let curKey = "", curVal = "";
    while (i < n) {
      const hl = lines[i].replace(/\r$/, "");
      i++;
      if (hl === "") {
        if (curKey) headers[curKey] = curVal.trim();
        break;
      } else if (/^\s/.test(hl) && curKey) {
        curVal += " " + hl.trim();
      } else {
        if (curKey) headers[curKey] = curVal.trim();
        const ci = hl.indexOf(":");
        if (ci > 0) { curKey = hl.slice(0, ci).toLowerCase().trim(); curVal = hl.slice(ci + 1).trim(); }
        else { curKey = ""; curVal = ""; }
      }
    }

    if (wantBody) {
      // Collect body lines until next "From " separator
      const bodyLines = [];
      while (i < n) {
        const bl = lines[i].replace(/\r$/, "");
        if (bl.startsWith("From ") && bl.length > 5 && bl[5] !== ":") break;
        bodyLines.push(lines[i]);
        i++;
      }
      yield { headers, body: bodyLines.join("\n") };
    } else {
      // Skip body — find next "From " envelope
      while (i < n) {
        const bl = lines[i].replace(/\r$/, "");
        if (bl.startsWith("From ") && bl.length > 5 && bl[5] !== ":") break;
        i++;
      }
      yield { headers, body: null };
    }
  }
}

// ─── Filters ──────────────────────────────────────────────────────────────────

function passesFilters(from, subject, dt, { dateFrom, dateTo, sender, keyword }) {
  if (dateFrom && (!dt || dt < new Date(dateFrom + "T00:00:00"))) return false;
  if (dateTo   && (!dt || dt > new Date(dateTo   + "T23:59:59"))) return false;
  if (sender  && !from.toLowerCase().includes(sender.toLowerCase()))   return false;
  if (keyword && !subject.toLowerCase().includes(keyword.toLowerCase())) return false;
  return true;
}

// ─── Selection Resolution ─────────────────────────────────────────────────────

function resolveSelection(args, accountMap) {
  const { accounts = [], folders = [], accountFolders = {} } = args;
  const resolved = {};

  if (Object.keys(accountFolders).length > 0) {
    for (const [e, f] of Object.entries(accountFolders)) resolved[e.toLowerCase()] = f;
    return resolved;
  }

  const useAccounts = accounts.length ? accounts.map(a => a.toLowerCase()) : Object.keys(accountMap);
  const useFolders  = folders.length  ? folders : ["INBOX"];
  for (const acc of useAccounts) resolved[acc] = useFolders;
  return resolved;
}

// ─── Discover ─────────────────────────────────────────────────────────────────

function runDiscover(profileDir) {
  const accountMap = getAccountMap(profileDir);
  const accounts = [];
  for (const email of Object.keys(accountMap).sort()) {
    const info  = accountMap[email];
    const avail = existsSync(info.dir);
    accounts.push({ email, hostname: info.hostname, type: info.type, dir: info.dir,
                    available: avail, folders: avail ? getFolderList(info.dir) : [] });
  }
  return { mode: "discover", profile: profileDir, accounts };
}

// ─── Stage 1 — Headers Only ───────────────────────────────────────────────────

function runStage1(profileDir, resolved, { dateFrom, dateTo, sender, keyword, maxEmails }) {
  const accountMap = getAccountMap(profileDir);
  const filters    = { dateFrom, dateTo, sender, keyword };
  const results    = [];
  let   done       = false;

  for (const [acc, accFolders] of Object.entries(resolved)) {
    if (done) break;
    if (!accountMap[acc] || !existsSync(accountMap[acc].dir)) continue;
    const info = accountMap[acc];

    for (const folder of accFolders) {
      if (done) break;
      const mboxPath = resolveMboxPath(info.dir, folder);
      if (!existsSync(mboxPath)) continue;

      let idx = 0;
      try {
        for (const { headers: h } of iterMbox(mboxPath, false)) {
          if (results.length >= maxEmails) { done = true; break; }

          const from    = decodeMimeWords(h["from"] || "");
          const subject = decodeMimeWords(h["subject"] || "");
          const dt      = parseEmailDate(h["date"] || "");
          let   msgId   = (h["message-id"] || "").trim();
          if (!msgId) msgId = `noid-${acc}-${folder}-${idx}`;
          idx++;

          if (!passesFilters(from, subject, dt, filters)) continue;
          results.push({
            id: buildId(acc, folder, msgId), account: acc, folder,
            from, subject,
            date: dt ? dt.toISOString() : (h["date"] || ""),
            _ts:  dt ? dt.getTime() : 0,
            messageId: msgId,
          });
        }
      } catch { /* skip unreadable mbox */ }
    }
  }

  results.sort((a, b) => b._ts - a._ts);
  results.forEach(r => delete r._ts);

  return {
    mode: "headers", count: results.length, maxEmails,
    filters: { accounts: Object.keys(resolved), folders: resolved, dateFrom, dateTo, sender, keyword },
    emails: results,
  };
}

// ─── MIME Body Extraction (Stage 2) ───────────────────────────────────────────

function stripHtml(html) {
  return html
    .replace(/<style[^>]*>[\s\S]*?<\/style>/gi, "")
    .replace(/<script[^>]*>[\s\S]*?<\/script>/gi, "")
    .replace(/<br\s*\/?>/gi, "\n")
    .replace(/<\/?(?:p|div)[^>]*>/gi, "\n")
    .replace(/<[^>]+>/g, "")
    .replace(/&nbsp;/g, " ").replace(/&lt;/g, "<").replace(/&gt;/g, ">")
    .replace(/&amp;/g, "&").replace(/&quot;/g, '"').replace(/&#39;/g, "'")
    .replace(/ {2,}/g, " ").replace(/\n{3,}/g, "\n\n").trim();
}

function decodePart(bodyStr, encoding) {
  const enc = (encoding || "").toLowerCase();
  if (enc === "base64") {
    try { return Buffer.from(bodyStr.replace(/\s/g, ""), "base64").toString("utf8"); }
    catch { return bodyStr; }
  }
  if (enc === "quoted-printable") {
    return bodyStr
      .replace(/=\r?\n/g, "")
      .replace(/=([0-9A-Fa-f]{2})/g, (_, h) => String.fromCharCode(parseInt(h, 16)));
  }
  return bodyStr;
}

function extractBody(bodyStr, contentType, transferEncoding, depth = 0) {
  const ct  = contentType || "text/plain";
  const cte = transferEncoding || "";

  if (/multipart/i.test(ct) && depth < 3) {
    const bm = ct.match(/boundary=["]?([^";\r\n]+)["]?/i);
    if (!bm) return "[multipart: no boundary]";
    const boundary = bm[1].trim();
    const sep      = "--" + boundary;
    const parts    = bodyStr.split(new RegExp(`\r?\n${escRe(sep)}(?!\-\-)`));
    let   plain    = null, html = null;

    for (const part of parts.slice(1)) {
      if (part.startsWith("--")) break; // end boundary
      const eoh = part.search(/\r?\n\r?\n/);
      if (eoh < 0) continue;
      const rawHdrs = part.slice(0, eoh);
      const rawBody = part.slice(eoh).replace(/^\r?\n/, "");
      const hm = {};
      for (const hl of rawHdrs.split(/\r?\n/)) {
        const ci = hl.indexOf(":");
        if (ci > 0) hm[hl.slice(0, ci).toLowerCase().trim()] = hl.slice(ci + 1).trim();
      }
      const pct  = hm["content-type"] || "";
      const pcte = hm["content-transfer-encoding"] || "";
      if (/text\/plain/i.test(pct) && !plain) plain = { body: rawBody, ct: pct, cte: pcte };
      else if (/text\/html/i.test(pct) && !html) html = { body: rawBody, ct: pct, cte: pcte };
      else if (/multipart/i.test(pct) && !plain && !html) {
        const nested = extractBody(rawBody, pct, pcte, depth + 1);
        if (nested && !nested.startsWith("[")) return nested;
      }
    }
    const target = plain || html;
    if (!target) return "[no readable text in multipart]";
    return extractBody(target.body, target.ct, target.cte, depth + 1);
  }

  let text = decodePart(bodyStr, cte);
  if (/text\/html/i.test(ct)) text = stripHtml(text);
  return text.trim();
}

function escRe(str) { return str.replace(/[.*+?^${}()|[\]\\]/g, "\\$&"); }

// ─── Stage 2 — Full Body ──────────────────────────────────────────────────────

function runStage2(profileDir, emailIds) {
  const accountMap = getAccountMap(profileDir);

  // Group requested IDs by (account, folder)
  const lookup = {};
  for (const eid of emailIds) {
    const { account, folder, msgId } = parseId(eid);
    const key = `${account}|${folder}`;
    lookup[key] ??= { account, folder, msgIds: new Set() };
    lookup[key].msgIds.add(msgId);
  }

  const results = [];
  for (const { account: acc, folder, msgIds } of Object.values(lookup)) {
    if (!accountMap[acc]) continue;
    const mboxPath = resolveMboxPath(accountMap[acc].dir, folder);
    if (!existsSync(mboxPath)) continue;

    const remaining = new Set(msgIds);
    try {
      for (const { headers: h, body } of iterMbox(mboxPath, true)) {
        if (remaining.size === 0) break;
        const msgId = (h["message-id"] || "").trim();
        if (!remaining.has(msgId)) continue;
        remaining.delete(msgId);

        const dt = parseEmailDate(h["date"] || "");
        results.push({
          id:        buildId(acc, folder, msgId),
          account:   acc,
          folder,
          from:      decodeMimeWords(h["from"] || ""),
          to:        decodeMimeWords(h["to"] || ""),
          cc:        decodeMimeWords(h["cc"] || ""),
          subject:   decodeMimeWords(h["subject"] || ""),
          date:      dt ? dt.toISOString() : (h["date"] || ""),
          messageId: msgId,
          body:      extractBody(body || "", h["content-type"], h["content-transfer-encoding"]),
        });
      }
    } catch { /* skip unreadable mbox */ }
  }

  return { mode: "body", count: results.length, emails: results };
}

// ═══════════════════════════════════════════════════════════════════════════════
//  MCP stdio server
// ═══════════════════════════════════════════════════════════════════════════════

const server = new Server(
  { name: "thunderbird-email", version: "2.0.0" },
  { capabilities: { tools: {} } }
);

server.setRequestHandler(ListToolsRequestSchema, async () => ({
  tools: [
    {
      name: "run_fetch_emails",
      description:
        "Run fetch_emails to retrieve Thunderbird email data. " +
        "When accounts/folders are omitted, uses active_mail_account_folders.json. " +
        "discoverOnly:true returns account+folder structure. " +
        "Stage 1 returns headers; stage 2 returns full decoded body for specific emailIDs.",
      inputSchema: {
        type: "object",
        properties: {
          discoverOnly:   { type: "boolean" },
          accounts:       { type: "array",   items: { type: "string" } },
          folders:        { type: "array",   items: { type: "string" } },
          accountFolders: { type: "object",  additionalProperties: { type: "array", items: { type: "string" } } },
          dateFrom:       { type: "string",  description: "YYYY-MM-DD start date (inclusive)" },
          dateTo:         { type: "string",  description: "YYYY-MM-DD end date (inclusive)" },
          sender:         { type: "string" },
          keyword:        { type: "string" },
          maxEmails:      { type: "integer" },
          stage:          { type: "integer", enum: [1, 2] },
          emailIDs:       { type: "array",   items: { type: "string" } },
          profilePath:    { type: "string" },
        },
        additionalProperties: false,
      },
    },
  ],
}));

server.setRequestHandler(CallToolRequestSchema, async (request) => {
  const { name, arguments: args } = request.params;

  // ── run_fetch_emails ────────────────────────────────────────────────────────
  if (name === "run_fetch_emails") {
    try {
      const profileDir = args.profilePath || findDefaultProfile();
      if (!profileDir || !existsSync(profileDir)) {
        return errResult("Thunderbird profile not found. Set profilePath in params.");
      }

      let result;
      if (args.discoverOnly) {
        result = runDiscover(profileDir);
      } else if (args.stage === 2) {
        result = runStage2(profileDir, args.emailIDs ?? []);
      } else {
        const accountMap = getAccountMap(profileDir);
        const resolved   = resolveSelection(args, accountMap);
        result = runStage1(profileDir, resolved, {
          dateFrom:  args.dateFrom  ?? "",
          dateTo:    args.dateTo    ?? "",
          sender:    args.sender    ?? "",
          keyword:   args.keyword   ?? "",
          maxEmails: args.maxEmails ?? 50,
        });
      }

      return { content: [{ type: "text", text: JSON.stringify(result, null, 2) }] };

    } catch (err) {
      return errResult(`Email fetch failed: ${err.message}`);
    }
  }

  return errResult(`Unknown tool: ${name}`);
});

function errResult(message) {
  return { content: [{ type: "text", text: message }], isError: true };
}

// ─── Connect stdio MCP ────────────────────────────────────────────────────────

const transport = new StdioServerTransport();
await server.connect(transport);
