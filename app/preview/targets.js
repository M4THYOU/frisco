// Isolated world: no DOM writes or synthetic hover. Return clipped geometry and a short semantic label. Never read field values.
module.exports = function hit(x,y,incumbent,fileMode=false,density=0,projectMode=false,canvasMode=false) {
  if (fileMode && document.body?.dataset.transitioning) return null
  // Layout coordinates change with browser zoom. Godot coordinates and the
  // bitmap size do not. Sample the scale of the very frame being queried.
  const zoom = fileMode && density ? devicePixelRatio/density : 1
  x /= zoom
  y /= zoom
  const state = globalThis.geometry ??= { ids:new WeakMap(), keys:new Map(), next:1 }
  const actions = 'button,a[href],input,textarea,select,label,summary,th[data-cs-sort],[role=button],[role=link],[role=tab],[role=checkbox],[role=menuitem],[contenteditable=true]'
  const content = '[data-cs-id],[data-copy],p,li,blockquote,pre,td,th,h1,h2,h3,h4,h5,h6,figcaption,img,video,canvas,svg'
  let best, bestElement, bestKey, score = Infinity
  const seen = new Set()
  for (const [dx,dy] of [[0,0],[0,-8],[0,8],[-8,0],[8,0]]) {
    const node = document.elementFromPoint(x+dx/zoom,y+dy/zoom)
    if (!node) continue
    const button = node.closest(actions)
    // Reader content opts in explicitly. Never highlight a whole rasterized
    // page, scroll spacer, or grid on a miss.
    // A generated section often has a stable ID while its headline does
    // not. Keep that ID for continuity without swallowing the text target.
    const leaf = canvasMode && node.closest(content)
    const semantic = button || leaf || (fileMode ? node.closest('[data-gaze-key]') : node.closest('[data-cs-id]') || node.closest(content) ||
      ([...node.childNodes].some(n => n.nodeType === 3 && n.textContent.trim()) ? node : null))
    const el = semantic || (projectMode || canvasMode ? node : null)
    if (!el || seen.has(el) || el === document.body || el === document.documentElement) continue
    seen.add(el)
    // Virtualized grids can recycle the same element for a different cell,
    // or recreate it for the same one. Track the logical target in both cases.
    // Retain the graphic’s own geometry while grounding it in its authored slot.
    const slot = canvasMode && el.matches('svg,img') && el.parentElement?.closest('[data-cs-id],[id]')
    const graphicKey = slot && slot.querySelectorAll('svg,img').length===1 && (slot.dataset.csId || slot.id)
    const key = fileMode ? el.dataset.gazeKey : projectMode ? '' : el.dataset.csId || el.dataset.copy || el.querySelector('[data-copy]')?.dataset.copy || el.id || graphicKey || ""
    const ids = key ? state.keys : state.ids
    const id = ids.get(key || el) || state.next++
    if (key && !ids.has(key) && ids.size >= 512) ids.delete(ids.keys().next().value)
    ids.set(key || el,id)
    const b = el.getBoundingClientRect()
    let l=Math.max(0,b.left), t=Math.max(0,b.top), r=Math.min(innerWidth,b.right), u=Math.min(innerHeight,b.bottom)
    for (let p=el.parentElement; p; p=p.parentElement) {
      const s = getComputedStyle(p)
      if (s.overflowX === 'visible' && s.overflowY === 'visible') continue
      const c = p.getBoundingClientRect()
      if (s.overflowX !== 'visible') { l=Math.max(l,c.left); r=Math.min(r,c.right) }
      if (s.overflowY !== 'visible') { t=Math.max(t,c.top); u=Math.min(u,c.bottom) }
    }
    if (l>=r || t>=u) continue
    // Bare containers are a fallback. Keep the existing near-miss tolerance
    // for text and controls, even when an ancestor fills the viewport.
    const rank = zoom*Math.hypot(Math.max(l-x,0,x-r),Math.max(t-y,0,y-u)) - (id===incumbent?3:0) + (semantic?0:12)
    if (rank >= score) continue
    score = rank
    bestElement = el
    bestKey = key
    const radius = getComputedStyle(el).borderTopLeftRadius
    best = {id,x:l,y:t,w:r-l,h:u-t,button:!!button,tag:el.localName,
      radius:radius.endsWith('%') ? Math.min(r-l,u-t)*parseFloat(radius)/100 : parseFloat(radius)}
  }
  if (best) {
    if (zoom!==1) for (const k of ['x','y','w','h','radius']) best[k] *= zoom
    const el = bestElement
    const field = el.matches('input,textarea,select') || el.isContentEditable
    if (fileMode && el.dataset.gazeKey) {
      best.label = el.dataset.gazeLabel || ''
      best.key = el.dataset.gazeKey
      return best
    }
    if (projectMode || canvasMode) {
      // Keep the actual element in this isolated world. No page attributes,
      // selectors or hit coordinates are needed to retrieve it after speech.
      const handles = state.handles ??= new Map()
      const prefix = state.prefix ??= crypto.getRandomValues(new Uint32Array(4)).join('-')
      best.key = canvasMode && bestKey ? bestKey.slice(0,128) : prefix + '-' + best.id
      handles.delete(best.key)
      if (handles.size >= 512) handles.delete(handles.keys().next().value)
      handles.set(best.key,new WeakRef(el))
      const privateFields = 'input,textarea,select,option,[contenteditable],[role=textbox]'
      best.label = field || el.closest(privateFields) || el.querySelector(privateFields)
        ? '' : (el.getAttribute('aria-label') || el.getAttribute('alt') || el.innerText || '').trim().slice(0,180)
      return best
    }
    const label = el.getAttribute('aria-label') || el.getAttribute('alt') ||
      (field ? el.labels?.[0]?.innerText || '' : el.innerText || '')
    best.label = label.trim().slice(0,180)
    best.key = (el.dataset.csId || el.dataset.copy || el.querySelector('[data-copy]')?.dataset.copy || el.id || '').slice(0,128)
  }
  return best
}
