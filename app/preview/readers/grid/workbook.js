import * as XLSX from './xlsx.js'
import {MAX_COLUMNS, MAX_ROWS, MAX_TEXT, decode} from './records.js'

// An OpenDocument file can encode millions of populated cells in a few
// bytes by repeating rows and columns. Account for those before the decoder
// expands them. Empty self-closing cells are common even in small workbooks.
async function checkRepeats(bytes,method,size) {
  if (method===8) {
    const reader = new Blob([bytes]).stream().pipeThrough(new DecompressionStream('deflate-raw')).getReader()
    const raw = new Uint8Array(size)
    let offset = 0
    for (;;) {
      const {value,done} = await reader.read()
      if (done) break
      if (offset+value.length>size) {
        await reader.cancel()
        throw new Error('Invalid worksheet size.')
      }
      raw.set(value,offset)
      offset+=value.length
    }
    bytes = raw
  } else if (method!==0) throw new Error('Unsupported worksheet compression.')
  const content = decode(bytes)
  let repeatedRows = 1, cells = 0
  const tags = /<(?:[\w.-]+:)?table-(row|cell)\b[^>]*>/g
  for (const [tag,kind] of content.matchAll(tags)) {
    if (kind==='row') {
      repeatedRows = Number(/number-rows-repeated\s*=\s*["']([^"']+)/.exec(tag)?.[1] ?? 1)
      if (!Number.isSafeInteger(repeatedRows) || repeatedRows<1 || repeatedRows>MAX_ROWS)
        throw new Error('Invalid worksheet row count.')
    } else if (!tag.endsWith('/>')) {
      const n = Number(/number-columns-repeated\s*=\s*["']([^"']+)/.exec(tag)?.[1] ?? 1)
      if (!Number.isSafeInteger(n) || n<1 || n>MAX_COLUMNS) throw new Error('Invalid worksheet column count.')
      cells+=n*repeatedRows
      if (cells>2500000) throw new Error('This OpenDocument spreadsheet exceeds the 2,500,000 cell preview limit.')
    }
  }
}

// Check the ZIP directory and local headers *before* invoking the XLSX
// decoder. Both sets of sizes are used by its decompressor. No extraction
// to disk, ZIP64, encrypted data, or nested workbook packages.
async function checkArchive(bytes) {
  const view = new DataView(bytes.buffer,bytes.byteOffset,bytes.byteLength)
  const short = p => view.getUint16(p,true)
  const long = p => view.getUint32(p,true)
  const invalid = () => { throw new Error('Invalid or unsupported workbook archive.') }
  let tail = bytes.length-22
  while (tail>=0 && tail>=bytes.length-65557 && long(tail)!==0x06054b50) --tail
  if (tail<0 || long(tail)!==0x06054b50 || short(tail+8)!==short(tail+10)) invalid()
  let pos = long(tail+16), total = 0
  const count = short(tail+10)
  if (!count || count>4096) invalid()
  function checkExtra(start,end) {
    for (let p=start;p<end;p+=4+short(p+2)) if (short(p)===1) invalid()
  }
  for (let n=0; n<count; ++n) {
    if (pos+46>tail || long(pos)!==0x02014b50) invalid()
    const local = long(pos+42)
    if (local+30>tail || long(local)!==0x04034b50) invalid()
    if (short(local+6)&0x2041) throw new Error('Open an unencrypted copy of this workbook.')
    const packed = long(pos+20), size = long(pos+24)
    const fileExtra = local+30+short(local+26)
    const entryExtra = pos+46+short(pos+28)
    checkExtra(fileExtra,fileExtra+short(local+28))
    checkExtra(entryExtra,entryExtra+short(pos+30))
    const start = fileExtra+short(local+28)
    if (start+packed>tail || long(local+18)>packed || long(local+22)>size) invalid()
    if (size>64*1024*1024 || (total+=size)>128*1024*1024)
      throw new Error('This workbook exceeds the decompressed preview limit (64 MiB per part, 128 MiB overall).')
    const name = new TextDecoder().decode(bytes.subarray(local+30,fileExtra))
    if (/^(?:\.\/)?content\.xml$/i.test(name))
      await checkRepeats(bytes.subarray(start,start+packed),short(local+8),size)
    pos=entryExtra+short(pos+30)+short(pos+32)
  }
}

function clipped(text) {
  return text.length>MAX_TEXT ? text.slice(0,MAX_TEXT)+'…' : text
}

function cellValue(cell,options) {
  if (!cell) return ''
  const formula = cell.f ? clipped('='+cell.f) : ''
  let text = clipped(cell.w ?? (cell.v==null ? formula : String(cell.v)))
  if (!formula && cell.t==='s') return text
  const numeric = cell.t==='n' && Number.isFinite(cell.v)
  const format = numeric && typeof cell.z==='string' && cell.z!=='General' ? cell.z : ''
  const date = format && XLSX.SSF.is_date(format)
  // Some OpenDocument writers cache the raw serial in the display field.
  // Preserve genuine formatted labels, but use the style for a bare number.
  if (format && format.length<=256 && text===String(cell.v)) {
    const dateOnly = date && /y/i.test(format) && /d/i.test(format) && !/[hs]/i.test(format)
    try { text = clipped(XLSX.SSF.format(dateOnly ? 'yyyy-mm-dd' : format,cell.v,options)) }
    catch { /* Keep the cached value when a custom format is unsupported. */ }
  }
  const raw = numeric && !date && !/^\d{4}[-/]\d{1,2}[-/]\d{1,2}/.test(text) ? cell.v : null
  const value={text, formula, numeric:cell.t==='n',raw}
  // Decode the serial with the workbook's calendar, independent of the
  // locale of the display label. Ignore elapsed times and Excel's day 60.
  if (date && /[dy]/i.test(format.replace(/"[^"]*"|\[[^\]]*\]|\\./g,''))) {
    const t=XLSX.SSF.parse_date_code(cell.v,options)
    if (t?.d && !(t.y===1900 && t.m===2 && t.d===29))
      value.epoch=Date.UTC(t.y,t.m-1,t.d,t.H,t.M,t.S,Math.round(t.u*1000))
  }
  return value
}

export async function workbook(bytes, ext) {
  const legacy = bytes[0]===0xd0 && bytes[1]===0xcf
  if (legacy && ext!=='xls') throw new Error('Open an unencrypted copy of this workbook.')
  if (!legacy && (bytes[0]!==80 || bytes[1]!==75))
    throw new Error('This file is not an Excel or OpenDocument workbook.')
  if (legacy) XLSX.set_cptable(await import('./cpexcel.js'))
  else await checkArchive(bytes)
  const book = XLSX.read(bytes,{type:'array', dense:true, nodim:true, cellFormula:true,
    cellHTML:false, cellStyles:true, cellNF:true, bookVBA:false, bookFiles:false})
  const options={date1904:!!book.Workbook?.WBProps?.date1904}
  const sheets = []
  for (let index=0; index<book.SheetNames.length; ++index) {
    const name = book.SheetNames[index]
    if (book.Workbook?.Sheets?.[index]?.Hidden) continue
    const sheet = book.Sheets[name]
    if (!sheet || sheet['!type'] && sheet['!type']!=='sheet') continue
    const data = sheet['!data'] || []
    const bounds = sheet['!ref'] && XLSX.utils.decode_range(sheet['!ref'])
    const merges = sheet['!merges'] || []
    if (merges.length>20000) throw new Error('This workbook contains too many merged cells.')
    let rows = Math.max(data.length,bounds ? bounds.e.r+1 : 0)
    let columns = bounds ? bounds.e.c+1 : 0
    for (const {e} of merges) {
      rows = Math.max(rows,e.r+1)
      columns = Math.max(columns,e.c+1)
    }
    if (rows>MAX_ROWS || columns>MAX_COLUMNS) throw new Error('This worksheet exceeds the Excel grid size.')
    // The generated range often begins at A1 even for a sparse or empty
    // sheet. Land on meaningful content without renumbering the coordinates.
    let start
    for (let r=0; r<data.length; ++r) {
      if (!data[r]) continue
      // Repeated OpenDocument values may extend beyond the reported range.
      columns = Math.max(columns,data[r].length)
      if (columns>MAX_COLUMNS) throw new Error('This worksheet exceeds the Excel grid size.')
      if (start) continue
      const c = data[r].findIndex(cell=>cell?.v!=null || cell?.f)
      if (c>=0) start={r,c}
    }
    if (!start) rows=columns=0
    sheets.push({
      rows, columns, merges, name, start,
      widths:(sheet['!cols']||[]).map(col=>col?.wpx || (col?.wch || 0)*8),
      read(r,c,end) {
        return (data[r] || []).slice(c,end).map(cell=>cellValue(cell,options))
      }
    })
  }
  if (!sheets.length) throw new Error('The workbook has no visible worksheets.')
  return sheets
}
