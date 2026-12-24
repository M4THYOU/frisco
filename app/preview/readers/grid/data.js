import {MAX_TEXT} from './records.js'

export function display(cell) {
  if (cell===undefined) return ''
  if (typeof cell==='object') return cell.text
  return String(cell)
}

export function structured(headers,rows) {
  return {
    name:'', rows:rows.length+1, columns:headers.length, headers:true,
    read(r,c,end) {
      const row = r===0 ? headers : rows[r-1]
      return row.slice(c,end).map(value=>{
        if (value===undefined) return ''
        const text = typeof value==='string' ? value : JSON.stringify(value)
        return text.length>MAX_TEXT ? text.slice(0,MAX_TEXT)+'…' : text
      })
    }
  }
}

export function numberText(text) {
  return /^[-+]?(?:\d+(?:\.\d+)?|\.\d+)(?:[eE][+-]?\d+)?%?$/.test(text)
}

// Probe only a bounded region. Very wide datasets still open without
// materializing off-screen columns or expensive derived rows.
export function describe(sheet) {
  const {rows,columns,name,malformed,merges=[],start} = sheet
  const widths = Array.from({length:columns},(_,i)=>Math.max(112,Math.min(340,Math.ceil(sheet.widths?.[i]||0))))
  const probe = Math.min(columns,128)
  const first = rows ? sheet.read(0,0,probe) : []
  const plain = first.filter(v=>typeof v==='string' && v.trim() && !numberText(v))
  const pin = sheet.headers || (plain.length>=Math.min(2,columns) && plain.length>=probe*0.65
    && !merges.some(m=>m.s.r===0))
  for (let r=0; r<Math.min(36,rows); ++r) {
    const values = r ? sheet.read(r,0,probe) : first
    values.forEach((v,c)=>{
      const text = display(v).slice(0,48)
      const size = text.length + (text.match(/[^\x00-\xff]/g)?.length || 0)
      // Leave enough room for tabular digits, the 1px rule and cell padding.
      // A 20-digit identifier should not look like a rounded or truncated ID.
      const digits = /^[\d,.%+-]+$/.test(text)
      widths[c] = Math.max(widths[c],Math.min(300,Math.ceil(27+size*(digits ? 9 : r===0 ? 8.5 : 8))))
    })
  }
  return {rows,columns,name,malformed,merges,widths,start,pin:pin?1:0}
}

// Coordinates in requests are half-open. A merged cell can be in view even
// when its anchor is outside the window.
export function readWindow(sheet,{r0,r1,c0,c1,anchors,pin}) {
  const rows = []
  for (let r=r0; r<r1; ++r) rows.push(sheet.read(r,c0,c1))
  return {
    rows, header:pin ? sheet.read(0,c0,c1) : [],
    extra:anchors.map(({r,c})=>sheet.read(r,c,c+1)[0])
  }
}
