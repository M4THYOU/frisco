import {display} from './data.js'
import {columnName} from './context.js'
import {MAX_ROWS, MAX_TEXT} from './records.js'

// GPX is projected from DOM nodes. Check its dense shape *before* cloning
// rows to the worker. CSV and JSON use lazy readers and never allocate it.
export function checkAnalysisTable(headers,rowCount) {
  if (!Array.isArray(headers) || !headers.length || !Number.isInteger(rowCount) || rowCount<0)
    throw Error('Choose a table to analyze.')
  if (headers.length>1024 || rowCount>=MAX_ROWS || headers.length*rowCount>2500000)
    throw Error('This table exceeds the analysis limit of 1,024 fields, 1,048,575 rows or 2,500,000 cells.')
}

// Never pass text through JS number coercion: blanks, hexadecimal strings and
// unsafe integers (often IDs) must not silently become measurements.
const numeric = /^[+-]?(?:\d+|\d{1,3}(?:,\d{3})+)(?:\.\d*)?(?:[eE][+-]?\d+)?$|^[+-]?\.\d+(?:[eE][+-]?\d+)?$/
const missing = /^(?:[—–-]|#?n\/?a|null|nan|n\/d)$/i
const safe = value => Number.isFinite(value) && Math.abs(value)<=Number.MAX_SAFE_INTEGER
export function number(cell) {
  if (cell==null) return NaN
  if (typeof cell==='object') return safe(cell.raw) ? cell.raw : NaN
  if (typeof cell==='number') return safe(cell) ? cell : NaN
  let s=String(cell).trim()
  if (!s || s.length>128) return NaN
  const negative=s.startsWith('(') && s.endsWith(')')
  if (negative) s=s.slice(1,-1).trim()
  const percent=s.endsWith('%')
  if (percent) s=s.slice(0,-1).trim()
  s=s.replace(/^([+-]?)[€£$¥₹]\s*/, '$1')
  if ((negative && /^[+-]/.test(s)) || !numeric.test(s)) return NaN
  const value=Number(s.replaceAll(',',''))*(negative?-1:1)
  return safe(value) ? (percent ? value/100 : value) : NaN
}

// Normalize explicit timestamps to UTC. Never infer ambiguous m/d vs d/m,
// annual dates from a number, or a day from a time-of-day worksheet cell.
const iso = /^(\d{4})([-/])(\d{1,2})(?:\2(\d{1,2})(?:[T ](\d{2}):(\d{2})(?::(\d{2})(?:\.(\d+))?)?(Z|[+-]\d{2}:?\d{2})?)?)?$/i
export function dateValue(cell) {
  if (typeof cell!=='string') return cell?.epoch ?? NaN
  const s=cell.trim()
  if (s.length<6 || s.length>64) return NaN
  const m=s.match(iso)
  if (!m) return NaN
  const y=+m[1], mo=+m[3], d=+(m[4]||1), h=+(m[5]||0), min=+(m[6]||0), sec=+(m[7]||0)
  if (y<1000 || mo<1 || mo>12 || !d || h>23 || min>59 || sec>59) return NaN
  const t=Date.UTC(y,mo-1,d,h,min,sec,Number(((m[8]||'')+'000').slice(0,3)))
  if (new Date(t).getUTCDate()!==d) return NaN
  const z=m[9]
  if (!z || z.length===1) return t
  const hours=+z.slice(1,3), minutes=+z.slice(-2)
  if (hours>23 || minutes>59) return NaN
  return t-(hours*60+minutes)*60000*(z[0]==='-'?-1:1)
}

function valueType(cell) {
  if (Number.isFinite(number(cell))) return 'number'
  if (Number.isFinite(dateValue(cell))) return 'date'
  return 'text'
}

// Profile a bounded cross-section to suggest fields. Aggregates always use
// all records. Names are display labels, never object keys or identifiers.
export function profile(sheet,override) {
  if (sheet.malformed) throw Error('Close the unmatched quote before analyzing this table.')
  if (!sheet.columns || !sheet.rows) throw Error('There are no records in this table.')
  let start=sheet.start?.r || 0, first
  while (start<sheet.rows) {
    first=sheet.read(start,0,sheet.columns)
    if (sheet.headers || first.some(c=>display(c).trim())) break
    start++
  }
  if (start===sheet.rows) throw Error('There are no records in this table.')
  const headings=Array.from({length:sheet.columns},(_,i)=>display(first[i]).trim().slice(0,160))
  const filled=headings.filter(Boolean)
  const plain=first.filter(c=>display(c).trim() && valueType(c)==='text')
  const size=Math.min(sheet.rows-start-1,Math.max(2,Math.min(512,Math.floor(32768/sheet.columns))))
  const stats=headings.map(()=>({sampled:0,keys:new Set(),number:0,date:0,text:0,pct:0}))
  function sample(row) {
    row.forEach((cell,j)=>{
      const val=display(cell).trim()
      if (!val) return
      const s=stats[j]
      s.keys.add(val)
      s.sampled++
      // Missing-value markers do not veto a numeric or date column. Keep
      // them verbatim for text fields and the source-row display.
      if (missing.test(val)) return
      const type=valueType(cell)
      s[type]++
      if (type==='number' && val.endsWith('%')) s.pct++
    })
  }
  for (let i=0;i<size;i++) {
    const r=start+1+Math.floor(i*(sheet.rows-start-1)/size)
    sample(sheet.read(r,0,sheet.columns))
  }
  const inferred=s=>{
    const usable=s.number+s.date+s.text
    if (s.number && s.number*3>=usable*2) return 'number'
    if (s.date && s.date*3>=usable*2) return 'date'
    return 'text'
  }
  // A mostly textual record with one measurement is still a record.
  // Require entirely textual labels and independent evidence from later
  // values. When all values are text, report the assumption in the view.
  const labels=plain.length===filled.length && !filled.some(v=>missing.test(v))
  const overlap=stats.some((s,i)=>headings[i] && s.keys.has(headings[i]))
  const typed=stats.some((s,i)=>headings[i] && inferred(s)!=='text')
  const repeated=stats.some(s=>s.keys.size<s.sampled)
  const header=sheet.headers ?? override ?? (size>0 && labels && (typed || (!overlap && repeated)) &&
    !sheet.merges?.some(m=>m.s.r===start))
  let note
  if (sheet.headers==null && override==null && size && labels && !typed)
    note=header?'Row '+(start+1)+' appears to contain headings.':'No clear headings. Row '+(start+1)+' is included as data.'
  if (!header) sample(first)
  const names=new Set(), columns=stats.map((s,index)=>{
    const label=header && headings[index] || 'Column '+columnName(index)
    let name=label
    if (names.has(label)) name+=' ('+columnName(index)+')'
    while (names.has(name)) name+='*'
    names.add(name)
    const sampled=s.sampled, unique=s.keys.size
    const type=inferred(s)
    return {index,name,type,sampled,unique,percent:type==='number' && s.pct>0 && s.pct===s.number}
  })
  const offset=start+Number(header)
  return {offset,note,schema:{columns,rows:sheet.rows-offset,header}}
}

export function textValue(cell) {
  const text=display(cell)
  if (text.length>MAX_TEXT) throw Error('A value in this column is too long to analyze without truncation.')
  return text
}
