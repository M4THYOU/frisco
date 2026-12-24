import {columnName} from './context.js'
import {inline,measure,number} from './analysis-view-common.js'

// One immutable specification for the ranking, evidence and all controls.
// Keep only identifiers in the navigation history. A result is always
// recomputed against the same sheet, never reconstructed from a chat reply.
export const emptySpec = {
  groupBy:[],measure:'count',column:null,direction:'desc',limit:8,
  distribution:null,variation:null,exclude:false,timeline:null,through:null,
  threshold:null,minimum:null,filters:[]
}
const actions = ['update','inspect','compare','explain','records','play','pause','undo','redo','table','reply','workspace']
const optional = ['column','distribution','variation','timeline','threshold']
const options = new Set([...Object.keys(emptySpec),'action','reply','rank','group','detail','all','clearThrough','clearMinimum'])
const same = (a,b)=>JSON.stringify(a)===JSON.stringify(b)
export const noPin = {pins:[],detail:null}

export function initialSpec(schema) {
  // Prefer a repeated category to an identifier or a free-text description.
  const category = schema.columns.find(c=>c.type==='text' && c.unique>1 && c.unique<c.sampled)
  return {...emptySpec,groupBy:category ? [category.index] : []}
}

export function validatePlan(plan) {
  if (!plan || !actions.includes(plan.action) || Object.keys(plan).some(key=>!options.has(key)))
    throw new Error('I couldn’t identify a change to this view.')
  if (('detail' in plan && !['extremes','records'].includes(plan.detail)) ||
      ('rank' in plan && (!Number.isInteger(plan.rank) || plan.rank<1)) ||
      ('group' in plan && (typeof plan.group!=='string' || plan.group.length>512)) ||
      ('rank' in plan && 'group' in plan) ||
      ['all','clearThrough','clearMinimum'].some(k=>k in plan && typeof plan[k]!=='boolean'))
    throw new Error('Choose a group in this view.')
  if (plan.action==='update' && !Object.keys(plan).some(key=>Object.hasOwn(emptySpec,key) || key==='clearMinimum' || key==='clearThrough'))
    throw new Error('Name a field or a change to the analysis.')
  if (plan.action==='update' && ('group' in plan || 'rank' in plan))
    throw new Error('Select a group separately from a change to the chart.')
  if (plan.measure==='count' && plan.column!=null && plan.column!==-1)
    throw new Error('Count rows or choose a measure for that column.')
}

export function changeSpec(current, patch) {
  const spec = {...current}
  for (const key of Object.keys(emptySpec)) {
    if (Object.hasOwn(patch,key)) spec[key] = patch[key]
  }
  for (const key of optional) if (spec[key]===-1) spec[key] = null
  if (spec.measure==='count') {
    if ('column' in patch && spec.column!==null) throw new Error('Choose a measure for that column.')
    spec.column = null
  }
  if (!same(current.groupBy,spec.groupBy) && !('variation' in patch)) {
    spec.variation = null
    spec.exclude = false
  }
  if (spec.variation===null && !('exclude' in patch)) spec.exclude = false
  if (patch.clearThrough || (current.timeline!==spec.timeline && !('through' in patch))) spec.through = null
  if (patch.clearMinimum || (current.threshold!==spec.threshold && !('minimum' in patch))) spec.minimum = null
  if (JSON.stringify(spec).length>8000) throw new Error('Use shorter filter values for this view.')
  return same(spec,current) ? current : spec
}

// A delayed model reply can compose with unrelated changes. Never reapply
// stale controls after a direct edit, undo or a change of target.
export function conflicts(plan,base,current) {
  if (base===current || plan.action==='reply' || plan.action==='workspace') return false
  if (!base || !current || ['undo','redo','table'].includes(plan.action)) return true
  const changed = key=>!same(base[key],current[key])
  if (changed('groupBy') || 'groupBy' in plan) return true
  const fields = new Set(Object.keys(plan))
  if (plan.clearThrough || ['play','pause'].includes(plan.action)) fields.add('through')
  if (plan.clearMinimum) fields.add('minimum')
  if (plan.action==='inspect' || 'variation' in plan) fields.add('distribution')
  const pairs = [['measure','column'],['timeline','through'],['threshold','minimum'],['variation','exclude']]
  for (const [a,b] of pairs) if (fields.has(a) || fields.has(b)) { fields.add(a); fields.add(b) }
  return [...fields].some(key=>Object.hasOwn(emptySpec,key) && changed(key))
}

