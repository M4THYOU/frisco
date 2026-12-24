const root = document.querySelector('#reader')
const toolbar = document.querySelector('#tools')
const info = document.querySelector('#info')

function target(element,key,label) {
  element.dataset.gazeKey = String(key).slice(0,320)
  element.dataset.gazeLabel = String(label ?? '').trim().slice(0,360)
  return element
}

let activeTransition
function button(text,onClick,title) {
  const element = document.createElement('button')
  element.type = 'button'
  element.textContent = text
  if (title) element.title = title
  element.addEventListener('click',event=>{
    if (!toolbar.contains(element) || !document.startViewTransition || document.body.dataset.motion==='off' ||
        (document.body.dataset.motion!=='full' && matchMedia('(prefers-reduced-motion: reduce)').matches)) return onClick(event)
    // An async sheet load can outlast the motion budget. The callback still
    // completes once if the browser skips the animation.
    const transition = document.startViewTransition(()=>onClick(event))
    activeTransition = transition
    document.body.dataset.transitioning = 'true'
    const limit = setTimeout(()=>transition.skipTransition(),450)
    transition.ready.catch(()=>{})
    transition.finished.catch(()=>{}).finally(()=>{
      clearTimeout(limit)
      if (activeTransition===transition) {
        delete document.body.dataset.transitioning
        activeTransition = null
      }
    })
  })
  return element
}

async function ocr(png) {
  const response = await fetch('_ocr',{method:'POST',body:png})
  if (!response.ok) throw new Error('Unable to recognize text on this page.')
  return response.json()
}

async function open() {
  const {ext,name,state,motion} = await (await fetch('_meta')).json()
  document.body.dataset.motion = motion
  document.querySelector('#format').textContent = ext.toUpperCase()
  document.title = name
  const input = await fetch('_source')
  if (!input.ok) throw new Error(await input.text())
  const bytes = new Uint8Array(await input.arrayBuffer())
  // Group IDs depend on row order. Never pin a different group after a
  // source edit. The mounted reader separately validates column identities.
  const digest = input.headers.get('X-Source-Digest')
  if (digest!==state.digest) {
    for (const analysis of [state.analysis,...(state.analyses || []).map(([,a])=>a)]) {
      if (!analysis) continue
      delete analysis.pin
      delete analysis.past
      delete analysis.future
    }
    state.digest = digest
  }
  let update
  function save(patch) {
    Object.assign(state,patch)
    clearTimeout(update)
    const publish = ()=>fetch('_state',{method:'POST',body:JSON.stringify(state)})
      .then(response=>{ if (!response.ok) status('Could not save this view.') })
      .catch(()=>status('Could not save this view.'))
    if ('analysis' in patch) publish()
    else update = setTimeout(publish,75)
  }
  function status(text) { info.textContent = text; info.title = text }
  const ctx = {ext,name,bytes,report:!!state.detachedReport,root,toolbar,info,status,target,button,state,save,ocr}
  let reader
  if (ext==='pdf') reader = await import('./pdf/index.js')
  else {
    const grid = await import('./grid/index.js')
    ctx.renderTable = grid.renderTable
    reader = ['xlsx','xls','xlsm','ods','csv','tsv'].includes(ext) || (ext==='txt' && await grid.isDelimited(ctx))
      ? grid : await import('./structured/index.js')
  }
  if (ext!=="pdf") root.replaceChildren()
  await reader.render(ctx)
  // Each sheet records its own position, including any analysis above it.
  if (!root.querySelector('.cg-grid')) {
    if (state.rootY || state.rootX) root.scrollTo(state.rootX || 0,state.rootY || 0)
    root.addEventListener('scroll',()=>save({rootX:root.scrollLeft,rootY:root.scrollTop}),{passive:true})
  }
  document.body.dataset.ready = 'true'
}

open().catch(error=>{
  toolbar.replaceChildren()
  info.textContent = ''
  const message = document.createElement('p')
  message.className = 'notice'
  message.setAttribute('role','alert')
  message.textContent = error.message || 'Unable to display this file.'
  root.replaceChildren(message)
  document.body.dataset.ready = 'error'
})

// Callable only inside the packaged file viewer. No page script, file path,
// camera data, fixation duration or screen coordinate enters this interface.
globalThis.readerExcerpt = async key=>{
  const items = root.querySelectorAll('[data-gaze-key]')
  let index = -1
  for (let i=0; i<items.length;i++) {
    if (items[i].dataset.gazeKey===key) { index = i; break }
  }
  if (index<0) return null
  const element = items[index]
  const grid = element.closest('.cg-grid')
  if (grid?.contextForCell && element.hasAttribute('data-row')) return grid.contextForCell(element)
  const nearby = []
  for (let i=Math.max(0,index-4);i<Math.min(items.length,index+5);i++) {
    const node = items[i]
    if (node.getClientRects().length && node.dataset.gazeLabel)
      nearby.push({key:node.dataset.gazeKey,text:node.dataset.gazeLabel})
  }
  return {nearby}
}
