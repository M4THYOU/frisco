import {MAX_ROWS} from '../grid/records.js'
import {lazyRows,limitTokens,SourceOnly} from './common.js'

function parse(text) {
  // Preserve original numeric tokens, including long identifiers, trailing
  // zeroes, and nested values later serialized into a single cell.
  return JSON.parse(text,(_key,value,context)=>
    typeof value==='number' && String(value)!==context.source ? JSON.rawJSON(context.source) : value)
}

function kind(v) {
  if (v===null) return 'null'
  if (typeof v!=='object') return typeof v
  if (JSON.isRawJSON(v)) return 'number'
  return Array.isArray(v)?'array':'object'
}

function display(v) {
  return typeof v==='string' ? v : JSON.stringify(v)
}

function jsonEntry(name,data,key,isLines=false) {
  const type=isLines?'array':kind(data)
  if (type!=='array' && type!=='object') {
    return {name,key,type,value:JSON.stringify(data)}
  }
  const keys=type==='object'?Object.keys(data):null
  const size=keys?keys.length:data.length
  const unit=keys?'field':isLines?'record':'item'
  const value=size.toLocaleString()+' '+unit+(size===1?'':'s')
  return {name,key,type,size,value,*children() {
    for (let i=0;i<size;i++) {
      const prop=keys?keys[i]:String(i)
      const childName=keys?prop||'""':isLines?'Line '+(i+1):'['+i+']'
      // JSON Pointer escaping keeps literal slashes and tildes unambiguous.
      const path=key+'/'+prop.replaceAll('~','~0').replaceAll('/','~1')
      yield jsonEntry(childName,data[prop],path)
    }
  }}
}

function records(items,prefix,scan=i=>items[i]) {
  if (items.length>=MAX_ROWS) return
  const fields=new Set()
  let first,valid=true
  for (let i=0;i<items.length;i++) {
    // Scan every JSONL record even after discovering incompatible shapes.
    const item=scan(i)
    if (!valid) continue
    const type=kind(item)
    const shape=type==='object'||type==='array'?type:'scalar'
    first??=shape
    if (shape!==first) valid=false
    if (!valid || shape==='scalar') continue
    for (const key of Object.keys(item)) {
      fields.add(key)
      // Keep very wide, sparse collections in the tree.
      if (fields.size>1024) { valid=false; break }
    }
  }
  if (!valid) return
  if (first==='scalar') {
    return {prefix,headers:['Value'],rows:lazyRows(items.length,i=>[display(items[i])])}
  }
  if (!fields.size) return
  const keys=[...fields]
  const headers=first==='array'?keys.map(k=>'['+k+']'):keys.map(k=>k||'""')
  return {prefix,headers,rows:lazyRows(items.length,i=>{
    const obj=items[i]
    return keys.map(k=>Object.hasOwn(obj,k)?display(obj[k]):'')
  })}
}

// Retain only offsets. Validate and collect column names once using the fast
// parser, then decode exact tokens only for rows displayed in Table or Tree.
function readLines(text) {
  const starts=new Uint32Array(Math.min(text.length,MAX_ROWS))
  const endings=/\r\n?|\n/g
  let count=0
  for (let offset=0;offset<text.length;) {
    if (count>=MAX_ROWS-1) throw new SourceOnly('Too many records for the grid. Showing searchable source.')
    starts[count++]=offset
    offset=endings.exec(text)?endings.lastIndex:text.length
    if (offset-starts[count-1]>8*1024*1024) throw new SourceOnly('Large JSON record. Showing searchable source.')
  }
  const line=i=>text.slice(starts[i],i===count-1?text.length:starts[i+1])
  const data=lazyRows(count,i=>parse(line(i)))
  const table=records(data,'jsonl',i=>{
    const record=line(i)
    limitTokens(record,/[,{\[]/g,250000)
    try { return JSON.parse(record) }
    catch { throw new SourceOnly('Invalid JSON on line '+(i+1)+'. Showing source.') }
  })
  return {tree:jsonEntry('Records',data,'jsonl:',true),table}
}

export function readJson(text,lines) {
  if (lines) return readLines(text)
  limitTokens(text,/[,{\[]/g,1600000)
  let value
  try { value=parse(text) }
  catch { throw new SourceOnly('Could not parse this JSON. Showing source.') }
  const table=Array.isArray(value) && value.length ? records(value,'json') : null
  return {tree:jsonEntry('Root',value,'json:'),table}
}
