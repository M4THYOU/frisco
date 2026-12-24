import {MAX_ROWS} from '../grid/records.js'
import {lazyRows,limitTokens,SourceOnly} from './common.js'

function childNodes(node) {
  return Array.from(node.childNodes).filter(child=>
    child.nodeType===1 || (child.nodeType===3||child.nodeType===4) && child.nodeValue.trim())
}

function xmlEntry(node,path) {
  const key='xml:'+path
  const name=node.nodeName
  const nodes=childNodes(node)
  if (!node.attributes.length && !nodes.some(n=>n.nodeType===1)) {
    return {name,key,value:nodes.length?node.textContent:'(empty)'}
  }
  const size=node.attributes.length+nodes.length
  return {name,key,value:size+' '+(size===1?'item':'items'),size,type:'object',*children(){
    const indices=new Map()
    for (const attr of node.attributes) {
      yield {name:'@'+attr.name,key:key+'/@'+attr.name,value:attr.value}
    }
    for (const child of nodes) {
      const tag=child.nodeType===1?child.nodeName:'#text'
      const n=(indices.get(tag)||0)+1
      indices.set(tag,n)
      const childPath=path+'/'+tag+'['+n+']'
      if (child.nodeType===1) yield xmlEntry(child,childPath)
      else yield {name:tag,key:'xml:'+childPath,value:child.nodeValue}
    }
  }}
}

function gpxTable(root) {
  const rows=[]
  const columns=new Set(['Type','Latitude','Longitude'])
  const titles={ele:'Elevation (m)',time:'Time',name:'Name',desc:'Description'}
  function fields({node,type,group,segment},keysOnly=false) {
    const values=new Map([['Type',type],['Latitude',keysOnly?'':node.getAttribute('lat')],['Longitude',keysOnly?'':node.getAttribute('lon')]])
    if (group) values.set(type,group)
    if (segment) values.set('Segment',segment)
    // Preserve optional fields and extension metrics (e.g. Garmin heart rate).
    // Group and repeated field names remain distinct rather than overwriting.
    function collect(parent,prefix,depth) {
      if (depth>24) return
      for (const child of parent.children) {
        if (values.size>1024) return
        const tag=child.localName
        const key=depth===0 && Object.hasOwn(titles,tag)?titles[tag]:prefix+child.nodeName
        if (child.childElementCount) {
          collect(child,tag==='extensions'?'':key+' / ',depth+1)
        } else {
          let label=key
          for (let n=2;values.has(label);n++) label=key+' '+n
          values.set(label,keysOnly?'':child.textContent.trim())
        }
      }
    }
    collect(node,'',0)
    return values
  }
  // Hold references into the detached tree. Extract values for the visible
  // window only instead of retaining a second copy of every coordinate.
  function point(node,type,group,segment) {
    if (columns.size>1024 || rows.length>=MAX_ROWS) return
    const entry={node,type,group,segment}
    for (const key of fields(entry,true).keys()) columns.add(key)
    rows.push(entry)
  }
  let route=0,track=0
  for (const node of root.children) {
    const tag=node.localName
    if (tag==='wpt') point(node,'Waypoint')
    if (tag!=='trk' && tag!=='rte') continue
    const number=tag==='trk'?++track:++route
    let name=String(number)
    for (const field of node.children) if (field.localName==='name') name=field.textContent.trim()||name
    let segment=0
    for (const field of node.children) {
      if (tag==='rte' && field.localName==='rtept') point(field,'Route',name)
      if (tag==='trk' && field.localName==='trkseg') {
        segment++
        for (const entry of field.children) {
          if (entry.localName==='trkpt') point(entry,'Track',name,String(segment))
        }
      }
    }
  }
  if (!rows.length || rows.length>=MAX_ROWS || columns.size>1024) return
  const headers=[...columns]
  return {headers,prefix:'gpx',rows:lazyRows(rows.length,i=>{
    const values=fields(rows[i])
    return headers.map(name=>values.get(name)??'')
  })}
}

export function readXml(text) {
  // No entity loading or expansion. The source remains available for DTDs.
  if (/<!(?:DOCTYPE|ENTITY)\b/i.test(text)) throw new SourceOnly('This XML declares a DTD or entities. Showing source only.')
  limitTokens(text,/</g,1200000)
  const doc=new DOMParser().parseFromString(text,'application/xml')
  const root=doc.documentElement
  // Chromium inserts an XHTML error node inside a partially parsed document.
  if (!root || doc.getElementsByTagNameNS('http://www.w3.org/1999/xhtml','parsererror').length) {
    throw new SourceOnly('Could not parse this XML. Showing source.')
  }
  const tree=xmlEntry(root,'/'+root.nodeName+'[1]')
  const table=root.localName==='gpx'?gpxTable(root):null
  return {tree,table}
}
