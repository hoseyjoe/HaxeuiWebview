// The native code takes a window of its own process or none: never whatever window is in front.
//   haxe find-window.hxml && node test/find-window.mjs   (on macOS: find-window-mac.hxml)
// No web view is made, so a wrong answer here touches nobody's window.
import { spawn, execFileSync } from "node:child_process";
import { copyFileSync } from "node:fs";
import { resolve } from "node:path";

const root = resolve(import.meta.dirname, "..");
const mac = process.platform === "darwin";
if (mac) execFileSync(`${root}/test/build-look.sh`, { stdio: "inherit" });
copyFileSync(`${root}/build/heaps/webview.hdll`, `${root}/build/test/webview.hdll`);

/** The process a window belongs to. */
const owner = address => Number(execFileSync("pwsh", ["-NoProfile", "-Command", `
  Add-Type -Name W -Namespace N -MemberDefinition '[DllImport("user32")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint p);'
  $p = 0; [void][N.W]::GetWindowThreadProcessId([IntPtr]${BigInt("0x" + address)}, [ref]$p); $p`], { encoding: "utf8" }));

async function find(args) {
  const app = spawn("hl", ["find-window.hl", ...args], { cwd: `${root}/build/test` });
  let out = "";
  const said = new Promise((res, rej) => {
    app.stdout.on("data", d => { out += d; const m = /^window (.+?)\r?\n/m.exec(out); if (m) res(m[1]); });
    app.once("exit", () => setTimeout(() => rej(new Error("it said nothing: " + out)), 200));
    setTimeout(() => rej(new Error("no answer in 15 s: " + out)), 15000).unref();
  });
  try {
    const window = await said;
    if (window === "none") return "none";
    if (mac) return window.endsWith(" own") ? "its own" : "another program's"; // the app says so itself (test/look_mac.m)
    return owner(/([0-9a-f]+)$/i.exec(window)[1]) === app.pid ? "its own" : "another program's";
  } finally { app.kill(); }
}

let failed = 0;
for (const [name, args, want] of [["no window", [], "none"], ["an off-screen window", ["window"], "its own"]]) {
  const got = await find(args).catch(e => e.message);
  if (got !== want) failed++;
  console.log(`${got === want ? "ok    " : "FAILED"}  ${name}: ${got}${got === want ? "" : ", not " + want}`);
}
process.exit(failed ? 1 : 0);
