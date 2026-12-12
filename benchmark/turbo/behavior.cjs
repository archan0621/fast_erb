const assert = require("node:assert/strict")
const playwright = require("playwright-core")
const {boot, scripts, errors} = require("./browser.cjs")

async function checks() {
  const main = document.querySelector("main")
  const tick = () => new Promise(resolve => requestAnimationFrame(resolve))
  const wait = ms => new Promise(resolve => setTimeout(resolve, ms))
  const check = (value, label) => { if (!value) throw Error(label) }
  const stream = (action, attrs, html) =>
    `<turbo-stream action="${action}" ${attrs}><template>${html}</template></turbo-stream>`
  async function send(html) {
    Turbo.renderStreamMessage(html)
    await tick()
    await tick()
    check(!document.querySelector("turbo-stream"), "stream cleanup")
  }
  for (const action of ["append", "prepend", "before", "after"]) {
    main.innerHTML = '<div id="list"><i id="one">1</i><i id="two">2</i><i id="three">3</i></div>'
    const target = ["before","after"].includes(action) ? "two" : "list"
    await send(stream(action, 'target="' + target + '"', '<i id="one">A</i><b>B</b>'))
    check(main.textContent === {append:"23AB", prepend:"AB23", before:"AB23", after:"2AB3"}[action], action)
  }
  main.innerHTML = '<div id="list"><em><b id="nested">inside</b></em><i id="x">a</i><i id="x">b</i></div>'
  await send(stream("append", 'target="list"', '<i id="x">c</i><b id="nested">outside</b>'))
  check(main.textContent === "insidecoutside", "all duplicates and direct children only")
  main.innerHTML = '<div id="list"><form id="record"><input name="id"><input name="nextElementSibling"></form><i id="x">a</i></div>'
  await send(stream("prepend", 'target="list"', '<form id="record"><input name="id" value="new"></form><i id="x">b</i>'))
  check(main.textContent === "b" && main.querySelectorAll("form").length === 1 &&
        main.querySelector("input").value === "new", "form controls shadow properties")
  main.innerHTML = '<div class="item"></div><div class="item"></div>'
  await send(stream("append", 'targets=".item"', "<i>ok</i>"))
  check(main.textContent === "okok", "multi target")
  document.addEventListener("turbo:before-stream-render", e => e.preventDefault(), {once:true})
  await send(stream("remove", 'targets=".item"', ""))
  check(main.textContent === "okok", "cancelled stream")
  for (const id of ["pin", "핀"]) {
    main.innerHTML = `<div id="list"><b id="${id}" data-turbo-permanent>kept</b></div>`
    await send(stream("update", 'target="list"', `<b id="${id}" data-turbo-permanent>lost</b>`))
    check(main.textContent === "kept", "permanent " + id)
  }
  main.innerHTML = '<div id="list"></div>'
  await send(stream("update", 'target="list"', '<input id="edit" autofocus>'))
  check(document.activeElement.id === "edit", "stream autofocus")
  await send(stream("append", 'target="list"', '<input id="new" autofocus>'))
  check(document.activeElement.id === "edit", "preserved focus")

  // Reject a global batching rewrite with a concrete counterexample.
  main.innerHTML = '<div id="list"></div>'
  const append = html => stream("append", 'target="list"', html)
  const a = '<i id="same">a</i>', b = '<i id="same">b</i>'
  await send(append(a) + append(b))
  check(main.textContent === "b", "last wins")
  main.firstElementChild.replaceChildren()
  await send(append(a + b))
  check(main.textContent === "ab", "duplicates within one action")

  // Exercise Turbo's own FetchRequest and StreamObserver with an open body.
  main.innerHTML = '<turbo-frame id="board"></turbo-frame><div id="list"></div>'
  let controller, requestId
  const original = window.fetch
  window.fetch = async (_, options) => {
    requestId = options.headers.get("X-Turbo-Request-Id")
    return new Response(new ReadableStream({start(c) { controller = c }}),
                        {headers: {"Content-Type": "text/vnd.turbo-stream.html"}})
  }
  main.firstElementChild.src = "/chunk"
  for (let i = 0; !controller && i < 30; i++) await tick()
  window.fetch = original
  check(controller && requestId, "fetch intercepted")
  const bytes = text => new TextEncoder().encode(append(text))
  controller.enqueue(bytes("a"))
  await wait(100)
  check(main.textContent === "", "HTTP stream waited for EOF")
  controller.enqueue(bytes("b"))
  controller.close()
  for (let i = 0; main.textContent !== "ab" && i < 30; i++) await tick()
  check(main.textContent === "ab", "stream body delivered")
  const source = new EventTarget()
  Turbo.connectStreamSource(source)
  const emit = data => source.dispatchEvent(new MessageEvent("message", {data: append(data)}))
  emit("c")
  await tick()
  await tick()
  check(main.textContent === "abc", "connected message")
  Turbo.disconnectStreamSource(source)
  emit("d")
  await tick()
  await tick()
  check(main.textContent === "abc", "disconnected message")

  const visits = []
  const visit = Turbo.session.visit
  Turbo.session.visit = (url, options) => visits.push([url, options.action])
  await send(stream("refresh", 'request-id="' + requestId + '"', ""))
  await wait(Turbo.session.pageRefreshDebouncePeriod + 80)
  check(visits.length === 0, "recent request ignored")
  await send(stream("refresh", 'request-id="external"', "").repeat(10))
  await wait(Turbo.session.pageRefreshDebouncePeriod + 80)
  Turbo.session.visit = visit
  check(visits.length === 1 && visits[0][0] === document.baseURI && visits[0][1] === "replace", "refresh burst")

  let events = []
  for (const name of ["before-fetch-request","before-frame-render","frame-render","frame-load"])
    document.addEventListener("turbo:" + name, () => events.push(name))
  main.innerHTML = '<div style="height:6000px"></div><turbo-frame style="display:block;height:40px" id="board" loading="lazy" src="/lifecycle"><b id="old" data-turbo-permanent>kept</b></turbo-frame>'
  const old = document.getElementById("old"), frame = main.lastElementChild
  await wait(120)
  check(events.length === 0, "offscreen lazy request")
  frame.scrollIntoView()
  for (let i = 0; events.length < 4 && i < 120; i++) await tick()
  check(events.join() === "before-fetch-request,before-frame-render,frame-render,frame-load", events.join())
  check(old.isConnected && old.textContent === "kept", "frame permanent identity")
  check(window.frameScript === "field", "script after autofocus")
  check(frame.hasAttribute("complete") && !frame.hasAttribute("busy"), "frame completion")

  // A promoted link must still update the address.
  const link = frame.querySelector("a")
  link.click()
  for (let i = 0; events.length < 8 && i < 120; i++) await tick()
  check(location.pathname === "/scoped" && frame.querySelector("#orders"), "promoted navigation")
  await wait(100)
  return events
}

async function run() {
  const engine = process.env.BROWSER || "chromium"
  const browser = await playwright[engine].launch({timeout: 15000})
  try {
    for (const variant of Object.keys(scripts)) {
      const page = await boot(browser, variant)
      await page.route("**/lifecycle", route => route.fulfill({contentType: "text/html",
        body: '<turbo-frame id="board"><b id="old" data-turbo-permanent>lost</b><input id="field" autofocus><a data-turbo-action="advance" href="/scoped">Next</a><script>window.frameScript = document.activeElement.id</script></turbo-frame>'}))
      const events = await page.evaluate(checks)
      assert.deepEqual(events.slice(4), events.slice(0,4))
      assert.deepEqual(errors, [])
      console.log(engine, browser.version(), variant, "passed")
      await page.close()
    }
  } finally { await browser.close() }
}
run().catch(error => { console.error(error); process.exitCode = 1 })
