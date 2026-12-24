const {app,BrowserWindow,session,protocol} = require('electron')
const {createConnection} = require('node:net')
const {createInterface} = require('node:readline')
const {setTimeout:delay} = require('node:timers/promises')
const {external,restrict} = require('./network.cjs')
const {snapshot,interact} = require('./page.cjs')
const {install,extract} = require('./read.cjs')

const [profile,port,secret] = process.argv.slice(-3)
app.setPath('sessionData',profile)
app.enableSandbox()
app.commandLine.appendSwitch('disable-background-networking')
app.commandLine.appendSwitch('disable-quic')
app.commandLine.appendSwitch('force-webrtc-ip-handling-policy','disable_non_proxied_udp')
protocol.registerSchemesAsPrivileged([{scheme:'research-reader',privileges:{
  standard:true,secure:true,supportFetchAPI:true}}])
app.on('login',(event,wc,details,auth,done)=>{event.preventDefault();done()})
app.on('window-all-closed',()=>{})

function pane(ses) {
  ses.setPermissionCheckHandler(()=>false)
  ses.setPermissionRequestHandler((_wc,_perm,done)=>done(false))
  ses.on('will-download',event=>event.preventDefault())
  const win = new BrowserWindow({show:false,focusable:false,width:1280,height:900,
    webPreferences:{session:ses,sandbox:true,nodeIntegration:false,contextIsolation:true,
      backgroundThrottling:false,devTools:false,disableDialogs:true,webgl:false}})
  const wc = win.webContents
  wc.setAudioMuted(true)
  wc.setWindowOpenHandler(()=>({action:'deny'}))
  wc.on('will-navigate',(event,url)=>{if (!external(url)) event.preventDefault()})
  return win
}

async function download(ses,url) {
  // Electron's fetch does not expose the final URL on its Response.
  // Only one request runs in this cookie-free partition at a time.
  ses.webRequest.onBeforeRedirect(d=>{url=d.redirectURL})
  const response = await ses.fetch(url,{credentials:'omit',signal:AbortSignal.timeout(18000)})
  if (!external(url)) throw Error('Redirect blocked')
  if (!response.ok) throw Error('HTTP '+response.status)
  const type = response.headers.get('content-type')?.toLowerCase() || ''
  if (!/^(text\/|image\/(png|jpeg|webp)|application\/(pdf|json|xml|xhtml\+xml|octet-stream))/.test(type))
    throw Error('Unsupported document type')
  const chunks = []
  let size = 0
  for await (const part of response.body) {
    size += part.length
    if (size>24*1024*1024) throw Error('Document exceeds 24 MiB')
    chunks.push(part)
  }
  return {url,bytes:Buffer.concat(chunks),type}
}

async function run() {
  app.dock.hide()
  const socket = createConnection(+port,'127.0.0.1')
  socket.on('error',()=>app.exit(1)).on('close',()=>app.exit(0))
  const send = data=>socket.write(JSON.stringify(data)+'\n')
  const web = session.fromPartition('research',{cache:false})
  const files = session.fromPartition('fetch',{cache:false})
  await Promise.all([restrict(web),restrict(files)])
  const source = {}
  let browser,reader
  async function perform(cmd) {
    const url = external(cmd.url)
    const offset = Number.isSafeInteger(cmd.offset) && cmd.offset>=0 ? cmd.offset : 0
    if (cmd.action==='fetch') {
      if (!url) throw Error('Expected a public web address')
      const page = cmd.page ?? Number(/^#page=(\d+)$/.exec(url.hash)?.[1] || 0)
      url.hash = ''
      if (source.request!==url.href) Object.assign(source,await download(files,url.href),{request:url.href})
      if (!reader) {
        const offline = session.fromPartition('extract',{cache:false})
        const home = install(offline,source)
        reader = pane(offline)
        await reader.loadURL(home)
      }
      const args = {url:source.url,type:source.type,offset,find:cmd.find,page}
      return reader.webContents.executeJavaScript('('+extract+')('+JSON.stringify(args)+')')
    }
    if (cmd.action==='open') {
      if (!url) throw Error('Expected a public web address')
      browser ??= pane(web)
      await browser.loadURL(url.href)
    }
    if (!browser || browser.isDestroyed()) throw Error('Open a page first')
    const wc = browser.webContents
    const evaluate = (fn,arg)=>wc.executeJavaScriptInIsolatedWorld(1001,[{code:'('+fn+')('+JSON.stringify(arg)+')'}])
    if (['click','scroll','select'].includes(cmd.action)) {
      const reason = await evaluate(interact,cmd)
      if (reason) throw Error(reason)
    } else if (!['open','observe'].includes(cmd.action)) throw Error('Unknown browser operation')
    await delay(cmd.action==='observe'?1000:550)
    while (wc.isLoadingMainFrame()) await delay(100)
    if (!external(wc.getURL())) throw Error('Navigation blocked')
    return evaluate(snapshot,cmd.action==='scroll'?null:offset)
  }
  send({secret})
  for await (const line of createInterface({input:socket})) {
    try {
      const result = await perform(JSON.parse(line))
      if (JSON.stringify(result).length>780000) throw Error('Observation too large')
      send(result)
    } catch (error) { send({error:String(error.message).slice(0,240)}) }
  }
  app.exit(0)
}
app.whenReady().then(run).catch(()=>app.exit(1))
