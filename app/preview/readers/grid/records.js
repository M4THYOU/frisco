// Keep the source text and one offset per logical row. This avoids allocating
// millions of tiny strings and preserves leading zeroes, blanks and formulas.
export const MAX_ROWS = 1048576
export const MAX_COLUMNS = 16384
export const MAX_TEXT = 65536

export function decode(bytes) {
  if (bytes[0] === 255 && bytes[1] === 254) return new TextDecoder('utf-16le').decode(bytes)
  if (bytes[0] === 254 && bytes[1] === 255) return new TextDecoder('utf-16be').decode(bytes)
  // Older spreadsheet exports may omit the UTF-16 byte order mark.
  let even = 0, odd = 0
  const sample = bytes.subarray(0,512)
  for (let i=0; i<sample.length; ++i) if (!sample[i]) i%2 ? ++odd : ++even
  if (Math.max(even,odd)>sample.length/5 && Math.min(even,odd)<sample.length/20)
    return new TextDecoder(odd>even ? 'utf-16le' : 'utf-16be').decode(bytes)
  try { return new TextDecoder('utf-8',{fatal:true}).decode(bytes) }
  catch { return new TextDecoder('windows-1252').decode(bytes) }
}

// A quoted field may contain the separator, doubled quotes, or CR/LF. Index
// and read with the same scanner, materializing only the requested cells.
function record(text, start, separator, out, first, end) {
  let i = start, cols = 0, broken = false
  do {
    const a = i
    let quoteEnd = -1
    if (text[i] === '"') {
      ++i
      while (i<text.length) {
        if (text[i++] !== '"') continue
        if (text[i] !== '"') { quoteEnd = i-1; break }
        ++i
      }
      if (quoteEnd<0) broken = true
    }
    while (i<text.length && text[i]!==separator && text[i]!=='\r' && text[i]!=='\n') ++i
    if (out && cols>=first && cols<end) {
      const raw = quoteEnd<0 ? text.slice(a,i) :
        text.slice(a+1,quoteEnd).replaceAll('""','"') + text.slice(quoteEnd+1,i)
      out[cols-first] = raw.length>MAX_TEXT ? raw.slice(0,MAX_TEXT)+'…' : raw
    }
    ++cols
    if (text[i]!==separator || cols>=end) break
    ++i
  } while (i<=text.length)
  if (text[i]==='\r') ++i
  if (text[i]==='\n') ++i
  return {next:i,cols,broken}
}

const separators = ['\t',',',';','|']
function detect(text, ext) {
  const directive = /^sep=([,;|\t])(?:\r\n?|\n)/i.exec(text)
  if (directive) return {separator:directive[1],start:directive[0].length}
  if (ext==='tsv') return {separator:'\t',start:0}
  let best = 0, separator = ''
  for (const candidate of separators) {
    let votes = 0, records = 0, pos = 0
    const frequencies = new Map()
    while (records<24 && pos<text.length) {
      const {next,cols,broken} = record(text,pos,candidate,null,0,Infinity)
      if (broken) break // Last sampled record may be incomplete.
      const blank = next-pos<3 && !text.slice(pos,next).trim() && cols===1
      pos = next
      if (blank) continue
      ++records
      if (cols===1) continue
      ++votes
      frequencies.set(cols,(frequencies.get(cols) || 0)+1)
    }
    for (const [width,count] of frequencies) {
      if (ext==='txt' && (count<2 || count/records<0.8)) continue
      const score = count*4 + votes + Math.min(1,width/64) + (candidate==='\t' ? .05 : 0)
      if (score>best) { separator=candidate; best=score }
    }
  }
  return {separator:separator || (ext==='csv' ? ',' : ''),start:0}
}

export function isDelimited(ctx) {
  return !!detect(decode(ctx.bytes.subarray(0,65536)),'txt').separator
}

export function delimited(bytes,ext) {
  const text = decode(bytes)
  const {separator,start} = detect(text.slice(0,65536),ext)
  if (!separator) throw new Error('Could not identify the field separator.')
  if (text.includes('\0')) throw new Error('This file contains binary data.')
  const offsets = new Uint32Array(Math.min(text.length,MAX_ROWS))
  let rows = 0, columns = 0, malformed = false
  for (let pos=start; pos<text.length;) {
    if (rows>=MAX_ROWS) throw new Error('This file exceeds the 1,048,576 row preview limit.')
    offsets[rows++] = pos
    const {next,cols,broken} = record(text,pos,separator,null,0,Infinity)
    if (cols>MAX_COLUMNS) throw new Error('This table exceeds the 16,384 column preview limit.')
    pos = next
    malformed ||= broken
    columns = Math.max(columns,cols)
  }
  return {
    rows, columns, name:'', malformed,
    read(r,c,end) {
      const result = []
      if (r<rows) record(text,offsets[r],separator,result,c,end)
      return result
    }
  }
}
