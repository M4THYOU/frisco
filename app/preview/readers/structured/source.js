import {el} from './common.js'

// Keep only sparse page boundaries. A 100 MB log need not allocate an array
// entry per line or put millions of line elements into the DOM.
function pagesFor(text) {
  const pages=[{offset:0,line:1,start:0}]
  let line=1,start=0
  function splitLong(to) {
    while (to-pages.at(-1).offset>131072) {
      let offset=pages.at(-1).offset+131072
      if (/[\uDC00-\uDFFF]/.test(text[offset])) offset--
      pages.push({offset,line,start})
    }
  }
  const endings=/\r\n?|\n/g
  let match
  while ((match=endings.exec(text))) {
    const next=endings.lastIndex
    splitLong(match.index)
    start=next
    if (next<text.length && (++line-pages.at(-1).line>=700 || next-pages.at(-1).offset>65536)) {
      pages.push({offset:next,line,start})
    }
  }
  if (start<text.length) splitLong(text.length)
  return {pages,lineCount:line}
}

export function renderSource(ctx,text,warning='') {
  const {pages,lineCount}=pagesFor(text)
  let current=Math.min(pages.length-1,Math.max(0,Math.trunc(ctx.state.sourcePage)||0))
  let wrapped=ctx.state.sourceWrap!==false
  const control=el('div','st-tools')
  const body=el('section','st-source')
  const input=el('input')
  input.type='search'
  input.placeholder='Find in source'
  input.spellcheck=false
  input.autocomplete='off'
  input.title='Press Return to find the next occurrence'
  input.setAttribute('aria-label','Find in source')
  input.maxLength=250
  const page=el('span')
  const prior=ctx.button('‹',()=>draw(current-1),'Previous page')
  const next=ctx.button('›',()=>draw(current+1),'Next page')
  const wrap=ctx.button('Wrap',()=>{
    wrapped=!wrapped
    setWrap()
    ctx.save({sourceWrap:wrapped})
  },'Wrap long lines')
  function setWrap() {
    body.classList.toggle('st-wrap',wrapped)
    wrap.setAttribute('aria-pressed',String(wrapped))
  }
  setWrap()
  if (pages.length>1) control.append(prior,page,next)
  control.append(wrap,input)
  ctx.toolbar.append(control)
  if (warning) {
    const note=el('p','st-warning',warning)
    note.setAttribute('role','status')
    ctx.root.append(note)
  }
  ctx.root.append(body)
  let found=-1,query=''
  function draw(index,highlight=false) {
    current=index
    const {offset,line,start}=pages[index]
    const end=pages[index+1]?.offset??text.length
    const segment=text.slice(offset,end)
    const rows=document.createDocumentFragment()
    const wrapPage=offset>start
    const lines=/([^\n\r]*)(?:\r\n?|\n|$)/g
    let n=line,match
    while ((match=lines.exec(segment)) && match.index<segment.length) {
      const value=match[1]
      const pos=offset+match.index
      const number=String(n)
      const row=el('div','st-line')
      const continuation=wrapPage && pos===offset
      row.dataset.line=continuation?number+'…':number
      const key=ctx.ext+':line:'+number+(continuation?':'+(offset-start):'')
      ctx.target(row,key,'Line '+number+' · '+value.slice(0,300))
      const code=el('span')
      const hit=found-pos
      if (highlight && hit>=0 && hit<value.length) {
        code.append(value.slice(0,hit),el('mark','',value.slice(hit,hit+query.length)),value.slice(hit+query.length))
      } else code.textContent=value
      row.append(code)
      rows.append(row)
      n++
    }
    body.replaceChildren(rows)
    prior.disabled=current===0
    next.disabled=current===pages.length-1
    page.textContent=(current+1)+' / '+pages.length.toLocaleString()
    ctx.status(text.length?lineCount.toLocaleString()+(lineCount===1?' line':' lines'):'Empty file')
    ctx.root.scrollTo(0,0)
    if (highlight) body.querySelector('mark')?.scrollIntoView({block:'center',inline:'center'})
    if (ctx.state.sourcePage!==index) ctx.save({sourcePage:index})
  }
  input.addEventListener('keydown',event=>{
    if (event.key!=='Enter') return
    if (query!==input.value) found=-1
    query=input.value
    if (!query) return draw(current)
    const matcher=new RegExp(RegExp.escape(query),'gi')
    matcher.lastIndex=found<0?0:found+query.length
    // Wrap once. No user-supplied expression or arbitrary HTML is evaluated.
    const result=matcher.exec(text)||matcher.exec(text)
    if (!result) {
      draw(current)
      ctx.status('No matches')
      return
    }
    found=result.index
    draw(pages.findLastIndex(p=>p.offset<=found),true)
  })
  input.addEventListener('input',()=>{
    if (!input.value) {
      found=-1
      query=''
      draw(current)
    }
  })
  draw(current)
  return ()=>control.remove()
}
