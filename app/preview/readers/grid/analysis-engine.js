// A closed vocabulary over a single immutable reader sheet. Queries use
// column positions and logical row numbers. Neither code nor paths cross the
// worker boundary. Reusing a prepared column makes a drag independent of CSV
// parsing, date normalization, and workbook cell formatting.
import {display} from './data.js'
import {dateValue, number, profile, textValue} from './analysis-values.js'
import {isDirectionalPair} from './analysis-local.js'

function integer(n,low,high,label) {
  if (!Number.isInteger(n) || n<low || n>high) throw Error('Choose '+label+' between '+low+' and '+high+'.')
  return n
}

function normalize(input, columns) {
  const field=(index,type)=>{
    if (!Number.isInteger(index) || !columns[index]) throw Error('Choose a column in the current table.')
    const {type:actual,name}=columns[index]
    if (type && actual!==type && !(type==='measure' && actual!=='text'))
      throw Error(name+' needs '+(type==='date'?'dates':'numeric values')+' for this operation.')
    return index
  }
  const opt=(i,type)=>i==null?null:field(i,type)
  const {groupBy=[],direction='desc',limit=8,measure='count',exclude=false,filters=[],
    through=null,minimum=null}=input || {}
  if (!Array.isArray(groupBy) || groupBy.length>3 || new Set(groupBy).size!==groupBy.length)
    throw Error('Group by up to three different columns.')
  groupBy.forEach(c=>field(c))
  if (!['count','distinct','sum','avg','min','max','median'].includes(measure)) throw Error('Unknown measure.')
  if (direction!=='asc' && direction!=='desc') throw Error('Choose ascending or descending order.')
  integer(limit,1,100,'a group limit')
  const kind=measure==='distinct'?null:measure==='min'||measure==='max'?'measure':'number'
  const column=measure==='count'?null:field(input?.column,kind)
  const distribution=opt(input?.distribution,'measure')
  const variation=opt(input?.variation)
  const timeline=opt(input?.timeline,'date')
  const threshold=opt(input?.threshold,'number')
  if (typeof exclude!=='boolean' || (exclude && variation===null)) throw Error('Choose a field to check for variation.')
  if (through!==null && (timeline===null || typeof through!=='string' || !/^[1-9]\d{3}-(0[1-9]|1[0-2])$/.test(through)))
    throw Error('Choose a valid month and date column.')
  if (minimum!==null && (threshold===null || !Number.isFinite(minimum))) throw Error('Choose a numeric column and minimum.')
  if (!Array.isArray(filters) || filters.length>12) throw Error('Use up to 12 filters.')
  const tests=filters.map(f=>{
    const index=field(f?.column)
    if (!['eq','ne','gt','gte','lt','lte','contains'].includes(f.op) || typeof f.value!=='string' || f.value.length>2048)
      throw Error('Check the field, comparison and value of the filter.')
    return {column:index,op:f.op,value:f.value}
  })
  return {groupBy,measure,column,direction,limit,distribution,variation,exclude,timeline,through,threshold,minimum,filters:tests}
}

const present=v=>v!=='' && v!=null && v===v
const trim=(text,n=160)=>text.length>n ? text.slice(0,n-1).replace(/[\uD800-\uDBFF]$/,'')+'…' : text

// Filter masks and slider domains are independent of both moving cutoffs.
// Compute them once so a scrub never parses text or formats dates.
function domain(mask,tests,timeline,threshold) {
  const include=tests.length?new Uint8Array(mask.length):mask
  const days=new Set()
  let lower=Infinity, upper=-Infinity, invalidDates=0, invalidThreshold=0
  let scale=1
  outer: for (let i=0;i<mask.length;i++) {
    if (!mask[i]) continue
    for (const test of tests) if (!test(i)) continue outer
    include[i]=1
    if (timeline) {
      if (Number.isFinite(timeline[i])) days.add(Math.floor(timeline[i]/86400000))
      else invalidDates++
    }
    if (threshold) {
      if (Number.isFinite(threshold[i])) {
        // A slider over whole counts should not invent fractional counts.
        // Determine precision with the bounds, once per filtered domain.
        while (scale<=10000 && Math.abs(threshold[i]*scale-Math.round(threshold[i]*scale))>1e-7) scale*=10
        if (threshold[i]<lower) lower=threshold[i]
        if (threshold[i]>upper) upper=threshold[i]
      } else invalidThreshold++
    }
  }
  const months=new Set()
  for (const day of days) months.add(new Date(day*86400000).toISOString().slice(0,7))
  return {mask:include,months:[...months].sort(),bounds:lower===Infinity?null:[lower,upper],
    step:scale<=10000?1/scale:null,invalidDates,invalidThreshold}
}

