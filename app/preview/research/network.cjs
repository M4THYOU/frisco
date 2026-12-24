// Resolve once and connect to that exact IPv4 address. Neither Chromium nor
// a redirect gets a second DNS lookup between checking and using the address.
const dns = require('node:dns/promises')
const net = require('node:net')
const http = require('node:http')
const blocked = new net.BlockList()
for (const [base, bits] of [
  ['0.0.0.0',8], ['10.0.0.0',8], ['100.64.0.0',10], ['127.0.0.0',8],
  ['169.254.0.0',16], ['172.16.0.0',12], ['192.0.0.0',24], ['192.0.2.0',24],
  ['192.88.99.0',24], ['192.168.0.0',16], ['198.18.0.0',15], ['198.51.100.0',24],
  ['203.0.113.0',24], ['224.0.0.0',3]
]) blocked.addSubnet(base,bits)

function external(value) {
  if (typeof value !== 'string' || value.length > 4096 || !/^https?:\/\//i.test(value)) return
  try {
    const u = new URL(value)
    const host = u.hostname.replace(/\.$/,'')
    if (u.username || u.password || u.port || !host.includes('.') || host.startsWith('[') ||
        /\.(local|localhost|internal|home|lan|onion)$/i.test(host) ||
        (net.isIPv4(host) && blocked.check(host))) return
    return u
  } catch {}
}

async function address(hostname) {
  const {address} = await dns.lookup(hostname,{family:4})
  if (!net.isIPv4(address) || blocked.check(address)) throw Error('Private destination')
  return address
}

async function restrict(ses) {
  const proxy = http.createServer(async (req,res)=>{
    try {
      const u = external(req.url)
      if (u?.protocol !== 'http:' || !['GET','HEAD'].includes(req.method)) throw Error()
      const host = await address(u.hostname)
      if (res.destroyed) return
      const out = http.request({host,method:req.method,path:u.pathname+u.search,agent:false,
        headers:{host:u.host,accept:req.headers.accept||'*/*','user-agent':req.headers['user-agent']||''}},up=>{
        res.writeHead(up.statusCode,up.headers)
        up.on('error',()=>res.destroy()).pipe(res)
      })
      out.on('error',()=>res.destroy())
      res.on('close',()=>out.destroy())
      out.end()
    } catch { res.writeHead(403).end() }
  })
  proxy.on('connect',async (req,client,head)=>{
    client.on('error',()=>client.destroy())
    try {
      if (!/^[a-z0-9.-]+:443$/i.test(req.url)) throw Error()
      const u = external('https://'+req.url)
      const host = await address(u.hostname)
      if (client.destroyed) return
      const upstream = net.connect(443,host,()=>{
        client.write('HTTP/1.1 200 Connection Established\r\n\r\n')
        if (head.length) upstream.write(head)
        upstream.pipe(client).pipe(upstream)
      })
      upstream.on('error',()=>client.destroy()).on('close',()=>client.destroy())
      client.on('close',()=>upstream.destroy())
    } catch { client.destroy() }
  })
  await new Promise((resolve,reject)=>proxy.once('error',reject).listen(0,'127.0.0.1',resolve))
  await ses.setProxy({mode:'fixed_servers',proxyRules:'http://127.0.0.1:'+proxy.address().port,
    proxyBypassRules:'<-loopback>'})
  ses.webRequest.onBeforeRequest((d,done)=>{
    const inline = /^(data|blob):/.test(d.url) && !['mainFrame','subFrame'].includes(d.resourceType)
    done({cancel:!['GET','HEAD'].includes(d.method) || (!inline && !external(d.url))})
  })
}
module.exports = {external, restrict}
