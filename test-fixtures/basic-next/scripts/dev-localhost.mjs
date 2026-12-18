#!/usr/bin/env node

import { spawnSync, spawn } from "node:child_process";
import { existsSync, mkdirSync, readFileSync, renameSync, unlinkSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";

function repoSlugFromCwd(cwd) {
  const slug = path
    .basename(cwd)
    .toLowerCase()
    .replace(/[^a-z0-9-]+/g, "-")
    .replace(/-+/g, "-")
    .replace(/^-|-$/g, "");

  if (!slug || slug.length > 63 || !/^[a-z0-9]([a-z0-9-]*[a-z0-9])?$/.test(slug)) {
    throw new Error(`Invalid repository slug derived from directory name: ${path.basename(cwd)}`);
  }
  return slug;
}

function portForSlug(slug) {
  let hash = 0;
  for (const ch of slug) {
    hash = (hash * 31 + ch.charCodeAt(0)) >>> 0;
  }
  return 3300 + (hash % 5000);
}

function atomicWriteFile(filePath, content) {
  const dir = path.dirname(filePath);
  const tmpPath = path.join(dir, `.${path.basename(filePath)}.${process.pid}.${Date.now()}.tmp`);
  try {
    writeFileSync(tmpPath, content, { encoding: "utf8", mode: 0o600 });
    renameSync(tmpPath, filePath);
  } catch (err) {
    try {
      unlinkSync(tmpPath);
    } catch {
      // ignore cleanup error
    }
    throw err;
  }
}

function validateHomeDir(home) {
  if (!home || /[\r\n"\\\x00-\x1f\x7f]/.test(home)) {
    throw new Error("HOME directory contains unsupported characters for Caddyfile import");
  }
  return home;
}

function ensureCaddyImport(caddyfilePath, home) {
  const globPath = `${home}/.local/etc/caddy/dev-sites/*.caddy`;
  const importUnquoted = `import ${globPath}`;
  const importQuoted = `import "${globPath}"`;
  const importLine = /\s/.test(home) ? importQuoted : importUnquoted;
  const marker = "# Project dev sites";

  const existing = existsSync(caddyfilePath) ? readFileSync(caddyfilePath, "utf8") : "";
  const rawLines = existing === "" ? [] : existing.replace(/\r\n/g, "\n").split("\n");
  if (rawLines.some((line) => line === importLine)) {
    return;
  }

  const kept = rawLines.filter(
    (line) => line !== marker && line !== importUnquoted && line !== importQuoted
  );
  while (kept.length > 0 && kept[kept.length - 1].trim() === "") {
    kept.pop();
  }

  const prefix = kept.length > 0 ? `${kept.join("\n")}\n\n` : "";
  atomicWriteFile(caddyfilePath, `${prefix}${marker}\n${importLine}\n`);
}

function writeProjectSnippet(snippetPath, host, port) {
  const content = `${host} {\n\treverse_proxy 127.0.0.1:${port}\n}\n`;
  atomicWriteFile(snippetPath, content);
}

function runChecked(command, args) {
  const result = spawnSync(command, args, {
    stdio: "inherit",
  });

  if (result.error) {
    console.error(`[bundx-init] Failed to run ${command}: ${result.error.message}`);
    process.exit(1);
  }
  if (result.status !== 0) {
    process.exit(result.status ?? 1);
  }
}

const cwd = process.cwd();
const slug = repoSlugFromCwd(cwd);
const host = `${slug}.localhost`;
const port = portForSlug(slug);

const home = validateHomeDir(os.homedir());
const caddyfilePath = path.join(home, ".local", "etc", "Caddyfile");
const snippetsDir = path.join(home, ".local", "etc", "caddy", "dev-sites");
const snippetPath = path.join(snippetsDir, `${slug}.caddy`);

mkdirSync(snippetsDir, { recursive: true });
ensureCaddyImport(caddyfilePath, home);
writeProjectSnippet(snippetPath, host, port);

runChecked("caddy", ["reload", "--config", caddyfilePath]);

const url = `https://${host}`;
console.log(`[bundx-init] ${url} -> ${host}:${port}`);

const nextBin = path.join(cwd, "node_modules", ".bin", "next");
const child = spawn(
  nextBin,
  ["dev", "--hostname", host, "--port", String(port)],
  {
    stdio: "inherit",
    env: {
      ...process.env,
      DEV_HOST: host,
      DEV_URL: url,
      PORT: String(port),
    },
  }
);

child.on("error", (err) => {
  console.error(`[bundx-init] Failed to start Next.js (${nextBin}): ${err.message}`);
  process.exit(1);
});

child.on("exit", (code, signal) => {
  if (signal) {
    process.kill(process.pid, signal);
  } else {
    process.exit(code ?? 0);
  }
});