export function focusOf(keys,token,prefix) {
  const marker = 'ag:'+token+':'
  let selected = null
  const ids = []
  for (const key of keys.slice(-8).reverse()) {
    if (typeof key!=='string') continue
    if (key.startsWith(marker)) {
      const id = key.slice(marker.length)
      if (id && !ids.includes(id)) ids.push(id)
    } else if (selected==null && key.startsWith(prefix+':')) {
      const letters = key.slice(prefix.length+1).match(/^([A-Z]{1,4})[1-9]\d*$/)?.[1]
      if (!letters) continue
      let n = 0
      for (const letter of letters) n = n*26+letter.charCodeAt(0)-64
      selected = n-1
    }
  }
  return {ids,selected}
}

export function resolvePin(plan, focus, result, prior, spec) {
  if (plan.action==='records' && plan.all) return {pins:[],detail:'records'}
  if (plan.action==='records' && !plan.group && !plan.rank && !focus.ordinal && prior.pins.length===2 &&
      (!focus.ids.length || prior.pins.includes(focus.ids[0]))) return {pins:prior.pins,detail:'records'}
  const groups = result.groups
  const named = plan.group!=null
  const normalize = s=>s.trim().replace(/\s+/g,' ').toLowerCase()
  const matches = named ? groups.filter(g=>normalize(g.label)===normalize(plan.group)) : []
  const first = named ? (matches.length===1 ? matches[0].id : null)
    : plan.rank ? groups[plan.rank-1]?.id : focus.ids[0] || prior.pins.at(-1)
  const visible = id=>groups.some(g=>g.id===id)
  if (!first && !named && !plan.rank && plan.action==='records') return {pins:[],detail:'records'}
  if (!first && !named && !plan.rank && groups.length===1 && !spec.groupBy.length)
    return {pins:[groups[0].id],detail:plan.detail || (spec.distribution==null ? 'records' : 'extremes')}
  if (!first || !visible(first)) throw new Error('Look at a visible group or give its position.')
  const pins = [first]
  if (plan.action==='compare') {
    const other = [...prior.pins,...focus.ids].find(id=>id!==first && visible(id))
    if (!other) throw new Error('Pin one group and point to a second group to compare them.')
    pins.unshift(other)
  }
  const detail = plan.detail || (plan.action==='records' || spec.distribution==null ? 'records' : 'extremes')
  if (detail==='extremes' && spec.distribution==null) throw new Error('Which numeric column should I use for the extremes?')
  return {pins,detail}
}

// Equal scores have the same rank. The alphabetical order used for drawing
// ties is never evidence that one group overtook another.
export function scores(groups) {
  let rank = 1
  return groups.map(({id,value},i)=>{
    if (i && value!==groups[i-1].value) rank = i+1
    return {id,value,rank}
  })
}

