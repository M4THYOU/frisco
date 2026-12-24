import {getDocument, GlobalWorkerOptions, TextLayer, PasswordResponses} from './vendor/build/pdf.min.mjs'
import {textLines, scanLines} from './lines.js'

const resource = path => new URL('vendor/'+path, import.meta.url).href
GlobalWorkerOptions.workerSrc = resource('build/pdf.worker.min.mjs')

const gap = 18
const pixelsPerPoint = 96/72
const clamp = (n,lo,hi)=> Math.max(lo,Math.min(hi,n))

function password(ctx,unlock,reason) {
  const form = document.createElement('form')
  form.className = 'notice'
  const prompt = document.createElement('p')
  prompt.textContent = reason===PasswordResponses.INCORRECT_PASSWORD
    ? 'Incorrect password. Try again.' : 'Enter the password to open this PDF.'
  const input = document.createElement('input')
  input.className = 'pdf-password'
  input.type = 'password'
  input.autocomplete = 'off'
  input.setAttribute('aria-label','PDF password')
  const button = ctx.button('Open',()=>{},'Open PDF')
  button.type = 'submit'
  form.append(prompt,input,button)
  form.onsubmit = event=>{
    event.preventDefault()
    const value = input.value
    input.value = ''
    form.remove()
    unlock(value)
  }
  ctx.root.replaceChildren(form)
}

function controls(ctx,viewer) {
  const tools = document.createElement('div')
  tools.className = 'pdf-tools'
  const icon = (title,path,action)=>{
    const button = ctx.button('',action,title)
    button.setAttribute('aria-label',title)
    const svg = document.createElementNS('http://www.w3.org/2000/svg','svg')
    svg.setAttribute('viewBox','0 0 24 24')
    const glyph = document.createElementNS(svg.namespaceURI,'path')
    glyph.setAttribute('d',path)
    glyph.setAttribute('stroke','currentColor')
    glyph.setAttribute('fill','none')
    glyph.setAttribute('stroke-width','1.8')
    glyph.setAttribute('stroke-linecap','round')
    glyph.setAttribute('stroke-linejoin','round')
    svg.append(glyph)
    button.append(svg)
    return button
  }
  const page = document.createElement('input')
  page.type = 'text'
  page.inputMode = 'numeric'
  page.maxLength = 6
  page.setAttribute('aria-label','Page number')
  page.style.width = (String(viewer.count).length+2)+'ch'
  page.onfocus = ()=>page.select()
  page.onkeydown = e=>{
    if (e.key==='Escape') page.value = viewer.page
    if (e.key==='Enter' || e.key==='Escape') page.blur()
  }
  page.onchange = ()=>{
    if (/^\d+$/.test(page.value)) viewer.go(Number(page.value))
    page.value = viewer.page
  }
  const total = document.createElement('span')
  total.className = 'pdf-total'
  total.textContent = '/ '+viewer.count
  const previous = icon('Previous page','M15 6l-6 6 6 6',()=>viewer.go(viewer.page-1))
  const next = icon('Next page','M9 6l6 6-6 6',()=>viewer.go(viewer.page+1))
  const separator = document.createElement('span')
  separator.className = 'pdf-divider'
  const smaller = icon('Zoom out','M5 12h14',()=>viewer.zoom(0.8))
  const larger = icon('Zoom in','M5 12h14M12 5v14',()=>viewer.zoom(1.25))
  const fit = ctx.button('',()=>viewer.zoom(0),'Fit page width')
  fit.className = 'pdf-scale'
  const rotate = icon('Rotate clockwise','M20 11a8 8 0 1 0-2 7M20 4v7h-7',viewer.rotate)
  tools.append(previous,page,total,next,separator,smaller,fit,larger,rotate)
  ctx.toolbar.append(tools)
  return (box)=>{
    const {number,scale,limit} = box
    const factor = scale/pixelsPerPoint
    if (document.activeElement!==page) page.value = number
    previous.disabled = number===1
    next.disabled = number===viewer.count
    smaller.disabled = factor<=0.2
    larger.disabled = factor>=4 || scale>=limit
    fit.textContent = Math.round(factor*100)+'%'
  }
}

// OCR is local, serial, and only for pages without visible text. Downscale
// unusually large or noisy images before handing them to the native helper.
async function recognize(ctx,canvas) {
  let source = canvas
  const scratch = document.createElement('canvas')
  let factor = Math.min(1,Math.sqrt(8_000_000/(canvas.width*canvas.height)))
  while (true) {
    if (factor < 1) {
      scratch.width = Math.max(1,Math.floor(canvas.width*factor))
      scratch.height = Math.max(1,Math.floor(canvas.height*factor))
      scratch.getContext('2d').drawImage(canvas,0,0,scratch.width,scratch.height)
      source = scratch
    }
    const png = await new Promise(resolve=>source.toBlob(resolve,'image/png'))
    if (!png) throw new Error('Image unavailable')
    if (png.size < 12_000_000) return ctx.ocr(new Uint8Array(await png.arrayBuffer()))
    factor *= 0.7
  }
}

