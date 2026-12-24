// Inspect browser-owned handles and validate the model's structured edits.
// No natural language crosses the editor boundary.
const {properties,validate}=require('./design-actions')
const {ruleName}=require('./design-source')
const designDOM=require('./design-dom')
const moved='The page changed. Point at the element and try again.'
const pick='Point at the element you want to change.'
class LocalDesign {
  constructor(wc) { this.wc=wc }
  feedback=new Set()
  indicate(job,key,motion) {
    if (key) this.feedback.add(job)
    else if (!this.feedback.delete(job)) return
    // Feedback belongs to the live handle only. A missing node or a closed
    // preview must never block an edit or create a saved style.
    this.dom({op:'working',job,key,motion}).catch(()=>{})
  }
  dom(request) {
    if (!this.active) throw Error(moved)
    if (request.op==='inspect') request.properties=properties
    const code='('+designDOM.toString()+')('+JSON.stringify(request)+')'
    return this.wc.executeJavaScriptInIsolatedWorld(1248,[{code}]).then(value=>{
      if (!this.active || !value || value.error) throw Error(value?.error || moved)
      return value
    })
  }
  async label(target) {
    const {key}=await this.dom({op:'label',selector:target.selector})
    if (!key) throw Error('Point at a single text label.')
    const child=await this.dom({op:'inspect',key})
    if (!child.text || child.text!==target.text) throw Error(moved)
    return child
  }
  async targets(plan,keys=[]) {
    const targets=[]
    for (const key of [...new Set([...keys].reverse())].slice(0,4)) {
      try { targets.push(this.describe(plan,await this.dom({op:'inspect',key}))) }
      catch { /* Detached handles cannot authorize an edit. */ }
    }
    return targets
  }
  async previous(plan) {
    if (!this.last || this.last.epoch!==plan.epoch || this.last.path!==plan.path) return null
    const element=(await this.targets(plan,[this.last.key]))[0]
    return element ? {...element,applied:this.last.applied} : null
  }
  applied({target,declarations}) {
    return Object.entries(declarations).map(([property,value])=>({property,from:target.styles[property],to:value}))
  }
  async context(plan,keys) {
    const targets=await this.targets(plan,keys)
    const previous=await this.previous(plan)
    // Give explicit references a chance to override a stray glance. These
    // are ordinary inspected handles, with no implied edit or default target.
    const seen=new Set([...targets,previous].filter(Boolean).map(el=>el.id))
    const nearby=await this.dom({op:'match',selector:'h1, h1 + p'})
    const other=(await this.targets(plan,nearby.keys.slice(0,4).reverse())).filter(el=>!seen.has(el.id))
    // Some buttons and headings own a separately styled text node.
    // Keep gaze on the entire control but expose its label for typography.
    const focus=targets[0]
    if (focus?.children.length && focus.text) {
      const {key}=await this.dom({op:'label',selector:focus.selector})
      const label=key && (await this.targets(plan,[key]))[0]
      if (label && !seen.has(label.id)) other.push({...label,labelOf:focus.id})
    }
    return {targets,previous,other}
  }
  describe(plan,el) {
    const {selector,tag,text,classes,width,height,parent,ancestors,children,html,styles}=el
    let id=plan.elements.findIndex(t=>t.key===el.key)
    if (id<0) id=plan.elements.push(el)-1
    const locations=this.warmInfo?.key===el.key && this.warmInfo.locations.length && this.warmInfo.el.text===el.text ? this.warmInfo.locations : this.locations?.(el) || []
    // Keep all computed values for local undo. The model only needs the
    // visible style and layout, not every default longhand in Chromium.
    const visible=Object.fromEntries(Object.entries(styles).filter(([key,value])=>
      value && (['color','background-color','display','font-size','width','height'].includes(key) ||
        !['none','normal','auto','visible','0px','initial'].includes(value))))
    return {id,selector,tag,text,classes,width,height,parent,ancestors,children,html,styles:visible,locations}
  }
  async inspect(plan,query) {
    // Only plain tag, class, ID and child selectors. Results are handles,
    // not model-supplied selectors suitable for concatenation into source.
    if (typeof query!=='string' || query.length>180 || !/^[a-zA-Z0-9_.# >-]+$/.test(query))
      throw Error('Use a simple element, class or ID to inspect the page.')
    const {keys,count}=await this.dom({op:'match',selector:query})
    const targets=[]
    for (const key of keys.slice(0,6)) targets.push(this.describe(plan,await this.dom({op:'inspect',key})))
    return {count,targets}
  }
  // Both storage backends validate the same live handles and CSS, and
  // scope responsive changes to the breakpoint where they were requested.
  async styleRules(edits,rules) {
    const deltas=[]
    for (const {target,declarations} of edits) {
      const current=await this.dom({op:'inspect',key:target.key})
      if (target.selector!==current.selector || target.text!==current.text) throw Error(moved)
      const values=validate(declarations)
      const support=await this.dom({op:'supports',selector:target.selector,declarations:values})
      if (!support.ok) throw Error('Chromium did not accept that style.')
      if (support.maskedFont) throw Error('The label has its own text style. Specify the label to resize.')
      const properties=Object.keys(values)
      const before=Object.fromEntries(properties.map(key=>[key,current.styles[key]]))
      const {selector}=target
      if (target.media!==current.media) throw Error(moved)
      if (properties.some(p=>current.unsupportedMediaProperties?.includes(p))) throw Error('This style depends on a breakpoint I cannot preserve safely.')
      const scopes={}
      for (const property of properties) {
        if (current.mediaProperties?.includes(property)) scopes[property]=current.media
        const key=ruleName(selector,scopes[property])
        if (!Object.hasOwn(rules,key)) rules[key]={}
        // Reinsert longhands after earlier shorthands to preserve CSS order.
        delete rules[key][property]
        rules[key][property]=values[property]
      }
      deltas.push({selector,values,before,scopes})
    }
    return deltas
  }
  collect(plan,changes) {
    if (!Array.isArray(changes) || !changes.length || changes.length>24) throw Error(pick)
    const edits=new Map()
    for (const {id,property,value} of changes) {
      const target=plan.elements[id]
      if (!Number.isInteger(id) || !target || typeof property!=='string') throw Error(pick)
      if (this.stale?.(plan,target.selector,property)) throw Error('Kept the more recent change.')
      if (!edits.has(id)) edits.set(id,{target,declarations:Object.create(null)})
      edits.get(id).declarations[property]=value
    }
    return [...edits.values()]
  }
}

module.exports={LocalDesign}
