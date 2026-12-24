// File mode is a distinct sandboxed offscreen browser. Its session never loads
// arbitrary HTML, the Trail notes server, or a file:// URL. Only Godot supplies
// the one source path, over the authenticated host channel.
const {open, readFile} = require('node:fs/promises')
const {constants} = require('node:fs')
const {spawn} = require('node:child_process')
const path = require('node:path')

const scheme = 'frisco-reader'
const base = scheme + '://document/'
const home = base + 'index.html'
const maxSize = 128 * 1024 * 1024
const mime = {
  '.css':'text/css', '.js':'text/javascript', '.mjs':'text/javascript',
  '.wasm':'application/wasm', '.json':'application/json', '.ttf':'font/ttf',
  '.otf':'font/otf', '.woff':'font/woff', '.woff2':'font/woff2',
  '.bcmap':'application/octet-stream', '.pfb':'application/octet-stream',
  '.icc':'application/octet-stream', '.bin':'application/octet-stream'
}

function headers(type, pdf) {
  return {'Content-Type':type, 'Cache-Control':'no-store', 'X-Content-Type-Options':'nosniff',
    'Content-Security-Policy':[
      "default-src 'none'", "base-uri 'none'", "form-action 'none'", "frame-ancestors 'none'",
      "script-src 'self'" + (pdf ? " 'wasm-unsafe-eval'" : ''), "style-src 'self' 'unsafe-inline'",
      "img-src 'self' blob: data:", "font-src 'self' blob: data:",
      "worker-src 'self' blob:", "connect-src 'self'"].join('; ')}
}

async function source(file) {
  const handle = await open(file, constants.O_RDONLY | constants.O_NONBLOCK)
  try {
    const info = await handle.stat()
    if (!info.isFile()) throw new Error('Not a regular file')
    if (info.size > maxSize) return new Response('This file exceeds the 128 MiB preview limit.',{status:413})
    // Bound even a growing file and keep reading from the same descriptor.
    const data = Buffer.alloc(info.size)
    let offset = 0
    while (offset < data.length) {
      const {bytesRead} = await handle.read(data,offset,data.length-offset,offset)
      if (!bytesRead) throw new Error('File changed while opening')
      offset += bytesRead
    }
    const digest = require('node:crypto').createHash('sha256').update(data).digest('hex')
    return new Response(data,{headers:{...headers('application/octet-stream',false),'X-Source-Digest':digest}})
  } finally { await handle.close() }
}

function recognize(bytes) {
  return new Promise((resolve,reject)=>{
    const task = spawn(path.join(__dirname,'pdf','pdf-ocr'),[],{timeout:45000,stdio:['pipe','pipe','ignore']})
    const chunks = []
    let length = 0
    task.once('error',reject)
    task.stdin.on('error',reject)
    task.stdout.on('data',chunk=>{
      length += chunk.length
      if (length > 4*1024*1024) task.kill()
      else chunks.push(chunk)
    })
    task.once('close',code=>code===0 ? resolve(Buffer.concat(chunks)) : reject(new Error('OCR failed')))
    task.stdin.end(bytes)
  })
}

function install(ses, send) {
  let file, meta, busy = false
  ses.protocol.handle(scheme,async req=>{
    if (!meta || !req.url.startsWith(base)) return new Response(null,{status:403})
    const route = new URL(req.url).pathname.slice(1)
    const pdf = meta.ext==='pdf'
    try {
      if (req.method==='POST' && route==='_state') {
        const value = await req.text()
        if (value.length>2*1024*1024) return new Response(null,{status:413})
        const state = JSON.parse(value)
        if (typeof state!=='object' || !state || Array.isArray(state)) return new Response(null,{status:400})
        meta.state = state
        send({readerState:state})
        return new Response(null,{status:204})
      }
      if (req.method==='POST' && route==='_ocr' && pdf && !busy) {
        busy = true
        try {
          const data = Buffer.from(await req.arrayBuffer())
          if (data.length<24 || data.length>12*1024*1024 || data.readUInt32BE(0)!==0x89504e47 ||
              data.readUInt32BE(16)*data.readUInt32BE(20)>8000000) return new Response(null,{status:413})
          return new Response(await recognize(data),{headers:headers('application/json',true)})
        } finally { busy = false }
      }
      if (req.method!=='GET') return new Response(null,{status:405})
      if (route==='_meta') return new Response(JSON.stringify(meta),{headers:headers('application/json',pdf)})
      if (route==='_source') return await source(file)
      // Only the shipped viewer assets are addressable. The source never has
      // a script, style or document content type, even when it's an HTML file.
      const type = route==='index.html' ? 'text/html; charset=utf-8' : mime[path.extname(route)]
      if (!type || !/^[a-zA-Z0-9_./+-]+$/.test(route) || route.includes('..')) return new Response(null,{status:404})
      return new Response(await readFile(path.join(__dirname,route)),{headers:headers(type,pdf)})
    } catch {
      return new Response('Could not read this file. Check that it still exists and is accessible.',{status:422})
    }
  })
  return {
    home, base,
    open(wc, request) {
      if (file || typeof request.file!=='string' || !path.isAbsolute(request.file)) return
      file = request.file
      meta = {ext:path.extname(file).slice(1).toLowerCase(),name:path.basename(file),motion:request.motion || 'system',state:request.state || {}}
      wc.loadURL(home).catch(()=>send({error:'Unable to load the file viewer.'}))
    }
  }
}

module.exports = {scheme,install}
