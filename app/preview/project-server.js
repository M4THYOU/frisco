// Runs in the preview main process. Only the native folder picker supplies a root.
// Next and Vite execute project code, so only open trusted development projects.
const fs = require('node:fs/promises')
const {constants} = require('node:fs')
const path = require('node:path')
const http = require('node:http')
const {spawn, execFile} = require('node:child_process')
const {promisify} = require('node:util')
const {setTimeout: delay} = require('node:timers/promises')
const run = promisify(execFile)
const host = '127.0.0.1'

const types = {
  '.html':'text/html; charset=utf-8', '.css':'text/css', '.js':'text/javascript', '.mjs':'text/javascript',
  '.svg':'image/svg+xml', '.png':'image/png', '.jpg':'image/jpeg', '.jpeg':'image/jpeg',
  '.webp':'image/webp', '.gif':'image/gif', '.avif':'image/avif', '.ico':'image/x-icon',
  '.woff':'font/woff', '.woff2':'font/woff2', '.ttf':'font/ttf', '.otf':'font/otf'
}

async function publicFile(root, target) {
  const name = decodeURIComponent(target.split('?')[0])
  const parts = (name.endsWith('/') ? name+'index.html' : name).split('/').slice(1)
  const type = types[path.extname(parts.at(-1)).toLowerCase()]
  if (!type || !name.startsWith('/') || parts.some(p => !p || /^[.]/.test(p) ||
      /[\\:\x00-\x1f]/.test(p) || /^(node_modules|vendor|private|secrets?|credentials?|tokens?|env)([._-]|$)/i.test(p) ||
      /\.config\.[cm]?js$/i.test(p))) throw Error('Private path')
  const file = path.join(root,...parts)
  if (await fs.realpath(file) !== file) throw Error('Linked path')
  const handle = await fs.open(file,constants.O_RDONLY|constants.O_NOFOLLOW|constants.O_NONBLOCK)
  try {
    const stat = await handle.stat()
    if (!stat.isFile() || stat.nlink !== 1 || await fs.realpath(file) !== file) throw Error('Not a public file')
    return {type,handle}
  } catch (e) { await handle.close(); throw e }
}

function listen(server) {
  return new Promise((resolve,reject) => {
    server.once('error',reject)
    server.listen(0,host,() => resolve(server.address().port))
  })
}

async function serveStatic(root) {
  try { await (await publicFile(root,'/')).handle.close() }
  catch { throw Error('Choose a folder with an index.html file or a Next.js or Vite project.') }
  const server = http.createServer(async (req,res) => {
    if (!['GET','HEAD'].includes(req.method) || req.headers.host !== host+':'+server.address()?.port ||
        req.headers['sec-fetch-site']==='cross-site') return res.writeHead(403).end()
    try {
      const {handle,type} = await publicFile(root,req.url)
      res.writeHead(200,{'Content-Type':type,'X-Content-Type-Options':'nosniff',
        'Cache-Control':'no-store','Cross-Origin-Resource-Policy':'same-origin'})
      if (req.method==='HEAD') { await handle.close(); return res.end() }
      const stream = handle.createReadStream()
      res.once('close',() => stream.destroy())
      stream.on('error',() => res.destroy()).pipe(res)
    } catch { res.writeHead(404).end() }
  })
  const port = await listen(server)
  return {url:'http://'+host+':'+port+'/',close(){ server.close(); server.closeAllConnections() }}
}

// A port number alone says nothing about which project owns the listener.
// Next sets its worker title to next-server. Check the parent's dev command too.
async function listeners(root,framework,inspect=run) {
  const list = await inspect('/usr/sbin/lsof',['-nP','-iTCP','-sTCP:LISTEN','-Fpcn'],{timeout:2500})
    .then(r=>r.stdout,()=> '')
  const urls = []
  for (const entry of list.split(/^p/m)) {
    const match = entry.match(/^(\d+)\ncnode\n/)
    if (!match) continue
    const pid = match[1]
    // next dev often defaults to *. Only connect over loopback, including
    // when a user-owned server was launched on all network interfaces.
    const addresses = [...entry.matchAll(/^n(127\.0\.0\.1|\[::1\]|\*):(\d+)$/gm)]
    if (!addresses.length) continue
    try {
      const cwd = await inspect('/usr/sbin/lsof',['-a','-p',pid,'-d','cwd','-Fn'],{timeout:1500})
      if (!cwd.stdout.endsWith('\nn'+root+'\n')) continue
      const ps = async id => (await inspect('/bin/ps',['-ww','-p',id,'-o','ppid=,command='])).stdout.trim()
      const command = await ps(pid)
      if (framework==='next') {
        if (!/^\d+\s+next-server\b/.test(command) ||
            !/\/next\s+dev\b/.test(await ps(command.split(/\s/)[0]))) continue
      } else if (!/\/(?:vite\/bin\/vite\.js|\.bin\/vite)(?:\s|$)/.test(command) || /\bvite(?:\.js)?\s+preview\b/.test(command)) continue
      for (const [,ip,port] of addresses) urls.push('http://'+(ip==='*'?host:ip)+':'+port+'/')
    } catch { /* A listener can disappear during discovery. */ }
  }
  return urls
}

