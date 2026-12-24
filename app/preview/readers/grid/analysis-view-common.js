// Reader text, including column names, stays inert and is never used as markup.
export function el(cls, text, tag='div') {
  const node=document.createElement(tag)
  if (cls) node.className='av-'+cls
  if (text!=null) node.textContent=text
  return node
}

export function button(cls,text,click) {
  const node=el(cls,text,'button')
  node.type='button'
  node.addEventListener('click',click)
  return node
}

export function label(node,key,text) {
  node.dataset.gazeKey=key.slice(0,320)
  node.dataset.gazeLabel=text.slice(0,360)
  node.setAttribute('aria-label',text)
  return node
}

export const metrics={count:'Records',sum:'Total',avg:'Average',median:'Median',min:'Minimum',max:'Maximum',distinct:'Distinct'}
export const comparisons={eq:'=',ne:'≠',gt:'>',gte:'≥',lt:'<',lte:'≤',contains:'contains'}

const numbers=new Intl.NumberFormat('en-US',{maximumFractionDigits:4})
const percentages=new Intl.NumberFormat('en-US',{style:'percent',maximumFractionDigits:3})
const tiny=new Intl.NumberFormat('en-US',{notation:'scientific',maximumSignificantDigits:4})
const dates=new Intl.DateTimeFormat('en-US',{dateStyle:'medium',timeZone:'UTC'})

export function number(value,column) {
  if (!Number.isFinite(value)) return '—'
  if (column?.type==='date') return dates.format(value)
  if (value && Math.abs(value)<0.0001) return column?.percent ? tiny.format(value*100)+'%' : tiny.format(value)
  return column?.percent ? percentages.format(value) : numbers.format(value)
}

export function name(column) {
  const text=column.name.replace(/_/g,' ').replace(/([a-z])([A-Z])/g,'$1 $2')
    .replace(/\bid\b/gi,'ID').replace(/ (km|cm|mm|mi|kg|lbs|ms|mph|kph|USD|EUR|GBP)$/,' ($1)').trim()
  return text.charAt(0).toUpperCase()+text.slice(1)
}

export function inline(column) {
  return name(column).replace(/^[A-Z](?=[a-z])/,s=>s.toLowerCase())
}

export function measure(spec,columns) {
  const caption=metrics[spec.measure]
  return spec.measure==='count'?caption:caption+' '+inline(columns[spec.column])
}
