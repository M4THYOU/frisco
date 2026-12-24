// Searchable hints must come from literal markup. The advisory location
// matcher may guess at a source position, but cannot authorize a snippet.
const fs = require('node:fs')
const path = require('node:path')
const privateTag = /^(?:input|textarea|select|option|output|script|style|template|title|noscript|iframe|xmp|noembed|noframes|plaintext|math|svg)$/i
const privateAttr = /^(?:contenteditable|hidden|data-private|data-secret|aria-hidden)$/i
const sensitive = /(?:password|secret|credential|api[_ -]?key|access[_ -]?token|bearer\s|[\w-]{32,}|\S+@\S+\.\S+)/i
const entities = {amp:'&',lt:'<',gt:'>',quot:'"',apos:"'"}
const decode = s => s.replace(/&(amp|lt|gt|quot|apos|#\d{1,7});/g,(all,name)=>{
  if (entities[name]) return entities[name]
  const cp = Number(name.slice(1))
  return cp<=0x10ffff ? String.fromCodePoint(cp) : all
})

let parser
function jsx(file,source,record) {
  if (!parser) {
    const modules = path.join(__dirname,'node_modules')
    parser = require(path.join(modules,'acorn')).Parser.extend(require(path.join(modules,'acorn-jsx'))())
  }
  function markup(node,component) {
    if (node?.type==='JSXElement') {
      const {name,attributes} = node.openingElement
      if (privateTag.test(name.name) || attributes.some(a=>privateAttr.test(a.name?.name))) return
      const attrs = Object.create(null)
      for (const a of attributes) {
        if (a.type==='JSXAttribute' && a.value?.type==='Literal') attrs[a.name.name]=a.value.value
      }
      const child = node.children[0]
      const text = node.children.length===1 && child.type==='JSXText' ? child.value : ''
      record(node.start,component,attrs,text)
    } else if (node?.type!=='JSXFragment') return
    for (const child of node.children) markup(child,component)
  }
  function visit(fn,name) {
    if (!['FunctionDeclaration','FunctionExpression','ArrowFunctionExpression'].includes(fn?.type)) return
    const component = name || fn.id?.name || path.parse(file).name
    if (fn.body.type!=='BlockStatement') return markup(fn.body,component)
    for (const s of fn.body.body) if (s.type==='ReturnStatement') markup(s.argument,component)
  }
  for (const item of parser.parse(source,{sourceType:'module',ecmaVersion:'latest'}).body) {
    const node = item.declaration || item
    if (node.type==='VariableDeclaration') for (const d of node.declarations) visit(d.init,d.id.name)
    else visit(node)
  }
}

function html(source,record) {
  // Consume quoted attributes, comments and private subtrees before looking
  // for literal text. Stop at malformed markup instead of guessing.
  const tag = /<(\/?)([a-zA-Z][\w:-]*)/y
  const attr = /\s+([\w:@.-]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s<>"'`=]+)))?/y
  const end = /\s*\/?>/y
  let pos=0, hidden='', depth=0
  while ((pos=source.indexOf('<',pos))>=0) {
    if (source.startsWith('<!--',pos)) {
      const stop=source.indexOf('-->',pos+4)
      if (stop<0) return
      pos=stop+3
      continue
    }
    const doctype=/^<!doctype\s+html\s*>/i.exec(source.slice(pos,pos+64))
    if (doctype) { pos+=doctype[0].length; continue }
    tag.lastIndex=pos
    const t=tag.exec(source)
    if (!t) return
    const start=pos, name=t[2].toLowerCase(), attrs=Object.create(null)
    pos=tag.lastIndex
    for (;;) {
      attr.lastIndex=pos
      const a=attr.exec(source)
      if (!a) break
      attrs[a[1].toLowerCase()]=a[2] ?? a[3] ?? a[4] ?? ''
      pos=attr.lastIndex
    }
    end.lastIndex=pos
    if (!end.exec(source)) return
    pos=end.lastIndex
    if (hidden && name===hidden) {
      depth+=t[1] ? -1 : 1
      if (!depth) hidden=''
      continue
    }
    if (t[1] || /^(?:input|img|meta|link|hr|br|source|area|base|col|embed|track|wbr)$/.test(name)) continue
    if (privateTag.test(name)) {
      const close=new RegExp('</'+name+'\\s*>','ig')
      close.lastIndex=pos
      if (!close.exec(source)) return
      pos=close.lastIndex
      continue
    }
    if (hidden) continue
    if (Object.keys(attrs).some(a=>privateAttr.test(a))) {
      hidden=name
      depth=1
      continue
    }
    const next=source.indexOf('<',pos)
    const text=next>=0 && next-pos<=2000 && source.startsWith('</'+name+'>',next) ? decode(source.slice(pos,next)) : ''
    record(start,'',attrs,text)
  }
}

function snippets(file,source) {
  const records=new Map()
  function record(offset,component,attrs,text) {
    if (records.size>=3000 || sensitive.test(component) || sensitive.test(text)) return
    const id=attrs.id || ''
    const names=attrs.className || attrs.class || ''
    if (sensitive.test(id) || sensitive.test(names)) return
    const classes=names.split(/\s+/).filter(c=>/^[\w:-]{1,64}$/.test(c)).slice(0,12)
    records.set(offset,{component,id:/^[a-zA-Z_][\w-]{0,63}$/.test(id) ? id : '',classes,
      text:text.replace(/\s+/g,' ').trim().slice(0,180)})
  }
  try {
    if (file.endsWith('.html')) html(source,record)
    else jsx(file,source,record)
  } catch { records.clear() }
  return records
}
module.exports = {snippets,decode}
