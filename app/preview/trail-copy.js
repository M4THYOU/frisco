// Only these annotated, text-only leaves of our own HTML template are writable.
const slot = /(<([a-z0-9]+)\b[^<>]* data-copy="([a-z-]+)"[^<>]*>)([^<>]*)(<\/\2>)/g
const escape = value => value.replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('>','&gt;')

function seed(html) {
  return Array.from(html.matchAll(slot), ([, , tag, key, text]) => ({
    key, role:key === 'save' ? 'button' : tag, text
  }))
}
function render(html, values) {
  return html.replace(slot, (all, open, _tag, key, _text, close) =>
    Object.hasOwn(values,key) ? open + escape(values[key]) + close : all)
}
// Operates only in the owned Trail notes document, preserving focus, scroll and form state.
function refresh({values}) {
  for (const leaf of document.querySelectorAll('[data-copy]')) {
    const key = leaf.dataset.copy
    if (!Object.hasOwn(values,key)) continue
    if (key === 'save') {
      leaf.dataset.label = values[key]
      if (leaf.closest('button')?.getAttribute('aria-pressed') === 'true') continue
    }
    if (leaf.textContent !== values[key]) leaf.textContent = values[key]
  }
}
module.exports = {seed, render, refresh}
