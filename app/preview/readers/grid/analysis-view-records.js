import {button, el, label, measure, name, number} from './analysis-view-common.js'

// Keep the evidence in the chart. Source row numbers always include the header
// and refer to the original sheet, even after ranking, filtering and paging.
export function createEvidence(columns,actions) {
  const node=el('evidence')
  let generation=0
  let state
  let current=''
  let comparing=false
  const offsets=new Map()
  const pageSize=8

  function actionsFor(id,group,other,mode) {
    const controls=el('tools')
    if (group && state.spec.distribution!=null && !other) {
      const show=mode==='records'?'Extremes':'All '+number(group.count)+' records'
      controls.append(button('link',show,()=>actions.select(id,mode==='records'?'extremes':'records')))
    }
    if (group && !other) {
      const compare=button('link','Compare',()=>{
        comparing=!comparing
        compare.textContent=comparing?'Choose a second group…':'Compare'
        compare.setAttribute('aria-pressed',comparing)
      })
      controls.append(compare)
    }
    controls.append(button('link',other?'Remove':'Close',()=>other?actions.select(other,state.ui.detail):actions.select(null,null)))
    return controls
  }

  function table(records,indices,focus) {
    const scroller=el('scroller')
    const grid=el('table',null,'table')
    const header=grid.createTHead().insertRow()
    header.append(el('row-number','Row','th'))
    for (const index of indices) {
      const cell=el('field',name(columns[index]),'th')
      cell.title=columns[index].name
      header.append(cell)
    }
    const body=grid.createTBody()
    for (const record of records) {
      const row=body.insertRow()
      const cell=el('row-number',null,'th')
      cell.scope='row'
      const jump=button('jump',record.row+' ↗',()=>actions.jump(record.row,focus))
      jump.title='Go to row '+record.row+' in the source'
      cell.append(label(jump,'analysis:row:'+record.row,jump.title))
      row.append(cell)
      for (let i=0;i<indices.length;i++) {
        const index=indices[i], value=record.values[i]??''
        const cell=el(index===focus?'key-cell':'cell',value,'td')
        cell.title=value
        cell.dataset.gazeKey='analysis:cell:'+record.row+':'+index
        cell.dataset.gazeLabel='Row '+record.row+' · '+columns[index].name
        row.append(cell)
      }
    }
    scroller.append(grid)
    return scroller
  }

  async function page(container,id,extremes,token) {
    const {spec}=state
    const focus=spec.distribution??spec.column??spec.groupBy[0]??0
    const limit=extremes?8:24
    const indices=[...new Set([focus,spec.column,0,...spec.groupBy,spec.timeline,spec.threshold,spec.variation,
      ...columns.slice(0,limit).map(c=>c.index)].filter(i=>i!=null))].slice(0,limit)
    const offset=offsets.get(id)||0
    try {
      const result=await actions.records({...(id?{groupId:id}:{}),offset,limit:pageSize,extremes,columns:indices})
      if (token!==generation || !node.contains(container)) return
      container.style.minHeight=''
      if (!result.rows.length) {
        container.replaceChildren(el('quiet',extremes?'No values to compare.':'No matching records.'))
        return
      }
      container.replaceChildren(table(result.rows,result.columns||indices,focus))
      if (!extremes && result.total>pageSize) {
        const pager=el('tools')
        const navigate=next=>{
          offsets.set(id,next)
          redraw()
        }
        const prev=button('link','Previous',()=>navigate(offset-pageSize))
        const next=button('link','Next',()=>navigate(offset+pageSize))
        prev.disabled=offset===0
        next.disabled=offset+pageSize>=result.total
        pager.append(prev,el('quiet',number(offset+1)+'–'+number(offset+result.rows.length)+' of '+number(result.total)),next)
        container.append(pager)
      }
      if (columns.length>indices.length) container.append(el('quiet',indices.length+' of '+number(columns.length)+' fields. Open a row to see all fields.'))
    } catch (error) {
      if (token===generation) container.replaceChildren(el('quiet',error.message))
    }
  }

  function redraw() {
    const {spec,result,ui}=state
    const token=++generation
    comparing=false
    node.replaceChildren()
    const ids=ui.pins.length ? ui.pins : [null]
    node.classList.toggle('av-pair',ids.length>1)
    for (const id of ids) {
      const group=id?result.groups.find(g=>g.id===id):null
      const pane=el('selection')
      const title=el('inline')
      const caption=el('caption',id?(group?.label || 'Outside this ranking'):'Matching records')
      if (group) label(caption,actions.key(id),group.label)
      title.append(caption,actionsFor(id,group,ids.find(other=>other!==id),ui.detail))
      pane.append(title)
      node.append(pane)
      if (id && !group) continue
      const extremes=!!group && ui.detail==='extremes' && spec.distribution!=null
      if (group) {
        const col=columns[spec.distribution]
        const parts=[number(group.count)+(group.count===1?' record':' records')]
        if (spec.measure!=='count') {
          const metric=spec.measure==='distinct'?null:columns[spec.column]
          parts.push(measure(spec,columns)+' '+number(group.value,metric))
          if (spec.measure==='sum' && group.valid>0) parts.push('Average '+number(group.value/group.valid,metric))
        }
        if (col && group.distinct) {
          parts.push(name(col)+'   '+number(group.min,col)+(group.max!==group.min?' – '+number(group.max,col):''))
          parts.push(number(group.distinct)+' distinct')
        }
        pane.append(el('summary',parts.join('   ·   ')))
      }
      const body=el('body')
      const count=group?.count??result.total
      body.style.minHeight=(Math.min(extremes?2:pageSize,count)*31+30+(!extremes && count>pageSize?34:0))+'px'
      pane.append(body)
      page(body,id,extremes,token)
    }
  }

  return {
    node,
    update(spec,result,ui) {
      state={spec,result,ui}
      // An arriving response must not replace rows from a later scrub.
      const identity=ui.detail ? JSON.stringify([spec,ui.pins,ui.detail]) : ''
      if (current===identity) return
      current=identity
      offsets.clear()
      if (current) redraw()
      else {
        generation++
        comparing=false
        node.replaceChildren()
      }
    },
    compare:()=>comparing,
    destroy(){ generation++;node.remove() }
  }
}
