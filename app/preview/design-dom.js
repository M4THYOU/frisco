// Runs synchronously in the same Chromium isolated world as targets.js.
// This function is serialized. Keep all helpers inside the function.
module.exports = function designDOM(request) {
  const state = globalThis.geometry ??= {ids:new WeakMap(),keys:new Map(),next:1}
  function remember(el) {
    const handles = state.handles ??= new Map()
    const prefix = state.prefix ??= crypto.getRandomValues(new Uint32Array(4)).join('-')
    if (!state.ids.has(el)) state.ids.set(el,state.next++)
    const key = prefix + '-' + state.ids.get(el)
    handles.delete(key)
    if (handles.size >= 512) handles.delete(handles.keys().next().value)
    handles.set(key,new WeakRef(el))
    return key
  }
  const privateFields = 'input,textarea,select,option,[contenteditable],[role=textbox]'
  const safe = name => /^[a-zA-Z_][a-zA-Z0-9_-]{0,63}$/.test(name)
  const stable = name => safe(name) && !/^(?:css-|jsx-|sc-|radix-|__[a-z]+_)|__[A-Za-z0-9_-]{5,}$|[a-f0-9]{8,}$/.test(name)
  const classes = el => [...el.classList].filter(stable).slice(0,12)
  const describe = el => el ? el.localName + classes(el).map(name => '.'+name).join('') : ''
  function selectorFor(target) {
    // Prefer a named container over utility classes likely to change with
    // the design. Use structural indexes only for actual repeated siblings.
    const tag = target.localName
    if (!safe(tag)) return ''
    const unique = selector => {
      const nodes = document.querySelectorAll(selector)
      return nodes.length === 1 && nodes[0] === target
    }
    if (stable(target.id) && unique('#'+target.id)) return '#'+target.id
    const name = el => classes(el).find(c => !/^(?:flex|block|grid|inline|hidden|relative|absolute|fixed|sticky|container|group|dark)$|^(?:text|font|leading|tracking|line|border|bg|p[trblxy]?|m[trblxy]?|space|gap|max|min|h|w|items|justify|rounded|shadow|flex|grid|overflow|z|opacity|transition|duration|animate)-/.test(c))
    function named(el) {
      const role = name(el)
      return role ? el.localName+'.'+role : el.localName
    }
    const leaf = named(target)
    let fallback = ''
    for (let p=target.parentElement; p && p!==document.body; p=p.parentElement) {
      if (!safe(p.localName)) return ''
      const scope = stable(p.id) ? '#'+p.id : named(p)
      const selector = scope+' '+leaf
      if (scope !== p.localName && unique(selector)) return selector
      if (!fallback && /^(main|nav|header|footer|article|section|aside)$/.test(scope) && unique(selector)) fallback = selector
    }
    if (fallback) return fallback
    if (leaf !== tag && unique(leaf)) return leaf
    let path = ''
    for (let el=target; el && el!==document.documentElement; el=el.parentElement) {
      if (!safe(el.localName)) return ''
      const part = stable(el.id) ? '#'+el.id : named(el)
      const scope = part!==el.localName || /^(body|main|nav|header|footer|section|article|aside)$/.test(part)
      if (path && scope && unique(part+' > '+path)) return part+' > '+path
      const siblings = [...el.parentElement.children].filter(child => child.localName===el.localName)
      const index = siblings.length>1 ? ':nth-of-type('+(siblings.indexOf(el)+1)+')' : ''
      path = part+index+(path ? ' > '+path : '')
      if (path.length > 480) return ''
    }
    return path && unique(path) ? path : ''
  }
  const properties = ('display position box-sizing width height min-width max-width min-height max-height '+
    'font-family font-size font-weight font-style line-height letter-spacing text-align text-transform '+
    'color background-color opacity border-radius border-width border-color border-style box-shadow '+
    'margin margin-top margin-right margin-bottom margin-left padding padding-top padding-right padding-bottom padding-left '+
    'gap row-gap column-gap align-items justify-content flex-direction flex-wrap grid-template-columns object-fit').split(' ')
  function styles(el,props) {
    const style = getComputedStyle(el)
    return Object.fromEntries(props.map(p => [p,style.getPropertyValue(p).slice(0,240)]))
  }
  function measure(el,props) {
    const result = {styles:styles(el,props)}
    // Ask the host to resample during a transition. Chromium may report
    // incorrect length values for CSS transition keyframes.
    if (el.getAnimations().some(a => a instanceof CSSTransition && a.playState==='running'))
      result.transitioning = true
    return result
  }
  // Cache compact breakpoint hints by stylesheet identity. Vite and Next
  // replace the sheet or its owning node on hot reload. Exclude the preview.
  function responsive(el) {
    const sheets = [...document.styleSheets,...document.adoptedStyleSheets]
      .filter(s=>s!==state.preview && !s.disabled).slice(0,80)
    let cache = state.media
    if (!cache || cache.sheets.length!==sheets.length || sheets.some((s,i)=>cache.sheets[i]!==s)) {
      cache = state.media = {sheets,rules:[],targets:new WeakMap()}
      let budget = 12000
      function visit(rules,depth=0,selector='',point=null) {
        if (depth>8) return
        let managed = false
        for (const rule of rules) {
          if (--budget<0 || cache.rules.length>=1800) break
          // The managed block starts here. Its own queries must never
          // become evidence of a breakpoint in the original source.
          // Tailwind may append the site's responsive utilities after our block.
          if (rule.style?.getPropertyValue('--frisco-revision')) managed=true
          if (rule.style?.getPropertyValue('--frisco-end')) managed=false
          if (managed) continue
          if (rule instanceof CSSMediaRule) {
            const query = rule.conditionText
            const m = query.match(/^\((min-width:|max-width:|width\s*[<>]=?)\s*(\d{1,5}(?:\.\d{1,4})?)(px|rem|em)\)$/)
            if (m && !point) {
              const op = m[1]==='min-width:' ? '>=' : m[1]==='max-width:' ? '<=' : m[1].replace('width','').trim()
              visit(rule.cssRules,depth+1,selector,{size:Number(m[2]),unit:m[3],op})
            } else if (point || /\bwidth\b/.test(query)) {
              // Compound conditions must not silently turn into global overrides.
              visit(rule.cssRules,depth+1,selector,{unsupported:true})
            }
            continue
          }
          const scope = rule.selectorText || selector
          if (point && scope && scope.length<240 && rule.style) {
            const props = new Set()
            for (const prop of rule.style) {
              if (/^(font-size|line-height|letter-spacing|(?:min-|max-)?(?:height|width))$/.test(prop)) props.add(prop)
              if (/^(?:row-|column-)?gap$/.test(prop)) props.add('gap').add(prop)
              const box = prop.match(/^(padding|margin)(?:-(.+))?$/)
              if (box) {
                props.add(box[1]).add(prop)
                // A physical edit can also override logical Tailwind spacing.
                if (!box[2] || /^(inline|block)/.test(box[2]))
                  for (const side of ['top','bottom','left','right']) props.add(box[1]+'-'+side)
              }
            }
            if (props.size) cache.rules.push({...point,scope,props})
          }
          // Includes nested Tailwind utilities inside @layer and @media.
          if (rule.cssRules?.length) visit(rule.cssRules,depth+1,scope,point)
        }
      }
      for (const sheet of sheets) {
        try { visit(sheet.cssRules) } catch { /* Cross-origin stylesheet. */ }
      }
    }
    const signature = [innerWidth,el.id,el.getAttribute('class')].join('|')
    const last = cache.targets.get(el)
    if (last?.signature===signature) return last.result
    const props = new Set(), unsupported = new Set()
    let unit, mixed=false, lo=0, hi=Infinity, lower='<=', upper='<='
    for (const rule of cache.rules) {
      if (!el.matches(rule.scope)) continue
      for (const prop of rule.props) (rule.unsupported ? unsupported : props).add(prop)
      if (rule.unsupported) continue
      if (unit && unit!==rule.unit) { mixed=true; continue }
      unit=rule.unit
      // Keep the exact boundary, including fractional CSS pixel widths.
      // E.g. (max-width: 720px) is complemented by (width > 720px).
      const {op,size}=rule
      const matches=matchMedia('(width '+op+' '+size+unit+')').matches
      const inclusive=op.endsWith('=')===matches
      if (op.startsWith('>')===matches) {
        if (size>lo || (size===lo && !inclusive)) { lo=size; lower=inclusive ? '<=' : '<' }
      } else if (size<hi || (size===hi && !inclusive)) { hi=size; upper=inclusive ? '<=' : '<' }
    }
    const result = {}
    if (mixed) for (const prop of props) unsupported.add(prop)
    else if (lo || isFinite(hi)) {
      const min=lo ? lo+unit+' '+lower+' ' : ''
      result.media = isFinite(hi) ? '('+min+'width '+upper+' '+hi+unit+')' :
        '(width '+(lower==='<' ? '>' : '>=')+' '+lo+unit+')'
      result.mediaProperties = [...props]
    }
    if (unsupported.size) result.unsupportedMediaProperties = [...unsupported]
    cache.targets.set(el,{signature,result})
    return result
  }
  // A label can have its own font size. Probe inheritance synchronously,
  // even when a temporary preview already sets the requested size.
  function maskedFont(selector) {
    const el = document.querySelector(selector)
    if (!el?.matches('button,[role=button],h1,h2,h3,h4,h5,h6') || selectorFor(el)!==selector ||
        [...el.childNodes].some(n=>n.nodeType===3 && n.textContent.trim())) return false
    const labels = [...el.children].filter(n=>n.innerText?.trim() && n.getClientRects().length)
    if (!labels.length || labels.length>24) return false
    const font = node=>getComputedStyle(node).fontSize
    const before = labels.map(font)
    const base = font(el)
    const original = [...document.adoptedStyleSheets]
    const sheet = new CSSStyleSheet()
    sheet.insertRule(selector+' {font-size: '+(parseFloat(base)+3)+'px !important}')
    try {
      document.adoptedStyleSheets = [...original,sheet]
      return font(el)!==base && labels.every((node,i)=>font(node)===before[i] && !node.getAnimations().length)
    } finally { document.adoptedStyleSheets = original }
  }
  function clearCopy() {
    if (!state.copyPreview) return
    document.adoptedStyleSheets = document.adoptedStyleSheets.filter(s=>s!==state.copyPreview.sheet)
    state.copyPreview = null
  }
  function copyLabel() {
    const {selector,oldText,newText} = request
    const nodes = document.querySelectorAll(selector)
    const el = nodes.length===1 ? nodes[0] : null
    const leaf = el?.matches('h1,h2,h3,h4,h5,h6,p,a,span,button,label,summary,li,dt,dd,div,strong,em,small,b,i,figcaption,blockquote,th,td') &&
      !el.isContentEditable && !el.closest(privateFields) && el.childNodes.length===1 &&
      el.firstChild.nodeType===Node.TEXT_NODE ? el.firstChild : null
    if (request.op==='copyCheck') {
      // A framework may briefly unmount the label before rendering the
      // replacement. Only the real text node can confirm the saved edit.
      const ready = !!leaf && leaf.data.trim()===newText
      const pending = state.copyPreview
      if (pending?.selector===selector && (ready || pending.el!==el)) clearCopy()
      return {ready}
    }
    if (!leaf || !oldText || leaf.data.trim()!==oldText || selectorFor(el)!==selector ||
        typeof newText!=='string' || !newText || newText.length>=180 || newText.trim()!==newText ||
        /[\x00-\x1f\x7f\u2028\u2029]|  /.test(newText))
      return {error:'Choose a single unchanged text label.'}
    clearCopy()
    const text = leaf.data.replace(oldText,()=>newText)
    if (request.static===true) {
      // Static sites have no HMR. The caller already verified the write.
      leaf.data = text
      return {ok:true}
    }
    // Keep React's text node intact until HMR updates it. Never interpolate
    // untrusted text into CSS syntax, even quotes or literal backslashes.
    const style = getComputedStyle(el)
    if (['::before','::after'].some(p=>!['none','normal'].includes(getComputedStyle(el,p).content)) ||
        style.transitionDuration!=='0s') return {ok:true,preview:false}
    const sheet = new CSSStyleSheet()
    sheet.insertRule(selector+' {font-size:0!important;letter-spacing:0!important;word-spacing:0!important;line-height:0!important}')
    const pseudo = sheet.cssRules[sheet.insertRule(selector+'::before {}')].style
    const escaped = Array.from(text,c=>'\\'+c.codePointAt(0).toString(16)+' ').join('')
    pseudo.setProperty('content','"'+escaped+'"','important')
    for (const prop of ['font-size','letter-spacing','word-spacing','line-height'])
      pseudo.setProperty(prop,style.getPropertyValue(prop),'important')
    document.adoptedStyleSheets = [...document.adoptedStyleSheets,sheet]
    state.copyPreview = {selector,el,sheet}
    return {ok:true,preview:true}
  }
  function inspect(el) {
    if (!el?.isConnected || el.ownerDocument!==document) return {error:'The original element is no longer available.'}
    const selector = selectorFor(el)
    if (!selector) return {error:'Cannot uniquely identify this element.'}
    const field = el.isContentEditable || el.closest(privateFields) || el.querySelector(privateFields)
    const text = field || el.matches('script,style,noscript,template') ? '' : (el.innerText || '').trim().slice(0,180)
    const tag = el.localName
    const names = field ? [] : classes(el)
    const label = text.replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('>','&gt;')
    const html = '<'+tag+(names.length ? ' class="'+names.join(' ')+'"' : '')+'>'+label+'</'+tag+'>'
    const {width,height} = el.getBoundingClientRect()
    const radius=getComputedStyle(el).borderTopLeftRadius
    const parentColor=el.parentElement ? getComputedStyle(el.parentElement).color : ''
    const ancestors=[]
    for (let node=el.parentElement;node && ancestors.length<4;node=node.parentElement)
      ancestors.push(describe(node))
    return {...responsive(el),ancestors,parentColor,radius:radius.endsWith('%') ? Math.min(width,height)*parseFloat(radius)/100 : parseFloat(radius),key:remember(el),selector,tag,text,classes:names,html,width,height,scrollX,scrollY,
      parent:describe(el.parentElement),children:Array.from(el.children).slice(0,10).map(describe),styles:styles(el,request.properties ? [...new Set([...properties,...request.properties])] : properties)}
  }
  try {
    if (request.op==='working') {
      const active=state.working ??= new Map()
      const {job,key}=request
      active.get(job)?.cancel()
      active.delete(job)
      const el=key && state.handles?.get(key)?.deref()
      if (el?.isConnected && !el.matches(':focus-visible')) {
        const still=request.motion==='off' || (request.motion!=='full' && matchMedia('(prefers-reduced-motion: reduce)').matches)
        const start={outline:'2px solid rgba(218,101,28,.94)',outlineOffset:'3px'}
        const pulse=el.animate(still ? [start,start] : [
          start,
          {outline:'2px solid rgba(218,101,28,.32)',outlineOffset:'6px'}
        ],{duration:600,easing:'ease-in-out',direction:'alternate',iterations:40})
        active.set(job,pulse)
        pulse.onfinish=()=>{ if (active.get(job)===pulse) active.delete(job) }
      }
      return {ok:true}
    }
    if (request.op==='copyClear') {
      clearCopy()
      return {ok:true}
    }
    if (request.op==='copy' || request.op==='copyCheck') return copyLabel()
    if (request.op==='editing') {
      let el=document.activeElement
      while (el?.shadowRoot?.activeElement) el=el.shadowRoot.activeElement
      return {editing:!!(document.designMode==='on' || el?.isContentEditable || el?.matches(privateFields+',iframe'))}
    }
    if (request.op==='scroll') {
      if (Number.isFinite(request.x) || Number.isFinite(request.y)) {
        scrollTo({left:request.x ?? scrollX,top:request.y ?? scrollY,behavior:'instant'})
      }
      return {x:scrollX,y:scrollY}
    }
    if (request.op==='supports') {
      const entries = Object.entries(request.declarations)
      const ok = entries.length>0 && entries.every(([prop,value]) => typeof value==='string' && CSS.supports(prop,value))
      if (ok && request.selector && request.declarations['font-size'] && maskedFont(request.selector)) return {ok,maskedFont:true}
      return {ok}
    }
    if (request.op==='probe') {
      // A generated page has no dev server. Check the candidate before
      // publishing, restoring the old sheet before Chromium can paint.
      const sheet=new CSSStyleSheet()
      sheet.replaceSync(request.css)
      const original=[...document.adoptedStyleSheets]
      try {
        document.adoptedStyleSheets=[...original,sheet]
        return {ok:request.deltas.every(({selector,before})=>{
          const el=document.querySelector(selector)
          if (!el) return false
          const shown=measure(el,Object.keys(before))
          return shown.transitioning || Object.keys(before).some(key=>before[key]!==shown.styles[key])
        })}
      } finally { document.adoptedStyleSheets=original }
    }
    if (request.op==='static') {
      state.media = null
      let tag = document.querySelector('style[data-frisco-design]')
      if (!request.css) tag?.remove()
      else {
        if (!tag) {
          tag = document.createElement('style')
          tag.setAttribute('data-frisco-design','')
          document.head.append(tag)
        }
        tag.textContent = request.css
      }
      return {ok:true}
    }
    if (request.op==='preview') {
      const sheets = document.adoptedStyleSheets.filter(s => s!==state.preview)
      if (request.css) {
        const sheet = new CSSStyleSheet()
        sheet.replaceSync(request.css)
        sheets.push(sheet)
        state.preview = sheet
      } else state.preview = null
      document.adoptedStyleSheets = sheets
      return {ok:true}
    }
    if (request.op==='inspect' && request.key) return inspect(state.handles?.get(request.key)?.deref())
    const nodes = document.querySelectorAll(request.selector)
    if (request.op==='match') return {count:nodes.length,keys:Array.prototype.slice.call(nodes,0,40).map(remember)}
    if (nodes.length!==1) return {error:'Expected exactly one matching element.'}
    if (request.op==='label') {
      const el=nodes[0]
      if (!el.matches('button,[role=button],a,h1,h2,h3,h4,h5,h6,label') ||
          el.isContentEditable || el.querySelector(privateFields)) return {}
      const text=el.innerText.trim()
      const labels=Array.from(el.querySelectorAll('span,strong,b,em,small')).filter(child=>
        !child.children.length && child.getClientRects().length && child.innerText.trim()===text)
      return text && labels.length===1 ? {key:remember(labels[0])} : {}
    }
    if (request.op==='inspect') return inspect(nodes[0])
    if (request.op==='current') return measure(nodes[0],request.properties)
    if (request.op==='check') {
      // Measure the saved styles without the temporary override. Restore it
      // before Chromium has a chance to paint a frame.
      const original = [...document.adoptedStyleSheets]
      const preview = original.includes(state.preview)
      if (preview) document.adoptedStyleSheets = original.filter(s => s!==state.preview)
      try {
        const root=getComputedStyle(document.documentElement)
        if (request.token!==undefined && (root.getPropertyValue('--frisco-revision')).trim()!==request.token)
          return {ready:false,styles:{}}
        return {ready:true,...measure(nodes[0],request.properties)}
      } finally {
        if (preview) document.adoptedStyleSheets = original
      }
    }
    return {error:'Unknown design operation.'}
  } catch {
    return {error:'Cannot inspect this page or selector.'}
  }
}
