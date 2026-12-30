import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { runInNewContext } from "node:vm"

// Exercise the actual inline counter with GitHub-style paginated responses.
const html = readFileSync("docs/index.html", "utf8")
const start = html.indexOf("const downloadsEl =")
assert(start > 0)
const script = html.slice(start, html.indexOf("</script>", start))
const cache = new Map()
const pages = []
let fail = false
let firstReleaseCount = 98
function release(tag_name, download_count) {
  return { tag_name, assets: [
    { name: "bloodslides-update.zip", download_count: 50 },
    { name: "appcast.xml", download_count: 100 },
    { name: "bloodslides-macos-arm64.dmg", download_count }
  ] }
}
async function visit() {
  const el = { hidden: true }
  runInNewContext(script, {
    document: { querySelector: () => el },
    sessionStorage: { getItem: key => cache.get(key), setItem: (key, value) => cache.set(key, value) },
    fetch: async url => {
      const page = Number(new URL(url).searchParams.get("page"))
      pages.push(page)
      return {
        ok: !(fail && page === 2),
        headers: new Headers(page === 1 ? { Link: '<https://api.github.com/>; rel="next"' } : {}),
        json: async () => page === 1
          ? [release("v0.2.10", 1), release("v0.2.1", 22), release("v0.1.99", 30)]
          : [release("v0.2.2", firstReleaseCount), { ...release("v0.3.0", 100), prerelease: true }]
      }
    }
  })
  await new Promise(resolve => setImmediate(resolve))
  return el
}
cache.set("bloodslides:downloads", JSON.stringify({ count: 121, at: Date.now() }))
assert.equal((await visit()).hidden, true)
assert.deepEqual(pages, [1, 2])
cache.clear()
pages.length = 0
firstReleaseCount = 99
const visible = await visit()
assert.equal(visible.hidden, false)
assert.match(visible.textContent, /100 downloads$/)
assert.match((await visit()).textContent, /100 downloads$/)
assert.deepEqual(pages, [1, 2])
cache.clear()
fail = true
assert.equal((await visit()).hidden, true)
assert.equal(cache.size, 0)
assert.deepEqual(pages, [1, 2, 1, 2])
console.log("Download counter tests passed")