export function movement(id,spec,result,past,columns) {
  const current = scores(result.groups)
  const now = current.find(g=>g.id===id)
  if (now?.value==null) throw new Error('Point to a ranked group with a value.')
  for (let i=past.length-1;i>=0;i--) {
    const previous = past[i]
    if (!same(previous.spec.groupBy,spec.groupBy)) break
    if (previous.spec===spec) continue
    const before = previous.scores.find(g=>g.id===id)
    if (before?.value==null) break
    if (now.rank===before.rank) {
      if (same(current,previous.scores)) continue
      return {pins:[id],reply:'Its rank stayed at '+now.rank+'. Tied values share a rank.'}
    }
    const overtake = current.find(g=>{
      if (g.value==null) return false
      const old = previous.scores.find(x=>x.id===g.id)
      if (old?.value==null) return false
      return before.rank>now.rank ? old.rank<before.rank && g.rank>now.rank
        : old.rank>before.rank && g.rank<now.rank
    })
    const pins = overtake ? [id,overtake.id] : [id]
    const intro = 'It moved from rank '+before.rank+' to '+now.rank+'.'
    let reason = ''
    if (previous.spec.direction!==spec.direction) reason = ' The sort order changed.'
    else if (overtake && spec.measure==='sum' && previous.spec.measure==='count') {
      const a = result.groups.find(g=>g.id===id), b = result.groups.find(g=>g.id===overtake.id)
      const diff = Math.abs(a.count-b.count)
      const records = diff===0 ? 'the same row count' : number(diff)+(a.count>b.count?' more':' fewer')+(diff===1?' row':' rows')
      const field = columns[spec.column]
      const by = number(Math.abs(a.value-b.value),field)
      reason = ' It has '+records+' and '+by+(a.value>b.value?' more':' less')+' in total '+inline(field)+'.'
    }
    else if (previous.spec.measure!==spec.measure || previous.spec.column!==spec.column)
      reason = ' The ranking measure changed.'
    else if (before.value===now.value) reason = ' Its value stayed the same.'
    else reason = ' The records in the calculation changed.'
    return {pins,reply:intro+reason}
  }
  throw new Error('I need an earlier ranking that includes this group to compare positions.')
}

export function replyFor(plan,spec,result,selection,columns,noun) {
  const rows = n=>n===1 ? noun?.one || 'row' : noun?.plural || 'rows'
  if (plan.action==='undo') return 'Undid the last change.'
  if (plan.action==='redo') return 'Restored the change.'
  if (plan.action==='play') return 'Playing through the months.'
  if (plan.action==='pause') return 'Paused.'
  if (plan.action==='compare') return 'Both groups use the same filters.'
  if (['inspect','records'].includes(plan.action)) {
    if (selection.detail!=='extremes') return 'Here are the contributing rows.'
    const g = result.groups.find(group=>group.id===selection.pins[0])
    const field = columns[spec.distribution]
    if (!g?.observations) return 'This group has no recorded values for that field.'
    if (g.min===g.max) return 'All recorded values are '+number(g.min,field)+'.'
    return number(g.distinct)+' distinct values, from '+number(g.min,field)+' to '+number(g.max,field)+'.'
  }
  if (plan.exclude===true)
    return number(result.excluded)+' '+rows(result.excluded)+' set aside. You can bring them back with the switch.'
  if (plan.timeline>=0 && plan.timeline!=null) return 'Drag the month to see the running totals.'
  if (plan.threshold>=0 && plan.threshold!=null) return 'Drag the minimum to adjust the cutoff.'
  if (plan.distribution!=null && plan.distribution>=0) return 'The dots show individual values.'
  const n = result.total
  const first = result.groups[0]
  if (!n) return 'No rows match these conditions.'
  if (first?.value!=null && (!spec.groupBy.length || 'measure' in plan || 'direction' in plan || 'groupBy' in plan)) {
    const field = spec.measure==='distinct' ? null : columns[spec.column]
    const amount = number(first.value,field)
    if (!spec.groupBy.length && spec.measure!=='count') {
      const col = columnName(spec.column)
      const source = result.sourceRange ? ' for '+col+result.sourceRange[0]+':'+col+result.sourceRange[1] : ''
      return measure(spec,columns)+source+' is '+amount+'.'
    }
    if (spec.groupBy.length && result.groups[1]?.value!==first.value) {
      const label = first.label.replace(/\s+/g,' ').slice(0,80)
      if (spec.measure==='count') return label+' ranks first with '+amount+' '+rows(first.value)+'.'
      if (spec.measure==='sum' && /s$/i.test(inline(field))) return label+' ranks first with '+amount+' '+inline(field)+'.'
      return label+' ranks first. '+measure(spec,columns)+' is '+amount+'.'
    }
  }
  return n.toLocaleString('en-US')+(n===1?' row':' rows')+(spec.groupBy.length ?
    ' in '+result.groupCount.toLocaleString('en-US')+(result.groupCount===1?' group.':' groups.') : '.')
}
