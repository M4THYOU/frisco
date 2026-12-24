import {button, comparisons, el, inline, label, metrics, name, number} from './analysis-view-common.js'

function filterText(columns,filter) {
  return [name(columns[filter.column]),comparisons[filter.op],filter.value || '(blank)'].join(' ')
}

function removable(caption,remove) {
  const item=button('chip',caption+'   ×',remove)
  item.title='Remove '+caption
  item.setAttribute('aria-label',item.title)
  return item
}

// Offscreen Chromium cannot display a native select popup. Keep choices and
// keyboard focus inside a dialog, and change the query only on Apply.
function settings(canvas,schema,actions) {
  const {columns}=schema
  const dialog=el('dialog',null,'dialog')
  dialog.setAttribute('aria-label','Adjust analysis')
  canvas.append(dialog)
  let initial,draft,back,headings
  const numeric=columns.some(c=>c.type==='number')
  const dated=columns.some(c=>c.type==='date')
  const fields=columns.map(c=>({key:c.index,text:name(c),type:c.type}))
  const metricOptions=Object.entries(metrics)
    .filter(([key])=>numeric || key==='count' || key==='distinct' || (dated && ['min','max'].includes(key)))
    .map(([key,text])=>({key,text}))
  const fieldText=index=>index==null?'None':fields[index].text

  function line(text,...children) {
    const row=el('option')
    const choices=el('options')
    choices.append(...children)
    row.append(el('option-title',text),choices)
    return row
  }

  function choose(title,options,selected,accept,previous=form) {
    const list=el('list')
    const input=el('search',null,'input')
    input.type='search'
    input.placeholder='Find a field'
    input.setAttribute('aria-label',input.placeholder)
    const heading=el('inline')
    heading.append(el('subtitle',title,'h2'),button('link','Back',previous))
    back=previous
    function show(limit=80) {
      const term=input.value.toLowerCase().trim()
      list.replaceChildren()
      let count=0
      for (const {key,text,type} of options) {
        if (!text.toLowerCase().includes(term)) continue
        if (++count>limit) {
          list.append(button('link','Show more',()=>show(limit+80)))
          break
        }
        const item=button('pick',null,()=>{ accept(key); previous() })
        if (key===selected) item.setAttribute('aria-pressed','true')
        item.append(el('choice',text,'span'))
        if (type) item.append(el('type',type,'span'))
        list.append(item)
      }
      if (!count) list.append(el('quiet','No matching fields.'))
    }
    input.oninput=()=>show()
    input.onkeydown=e=>{
      if (e.key==='Enter') list.querySelector('button')?.click()
      if (e.key==='ArrowDown') list.querySelector('button')?.focus()
    }
    list.onkeydown=e=>{
      if (e.key==='ArrowUp' || e.key==='ArrowDown') {
        e.preventDefault()
        const next=e.key==='ArrowUp'?e.target.previousElementSibling:e.target.nextElementSibling
        next?.focus()
      }
    }
    show()
    dialog.replaceChildren(heading)
    if (options.length>10) dialog.append(input)
    dialog.append(list)
    if (options.length>10) input.focus()
    else (list.querySelector('button[aria-pressed]') || list.querySelector('button'))?.focus()
  }

  function select(caption,click) {
    const item=button('selector',caption,click)
    item.title=caption
    return item
  }

  function field(title,key,allowed) {
    return select(fieldText(draft[key]),()=>{
      const options=fields.filter(allowed)
      if (key!=='column') options.unshift({key:null,text:'None'})
      choose(title,options,draft[key],next=>{
        if (draft[key]===next) return
        draft[key]=next
        if (key==='variation') draft.exclude=false
        if (key==='threshold') draft.minimum=null
        if (key==='timeline') draft.through=null
      })
    })
  }

  function addFilter() {
    const filter={column:0,op:'eq',value:''}
    const options=Object.entries(comparisons).map(([key,text])=>({key,text}))
    function edit() {
      back=form
      const input=el('search',null,'input')
      input.type='text'
      input.placeholder=fields[filter.column].type==='date'?'YYYY-MM-DD':'Value'
      input.maxLength=2048
      input.setAttribute('aria-label','Filter value')
      input.value=filter.value
      input.oninput=()=>{ filter.value=input.value }
      const save=()=>{
        draft.filters.push(filter)
        form()
      }
      input.onkeydown=e=>{ if (e.key==='Enter') save() }
      const tools=el('finish')
      tools.append(button('link','Cancel',form),button('apply','Add filter',save))
      dialog.replaceChildren(el('subtitle','Filter records','h2'),
        line('Field',select(fieldText(filter.column),()=>choose('Field',fields,filter.column,i=>filter.column=i,edit))),
        line('Condition',select(comparisons[filter.op],()=>choose('Condition',options,filter.op,k=>filter.op=k,edit))),
        line('Value',input),tools)
      input.focus()
    }
    edit()
  }

  function form() {
    back=null
    const groups=draft.groupBy.map((c,i)=>removable(fieldText(c),()=>{draft.groupBy.splice(i,1);form()}))
    if (draft.groupBy.length<3 && draft.groupBy.length<fields.length) {
      groups.push(button('link','+ Field',()=>choose('Group by',fields.filter(f=>!draft.groupBy.includes(f.key)),null,i=>draft.groupBy.push(i))))
    }
    const eligible=f=>draft.measure==='distinct' || f.type==='number' ||
      (f.type==='date' && ['min','max'].includes(draft.measure))
    const metric=select(metrics[draft.measure],()=>choose('Measure',metricOptions,draft.measure,key=>{
      draft.measure=key
      if (key==='count') draft.column=null
      else if (draft.column==null || !eligible(fields[draft.column])) draft.column=fields.find(eligible).key
    }))
    const by=[metric]
    if (draft.measure!=='count') by.push(field('Measure field','column',eligible))
    const order=[{key:'desc',text:'Largest first'},{key:'asc',text:'Smallest first'}]
    const direction=select(order.find(o=>o.key===draft.direction).text,()=>choose('Order',order,draft.direction,k=>draft.direction=k))
    const limit=el('limit',null,'input')
    limit.type='number'
    limit.min='1'
    limit.max='100'
    limit.required=true
    limit.setAttribute('aria-label','Group limit')
    limit.value=draft.limit
    limit.oninput=()=>{ if (limit.validity.valid) draft.limit=limit.valueAsNumber }
    const filters=draft.filters.map((f,i)=>removable(filterText(columns,f),()=>{draft.filters.splice(i,1);form()}))
    if (filters.length<12) filters.push(button('link','+ Filter',addFilter))
    dialog.replaceChildren(el('subtitle','Adjust view','h2'),
      line('Group by',...groups),line('Measure',...by),
      line('Order',direction,limit,el('quiet','groups')),line('Filter records',...filters))
    if (numeric || dated) dialog.append(line('Plot values',field('Plot values','distribution',f=>f.type!=='text')))
    dialog.append(line('Check variation',field('Check variation','variation',()=>true)))
    if (numeric) dialog.append(line('Minimum slider',field('Minimum slider','threshold',f=>f.type==='number')))
    if (dated) dialog.append(line('Month slider',field('Month slider','timeline',f=>f.type==='date')))
    if (schema.canChangeHeader) {
      const check=el('headings',null,'label')
      const input=el(null,null,'input')
      input.type='checkbox'
      input.checked=headings
      input.onchange=()=>{ headings=input.checked }
      check.append(input,'First row contains headings')
      dialog.append(check)
    }
    const tools=el('finish')
    tools.append(button('link','Cancel',()=>dialog.close()),button('apply','Apply',()=>{
      if (!limit.reportValidity()) return
      dialog.close()
      if (headings!==schema.header) return actions.header(headings,draft)
      // A spoken request can finish while this dialog is open.
      const keys=Object.keys(draft).filter(k=>JSON.stringify(draft[k])!==JSON.stringify(initial[k]))
      if (keys.includes('measure') || keys.includes('column')) keys.push('measure','column')
      if (keys.length) actions.patch(Object.fromEntries(keys.map(k=>[k,draft[k]])))
    }))
    dialog.append(tools)
  }

  dialog.oncancel=event=>{
    if (back) {
      event.preventDefault()
      back()
    }
  }
  return spec=>{
    initial=spec
    headings=schema.header
    draft={...spec,groupBy:spec.groupBy.slice(),filters:spec.filters.slice()}
    form()
    if (!dialog.open) dialog.showModal()
  }
}

