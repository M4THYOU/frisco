export class SourceOnly extends Error {}

// Bound allocations for dense inputs before expanding into a DOM or parsing
// with a JSON reviver. The original text stays available in Source.
export function limitTokens(text,pattern,max) {
  if (text.length<=max) return
  let count=0
  while (pattern.exec(text)) {
    if (++count>max) throw new SourceOnly('Document is too complex. Showing searchable source.')
  }
}

export function el(tag,className,text) {
  const out=document.createElement(tag)
  if (className) out.className=className
  if (text!=null) out.textContent=text
  return out
}

// renderTable only accesses the visible rows. Don't eagerly allocate a
// rectangular array for every sparse, heterogeneous record.
export function lazyRows(length,getRow) {
  return new Proxy({length},{
    get(target,key) {
      return typeof key==='string' && /^\d+$/.test(key) ? getRow(Number(key)) : target[key]
    }
  })
}
