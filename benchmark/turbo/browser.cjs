// Run from the repository root. Only mocked, same-origin traffic is allowed.
const { execFileSync } = require("node:child_process")
const fs = require("node:fs")
const assert = require("node:assert/strict")
const playwright = require("playwright-core")
const { candidate, digest } = require("./candidate.cjs")
const engine = process.env.BROWSER || "chromium"
const samples = Number(process.env.SAMPLES || 30)
const warmups = Number(process.env.WARMUPS || 3)
assert(Number.isInteger(samples) && samples > 0 && Number.isInteger(warmups) && warmups >= 0)
const { rows, batch, change, bodies, asset } = JSON.parse(execFileSync("bundle",
  ["exec", "ruby", __dirname + "/fixtures.rb", "--bodies"], { maxBuffer: 32 * 1024 * 1024 }))
const stock = fs.readFileSync(asset, "utf8")
const scripts = { stock, candidate: candidate(stock), direct: candidate(stock, true) }
if (process.env.REPLAY_ONLY) { delete scripts.candidate; delete scripts.direct }
else if (process.env.DIRECT_ONLY) delete scripts.candidate
else if (require.main === module) delete scripts.direct
const origin = "http://localhost:37931"
const allCases = ["siblings", "scoped", "update", "morph", "replace", "status", "individual", "batch",
               "messages", "permanents", "permanents_batch", "duplicate_batch"]
const cases = process.env.REPLAY_ONLY ? ["individual", "batch"] : process.env.DIRECT_ONLY ? allCases.slice(6) : allCases
const errors = []

async function boot(browser, variant) {
  const page = await browser.newPage()
  page.on("pageerror", error => errors.push(String(error)))
  page.on("console", msg => { if (msg.type() === "error") errors.push(msg.text()) })
  await page.route("**/*", route => {
    const req = route.request(), url = new URL(req.url())
    if (url.origin !== origin) return route.abort()
    if (url.pathname === "/turbo.js") return route.fulfill({ contentType: "text/javascript", body: scripts[variant] })
    if (url.pathname === "/") return route.fulfill({ contentType: "text/html",
      body: '<!doctype html><meta charset="utf-8"><script type="module" src="/turbo.js"></script><main></main>' })
    const kind = url.pathname.slice(1)
    if (["siblings", "scoped"].includes(kind) && req.headers()["turbo-frame"] === "board")
      return route.fulfill({contentType: "text/html; charset=utf-8", body: bodies[kind]})
    errors.push("unexpected " + req.url())
    return route.abort()
  })
  await page.goto(origin)
  await page.waitForFunction(() => window.Turbo && customElements.get("turbo-stream"))
  await page.evaluate(initBench, { rows, batch, change, bodies })
  return page
}

