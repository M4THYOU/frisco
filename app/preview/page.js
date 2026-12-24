// This function is serialized into Chromium's isolated world. No eval of model
// or source code, no Node bridge. The browser enforces a second boundary (CSP).
module.exports = function page({html, carbonCSS, capture, title, trail, motion, resume, hidden, forceForm, blocks, composition, turns}) {
  const tags = new Set(('main article header footer section nav aside div address h1 h2 h3 h4 h5 h6 p pre blockquote ol ul menu li dl dt dd figure figcaption hr a em strong small b i u s cite q dfn abbr ruby rt rp data time code var samp kbd sub sup mark bdi bdo span br wbr ins del img picture table caption colgroup col tbody thead tfoot tr td th label input button select datalist optgroup option textarea output progress meter fieldset legend details summary style '+
    'svg g title desc defs path rect circle ellipse line polyline polygon text tspan textpath lineargradient radialgradient stop pattern clippath mask marker symbol use image filter fegaussianblur feoffset feflood feblend fecolormatrix fecomposite femerge femergenode').split(' '))
  const attrs = new Set(('class style id lang dir title role tabindex alt hidden open width height value min max step rows cols placeholder checked disabled selected multiple readonly type for colspan rowspan span scope datetime start reversed '+
    'xmlns viewbox x y x1 y1 x2 y2 dx dy d points cx cy r rx ry fx fy offset fill fill-opacity fill-rule stroke stroke-width stroke-linecap stroke-linejoin stroke-dasharray stroke-dashoffset stroke-opacity opacity transform transform-origin gradientunits gradienttransform stop-color stop-opacity preserveaspectratio text-anchor font-size font-family font-weight dominant-baseline letter-spacing clip-path clip-rule mask marker-end marker-start marker-mid markerwidth markerheight orient refx refy vector-effect pathlength patternunits patterntransform filter in in2 result stddeviation flood-color flood-opacity mode values color-interpolation-filters').split(' '))
  const key = el => el.dataset.csId || el.dataset.copy || el.id
  const importing = capture===true
  const svg = 'http://www.w3.org/2000/svg'
  const template = document.createElement('template')
  const used = new Set()
  let count = 0
  function copy(source, parent, depth=0) {
    if (depth>70) return
    for (const node of source.childNodes) {
      if (++count>16000) throw Error('Page too complex')
      if (node.nodeType===3) { parent.append(document.createTextNode(node.data)); continue }
      if (node.nodeType!==1) continue
      const name = node.localName.toLowerCase()
      if (!tags.has(name)) {
        if (['form','center','font','html','body','head'].includes(name) || name.includes('-')) copy(node,parent,depth+1)
        continue
      }
      if (name==='input' && ['file','password','hidden','image'].includes(node.type)) continue
      const child = node.namespaceURI===svg ? document.createElementNS(svg,node.localName) : document.createElement(name)
      for (const {name:attr,value} of node.attributes) {
        const lower = attr.toLowerCase()
        if (importing && (['value','checked','selected'].includes(lower) && ['input','option'].includes(name))) continue
        if (name==='input' && node.type==='radio' && lower==='name') child.setAttribute('name',value)
        if (lower==='href' || lower==='src' || lower==='xlink:href') {
          if (value.startsWith('#') && name!=='img') child.setAttribute('href',value)
          else if (['img','image'].includes(name) && /^data:image\/(?:png|jpeg|webp|gif);base64,/i.test(value))
            child.setAttribute(name==='img'?'src':'href',value)
          continue
        }
        if (lower==='data-cs-turn' && name==='img' && /^[0-9a-f]{64}$/.test(value)) child.setAttribute(lower,value)
        if (attrs.has(lower) || /^aria-[a-z-]+$/.test(lower) || /^data-(?:copy|cs-(?:id|toggle|sort|filter))$/.test(lower)) child.setAttribute(attr,value)
      }
      if (name==='button') child.type = 'button'
      if (name==='style') {
        child.textContent = node.textContent.replace(/@import[^;]*(;|$)/gi,'').replace(/<\/style/gi,'')
      } else if (name!=='textarea' || !importing) copy(node,child,depth+1)
      if (child.dataset.csId) {
        if (used.has(child.dataset.csId)) child.removeAttribute('data-cs-id')
        else used.add(child.dataset.csId)
      }
      parent.append(child)
    }
  }
  const fragment = document.createDocumentFragment()
  const content = ()=>[...fragment.childNodes].some(node=>node.nodeType===3 ? node.data.trim() :
    !['title','style','meta','link'].includes(node.localName))
  function addTheme() {
    if (!carbonCSS || !fragment.querySelector('.frisco-carbon')) return
    const style = document.createElement('style')
    style.textContent = carbonCSS
    fragment.prepend(style)
  }
  if (capture) {
    if (typeof html==='string') {
      template.innerHTML = html
      copy(template.content,fragment)
    } else {
      copy(document.head,fragment)
      copy(document.body,fragment)
    }
    if (!content()) return ''
    // Name objects once, on the detached editable copy. Store those names
    // in its source so sorting, reordering and future patches cannot renumber
    // them. Reuse a file reader key only when the element and its text agree.
    if (importing) {
      const targets='h1,h2,h3,h4,h5,h6,p,li,blockquote,pre,table,tr,td,th,figcaption,svg,img,a,button,details,summary,input,select,textarea,label'
      const reserved = new Set([...fragment.querySelectorAll('[id],[data-copy],[data-cs-id]')].map(key))
      const sources = new Map(), counts = new Map()
      if (typeof html==='string') {
        for (const node of document.querySelectorAll('#reader [data-gaze-key]')) {
          if (!sources.has(node.localName)) sources.set(node.localName,[])
          sources.get(node.localName).push(node)
        }
      }
      const caption = el=>el.textContent.trim().replace(/\s+/g,' ')
      for (const el of fragment.querySelectorAll(targets)) {
        if (el.closest('td,th') && el.matches('p,li,pre,blockquote')) continue
        const tag = el.localName, index = counts.get(tag)||0
        counts.set(tag,index+1)
        if (key(el)) continue
        const origin = sources.get(tag)?.[index]
        const inherited = origin && caption(el)===caption(origin) && origin.dataset.gazeKey
        const base = inherited || 'copy:'+tag+':'+(index+1)
        let name=base, n=1
        while (reserved.has(name)) name=base+'-'+(++n)
        el.dataset.csId = name
        reserved.add(name)
      }
    }
    // Bare HTML and local pages that rely on unavailable external styles
    // still need the same legible typography and table spacing as a reader.
    if (importing && !fragment.querySelector('style')) {
      const base = document.createElement('style')
      base.textContent = 'body{margin:clamp(28px,7vw,100px) auto;padding:0 32px;max-width:48rem;overflow-wrap:anywhere;font:16px/1.6 system-ui;color:#282821;background:#fcfbf9}h1,h2,h3{line-height:1.18}table{border-collapse:collapse;text-align:left;width:100%;font-variant-numeric:tabular-nums}td,th{padding:8px 12px;border-bottom:1px solid #aaa7}button,input,select{font:inherit}svg,img{max-width:100%}@media(prefers-color-scheme:dark){body{color:#f1efea;background:#212120}}'
      fragment.prepend(base)
    }
    addTheme()
    const scratch = document.createElement('div')
    scratch.append(fragment)
    return scratch.innerHTML
  }
  // Parsing in an inert template and copying only allowed nodes also prevents
  // malformed SVG/HTML from changing namespaces when serialized and reparsed.
  if (blocks?.length) {
    // Compose in one inert document. Parse each fragment independently so a
    // stray closing tag or a page-wide stylesheet cannot replace a sibling.
    const style=document.createElement('style')
    style.textContent='body{margin:0}.cs-page{display:grid;gap:18px;padding:clamp(10px,2vw,32px)}.cs-row{display:flex;gap:18px;flex-wrap:wrap}.cs-block{flex:1 1 520px;min-width:0;max-width:100%;overflow:auto;isolation:isolate;container-type:inline-size}.cs-inner{display:flow-root}'+(composition.css||'')
    const main=document.createElement('main')
    main.className='cs-page'
    fragment.append(style,main)
    const members=new Map(blocks.map(b=>[b.id,b]))
    for (const ids of composition.rows) {
      const row=document.createElement('div')
      row.className='cs-row'
      main.append(row)
      for (const id of ids) {
        const block=members.get(id)
        const section=document.createElement('section')
        section.className='cs-block'
        section.dataset.member=id
        const body=document.createElement('div')
        body.className='cs-inner'
        section.append(body)
        row.append(section)
        used.clear()
        template.innerHTML=block.html
        copy(template.content,body)
        const idsInBlock=new Set([...body.querySelectorAll('[id]')].map(el=>el.id))
        const scope='[data-member="'+CSS.escape(id)+'"]'
        for (const sheet of body.querySelectorAll('style')) {
          const rules=new CSSStyleSheet()
          rules.replaceSync(sheet.textContent)
          function rewrite(list) {
            for (const rule of list) {
              if (rule.selectorText) rule.selectorText=rule.selectorText.replace(/(^|[\s,>+~])(?:body|html|:root)(?=[\s,>+~.#:]|$)/gi,'$1:scope .cs-inner')
              if (rule.selectorText) rule.selectorText=rule.selectorText.replace(/#([\w-]+)/g,(all,name)=>idsInBlock.has(name)?'#'+CSS.escape(id+'--'+name):all)
              if (rule.cssRules) rewrite(rule.cssRules)
            }
          }
          rewrite(rules.cssRules)
          sheet.textContent='@scope ('+scope+') { '+[...rules.cssRules].map(r=>r.cssText).join('\n')+' }'
        }
        for (const el of body.querySelectorAll('[data-cs-id],[id],[data-copy]')) {
          const local=key(el)
          if (block.hidden.includes(local)) el.style.setProperty('display','none','important')
          el.dataset.csId=id+'::'+local
        }
        for (const el of body.querySelectorAll('[name],[for],[data-cs-toggle],[data-cs-filter]')) {
          for (const attr of ['name','for','data-cs-toggle','data-cs-filter'])
            if (el.hasAttribute(attr)) el.setAttribute(attr,id+'--'+el.getAttribute(attr))
        }
        for (const el of body.querySelectorAll('[id]')) el.id=id+'--'+el.id
        for (const el of body.querySelectorAll('[href^="#"]')) el.setAttribute('href','#'+id+'--'+el.getAttribute('href').slice(1))
      }
    }
  } else {
    template.innerHTML = html
    copy(template.content,fragment)
  }
  if (!content()) throw Error('Empty page')
  addTheme()
  // A generated page can omit IDs on native fields. Derive a local identity
  // from the closest keyed container and order of like controls. In a
  // repeated row, keep its fields with that row even after sorting.
  const reserved = new Set([...fragment.querySelectorAll('[data-cs-id],[data-copy],[id]')].map(key))
  const counts = new Map()
  for (const el of fragment.querySelectorAll('input,select,textarea,details,button,table:has(th[data-cs-sort])')) {
    if (key(el)) continue
    const owner=el.parentElement?.closest('[data-cs-id],[data-copy],[id]')
    const member=el.closest('.cs-block[data-member]')?.dataset.member
    const prefix=member?member+'::':''
    const base=prefix+'field:'+(owner?key(owner).slice(prefix.length):'')+':'+(el.type || el.localName)+':'
    let n=counts.get(base) || 0
    while (reserved.has(base+n)) n++
    el.dataset.csId=base+n
    reserved.add(base+n)
    counts.set(base,n+1)
  }
  const aliases = new Map((motion?.pairs || []).map(({from,to})=>[to,from]))
  const previousKey = el=>aliases.get(key(el)) || key(el)
  // Preserve local input through unrelated changes. An intentional edit
  // to the authored default must win over the previous control's value.
  // The initial state lives only on this isolated renderer's node.
  const initial = Symbol.for('frisco.initial')
  const defaults = el=>JSON.stringify([el.defaultValue,el.defaultChecked,el.open,el.ariaPressed,el.ariaExpanded,
    el.options && [...el.options].filter(o=>o.defaultSelected).map(o=>o.value),
    el.dataset.csToggle && document.getElementById(el.dataset.csToggle)?.hidden])
  // Persist only local controls on authored pages. These records are
  // renderer state, separate from page source, export and model context.
  function snapshot(save=false) {
    const state = new Map(), sorted = new Map()
    for (const th of document.querySelectorAll('th[data-cs-sort][aria-sort]')) {
      const table = th.closest('table')
      if (table && key(table)) sorted.set(key(table),{column:key(th)||th.cellIndex,dir:th.ariaSort})
    }
    for (const el of document.querySelectorAll('input,select,textarea,details,button')) {
      if (!key(el) || ['file','password','hidden'].includes(el.type)) continue
      state.set(key(el),{tag:el.localName,type:el.type,initial:el[initial],value:el.value,checked:el.checked,open:el.open,pressed:el.ariaPressed,
        disabled:el.disabled || el.readOnly, group:el.type==='radio'?el.name:undefined,
        choices:el.options?[...el.options].slice(0,100).filter(o=>!o.disabled).map(o=>o.value):undefined,
        min:el.min,max:el.max,
        selected:el.multiple && el.selectedOptions ? [...el.selectedOptions].map(o=>o.value) : null,
        expanded:el.ariaExpanded,toggle:el.dataset.csToggle,
        focused:!save && el===document.activeElement,from:el.selectionStart,to:el.selectionEnd})
    }
    if (!save) return {state,sorted}
    return {fields:[...state],sort:[...sorted],scroll:[scrollX,scrollY]}
  }
  const {state,sorted}=snapshot()
  if (resume && (!state.size || forceForm)) {
    for (const [id,record] of resume.fields || []) state.set(id,record)
    for (const [id,sort] of resume.sort || []) sorted.set(id,sort)
  }
  globalThis[Symbol.for('frisco.pageState')] = ()=>snapshot(true)
  for (const el of document.head.querySelectorAll('style')) el.remove()
  document.body.replaceChildren(fragment)
  // An exported still is also the fallback when no local angles are available.
  // Keep src intact for edits. Only the fixed renderer can supply alternate views.
  for (const image of document.querySelectorAll('img[data-cs-turn]')) {
    const frames=turns?.[image.dataset.csTurn]
    if (!Array.isArray(frames) || frames.length!==36 || frames[0]!==image.getAttribute('src') ||
        !frames.every(uri=>typeof uri==='string' && /^data:image\/webp;base64,[a-z0-9+/=]+$/i.test(uri))) continue
    let index=0, drag
    image[Symbol.for('frisco.turn')]=true
    image.draggable=false
    image.tabIndex=0
    image.title='Drag to rotate · Arrow keys to turn · Home to reset'
    image.style.cursor='grab'
    image.style.touchAction='pan-y'
    image.setAttribute('role','slider')
    image.setAttribute('aria-label',(image.alt || '3D model')+' rotation')
    image.setAttribute('aria-valuemin','0')
    image.setAttribute('aria-valuemax',String(frames.length-1))
    const turn=i=>{
      index=((i%frames.length)+frames.length)%frames.length
      if (index) image.srcset=frames[index]
      else image.removeAttribute('srcset')
      image.setAttribute('aria-valuenow',String(index))
      image.setAttribute('aria-valuetext',Math.round(index*360/frames.length)+'°')
    }
    turn(0)
    image.addEventListener('pointerdown',e=>{
      if (e.button!==0 || !e.isPrimary) return
      image.setPointerCapture(e.pointerId)
      drag={id:e.pointerId,x:e.clientX,from:index}
      image.style.cursor='grabbing'
    })
    image.addEventListener('pointermove',e=>{
      if (drag?.id!==e.pointerId) return
      turn(drag.from-Math.round((e.clientX-drag.x)*frames.length/Math.max(200,image.clientWidth)))
    })
    image.addEventListener('lostpointercapture',()=>{ drag=null;image.style.cursor='grab' })
    image.addEventListener('keydown',e=>{
      if (e.altKey || e.metaKey || e.ctrlKey) return
      const next={ArrowLeft:index-1,ArrowRight:index+1,ArrowUp:index+1,ArrowDown:index-1,Home:0,End:frames.length-1}[e.key]
      if (typeof next==='number') { e.preventDefault();turn(next) }
    })
  }
  if (hidden?.length) {
    const exclude=new Set(hidden)
    for (const node of document.querySelectorAll('[data-cs-id],[id]'))
      if (exclude.has(key(node))) node.style.setProperty('display','none','important')
  }
  if (title) document.title = title
  for (const el of document.querySelectorAll('input,select,textarea,details,button')) {
    el[initial] = defaults(el)
    const old = state.get(previousKey(el))
    if (old?.tag!==el.localName || old.type!==el.type) continue
    const retain = old.initial==null || old.initial===el[initial]
    if (retain) {
      if (el.localName==='details') el.open=old.open
      if (old.selected) {
        for (const option of el.options) option.selected=old.selected.includes(option.value)
      } else if (el.localName==='select') {
        if ([...el.options].some(o=>o.value===old.value)) el.value=old.value
      } else if (el.localName!=='button' && 'value' in el && !['radio','checkbox'].includes(el.type)) el.value=old.value
      if ('checked' in el) el.checked=old.checked
      if (old.pressed!=null) el.ariaPressed=old.pressed
      if (old.toggle && old.toggle===el.dataset.csToggle && old.expanded!=null) {
        const target=document.getElementById(old.toggle)
        if (target) {
          el.ariaExpanded=old.expanded
          target.hidden=old.expanded!=='true'
        }
      }
    }
    if (old.focused) {
      el.focus({preventScroll:true})
      if (retain && old.from!=null) el.setSelectionRange(old.from,old.to)
    }
  }
  if (trail) {
    const save = document.getElementById('save')
    const label = save?.querySelector('[data-copy="save"]')
    if (save && label) {
      const off = label.textContent
      if (save.ariaPressed==='true') label.textContent='Trail saved'
      save.onclick=()=>{
        save.ariaPressed=String(save.ariaPressed!=='true')
        label.textContent=save.ariaPressed==='true' ? 'Trail saved' : label.dataset.label || off
      }
    }
  }
  for (const link of document.querySelectorAll('a[href^="#"]')) link.onclick=e=>{
    e.preventDefault()
    const id = link.getAttribute('href').slice(1)
    const target = document.getElementById(id)
    if (target) target.scrollIntoView()
    else if (!id || id==='top') scrollTo({top:0,behavior:'instant'})
  }
  for (const button of document.querySelectorAll('button[data-cs-toggle]')) button.addEventListener('click',()=>{
    const el = document.getElementById(button.dataset.csToggle)
    if (el) button.ariaExpanded = String(!(el.hidden = !el.hidden))
  })
  for (const input of document.querySelectorAll('input[data-cs-filter]')) {
    const filter = ()=>{
      const table = document.getElementById(input.dataset.csFilter)
      for (const tr of table?.querySelectorAll('tbody tr') || []) tr.hidden = !tr.textContent.toLowerCase().includes(input.value.toLowerCase())
    }
    input.oninput = filter
    filter()
  }
  for (const th of document.querySelectorAll('th[data-cs-sort]')) {
    th.tabIndex = 0
    th.style.cursor = 'pointer'
    const table = th.closest('table')
    const sort = sign=>{
      if (!table?.tBodies.length) return
      const value = row=>row.cells[th.cellIndex]?.textContent.trim() || ''
      const number = value=>{
        const text=value.replace(/^[€£$]/,'').replace(/%$/,'')
        return /^[-+]?(?:\d+|\d{1,3}(?:,\d{3})+)(?:\.\d+)?$/.test(text) ? Number(text.replaceAll(',','')) : NaN
      }
      // Span and summary rows are boundaries, not records. Reorder only
      // complete runs of data in each section, leaving merged cells intact.
      for (const body of table.tBodies) {
        let rows=[], covered=0
        const flush = before=>{
          rows.sort((a,b)=>sign*(Number.isFinite(a.n) && Number.isFinite(b.n) ? a.n-b.n : a.text.localeCompare(b.text,undefined,{numeric:true})))
          for (const {row} of rows) body.insertBefore(row,before)
          rows=[]
        }
        for (const row of [...body.rows]) {
          for (const cell of row.cells) if (cell.rowSpan!==1) covered = Math.max(covered,cell.rowSpan || Infinity)
          if (covered || row===th.parentElement || row.cells.length!==th.parentElement.cells.length ||
              [...row.cells].some(c=>c.colSpan>1) || /^(?:grand\s+)?(?:total|subtotal)\b/i.test(row.cells[0]?.textContent.trim())) {
            flush(row)
          } else rows.push({row,text:value(row),n:number(value(row))})
          covered = Math.max(0,covered-1)
        }
        flush(null)
      }
      for (const other of table.querySelectorAll('th[aria-sort]')) other.removeAttribute('aria-sort')
      th.ariaSort = sign===1?'ascending':'descending'
    }
    th.onclick = ()=>sort(th.ariaSort==='ascending' ? -1 : 1)
    th.onkeydown = e=>{ if (e.key==='Enter' || e.key===' ') { e.preventDefault(); th.click() } }
    const old = table && sorted.get(previousKey(table))
    if (old && old.column===(previousKey(th)||th.cellIndex)) sort(old.dir==='ascending'?1:-1)
  }
}
