if (process.argv.includes("--research")) { require("./research/main.cjs"); return }
// Runs while the web Canvas is visible. Page scripts have no Node or host APIs.
const {app, BrowserWindow, session, ipcMain, protocol, nativeTheme} = require('electron')
const {createConnection} = require('node:net')
const {createServer} = require('node:http')
const {readFileSync} = require('node:fs')
const {createInterface} = require('node:readline')
const {zstdCompressSync, constants} = require('node:zlib')
const hit = require('./targets')
const trail = require('./trail-copy')
const present = require('./continuity')
const renderPage = require('./page')
const carbon = require('./carbon')
const derive = require('./derive')
const portable = require('./portable')
const {randomBytes} = require('node:crypto')
const [port, secret, density, surfaceName, refreshRate] = process.argv.slice(-5)
const dpr = Number(density)
if (!/^\d+$/.test(port) || !/^[a-f0-9]{64}$/.test(secret) || !(dpr >= 1 && dpr <= 3)) app.exit(2)
const authored = process.argv.includes('--authored-canvas')
const policy = "default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; base-uri 'none'; form-action 'none'; object-src 'none'"
const home = 'data:text/html;charset=utf-8,'+encodeURIComponent('<!DOCTYPE html><meta http-equiv="Content-Security-Policy" content="'+policy+'"><body></body>')
const fileMode = process.argv.includes('--file-canvas')
// Even in-memory partitions can use Chromium's process-wide GPU caches.
// Concurrent readers must never open the same backing store.
const profile = process.argv.find(arg=>arg.startsWith('--preview-profile='))
if (profile) app.setPath('sessionData',profile.slice('--preview-profile='.length))
const viewer = fileMode ? require('./readers/host.cjs') : null
if (viewer) protocol.registerSchemesAsPrivileged([{scheme:viewer.scheme,
  privileges:{standard:true,secure:true,supportFetchAPI:true}}])
app.enableSandbox()
app.commandLine.appendSwitch('force-color-profile', 'srgb')
app.commandLine.appendSwitch('disable-background-networking')

function local(value) {
  try {
    if (/^[a-z0-9.\[\]:-]+(?:\/|$)/i.test(value) && !value.includes('://')) value = 'http://' + value
    const u = new URL(value)
    if (['http:', 'https:'].includes(u.protocol) && !u.username && !u.password &&
        ['localhost', '127.0.0.1', '[::1]'].includes(u.hostname)) return u.href
  } catch {}
  return ''
}