const monthFormat=new Intl.DateTimeFormat('en-US',{month:'short',year:'numeric',timeZone:'UTC'})
const month=iso=>monthFormat.format(new Date(iso+'-01T00:00:00.000Z'))

function slider(kind,actions) {
  const date=kind==='timeline'
  const node=el('slider')
  const toggle=button('play','▶',()=>actions.play(!playing))
  const caption=el('slider-label')
  const input=el('track',null,'input')
  input.type='range'
  const output=el('readout')
  const clear=button('clear','×',()=>actions.patch(date?{timeline:null,through:null}:{threshold:null,minimum:null}))
  const key=date?'through':'minimum'
  const title=date?'month':'minimum'
  label(clear,'analysis:clear:'+kind,'Remove '+title+' slider')
  clear.title='Remove '+title+' slider'
  if (date) node.append(toggle)
  node.append(caption,input,output,clear)
  let playing=false,months,column,dragging=false
  function show(value) {
    const text=date?month(value):value==null?'All':number(value,column)
    output.textContent=text
    output.title=text
    input.setAttribute('aria-valuetext',text)
  }
  function change(transient) {
    dragging=transient
    const value=date?months[input.valueAsNumber]:input.valueAsNumber
    show(value)
    actions.patch({[key]:value},{transient})
  }
  input.oninput=()=>change(true)
  input.onchange=()=>change(false)
  input.onblur=()=>{ if (dragging) change(false) }

  return {node,update(spec,result,ui,columns) {
    column=columns[spec[kind]]
    node.hidden=!column
    if (!column) { dragging=false;return }
    playing=ui.playing
    toggle.textContent=playing?'Ⅱ':'▶'
    const action=playing?'Pause':'Play'
    label(toggle,'analysis:play',action+' through months')
    toggle.title=action
    caption.textContent=name(column)+(date?' through':' ≥')
    caption.title=caption.textContent
    label(input,'analysis:'+kind,caption.textContent)
    if (dragging) return
    if (date) {
      months=result.months
      input.min=0
      input.max=Math.max(0,months.length-1)
      input.value=spec.through?months.findLastIndex(m=>m<=spec.through):months.length-1
      input.disabled=toggle.disabled=months.length<2
      if (months.length) show(spec.through || months.at(-1))
      else output.textContent='No dates'
    } else {
      const [lo,hi]=result.bounds || [0,0]
      input.min=Math.min(lo,spec.minimum??lo)
      input.max=Math.max(hi,spec.minimum??hi)
      const steps=((spec.minimum??lo)-lo)/result.step
      input.step=result.step && Math.abs(steps-Math.round(steps))<1e-7 ? String(result.step) : 'any'
      input.value=spec.minimum??lo
      input.disabled=!result.bounds || (hi===lo && spec.minimum==null)
      show(spec.minimum)
    }
  }}
}

