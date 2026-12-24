import {decode} from '../grid/records.js'
import {SourceOnly} from './common.js'
import {readJson} from './json.js'
import {readXml} from './xml.js'
import {renderSource} from './source.js'
import {renderTree} from './tree.js'

function decodeDocument(bytes,ext) {
  if (!['xml','gpx','html','htm'].includes(ext)) return decode(bytes)
  const head=String.fromCharCode(...bytes.subarray(0,512))
  if (!/^(?:\xef\xbb\xbf|\xfe\xff|\xff\xfe)/.test(head)) {
    const declared=head.match(/^\s*<\?xml[^>]*encoding\s*=\s*["']([^"']+)["']/i)?.[1]
      || head.match(/<meta\b[^>]*\bcharset\s*=\s*["']?\s*([\w-]+)/i)?.[1]
    if (declared) {
      try { return new TextDecoder(declared,{fatal:true}).decode(bytes) } catch {}
    }
  }
  return decode(bytes)
}

async function interpret(ctx,text) {
  const {ext}=ctx
  if (!text.length || ext==='txt') return {}
  // Reserve space for the expanded tree as well as the original. Very large
  // files remain readable and searchable in the bounded source pager.
  if (['html','htm','md','markdown'].includes(ext)) {
    if (text.length>8*1024*1024) throw new SourceOnly('Large document. Showing searchable source.')
    const {readDocument}=await import('./document.js')
    return readDocument(ctx,text,ext==='md'||ext==='markdown')
  }
  if (['json','jsonl','ndjson'].includes(ext)) {
    if (ext==='json' && text.length>40*1024*1024) throw new SourceOnly('Large JSON document. Showing searchable source.')
    return readJson(text,ext!=='json')
  }
  if (['xml','gpx'].includes(ext)) {
    if (text.length>32*1024*1024) throw new SourceOnly('Large XML document. Showing searchable source.')
    return readXml(text)
  }
  return {}
}

export async function render(ctx) {
  const text=decodeDocument(ctx.bytes,ctx.ext)
  let result
  try { result=await interpret(ctx,text) }
  catch (error) {
    const notice=error instanceof SourceOnly
      ? error.message : 'This document could not be formatted. Showing source.'
    return renderSource(ctx,text,notice)
  }
  const {article,summary,table,tree}=result
  if (article) {
    ctx.root.append(article)
    ctx.status(summary)
    return
  }
  if (table) return ctx.renderTable(ctx,table.headers,table.rows,{prefix:table.prefix})
  if (tree) {
    ctx.root.append(renderTree(ctx,tree))
    ctx.status(tree.children ? tree.value : '1 value')
    return
  }
  return renderSource(ctx,text)
}