app.whenReady().then(() => {
  app.dock.hide()
  const socket = createConnection(+port, '127.0.0.1')
  socket.setNoDelay(true)
  // This offscreen process has exactly one owner. Never wait for a page's
  // beforeunload handler or a queued bitmap to flush after that owner leaves.
  socket.once('end', () => socket.destroy())
  socket.on('error', () => { process.exitCode = 1 })
  // Little-endian payload length and message kind. Only one paint in flight.
  function send(message, bitmap) {
    if (socket.destroyed || !socket.writable) return
    const body = bitmap || Buffer.from(JSON.stringify(message))
    const header = Buffer.alloc(12)
    header.writeUInt32LE(body.length)
    if (bitmap) {
      header.writeUInt32LE(message.width, 4)
      header.writeUInt32LE(message.height, 8)
    }
    socket.write(header)
    socket.write(body)
  }
  send({secret})
  const ses = session.fromPartition(fileMode ? 'viewer' : authored ? 'artwork' : 'preview')
  const reader = viewer?.install(ses, send)
  ses.setPermissionCheckHandler(() => false)
  ses.setPermissionRequestHandler((_wc, _permission, done) => done(false))
  ses.on('will-download', event => event.preventDefault())
  const error = text => send({error:text})
  const blocked = () => error('Use localhost, 127.0.0.1 or [::1]. External pages are blocked.')
  let surfaces, destination
  if (surfaceName !== '-') {
    try {
      surfaces = require('./surface.node')
      destination = surfaces.connect(surfaceName)
    } catch { /* The bitmap transport also works without Metal. */ }
  }
  ses.webRequest.onBeforeRequest((details, done) => {
    if (authored) return done({cancel:details.url!==home && !details.url.startsWith("data:image/")})
    if (reader) return done({cancel:!details.url.startsWith(reader.base) && !/^(blob|data):/.test(details.url)})
    const frame = ['mainFrame','subFrame'].includes(details.resourceType)
    const cancel = frame ? !local(details.url) : !/^(https?|wss?|blob|data):/.test(details.url)
    done({cancel})
    if (cancel && details.resourceType === 'mainFrame') blocked()
  })
  const win = new BrowserWindow({width:authored?16:600,height:authored?16:400,useContentSize:true,frame:false,
    show:false,focusable:false,enableLargerThanScreen:true,backgroundColor:'#ffffff',
    webPreferences:{preload:__dirname + '/chat-shortcut.js',session:ses,sandbox:true,contextIsolation:true,nodeIntegration:false,
      offscreen:{deviceScaleFactor:dpr,useSharedTexture:!!destination},backgroundThrottling:false,disableDialogs:true,devTools:false}})
  const wc = win.webContents
  let magnification = 1
  if (reader) wc.on('dom-ready',()=>wc.setZoomFactor(magnification))
  ipcMain.on('open-canvas-chat', event => {
    if (event.sender === wc && event.senderFrame === wc.mainFrame) send({chat:true})
  })
  const history = wc.navigationHistory
  wc.setFrameRate(Math.min(120, Math.max(60, Number(refreshRate) || 60)))
  wc.setAudioMuted(true)
  let queued, inFlight, busy = false, epoch = 0
  const canvasDesign=authored ? new (require('./canvas-design').CanvasDesign)(wc) : null
  let project, controller
  function disconnectProject() {
    project?.close()
    project = undefined
    controller?.abort()
    controller = undefined
  }
  socket.once('close',disconnectProject)
  socket.once('end',disconnectProject)
  app.once('before-quit',disconnectProject)
  async function connectProject(m) {
    disconnectProject()
    const opening = controller = new AbortController()
    const {signal} = opening
    try {
      const server = await require('./project-server').openProject(m.directory,{signal})
      signal.throwIfAborted()
      const {DesignSession} = require('./design-session')
      project = new DesignSession(server,m.history,wc,send,()=>epoch)
      send({projectUrl:server.url,framework:server.framework,html:project.source.html,status:project.status})
      await wc.loadURL(server.url)
      if (!signal.aborted && !project.active) throw Error('The site redirected outside this project.')
    } catch (e) {
      if (signal.aborted) return
      disconnectProject()
      send({projectError:e.code?'Could not start the project. Check its dependencies and permissions.':e.message.slice(0,500)})
    }
  }
  // On Metal, invalidate() does not produce a new surface for an unchanged
  // frame. Keep the last texture leased until replaced so a settled edit
  // (or speech resuming a frozen view) can send those exact pixels again.
  let retained, flightEpoch, repeat = false
  function redraw() {
    if (!destination) return wc.invalidate()
    if (queued) {
      queuedRevision = presented
    } else if (inFlight && flightEpoch === epoch) {
      repeat = true
    } else if (retained) {
      queued = retained
      retained = null
      queuedRevision = presented
      flush()
    } else wc.invalidate()
  }
  // Transport acknowledgement and revision visibility are separate. Stamp
  // the actual paint when queued, not when the previous frame is released.
  let presented = 0, queuedRevision = 0, lastSent = 0
  let latest, firstSize, presenting = false
  // invalidate() can immediately repeat the last compositor frame. Drain
  // the next natural paint first. If there was no new damage (e.g. a
  // metadata-only edit), a bounded wait still allows a stamped repaint.
  function drainPaint() {
    return new Promise(resolve=>{
      const done = ()=>{
        clearTimeout(timer)
        wc.removeListener('paint',done)
        resolve()
      }
      const timer = setTimeout(done,64)
      wc.once('paint',done)
    })
  }
  async function schedule(entry) {
    latest = entry
    if (presenting) return
    presenting = true
    try {
      // Coalesce compatible updates from the same UI frame. Every entry is
      // a complete committed state, never a relative operation.
      await new Promise(resolve=>setImmediate(resolve))
      while (latest) {
        const {request,apply,page} = latest
        latest = null
        if (page!==epoch) continue
        try {
          if (authored && apply===renderPage) request.carbonCSS=carbon(request)
          const direct=canvasDesign && await canvasDesign.enqueue(()=>canvasDesign.present(request))
          const info=direct ? {direct:true,animated:false} :
            await wc.executeJavaScriptInIsolatedWorld(1248,[{
              code:'('+present.toString()+')('+JSON.stringify(request)+','+apply.toString()+')'
            }])
          if (epoch!==page) continue
          if (!authored || presented) await drainPaint()
          if (epoch!==page) continue
          if (canvasDesign && request.editable) canvasDesign.source=request
          presented = request.presentation
          send({settled:presented,epoch,info})
          if (authored) rememberPage()
          if (firstSize) {
            win.setContentSize(firstSize.w,firstSize.h)
            firstSize = null
          } else redraw()
        } catch {
          if (epoch===page) send({presentationError:request.presentation,epoch})
        }
      }
    } finally { presenting = false }
  }
  // The host owns this callback in an isolated world. Never read a file
  // reader, external website, or a user project through this channel.
  let saveTimer, lastState
  function rememberPage() {
    if (!authored || saveTimer || !presented) return
    saveTimer=setTimeout(async()=>{
      saveTimer=null
      const revision=presented
      const code="globalThis[Symbol.for('frisco.pageState')]?.()"
      try {
        const form=await wc.executeJavaScriptInIsolatedWorld(1248,[{code}])
        if (!form) return
        if (revision!==presented) { rememberPage(); return }
        const json=JSON.stringify(form)
        if (json===lastState || json.length>250000) return
        lastState=json
        send({form,epoch,revision})
      } catch { /* The pane was closed. */ }
    },85)
  }
  const compression = {chunkSize:512*1024,params:{[constants.ZSTD_c_compressionLevel]:-3}}
  function flush() {
    if (busy || !queued) return
    const paint = queued
    queued = null
    busy = true
    if (lastSent!==queuedRevision) {
      lastSent = queuedRevision
      send({paintRevision:lastSent,epoch})
    }
    if (!destination) {
      send(paint.getSize(), zstdCompressSync(paint.toBitmap(), compression))
      return
    }
    // Chromium can recycle the surface as soon as we release it. Godot
    // acknowledges this paint after its Metal copy completes.
    const {handle, codedSize, pixelFormat} = paint.textureInfo
    if (['bgra','rgba'].includes(pixelFormat) && surfaces.send(destination, handle.ioSurface)) {
      inFlight = paint
      flightEpoch = epoch
      send({surface:codedSize, format:pixelFormat})
    } else {
      paint.release()
      busy = false
      error('Could not share the Chromium frame with Metal.')
    }
  }
  wc.on('paint', (event, _dirty, image) => {
    const paint = destination ? event.texture : image
    if (!paint || (!destination && paint.isEmpty())) return
    // The inert host document is empty until its first artwork is installed.
    // Keep the native loading surface visible through that first commit.
    if (authored && !presented) {
      if (destination) paint.release()
      return
    }
    if (destination) {
      retained?.release()
      retained = null
      repeat = false
      queued?.release()
    }
    queuedRevision = presented
    queued = paint
    flush()
  })
  socket.once('close', () => {
    retained?.release()
    inFlight?.release()
    if (destination) queued?.release()
    app.exit(process.exitCode || 0)
  })
  wc.on('cursor-changed', (_e, cursor) => send({cursor}))
  function go(value) {
    const url = local(value.trim())
    if (!url) return blocked()
    wc.loadURL(url).catch(() => {}) // did-fail-load reports errors
  }
  wc.setWindowOpenHandler(({url}) => {
    if (!reader && !authored) setImmediate(() => go(url))
    return {action:'deny'}
  })
  function guard(e) {
    if (reader || authored) { e.preventDefault(); return }
    if (!local(e.url)) { e.preventDefault(); blocked() }
  }
  wc.on('will-frame-navigate', guard)
  wc.on('will-redirect', guard)
  wc.on('did-start-navigation', e => {
    if (e.isMainFrame && !e.isSameDocument) {
      presented = 0
      lastSent = 0
      latest = null
      retained?.release()
      retained = null
      repeat = false
      if (destination) queued?.release()
      queued = null
      send({loading:true, epoch:++epoch})
    }
  })
  function state() {
    if (reader || authored) return
    send({url:local(wc.getURL()),title:wc.getTitle().slice(0,160),back:history.canGoBack(),forward:history.canGoForward(), epoch})
  }
  wc.on('did-navigate', state)
  wc.on('page-title-updated', state)
  wc.on('did-navigate-in-page', state)
  wc.on('did-stop-loading', () => {
    state()
    send({loading:false})
    if (savedArt && wc.getURL().split('#')[0]===example) {
      styled = true
      schedule({page:epoch,request:{html:savedArt,trail:true,presentation:0,instant:true},apply:renderPage})
    }
    wc.invalidate()
  })
  wc.on('did-fail-load', (_e, code, why, _url, main) => {
    if (main && code !== -3) error(reader ? 'File viewer unavailable · '+why : 'Page unavailable · ' + why + ' · Check your local server.')
  })
  wc.on('render-process-gone', () => error('Page stopped. Reload to try again.'))
  wc.on('will-prevent-unload', e => e.preventDefault())
  wc.on('content-bounds-updated', e => e.preventDefault())
  let values = {}, example = '', slots, template, styled = false, savedArt
  if (authored) {
    wc.loadURL(home).then(()=>send({artwork:true,version:process.versions.chrome})).catch(()=>error('Page unavailable.'))
  } else if (reader) {
    send({fileViewer:true,version:process.versions.chrome})
  } else {
    const demo = readFileSync(__dirname + '/example.html','utf8')
    slots = trail.seed(demo)
    template = demo.split("<script>")[0]
    const server = createServer((req,res) => {
      if (req.headers.host !== '127.0.0.1:' + server.address().port) return res.writeHead(403).end()
      const nonce = randomBytes(24).toString('hex')
      res.writeHead(200, {'Content-Type':'text/html;charset=utf-8','Cache-Control':'no-store',
        'Content-Security-Policy':policy+"; script-src 'nonce-"+nonce+"'; frame-ancestors 'none'"}).end(
        trail.render(demo,values).replace('<script>','<script nonce="'+nonce+'">'))
    })
    server.listen(0,'127.0.0.1', () => {
      example = 'http://127.0.0.1:' + server.address().port + '/'
      send({example,slots,template,version:process.versions.chrome})
    })
  }
  // A closed Canvas can reset a socket during an in-flight bitmap. readline
  // re-emits the input error, which otherwise opens a blocking macOS alert.
  const commands = createInterface({input:socket})
  commands.on('error', () => socket.destroy())
  commands.on('line', line => {
    const m = JSON.parse(line)
    if ((reader || authored) && ['copy','go','back','forward'].includes(m.op)) return
    switch(m.op) {
      case 'project':
        if (!reader && !authored) connectProject(m)
        break
      case 'canvasDesign':
        if (canvasDesign) {
          const respond=result=>{ if (m.ticket) send({canvasDesign:m.ticket,...result}) }
          canvasDesign.enqueue(()=>canvasDesign.request(m)).then(respond,e=>respond({error:e.message}))
        }
        break
      case 'design':
        if (project) project.receive(m)
        else if (m.ticket) send({design:m.ticket,error:'Open the project again.'})
        break
      case 'read':
        if (reader) {
          magnification = (m.percent || 100)/100
          nativeTheme.themeSource = m.dark ? 'dark' : 'light'
          reader.open(wc,m)
        }
        break
      case 'magnify':
        if (reader && m.percent>=80 && m.percent<=200) {
          magnification = m.percent/100
          wc.setZoomFactor(magnification)
        }
        break
      case 'theme':
        if (reader || authored) nativeTheme.themeSource = m.dark ? 'dark' : 'light'
        if (reader) {
          wc.executeJavaScript('document.body.dataset.motion='+JSON.stringify(m.motion)).catch(()=>{})
        }
        break
      case 'ack':
        if (inFlight && !queued && flightEpoch === epoch && (authored || (!reader && wc.getURL().split('#')[0] === example))) {
          retained = inFlight
        } else inFlight?.release()
        inFlight = null
        busy = false
        if (repeat) {
          repeat = false
          redraw()
        } else flush()
        break
      case 'redraw': redraw(); break
      case 'size':
        // Don't resize the empty host. Only artwork can produce a first
        // frame at the requested dimensions, even with an old paint queued.
        if (authored && !presented) firstSize = {w:m.w,h:m.h}
        else { win.setContentSize(m.w, m.h); wc.invalidate() }
        break
      case 'art':
        if (authored && typeof m.html==='string') schedule({page:epoch,request:m,apply:renderPage})
        break
      case 'export': {
        const page = epoch
        if (reader || (!authored && wc.getURL().split('#')[0]!==example) || typeof m.html!=='string') break
        const capture = {capture:'export',html:m.html}
        if (authored) capture.carbonCSS=carbon(capture)
        const args = JSON.stringify(capture)
        wc.executeJavaScriptInIsolatedWorld(1248,[{code:'('+renderPage.toString()+')('+args+')'}])
          .then(html=>portable(html,m.title,!authored,authored ? m.turns : null))
          .then(content=>send({portable:content,epoch:page}),()=>send({portable:'',epoch:page}))
        break
      }
      case 'fork': {
        const page = epoch
        if (authored || !reader && !local(wc.getURL())) return
        const args = JSON.stringify({capture:true,html:reader?m.html:undefined})
        const code = reader && typeof m.html!=='string' ? '('+derive.toString()+')()'
          : '('+renderPage.toString()+')('+args+')'
        wc.executeJavaScriptInIsolatedWorld(1248,[{code}])
          .then(html=>{
            if (epoch===page) send({fork:html.length<=200000?html:'',epoch})
          },()=>send({fork:'',epoch:page}))
        break
      }
      case 'copy':
        values = Object.fromEntries(slots.filter(s => typeof m.values?.[s.key] === 'string').map(s => [s.key,m.values[s.key]]))
        savedArt = m.html || ''
        if (wc.getURL().split('#')[0] === example) {
          if (savedArt || styled) {
            const html = savedArt || trail.render(template,values)
            schedule({page:epoch,request:{...m,html,trail:true},apply:renderPage})
          } else schedule({page:epoch,request:{...m,values},apply:trail.refresh})
          // Once the renderer owns the DOM, each queued state must include
          // its layout too. An intermediate undo can otherwise get coalesced
          // away and leave stale CSS on a text-only revision.
          styled ||= !!savedArt
        }
        break
      case 'go': go(m.url); break
      case 'reload': wc.reloadIgnoringCache(); break
      case 'back': history.goBack(); break
      case 'forward': history.goForward(); break
      case 'input':
        wc.sendInputEvent(m.event)
        if (m.event.type!=='mouseMove') rememberPage()
        break
      case 'edit':
        rememberPage()
        if (authored && (m.tool || canvasDesign.active) && (m.command==='undo' || m.command==='redo')) {
          const before=epoch, revision=presented
          const code="!!document.activeElement?.matches('textarea,input,select,[role=textbox]')"
          wc.executeJavaScriptInIsolatedWorld(1248,[{code}]).then(editing=>{
            if (before!==epoch || revision!==presented) return
            if (editing) wc[m.command]()
            else send({toolHistory:m.command==='undo'?-1:1,epoch,revision})
          }).catch(()=>{})
        } else if (reader && wc.getURL()===reader.home && (m.command==='undo' || m.command==='redo')) {
          const before = epoch, direction = m.command==='undo' ? -1 : 1
          wc.executeJavaScript('globalThis.readerAnalysis?.({kind:"history",direction:'+direction+'})')
            .then(handled=>{ if (!handled && before===epoch) wc[m.command]() }).catch(()=>{})
        } else if (project?.active && (m.command==='undo' || m.command==='redo')) {
          const before=epoch
          project.dom({op:'editing'}).then(({editing})=>{
            if (before!==epoch || !project?.active) return
            if (editing) wc[m.command]()
            else send({designHistory:m.command==='undo'?-1:1,epoch})
          }).catch(()=>{})
        } else if (['selectAll','copy','paste','cut','undo','redo'].includes(m.command)) wc[m.command]()
        break
      case 'pick': {
        if (!authored || !Number.isFinite(m.x) || !Number.isFinite(m.y)) break
        const revision=presented
        const code='('+hit.toString()+')('+[m.x,m.y,0,0,dpr,0].join(',')+')'
        wc.executeJavaScriptInIsolatedWorld(1248,[{code}]).then(target=>{
          if (target?.key && !target.button && presented===revision)
            send({picked:target.key,revision})
        }).catch(()=>{})
        break
      }
      case 'emphasize': {
        if (!authored) break
        function emphasize(key,selected) {
          const token=Symbol.for('frisco.linked')
          const restore=globalThis[token] || []
          for (const [el,property,value] of restore) el.style[property]=value
          globalThis[token]=[]
          if (!key && !selected) return
          for (const node of document.querySelectorAll('[data-cs-id]')) {
            const local=node.closest('[data-member]') ? node.dataset.csId.split('::').slice(1).join('::') : node.dataset.csId
            if (!local || (local!==key && local!==selected)) continue
            const svg=node instanceof SVGElement
            const property=svg?'filter':'outline'
            globalThis[token].push([node,property,node.style[property]])
            node.style[property]=svg?'drop-shadow(0 0 4px #bf6925)':'2px solid #bd793c'
          }
        }
        const args=JSON.stringify([m.key||'',m.selected||''])
        wc.executeJavaScriptInIsolatedWorld(1248,[{code:'('+emphasize.toString()+')(...'+args+')'}]).catch(()=>{})
        break
      }
      case 'analysis': {
        const page = epoch
        const respond = value=>{
          if (m.ticket) send({analysisTicket:m.ticket,analysisResponse:value || {error:'That sheet is no longer open.'},epoch:page})
        }
        if (!reader || m.epoch!==page || wc.getURL()!==reader.home) { respond(); break }
        // Only the packaged reader receives instructions. Parse the message
        // as data, including keys such as __proto__ supplied by a model.
        wc.executeJavaScript('globalThis.readerAnalysis?.(JSON.parse('+JSON.stringify(JSON.stringify(m))+'))')
          .then(respond,()=>respond())
        break
      }
      case 'excerpt': {
        if (!reader || typeof m.key!=='string' || m.key.length>320) break
        const page = epoch
        wc.executeJavaScript('globalThis.readerExcerpt?.('+JSON.stringify(m.key)+')')
          .then(value=>send({excerpt:value || {},key:m.key,epoch:page}),()=>send({excerpt:{},key:m.key,epoch:page}))
        break
      }
      case 'hit': {
        const page = epoch, revision = presented
        wc.executeJavaScriptInIsolatedWorld(1248,[{
          code: '('+hit.toString()+')('+[m.x,m.y,m.incumbent,fileMode,dpr,!!project?.active,!!canvasDesign?.active].map(Number).join(',')+')'
        }]).then(target => {
          if (page===epoch && project?.active) project.warm(target?.key)
          send({hit:target||{}, seq:m.seq, epoch:page, revision})
        },
          () => send({hit:{},seq:m.seq,epoch:page}))
        break
      }
    }
  })
})
