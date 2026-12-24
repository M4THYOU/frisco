import {context} from './context.js'
import {describe, display, numberText, readWindow, structured} from './data.js'
import {decode} from './records.js'
import {calculation} from './calculation.js'
import {installAnalysis} from './analysis-session.js'
import {checkAnalysisTable} from './analysis-values.js'
export {isDelimited} from './records.js'

// 30px × 1,048,576 rows stays within Chromium's layout height limit.
const height = 30
function el(cls,text,tag='div') {
  const node = document.createElement(tag)
  node.className = 'cg-'+cls
  if (text!=null) node.textContent = text
  return node
}

function letters(c) {
  let out = ''
  for (++c; c>0; c=Math.floor((c-1)/26)) out = String.fromCharCode(65+(c-1)%26)+out
  return out
}

function address(r,c) { return letters(c)+(r+1) }
function columnAt(left,x) {
  let lo = 0, hi = left.length-1
  while (hi>lo+1) {
    const mid = (lo+hi)>>1
    if (left[mid]>x) hi=mid
    else lo=mid
  }
  return lo
}

function place(node,x,y,w,h=height) {
  Object.assign(node.style,{left:x+'px',top:y+'px',width:w+'px',height:h+'px'})
  return node
}

function mount(ctx,meta,prefix,read,onSave,nearby,query) {
  const {rows,columns,name,merges,widths,pin} = meta
  if (!rows || !columns) {
    const notice = el('empty','Empty worksheet')
    notice.className = 'notice'
    ctx.root.replaceChildren(notice)
    ctx.status('Empty')
    return {stop(){}}
  }
  const count = n=>n.toLocaleString('en-US')
  const stats = (meta.malformed ? 'Unclosed quote · ' : '')+count(rows)+' row'+(rows===1?'':'s')+' × '+count(columns)+' column'+(columns===1?'':'s')
  ctx.status(stats)
  const left = [0]
  for (const width of widths) left.push(left.at(-1)+width)
  const grid = el('grid')
  grid.style.setProperty('--cg-pinned',(pin*height)+'px')
  grid.style.setProperty('--cg-height',height+'px')
  const jump = el('jump',null,'input')
  jump.setAttribute('aria-label','Go to cell')
  jump.title = 'Enter a cell address and press Return'
  jump.spellcheck = false
  jump.autocomplete = 'off'
  const inspector = el('inspect')
  const value = el('value'), formula = el('formula')
  inspector.append(value,formula)
  const corner = el('corner'), colHead = el('letters')
  const frozenNumber = el('index',pin ? '1' : ''), frozen = el('fields')
  const numbers = el('numbers'), pane = el('pane'), spacer = el('spacer')
  pane.tabIndex = 0
  pane.setAttribute('role','grid')
  pane.setAttribute('aria-label',name || ctx.name)
  pane.setAttribute('aria-rowcount',rows)
  pane.setAttribute('aria-colcount',columns)
  spacer.style.width = left[columns]+'px'
  spacer.style.height = (rows-pin)*height+'px'
  pane.append(spacer)
  grid.append(jump,inspector,corner,colHead,frozenNumber,frozen,numbers,pane)
  ctx.root.replaceChildren(grid)

  const state = ctx.state.grid?.prefix===prefix ? ctx.state.grid : meta.start || {}
  let r = Math.max(0,Math.min(rows-1,state.r|0))
  let c = Math.max(0,Math.min(columns-1,state.c|0))
  let range, selected, disposed = false, tick = 0
  let cells = new Map()
  let matches = new Set(state.matches || [])
  function mark(rows) {
    matches=new Set(rows)
    for (const {node} of cells.values()) node.classList.toggle('cg-match',matches.has(Number(node.dataset.row)+1))
    save()
  }
  // This closure belongs to the mounted sheet and dies with it.
  grid.contextForCell = node=>nearby({r:Number(node.dataset.row),c:Number(node.dataset.col)})
  const save = ()=>onSave({prefix,r,c,x:pane.scrollLeft,y:pane.scrollTop,
    matches:[...matches],top:ctx.root.scrollTop,atRows:grid.offsetTop>0 && ctx.root.scrollTop>=grid.offsetTop-1})
  const mergeAt = (row,col)=>merges.find(({s,e})=>s.r<=row && row<=e.r && s.c<=col && col<=e.c)

  function highlight() {
    selected?.removeAttribute('aria-selected')
    const key = address(r,c)
    const entry = cells.get(key)
    selected = entry?.node
    selected?.setAttribute('aria-selected','true')
    if (selected) pane.setAttribute('aria-activedescendant',selected.id)
    else pane.removeAttribute('aria-activedescendant')
    if (document.activeElement!==jump) jump.value = key
    if (!entry) return
    const {data} = entry
    value.textContent = display(data).replace(/\r\n?|\n/g,' ↵ ')
    formula.textContent = data?.formula && data.formula!==value.textContent ? data.formula : ''
    inspector.scrollLeft = 0
  }

  function paint(view,data) {
    if (disposed || range!==view) return
    const {c0,c1,r0,r1,spans,anchors} = view
    const content = document.createDocumentFragment()
    const fields = document.createDocumentFragment()
    const cols = document.createDocumentFragment()
    const indices = document.createDocumentFragment()
    cells = new Map()
    function cell(parent,row,col,raw,span) {
      const key = address(row,col)
      const text = display(raw)
      const heading = row>0 ? display(data.header[col-c0]).slice(0,80) : ''
      const label = [name,key,heading,text.slice(0,220) || 'Blank'].filter(Boolean).join(' · ')
      const node = el('cell',text)
      if (/[\r\n]/.test(text)) node.classList.add('cg-multiple')
      node.id = 'cg-'+key
      node.classList.toggle('cg-match',matches.has(row+1))
      node.dataset.row = row
      node.dataset.col = col
      node.setAttribute('role',row<pin ? 'columnheader' : 'gridcell')
      node.setAttribute('aria-colindex',col+1)
      node.setAttribute('aria-label',label)
      if (row>=pin && (raw?.numeric ?? numberText(text))) node.classList.add('cg-number')
      const lastCol = span?.e.c ?? col, lastRow = span?.e.r ?? row
      if (lastCol!==col) node.setAttribute('aria-colspan',lastCol-col+1)
      if (lastRow!==row) node.setAttribute('aria-rowspan',lastRow-row+1)
      const y = row<pin ? 0 : (row-pin)*height
      place(node,left[col],y,left[lastCol+1]-left[col],(lastRow-row+1)*height)
      parent.append(ctx.target(node,prefix+':'+key,label))
      cells.set(key,{node,data:raw})
    }
    for (let col=c0;col<c1;col++) {
      cols.append(place(el('letter',letters(col)),left[col],0,widths[col]))
      if (pin) cell(fields,0,col,data.header[col-c0])
    }
    for (let row=r0;row<r1;row++) {
      const rowNode = el('row')
      rowNode.setAttribute('role','row')
      rowNode.setAttribute('aria-rowindex',row+1)
      const index = el('index',row+1)
      index.style.top = (row-pin)*height+'px'
      indices.append(index)
      const merged = spans.filter(({s,e})=>row>=s.r && row<=e.r)
      for (let col=c0;col<c1;col++) {
        const span = merged.find(({s,e})=>col>=s.c && col<=e.c)
        if (span && (span.s.c!==col || span.s.r!==row)) continue
        cell(rowNode,row,col,data.rows[row-r0][col-c0],span)
      }
      content.append(rowNode)
    }
    anchors.forEach(({r,c},i)=>cell(content,r,c,data.extra[i],mergeAt(r,c)))
    colHead.replaceChildren(cols)
    frozen.replaceChildren(fields)
    numbers.replaceChildren(indices)
    spacer.replaceChildren(content)
    syncRails()
    highlight()
  }

  function syncRails() {
    colHead.scrollLeft = frozen.scrollLeft = pane.scrollLeft
    numbers.scrollTop = pane.scrollTop
  }

  function draw(force=false) {
    // Account for classic scrollbars as well as macOS overlay scrollbars.
    colHead.style.width = frozen.style.width = pane.clientWidth+'px'
    numbers.style.height = pane.clientHeight+'px'
    syncRails()
    const x = pane.scrollLeft, y = pane.scrollTop
    const first = columnAt(left,x), last = columnAt(left,x+pane.clientWidth)+1
    const top = pin+Math.floor(y/height), bottom = Math.min(rows,pin+Math.ceil((y+pane.clientHeight)/height))
    if (!force && range && range.r0<=top && range.r1>=bottom && range.c0<=first && range.c1>=last) return
    const r0 = Math.max(pin,top-12), r1 = Math.min(rows,bottom+12)
    const c0 = Math.max(0,first-3), c1 = Math.min(columns,last+3)
    const spans = merges.filter(({s,e})=>s.r<r1 && s.c<c1 && e.r>=r0 && e.c>=c0)
    const anchors = spans.filter(({s})=>s.r<r0 || s.c<c0).map(m=>m.s)
    const view = range = {r0,r1,c0,c1,spans,anchors,pin}
    const result = read({r0,r1,c0,c1,anchors,pin})
    if (result instanceof Promise) return result.then(data=>paint(view,data))
    paint(view,result)
  }

  function move(row,col) {
    row = Math.max(0,Math.min(rows-1,row))
    col = Math.max(0,Math.min(columns-1,col))
    const span = mergeAt(row,col)
    r = span?.s.r ?? row
    c = span?.s.c ?? col
    if (left[c]<pane.scrollLeft || widths[c]>=pane.clientWidth) pane.scrollLeft = left[c]
    else if (left[c+1]>pane.scrollLeft+pane.clientWidth) pane.scrollLeft = left[c+1]-pane.clientWidth
    const top = (r-pin)*height
    if (r>=pin && top<pane.scrollTop) pane.scrollTop = top
    else if (top+height>pane.scrollTop+pane.clientHeight) pane.scrollTop = top+height-pane.clientHeight
    pane.focus({preventScroll:true})
    syncRails()
    highlight()
    save()
    refresh()
  }

  pane.addEventListener('keydown',event=>{ if (event.key==='Escape' && matches.size) mark([]) })
  jump.addEventListener('focus',()=>jump.select())
  jump.addEventListener('blur',()=>{ jump.value=address(r,c); jump.removeAttribute('aria-invalid') })
  jump.addEventListener('keydown',event=>{
    if (event.key==='Escape') return pane.focus({preventScroll:true})
    if (event.key!=='Enter') return
    const match = /^\$?([A-Z]{1,4})\$?([1-9]\d{0,6})$/.exec(jump.value.trim().toUpperCase())
    let column = 0
    if (match) for (const ch of match[1]) column = column*26+ch.charCodeAt(0)-64
    if (match && column<=columns && +match[2]<=rows) move(+match[2]-1,column-1)
    else { jump.setAttribute('aria-invalid','true'); jump.select() }
  })
  grid.addEventListener('click',event=>{
    const cell = event.target.closest('.cg-cell')
    if (cell && window.getSelection().isCollapsed) move(+cell.dataset.row,+cell.dataset.col)
  })
  pane.addEventListener('copy',event=>{
    if (!selected || !window.getSelection().isCollapsed) return
    event.clipboardData.setData('text/plain',selected.textContent)
    event.preventDefault()
  })
  pane.addEventListener('keydown',event=>{
    const span = mergeAt(r,c)
    const page = Math.max(1,Math.floor(pane.clientHeight/height)-1)
    if (event.key==='ArrowLeft') move(r,c-1)
    else if (event.key==='ArrowRight') move(r,(span?.e.c ?? c)+1)
    else if (event.key==='ArrowUp') move(r-1,c)
    else if (event.key==='ArrowDown') move((span?.e.r ?? r)+1,c)
    else if (event.key==='PageDown') move(r+page,c)
    else if (event.key==='PageUp') move(r-page,c)
    else if (event.key==='Home') move(event.ctrlKey||event.metaKey ? 0 : r,0)
    else if (event.key==='End') move(event.ctrlKey||event.metaKey ? rows-1 : r,columns-1)
    else return
    event.preventDefault()
  })

  function refresh() {
    if (tick || disposed) return
    tick = requestAnimationFrame(()=>{
      tick = 0
      draw()?.catch(error=>{ if (!disposed) ctx.status(error.message) })
    })
  }
  if (pin) {
    frozen.id = 'cg-field-row'
    frozen.setAttribute('role','row')
    frozen.setAttribute('aria-rowindex',1)
    pane.setAttribute('aria-owns',frozen.id)
  }
  pane.scrollTo(state.x ?? (left[c+1]>pane.clientWidth ? left[c] : 0),
    state.y ?? ((r+1-pin)*height>pane.clientHeight ? (r-pin)*height : 0))
  pane.addEventListener('scroll',()=>{ syncRails(); refresh(); save() },{passive:true})
  ctx.root.addEventListener('scroll',save,{passive:true})
  const observer = new ResizeObserver(refresh)
  observer.observe(pane)
  jump.value = address(r,c)
  const release = (ctx.report ? installAnalysis : calculation)(ctx,{grid,inspector,prefix,query,jump:move,stats,highlight:mark})
  return {
    ready:draw(true),
    stop() { disposed=true; cancelAnimationFrame(tick); observer.disconnect(); ctx.root.removeEventListener('scroll',save); release() }
  }
}

