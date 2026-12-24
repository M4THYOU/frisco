import {parse} from './vendor/parse5/index.js'
import {el,limitTokens,SourceOnly} from './common.js'

const blocks=new Set('p h1 h2 h3 h4 h5 h6 blockquote pre li dt dd figcaption caption address'.split(' '))
const inline=new Set('strong em b i u s del sup sub br code kbd samp mark small abbr span'.split(' '))
const allowed=new Set([...blocks,...inline,...'hr div ol ul dl figure table tbody thead tfoot tr td th'.split(' ')])
const ignored=new Set('script style head title iframe frame frameset object embed svg math noscript template textarea input select canvas audio video'.split(' '))
const attribute=(node,name)=>node.attrs.find(a=>a.name===name)?.value
const labelOf=node=>node.textContent.slice(0,320).trim().replace(/\s+/g,' ')

// HTML often has unwrapped text alongside block elements. Isolate each run so
// the target never includes an unrelated paragraph or the rest of the page.
function groupText(parent) {
  let run
  for (const child of [...parent.childNodes]) {
    if (child.nodeType!==3 && !inline.has(child.localName)) {
      run=null
    } else if (run || child.textContent.trim() || child.localName==='br') {
      if (!run) {
        run=el('div','st-text')
        child.before(run)
      }
      run.append(child)
    }
  }
}

// Both Markdown and HTML go through the same inert data tree. Never attach
// document-supplied DOM, event handlers, styles, URLs, IDs or form controls.
export async function readDocument(ctx,text,markdown) {
  const markup=markdown?(await import('./vendor/marked.js')).marked.parse(text,{gfm:true}):text
  limitTokens(markup,/</g,220000)
  const ast=parse(markup)
  const article=el('article','st-document')
  const tags=new Map()
  let count=0
  function append(parent,node,depth) {
    if (++count>240000 || depth>256) throw new SourceOnly('Document is too complex. Showing source.')
    if (node.nodeName==='#text') {
      parent.append(node.value)
      return
    }
    const tag=node.tagName
    if (!tag || ignored.has(tag) || node.attrs.some(a=>a.name==='hidden')) return
    if (tag==='img') {
      const alt=attribute(node,'alt')
      if (alt) parent.append(el('span','st-alt',alt))
      return
    }
    const out=el(allowed.has(tag)?tag:tag==='a'?'span':'div')
    if (tag==='a') out.className='st-link'
    if (tag==='td'||tag==='th') {
      const align=attribute(node,'align')
      if (align==='right' || align==='center') out.className='st-'+align
      for (const key of ['rowspan','colspan']) {
        const span=Number(attribute(node,key))
        if (Number.isInteger(span) && span>1 && span<=1024) out.setAttribute(key,String(span))
      }
    }
    if (tag==='ol' && /^-?\d{1,9}$/.test(attribute(node,'start'))) out.start=Number(attribute(node,'start'))
    parent.append(out)
    for (const child of node.childNodes) append(out,child,depth+1)
    if (['div','li','blockquote','figure'].includes(out.localName)) groupText(out)
  }
  const body=ast.childNodes.find(n=>n.tagName==='html')?.childNodes.find(n=>n.tagName==='body')
  for (const node of body?.childNodes||[]) append(article,node,0)
  groupText(article)
  if (!article.textContent.trim()) throw new SourceOnly('No static text found. Showing source.')

  let tableCount=0,cellCount=0
  for (const table of article.querySelectorAll('table')) {
    const tableKey=ctx.ext+':table:'+(++tableCount)
    const occupied=[],headings=[]
    let r=0
    for (const row of table.rows) {
      r++
      let c=1
      for (const cell of row.cells) {
        while (occupied[c]>=r) c++
        const text=labelOf(cell)
        const coord='R'+r+'C'+c
        const head=r!==1&&headings[c]?headings[c].slice(0,100):coord
        ctx.target(cell,tableKey+':'+coord,head+' · '+text)
        for (let i=c;i<c+cell.colSpan;i++) {
          occupied[i]=r+cell.rowSpan-1
          if (r===1 && cell.localName==='th') headings[i]=text
        }
        c+=cell.colSpan
        cellCount++
      }
    }
    const region=el('div','st-table')
    table.replaceWith(region)
    region.append(table)
  }
  for (const node of article.querySelectorAll([...blocks,'.st-text'].join(','))) {
    if (node.closest('td,th')) continue
    const tag=node.localName
    if (tag==='blockquote'||tag==='li') continue
    const label=labelOf(node)
    if (!label) continue
    const n=(tags.get(tag)||0)+1
    tags.set(tag,n)
    ctx.target(node,ctx.ext+':'+tag+':'+n,label)
  }
  return {article,summary:tableCount?
    tableCount+(tableCount===1?' table':' tables')+' · '+cellCount.toLocaleString()+' cells':'Reading view'}
}
