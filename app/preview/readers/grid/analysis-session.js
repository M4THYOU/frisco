import {createAnalysisView} from './analysis-view.js'
import {planLocal,resolveBlind} from './analysis-plan.js'
import {rowNoun} from './analysis-local.js'
import {changeSpec,conflicts,emptySpec,focusOf,initialSpec,movement,noPin,replyFor,resolvePin,scores,validatePlan} from './analysis-state.js'

const count = n=>n.toLocaleString('en-US')
const changed = 'The table changed. Try again on the current view.'
let mountNumber = 0
const identity = ()=>Date.now().toString(36)+'-'+(++mountNumber)

// This object lives exactly as long as a mounted table. The token changes on
// source reload, sheet switch and header changes.
export function installAnalysis(ctx,{grid,inspector,prefix,query:request,jump,stats}) {
  let token = identity()
  const host = document.createElement('section')
  host.className = 'analysis-host'
  host.hidden = true
  host.setAttribute('aria-label','Analysis')
  grid.before(host)
  const saved = ctx.state.analysis?.prefix===prefix ? ctx.state.analysis : null
  let header = saved?.header
  const query = input=>request({header,...input})
  const undo = ctx.button('Undo',()=>history(-1),'Undo analysis change (⌘Z)')
  const redo = ctx.button('Redo',()=>history(1),'Redo analysis change (⇧⌘Z)')
  const standalone = !ctx.toolbar.childElementCount
  if (standalone) inspector.append(ctx.info)
  let view, schema, loading, spec, result, disposed = false
  let pin = noPin, timer, playing = false, dragging = false
  let past = [], future = [], epoch = 0, tail = Promise.resolve()
  const jobs = new Map()
  const active = ()=>!!spec
  const marker = ()=>'ag:'+token+':'
  const fail = e=>{ if (!disposed) ctx.status(e.message || 'Could not show the analysis.') }

  // Queue only local commits. Remote planning and speech recognition do not
  // hold this queue, so a slider or another request can finish in the interim.
  function enqueue(work) {
    const current = tail.then(async ()=>{
      if (disposed) throw new Error(changed)
      return work()
    })
    tail = current.catch(()=>{})
    return current
  }

  function tools() {
    const showing = active()
    if (showing && !undo.isConnected) {
      ctx.toolbar.append(undo,redo)
      if (standalone) ctx.toolbar.after(ctx.info)
    }
    undo.disabled = !past.length
    redo.disabled = !future.length
    ctx.status(showing ? count(result.total)+' of '+count(schema.rows)+' rows' : stats)
  }

  function signature() {
    // Persist only field identities, never group values or raw records.
    const used = [...spec.groupBy,spec.column,spec.timeline,spec.distribution,spec.threshold,spec.variation,...spec.filters.map(f=>f.column)]
    return [...new Set(used)].filter(i=>i!=null).map(i=>[i,schema.columns[i].name.slice(0,180),schema.columns[i].type])
  }

  function save() {
    // Store the instructions, never the computed rows or scores.
    const history = entries=>entries.map(({spec,pin,header})=>({spec,pin,header}))
    const analysis = spec ? {prefix,spec,header,noun:schema.noun,fields:signature(),
      pin,past:history(past),future:history(future)} : saved
    ctx.save({analysisToken:token,analysis,analysisActive:active()})
  }

  async function ready() {
    loading ??= query({op:'schema'}).then(data=>{
      if (disposed) throw new Error(changed)
      schema = data
      if (!data.rows || !data.columns.length) throw new Error('This sheet has no data rows.')
    })
    await loading
  }

  // The original cells and the result share one scrollable document.
  function revealRows() {
    stop()
    ctx.root.scrollTop = grid.offsetTop
  }

  function restore() {
    const position = ctx.state.grid
    return enqueue(async ()=>{
      await ready()
      const compatible = saved.fields?.every(([i,name,type])=>
        schema.columns[i]?.name.slice(0,180)===name && schema.columns[i]?.type===type)
      const next = compatible ? changeSpec(emptySpec,saved.spec) : initialSpec(schema)
      const data = await query({op:'query',spec:next})
      if (disposed) return
      if (compatible) {
        schema.noun = saved.noun
        pin = saved.pin || noPin
        past = saved.past?.slice(-32) || []
        future = saved.future?.slice(-32) || []
      }
      commit(next,data,pin,false)
      // Older projects could have a result tucked away behind the rows.
      ctx.root.scrollTop = saved.active===false || position?.atRows ? grid.offsetTop : position?.top || 0
    })
  }

  function snapshot() { return {spec,pin,header,scores:scores(result.groups)} }
  function commit(next,data,selection,remember=true,transient=false) {
    if (disposed) return
    if (remember && spec && !dragging && (next!==spec || selection!==pin)) {
      past.push(snapshot())
      if (past.length>32) past.shift()
      future = []
    }
    dragging = transient
    spec = next
    result = data
    pin = selection.pins.every(id=>data.groups.some(group=>group.id===id)) ? selection : noPin
    if (spec.distribution==null && pin.detail==='extremes') pin = noPin
    host.hidden = false
    view ??= createAnalysisView(host,schema,actions)
    render()
    tools()
    save()
  }

  function render() { view?.update(spec,result,{...pin,playing}) }
  function stop() {
    clearTimeout(timer)
    if (!playing) return
    playing = false
    dragging = false
    save()
    render()
  }

  function play(on) {
    stop()
    if (!on) return
    if (spec?.timeline==null || result.months.length<2) throw new Error('Choose a date column with at least two months.')
    playing = true
    render()
    function advance() {
      if (!playing || disposed) return
      const months = result.months
      const i = months.indexOf(spec.through)
      const through = months[(i+1)%months.length]
      patch({through},{transient:true,playback:true}).then(()=>{
        if (!playing) return
        if (through===months.at(-1)) stop()
        else timer = setTimeout(advance,900)
      }).catch(e=>{ stop(); fail(e) })
    }
    timer = setTimeout(advance,80)
  }

  // Changing the first row changes row membership and every gaze target.
  // Validate against the new schema before replacing any visible content.
  async function reheader(entry,remember,job) {
    const current = epoch
    const next = await query({op:'schema',header:entry.header})
    if (!next.rows) throw new Error('This would leave no data rows.')
    const data = await query({op:'query',header:entry.header,spec:entry.spec})
    if (disposed || !active() || current!==epoch) throw new Error(changed)
    if (job) check(job)
    if (remember) remember()
    view.destroy()
    view = null
    schema = next
    header = entry.header
    epoch++
    token = identity()
    commit(entry.spec,data,entry.pin,false)
  }

  async function travel(direction,job) {
    stop()
    const from = direction<0 ? past : future, to = direction<0 ? future : past
    const entry = from.at(-1)
    if (!entry) throw new Error(direction<0?'Nothing to undo.':'Nothing to redo.')
    if (header!==entry.header) return reheader(entry,()=>{ to.push(snapshot()); from.pop() },job)
    const data = entry.spec===spec ? result : await query({op:'query',spec:entry.spec})
    if (disposed || !active()) throw new Error(changed)
    if (job) check(job)
    to.push(snapshot())
    from.pop()
    commit(entry.spec,data,entry.pin,false)
  }
  function history(direction) { return enqueue(()=>travel(direction)).catch(fail) }

  // Keep at most one pending slider position behind the worker. A completed
  // drag, including its final identical input event, contributes one undo.
  let pending
  function patch(fields,{transient=false,playback=false}={}) {
    if (!playback) stop()
    if (pending && transient && pending.playback===playback) {
      pending.fields = {...pending.fields,...fields}
      return pending.done
    }
    const work = {fields,playback}
    pending = transient ? work : null
    work.done = enqueue(async ()=>{
      if (pending===work) pending = null
      if (!active() || (playback && !playing)) return
      const next = changeSpec(spec,work.fields)
      const data = next===spec ? result : await query({op:'query',spec:next})
      if (!active() || (playback && !playing)) return
      commit(next,data,pin,true,transient)
    })
    return work.done
  }

  function select(id,detail='extremes',add=false) {
    stop()
    if (!detail) return commit(spec,result,noPin)
    if (!id) return commit(spec,result,{pins:[],detail:'records'})
    if (!add && pin.pins.length===1 && pin.pins[0]===id && pin.detail===detail)
      return commit(spec,result,noPin)
    if (add && pin.pins.includes(id)) {
      const pins = pin.pins.filter(item=>item!==id)
      return commit(spec,result,pins.length ? {pins,detail} : noPin)
    }
    const pins = add ? [...pin.pins.slice(-1),id] : [id]
    commit(spec,result,{pins,detail:detail==='extremes' && spec.distribution==null ? 'records' : detail})
  }

  const actions = {
    patch:(fields,options)=>patch(fields,options).catch(fail), select,
    records:options=>query({...options,op:'records',spec}),
    jump(row,column) { revealRows(); jump(row-1,column) },
    play(on) { try { play(on) } catch (e) { fail(e) } },
    header(value,draft) {
      stop()
      return enqueue(()=>reheader({header:value,spec:changeSpec(spec,draft),pin:noPin},()=>{
        past.push(snapshot())
        if (past.length>32) past.shift()
        future = []
      })).catch(fail)
    },
    key:id=>marker()+id
  }

  function check(job) {
    if (disposed || job.epoch!==epoch || !jobs.has(job.id)) throw new Error(changed)
  }
  function end(id) {
    const job = jobs.get(id)
    if (job) clearTimeout(job.shimmer)
    jobs.delete(id)
    if (!jobs.size) {
      view?.busy(false)
      grid.removeAttribute('aria-busy')
    }
  }

  async function apply(plan,job) {
    check(job)
    validatePlan(plan)
    if (plan.action==='workspace') return {workspace:true}
    if (plan.action==='reply') return {reply:String(plan.reply || 'Which column should I use?').slice(0,500)}
    if (conflicts(plan,job.base,active() ? spec : null)) throw new Error(changed)
    if (plan.action==='table') {
      revealRows()
      return {reply:'Here are the original rows.'}
    }
    if (['undo','redo'].includes(plan.action)) {
      await travel(plan.action==='undo'?-1:1,job)
    } else if (plan.action==='pause') {
      stop()
    } else {
      const base = active() && !job.source ? spec : emptySpec
      let next = changeSpec(base,plan)
      const inspect = ['inspect','compare','records','explain'].includes(plan.action)
      if (inspect && plan.detail==='extremes' && next.distribution==null && schema.columns[next.column]?.type==='number')
        next = changeSpec(next,{distribution:next.column})
      if (inspect && plan.rank && job.visible) {
        // An ordinal describes the order when the utterance was submitted.
        job.focus.ids = [job.visible[plan.rank-1],...job.focus.ids]
        job.focus.ordinal = true
        if (!job.focus.ids[0]) throw new Error('That position isn’t visible in this ranking.')
        plan = {...plan}
        delete plan.rank
      }
      const data = next===spec ? result : await query({op:'query',spec:next})
      check(job)
      const selection = inspect ? resolvePin(plan,job.focus,data,job.pin,next) : active() && !job.source ? pin : noPin
      if (plan.action==='explain') {
        // Recompute older rankings lazily, only for a movement question.
        for (const entry of past) {
          if (!entry.scores) {
            const prior = await query({op:'query',header:entry.header,spec:entry.spec})
            check(job)
            entry.scores = scores(prior.groups)
          }
        }
        const {pins,reply} = movement(selection.pins[0],next,data,past,schema.columns)
        stop()
        commit(next,data,{pins,detail:selection.detail})
        return {reply}
      }
      if (plan.action==='play' && (next.timeline==null || data.months.length<2))
        throw new Error('Choose a date column with at least two months.')
      stop()
      if (job.noun) schema.noun = job.noun
      commit(next,data,selection)
      if (job.source) ctx.root.scrollTop = 0
      if (plan.action==='play') play(true)
    }
    return {reply:replyFor(plan,spec,result,pin,schema.columns,schema.noun)}
  }

  async function command(message) {
    const {kind,job:id} = message
    if (kind==='history') {
      if (!active() || document.activeElement?.matches('input:not([type=range]),textarea,[contenteditable=true]')) return false
      history(message.direction)
      return true
    }
    if (disposed || token!==message.token) return {error:changed}
    if (kind==='highlight') {
      view?.highlight(message.key?.startsWith(marker()) ? message.key.slice(marker().length) : null)
      return
    }
    if (kind==='cancel') { end(id); return }
    if (kind==='suspend') { stop(); return }
    if (kind==='begin') {
      const focus = focusOf(message.keys || [],token,prefix)
      // Freeze visible ordinals and pins immediately. An earlier worker
      // query can finish and rearrange the bars before this job is dequeued.
      // A calculation aimed at an original cell must not inherit chart
      // filters. Ignore stale cell glances while the grid is off screen.
      const visibleGrid = grid.getBoundingClientRect().top < ctx.root.getBoundingClientRect().bottom
      const latest = (message.keys || []).findLast(k=>typeof k==='string' &&
        (k.startsWith(prefix+':') || k.startsWith(marker()) || k.startsWith('analysis:')))
      const source = active() && visibleGrid && !!(latest?.startsWith(prefix+':') ||
        ctx.root.scrollTop >= grid.offsetTop-1)
      const chart = active() && !source
      if (!chart) focus.ids = []
      const job = {id,epoch,focus,source,pin:chart ? pin : noPin,
        visible:chart ? result.groups.map(g=>g.id) : null,
        labels:chart ? result.groups.map(g=>g.label) : []}
      jobs.set(id,job)
      job.shimmer = setTimeout(()=>{
        if (active()) view.busy(true,focus.ids[0] || null)
        else grid.setAttribute('aria-busy','true')
      },160)
    }
    const job = jobs.get(id)
    if (!job) return {error:changed}
    let waiting = false
    try {
      return await enqueue(async ()=>{
        check(job)
        if (kind==='apply') return apply(job.blind ? resolveBlind(message.plan,job.blind) : message.plan,job)
        // If the sheet cannot be profiled (for example, an incomplete
        // export), ordinary chat about its visible cells still works.
        try { await ready() } catch (error) {
          check(job)
          if (!active()) return {workspace:true}
          throw error
        }
        check(job)
        job.base = active() ? spec : null
        const context = {
          columns:schema.columns,rows:schema.rows,spec:job.source ? null : job.base,active:active() && !job.source,
          selected:active() && !job.source ? null : job.focus.selected,focus:!!job.focus.ids.length,pinned:!!job.pin.pins.length
        }
        const local = planLocal(message.text,{...context,labels:job.labels})
        if (local?.measure==='count') job.noun = rowNoun(message.text,schema.columns)
        if (local) return apply(local,job)
        if (!message.allowModel) return {workspace:true}
        if (message.blind || schema.uncertain) {
          job.blind = {...context,text:message.text}
          waiting = true
          return {blind:true}
        }
        // Never pass records, labels, paths, formula strings, source metadata
        // or any other worker statistics to the planning service.
        context.columns = schema.columns.slice(0,128).map(({index,name,type,percent})=>({index,name:name.slice(0,128),type,percent}))
        waiting = true
        return {context}
      })
    } catch (e) {
      return {error:e.message || changed}
    } finally {
      if (!waiting) end(id)
    }
  }

  globalThis.readerAnalysis = command
  tools()
  save()
  if (saved) restore().catch(fail)
  return ()=>{
    disposed = true
    clearTimeout(timer)
    for (const id of jobs.keys()) end(id)
    if (globalThis.readerAnalysis===command) delete globalThis.readerAnalysis
    view?.destroy()
    host.remove()
    undo.remove()
    redo.remove()
    if (standalone) ctx.toolbar.after(ctx.info)
    ctx.save({analysisToken:null,analysisActive:false})
  }
}