// Keep the reader's address space, including sparse worksheet offsets and
// blank lines. Removing empty rows must never renumber a source reference.
function indexSheet(sheet,offset,schema) {
  const {columns,rows}=schema
  const mask=new Uint8Array(rows)
  let empty=0, indexed=false, cache=new Map(), last, filtered, controls
  function prepare(s,stableControls) {
    const needed=new Map()
    function load(c,exact=false) {
      if (c==null) return
      const type=exact?'text':columns[c].type
      const key=c+type
      if (!needed.has(key)) {
        const convert=type==='number'?number:type==='date'?dateValue:textValue
        const values=cache.get(key) || (type==='text'?new Array(rows):new Float64Array(rows))
        needed.set(key,{c,type,key,values,convert})
      }
      return needed.get(key).values
    }
    const keys=s.groupBy.map(c=>load(c,true))
    const source={keys,measure:load(s.column),distribution:load(s.distribution),variation:load(s.variation),
      timeline:load(s.timeline),threshold:load(s.threshold)}
    const tests=s.filters.map(f=>{
      const useText=f.op==='contains' || columns[f.column].type==='text' ||
        (!f.value.trim() && (f.op==='eq' || f.op==='ne'))
      const values=load(f.column,useText)
      const target=useText ? f.value.toLowerCase() : columns[f.column].type==='date' ? dateValue(f.value) : number(f.value)
      if (!useText && !Number.isFinite(target)) throw Error('Check the filter value for '+columns[f.column].name+'.')
      const op=f.op
      return i=>{
        const v=useText?values[i].toLowerCase():values[i]
        if (!useText && !Number.isFinite(v)) return false
        if (op==='contains') return v.includes(target)
        if (op==='eq') return v===target
        if (op==='ne') return v!==target
        if (op==='gt') return v>target
        if (op==='gte') return v>=target
        return op==='lt'?v<target:v<=target
      }
    })
    const missing=[...needed.values()].filter(f=>!cache.has(f.key))
    if (!indexed || missing.length) {
      const left=indexed ? Math.min(...missing.map(f=>f.c)) : 0
      const right=indexed ? Math.max(...missing.map(f=>f.c))+1 : columns.length
      for (let i=0;i<rows;i++) {
        const row=sheet.read(i+offset,left,right)
        if (!indexed) mask[i]=row.some(cell=>!!display(cell).trim())?1:0
        if (mask[i]) for (const f of missing) f.values[i]=f.convert(row[f.c-left])
      }
      if (!indexed) {
        for (let i=0;i<rows;i++) empty+=1-mask[i]
        indexed=true
      }
      for (const f of missing) cache.set(f.key,f.values)
    }
    // Bound caches between queries, retaining all active fields.
    if (missing.length && cache.size>Math.max(needed.size,Math.min(40,Math.floor(8000000/Math.max(1,rows))))) {
      cache=new Map([...needed.values()].map(f=>[f.key,f.values]))
    }
    const grouping=s.groupBy.join(',')
    if (last?.grouping!==grouping) {
      // Build before filters so IDs follow a value through changing cutoffs,
      // ties, ordering and re-ranks. Never put a data value into a DOM id.
      const map=new Map(), group=new Uint32Array(rows), first=[]
      if (!keys.length) first.push(0)
      else for (let i=0;i<rows;i++) {
        if (!mask[i]) continue
        const key=keys.length===1?keys[0][i]:JSON.stringify(keys.map(vals=>vals[i]))
        let id=map.get(key)
        if (id===undefined) {
          id=first.length
          first.push(i)
          map.set(key,id)
        }
        group[i]=id
      }
      last={grouping,group,first}
    }
    let context={mask,months:[],bounds:null}
    if (tests.length || source.timeline || source.threshold) {
      const key=JSON.stringify([s.filters,s.timeline,s.threshold])
      if (filtered?.key!==key) filtered={key,...domain(mask,tests,source.timeline,source.threshold)}
      context=filtered
      // A text filter can leave only one month, or no rows. Keep the full
      // domain of each independent slider so the user can change it again.
      if (stableControls && tests.length && (source.timeline || source.threshold)) {
        const fields=JSON.stringify([s.timeline,s.threshold])
        if (controls?.fields!==fields) {
          const {months,bounds,step}=domain(mask,[],source.timeline,source.threshold)
          controls={fields,months,bounds,step}
        }
        context={...filtered,...controls}
      }
    }
    return {...source,...last,...context,empty}
  }
  return prepare
}