// All timing and action counting happen in the page. A frame-load event
// occurs after DOM insertion. A stream render call only schedules the work.
function initBench({rows, batch, change, bodies}) {
  const main = document.querySelector("main")
  const tick = () => new Promise(resolve => requestAnimationFrame(resolve))
  const board = new DOMParser().parseFromString(bodies.initial, "text/html").querySelector("#board")
  const original = board.outerHTML
  const separate = bodies.individual.match(/<turbo-stream\b[\s\S]*?<\/turbo-stream>/g)
  const perm = Array.from({length: 100}, (_, i) => `<i id="pin_${i}" data-turbo-permanent></i>`).join("")
  const clone = Node.prototype.cloneNode
  let timing
  Node.prototype.cloneNode = function (deep) {
    if (!timing || !deep || (this.nodeName !== "TURBO-FRAME" && this.nodeType !== 11))
      return clone.call(this, deep)
    const start = performance.now()
    const result = clone.call(this, deep)
    timing.cloneMs += performance.now() - start
    if (this.nodeType === 11) timing.fragments++
    else timing.frames++
    return result
  }
  document.addEventListener("turbo:before-frame-render", event => {
    if (!timing) return
    const render = event.detail.render
    event.detail.render = (...args) => {
      const t = performance.now()
      const value = render(...args)
      timing.actionMs += performance.now() - t
      timing.domMs = performance.now() - timing.start
      return value
    }
  })
  document.addEventListener("turbo:before-stream-render", event => {
    if (!timing) return
    const render = event.detail.render, state = timing
    state.events++
    event.detail.render = async stream => {
      const t = performance.now()
      await render(stream)
      state.actionMs += performance.now() - t
      if (++state.completed === state.expected) {
        state.domMs = performance.now() - state.start
        state.done()
      }
    }
  })
  window.trial = async (kind, seq) => {
    const frame = ["siblings", "scoped"].includes(kind)
    const many = ["individual", "messages", "permanents"].includes(kind)
    const append = many || ["batch", "permanents_batch", "duplicate_batch"].includes(kind)
    main.innerHTML = original + (kind.startsWith("permanents") ? perm : "")
    const target = document.getElementById("board")
    const list = document.getElementById("orders")
    if (kind === "duplicate_batch") {
      const doc = new DOMParser().parseFromString(bodies.batch, "text/html")
      list.append(doc.querySelector("template").content.cloneNode(true))
    }
    const oldFirst = list.firstElementChild
    const oldChanged = document.getElementById("order_" + change)
    const messages = kind === "messages" ? separate : [bodies[many ? "individual" : append ? "batch" : kind]]
    void main.offsetHeight
    await tick()
    await tick()
    const state = {frames: 0, fragments: 0, cloneMs: 0, actionMs: 0, events: 0, completed: 0,
                   expected: many ? batch : 1}
    const done = new Promise(resolve => { state.done = resolve })
    if (frame) target.addEventListener("turbo:frame-load", state.done, {once: true})
    let timer
    const timeout = new Promise((_, reject) => {
      timer = setTimeout(() => reject(new Error("timeout " + kind + " " + state.completed)), 10000)
    })
    timing = state
    state.start = performance.now()
    if (frame) target.src = "/" + kind + "?i=" + seq
    else for (const message of messages) Turbo.renderStreamMessage(message)
    const dispatchMs = performance.now() - state.start
    await Promise.race([done, timeout])
    const doneMs = performance.now() - state.start
    timing = null
    clearTimeout(timer)
    await tick()
    const nextFrameMs = performance.now() - state.start
    const current = document.querySelector("#board > #orders")
    const children = [...current.children]
    if (!Number.isFinite(state.domMs) || children.length !== rows + (append ? batch : 0) ||
        state.events !== (frame ? 0 : state.expected) || document.querySelector("aside, turbo-stream") ||
        children.some((el, i) => el.id !== "order_" + (i + 1) ||
          el.lastElementChild.textContent !== (!append && i + 1 === change ? "paid" : "open")))
      throw new Error("bad result for " + kind + " " + JSON.stringify(state))
    // Normalize only whitespace *between* rows. Their full markup must match.
    const html = children.map(el => el.outerHTML).join("")
    const hash = Array.from(new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(html))))
      .map(x => x.toString(16).padStart(2, "0")).join("")
    const { start, done: _, ...counts } = state
    return { kind, ...counts, dispatchMs, doneMs, nextFrameMs, hash,
             firstRetained: oldFirst.isConnected, changedRetained: oldChanged.isConnected }
  }
}

async function main() {
  const browser = await playwright[engine].launch({ headless: true })
  try {
    const report = {engine, version: browser.version(), rows, batch, samples, warmups,
                    sha256: digest(stock), variants: Object.fromEntries(Object.entries(scripts).map(([k,v]) => [k, digest(v)])), records: []}
    const pages = {}
    for (const variant of Object.keys(scripts)) pages[variant] = await boot(browser, variant)
    const hashes = new Map()
    let seq = 0
    for (let i = -warmups; i < samples; i++) {
      const variants = Object.keys(scripts)
      if (i % 2) variants.reverse()
      for (const variant of variants) {
        const page = pages[variant]
        await page.bringToFront()
        for (let n = 0; n < cases.length; n++) {
          const kind = cases[(n + i + warmups) % cases.length]
          const row = await page.evaluate(([kind, seq]) => window.trial(kind, seq), [kind, ++seq])
          const group = allCases.indexOf(kind) < 6 ? "change" : "append"
          if (!hashes.has(group)) hashes.set(group, row.hash)
          assert.equal(row.hash, hashes.get(group), kind + " markup mismatch")
          assert.equal(row.firstRetained, group === "append" || ["status","replace","morph"].includes(kind))
          assert.equal(row.changedRetained, group === "append" || ["status","morph"].includes(kind))
          report.records.push({variant, sample: i, ...row})
          assert.deepEqual(errors, [])
        }
      }
    }
    console.log(engine, report.version, "samples", samples, "rows", rows, "batch", batch)
    console.log("case variant dispatch50 actions50 dom50 dom95 done50 next50 frameClones fragmentClones")
    for (const kind of cases) for (const variant of Object.keys(scripts)) {
      const rs = report.records.filter(r => r.sample >= 0 && r.kind === kind && r.variant === variant)
      const pct = (key, p = .5) => rs.map(r => r[key]).sort((a,b)=>a-b)[Math.ceil(rs.length * p)-1].toFixed(2)
      console.log(kind, variant, pct("dispatchMs"), pct("actionMs"), pct("domMs"), pct("domMs",.95),
        pct("doneMs"), pct("nextFrameMs"), pct("frames"), pct("fragments"))
    }
    if (process.env.REPORT) fs.writeFileSync(process.env.REPORT, JSON.stringify(report, null, 2) + "\n")
  } finally { await browser.close() }
}
module.exports = { boot, scripts, errors }
if (require.main === module) main().catch(error => { console.error(error); process.exitCode = 1 })
