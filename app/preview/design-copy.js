// Resolve one literal leaf. A location hint is never sufficient on its own.
// The selected project supplies data only, including when parsing JSX.
const fs=require('node:fs')
const path=require('node:path')
const unavailable='Choose a single, unchanged text label in the page source.'
const unsupported=()=>{ throw Error(unavailable) }
const labels=/^(h[1-6]|p|a|span|button|label|summary|li|dt|dd|div|strong|em|small|b|i|figcaption|blockquote|th|td)$/
const hidden=/^(script|style|textarea|title|noscript|iframe|xmp|noembed|noframes)$/
const encode=text=>text.replace(/[&<>{}%]/g,ch=>'&#'+ch.charCodeAt(0)+';')
const entities={amp:'&',lt:'<',gt:'>',quot:'"',apos:"'"}
const decode=text=>text.replace(/&(amp|lt|gt|quot|apos|#\d{1,7});/g,(_,name)=>
  entities[name] || String.fromCodePoint(Number(name.slice(1))))
const planned=new WeakMap()

// Only a freshly parsed plan carries the private source range. Serialized
// plans, clones and arbitrary strings cannot authorize filesystem changes.
function checkedCopy(root,plan,original) {
  const range=planned.get(plan)
  if (!range || range.root!==root) unsupported()
  const {start,end}=range
  const literal=plan.before.slice(start,end)
  let after=plan.after
  if (original!==undefined) {
    // Preserve the spelling of entities (e.g. &amp;) on undo. A journal can
    // select a safe spelling of the requested label, never supply markup.
    if (!plain(original) || decode(original)!==plan.newText) unsupported()
    after=plan.before.slice(0,start)+original+plan.before.slice(end)
  }
  if (Buffer.byteLength(after)>256*1024) unsupported()
  return {literal,after}
}

function plain(raw) {
  return typeof raw==='string' && raw.length<=2000 &&
    !/[<{}\x00-\x1f]|%[\w.]+%|\/\* (?:End )?Frisco design \*\//.test(raw)
}

function read(root,file) {
  if (!file.startsWith(root+path.sep) || fs.realpathSync(file)!==file) unsupported()
  const fd=fs.openSync(file,fs.constants.O_RDONLY|fs.constants.O_NOFOLLOW|fs.constants.O_NONBLOCK)
  try {
    const stat=fs.fstatSync(fd)
    if (!stat.isFile() || stat.nlink!==1 || stat.size>256*1024 || fs.realpathSync(file)!==file) unsupported()
    const bytes=fs.readFileSync(fd)
    const text=bytes.toString()
    if (text.includes('\0') || !bytes.equals(Buffer.from(text)) || /['"]use server['"]/.test(text)) unsupported()
    return text
  } finally { fs.closeSync(fd) }
}

// Only simple HTML. Consume entire tags (including quoted attributes) and
// raw-text regions, and decline unsupported constructs rather than recovering.
function html(source,tag,visit,canvas=false,onTitle=null) {
  const token=/<(\/?)([a-zA-Z][\w:-]*)(?:[ \t\r\n\f]+[\w:@.-]+(?:[ \t\r\n\f]*=[ \t\r\n\f]*(?:"[^"]*"|'[^']*'|[^\s<>"'`=]+))?)*[ \t\r\n\f]*\/?>/y
  let pos=0, inHead=false
  for (;;) {
    const at=source.indexOf('<',pos)
    if (at<0) return
    if (source.startsWith('<!--',at)) {
      const end=source.indexOf('-->',at+4)
      if (end<0 || /^-?>|--!>|<!--/.test(source.slice(at+4,end))) unsupported()
      pos=end+3
      continue
    }
    const doctype=/^<!doctype\s+html\s*>/i.exec(source.slice(at,at+64))
    if (doctype) { pos=at+doctype[0].length; continue }
    token.lastIndex=at
    const item=token.exec(source)
    if (!item) unsupported()
    pos=token.lastIndex
    const name=item[2].toLowerCase()
    if (name==='head') inHead=!item[1]
    if (name==='body') inHead=false
    if (item[1]) continue
    if (/^(template|plaintext|math)$/.test(name) || (!canvas && name==='svg')) unsupported()
    if (hidden.test(name)) {
      const close=new RegExp('</'+name+'[ \\t\\r\\n\\f]*>','ig')
      close.lastIndex=pos
      const end=close.exec(source)
      if (!end || (name==='script' && source.slice(pos,end.index).includes('<!--'))) unsupported()
      if (inHead && name==='title') onTitle?.(pos,end.index)
      pos=close.lastIndex
    } else if (name===tag) {
      const end=source.indexOf('<',pos)
      if (end>=0 && source.startsWith('</'+tag+'>',end)) {
        // Consume whole quoted values so title="id='hero'" is never an ID.
        const attrs=item[0].matchAll(/"[^"]*"|'[^']*'|\sid\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/gi)
        const ids=Array.from(attrs,m=>m[1]??m[2]??m[3]).filter(v=>v!==undefined)
        visit(at,pos,end,decode(source.slice(pos,end)),ids.length===1?ids[0]:undefined)
      }
    }
  }
}

let parser
function jsx(source,tag,visit) {
  if (!parser) {
    const modules = path.join(__dirname,'node_modules')
    parser=require(path.join(modules,'acorn')).Parser.extend(require(path.join(modules,'acorn-jsx'))())
  }
  // Walk only JSX returned directly by top-level components. Ignore all
  // attribute expressions, conditional branches, callbacks and templates.
  function markup(node) {
    if (node?.type==='JSXElement') {
      const name=node.openingElement.name.name
      if (hidden.test(name) || name==='template') return
      const child=node.children[0]
      if (name===tag && node.children.length===1 && child.type==='JSXText') {
        const ids=node.openingElement.attributes.filter(a=>a.type==='JSXSpreadAttribute' || a.name?.name==='id')
        const id=ids.length===1 && ids[0].value?.type==='Literal' ? ids[0].value.value : undefined
        visit(node.start,child.start,child.end,child.value,id)
      }
    } else if (node?.type!=='JSXFragment') return
    for (const child of node.children) markup(child)
  }
  function component(node) {
    if (!['FunctionDeclaration','FunctionExpression','ArrowFunctionExpression'].includes(node?.type)) return
    if (node.body.type!=='BlockStatement') return markup(node.body)
    for (const statement of node.body.body) if (statement.type==='ReturnStatement') markup(statement.argument)
  }
  for (const item of parser.parse(source,{ecmaVersion:'latest',sourceType:'module'}).body) {
    const node=item.declaration || item
    if (node.type==='VariableDeclaration') for (const decl of node.declarations) component(decl.init)
    else component(node)
  }
}

// File-system routes are evidence only. Never concatenate a URL into a path.
// Dynamic segments, rewrites and unsupported route conventions fail closed.
function routeMatches(file,pathname,hasId) {
  const local=file.replace(/^src\//,'').replace(/\.(jsx?|tsx)$/,'')
  let route
  if (local.startsWith('pages/')) {
    if (/^pages\/_/.test(local)) return false
    route=local.slice(5).replace(/\/index$/,'')
  } else if (local.startsWith('app/') && local.endsWith('/page')) {
    route=local.slice(3,-5).replace(/\/\([\w-]+\)(?=\/|$)/g,'')
  } else {
    // Shared components have no route of their own. Require a stable ID.
    return hasId
  }
  return !/[\[\]()]/.test(route) && route===pathname.replace(/\/$/,'')
}

function planCopy(project,locations,target,newText,pathname) {
  const {root,framework}=project
  const {tag,text,selector}=target
  if (!labels.test(tag) || !text || text.length>=180 || target.children?.length ||
      typeof selector!=='string' || !selector || !Array.isArray(locations) || locations.length>4) unsupported()
  if (typeof newText!=='string' || newText===text || !newText || newText.length>=180 ||
      newText.trim()!==newText || /[\x00-\x1f\x7f]|  |[\u2028\u2029]|\/\* (?:End )?Frisco design \*\//.test(newText) ||
      Buffer.from(newText).toString()!==newText) throw Error('Use a different short, single-line label.')
  const wanted=selector.match(/^#([\w-]+)$/)?.[1]
  const files=new Map()
  for (const {file,line,tag:kind} of locations) {
    if (tag!==kind || !Number.isSafeInteger(line) || line<1 || typeof file!=='string') unsupported()
    if (file==='index.html' && framework==='next') unsupported()
    if (pathname!==undefined && framework==='next' && !routeMatches(file,pathname,!!wanted)) continue
    if (file!=='index.html' && (framework==='static' ||
        !/^(app|pages|src|components)\/(?:[\w()[\]-][\w.()[\]-]*\/)*[\w()[\]-][\w.()[\]-]*\.(jsx?|tsx)$/.test(file) ||
        /(^|[\/_.-])(server|api|node_modules|private|secrets?|config|env|auth|credentials?)([\/_.-]|$)/i.test(file))) unsupported()
    if (!files.has(file)) files.set(file,new Set())
    files.get(file).add(line)
  }
  let plan
  for (const [name,lines] of files) {
    const file=path.join(root,name)
    const before=read(root,file)
    const scan=name==='index.html'?html:jsx
    try {
      scan(before,tag,(at,start,end,value,id)=>{
        // A duplicate destination would make the reverse edit ambiguous.
        if (value===newText) unsupported()
        if (value!==text) return
        if (wanted && id!==wanted) unsupported()
        if (plan || !lines.has(before.slice(0,at).split('\n').length)) unsupported()
        const raw=before.slice(start,end)
        if (!plain(raw) || decode(raw)!==text) unsupported()
        const after=before.slice(0,start)+encode(newText)+before.slice(end)
        plan=Object.freeze({file,name,before,after,oldText:text,newText,selector})
        planned.set(plan,{root,start,end})
      })
    } catch { unsupported() }
  }
  return plan || unsupported()
}

// Canvas source is already in memory. Never create a filesystem plan.
function canvasCopy(source,target,text,title) {
  if (!labels.test(target.tag) || target.children.length || !target.text ||
      !text.trim() || /[\x00-\x1f]/.test(text)) return
  let range, metadata
  html(source,target.tag,(_,start,end,value)=>{
    if (value.trim()!==target.text) return
    if (range) unsupported()
    range={start,end}
  },true,(start,end)=>{ metadata ??= {start,end} })
  if (!range) return
  const {start,end}=range
  const encoded=encode(text)
  const next=source.slice(0,start)+encoded+source.slice(end)
  if (!title || !metadata || metadata.end>start) return next
  return next.slice(0,metadata.start)+encode(title)+next.slice(metadata.end)
}

module.exports={planCopy,checkedCopy,canvasCopy}