function evaluate(sheet,offset,schema,s,source) {
  const {columns,rows}=schema
  const {keys,mask,measure,distribution,variation,timeline,threshold,group,first}=source
  const n=first.length
  const eligible=new Uint8Array(rows)
  const count=new Uint32Array(n)
  const changes=variation?new Uint8Array(n):null
  const initial=variation?new Array(n):null
  const cutoff=s.through?Date.UTC(Number(s.through.slice(0,4)),Number(s.through.slice(5)),1):Infinity
  let total=0, varied=0, excluded=0, missingVariation=0
  for (let i=0;i<rows;i++) {
    if (!mask[i]) continue
    if (s.through && !(timeline[i]<cutoff)) continue
    if (s.minimum!==null && !(threshold[i]>=s.minimum)) continue
    const g=group[i]
    eligible[i]=1
    count[g]++
    if (variation && !present(variation[i])) missingVariation++
    else if (variation && !changes[g]) {
      if (initial[g]===undefined) initial[g]=variation[i]
      else if (variation[i]!==initial[g]) {
        changes[g]=1
        varied++
      }
    }
  }
  const metric=s.measure
  const score=measure?new Float64Array(n):count
  const valid=measure?new Uint32Array(n):count
  const isSum=metric==='sum' || metric==='avg'
  const correction=isSum?new Float64Array(n):null
  const buckets=metric==='distinct'||metric==='median'?new Map():null
  const firstValid=metric==='sum'||metric==='distinct'?new Uint32Array(n):null
  const observations=distribution?new Uint32Array(n):null
  let skipped=0, absent=0, min=Infinity, max=-Infinity, startRow=0, endRow=0
  for (let i=0;i<rows;i++) {
    if (!eligible[i]) continue
    const g=group[i]
    if (s.exclude && changes[g]) {
      eligible[i]=0
      excluded++
      continue
    }
    total++
    if (distribution) {
      const x=distribution[i]
      if (!Number.isFinite(x)) absent++
      else {
        observations[g]++
        if (x<min) min=x
        if (x>max) max=x
      }
    }
    if (!measure) continue
    const v=measure[i]
    if (!present(v)) { skipped++; continue }
    if (!keys.length) {
      endRow=i+offset+1
      if (!startRow) startRow=endRow
    }
    valid[g]++
    if (firstValid && valid[g]===1) firstValid[g]=i+1
    if (isSum) {
      if (firstValid?.[g] && measure[firstValid[g]-1]!==v) firstValid[g]=0
      // Neumaier summation keeps small addends when values span many orders.
      const a=score[g], next=a+v
      correction[g]+=Math.abs(a)>=Math.abs(v)?(a-next)+v:(v-next)+a
      score[g]=next
    } else if (metric==='min' || metric==='max') {
      if (valid[g]===1 || (metric==='min'?v<score[g]:v>score[g])) score[g]=v
    } else if (valid[g]===1) {
      // One unique value needs no additional per-group array or Set.
      score[g]=metric==='median'?v:1
    } else {
      let b=buckets.get(g)
      if (!b) {
        b=metric==='median'?[score[g]]:new Set([measure[firstValid[g]-1]])
        buckets.set(g,b)
      }
      if (metric==='median') b.push(v)
      else b.add(v)
    }
  }
  const top=[]
  const sign=s.direction==='desc'?-1:1
  function compare(a,b) {
    if (!!valid[a]!==!!valid[b]) return valid[a]?-1:1
    const diff=sign*(score[a]-score[b])
    if (diff) return diff
    for (const k of keys) {
      const x=k[first[a]],y=k[first[b]]
      if (x!==y) return x<y?-1:1
    }
    return a-b
  }
  let groupCount=0, singletons=0
  for (let g=0;g<n;g++) {
    if (!count[g] || s.exclude && changes[g]) continue
    groupCount++
    if (variation && count[g]===1) singletons++
    if (isSum && valid[g]) {
      const sum=score[g]+correction[g]
      if (!Number.isFinite(sum) || Math.abs(sum)>Number.MAX_SAFE_INTEGER) throw Error('The total exceeds safe numeric precision.')
      score[g]=metric==='avg'?sum/valid[g]:sum
    } else if (valid[g]>1 && metric==='distinct') score[g]=buckets.get(g).size
    else if (valid[g]>1 && metric==='median') {
      const b=buckets.get(g).sort((a,b)=>a-b),m=b.length>>1
      score[g]=b.length%2?b[m]:(b[m-1]+b[m])/2
    }
    if (top.length>=s.limit && compare(g,top.at(-1))>=0) continue
    let at=top.length
    while (at && compare(g,top[at-1])<0) at--
    top.splice(at,0,g)
    if (top.length>s.limit) top.pop()
  }
  const separator=keys.length===2 && isDirectionalPair(...s.groupBy.map(i=>columns[i].name))?' → ':' / '
  const id=g=>'g:'+source.grouping+':'+(first[g]+offset+1)
  const groups=top.map(g=>{
    const values=keys.map(k=>trim(k[first[g]]) || '(blank)')
    return {id:id(g),keys:values,label:values.join(separator) || 'All rows',count:count[g],
      uniform:metric==='sum' && !!firstValid[g],
      value:valid[g]?score[g]:null,valid:valid[g],min:null,max:null,distinct:0,observations:0,points:[]}
  })
  if (distribution) {
    const states=new Map(top.map((g,j)=>[g,{item:groups[j],seen:new Set()}]))
    for (let i=0;i<rows;i++) {
      if (!eligible[i] || !Number.isFinite(distribution[i])) continue
      const state=states.get(group[i])
      if (!state) continue
      const {item,seen}=state
      const value=distribution[i],row=i+offset+1
      seen.add(value)
      item.observations++
      if (item.min===null || value<item.min) { item.min=value; state.low=row }
      if (item.max===null || value>=item.max) { item.max=value; state.high=row }
      // Evenly sample in source order. Reserve two places for the exact
      // extremes. No sampling is used for the statistics or drill-down.
      const size=observations[group[i]]
      if (size<=256 || (item.observations*254)%size<254) item.points.push({row,value})
    }
    for (const {item,seen,low,high} of states.values()) {
      item.distinct=seen.size
      if (item.observations>256) {
        // Match the exact rows returned by records({extremes:true}), even
        // when multiple records have the same value.
        if (!item.points.some(v=>v.row===low)) item.points.push({row:low,value:item.min})
        if (!item.points.some(v=>v.row===high)) item.points.push({row:high,value:item.max})
        item.points.sort((a,b)=>a.row-b.row)
      }
    }
  }
  const warnings=[]
  if (singletons) warnings.push('Variation cannot be checked in '+singletons+(singletons===1?' group':' groups')+' with only one record.')
  if (source.empty) warnings.push(source.empty+' empty '+(source.empty===1?'row':'rows')+' skipped.')
  const values=n=>n+(n===1?' value':' values')
  if (skipped) warnings.push(values(skipped)+' missing or invalid in '+columns[s.column].name+'.')
  if (absent && s.distribution!==s.column) warnings.push(values(absent)+' unavailable for the distribution.')
  if (missingVariation && s.variation!==s.distribution && s.variation!==s.column)
    warnings.push(values(missingVariation)+' unavailable for the variation check.')
  if (source.invalidDates) warnings.push(values(source.invalidDates)+' unavailable for the timeline.')
  if (source.invalidThreshold) warnings.push(values(source.invalidThreshold)+' unavailable for the threshold.')
  const result={groups,total,groupCount,excluded,varied,range:min===Infinity?null:[min,max],
    months:source.months,bounds:source.bounds,step:source.step,warnings}
  if (startRow && endRow-startRow+1===valid[0]) result.sourceRange=[startRow,endRow]
  function records({groupId=null,offset:start=0,limit=40,extremes=false,columns:projection}) {
    integer(start,0,Number.MAX_SAFE_INTEGER,'an offset')
    integer(limit,1,200,'a record limit')
    if (projection==null) projection=columns.map(c=>c.index)
    if (!Array.isArray(projection) || !projection.length || projection.length>columns.length ||
        new Set(projection).size!==projection.length) throw Error('Choose columns to display.')
    projection.forEach(c=>integer(c,0,columns.length-1,'a column'))
    if (typeof extremes!=='boolean') throw Error('Choose records or extremes.')
    const compareColumn=extremes && (distribution || measure)
    if (projection.length*(compareColumn?2:limit)>65536) throw Error('Choose fewer columns or rows per page.')
    const left=Math.min(...projection),right=Math.max(...projection)+1
    let wanted=-1
    if (groupId!==null) {
      const row=typeof groupId==='string'?Number(groupId.slice(groupId.lastIndexOf(':')+1)):NaN
      wanted=group[row-offset-1]
      if (wanted===undefined || id(wanted)!==groupId) throw Error('This group is no longer available.')
    }
    const indices=[]
    let matched=0,low=-1,high=-1
    for (let i=0;i<rows;i++) {
      if (!eligible[i] || (wanted>=0 && group[i]!==wanted)) continue
      matched++
      if (compareColumn) {
        if (!present(compareColumn[i])) continue
        if (low<0 || compareColumn[i]<compareColumn[low]) low=i
        if (high<0 || compareColumn[i]>=compareColumn[high]) high=i
      } else if (matched>start && indices.length<limit) indices.push(i)
    }
    if (compareColumn && low>=0) {
      indices.push(low)
      if (low!==high) indices.push(high)
    }
    const details=indices.map(i=>{
      const cells=sheet.read(i+offset,left,right)
      return {row:i+offset+1,values:projection.map(j=>trim(display(cells[j-left]),256))}
    })
    return {total:matched,rows:details,columns:projection,offset:start,limit}
  }
  return {result,records}
}

export function createAnalysis(sheet,header) {
  const canChangeHeader=sheet.headers==null
  const {offset,schema,note}=profile(sheet,typeof header==='boolean' ? header : undefined)
  schema.canChangeHeader=canChangeHeader
  schema.uncertain=!!note
  const prepare=indexSheet(sheet,offset,schema)
  let previous,key
  return request=>{
    if (request.op==='schema') return schema
    if (request.op!=='query' && request.op!=='records') throw Error('Unknown analysis action.')
    const spec=normalize(request.spec,schema.columns)
    const stableControls=request.stableControls===true
    const signature=JSON.stringify([spec,stableControls])
    if (signature!==key) {
      previous=evaluate(sheet,offset,schema,spec,prepare(spec,stableControls))
      if (note) previous.result.warnings.unshift(note)
      key=signature
    }
    return request.op==='records'?previous.records(request):previous.result
  }
}