export function renderTable(ctx,headers,rows,{prefix='table'}={}) {
  const sheet = structured(headers,rows)
  let engine, ready
  async function query(analysis) {
    if (!engine) {
      const json = ['json','jsonl','ndjson'].includes(ctx.ext)
      if (!json) checkAnalysisTable(headers,rows.length)
      engine = createWorker(true)
      ready = engine.request(json
        ? {bytes:ctx.bytes,ext:ctx.ext} : {table:{headers,rows:Array.from(rows)}})
    }
    await ready
    return engine.request({sheet:0,analysis})
  }
  const view = mount(ctx,describe(sheet),prefix,range=>readWindow(sheet,range),grid=>ctx.save({grid}),point=>context(sheet,point),query)
  return ()=>{ view.stop(); engine?.worker.terminate() }
}

function createWorker(keepSource) {
  const worker = new Worker(new URL('./worker.js',import.meta.url),{type:'module'})
  function request(input) {
    return new Promise((resolve,reject)=>{
      const {port1,port2} = new MessageChannel()
      const fail = ()=>finish({error:'Could not read this spreadsheet.'})
      const timeout = setTimeout(fail,30000)
      function finish({value,error}) {
        port1.close()
        clearTimeout(timeout)
        worker.removeEventListener('error',fail)
        if (error) reject(new Error(error))
        else resolve(value)
      }
      port1.onmessage = event=>finish(event.data)
      worker.addEventListener('error',fail)
      worker.postMessage(input,input.bytes && !keepSource ? [port2,input.bytes.buffer] : [port2])
    })
  }
  return {worker,request}
}

