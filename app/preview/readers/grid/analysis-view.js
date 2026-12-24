import {button, el, inline, label, measure, name, number} from './analysis-view-common.js'
import {createControls} from './analysis-view-controls.js'
import {createEvidence} from './analysis-view-records.js'
import {isDirectionalPair} from './analysis-local.js'

const svgNS='http://www.w3.org/2000/svg'
const motion=()=>document.body.dataset.motion!=='off' &&
  (document.body.dataset.motion==='full' || !matchMedia('(prefers-reduced-motion: reduce)').matches)
const percent=x=>x*100+'%'
const scale=([min,max],value)=>min===max ? .5 : (value-min)/(max-min)

function grouping(spec,columns) {
  const fields=spec.groupBy.map(i=>columns[i])
  const names=fields.map(name)
  const pair=names.length===2 && isDirectionalPair(...names)
  const full=names.join(pair?' → ':' / ')
  if (pair) {
    // Keep direction visible while avoiding repeated identifier suffixes.
    // For example, "source city ID → target city ID" is a city pair.
    const [left,right]=names.map(n=>n.split(' '))
    const suffix=left.slice(1).join(' ')
    if (suffix && suffix===right.slice(1).join(' ')) {
      const common=suffix.replace(/ ID$/,'')
      return {full,caption:left[0]+' → '+right[0],text:common+' pair'}
    }
  }
  return {full,caption:full,text:fields.map(inline).join(pair?' → ':' / ')}
}

// One path per group, even for very dense plots. Vector-effect keeps dot
// diameters constant while the normalized plot stretches to fit the window.
function distribution() {
  const node=el('plot')
  const svg=document.createElementNS(svgNS,'svg')
  svg.setAttribute('viewBox','0 0 1000 36')
  svg.setAttribute('preserveAspectRatio','none')
  svg.setAttribute('aria-hidden','true')
  const dots=document.createElementNS(svgNS,'path')
  dots.setAttribute('vector-effect','non-scaling-stroke')
  svg.append(dots)
  const repeated=el('repeat')
  node.append(svg,repeated)
  let drawn
  function draw(path) {
    if (path===drawn) return
    drawn=path
    if (path) dots.setAttribute('d',path)
    else dots.removeAttribute('d')
  }

  function update(group,range) {
    const single=group.distinct===1
    repeated.hidden=!single || group.observations===1
    node.classList.toggle('av-missing',!group.observations)
    if (!range || !group.observations) {
      draw(null)
      return
    }
    const x=value=>scale(range,value)
    if (single) {
      const at=x(group.min)
      draw('M'+(at*1000)+' 18h.01')
      repeated.textContent='×'+number(group.observations)
      repeated.style.left=percent(at)
      repeated.classList.toggle('av-before',at>.78)
      return
    }
    const seen=new Uint16Array(50)
    const lanes=[18,10,26,3,33]
    const path=[]
    for (const point of group.points) {
      const at=x(point.value)
      const index=Math.min(49,Math.floor(50*at))
      path.push('M'+Math.round(at*1000)+' '+lanes[seen[index]++%lanes.length]+'h.01')
    }
    draw(path.join(''))
  }
  return {node,update}
}

