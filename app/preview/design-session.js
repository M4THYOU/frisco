// The native workspace is the only command channel. Never install a page
// bridge. Target handles live in Chromium's isolated world for one document.
const {setTimeout:delay} = require('node:timers/promises')
const {DesignSource,rulesCSS,serialize,ruleName} = require('./design-source')
const {validate} = require('./design-actions')
const {LocalDesign} = require('./local-design')
const {planCopy} = require('./design-copy')
const indexLocations = require('./design-locations')
const family = key => /^(margin|padding|border|flex|overflow|text-decoration)(?:-|$)/.exec(key)?.[1] ||
  (key.endsWith('-gap') ? 'gap' : key)

const moved = 'The page changed. Point at the element and try again.'
const pick = 'Point at the element you want to change.'
const entry = (rules,selector) => Object.hasOwn(rules,selector) ? rules[selector] : {}
const message = e => e.code ? 'Cannot read or save the project stylesheet. Check permissions.' : e.message

// Reassigning a key in JS keeps its old position. CSS declaration order
// matters, especially for a shorthand followed by a longhand and vice versa.
function merge(existing, changes) {
  const result={...existing}
  for (const key of Object.keys(changes)) delete result[key]
  return Object.assign(result,changes)
}

class DesignSession extends LocalDesign {
  constructor(project, historyDir, wc, send, epoch) {
    super(wc)
    this.project=project
    this.send=send
    this.epoch=epoch
    this.source=new DesignSource(project,historyDir)
    this.locations=()=>[]
    this.reindex()
    this.versions=this.source.versions.slice()
    this.cursor=this.source.cursor
    this.revision=0
    this.sequence=0
    this.queue=Promise.resolve()
    this.plans=new Map()
    this.cancelled=new Set()
    this.pending=[]
    this.latest=new Map()
    this.overlay={}
    this.last=null
  }
  reindex() {
    this.warmKey=this.warmInfo=null
    const work=indexLocations(this.project.root)
    this.indexing=work
    work.then(lookup=>{ if (this.indexing===work) this.locations=lookup }).catch(()=>{})
  }
  get status() { return {undo:this.cursor>0,redo:this.cursor+1<this.versions.length} }
  get active() {
    if (this.closed) return false
    const url=this.wc.getURL()
    return url.startsWith(this.project.url) && (!this.source.html || ['/','/index.html'].includes(new URL(url).pathname))
  }
  get rules() { return this.versions[this.cursor].rules }
  // Warm the same element we just hit. Do not send screen coordinates or
  // reevaluate the user's gaze when a delayed transcription arrives.
  warm(key) {
    if (!key || key===this.warmKey || !this.active) return
    this.warmKey=key
    this.dom({op:'inspect',key}).then(el=>{
      if (this.warmKey===key) this.warmInfo={key,el,locations:this.locations(el)}
    }).catch(()=>{})
  }
  enqueue(task) {
    this.queue=this.queue.then(task).catch(e=>this.fail(e))
  }
  respond(m,data) {
    if (!this.closed) this.send({design:m.ticket,job:m.job,...data,status:this.status})
  }
  receive(m) {
    if (m.action==='cancel' || m.action==='tool') this.indicate(m.job)
    if (m.action==='cancel') this.cancelled.add(m.job)
    if (!this.closed) m.path=this.wc.getURL()
    this.enqueue(async()=>{
      if (this.closed) return
      try {
        if (m.action==='cancel') {
          this.plans.delete(m.job)
          this.cancelled.delete(m.job)
          const at=this.pending.findIndex(item=>!item.saved && item.m.job===m.job)
          if (at!==-1) await this.rollback(at,Error('Stopped before saving.'))
          return
        }
        if (!this.active || m.epoch!==this.epoch() || m.path!==this.wc.getURL()) throw Error(moved)
        if (this.cancelled.has(m.job)) throw Error('Stopped.')
        if (m.action==='history') {
          m.order=++this.sequence
          return await this.history(m,m.direction)
        }
        if (m.action==='begin') await this.begin(m)
        else await this.tool(m)
      } catch(e) {
        this.plans.delete(m.job)
        if (m.ticket) this.respond(m,{error:message(e)})
      }
    })
  }
  async paint() {
    await this.dom({op:'preview',css:rulesCSS(this.overlay)})
  }
  async begin(m) {
    m.order=++this.sequence
    const plan={order:m.order,elements:[],rules:[],epoch:m.epoch,path:this.wc.getURL(),revision:this.revision}
    this.plans.set(m.job,plan)
    const context=await this.context(plan,m.keys)
    if (m.feedback && context.targets.length && !this.cancelled.has(m.job)) this.indicate(m.job,plan.elements[context.targets[0].id].key,m.feedback)
    this.respond(m,{context:{...context,stylesheet:this.source.name,framework:this.project.framework,
      history:this.status}})
  }
  async tool(m) {
    const plan=this.plans.get(m.job)
    if (!plan || plan.epoch!==m.epoch || plan.path!==this.wc.getURL()) throw Error(moved)
    m.order=plan.order
    const {action,query,index,changes}=m.tool
    if (action==='search') {
      await this.indexing
      const matches=[...this.source.search(query),...(this.locations.search?.(query) || [])]
      const rules=matches.map(rule=>({selector:rule.selector,file:rule.file || this.source.name,
        line:rule.line,index:plan.rules.push(rule)-1}))
      return this.respond(m,{context:{rules}})
    }
    if (action==='read') {
      if (!Number.isInteger(index) || !plan.rules[index]) throw Error('Unknown source result.')
      return this.respond(m,{context:plan.rules[index]})
    }
    if (action==='inspect') return this.respond(m,{context:await this.inspect(plan,query)})
    this.plans.delete(m.job)
    if (action==='undo' || action==='redo') {
      if (plan.revision!==this.revision) throw Error('The edit history changed. Try again.')
      return this.history(m,action==='undo'?-1:1)
    }
    if (action!=='patch') throw Error(pick)
    if (changes?.length===1 && changes[0]?.property==='text') {
      const {id,value}=changes[0]
      if (!Number.isInteger(id) || !plan.elements[id]) throw Error(pick)
      const target=plan.elements[id]
      if (this.stale(plan,target.selector,'text')) throw Error('Kept the more recent change.')
      return this.changeText(m,target,value)
    }
    const edits=this.collect(plan,changes)
    await this.edit(m,edits,{summary:m.tool.reply || 'Updated the design.'})
  }
  stale(plan,selector,property) {
    // Commands are ordered by submission, not network completion. Two
    // requests can both have started from the same on-disk revision.
    return (this.latest.get(selector+'|'+family(property))||0)>plan.order
  }
  async changeText(m,target,newText,next=null) {
    this.source.assertCurrent()
    if (target.children.length && next===null) target=await this.label(target)
    const {selector,text:oldText}=target
    const current=await this.dom({op:'inspect',selector})
    if (current.key!==target.key || current.text!==oldText || current.selector!==selector) throw Error(moved)
    // Bring pending styles to disk before planning a literal edit. HTML can
    // contain both the style block and the text, so the order matters.
    if (this.pending.some(item=>!item.saved)) {
      clearTimeout(this.flushTimer)
      try { await this.flush(this.revision) }
      catch (e) { await this.fail(e); throw e }
    }
    await this.indexing
    const path=new URL(m.path).pathname
    const plan=planCopy(this.project,this.locations(current),current,newText,path)
    const copy={selector,oldText,newText}
    const versions=next===null ? [...this.versions.slice(0,this.cursor+1),{rules:this.rules,copy,path}].slice(-33) : this.versions.slice()
    const cursor=next===null ? versions.length-1 : next
    const summary=next===null ? 'Changed the text.' : (next<this.cursor ? 'Undone.' : 'Redone.')
    const shown=await this.dom({op:'copy',...copy})
    try {
      if (this.cancelled.has(m.job) || m.epoch!==this.epoch() || m.path!==this.wc.getURL()) throw Error(moved)
      if (shown.preview) this.send({designPreview:m.job,status:this.status})
      const {token}=this.source.commitCopy(versions,cursor,plan)
      this.versions=versions
      this.cursor=cursor
      this.last=null
      this.revision++
      this.latest.set(selector+'|text',m.order)
      this.pending.push({m,summary,copy,saved:true,sourceName:plan.name})
      this.send({designCommitted:m.job})
      this.reindex()
      if (this.project.framework==='static') await this.dom({op:'copy',static:true,...copy})
      this.startVerification(this.revision,token)
    } catch(e) {
      await this.dom({op:'copyClear'}).catch(()=>{})
      if (this.pending.some(item=>item.m===m)) return this.fail(e)
      throw e
    }
  }
  async edit(m,edits,action) {
    this.source.assertCurrent()
    const rules=structuredClone(this.rules)
    const deltas=await this.styleRules(edits,rules)
    if (m.epoch!==this.epoch() || m.path!==this.wc.getURL()) throw Error(moved)
    if (serialize(rules).token===serialize(this.rules).token) throw Error('That style is already set.')
    if (this.cancelled.has(m.job)) throw Error('Stopped.')
    const snapshot=this.snapshot()
    this.versions=[...this.versions.slice(0,this.cursor+1),{rules,deltas,path:new URL(m.path).pathname}].slice(-33)
    this.cursor=this.versions.length-1
    if (!this.last || this.last.order<m.order) this.last={applied:this.applied(edits[0]),key:edits[0].target.key,epoch:m.epoch,path:m.path,order:m.order}
    await this.stage(m,snapshot,deltas,action.summary)
  }
  async history(m,direction) {
    this.source.assertCurrent()
    const next=this.cursor+direction
    if (!this.versions[next]) throw Error(direction<0?'Nothing to undo.':'Nothing to redo.')
    const {deltas,path,copy}=this.versions[Math.max(next,this.cursor)]
    if ((!deltas && !copy) || path!==new URL(m.path).pathname) throw Error('Return to the page where you made this change.')
    if (copy) {
      const current=await this.dom({op:'inspect',selector:copy.selector})
      if (current.text!==(direction<0 ? copy.newText : copy.oldText)) throw Error(moved)
      return this.changeText(m,current,direction<0 ? copy.oldText : copy.newText,next)
    }
    const snapshot=this.snapshot()
    this.cursor=next
    this.last=null
    m.replay=true
    await this.stage(m,snapshot,deltas,direction<0?'Undone.':'Redone.',direction<0)
  }
  previewRules(deltas,undo,overlay={}) {
    for (const {selector,values,before,scopes} of deltas) {
      for (const [key,value] of Object.entries(undo?before:values)) {
        // Restore simple computed styles immediately. Keep an empty check
        // for complex styles until the server supplies the actual rule.
        const name=ruleName(selector,scopes?.[key])
        let fresh={}
        try { fresh=validate({[key]:value}) } catch {}
        const base={...entry(overlay,name)}
        delete base[key]
        overlay[name]=merge(base,fresh)
      }
    }
    return overlay
  }
  snapshot() {
    return {versions:this.versions,cursor:this.cursor,last:this.last,overlay:{...this.overlay},latest:new Map(this.latest)}
  }
  scheduleFlush() {
    clearTimeout(this.flushTimer)
    if (!this.pending.length) return
    const rev=this.revision
    if (this.pending.every(item=>item.saved)) return this.startVerification(rev,serialize(this.rules).token)
    this.flushTimer=setTimeout(()=>this.enqueue(()=>this.flush(rev)),this.pending.filter(item=>!item.saved).length>=6?0:100)
  }
  async rollback(at,error) {
    // Roll back only unsaved changes derived from this preview. A no-op or
    // stopped last command must never discard earlier compatible work.
    const affected=this.pending.splice(at)
    Object.assign(this,affected[0].snapshot)
    this.revision++
    if (this.active) await this.paint().catch(()=>{})
    for (const item of affected) this.respond(item.m,{error:item===affected[0]?message(error):'The preceding preview was canceled. Repeat the change.'})
    this.scheduleFlush()
  }
  async stage(m,snapshot,deltas,summary,undo=false) {
    this.revision++
    for (const {selector,values} of deltas)
      for (const key of Object.keys(values)) this.latest.set(selector+'|'+family(key),m.order)
    this.previewRules(deltas,undo,this.overlay)
    this.pending.push({m,summary,snapshot})
    try {
      await this.paint()
      if (!undo && !m.replay) {
        for (const {selector,before,values} of deltas) {
          const properties=Object.keys(values)
          const shown=await this.dom({op:'current',selector,properties})
          if (!shown.transitioning && properties.every(p=>before[p]===shown.styles[p]))
            throw Error('That style has no visible effect on this element.')
        }
      }
      this.send({designPreview:m.job,status:this.status})
    } catch(e) { return this.rollback(this.pending.length-1,e) }
    this.scheduleFlush()
  }
  async flush(rev) {
    if (this.closed || rev!==this.revision || !this.pending.length) return
    if (!this.active || this.pending.some(({m})=>m.epoch!==this.epoch() || m.path!==this.wc.getURL())) throw Error(moved)
    if (this.pending.some(({m,saved})=>!saved && this.cancelled.has(m.job))) throw Error('Stopped.')
    const {css,token}=this.source.commit(this.versions.slice(),this.cursor)
    if (this.source.html) this.reindex()
    this.source.assertCurrent()
    for (const item of this.pending) {
      if (!item.saved) this.send({designCommitted:item.m.job})
      item.saved=true
      delete item.snapshot
    }
    if (this.project.framework==='static') await this.dom({op:'static',css})
    // A later instruction can paint while the server is rebuilding. Only
    // the latest batch is allowed to remove that preview or report success.
    this.startVerification(rev,token)
  }
  startVerification(rev,token) {
    this.verify(rev,token).catch(e=>this.enqueue(()=>{ if (rev===this.revision) return this.fail(e) }))
  }
  async verify(rev,token) {
    const deadline=Date.now()+5500
    const checks=Object.entries(this.overlay)
    const copies=new Map()
    for (const {copy} of this.pending) if (copy) copies.set(copy.selector,copy.newText)
    const page=this.pending[0].m.path
    while (!this.closed && rev===this.revision && Date.now()<deadline) {
      if (page!==this.wc.getURL()) throw Error('The page changed before I could verify the saved source.')
      let ok=true
      for (const [selector,newText] of copies) {
        const label=await this.dom({op:'copyCheck',selector,newText}).catch(()=>null)
        if (!label?.ready) { ok=false; break }
      }
      for (const [name,values] of checks) {
        if (!ok) break
        const selector=name.split('\n').at(-1)
        const properties=Object.keys(values)
        const current=await this.dom({op:'current',selector,properties}).catch(()=>null)
        const saved=await this.dom({op:'check',selector,properties,token}).catch(()=>null)
        if (!current || !saved?.ready || current.transitioning || saved.transitioning ||
            properties.some(key=>saved.styles[key]!==current.styles[key])) { ok=false; break }
      }
      if (ok) return this.enqueue(async()=>{
        if (this.closed || rev!==this.revision) return
        this.source.assertCurrent()
        this.overlay={}
        await this.paint()
        for (const {m,summary,sourceName} of this.pending) {
          const reply=this.source.historyWarning ? summary+' Saved. Undo history is only available until you close the project.' : summary
          this.respond(m,{reply,saved:sourceName || this.source.name})
        }
        this.pending=[]
      })
      await delay(45)
    }
    if (!this.closed && rev===this.revision) throw Error('Source saved, but I could not verify the result. Reload the page or undo the change.')
  }
  async fail(e) {
    clearTimeout(this.flushTimer)
    this.revision++
    this.versions=this.source.versions.slice()
    this.cursor=this.source.cursor
    this.overlay={}
    this.last=null
    if (this.active && this.pending.some(item=>item.copy)) await this.dom({op:'copyClear'}).catch(()=>{})
    for (const {m} of this.pending) this.respond(m,{error:message(e)})
    this.pending=[]
    if (this.active) await this.paint().catch(()=>{})
  }
  close() {
    this.closed=true
    clearTimeout(this.flushTimer)
    this.plans.clear()
  }
}

module.exports={DesignSession}