function responds(url,signal,timeout) {
  return new Promise(resolve => {
    const req = http.request(url,{method:'HEAD',agent:false,signal},res => {
      res.resume()
      resolve(res.statusCode)
    })
    const timer = setTimeout(() => req.destroy(),timeout)
    req.on('error',() => resolve(false)).once('close',() => clearTimeout(timer)).end()
  })
}

const bins = {next:'next/dist/bin/next',vite:'vite/bin/vite.js'}
async function start(root,framework,signal) {
  const cli = path.join(root,'node_modules',bins[framework])
  try { await fs.access(cli,constants.R_OK) }
  catch { throw Error('Install the project dependencies before opening this '+framework+' project.') }
  const paths = [path.dirname(process.execPath),'/opt/homebrew/opt/node@24/bin','/opt/homebrew/bin','/usr/local/opt/node@24/bin','/usr/local/bin',
    ...(process.env.PATH || '').split(':').filter(path.isAbsolute),'/usr/bin','/bin']
  let node
  for (const dir of paths) {
    try { await fs.access(path.join(dir,'node'),constants.X_OK); node=path.join(dir,'node'); break } catch {}
  }
  if (!node) throw Error('Install Node.js to start this project.')
  const probe = http.createServer()
  const port = await listen(probe)
  await new Promise(resolve => probe.close(resolve))
  signal?.throwIfAborted()
  const url = 'http://'+host+':'+port+'/'
  const args = framework==='next' ? ['dev','--hostname',host] : ['--host',host,'--strictPort']
  // Do not forward Electron flags or host credentials. Next normally tries to
  // install missing TypeScript packages outside CI and can patch lockfiles.
  const {HOME,TMPDIR,USER,LANG} = process.env
  const env = {HOME,TMPDIR,USER,LANG,PATH:paths.join(':'),NODE_ENV:'development',CI:'true',
    NEXT_TELEMETRY_DISABLED:'1',NEXT_IGNORE_INCORRECT_LOCKFILE:'1',NEXT_DISABLE_SWC_WASM:'1',npm_config_offline:'true'}
  const child = spawn(node,[cli,...args,'--port',String(port)],{cwd:root,env,detached:true,stdio:'pipe'})
  let failure,output='',closed=false
  const collect = data => { output = (output+data).slice(-2048) }
  child.stdout.on('data',collect)
  child.stderr.on('data',collect)
  child.once('error',e => { failure=e })
  child.once('exit',code => {
    failure=Error(framework+' stopped ('+code+'). '+output.trim().slice(-500))
    close()
  })
  // Next forks a worker. Signal only our own process group, never a reused server.
  function terminate() {
    close()
    process.exit(143)
  }
  function close() {
    if (closed) return
    closed=true
    process.off('exit',close)
    process.off('SIGTERM',terminate)
    signal?.removeEventListener('abort',close)
    if (!child.pid) return
    const stop = sig => { try { process.kill(-child.pid,sig) } catch {} }
    stop('SIGTERM')
    setTimeout(()=>stop('SIGKILL'),1800).unref()
  }
  process.once('exit',close)
  process.once('SIGTERM',terminate)
  signal?.addEventListener('abort',close,{once:true})
  try {
    const deadline = Date.now()+45000
    while (Date.now()<deadline) {
      signal?.throwIfAborted()
      if (failure) throw failure
      const status = await responds(url,signal,8000)
      if (status && !failure) {
        if (status>=500) throw Error(framework+' returned HTTP '+status+'. '+output.trim().slice(-500))
        return {url,close}
      }
      await delay(150,undefined,{signal})
    }
    throw Error('Could not load the '+framework+' development server. '+output.trim().slice(-500))
  } catch (e) { close(); throw e }
}

async function openProject(directory,{signal}={}) {
  signal?.throwIfAborted()
  if (!path.isAbsolute(directory)) throw Error('Choose a local project folder.')
  const root = await fs.realpath(directory)
  if (root==='/' || !(await fs.stat(root)).isDirectory()) throw Error('Choose a project folder.')
  let pkg={}
  try { pkg=JSON.parse(await fs.readFile(path.join(root,'package.json'),'utf8')) }
  catch (e) { if (e.code!=='ENOENT') throw Error('Cannot read the project package.json.') }
  const deps = {...pkg.dependencies,...pkg.devDependencies}
  const framework = Object.keys(bins).find(name => Object.hasOwn(deps,name)) || 'static'
  let server
  if (framework==='static') server=await serveStatic(root)
  else {
    for (const url of await listeners(root,framework)) {
      signal?.throwIfAborted()
      const status = await responds(url,signal,8000)
      if (status>=500) throw Error('The existing '+framework+' server returned HTTP '+status+'. Check its terminal.')
      if (status) return {root,framework,url,close(){}}
    }
    server=await start(root,framework,signal)
  }
  if (signal?.aborted) { server.close(); signal.throwIfAborted() }
  if (framework==='static') signal?.addEventListener('abort',server.close,{once:true})
  return {root,framework,...server}
}

module.exports = {openProject,listeners}