function row(id,actions,select) {
  const node=button('row',null,event=>select(id,event.shiftKey))
  const identity=el('identity')
  const graph=el('graph')
  const bar=el('bar')
  const fill=el('fill')
  const value=el('value')
  const total=el('total')
  const breakdown=el('breakdown')
  value.append(total,breakdown)
  bar.append(fill)
  graph.append(bar,value)
  let plot
  node.append(identity,graph)
  let animation
  return {
    node,bar,
    update(group,state) {
      const {spec,domain,metric,amount,field,range}=state
      const n=number(group.value,amount)
      const at=scale(domain,group.value??0)
      const zero=amount?.type==='date'?at:scale(domain,0)
      const ratio=Math.abs(at-zero)
      bar.style.setProperty('--zero',percent(zero))
      fill.style.left=percent(Math.min(at,zero))
      fill.style.width=percent(ratio)
      fill.hidden=group.value==null || (!ratio && amount?.type!=='date')
      if (identity.textContent!==group.label) identity.textContent=group.label
      if (total.textContent!==n) total.textContent=n
      breakdown.hidden=spec.measure!=='sum' || !group.valid
      if (!breakdown.hidden) {
        breakdown.textContent=group.uniform && group.valid>1?number(group.valid)+' × '+number(group.value/group.valid,amount)
          :number(group.valid)+(group.valid===1?' record':' records')
      }
      const parts=[group.label,metric+' '+n]
      if (spec.measure!=='count') parts.push(number(group.count)+' records')
      if (field) {
        if (!plot) {
          plot=distribution()
          node.append(plot.node)
        }
        plot.update(group,range)
        const limits=number(group.min,field)+(group.min===group.max?'':' – '+number(group.max,field))
        parts.push(name(field)+' '+limits,number(group.distinct)+' distinct')
      } else if (plot) {
        plot.node.remove()
        plot=null
      }
      const text=parts.join(' · ')
      label(node,actions.key(id),text)
      node.title=text
    },
    resize(original,width) {
      const transition={duration:240,easing:'cubic-bezier(.22,.72,.20,1)'}
      bar.animate([{transform:'scaleX('+original/width+')'},{transform:'none'}],transition)
      value.animate([{transform:'translateX('+(original-width)+'px)'},{transform:'none'}],transition)
    },
    stop() { animation?.cancel() },
    move(offset) {
      if (Math.abs(offset)<1 || Math.abs(offset)>innerHeight) return
      animation=node.animate([{transform:'translateY('+offset+'px)'},{transform:'translateY(0)'}],
        {duration:230,easing:'cubic-bezier(.22,.72,.20,1)'})
    }
  }
}

