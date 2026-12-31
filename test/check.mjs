// Drives the web view off-screen and checks what is on the window, and what a page can't do.
//   native/build.bat, haxe check.hxml (on macOS native/build.sh, haxe check-mac.hxml), then: node test/check.mjs [--only <words of a step>] [--shots <folder>] [--gpu]
// Every step is an app of its own (test/CheckMain.hx) with its own profile in a temporary folder. The pages come from
// a server on this computer. WebView2 draws in software unless --gpu is given: a graphics driver was seen to hold every
// first picture back for 20 seconds. The window is never on a display and never takes the focus. Not checked, because it can't
// be without the user's own things: focusWebView, which brings the window to the front, and reading the clipboard.
import { spawn, execFileSync } from "node:child_process";
import http from "node:http";
import { cpSync, existsSync, mkdirSync, mkdtempSync, readdirSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { createInterface } from "node:readline";
import { pathToFileURL } from "node:url";

const argv = process.argv.slice(2);
const option = name => { const i = argv.indexOf("--" + name); return i < 0 ? null : argv[i + 1]; };
const root = resolve(import.meta.dirname, "..");
const shots = option("shots") ? resolve(option("shots")) : null;
if (shots) mkdirSync(shots, { recursive: true });
const lib = execFileSync("haxelib", ["libpath", "heaps-drive"], { encoding: "utf8", shell: true }).trim();
const { connect } = await import(pathToFileURL(join(lib, "tools/drive.mjs")));
const sleep = ms => new Promise(r => setTimeout(r, ms));
const temp = mkdtempSync(join(tmpdir(), "webview-check-"));

// ---- the pages ----

const GREEN = "#00aa00";
const style = `<style>html{background:${GREEN}}</style>`;
const page = (title, body = "") => `<!doctype html><title>${title}</title>${style}${body}`;
const PAGES = {
  green: page("start"),
  second: page("second"),
  nav: page("start", `<script>setTimeout(() => location.href = "/second", 300)</script>`),
  refresh: page("start", `<meta http-equiv="refresh" content="0;url=/second">`),
  form: page("start", `<form method="post" action="/second"></form><script>document.forms[0].submit()</script>`),
  filelink: page("start", `<script>location.href = "/file"</script>`),
  filescript: page("start", `<a id="a" download="x.bin" href="data:application/octet-stream,hello">x</a><script>a.click()</script>`),
  popup: page("start", `<script>window.open("/second")</script>`),
  halves: `<!doctype html><title>start</title><style>html{background:linear-gradient(90deg, ${GREEN} 50%, #0000aa 50%)}</style>`,
  location: page("waiting", `<script>navigator.geolocation.getCurrentPosition(() => document.title = "allowed", e => document.title = "refused " + e.code)</script>`),
  link: page("start", `<a id="a" href="https://example.com/a?b=1">x</a><script>setTimeout(() => a.click(), 300)</script>`),
  // Its calls are answered with a script, for which it is too late: the next site is there by then.
  carrier: page("start", `<script>
    const id = '";document.title="taken over";//';
    const send = () => { window.chrome.webview.postMessage(JSON.stringify({ id, method: "notifyHost", params: ["1"] })); };
    setInterval(send, 1);
    setTimeout(() => { location.href = location.href.replace("localhost", "127.0.0.1").replace("carrier", "second"); for (let i = 0; i < 300; i++) send(); }, 300);
  </script>`),
};
const asked = [];
const server = http.createServer((q, r) => {
  asked.push(q.url);
  const name = q.url.slice(1).split("?")[0];
  if (name === "file") { r.writeHead(200, { "content-type": "application/octet-stream", "content-disposition": "attachment; filename=canary.bin" }); return r.end("x"); }
  r.writeHead(PAGES[name] ? 200 : 404, { "content-type": "text/html" });
  r.end(PAGES[name] ?? "");
});
await new Promise(r => server.listen(0, "127.0.0.1", r));
const base = `http://localhost:${server.address().port}/`;

// ---- the window, as Windows shows it ----

// On macOS the app is asked itself (test/look_mac.m): no other program is told its views there.
const mac = process.platform === "darwin";
if (mac) execFileSync(join(root, "test/build-look.sh"), { stdio: "inherit" });
const looker = mac ? null : spawn("pwsh", ["-NoProfile", "-File", join(root, "test/window.ps1")], { stdio: ["pipe", "pipe", "inherit"] });
const lines = mac ? null : createInterface({ input: looker.stdout })[Symbol.asyncIterator]();
let turn = Promise.resolve();
/** The windows of an app and the colours at `points`; one question at a time. */
function look(app, points = [], file = "") {
  const at = points.map(p => p.map(Math.round).join(",")).join(";");
  if (mac) return app.send("state", { look: { points: at, file } }).then(a => a.look.error ? Promise.reject(new Error(a.look.error)) : a.look);
  const mine = turn.then(async () => {
    looker.stdin.write(`${app.child.pid}|${file}|${at}\n`);
    const answer = JSON.parse((await lines.next()).value);
    if (answer.error) throw new Error(answer.error);
    return answer;
  });
  turn = mine.catch(() => {});
  return mine;
}

// ---- an app ----

async function until(what, check, ms = 6000) {
  const end = Date.now() + ms;
  let last;
  do {
    try { last = await check(); if (last) return last; } catch (e) { last = e.message; }
    await sleep(80);
  } while (Date.now() < end);
  throw new Error(`never: ${what} (last: ${JSON.stringify(last)?.slice(0, 300)})`);
}
/** Whether a colour on the window is `want`. macOS shows colours through the display's profile, and they come back a step or two off. */
const is = (c, want) => c === want || (mac && /^#[0-9a-f]{6}$/.test(c) && [1, 3, 5].every(i => Math.abs(parseInt(c.slice(i, i + 2), 16) - parseInt(want.slice(i, i + 2), 16)) <= 3));
const equal = (got, want, what) => { if (JSON.stringify(got) !== JSON.stringify(want)) throw new Error(`${what}: ${JSON.stringify(got)}, not ${JSON.stringify(want)}`); };

class App {
  static all = new Set();
  log = "";

  static async open(name, env) {
    const app = new App();
    app.name = name;
    app.work = join(temp, name.replace(/\W+/g, "-"));
    mkdirSync(app.work);
    app.child = spawn("hl", ["check.hl"], { cwd: join(root, "build/test"), env: { ...process.env, APPDATA: app.work, WEBVIEW2_USER_DATA_FOLDER: join(app.work, "webview"),
      ...(argv.includes("--gpu") ? {} : { WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS: "--disable-gpu" }), ...env } });
    App.all.add(app);
    for (const s of [app.child.stdout, app.child.stderr]) s.on("data", d => app.log += d);
    app.child.once("exit", (code, signal) => app.ended = `${signal ?? code}`);
    const file = join(app.work, "drive.json");
    await until("the app starts", () => app.ended || existsSync(file), 60000); // a busy virus scanner can hold a program back
    await sleep(150);
    app.alive();
    app.link = await connect(file);
    return app;
  }

  alive() { if (this.ended) throw new Error(`the app ended (${this.ended}): ${this.log.slice(-600)}`); }
  send(cmd, args = {}) { return this.link.send(cmd, args); }
  state(args = {}) { return this.send("state", args); }
  async up(args = {}) { await until("the web view starts", async () => (await this.state(args)).up, 15000); }

  /** What a JavaScript expression gives in the page. */
  async ask(js, args = {}) {
    await this.state({ ...args, ask: js });
    return until("an answer to " + js, async () => { const { answer } = await this.state(args); return answer == null ? null : { answer }; }, 3000).then(a => a.answer);
  }

  async colours(points) { return (await look(this, points)).pixels; }
  async colour(x, y) { return (await this.colours([[x, y]]))[0]; }
  async green(x, y, what, ms) { await until(`${what} is green`, async () => { const c = await this.colour(x, y); return is(c, GREEN) || Promise.reject(new Error(c)); }, ms); }
  async notGreen(x, y, what) { await until(`${what} isn't green`, async () => !is(await this.colour(x, y), GREEN)); }
  async natives() { return (await look(this)).windows.filter(w => w.class === "webview_widget"); }
  async rect(target) { return this.send("find", { target }); }

  /** The native view is exactly where the component is, and the page shows in it. */
  async placed(target = "#wv") {
    await until("the native view is where the component is", async () => {
      const r = await this.rect(target);
      const at = (await this.natives()).filter(w => w.visible).map(w => [w.x, w.y, w.w, w.h]);
      const near = at.some(n => [r.x, r.y, r.w, r.h].every((v, i) => Math.abs(v - n[i]) <= 1));
      return near || Promise.reject(new Error(`${JSON.stringify(at)}, the component at ${[r.x, r.y, r.w, r.h]}`));
    });
    const r = await this.rect(target);
    await this.green(r.x + r.w / 2, r.y + r.h - 20, "the page", 25000); // WebView2 can take seconds over its first picture
  }

  /** What `text` is in shows over the page, which shows beside it; answers where it was. */
  async over(text) {
    const r = await until(text + " is there", () => this.rect("text:" + text));
    const at = [r.x + 3, r.y + r.h / 2];
    await this.notGreen(...at, text);
    return at;
  }
  /** No hole is left, and the page shows where something was. */
  async clear(at) {
    await until("no hole is left", async () => { const { holes } = await this.state(); return holes.length === 0 || Promise.reject(new Error(holes.join(" "))); });
    if (at) await this.green(...at, "its place");
  }
  async click(target) { await until(target + " is there", () => this.rect(target)); await sleep(150); await this.send("click", { target }); await sleep(200); }
  async escape() { await this.send("key", { name: "Escape" }); await sleep(250); }
  async picture(tag = "") { if (shots) await look(this, [], join(shots, this.name.replace(/\W+/g, "-") + tag + ".png")); }

  close() { App.all.delete(this); this.child.kill(); }
}

// ---- the steps ----

cpSync(join(root, "build/heaps/webview.hdll"), join(root, "build/test/webview.hdll"));
const steps = [];
const step = (name, env, run) => steps.push({ name, env: { CHECK_URL: base + "green", ...env }, run });

step("shows", {}, async app => { await app.up(); await app.placed(); await app.picture(); });

async function dropdown(app, tag = "") {
  await app.click("#pick");
  const at = await app.over("Three");
  await app.green(at[0] + 300, at[1], "the page beside it");
  await app.picture(tag);
  await app.escape();
  await app.clear(at);
}
step("dropdown", {}, async app => { await app.up(); await app.placed(); await dropdown(app); });

step("menu", {}, async app => {
  await app.up(); await app.placed();
  await app.click("text:File");
  const at = await app.over("Close it");
  await app.green(at[0] + 300, at[1], "the page beside it");
  await app.picture();
  await app.click("text:Save");
  await app.clear(at);
});

step("tip", {}, async app => {
  await app.up(); await app.placed();
  await app.state({ tip: true });
  const at = await app.over("A tip that is long enough");
  await app.green(at[0] + 400, at[1], "the page beside it");
  await app.picture();
  await app.state({ tip: false });
  await app.clear(at);
});

step("notification", {}, async app => {
  await app.up(); await app.placed();
  await app.state({ notify: true });
  await sleep(1000); // it slides in
  const at = await app.over("A notification");
  await app.picture();
  await app.state({ notify: false });
  await app.clear(at);
});

/** The page beside a dialog: dimmed by what covers it, not gone. */
async function dimmed(app) {
  const r = await app.rect("#wv");
  await until("the page is dimmed", async () => { const c = await app.colour(r.x + 15, r.y + r.h - 30); const [, red, green] = /#(..)(..)/.exec(c).map(v => parseInt(v, 16)); return (!is(c, GREEN) && green > red + 20) || Promise.reject(new Error(c)); });
}
step("dialog", {}, async app => {
  await app.up(); await app.placed();
  await app.click("#dialog");
  const at = await app.over("A dialog");
  await dimmed(app);
  await app.picture();
  await app.click("text:Close");
  await app.clear(at);
  await app.placed();
});

step("stacked", {}, async app => {
  await app.up(); await app.placed();
  await app.click("#dialog");
  await app.over("A dialog");
  await app.click("#pick2");
  const six = await app.over("Six");
  await app.picture();
  await app.click("text:Five");
  await until("the list has closed", async () => !(await app.rect("text:Six").then(() => true, () => false)));
  const at = await app.over("A dialog");
  await app.click("text:Close");
  await app.clear(at);
  await app.green(...six, "where the list was");
  await app.placed();
});

step("in a dialog", {}, async app => {
  await app.up(); await app.placed();
  await app.click("#inDialog");
  await app.up({ inner: true });
  await app.placed("#inner");
  equal((await app.state({ inner: true })).holes, [], "holes in the page in the dialog");
  await app.picture();
  await app.click("text:Close");
  await until("its native view has gone", async () => (await app.natives()).length === 1);
  await app.clear();
  await app.placed();
});

step("overlay", {}, async app => {
  await app.up(); await app.placed();
  await app.state({ overlay: true });
  const r = await app.rect("#panel");
  await until("the panel is blue", async () => is(await app.colour(r.x + 40, r.y + 40), "#0000ff"));
  await app.green(r.x + 200, r.y + 40, "the page beside it");
  await app.state({ overlay: false });
  await app.clear([r.x + 40, r.y + 40]);
});

step("moves", {}, async app => {
  await app.up(); await app.placed();
  const before = await app.rect("#wv");
  await app.click("#shift");
  await until("the component moves", async () => (await app.rect("#wv")).y > before.y + 30);
  await app.placed();
  await app.send("resize", { w: 700, h: 500 });
  await app.placed();
  await dropdown(app);
});

step("scale", { CHECK_SCALE: "1.5" }, async app => {
  await app.up(); await app.placed(); await app.picture(); await dropdown(app, "-list");
  if (!(await app.state({ scale: 1 })).scaled) return; // this HaxeUI takes its scale only at the start
  await app.placed(); await dropdown(app);
  await app.click("#pick");
  await app.over("Three");
  await app.state({ scale: 1.5 });
  await app.placed();
  await app.escape();
  await app.clear();
  await dropdown(app);
});

step("scale under a dialog", { CHECK_URL: base + "halves" }, async app => {
  await app.up();
  await app.state({ fill: true });
  const k = (await app.rect("#wv")).w / 900; // the window's pixels for one of the app's: 2 on a Retina display
  await app.green(200 * k, 600 * k, "the page's left half", 25000);
  await app.state({ open: true });
  await app.over("A dialog");
  if (!(await app.state({ scale: 1.5 })).scaled) return;
  await sleep(500);
  await until("the dimmed page is as big as it was", async () => { const c = await app.colour(520 * k, 600 * k); const [, , green, blue] = /#(..)(..)(..)/.exec(c).map(v => parseInt(v, 16)); return blue > green || Promise.reject(new Error(c)); });
});

step("a hole's edge", { CHECK_SCALE: "1.5" }, async app => {
  await app.up(); await app.placed();
  await app.state({ overlay: true });
  // The panel is 80 wide at 301, so it is drawn from 451.5 to 571.5
  await until("the hole reaches its last pixel", async () => { const { holes } = await app.state(); const [x, , w] = holes[0].split(",").map(Number); return (x <= 451 && x + w === 572) || Promise.reject(new Error(holes.join(" "))); });
});

/** What holds the web view goes and comes back: `out` and `back` are what `state` is asked for. */
const away = (name, out, back) => step(name, {}, async app => {
  const shown = async () => (await app.natives()).filter(w => w.visible).length;
  await app.up(); await app.placed();
  await app.state(out);
  await until("no native view shows", async () => (await shown()) === 0);
  await app.state({ restart: true }); // as when WebView2 only starts now
  await sleep(1500);
  equal(await shown(), 0, "native views that show");
  await app.state(back);
  await app.up(); await app.placed();
});
away("taken out and kept", { keep: false }, { keep: true });
away("in a hidden page", { page: false }, { page: true });

step("hidden", {}, async app => {
  const none = () => until("no native view shows", async () => (await app.natives()).every(w => !w.visible));
  await app.up(); await app.placed();
  await app.state({ hide: true });
  await none();
  await app.click("#shift");
  await sleep(500);
  await none();
  await app.state({ show: true });
  await app.placed();
});

step("removed", {}, async app => {
  await app.up(); await app.placed();
  await app.state({ remove: true });
  await until("no native view is left", async () => (await app.natives()).length === 0);
});
step("gone early", { CHECK_EARLY: "1" }, async app => {
  await sleep(3000);
  equal((await app.natives()).length, 0, "native views");
  equal((await app.state()).up, false, "up");
  await app.state({ ask: "document.title", early: true }); // nothing happens, and nothing breaks
});

/** A page the guard holds: it tried `what`, and is still the first page. */
const held = (name, url, what) => step("guard: " + name, { CHECK_GUARD: "1", CHECK_URL: base + url }, async app => {
  await app.up();
  await until("the guard hears of it", async () => { const { seen } = await app.state(); return seen.includes(what) || Promise.reject(new Error(seen.join(", "))); });
  await sleep(1000);
  equal(await app.ask("document.title + ' ' + location.pathname"), "start /" + url, "the page");
  const windows = (await look(app)).windows;
  equal(windows.filter(w => !w.child).length, 1, "windows");
  equal(windows.filter(w => w.class === "webview_widget").length, 1, "web views");
});
held("a script goes elsewhere", "nav", "navigation " + base + "second");
held("a refresh", "refresh", "navigation " + base + "second");
held("a form", "form", "navigation " + base + "second");
held("a link to a file", "filelink", "navigation " + base + "file");
held("a script's download", "filescript", "download x.bin");
held("a new window", "popup", "window " + base + "second");
step("guard: the app's own page", { CHECK_GUARD: "refuse", CHECK_URL: base + "green?refused" }, async app => {
  await app.up();
  await until("it is refused", async () => (await app.state()).seen.length > 1);
  await sleep(1000);
  equal((await app.state()).seen, ["asked " + base + "green?refused", "failed " + base + "green?refused"], "what the app hears");
  equal(asked.filter(u => u.includes("refused")), [], "requests for the page");
});
for (const url of ["nav", "form"]) step(`no guard: ${url} gets through`, { CHECK_URL: base + url }, async app => {
  await app.up();
  await until("the second page", async () => (await app.ask("document.title")) === "second");
});

step("permission refused", { CHECK_URL: base + "location" }, async app => {
  await app.up();
  await until("the answer", async () => { const t = await app.ask("document.title"); return t === "refused 1" || Promise.reject(new Error(t)); });
});
step("permission left to the user", { CHECK_URL: base + "location", CHECK_DENY: "0" }, async app => {
  await app.up();
  await sleep(4000);
  equal(await app.ask("document.title"), "waiting", "the title");
});

step("guard fails", { CHECK_GUARD: "1", CHECK_FAIL: "1", CHECK_URL: base + "green?failed" }, async app => {
  await until("it says so", async () => (await app.state()).failed, 15000);
  await sleep(2000);
  equal(asked.filter(u => u.includes("failed")), [], "requests for the page");
});

const profile = join(temp, "profile");
step("profile", { CHECK_PROFILE: profile }, async app => {
  await app.up(); await app.placed();
  // The step's own folder has the same name, and the app's drive.json is in it
  if (!existsSync(profile) || readdirSync(profile).every(f => f === "drive.json")) throw new Error("nothing in the profile's folder");
  equal((await app.state()).profile, join(app.work, "webview"), "the variable afterwards");
});

step("link", { CHECK_LINKS: "1", CHECK_URL: base + "link" }, async app => {
  await app.up();
  await until("the link is handed over", async () => (await app.state()).links.length > 0);
  await sleep(500);
  equal((await app.state()).links, ["https://example.com/a?b=1"], "links");
  equal(await app.ask("location.pathname"), "/link", "the page");
});

/** A page that sends what is no call of ours, then one that is: that one still arrives, and the app is still there. */
const hostile = (name, env, script, others = []) => step("hostile: " + name, { CHECK_URL: undefined, ...env, CHECK_HTML: `<title>start</title><script>
    const send = m => { try { window.chrome.webview.postMessage(m); } catch {} };
    const call = (method, params) => send('{"id":"1","method":"' + method + '"' + (params == null ? "" : ',"params":' + params) + "}");
    setTimeout(() => { ${script}; document.title = "sent"; if (window.notifyHost) notifyHost("still here"); }, 300);
  </script>` }, async app => {
  await app.up();
  const heard = text => until("the app hears " + text, async () => { app.alive(); return app.log.includes("Message from JS: " + text); });
  if (env.CHECK_MESSAGES) for (const text of ["still here", ...others]) await heard(text);
  else await sleep(1500);
  app.alive();
  equal(await app.ask("document.title"), "sent", "the page's title");
});
const NO_TEXT = "for (const m of [{a: 1}, 5, null, undefined, true, [1]]) send(m)";
hostile("no text", { CHECK_MESSAGES: "1" }, NO_TEXT);
hostile("no text, and nobody listens", {}, NO_TEXT);
hostile("malformed calls", { CHECK_MESSAGES: "1", CHECK_LINKS: "1" }, `
  for (const m of ["", "x", "{", "{}", '{"id":1}', '"']) send(m);
  for (const method of ["notifyHost", "__haxeOpenLink"]) {
    for (const params of [null, "", '["x"', "5", "[]", "{", "null", '"x"', "[{}]", "[null]", '[{"toString":1}]', '["' + String.fromCharCode(92) + 'ud800"]']) call(method, params);
    if (window[method]) { window[method]({}); window[method](); window[method](null); }
  }`);
hostile("deeply nested calls", { CHECK_MESSAGES: "1", CHECK_LINKS: "1" }, `
  for (const method of ["notifyHost", "__haxeOpenLink"]) for (const depth of [1000, 100000]) {
    call(method, "[".repeat(depth) + "]".repeat(depth));
    call(method, '[' + '{"a":'.repeat(depth) + "1" + "}".repeat(depth) + "]");
  }
  notifyHost(JSON.parse('{"a":'.repeat(400) + '"deep enough"' + "}".repeat(400)));
  notifyHost("[".repeat(1000));`, ["[object Object]", "[".repeat(1000)]);

// A page that lies about its title.
const ODD = `<title>start</title><script>
  Object.defineProperty(document, "title", { get: () => ({ a: 1 }) });
  // What getPageObject puts into the page is called before its own call, and once more
  setInterval(() => { for (const name of Object.getOwnPropertyNames(window)) if (name.startsWith("__getPageObject_")) {
    window.chrome.webview.postMessage('{"id":"1","method":"' + name + '","params":{'); window[name]("again"); } }, 0);
</script>`;
step("hostile: what is asked is no text", { CHECK_URL: undefined, CHECK_HTML: ODD.replace(/setInterval.*?, 0\);/s, "") }, async app => {
  await app.up();
  equal(await app.ask("document.title"), "{a : 1}", "an object");
  equal(await app.ask("5"), "5", "a number");
  equal(await app.ask("'text'"), "text", "a text");
});
step("hostile: a page answers by itself", { CHECK_URL: undefined, CHECK_HTML: ODD }, async app => {
  await app.up();
  for (let i = 0; i < 20; i++) { await app.ask("'text'"); app.alive(); }
  await sleep(500);
  equal((await app.state()).answers, 20, "answers to 20 questions");
});

step("registered again", { CHECK_MESSAGES: "1", CHECK_URL: undefined, CHECK_HTML: "<title>start</title><script>setInterval(() => window.go && notifyHost('hello'), 50)</script>" }, async app => {
  await app.up();
  await app.state({ listen: true });
  equal(await app.ask("'' + (window.go = true)"), "true", "it may go");
  await until("the later one hears it", async () => { app.alive(); return (await app.state()).seen.includes("message hello"); });
  equal(app.log.includes("Message from JS"), false, "the first one hears it too");
});

step("no script into the next site", { CHECK_MESSAGES: "1", CHECK_URL: base + "carrier" }, async app => {
  await app.up();
  const there = base.replace("localhost", "127.0.0.1") + "second";
  await until("the next site", async () => (await app.ask("location.href")) === there);
  await sleep(700);
  equal(await app.ask("document.title"), "second", "its title");
});

const HTML = "<p>{{yes}} ${1+1} <b>bold</b> &amp; Café ✓</p>";
step("markup", { CHECK_URL: undefined, CHECK_HTML: `<html><head>${style}</head><body>${HTML}</body></html>` }, async app => {
  await app.up(); await app.placed();
  equal(await app.ask("document.body.innerHTML"), HTML, "the page's markup");
});

// ---- the run ----

const only = option("only");
const todo = steps.filter(s => !only || s.name.includes(only));
const results = new Map(), known = new Set(); // known: what this branch's web view never did (CheckMain.KNOWN)
const started = Date.now();
await Promise.all([0, 1, 2, 3].map(async () => {
  for (let s; (s = todo.shift());) {
    let app = null;
    const env = Object.fromEntries(Object.entries(s.env).filter(([, v]) => v !== undefined));
    try {
      app = await App.open(s.name, env);
      await s.run(app);
      app.alive();
      results.set(s, (await app.state()).known.includes(s.name) ? "it passes now: take it out of CheckMain.KNOWN" : null);
    } catch (e) {
      if (app && !app.ended && (await app.state().catch(() => null))?.known.includes(s.name)) known.add(s);
      results.set(s, e.message);
      if (app) await app.picture("-FAILED").catch(() => {});
    }
    app?.close();
  }
}));
let failed = 0;
for (const s of steps) if (results.has(s)) {
  const why = results.get(s);
  if (why !== null && !known.has(s)) failed++;
  console.log(known.has(s) ? `known   ${s.name}: ${why}` : why === null ? "ok      " + s.name : `FAILED  ${s.name}: ${why}`);
}
if (results.size === 0) failed++;
console.log(`${failed ? failed + " FAILED" : "all ok"} (${results.size} steps, ${known.size} known not to work, ${Math.round((Date.now() - started) / 1000)} s)`);
for (const app of App.all) app.close();
looker?.kill();
await sleep(1500); // the browser processes let go of their folders
try { rmSync(temp, { recursive: true, force: true, maxRetries: 5, retryDelay: 500 }); } catch {}
process.exit(failed ? 1 : 0);
