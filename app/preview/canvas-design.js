// A generated page has no project directory. Prepare a candidate against the
// displayed source and wait for the normal Canvas commit before making a preview permanent.
const {LocalDesign}=require('./local-design')
const {serialize}=require('./design-source')
const {canvasCopy}=require('./design-copy')

class CanvasDesign extends LocalDesign {
  get active() { return !!this.source }
  // Keep inspection, validation and presentation in revision order.
  queue=Promise.resolve()
  enqueue(task) {
    const result=this.queue.then(task)
    this.queue=result.catch(()=>{})
    return result
  }
  plans=new Map()
  async request(m) {
    if (m.action==='cancel' || m.action==='tool') this.indicate(m.job)
    if (m.action==='cancel') {
      this.plans.delete(m.job)
      return {}
    }
    const source=this.source
    if (!source || source.presentation!==m.revision) throw Error('The page changed. Try again.')
    if (m.action==='verifyImage') return this.graphic({verify:true,key:m.key,uri:m.uri,turn:m.turn})
    if (m.action==='begin') {
      const plan={source,elements:[],epoch:m.epoch}
      this.plans.set(m.job,plan)
      const context=await this.context(plan,m.keys)
      if (m.feedback && context.targets.length) this.indicate(m.job,plan.elements[context.targets[0].id].key,m.feedback)
      return {context:{...context,history:m.history,framework:'Canvas'}}
    }
    const plan=this.plans.get(m.job)
    if (plan?.source!==source || plan.epoch!==m.epoch) throw Error('The page changed. Try again.')
    const {action,query,changes,title}=m.tool
    if (plan.changed && action!=='patch') throw Error('The page changed. Try again.')
    if (action==='inspect') return {context:await this.inspect(plan,query)}
    this.plans.delete(m.job)
    if (action==='undo' || action==='redo') return {history:action==='undo'?-1:1}
    if (action==='model_image') {
      const {key,uri,alt,turn}=m.tool
      const {html}=await this.graphic({html:source.html,key,uri,alt,turn})
      if (this.source!==source) throw Error('The page changed. Try again.')
      return {html,title:source.title}
    }
    if (action!=='patch') throw Error('Expected a page patch.')
    let html, delta, last, managed=this.managed
    const nextTitle=title ?? source.title
    if (typeof nextTitle!=='string' || !nextTitle.trim() || nextTitle.length>180) throw Error('Invalid page title.')
    const edits=this.collect(plan,changes)
    if (plan.changed) {
      // A sibling finished first. Only reuse the very same Chromium nodes
      // across direct commits, and never overwrite the sibling's target.
      if (title!==undefined && title!==source.title && plan.titleChanged) throw Error('Kept the newer title.')
      for (const {target,declarations} of edits) {
        const current=await this.dom({op:'inspect',key:target.key})
        if (plan.changed.has(target.key) || target.selector!==current.selector || target.text!==current.text ||
            target.media!==current.media || Object.keys(declarations).some(p=>target.styles[p]!==current.styles[p]))
          throw Error('That element changed. I kept the other edit.')
      }
    }
    if (changes.length===1 && changes[0].property==='text') {
      let target=edits[0].target
      if (target.children.length) target=await this.label(target)
      const text=changes[0].value
      if (typeof text!=='string' || !text || text.length>=180) throw Error('Expected a short label.')
      html=canvasCopy(source.html,target,text,title)
      if (!html || html===source.html) throw Error('Expected a unique, changed label.')
      delta={selector:target.selector,old:target.text,text,title:nextTitle}
      last={key:target.key,epoch:m.epoch}
    } else {
      if (title!==undefined) throw Error('Use a page revision to change both style and title.')
      // Reuse an exact managed block across rapid successive edits.
      // A manual edit, reload or undo invalidates its identity.
      const previous=this.managed
      const rules=structuredClone(previous?.rules || {})
      const deltas=await this.styleRules(edits,rules)
      const {css}=serialize(rules)
      const block='<style>'+css+'</style>'
      const end=source.html.search(/(?:<\/body\s*>\s*)?(?:<\/html\s*>\s*)?$/i)
      if (previous && !source.html.slice(0,end).endsWith(previous.block)) throw Error('The page changed. Try again.')
      html=source.html.slice(0,end-(previous?.block.length || 0))+block+source.html.slice(end)
      if (html===source.html) return {error:'That style is already set.'}
      const check=await this.dom({op:'probe',css,deltas})
      if (!check.ok) throw Error('That style has no visible effect on this element.')
      delta={css,previous:previous?.css}
      managed={css,block,rules}
      last={key:edits[0].target.key,epoch:m.epoch,applied:this.applied(edits[0])}
    }
    if (this.source!==source) throw Error('The page changed. Try again.')
    this.pending={source,html,title:nextTitle,delta,last,managed,keys:edits.map(edit=>edit.target.key)}
    return {html,title:nextTitle}
  }
  graphic(data) {
    const code='('+pageGraphic.toString()+')('+JSON.stringify(data)+')'
    return this.wc.executeJavaScriptInIsolatedWorld(1248,[{code}])
  }
  async present(request) {
    const pending=this.pending
    this.managed=null
    this.pending=null
    this.last=null
    const exact=pending && pending.source===this.source && request.html===pending.html &&
      request.title===pending.title && !request.forceForm && !request.blocks?.length &&
      JSON.stringify(request.hidden)===JSON.stringify(this.source.hidden)
    this.source=null
    if (!exact) { this.plans.clear();return false }
    const code='('+applyDirect.toString()+')('+JSON.stringify(pending.delta)+')'
    if (!await this.wc.executeJavaScriptInIsolatedWorld(1248,[{code}])) { this.plans.clear();return false }
    for (const plan of this.plans.values()) {
      plan.changed ??= new Set()
      for (const key of pending.keys) plan.changed.add(key)
      plan.titleChanged ||= pending.source.title!==pending.title
      plan.source=request
    }
    this.managed=pending.managed
    this.last=pending.last
    return true
  }
}