export function createControls(canvas,schema,actions) {
  const {columns}=schema
  let current
  const open=settings(canvas,schema,actions)
  const adjust=button('adjust','Adjust',()=>open(current))
  label(adjust,'analysis:adjust','Adjust view')
  adjust.setAttribute('aria-haspopup','dialog')
  const node=el('controls')
  const rule=el('rule')
  const variation=button('variation',null,()=>actions.patch({exclude:!current.exclude}))
  variation.setAttribute('role','switch')
  const ruleInfo=el('quiet')
  const clear=button('clear','×',()=>actions.patch({variation:null,exclude:false}))
  label(clear,'analysis:clear:variation','Remove rule')
  clear.title='Remove rule'
  rule.append(variation,ruleInfo,clear)
  const timeline=slider('timeline',actions)
  const threshold=slider('threshold',actions)
  const filters=el('filters')
  node.append(filters,rule,timeline.node,threshold.node)
  let previous=''
  return {node,adjust,update(spec,result,ui) {
    current=spec
    const field=columns[spec.variation]
    rule.hidden=!field
    if (field) {
      const caption='Set aside groups where '+inline(field)+' varies'
      variation.textContent=caption
      variation.title=caption
      label(variation,'analysis:variation',caption)
      variation.setAttribute('aria-checked',spec.exclude)
      ruleInfo.textContent=!spec.exclude
        ?number(result.varied)+(result.varied===1?' group varies':' groups vary')
        :number(result.varied)+(result.varied===1?' group':' groups')+' · '+number(result.excluded)+(result.excluded===1?' record':' records')
    }
    timeline.update(spec,result,ui,columns)
    threshold.update(spec,result,ui,columns)
    const identity=JSON.stringify(spec.filters)
    if (identity!==previous) {
      previous=identity
      filters.replaceChildren(...spec.filters.map((filter,index)=>{
        const item=removable(filterText(columns,filter),()=>actions.patch({filters:current.filters.filter((_,i)=>i!==index)}))
        return label(item,'analysis:filter:'+index,item.title)
      }))
    }
    filters.hidden=!spec.filters.length
    node.hidden=filters.hidden && rule.hidden && timeline.node.hidden && threshold.node.hidden
  }}
}
