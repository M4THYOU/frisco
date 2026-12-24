// Runs only in a Chromium isolated world. Keep DOM references there, scoped
// to the last observation. The model supplies no code, selectors or events.
function interact(action) {
  const el = globalThis.observed?.get(action.ref)
  if (action.action==='scroll') {
    scrollBy(0,action.direction==='up' ? -700 : 700)
    return
  }
  if (!el?.isConnected || el.disabled || !el.checkVisibility() || el.closest('form')) return 'Control unavailable'
  if (action.action==='select' && el.matches('select')) {
    if (![...el.options].some(o=>o.value===action.value && !o.disabled)) return 'Unknown option'
    el.value = action.value
    for (const type of ['input','change']) el.dispatchEvent(new Event(type,{bubbles:true}))
  } else if (action.action==='click' && el.matches('a[href],button,summary,[role=button],[role=tab]')) {
    if (el.matches('a') && (!/^https?:$/.test(el.protocol) || el.hasAttribute('download'))) return 'Unsupported link'
    el.click()
  } else return 'Unsupported action'
}

function snapshot(offset) {
  const controls = []
  const observed = globalThis.observed = new Map()
  const root = document.querySelector('main,[role=main],article') || document.body
  const text = (root?.innerText || '').replace(/\n{3,}/g,'\n\n')
  // Prefer controls in the viewport, then the rest of the document.
  const items = []
  for (const el of document.querySelectorAll('a[href],button,summary,select,[role=button],[role=tab]')) {
    if (el.disabled || el.closest('form') || !el.checkVisibility()) continue
    const r = el.getBoundingClientRect()
    if (!r.width || !r.height) continue
    items.push({el,visible:r.bottom>0 && r.top<innerHeight})
    if (items.length>=1500) break
  }
  for (const {el,visible} of items.sort((a,b)=>b.visible-a.visible)) {
    const label = (el.getAttribute('aria-label') || el.innerText || el.title || '').trim().slice(0,100)
    if (!label && !el.matches('select')) continue
    const ref = controls.length+1
    const item = {ref,label,visible,role:el.getAttribute('role')||el.localName}
    if (el.matches('a') && /^https?:$/.test(el.protocol)) item.url = el.href.slice(0,512)
    if (el.matches('select')) item.options = Array.from(el.options).slice(0,30).map(o=>o.value.slice(0,80))
    controls.push(item)
    observed.set(ref,el)
    if (controls.length>=55) break
  }
  const start = offset ?? Math.max(0,text.indexOf(document.elementFromPoint(innerWidth/2,80)?.innerText?.slice(0,60)))
  return {url:location.href,title:document.title.slice(0,200),controls,offset:start,
    text:text.slice(start,start+12000),length:text.length}
}
module.exports = {snapshot,interact}
