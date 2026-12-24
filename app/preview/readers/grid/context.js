import {display} from './data.js'

// Work in the same logical coordinates as the reader (including offscreen
// rows). Bound both CPU work and prompt size. A contiguous numeric run is
// evidence, never a claim that we've inferred the user's accounting rules.
export function columnName(index) {
  let name = ''
  for (let i=index+1;i>0;i=Math.floor((i-1)/26)) name=String.fromCharCode(65+(i-1)%26)+name
  return name
}

function number(cell) {
  if (cell && typeof cell==='object') return Number.isFinite(cell.raw) && Math.abs(cell.raw)<=Number.MAX_SAFE_INTEGER ? cell.raw : null
  const text = String(cell??'').trim()
  if (!/^[-+]?(?:\d+|\d{1,3}(?:,\d{3})+)(?:\.\d+)?(?:[Ee][+-]?\d+)?$/.test(text)) return null
  const n = Number(text.replaceAll(',',''))
  if (!Number.isFinite(n) || Math.abs(n)>Number.MAX_SAFE_INTEGER) return null
  return n
}

export function context(sheet,{r,c}) {
  if (!Number.isInteger(r) || !Number.isInteger(c) || r<0 || c<0 || r>=sheet.rows || c>=sheet.columns) return null
  const left = Math.max(0,c-2), right = Math.min(sheet.columns,c+3)
  const label = columnName(c)
  const cell = i => sheet.read(i,c,c+1)[0]
  const sample = i => sheet.read(i,left,right).map(v=>display(v).slice(0,90))
  const output = {sheet:sheet.name,cell:label+(r+1),columns:[columnName(left),columnName(right-1)],rows:sheet.rows}
  let seed = r
  if (number(cell(seed))==null && display(cell(seed))) {
    if (r+1<sheet.rows && number(cell(r+1))!=null) seed++
  }
  let first=seed, end=seed
  // Late CSV columns can require scanning an entire record. Don't let a
  // fixation monopolize the worker on large or unusually wide files.
  const limit = Math.max(12,Math.min(4096,Math.floor(131072/(c+1))))
  function usable(i) {
    if (i<0 || i>=sheet.rows || number(cell(i))==null) return false
    if (c===0) return true
    const preceding = sheet.read(i,left,c)
    return !preceding.some(v=>/^(?:grand\s+)?(?:total|subtotal|average|mean)\b/i.test(display(v).trim()))
  }
  if (usable(seed)) {
    while (seed-first<limit && usable(first-1)) first--
    while (end-seed<limit && usable(end)) end++
    const truncated = usable(first-1) || usable(end)
    let sum = 0, correction = 0, integral = true, safe = true
    for (let i=first;i<end;i++) {
      const value = number(cell(i))
      integral &&= Number.isInteger(value)
      const next = value-correction
      const updated = sum+next
      safe &&= Math.abs(updated)<=Number.MAX_SAFE_INTEGER
      correction = (updated-sum)-next
      sum = updated
    }
    output.numeric_run = {range:label+(first+1)+':'+label+end,count:end-first,truncated}
    if (!truncated && safe) output.numeric_run.sum = integral ? sum : Number(sum.toPrecision(15))
    if (first) output.above = {row:first,values:sample(first-1)}
    if (end<sheet.rows) output.below = {row:end+1,values:sample(end)}
  }
  const start = end>first && end-first<=48 ? Math.max(0,first-1) : Math.max(0,r-8)
  const stop = end>first && end-first<=48 ? end : Math.min(sheet.rows,r+9)
  output.sample = []
  let length = 0
  for (let i=start;i<stop && length<6400;i++) {
    const values = sample(i)
    length += JSON.stringify(values).length
    output.sample.push([i+1,...values])
  }
  return output
}
