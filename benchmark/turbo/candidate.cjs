// Lab-only A/B changes to an in-memory copy of the published Turbo bundle.
// Nothing in the gem imports this file. Refuse unknown builds.
const { createHash } = require("node:crypto")
const digest = source => createHash("sha256").update(source).digest("hex")

function candidate(source, directScan = false) {
  if (digest(source) !== "4867205861f604ded25a2e3ebeb9f1de7313ee7e7d211678e66102d418e550b1")
    throw new Error("Expected turbo-rails 2.0.23 turbo.js")
  function edit(before, after) {
    if (source.split(before).length !== 2) throw new Error("Non-unique anchor: " + before)
    source = source.replace(before, () => after)
  }

  // Isolate the clone cost for ordinary requests. A real backport needs
  // per-navigation proposedVisit state for overlapping history navigations.
  if (!directScan) edit("this.previousFrameElement = currentElement.cloneNode(true);",
       "if (this.action) this.previousFrameElement = currentElement.cloneNode(true);")

  // The direct scan retains Turbo’s templateContent getter and clone.
  // The other experiment inspects inert IDs without the inspection clone.
  // Do not change the actual insertion, event dispatch, ordering or targets.
  for (const id of ['c.getAttribute("id")', 'c.id']) {
    const original = source.split("\n").find(line => line.includes("const newChildrenIds = ") && line.includes(id))
    edit(original, `    const newChildrenIds = new Set();
    for (const c of ${directScan ? "(this.templateContent?.children || [])" : "this.templateElement.content.children"}) {
      if (${id}) newChildrenIds.add(${id});
    }`)
    if (directScan) {
      // Snapshot the matches before removing anything. Do not collapse
      // duplicate DOM ids or match descendants of a direct child.
      const parent = id === 'c.id' ? 'e.parentElement' : 'e'
      const array = source.split("\n").find(line => line.includes("const existingChildren = ") && line.includes(id))
      edit(array, "    const targets = this.targetElements;")
      edit(`return existingChildren.filter((c => newChildrenIds.includes(${id})));`, `const duplicates = [];
    for (const e of targets) {
      const children = ${parent}.children;
      for (let i = 0; i < children.length; i++) {
        const c = children[i];
        if (newChildrenIds.has(${id})) duplicates.push(c);
      }
    }
    return duplicates;`)
    } else {
      edit(`newChildrenIds.includes(${id})`, `newChildrenIds.has(${id})`)
    }
  }

  if (directScan) return source

  // Preserve the original selector path for non-simple IDs. For normal
  // IDs the first matching node in the last matching stream wins.
  edit("function getPermanentElementMapForFragment(fragment) {", `
function getPermanentElementMapForFragment(fragment) {
  const current = queryPermanentElementsAll(document.documentElement)
  if (current.length === 0) return {}
  if (Array.from(current).some(el => !/^[a-zA-Z_][a-zA-Z_0-9-]*$/.test(el.id))) {
    return originalPermanentMap(fragment)
  }
  const incoming = new Map()
  for (const stream of fragment.querySelectorAll("turbo-stream")) {
    const matches = queryPermanentElementsAll(stream.templateElement.content)
    for (let i = matches.length - 1; i >= 0; i--) incoming.set(matches[i].id, matches[i])
  }
  const result = {}
  for (const element of current) {
    if (incoming.has(element.id)) result[element.id] = [element, incoming.get(element.id)]
  }
  return result
}
function originalPermanentMap(fragment) {`)
  return source
}
module.exports = { candidate, digest }
