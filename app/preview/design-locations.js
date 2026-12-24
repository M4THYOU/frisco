// Advisory markup locations only. Never use a location as a write target.
// Scan the trusted project once. Keep literal hints, never source excerpts.
const fs = require('node:fs/promises')
const {constants} = require('node:fs')
const path = require('node:path')
const {snippets,decode} = require('./design-snippets')

const ignored = /(^|[_.-])(api|server|backend|middleware|routes?|actions?|node_modules|dist|vendor|build|tests?|spec|stories|config|env|credentials?|secrets?|private|auth|keys?|tokens?|db|database|lib|utils?|scripts?)([_.-]|$)/i
const tags = new Set(('main header footer nav section aside article div span p a button input select textarea label summary details '+
  'h1 h2 h3 h4 h5 h6 ul ol li dl dt dd img video picture figure figcaption blockquote pre code strong em small b i form fieldset '+
  'table tr th td thead tbody svg canvas').split(' '))
const normalize = s => (s || '').replace(/\s+/g,' ').trim().slice(0,180)

module.exports = async function indexLocations(root) {
  const index = new Map()
  let entries = 1600, files = 240, bytes = 4*1024*1024, remaining = 16000
  const full = () => entries<=0 || files<=0 || bytes<=0 || remaining<=0

  function scan(file,source) {
    if (source.includes('\0') || /['"]use server['"]/.test(source)) return
    const visual = snippets(file,source)
    let line = 1, start = 0
    // Skip comments and literal script/style bodies. Attribute expressions
    // and generated component markup may have no reliable literal match.
    const pattern = /<!--|\{\/\*|<([a-z][a-z0-9]*)\b([^<>]{0,2048})>/g
    for (let m; remaining && (m=pattern.exec(source));) {
      const [,tag,attrs] = m
      if (!tag || tag==='script' || tag==='style') {
        const close = tag ? '</'+tag+'>' : m[0]==='<!--' ? '-->' : '*/}'
        const end = source.indexOf(close,pattern.lastIndex)
        if (end<0) break
        pattern.lastIndex = end+close.length
        continue
      }
      if (!tags.has(tag)) continue
      for (;start<m.index;start++) if (source[start]==='\n') line++
      const id = attrs.match(/\sid\s*=\s*['"]([\w-]+)['"]/)?.[1]
      const classes = attrs.match(/\sclass(?:Name)?\s*=\s*['"]([^'"]+)['"]/)?.[1].split(/\s+/).slice(0,48) || []
      const text = normalize(decode(source.slice(pattern.lastIndex,pattern.lastIndex+2000).split(/[<{]/,1)[0]))
      if (!index.has(tag)) index.set(tag,[])
      index.get(tag).push({file,line,id,classes,text,visual:visual.get(m.index)})
      remaining--
    }
  }
  async function read(file) {
    const location = path.join(root,file)
    if (await fs.realpath(location)!==location) return
    const handle = await fs.open(location,constants.O_RDONLY|constants.O_NOFOLLOW|constants.O_NONBLOCK)
    try {
      const stat = await handle.stat()
      if (!stat.isFile() || stat.nlink!==1 || stat.size>Math.min(256*1024,bytes) || await fs.realpath(location)!==location) return
      files--
      bytes -= stat.size
      const buf = Buffer.alloc(stat.size)
      if ((await handle.read(buf)).bytesRead===stat.size) scan(file,buf.toString())
    } finally { await handle.close() }
  }
  async function walk(dir,depth) {
    const folder = path.join(root,dir)
    if (full() || depth>8 || await fs.realpath(folder)!==folder) return
    for await (const entry of await fs.opendir(folder)) {
      if (full()) break
      entries--
      const name = entry.name
      if (!/^[\w()[\]-][\w.()[\]-]{0,120}$/.test(name) || ignored.test(name)) continue
      const file = path.join(dir,name)
      if (entry.isDirectory()) await walk(file,depth+1).catch(()=>{})
      else if (entry.isFile() && /\.(jsx?|tsx|html)$/.test(name)) await read(file).catch(()=>{})
    }
  }
  // Optional roots are absent in most projects. A missing hint never blocks editing.
  await read('index.html').catch(()=>{})
  for (const dir of ['app','pages','components','src']) await walk(dir,1).catch(()=>{})

  function lookup({tag,selector,id,classes=[],text}) {
    const candidates = index.get(tag) || []
    const wanted = id || selector?.match(/^#([\w-]+)$/)?.[1]
    const label = normalize(text)
    const results = []
    for (const row of candidates) {
      if (wanted && row.id && wanted!==row.id) continue
      const score = (wanted && wanted===row.id ? 100 : 0) + (label && label===row.text ? 50 : 0) +
        classes.filter(name=>row.classes.includes(name)).length
      if (score || candidates.length===1) results.push({row,score})
    }
    return results.sort((a,b)=>b.score-a.score).slice(0,4).map(({row})=>({file:row.file,line:row.line,tag}))
  }
  lookup.search = term => {
    if (typeof term!=='string' || term.length>120 || !term.trim()) return []
    const query = normalize(term).toLowerCase()
    const found = []
    for (const [tag,rows] of index) for (const {file,line,visual} of rows) {
      if (!visual) continue
      const {component,id,classes,text} = visual
      const cls = classes.find(c=>/^[a-zA-Z_][\w-]*$/.test(c))
      const selector = id ? '#'+id : cls ? tag+'.'+cls : tag
      const fields = [tag,selector,text,component,...classes,...classes.map(c=>'.'+c)]
      const score = fields.some(v=>v.toLowerCase()===query) ? 2 :
        fields.some(v=>v.toLowerCase().includes(query)) ? 1 : 0
      if (!score || (found.length===6 && score<=found[5].score)) continue
      found.push({score,detail:{selector,file,line,tag,component,classes:[...classes],text}})
      found.sort((a,b)=>b.score-a.score)
      if (found.length>6) found.pop()
    }
    return found.map(match=>match.detail)
  }
  return lookup
}
