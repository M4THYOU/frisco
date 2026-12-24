import {fields} from './analysis-local.js'
import {dateValue, number} from './analysis-values.js'
import {initialSpec,validatePlan} from './analysis-state.js'

// Parse complete, low-ambiguity requests locally. Unconsumed clauses, unclear
// names and requests outside this grammar go to the structured planner. Never
// pick a dataset, use the contents of a value as an instruction, or return code.
const update=patch=>({action:'update',...patch})
const reply=text=>({action:'reply',reply:text})
const aggregate={total:'sum',sum:'sum',combined:'sum',average:'avg',avg:'avg',mean:'avg',
  median:'median',min:'min',minimum:'min',lowest:'min',earliest:'min',
  max:'max',maximum:'max',highest:'max',latest:'max'}

const cardinals='zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen'.split(' ')
const tens='twenty thirty forty fifty sixty seventy eighty ninety'.split(' ')
function quantity(input) {
  if (/^\d+$/.test(input)) return Number(input)
  const value=input.toLowerCase()
  if (value==='one hundred') return 100
  const [base,units]=value.split(/[- ]/)
  const t=tens.indexOf(base)
  if (t<0) return cardinals.indexOf(value)
  const u=units ? cardinals.indexOf(units) : 0
  return u<0 || u>9 ? -1 : (t+2)*10+u
}

