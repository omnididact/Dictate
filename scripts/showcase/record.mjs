import { spawn } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const [outDir, fpsArg, ...wanted] = process.argv.slice(2);
const fps = Number(fpsArg);
if (!outDir || !(fps > 0)) {
  console.error("usage: node record.mjs <out-dir> <fps> [scene...]");
  process.exit(2);
}

const chromePath = process.env.CHROME ?? "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";
const page = pathToFileURL(join(dirname(fileURLToPath(import.meta.url)), "scenes.html")).href;
const profile = mkdtempSync(join(tmpdir(), "showcase-chrome-"));
const chrome = spawn(chromePath, [
  "--headless=new", "--remote-debugging-port=0", `--user-data-dir=${profile}`,
  "--no-first-run", "--no-default-browser-check", "--hide-scrollbars", "--force-color-profile=srgb",
  "about:blank",
], { stdio: ["ignore", "ignore", "pipe"] });

let ws;
try {
  const port = await new Promise((resolve, reject) => {
    let log = "";
    chrome.stderr.on("data", chunk => {
      log += chunk;
      const match = log.match(/DevTools listening on ws:\/\/[^:]+:(\d+)\//);
      if (match) resolve(match[1]);
    });
    chrome.on("exit", code => reject(new Error(`Chrome exited with ${code} before DevTools started:\n${log}`)));
    chrome.on("error", reject);
  });
  const targets = await (await fetch(`http://127.0.0.1:${port}/json/list`)).json();
  const target = targets.find(t => t.type === "page");
  if (!target) throw new Error("Chrome has no page target");

  ws = new WebSocket(target.webSocketDebuggerUrl);
  await new Promise((resolve, reject) => { ws.onopen = resolve; ws.onerror = reject; });
  let nextId = 0;
  const pending = new Map();
  const events = [];
  ws.onmessage = ({ data }) => {
    const msg = JSON.parse(data);
    if (msg.id && pending.has(msg.id)) {
      const { resolve, reject } = pending.get(msg.id);
      pending.delete(msg.id);
      msg.error ? reject(new Error(msg.error.message)) : resolve(msg.result);
    } else if (msg.method) events.forEach(fn => fn(msg));
  };
  const send = (method, params = {}) => new Promise((resolve, reject) => {
    const id = ++nextId;
    pending.set(id, { resolve, reject });
    ws.send(JSON.stringify({ id, method, params }));
  });
  const evaluate = async expression => {
    const r = await send("Runtime.evaluate", { expression, awaitPromise: true, returnByValue: true });
    if (r.exceptionDetails) throw new Error(r.exceptionDetails.exception?.description ?? r.exceptionDetails.text);
    return r.result.value;
  };

  await send("Page.enable");
  const loaded = new Promise(resolve => events.push(m => m.method === "Page.loadEventFired" && resolve()));
  await send("Page.navigate", { url: page });
  await loaded;
  await evaluate("document.fonts.ready.then(() => true)");

  const scenes = await evaluate("window.scenes");
  const names = wanted.length ? wanted : Object.keys(scenes);
  const unknown = names.filter(n => !scenes[n]);
  if (unknown.length) throw new Error(`unknown scene: ${unknown.join(", ")} (have ${Object.keys(scenes).join(", ")})`);

  for (const name of names) {
    const { width, height, duration } = scenes[name];
    await send("Emulation.setDeviceMetricsOverride", { width, height, deviceScaleFactor: 2, mobile: false });
    const dir = join(outDir, name);
    mkdirSync(dir, { recursive: true });
    const frames = Math.round(duration * fps);
    for (let i = 0; i <= frames; i++) {
      const t = i / fps;
      await evaluate(`render(${JSON.stringify(name)}, ${t}); new Promise(r => requestAnimationFrame(() => requestAnimationFrame(() => r(true))))`);
      const { data } = await send("Page.captureScreenshot", { format: "png" });
      writeFileSync(join(dir, `f${String(i).padStart(4, "0")}.png`), Buffer.from(data, "base64"));
    }
    console.log(`${name}: ${frames + 1} frames`);
  }
} finally {
  ws?.close();
  chrome.kill();
  await new Promise(resolve => chrome.exitCode !== null ? resolve() : chrome.once("exit", resolve));
  rmSync(profile, { recursive: true, force: true });
}