export async function render(ctx) {
  const {root,state} = ctx
  const task = getDocument({
    data:ctx.bytes,
    cMapUrl:resource('cmaps/'), standardFontDataUrl:resource('standard_fonts/'),
    wasmUrl:resource('wasm/'), iccUrl:resource('iccs/'), useWorkerFetch:true,
    enableXfa:false, canvasMaxAreaInBytes:64*1024*1024
  })
  task.onPassword = (unlock,reason)=>password(ctx,unlock,reason)
  window.addEventListener('pagehide',()=>task.destroy(),{once:true})
  let pdf
  try { pdf = await task.promise }
  catch { throw new Error('This PDF is damaged or unreadable.') }
  if (!pdf.numPages) throw new Error('This PDF contains no pages.')
  if (pdf.numPages>50_000) throw new Error('Open a section with at most 50,000 pages.')
  root.classList.add('pdf-reader')
  const stack = document.createElement('div')
  stack.className = 'pdf-stack'
  const first = await pdf.getPage(1)
  const dimensions = page=>{
    const {width,height} = page.getViewport({scale:1})
    if (!(width>0 && height>0 && Number.isFinite(width+height))) throw new Error('Invalid PDF page size.')
    return {width,height}
  }
  // Use the first page as a placeholder for as-yet unread pages. Only pages
  // near the viewport have a raster, text layer, or outstanding render task.
  const initial = dimensions(first)
  const pages = Array.from({length:pdf.numPages},(_,i)=>({number:i+1,...initial}))
  const live = new Map()
  let current = clamp(Math.round(state.page)||1,1,pages.length)
  let zoom = state.zoom ? clamp(Number(state.zoom),0.2,4) : 0
  let rotation = [90,180,270].includes(state.rotation) ? state.rotation : 0
  let width, lastWidth, loading = Promise.resolve()
  const scans = new Map()
  const viewer = {
    count:pages.length,
    get page() {return current},
    go(n) {
      current=clamp(n,1,pages.length)
      root.scrollTop = pages[current-1].y-gap
      refresh()
    },
    zoom(by) {
      zoom = by ? clamp(pages[current-1].scale/pixelsPerPoint*by,0.2,4) : 0
      layout()
    },
    rotate() {
      rotation = (rotation+90)%360
      layout()
    }
  }
  const update = controls(ctx,viewer)

  function discard(slot) {
    live.delete(slot.box)
    slot.node.remove()
    slot.render?.cancel()
    slot.text?.cancel()
    slot.page?.cleanup()
    if (slot.canvas) slot.canvas.width = 0
  }

  function layout() {
    const anchor = pages[current-1]
    const offset = anchor.h ? (root.scrollTop+gap-anchor.y)/anchor.h : Number(state.offset)||0
    const left = width ? (root.scrollLeft+lastWidth/2)/width : state.center ?? 0.5
    const available = root.clientWidth
    lastWidth = available
    width = available
    let height = gap
    for (const box of pages) {
      const [w,h] = rotation%180 ? [box.height,box.width] : [box.width,box.height]
      const requested = zoom ? zoom*pixelsPerPoint : Math.min(1000,Math.max(1,available-gap*2))/w
      // Keep the scrolling surface within Chromium's 33.5M CSS pixel limit
      // even when zooming into unusually tall or many-thousand-page files.
      const limit = Math.min(16000/Math.max(w,h),(32_000_000/pages.length-2*gap)/h)
      const scale = Math.min(requested,limit)
      const existing = live.get(box)
      if (existing && (scale!==box.scale || rotation!==box.rotation)) discard(existing)
      Object.assign(box,{scale,limit,rotation,w:w*scale,h:h*scale,y:height})
      width = Math.max(width,box.w+gap*2)
      height += box.h+gap
    }
    stack.style.width = width+'px'
    stack.style.height = Math.max(height,pages.at(-1).y-gap+root.clientHeight)+'px'
    root.scrollTop = anchor.y-gap+offset*anchor.h
    root.scrollLeft = left*width-root.clientWidth/2
    refresh()
  }

  function position(slot) {
    const {box,node} = slot
    Object.assign(node.style,{left:((width-box.w)/2)+'px', top:box.y+'px',width:box.w+'px',height:box.h+'px'})
  }

  function refresh() {
    const y = root.scrollTop
    const bottom = y+root.clientHeight
    const anchor = y+Math.min(140,root.clientHeight/3,pages[current-1].h/2+gap)
    let lo=0, hi=pages.length
    while (lo+1<hi) {
      const m = (lo+hi)>>1
      if (pages[m].y<=anchor) lo=m
      else hi=m
    }
    const active = pages[lo]
    current = active.number
    for (const [box,slot] of live) {
      if (box.y+box.h<y-gap*3 || box.y>bottom+gap*3) discard(slot)
    }
    let i=lo
    while (i>0 && pages[i].y>y-gap*2) i--
    for (;i<pages.length && pages[i].y<bottom+gap*2;i++) {
      const box = pages[i]
      if (box.y+box.h<y-gap*3) continue
      if (!live.has(box)) {
        const node = document.createElement('section')
        node.className = 'pdf-sheet'
        node.dataset.loading = 'Page '+box.number
        node.setAttribute('aria-label','Page '+box.number)
        stack.append(node)
        const slot = {node,box,note:''}
        live.set(box,slot)
        slot.ready = paint(slot)
      }
      position(live.get(box))
    }
    update(active)
    ctx.status(live.get(active)?.note||'')
    // Overwrite obsolete pixel scroll positions when restoring at a different
    // window size. Keep the logical page and the relative reading position.
    ctx.save({page:current,zoom,rotation,offset:(y+gap-active.y)/active.h,
      center:(root.scrollLeft+root.clientWidth/2)/width,rootX:root.scrollLeft,rootY:y})
  }

  async function paint(slot) {
    const {node,box} = slot
    const valid = ()=>live.get(box)===slot
    const note = message=>{
      slot.note = message
      if (valid() && current===box.number) ctx.status(message)
    }
    try {
      const page = slot.page = await pdf.getPage(box.number)
      if (!valid()) return
      const size = dimensions(page)
      if (size.width!==box.width || size.height!==box.height) {
        Object.assign(box,size)
        layout()
        if (!valid()) return
      }
      const viewport = page.getViewport({scale:box.scale,rotation:(page.rotate+box.rotation)%360})
      const density = Math.min(Math.max(devicePixelRatio,2/box.scale),Math.sqrt(8_000_000/(box.w*box.h)),8192/Math.max(box.w,box.h))
      const canvas = slot.canvas = document.createElement('canvas')
      canvas.width = Math.max(1,Math.floor(box.w*density))
      canvas.height = Math.max(1,Math.floor(box.h*density))
      slot.render = page.render({canvas,viewport,transform:[canvas.width/box.w,0,0,canvas.height/box.h,0,0]})
      await slot.render.promise
      slot.render = null
      if (!valid()) return
      delete node.dataset.loading
      node.append(canvas)
      const layer = document.createElement('div')
      layer.className = 'pdf-text'
      layer.style.setProperty('--total-scale-factor',viewport.scale*viewport.userUnit)
      node.append(layer)
      try {
        slot.text = new TextLayer({container:layer,viewport,textContentSource:page.streamTextContent()})
        await slot.text.render()
        if (!valid()) return
        if (textLines(ctx,layer,slot.text.textDivs,box.number)) return
      } catch {
        if (!valid()) return
      } finally {
        slot.text = null
      }
      layer.removeAttribute('data-main-rotation')
      layer.style.width = layer.style.height = '100%'
      layer.replaceChildren()
      note('Reading scan…')
      const key = box.number+'/'+box.rotation
      if (!scans.has(key)) {
        const request = loading.then(()=>valid() ? recognize(ctx,canvas) : [])
        loading = request.catch(()=>{})
        const lines = await request
        if (!valid()) return
        if (scans.size>=10) scans.delete(scans.keys().next().value)
        scans.set(key,lines)
      }
      if (scanLines(ctx,layer,scans.get(key),box.number)) {
        note('Recognized text')
        return
      }
      ctx.target(layer,'Page '+box.number,'Image page')
      note('Image only')
    } catch {
      if (!valid()) return
      if (slot.canvas?.isConnected) {
        ctx.target(node,'Page '+box.number,'Image page')
        note('Text recognition unavailable')
      } else {
        node.dataset.loading = 'Unable to display page '+box.number
        note('Page unavailable')
      }
    }
  }

  root.replaceChildren(stack)
  layout()
  root.addEventListener('scroll',refresh,{passive:true})
  const size = new ResizeObserver(layout)
  size.observe(root)
  window.addEventListener('pagehide',()=>{
    size.disconnect()
    for (const slot of live.values()) discard(slot)
  },{once:true})
  await live.get(pages[current-1])?.ready
}