function utterance(text) {
  return text.normalize('NFKC').trim().replace(/[.?!]+$/,'').replace(/\s+/g,' ')
    .replace(/^(?:(?:ok(?:ay)?|wait|now|then|please|next|actually)[,.]? ){1,3}/i,'')
    .replace(/^(?:(?:could|would|can) you |let['’]s )(?:please )?/i,'')
    .replace(/,? please$/i,'').trim()
}

function metric(text,f,implicit='sum') {
  const term=text.trim().replace(/^the /i,'')
  if (/^(?:count|frequency|row count|number of rows)$/i.test(term)) return {measure:'count'}
  const count=term.match(/^(?:number of (.+)|count (?:of )?(.+)|(.+) count)$/i)
  if (count && f.rows(count[1]||count[2]||count[3])) return {measure:'count'}
  const unique=term.match(/^(?:(?:number|count) of |count )?(?:unique|distinct|different) (.+)$/i)
  if (unique) {
    const column=f.column(unique[1])
    return column==null ? null : {measure:'distinct',column}
  }
  const request=term.match(/^(total|sum|combined|average|avg|mean|median|min|minimum|lowest|earliest|max|maximum|highest|latest) (?:of )?(.+)$/i)
  const measure=request ? aggregate[request[1].toLowerCase()] : implicit
  const name=request?.[2] || term
  const dates=measure==='min' || measure==='max'
  const column=f.measurement(name,dates) ?? (request ? f.measurement(term,dates) : null)
  if (column!=null) return {measure,column}
  return (!request || measure==='sum') && f.rows(name) ? {measure:'count'} : null
}

function ranking(s,f,ctx) {
  const match=s.match(/^(?:(?:show(?: me)?|find) )?(?:which|what(?: are the)?) (.+?) (?:has|have|had|with) (?:the )?(most|fewest|least|highest|lowest|greatest|smallest|largest) (.+)$/i)
  if (match) {
    const groupBy=f.groups(match[1]), direction=/^(fewest|least|lowest|smallest)$/i.test(match[2]) ? 'asc' : 'desc'
    const implicit=/^(highest|greatest|largest)$/i.test(match[2]) ? 'max' : /^(lowest|smallest)$/i.test(match[2]) ? 'min' : 'sum'
    const m=metric(match[3],f,implicit)
    if (groupBy && m) return update({groupBy,...m,direction})
    return null
  }
  const busiest=s.match(/^(?:(?:show(?: me)?|list|find|rank|what are|which are) )?(?:the )?(busiest|most frequent|most common|least frequent|least common) (.+)$/i)
  if (busiest) {
    const groupBy=f.groups(busiest[2])
    return groupBy ? update({groupBy,measure:'count',direction:/^least/i.test(busiest[1]) ? 'asc' : 'desc'}) : null
  }
  const frequency=s.match(/^how many (.+?) (?:per|for each|in each|by) (.+)$/i)
  if (frequency) {
    const groupBy=f.groups(frequency[2]), m=metric(frequency[1],f)
    return groupBy && m ? update({groupBy,...m}) : null
  }
  const count=s.match(/^how many (.+?)(?: (?:are there|are left|in total))?$/i)
  if (count) {
    const m=metric(count[1],f)
    if (m) return update({groupBy:[],...m})
  }
  const top=s.match(/^(?:(?:show(?: me)?|find|list|rank|give me|what are|which are) )?(?:the )?(top|bottom) (\d{1,3}|one hundred|[a-z]+(?:[- ](?:one|two|three|four|five|six|seven|eight|nine))?)(?: ((?!by ).+?))?(?: by (.+))?$/i)
  if (top) {
    const limit=quantity(top[2]), direction=top[1].toLowerCase()==='top' ? 'desc' : 'asc'
    const groupBy=top[3] && !f.currentGroup(top[3]) ? f.groups(top[3]) : undefined
    const m=top[4] ? metric(top[4],f) : null
    if (limit<1 || limit>100 || (top[3] && !groupBy && !f.currentGroup(top[3])) ||
        (!groupBy && !ctx.active) || (top[4] && !m)) return null
    return update({limit,direction,...(groupBy ? {groupBy} : {}),...m})
  }
  const sort=s.match(/^(?:rank|sort|order)(?: (.+))? by (.+?)(?: (ascending|descending|highest first|lowest first))?$/i)
  if (sort) {
    const groupBy=sort[1] && !f.currentGroup(sort[1]) ? f.groups(sort[1]) : undefined
    const m=metric(sort[2],f)
    if (!m || (sort[1] && !groupBy && !f.currentGroup(sort[1])) || (!ctx.active && !groupBy)) return null
    const direction=sort[3] && /^(ascending|lowest first)$/i.test(sort[3]) ? 'asc' : 'desc'
    return update({...m,direction,...(groupBy ? {groupBy} : {})})
  }
  const group=s.match(/^(?:group|break)(?: (?:this|these|it|them|the data|all rows))?(?: down)? by (.+)$/i)
  if (group) {
    const groupBy=f.groups(group[1])
    return groupBy ? update({groupBy}) : null
  }
  if (ctx.active) {
    const rerank=s.match(/^(?:use|switch to|change (?:it|this|the metric) to|by|rank by) (.+?)(?: instead)?$/i)
    if (rerank) {
      const m=metric(rerank[1],f)
      return m ? update(m) : null
    }
    if (/^(?:sort |order )?(?:ascending|lowest first|smallest first)$/i.test(s)) return update({direction:'asc'})
    if (/^(?:sort |order )?(?:descending|highest first|largest first)$/i.test(s)) return update({direction:'desc'})
    if (/^(?:reverse|flip)(?: the)? (?:order|ranking|sort)$/i.test(s)) return update({direction:ctx.spec?.direction==='asc'?'desc':'asc'})
  }
  const request=s.replace(/^(?:show(?: me)?|display|give me|draw|plot|graph|chart|visuali[sz]e|calculate|compute|find|what(?:['’]s| is)) /i,'')
    .replace(/^(?:(?:a|an|the) )?(?:bar |column )?(?:chart|graph|plot) (?:of|showing|for) /i,'')
    .replace(/^the /i,'')
  const split=request.match(/^(.+?) (?:by|per|for each|grouped by|across) (.+)$/i)
  if (split) {
    const groupBy=f.groups(split[2])
    const m=metric(split[1],f)
    return groupBy && m ? update({groupBy,...m}) : null
  }
  if (/^(?:sum|average|avg|count|total|median|max(?:imum)?|min(?:imum)?|mean|distinct|number of|earliest|latest) /i.test(request)) {
    const m=metric(request,f)
    if (m) return update({...m,...(!ctx.active ? {groupBy:[]} : {})})
  }
  return null
}

function distribution(s,f,ctx) {
  const request=s.replace(/^(?:show(?: me)?|draw|display|add|give me|put|plot|graph|chart|compare) /i,'')
  const travel=request.match(/^how (far|long) (?:each|every) (.+?) (?:goes|went|is|takes|trave[l]+(?:s|ed))$/i)
  if (travel && ctx.active && f.rows(travel[2])) {
    const distribution=f.column(travel[1].toLowerCase()==='far'?'distance':'duration','number')
    if (distribution!=null) return update({distribution})
  }
  const dist=request.match(/^(?:a |the )?(?:distribution|spread|range|dot plot|strip plot) (?:of|for) (.+?)(?: (?:by|for each|per) (.+))?$/i)
  if (dist) {
    const distribution=f.measurement(dist[1],true)
    const by=dist[2] && !f.currentGroup(dist[2]) ? f.groups(dist[2]) : undefined
    if (distribution==null || (dist[2] && !by && !f.currentGroup(dist[2]))) return null
    return update({distribution,...(by ? {groupBy:by} : {})})
  }
  if (!ctx.active) return null
  const points=request.match(/^(?:the )?(.+?) (?:of|for) (?:each|every|individual) (.+?)(?: (?:next to|beside) (?:its|each|the) (.+))?$/i)
  if (points && f.rows(points[2]) && (!points[3] || f.currentGroup(points[3]))) {
    const distribution=f.measurement(points[1],true)
    if (distribution!=null) return update({distribution})
  }
  const beside=request.match(/^(?:the )?(.+?) (?:as dots|alongside|next to (?:the|each) bar|beside (?:the|each) bar)$/i)
  if (beside) {
    const distribution=f.measurement(beside[1],true)
    if (distribution!=null) return update({distribution})
  }
  return null
}

const months='january february march april may june july august september october november december'.split(' ')
function month(input) {
  if (/^\d{4}-(0[1-9]|1[012])$/.test(input)) return input
  const parts=input.toLowerCase().match(/^([a-z]+) (\d{4})$/)
  if (!parts) return null
  const i=months.indexOf(parts[1])
  return i===-1 ? null : parts[2]+'-'+String(i+1).padStart(2,'0')
}

function controls(s,f,ctx) {
  const view=ctx.active ? ctx.spec : null
  const request=s.replace(/^(?:give me|create|build|make(?: me)?|add|put in|show(?: me)?) (?:a |an |the )?/i,'')
  if (/^(?:map(?: (?:them|these|those|it))?|where (?:these|those|they) are geographically|(?:these|those|them|it|this) on a map)$/i.test(request)) {
    const latitude=ctx.columns.some(c=>/\b(?:lat|latitude)\b/i.test(c.name.replaceAll('_',' ')))
    const longitude=ctx.columns.some(c=>/\b(?:lon|lng|longitude)\b/i.test(c.name.replaceAll('_',' ')))
    return latitude && longitude ? reply('I can show coordinates in the source rows. This view cannot draw a map.')
      : reply('I could not identify latitude and longitude columns. This view cannot look up locations or draw a map.')
  }
  const calendar=request.match(/^(?:timeline|(?:time|month|monthly|date) slider)(?: (?:for|on|by|using) (.+))?$/i)
  const scrub=/^(?:let me )?(?:scrub|scroll|step) through (?:the )?(?:year|months|time)$/i.test(s)
  const overTime=/^(?:how )?(?:this|that|it|these) (?:(?:changes?|varies|vary) )?(?:throughout the year|over time|month (?:by|to) month)$/i.test(request)
  if (calendar || scrub || overTime) {
    const timeline=f.date(calendar?.[1])
    if (timeline!=null) return update({timeline})
    if (calendar?.[1]) return null
    return ctx.columns.some(c=>c.type==='date') ? reply('Which date column should the timeline use?')
      : reply('I need a date column for the timeline.')
  }
  if (view && /^(?:animate|play|start)(?: (?:it|this|that|the timeline|the animation|the year))?$/i.test(s)) {
    return view.timeline!=null ? {action:'play'} : null
  }
  if (view?.timeline!=null) {
    if (/^(?:stop|pause)(?: (?:it|this|that|the timeline|the animation))?$/i.test(s)) return {action:'pause'}
    if (/^(?:show|use|restore) (?:the )?(?:full year|whole year|all months|all dates)$/i.test(s)) return update({clearThrough:true})
    const cutoff=request.match(/^(?:through|up to|stop at) (.+)$/i)
    const through=cutoff && month(cutoff[1])
    if (through) return update({through})
  }
  const cutoff=s.match(/^(?:set|change|raise|lower) (?:the )?(?:minimum|threshold)(?: (?:for )?(.+?))? to (.+)$/i)
  if (cutoff) {
    const threshold=cutoff[1] ? f.measurement(cutoff[1].replace(/^number of /i,'')) : view?.threshold
    const minimum=number(cutoff[2])
    return threshold!=null && Number.isFinite(minimum) ? update({...(cutoff[1]?{threshold}:{}),minimum}) : null
  }
  const slider=request.match(/^(?:minimum )?(?:slider|threshold|control) (?:to |for |on |that lets me )(.+)$/i)
    || (request!==s && request.match(/^(.+?) slider$/i))
  if (slider) {
    const name=slider[1].replace(/^(?:change|set|adjust|control|filter by) /i,'')
      .replace(/^(?:the )?(?:minimum|min|at least) (?:number of )?/i,'')
    const threshold=f.measurement(name)
    if (threshold!=null) return update({threshold,clearMinimum:true})
    const timeline=f.column(name,'date')
    if (timeline!=null) return update({timeline})
    if (/^[\p{L}\p{N} _-]{1,48}$/u.test(name) && !/\b(?:and|or|but|with|by|to|when|where)\b/i.test(name)) {
      const capacity=/\b(?:number of|count)\b/i.test(slider[1]) && f.capacity()
      const suggestion=capacity ? ' Try “Add a slider for '+capacity+'.”' : ' Which numeric column should I use?'
      return reply('I could not match “'+name+'” to a numeric measure.'+suggestion)
    }
  }
  if (!view) return null
  const vary=request.replace(/^(?:toggle|switch|checkbox|control) (?:to |that (?:lets me )?|for |so I can )?(?:let me )?/i,'')
  const aside=vary.match(/^(?:(?:hide|remove|exclude|filter out|set aside) (.+?)|set (.+?) aside) (?:like (?:this|that|these|those)|with (?:different|inconsistent|varying|multiple) (.+))$/i)
    || vary.match(/^set (.+?) like (?:this|that|these|those) aside$/i)
  const irregular=vary.match(/^(?:hide|remove|exclude|filter out|set aside) (.+?) (?:where|when|whose) (.+?) (?:vary|varies|differ|differs|changes?|disagree|disagrees|are inconsistent|is inconsistent)$/i)
  if (aside || irregular) {
    const group=irregular?.[1] || aside[1] || aside[2]
    if (!f.currentGroup(group)) return null
    const label=irregular?.[2] || aside?.[3]?.replace(/^values (?:of|for) /i,'')
    const variation=label ? f.column(label) : view.distribution
    if (variation!=null) return update({variation,exclude:true})
  }
  if (view.variation!=null) {
    if (/^(?:bring (?:them|those|these) back|turn (?:that|it|the switch|the toggle) off|include (?:them|those|these)(?: again)?)$/i.test(s)) return update({exclude:false})
    if (/^(?:turn (?:that|it|the switch|the toggle) on|exclude (?:them|those|these)(?: again)?)$/i.test(s)) return update({exclude:true})
  }
  if (/^(?:(?:clear|reset|remove) (?:all |the )?(?:filters|filtering)|(?:return to|show|use) the full sample)$/i.test(s)) {
    return update({filters:[],exclude:false,clearMinimum:true,clearThrough:true})
  }
  const remove=s.match(/^(?:remove|hide|close|drop) (?:the )?(timeline|distribution|dots|dot plot|threshold|slider|switch|toggle)$/i)
  if (remove) {
    const key=remove[1].toLowerCase()
    if (key==='timeline') return update({timeline:-1,clearThrough:true})
    if (key==='switch'||key==='toggle') return update({variation:-1,exclude:false})
    if (key==='slider' && view.timeline!=null && view.threshold!=null) return null
    if (key==='slider' && view.timeline!=null) return update({timeline:-1,clearThrough:true})
    if (key==='threshold'||key==='slider') return update({threshold:-1,clearMinimum:true})
    return update({distribution:-1})
  }
  return null
}

function visibleLabel(target,labels=[]) {
  const normalize=value=>value.trim().toLowerCase().replace(/\s*(?:→|->)\s*/g,' to ').replace(/\s+/g,' ')
  const name=normalize(target)
  const matches=labels.filter(label=>normalize(label)===name)
  return matches.length===1 ? matches[0] : null
}

function inspect(s,f,ctx) {
  if (!ctx.active) return null
  const command=s.replace(/^(?:please )?(?:show(?: me)?|let me see|display|inspect|open|expand|give me|pull up|look at) (?:the )?/i,'')
  if (/^(?:all|all the) (?:underlying |source |original )?(?:rows|records|data)$/i.test(command)) return {action:'records',all:true}
  const detail=command.match(/^(?:(?:two |both )?(?:extremes|extreme values|endpoints)|(?:shortest|smallest|lowest|min(?:imum)?) and (?:the )?(?:longest|largest|highest|max(?:imum)?))(?: (?:on|for|in|of|behind) (.+))?$/i)
  const rows=command.match(/^(?:(?:actual|individual|underlying|original|raw|source|contributing) )?(rows|records|data)(?: (?:on|for|in|of|behind) (.+))?$/i)
  const compare=command.match(/^compare (?:(?:(?:it|this|that)(?: one)? )?(?:to|with|against) )?(.+)$/i)
  const explain=s.match(/^why (?:did|does|has) (.+?) (?:moved? (?:up|down)|changed? (?:rank|position|places)|rise|fall|drop|jump|climb|switch places)(?: in the ranking)?$/i)
    || s.match(/^(?:explain|show me) (?:the )?change in rank for (.+)$/i)
  const specific=command.replace(/^(?:actual|individual|underlying|original|raw|source|contributing) /i,'')
  let action, target
  if (explain) [action,target]=['explain',explain[1]]
  else if (detail) [action,target]=['inspect',detail[1]]
  else if (rows) [action,target]=['records',rows[2]]
  else if (compare) [action,target]=['compare',compare[1]]
  else if (command!==s && /^all /i.test(command) && f.rows(command)) return {action:'records',all:true}
  else if (command!==s && f.rows(specific) && !/^(?:count|frequency)$/i.test(specific)) action='records'
  else if (command!==s && /^(?:this|that)(?: .+)?$/i.test(command)) [action,target]=['inspect',command]
  else return null
  const plan={action}
  if (detail) plan.detail='extremes'
  if (target) {
    const digit=target.match(/^(?:group |bar |number |#)([1-9]\d?|100)$/i)
    const ordinal=target.match(/^(?:the )?(first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth)(?: (.+))?$/i)
    const quoted=target.match(/^["“]([^"“”]{1,160})["”]$/)?.[1]
    const named=visibleLabel(quoted || target,ctx.labels) || quoted
    const reference=target.match(/^(?:this|that|these|those|it)(?: (.+))?$/i)
    if (digit) plan.rank=Number(digit[1])
    else if (ordinal && (!ordinal[2] || f.currentGroup(ordinal[2])))
      plan.rank='first second third fourth fifth sixth seventh eighth ninth tenth'.split(' ').indexOf(ordinal[1].toLowerCase())+1
    else if (named) plan.group=named
    else if (!reference || (reference[1] && !/^(?:one|two)$/i.test(reference[1]) && !f.currentGroup(reference[1]))) return null
    else if (!ctx.focus && !ctx.pinned) return reply('Point at a bar or select a group first.')
  }
  return plan
}

function validFilter(columns,column,op,value) {
  const type=columns.find(c=>c.index===column)?.type
  if (!type) return false
  if (op==='contains') return true
  if (type==='number') return Number.isFinite(number(value))
  if (type==='date') return Number.isFinite(dateValue(value))
  return op==='eq' || op==='ne'
}

function filters(s,f,ctx) {
  const request=s.match(/^(?:only (?:keep|include|show)|filter(?: by| to)?|where|keep|show(?: me)?(?: only)?) (.+)$/i)
  if (!request) return null
  const row=request[1].match(/^(.+?) (?:where|with) (.+)$/i)
  if (row && !f.rows(row[1])) return null
  const condition=(row?.[2] || request[1]).match(/^(.+?) (is not|is|equals?|contains|at least|at most|above|below|over|under|greater than|less than|>=|<=|!=|=|>|<) (.+)$/i)
  if (!condition) return null
  const column=f.column(condition[1])
  if (column==null) return null
  const op=({is:'eq',equals:'eq',equal:'eq','=':'eq','is not':'ne','!=':'ne',contains:'contains',
    'at least':'gte','>=':'gte','at most':'lte','<=':'lte',above:'gt',over:'gt','greater than':'gt','>':'gt',
    below:'lt',under:'lt','less than':'lt','<':'lt'})[condition[2].toLowerCase()]
  const raw=condition[3], quoted=raw.match(/^["“]([^"“”]+)["”]$/)
  if (!quoted && /\s|["“”]/.test(raw)) return null
  const value=quoted?.[1] || raw
  if (!validFilter(ctx.columns,column,op,value)) return null
  const existing=ctx.active ? (ctx.spec?.filters || []) : []
  if (existing.length>=12) return null
  return update({filters:[...existing,{column,op,value}]})
}

export function planLocal(text,context) {
  if (typeof text!=='string' || text.length>500 || !context?.columns?.length) return null
  const s=utterance(text)
  if (!s) return null
  if (!context.active && /^analy[sz]e (?:this|the (?:data|table|spreadsheet)|this (?:data|table|spreadsheet))$/i.test(s))
    return update(initialSpec(context))
  if (context.active) {
    if (/^(?:undo(?: that| this| the last change)?|go back one step)$/i.test(s)) return {action:'undo'}
    if (/^(?:redo(?: that| this)?|bring that back)$/i.test(s)) return {action:'redo'}
    if (/^(?:(?:go |take me |switch )?back to|show(?: me)?|open) (?:the )?(?:source (?:table|grid|file)|original (?:table|grid|file)|spreadsheet|grid|table)$/i.test(s)) return {action:'table'}
  }
  const f=fields(context)
  return inspect(s,f,context) || controls(s,f,context) || filters(s,f,context)
    || distribution(s,f,context) || ranking(s,f,context)
}

// With tracking off, the model receives only the user's instruction. Bind
// literal phrases here, where the private schema is available. A name has to
// be both present in the instruction and unambiguous in this sheet.
const literal=value=>value.normalize('NFKC').toLowerCase().trim().replace(/\s+/g,' ')
function mentioned(text,phrase) {
  if (typeof phrase!=='string' || !phrase.trim() || phrase.length>512) return false
  const name=literal(phrase)
  for (let i=text.indexOf(name);i!==-1;i=text.indexOf(name,i+1)) {
    if (!/[\p{L}\p{N}_]/u.test(text[i-1] || '') && !/[\p{L}\p{N}_]/u.test(text[i+name.length] || '')) return true
  }
  return false
}

export function resolveBlind(plan,context) {
  const clarify=()=>reply('Which columns should I use? Please give their names.')
  try { validatePlan(plan) } catch { return clarify() }
  if (plan.action==='workspace') return {action:'workspace'}
  if (plan.action==='reply') return typeof plan.reply==='string' && plan.reply.trim() ? reply(plan.reply.trim().slice(0,500)) : clarify()
  if (!context?.columns?.length || typeof context.text!=='string') return clarify()
  const text=literal(context.text), said=phrase=>mentioned(text,phrase)
  const f=fields({...context,selected:null})
  const result={...plan}
  delete result.reply
  if ('group' in plan && !said(plan.group)) return reply('Which group should I use?')
  if ('groupBy' in plan) {
    if (!Array.isArray(plan.groupBy) || plan.groupBy.length>3) return clarify()
    result.groupBy=[]
    for (const phrase of plan.groupBy) {
      const group=said(phrase) && f.groups(phrase)
      if (!group) return clarify()
      result.groupBy.push(...group)
    }
    if (result.groupBy.length>3 || new Set(result.groupBy).size!==result.groupBy.length) return clarify()
  }
  const measure=plan.measure ?? context.spec?.measure
  if ('measure' in plan && !['count','sum','avg','median','min','max','distinct'].includes(plan.measure)) return clarify()
  if ('measure' in plan && measure!=='count' && !('column' in plan)) return clarify()
  if ('column' in plan) {
    if (!said(plan.column) || !measure || measure==='count') return clarify()
    result.column=measure==='distinct' ? f.column(plan.column) : f.measurement(plan.column,measure==='min' || measure==='max')
    if (result.column==null) return clarify()
  }
  for (const key of ['distribution','variation','timeline','threshold']) {
    if (!(key in plan)) continue
    if (!said(plan[key])) return clarify()
    if (key==='timeline') result[key]=f.column(plan[key],'date')
    else if (key==='variation') result[key]=f.column(plan[key])
    else result[key]=f.measurement(plan[key],key==='distribution')
    if (result[key]==null) return clarify()
  }
  if ('filters' in plan) {
    if (!Array.isArray(plan.filters) || plan.filters.length>12) return clarify()
    result.filters=plan.filters.length ? (context.spec?.filters || []).map(filter=>({...filter})) : []
    for (const filter of plan.filters) {
      if (!said(filter?.column) || !said(filter.value) || !['eq','ne','gt','gte','lt','lte','contains'].includes(filter.op)) return clarify()
      const column=f.column(filter.column)
      if (!validFilter(context.columns,column,filter.op,filter.value)) return clarify()
      result.filters.push({column,op:filter.op,value:filter.value})
    }
    if (result.filters.length>12) return reply('Remove a filter before adding another.')
  }
  if ('direction' in plan && !['asc','desc'].includes(plan.direction)) return clarify()
  if ('limit' in plan && (!Number.isInteger(plan.limit) || plan.limit<1 || plan.limit>100)) return reply('How many groups should I show, from 1 to 100?')
  if ('exclude' in plan && (typeof plan.exclude!=='boolean' || (plan.exclude && (result.variation ?? context.spec?.variation)==null))) return clarify()
  if ('minimum' in plan && (!Number.isFinite(plan.minimum) || (result.threshold ?? context.spec?.threshold)==null)) return clarify()
  if ('through' in plan && (typeof plan.through!=='string' || month(plan.through)!==plan.through ||
      (result.timeline ?? context.spec?.timeline)==null)) return clarify()
  if (plan.action==='update' && Object.keys(result).length===1) return clarify()
  return result
}
