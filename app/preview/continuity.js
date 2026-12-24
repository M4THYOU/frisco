// Serialized into Chromium's isolated world. Only host-generated names,
// coordinates and timings ever enter animation CSS. All motion is optional.
module.exports = async function present(request, apply) {
  const frame = () => new Promise(resolve => requestAnimationFrame(resolve))
  const plan = request.motion || {}
  const reduced = request.preference==='off' || (request.preference!=='full' && matchMedia('(prefers-reduced-motion: reduce)').matches)
  // A single, identified replacement can resolve on the host's GPU.
  // Never delay a direct patch or schedule two animations of the same edit.
  const local = !request.instant && !reduced && plan.intent==='expand' && plan.anchor && !plan.pairs?.length
  const timed = !local && !request.instant && !reduced && plan.intent !== 'instant'
  const duration = ({quiet:160,expand:310,recompose:280})[plan.intent] || 230
  const before = request.resume?.scroll || [scrollX,scrollY]
  const aliases = new Map()
  for (const pair of Array.isArray(plan.pairs) ? plan.pairs.slice(0,48) : []) {
    if (pair?.from && pair?.to) aliases.set(pair.to,pair.from)
  }
  const sequence = (Array.isArray(plan.sequence) ? plan.sequence.slice(0,5) : []).map(k=>aliases.get(k)||k)
  const landmark = aliases.get(plan.anchor)||plan.anchor
  const priority = new Set([landmark,...sequence,...aliases.values()])
  const names = new Map(), original = new Map(), scrolls = new Map(), oldBoxes = new Map()
  const changedShape = new Set(), leaves = new Map(), leafParents = new Map()
  let matched=0, animated=false, applied=false, mutationError, anchor
  const directKey = el=>el.dataset.csId || el.dataset.copy || el.id
  // Sites imported from a file often have no IDs. Match only unique,
  // meaningful landmarks or identical short, visible text within a landmark.
  // Repeated and unidentifiable content stays with the parent dissolve.
  function objects(next, root=document.body) {
    const elements = root.querySelectorAll('[data-cs-id],[data-copy],[id],main,header,footer,nav,h1,h2,h3,button,summary,figure,figcaption,tr,article,img,svg,p')
    const unique = new Map()
    for (const el of elements) {
      if (el.matches('style,script,defs,defs *,title') || el.closest('template')) continue
      let key = directKey(el)
      if (key && (el.parentElement && directKey(el.parentElement)===key)) continue
      if (!key) {
        const tag = el.localName
        const parent = el.parentElement?.closest('[data-cs-id],[data-copy],[id]')
        const scope = parent && directKey(parent) || ''
        let label = ''
        if (!['main','nav','header','footer','h1'].includes(tag)) {
          label = (el.getAttribute('aria-label') || el.getAttribute('alt') || el.textContent).trim().replace(/\s+/g,' ')
          if (!label || label.length>96) continue
        }
        key = '\u0000'+scope+'/'+tag+'/'+label
      }
      if (key.length>160) continue
      const match = next ? aliases.get(key)||key : key
      unique.set(match,unique.has(match) ? null : el)
    }
    // If a row becomes a chart bar, its label and value can travel with
    // it. Match unchanged leaves only inside the explicitly paired object.
    // Repeated values are ambiguous and stay in their parent's snapshot.
    for (const from of new Set(aliases.values())) {
      const parent = unique.get(from)
      if (!parent) continue
      for (const child of parent.querySelectorAll('td,th,span,strong,b,em,small,code,div,p,h1,h2,h3')) {
        if (child.childElementCount) continue
        const text = child.textContent.trim().replace(/\s+/g,' ')
        if (!text || text.length>80) continue
        const name = '\u0000leaf/'+from+'/'+text
        leafParents.set(name,from)
        unique.set(name,unique.has(name) ? null : child)
      }
    }
    for (const [key,el] of unique) if (!el) unique.delete(key)
    return unique
  }
  function inView(r) {
    return r.width && r.height && r.bottom>0 && r.top<innerHeight && r.right>0 && r.left<innerWidth
  }
  const old = objects(false)
  // Determine correspondence in an inert template before taking snapshots.
  // Otherwise each unmatched cell would fade in its old location while the
  // empty row containing it moved to become a chart bar.
  let future
  if (timed && request.html && typeof document.startViewTransition==='function') {
    const template = document.createElement('template')
    template.innerHTML = request.html
    future = objects(true,template.content)
  }
  // Preserve reading position if something above the fold grows. At the
  // top of the page a redesign is allowed to introduce a new first section.
  let pin
  for (const [key,el] of old) {
    if (el.scrollTop || el.scrollLeft) scrolls.set(key,[el.scrollLeft,el.scrollTop])
    if (before[1]<=0) continue
    const r = el.getBoundingClientRect()
    if (!inView(r) || r.top<0 || r.height>=innerHeight) continue
    const position = getComputedStyle(el).position
    if (position==='fixed'||position==='sticky') continue
    if (!pin || key===landmark || (pin.key!==landmark && r.top<pin.y)) pin = {key,y:r.top}
  }
  function nameElements(map,next) {
    // Explicit matches and model intent win the bounded compositor budget.
    const rank = key => (priority.has(key)?4:0)+(names.has(key)?2:0)+(key.startsWith('\u0000')?0:1)
    let count=0
    for (const [key,el] of [...map].sort(([a],[b])=>rank(b)-rank(a))) {
      if (count>=48) break
      if (original.has(el) || (next ? !names.has(key) : future && !future.has(key))) continue
      const rect = el.getBoundingClientRect()
      if (!inView(rect)) continue
      if (next) {
        matched++
        const first = oldBoxes.get(key)
        const ratio = rect.width*first.height/(rect.height*first.width)
        if (ratio>1.9 || ratio<1/1.9) changedShape.add(key)
      } else oldBoxes.set(key,rect)
      if (leafParents.has(key)) {
        // A right-aligned number might have very different padding in a
        // table cell and a chart label. Track the center of the glyphs.
        const range = document.createRange()
        range.selectNodeContents(el)
        const ink = range.getBoundingClientRect()
        const offset = {x:ink.left-rect.left+(ink.width-rect.width)/2,y:ink.top-rect.top+(ink.height-rect.height)/2}
        if (!next) leaves.set(key,offset)
        else {
          const start = leaves.get(key)
          leaves.set(key,{x:start.x-offset.x,y:start.y-offset.y,rect})
        }
      }
      if (!names.has(key)) names.set(key,'cs'+names.size)
      const name = names.get(key)
      original.set(el,[el.style.getPropertyValue('view-transition-name'),el.style.getPropertyPriority('view-transition-name')])
      el.style.setProperty('view-transition-name',name,'important')
      if (key===landmark) anchor=name
      count++
    }
  }
  function restore() {
    for (const [el,[value,priority]] of original) {
      if (value) el.style.setProperty('view-transition-name',value,priority)
      else el.style.removeProperty('view-transition-name')
    }
    original.clear()
  }
  const style = document.createElement('style')
  function timing() {
    const carrying = new Set([...names.keys()].filter(key=>leafParents.has(key)).map(key=>leafParents.get(key)))
    const easing = carrying.size ? 'cubic-bezier(.36,.06,.20,1)' : 'cubic-bezier(.22,.72,.20,1)'
    let css = '::view-transition{pointer-events:none}::view-transition-group(*){animation-duration:'+duration+'ms;animation-timing-function:'+easing+'}'
    css += '::view-transition-group(root){animation-duration:165ms}'+
      '@keyframes csOld{from{opacity:1}to{opacity:0}}@keyframes csNew{from{opacity:0}to{opacity:1}}'
    for (const [key,name] of names) {
      const index = sequence.indexOf(key)
      if (name===anchor) css += '::view-transition-group('+name+'){z-index:1}'
      if (leaves.get(key)?.rect) {
        // One copy of identical text stays legible throughout the move.
        const {x,y,rect} = leaves.get(key)
        css += '@keyframes shift'+name+'{from{translate:'+x+'px '+y+'px}to{translate:0 0}}'+
          '::view-transition-old('+name+'){animation:none;opacity:0}'+
          '::view-transition-new('+name+'){width:'+rect.width+'px;height:'+rect.height+'px;left:50%;top:50%;transform:translate(-50%,-50%);animation:shift'+name+' '+duration+'ms '+easing+' both}'
        continue
      }
      const backdrop = aliases.size && key.startsWith('\u0000') && old.get(key)?.matches('main,header,footer,nav')
      if (index<0 && !backdrop && !priority.has(key) && !changedShape.has(key)) continue
      // All boxes travel together. Stagger the reveal only, so adjacent
      // rows keep their order even when the entire list moves downwards.
      const delay = Math.max(0,index)*14
      const fit = changedShape.has(key) ? 'width:100%;height:100%;object-fit:none;object-position:left center;' : ''
      const clear = backdrop || carrying.has(key)
      const exit = Math.round(duration*(clear ? .17 : .32))
      const enter = Math.round(duration*(carrying.has(key) ? .28 : backdrop ? .1 : .17))+delay
      css += '::view-transition-old('+name+'){'+fit+'animation:csOld '+exit+'ms linear '+(clear?0:delay)+'ms both}'+
        '::view-transition-new('+name+'){'+fit+'animation:csNew '+Math.round(duration*.4)+'ms ease-out '+enter+'ms both}'
    }
    style.textContent = css
    document.head.append(style)
  }
  function update(animate=false) {
    if (applied) return
    restore()
    try { apply(request) } catch (error) { mutationError=error; throw error }
    applied=true
    const current = objects(true)
    for (const [key,[x,y]] of scrolls) {
      const el = current.get(key)
      if (el) el.scrollTo({left:x,top:y,behavior:'instant'})
    }
    const target = pin && current.get(pin.key)
    const top = target && target.getClientRects().length ? scrollY+target.getBoundingClientRect().top-pin.y : before[1]
    scrollTo({left:before[0],top,behavior:'instant'})
    if (animate) {
      nameElements(current,true)
      timing()
    }
  }
  if (timed && typeof document.startViewTransition==='function') {
    let limit
    try {
      nameElements(old,false)
      timing()
      const transition = document.startViewTransition(()=>update(true))
      limit = setTimeout(()=>transition.skipTransition(),850)
      await transition.ready.catch(()=>{})
      animated = document.getAnimations().some(a=>a.effect?.pseudoElement?.startsWith('::view-transition'))
      await transition.finished
    } catch {
      // A skipped or unsupported transition must never discard a valid edit.
      if (mutationError) throw mutationError
    } finally {
      clearTimeout(limit)
      restore()
      style.remove()
    }
  }
  if (!applied) update()
  // Only a final, stamped paint can make new hit geometry authoritative.
  await frame()
  await frame()
  const info = {animated, matched, reduced:!!reduced}
  if (local || (timed && !animated && plan.intent==='recompose' && aliases.size)) {
    const elements = objects(false)
    const ids = local ? [plan.anchor] : [...aliases.keys()].filter(id=>old.has(aliases.get(id)))
    const regions = []
    for (const id of ids.slice(0,6)) {
      const el = elements.get(id)
      if (!el || directKey(el)!==id || !el.isConnected) continue
      const r = el.getBoundingClientRect()
      if (inView(r)) regions.push([r.x/innerWidth,r.y/innerHeight,r.width/innerWidth,r.height/innerHeight])
    }
    if (regions.length) info.regions = regions
  }
  return info
}
