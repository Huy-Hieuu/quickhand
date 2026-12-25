// F3: the invoice form as a web page in Electron. Same log, same signals and same --selftest as the native fixtures.
const { app, BrowserWindow, ipcMain } = require("electron");
const fs = require("fs"), path = require("path");

const at = process.argv.indexOf("--log");
const file = at > 0 ? process.argv[at + 1] : path.join(app.getPath("temp"), `quickhand-fixture-${process.pid}.jsonl`);
const selftest = process.argv.includes("--selftest");
const log = (event, fields = {}) => fs.appendFileSync(file, JSON.stringify({ ...fields, event, t: Date.now() / 1000 }) + "\n", { mode: 0o600 });

// An empty profile next to the log, so it goes when the harness removes its folder. No request to anywhere.
app.setPath("userData", fs.mkdtempSync(path.join(path.dirname(file), "qhweb-")));
app.commandLine.appendSwitch("disable-background-networking");
if (selftest) app.setActivationPolicy("prohibited");

app.whenReady().then(async () => {
  // Chromium builds its tree only when asked. Always on here, so that every tool finds the same window.
  app.setAccessibilitySupportEnabled(true);
  const window = new BrowserWindow({ x: 80, y: 120, width: 640, height: 760, show: false, title: "Web invoice 0042",
    webPreferences: { nodeIntegration: true, contextIsolation: false, backgroundThrottling: false } });
  window.webContents.session.webRequest.onBeforeRequest((d, answer) => answer({ cancel: !/^(file|devtools):/.test(d.url) }));
  ipcMain.on("log", (_, event, fields) => log(event, fields));
  window.on("focus", () => log("window_key", { window: "Web invoice 0042" }));
  window.on("blur", () => log("window_resign", { window: "Web invoice 0042" }));
  app.on("activate", () => log("app_active"));
  await window.loadFile("index.html");
  const page = code => window.webContents.executeJavaScript(code);
  process.on("SIGUSR1", () => page("change()"));
  process.on("SIGUSR2", () => page("reset()"));
  process.on("SIGWINCH", () => page("vary()"));
  for (const end of ["SIGTERM", "SIGINT"]) process.on(end, () => app.quit());
  if (!selftest) {
    window.showInactive();
    return log("ready", { pid: process.pid, window: "Web invoice 0042" });
  }
  // The outside write first, as accessibility does it: the page shows it and the form ignores it.
  await page(`field("Amount").value = "7"; field("Amount").dispatchEvent(new Event("input", { bubbles: true })); report("outside write")`);
  await page(`field("Amount").value = ""; field("Amount").focus()`);
  window.webContents.focus();
  window.webContents.sendInputEvent({ type: "char", keyCode: "5" });
  await new Promise(done => setTimeout(done, 200));
  await page(`report("key event"); button("Send").click(); field("Paid").click(); change(); for (let i = 0; i < 24; i++) vary(); reset()`);
  app.quit();
});
app.on("window-all-closed", () => app.quit());