async function renderGrid(ctx,keepSource=false) {
  const {worker,request} = createWorker(keepSource)
  let active = -1, view
  const positions = new Map(ctx.state.positions)
  const analyses = new Map(ctx.state.analyses)
  const buttons = []
  async function select(sheet) {
    if (sheet===active) return
    active = sheet
    view?.stop()
    buttons.forEach((button,i)=>button.setAttribute('aria-pressed',i===sheet))
    const meta = await request({sheet})
    if (sheet!==active) return
    const grid = positions.get(sheet)
    const local = {...ctx,state:{grid,analysis:analyses.get(sheet)},save(patch) {
      if ('analysis' in patch) analyses.set(sheet,patch.analysis)
      ctx.save({...patch,analyses:[...analyses]})
    }}
    view = mount(local,meta,'cell:'+(sheet+1),range=>request({sheet,range}),next=>{
      positions.set(sheet,next)
      ctx.save({grid:next,gridSheet:sheet,positions:[...positions]})
    },focus=>request({sheet,focus}),analysis=>request({sheet,analysis}))
    ctx.save({grid,gridSheet:sheet,analysis:analyses.get(sheet)})
    await view.ready
  }
  try {
    const sheets = await request({ext:ctx.ext,bytes:ctx.bytes})
    if (sheets.length>1) sheets.forEach((name,i)=>{
      const button = ctx.button(name,()=>select(i).catch(error=>ctx.status(error.message)))
      buttons.push(button)
      ctx.toolbar.append(button)
    })
    const initial = Math.min(sheets.length-1,Math.max(0,ctx.state.gridSheet|0))
    positions.set(initial,ctx.state.grid)
    analyses.set(initial,ctx.state.analysis)
    await select(initial)
    buttons[initial]?.scrollIntoView({block:'nearest',inline:'nearest'})
  } catch (error) {
    view?.stop()
    worker.terminate()
    throw error
  }
  return ()=>{ view?.stop(); worker.terminate() }
}

export async function render(ctx) {
  if (!['csv','tsv','txt'].includes(ctx.ext)) return renderGrid(ctx)

  // Keep the bytes until parsing succeeds so an oversized or invalid
  // delimited file can still open as searchable text.
  try { return await renderGrid(ctx,true) }
  catch (error) {
    const {renderSource} = await import('../structured/source.js')
    return renderSource(ctx,decode(ctx.bytes),error.message)
  }
}