// Only host-validated CSS or literal text. Preserve focus, scroll, element
// handles and control state. Fall back to the sanitizer on any mismatch.
function applyDirect({css,previous,selector,old,text,title}) {
  if (css) {
    const style=previous ? document.body.lastElementChild : document.createElement('style')
    if (previous && (style?.localName!=='style' || style.textContent!==previous)) return false
    style.textContent=css
    if (!previous) document.body.append(style)
  } else {
    const nodes=document.querySelectorAll(selector)
    const el=nodes[0]
    if (nodes.length!==1 || el.children.length || el.textContent.trim()!==old) return false
    el.textContent=text
    document.title=title
  }
  return true
}
// Source stays inert. Resolve a single stable container or graphic, never a
// selector supplied by the model. Preserve all unrelated source byte for byte.
async function pageGraphic({html,key,uri,alt,turn,verify}) {
  if (!/^data:image\/webp;base64,[a-z0-9+/=]+$/i.test(uri) || !key) throw Error('Invalid model image.')
  function locate(root) {
    const matches=[...root.querySelectorAll('[data-cs-id],[data-copy],[id]')].filter(el=>
      [el.dataset.csId,el.dataset.copy,el.id].includes(key))
    if (matches.length!==1) throw Error('Choose a unique image or illustration container.')
    const owner=matches[0]
    const targets=owner.matches('img,svg') ? [owner] : owner.querySelectorAll('img,svg')
    if (targets.length!==1) throw Error('The selected area must contain one image or SVG.')
    return targets[0]
  }
  const live=locate(document)
  if (verify) {
    if (live.localName!=='img' || live.getAttribute('src')!==uri) return {verified:false}
    if (turn && (live.dataset.csTurn!==turn || !live[Symbol.for('frisco.turn')])) return {verified:false}
    await live.decode()
    const box=live.getBoundingClientRect()
    return {verified:live.isConnected && live.naturalWidth>0 && live.naturalHeight>0 &&
      box.width>1 && box.height>1 && live.checkVisibility({opacityProperty:true,visibilityProperty:true})}
  }
  const template=document.createElement('template')
  template.innerHTML=html
  const target=locate(template.content)
  if (target.localName!==live.localName) throw Error('The illustration changed.')
  const image=document.createElement('img')
  image.alt=alt
  image.src=uri
  if (turn && /^[0-9a-f]{64}$/.test(turn)) image.dataset.csTurn=turn
  for (const attr of ['id','data-copy','data-cs-id','class','style','width','height']) {
    if (target.hasAttribute(attr)) image.setAttribute(attr,target.getAttribute(attr))
  }
  image.style.objectFit='contain'
  // Inline SVG commonly gets its proportions from viewBox and tag-specific
  // CSS. An image with a different intrinsic size must fit the same slot.
  // Preserve the ratio, not the current pixel width, so it can still reflow.
  if (!image.style.aspectRatio && live.clientWidth>0 && live.clientHeight>0)
    image.style.aspectRatio=live.clientWidth+' / '+live.clientHeight
  if (target.localName==='svg') {
    if (!image.style.width && !image.hasAttribute('width')) image.style.width='100%'
    if (!image.style.display && getComputedStyle(live).display==='block') image.style.display='block'
  }
  await image.decode()
  // Check the source span by parsing the candidate and comparing its entire
  // tree to precisely one DOM replacement. Ambiguity or unsupported nesting fails closed.
  const index=[...template.content.querySelectorAll('img,svg')].indexOf(target)
  const spans=[...html.matchAll(/<!--[\s\S]*?-->|<(style|script)\b[^>]*>[\s\S]*?<\/\1\s*>|<svg\b[^>]*?(?:\/>|>[\s\S]*?<\/svg\s*>)|<img\b[^>]*>/gi)]
    .filter(m=>/^<(svg|img)\b/i.test(m[0]))
  const span=spans[index]
  if (!span) throw Error('Could not identify the illustration in the page source.')
  const next=html.slice(0,span.index)+image.outerHTML+html.slice(span.index+span[0].length)
  target.replaceWith(image)
  const check=document.createElement('template')
  check.innerHTML=next
  if (!check.content.isEqualNode(template.content) || locate(check.content).getAttribute('src')!==uri)
    throw Error('Could not verify a single image replacement.')
  return {html:next}
}
module.exports={CanvasDesign}