export function createAnalysisView(root,schema,actions) {
  const {columns}=schema
  const canvas=el('canvas')
  const controls=createControls(canvas,schema,actions)
  const evidence=createEvidence(columns,actions)
  const heading=el('heading')
  const title=el('title',null,'h1')
  const scope=el('scope')
  scope.setAttribute('role','status')
  const headline=el('headline')
  headline.append(title,scope)
  const tools=el('tools')
  let current,selection,focus,pending,previous
  const records=button('records','Source rows',()=>actions.select(null,selection.detail && !selection.pins.length?null:'records'))
  label(records,'analysis:records','View matching source rows')
  tools.append(records,controls.adjust)
  heading.append(headline,tools)
  const chart=el('chart')
  const header=el('header')
  const names=el('names')
  const order=button('order',null,()=>actions.patch({direction:current.direction==='desc'?'asc':'desc'}))
  const caption=el('metric')
  const arrow=el('arrow')
  order.append(caption,arrow)
  const axis=el('axis')
  const fieldName=el('field-name')
  const ends=el('ends')
  axis.append(fieldName,ends)
  header.append(names,order,axis)
  const rows=el('rows')
  const empty=el('empty')
  const notes=el('notes')
  chart.append(header,rows,empty)
  canvas.append(heading,controls.node,chart,notes)
  root.replaceChildren(canvas)
  const items=new Map()
  let sequence=[]

  function select(id,shift) {
    const add=shift || evidence.compare()
    if (selection.pins.includes(id) && !add) return actions.select(null,null)
    const detail=add && selection.detail ? selection.detail : current.distribution!=null?'extremes':'records'
    actions.select(id,detail,add)
  }

  function update(spec,result,ui) {
    const {groups,total,groupCount,range}=result
    const orderIds=groups.map(g=>g.id)
    const reordered=sequence.length!==orderIds.length || orderIds.some((id,i)=>id!==sequence[i])
    const animating=motion() && !canvas.matches(':has(.av-track:active)')
    const resizing=animating && current && (current.distribution==null)!==(spec.distribution==null)
    const initialWidth=resizing && items.get(sequence[0])?.bar.offsetWidth
    const before=new Map()
    if (animating && reordered) {
      for (const [id,item] of items) {
        const rect=item.node.getBoundingClientRect()
        if (rect.bottom>0 && rect.top<innerHeight) before.set(id,rect.top)
      }
    }
    if (reordered || !animating) for (const item of items.values()) item.stop()
    const opened=ui.detail && (!selection || selection.detail!==ui.detail || selection.pins.join()!==ui.pins.join())
    sequence=orderIds
    current=spec
    selection=ui
    const noun=schema.noun
    const metric=spec.measure==='count' && noun ? noun.plural[0].toUpperCase()+noun.plural.slice(1) : measure(spec,columns)
    const by=grouping(spec,columns)
    const field=columns[spec.distribution]
    const amount=spec.measure==='distinct'?null:columns[spec.column]
    title.textContent=metric+(by.text?' by '+by.text:'')
    title.title=metric+(by.full?' by '+by.full:'')
    const summary=[number(total)+' '+(total===1 ? noun?.one || 'record' : noun?.plural || 'records')]
    if (by.full && groupCount) {
      const count=number(groupCount)+(groupCount===1?' group':' groups')
      summary.push(groups.length<groupCount?number(groups.length)+' of '+count:count)
    }
    scope.textContent=summary.join('   ·   ')
    records.setAttribute('aria-expanded',ui.detail==='records' && !ui.pins.length)
    controls.update(spec,result,ui)
    chart.classList.toggle('av-split',!!field)
    chart.classList.toggle('av-calendar',amount?.type==='date')
    chart.classList.toggle('av-still',!animating)
    names.textContent=by.caption || 'Group'
    names.title=by.full
    caption.textContent=metric
    arrow.textContent=spec.direction==='desc'?'↓':'↑'
    order.title=metric+' · '+(spec.direction==='desc'?'Largest first':'Smallest first')
    label(order,'analysis:order',order.title)
    axis.hidden=!field
    if (field) {
      fieldName.textContent=name(field)
      ends.textContent=range?number(range[0],field)+(range[1]===range[0]?'':' – '+number(range[1],field)):''
      axis.title=fieldName.textContent+' '+ends.textContent
    }
    const values=groups.map(g=>g.value).filter(Number.isFinite)
    if (amount?.type!=='date' || !values.length) values.push(0)
    const domain=[Math.min(...values),Math.max(...values)]
    const state={spec,domain,metric,amount,field,range}
    chart.classList.toggle('av-diverging',domain[0]<0)
    const orderSet=new Set(orderIds)
    for (const [id,item] of items) {
      if (!orderSet.has(id)) {
        item.node.remove()
        items.delete(id)
      }
    }
    const after=orderIds.find(id=>ui.pins.includes(id))
    evidence.update(spec,result,ui)
    if (!ui.detail) evidence.node.remove()
    let cursor=rows.firstElementChild
    function place(node) {
      if (node!==cursor) {
        if (rows.moveBefore && node.parentNode===rows) rows.moveBefore(node,cursor)
        else rows.insertBefore(node,cursor)
      }
      cursor=node.nextElementSibling
    }
    if (ui.detail && !after) place(evidence.node)
    for (const group of groups) {
      const id=group.id
      if (!items.has(id)) items.set(id,row(id,actions,select))
      const item=items.get(id)
      if (previous!==result) item.update(group,state)
      item.node.setAttribute('aria-expanded',ui.pins.includes(id))
      item.node.classList.toggle('av-gaze',id===focus)
      place(item.node)
      if (ui.detail && after===id) place(evidence.node)
    }
    previous=result
    chart.classList.toggle('av-looking',items.has(focus))
    empty.hidden=!!groups.length
    if (!empty.hidden) empty.textContent=result.excluded?'All matching groups are set aside. Switch off the rule to see them.':'No matching records. Try a different filter.'
    const warnings=[...result.warnings]
    if (field && groups.some(g=>g.observations>g.points.length)) {
      warnings.push('Dense plots show a sample and both extremes. The totals use all matching records.')
    }
    notes.textContent=warnings.join(' ')
    // Read geometry together, then animate only visible marks. On a wide
    // table, changing the plot must not animate 100 offscreen rows.
    if (before.size || initialWidth) {
      const width=items.get(orderIds[0])?.bar.offsetWidth
      const positions=[]
      for (const [id,item] of items) {
        if (!before.has(id) && !initialWidth) continue
        const rect=item.node.getBoundingClientRect()
        if (rect.top<innerHeight && rect.bottom>0) positions.push({item,delta:(before.get(id)??rect.top)-rect.top})
      }
      for (const {item,delta} of positions) {
        item.move(delta)
        if (initialWidth && width && initialWidth!==width) item.resize(initialWidth,width)
      }
    }
    if (opened) evidence.node.scrollIntoView({block:'nearest',inline:'nearest'})
  }

  function highlight(id) {
    if (focus===id) return
    items.get(focus)?.node.classList.remove('av-gaze')
    items.get(id)?.node.classList.add('av-gaze')
    chart.classList.toggle('av-looking',items.has(id))
    focus=id
  }

  function busy(on,id=null) {
    pending?.classList.remove('av-pending')
    pending=on?(items.get(id)?.node || heading):null
    pending?.classList.add('av-pending')
    canvas.setAttribute('aria-busy',!!on)
  }

  return {update,highlight,busy,destroy() {
    evidence.destroy()
    canvas.remove()
    items.clear()
  }}
}
