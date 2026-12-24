// Only this offline partition can see the downloaded bytes and PDF.js.
// HTML is parsed as an inert document. Never navigate to it or run its code.
const {readFile} = require('node:fs/promises')
const path = require('node:path')
const base = 'research-reader://offline/'
const vendor = path.join(__dirname,'../readers/pdf/vendor/build')
const policy = "default-src 'none'; script-src 'self'; connect-src 'self'; worker-src 'self'; base-uri 'none'; form-action 'none'"

function install(ses,source) {
  ses.webRequest.onBeforeRequest((d,done)=>done({cancel:!d.url.startsWith(base)}))
  ses.protocol.handle('research-reader',async req=>{
    const name = req.url.slice(base.length)
    const respond = (data,type)=>new Response(data,{headers:{'Content-Type':type,
      'Content-Security-Policy':policy,'Cache-Control':'no-store','X-Content-Type-Options':'nosniff'}})
    if (name==='index') return respond('<!DOCTYPE html><title>Reader</title>','text/html')
    if (name==='bytes') return respond(source.bytes,'application/octet-stream')
    if (['pdf.min.mjs','pdf.worker.min.mjs'].includes(name))
      return respond(await readFile(path.join(vendor,name)),'text/javascript')
    return new Response(null,{status:404})
  })
  return base+'index'
}

async function extract({url,type,offset,find,page:requested}) {
  // Rasterize inside the sandbox. Only bounded, freshly encoded pixels can
  // leave this partition. Never forward a downloaded PDF or active content.
  function jpeg(canvas) {
    const data = canvas.toDataURL('image/jpeg',0.88).split(',')[1]
    if (!data || data.length>650000) throw Error('Reference image too large')
    return data
  }
  // Dimensioned drawings often have a single flat fill on white. Measure
  // the actual outline before JPEG compression. These are optional visual
  // hints in relative units, never measurements asserted by the publisher.
  function profiles(canvas) {
    const {width:w,height:h}=canvas
    const pixels=canvas.getContext('2d').getImageData(0,0,w,h).data
    const colors=new Map()
    let chromatic=0, dominant=0, tone=0
    for (let i=0;i<pixels.length;i+=16) {
      const r=pixels[i],g=pixels[i+1],b=pixels[i+2]
      if (Math.max(r,g,b)-Math.min(r,g,b)<20) continue
      const key=(r<<16)|(g<<8)|b
      const count=(colors.get(key)||0)+1
      colors.set(key,count)
      chromatic++
      if (count>dominant) { dominant=count; tone=key }
    }
    if (dominant<0.002*w*h || dominant<0.6*chromatic || chromatic>0.09*w*h) return []
    const outlines=[]
    const tops=new Int32Array(w), bottoms=new Int32Array(w)
    // A symmetric plan drawing can have several separated surfaces at
    // one height. Keep the longest continuous interval on each side of
    // the centreline. A tail behind a wing must not enlarge its chord.
    function transverse(left,right,top,bottom,round) {
      const size=right-left+1, midpoint=(top+bottom)*0.5
      const tolerance=Math.max(2,Math.round(size*0.014))
      const rows=[]
      function interval(y) {
        let start=-1,end=-1,furthest=[]
        for (let x=left,i=4*(y*w+left);x<=right;x++,i+=4) {
          if (((pixels[i]<<16)|(pixels[i+1]<<8)|pixels[i+2])!==tone) continue
          if (start<0 || x-end>tolerance) start=x
          end=x
          if (end-start>tolerance && (!furthest.length || end-start>furthest[1]-furthest[0]))
            furthest=[start,end]
        }
        return furthest
      }
      function median(values) {
        return values.sort((a,b)=>a-b)[Math.floor(values.length/2)]
      }
      function sample(y) {
        const spans=[]
        const radius=Math.ceil(size*0.006)
        for (let j=y-radius;j<=y+radius;j++) {
          const span=interval(j)
          if (span.length) spans.push(span)
        }
        if (spans.length<=radius) return null
        return [0,1].map(i=>median(spans.map(s=>s[i])))
      }
      for (const distance of [8,10,12,16,20,22,24,28,30,32,34,36,40,44,48]) {
        const delta=size*distance/100
        if (delta+Math.ceil(size*0.006)+1>(bottom-top)/2) break
        const a=sample(Math.round(midpoint-delta)),b=sample(Math.round(midpoint+delta))
        if (!a || !b) continue
        // A dimension label may cover an edge on just one side. When
        // the other edge aligns, use the more complete silhouette.
        const errors=a.map((x,i)=>Math.abs(x-b[i])/size)
        if (Math.min(...errors)>0.012 || Math.max(...errors)>0.045) continue
        rows.push([distance,round(Math.min(a[0],b[0])-left),round(Math.max(a[1],b[1])-left+1)])
      }
      return rows
    }
    function add() {
      const left=bottoms.findIndex(n=>n>0),right=bottoms.findLastIndex(n=>n>0)
      const size=right-left+1
      if (size<Math.max(160,w*0.25)) return
      const top=Math.min(...tops), bottom=Math.max(...bottoms)
      if (bottom-top<0.06*size || left===0 || right===w-1) return
      const sections=[]
      const round=x=>Math.round(10000*x/size)/100
      for (const station of [1,2,3,4,5,6,8,10,12,15,20,25,30,40,50,60,70,75,80,85,88,90,92,94,95,96,97,98,99]) {
        const x=left+Math.round(station*(size-1)/100)
        // Use neighbouring columns to bridge narrow dimension lines,
        // leaders and text that interrupt the fill.
        const heights=[]
        const radius=Math.ceil(size*0.01)
        for (let k=Math.max(left,x-radius);k<=Math.min(right,x+radius);k++) {
          if (bottoms[k]>tops[k]) heights.push(k)
        }
        if (heights.length>=radius) {
          heights.sort((a,b)=>(bottoms[a]-tops[a])-(bottoms[b]-tops[b]))
          const k=heights[Math.floor(heights.length*0.6)]
          sections.push([station,round(bottoms[k]-tops[k]+1),round((tops[k]+bottoms[k]-top-bottom)*0.5)])
        }
      }
      // An isolated collapse between two broad sections is usually an
      // annotation crossing the figure. Omit it rather than invent a value.
      const stations=sections.filter((s,i)=>!i || i===sections.length-1 ||
        s[1]>=0.5*Math.min(sections[i-1][1],sections[i+1][1]))
      if (stations.length>=25 && outlines.length<3) {
        const profile={bounds_px:[left,top,right,bottom],sections_percent:stations}
        if (bottom-top>0.35*size && stations.filter(s=>Math.abs(s[2])<1.6).length>stations.length*0.7) {
          const rows=transverse(left,right,top,bottom,round)
          if (rows.length>=4) profile.cross_sections_percent=rows
        }
        outlines.push(profile)
      }
    }
    tops.fill(h)
    let last=-100
    for (let y=0;y<h;y++) {
      for (let x=0,i=y*w*4;x<w;x++,i+=4) {
        if (((pixels[i]<<16)|(pixels[i+1]<<8)|pixels[i+2])!==tone) continue
        if (y-last>Math.max(6,h*0.008)) {
          if (last>=0) add()
          tops.fill(h)
          bottoms.fill(0)
        }
        tops[x]=Math.min(tops[x],y)
        bottoms[x]=last=y
      }
    }
    add()
    return outlines
  }
  const bytes = await (await fetch('/bytes')).arrayBuffer()
  let text = '', title = '', links = [], truncated = false, pages = 0
  const matches = []
  const needle = find?.toLowerCase() || ''
  if (type.startsWith('image/')) {
    const image = await createImageBitmap(new Blob([bytes],{type}))
    const scale = Math.min(1,1280/Math.max(image.width,image.height))
    const canvas = document.createElement('canvas')
    canvas.width = Math.max(1,Math.round(image.width*scale))
    canvas.height = Math.max(1,Math.round(image.height*scale))
    const ctx = canvas.getContext('2d')
    ctx.fillStyle = '#fff'
    ctx.fillRect(0,0,canvas.width,canvas.height)
    ctx.drawImage(image,0,0,canvas.width,canvas.height)
    image.close()
    return {url,type,image:jpeg(canvas)}
  }
  if (type.includes('pdf') || new TextDecoder().decode(bytes.slice(0,5))==='%PDF-') {
    const lib = await import('/pdf.min.mjs')
    lib.GlobalWorkerOptions.workerSrc = '/pdf.worker.min.mjs'
    const task = lib.getDocument({data:bytes,enableXfa:false,isEvalSupported:false,maxImageSize:16000000})
    try {
      const pdf = await task.promise
      pages = pdf.numPages
      if (requested && (!Number.isInteger(requested) || requested<1 || requested>pages))
        return {error:'Page outside document',pages}
      for (let p=requested||1;p<=pages;p++) {
        if (!requested && (p>300 || text.length>1500000)) { truncated = true; break }
        const page = await pdf.getPage(p)
        const content = await page.getTextContent()
        const body = content.items.map(i=>(i.str||'')+(i.hasEOL?'\n':' ')).join('')
        if (requested) {
          const bounds = page.getViewport({scale:1})
          const viewport = page.getViewport({scale:1280/Math.max(bounds.width,bounds.height)})
          const canvas = document.createElement('canvas')
          canvas.width = Math.ceil(viewport.width)
          canvas.height = Math.ceil(viewport.height)
          await page.render({canvas,viewport}).promise
          return {url:url.split('#')[0]+'#page='+p,type:'application/pdf',page:p,pages,
            text:body.slice(0,10000),profiles:profiles(canvas),image:jpeg(canvas)}
        }
        if (needle && body.toLowerCase().includes(needle) && matches.length<24) matches.push(p)
        text+='\nPage '+p+'\n'+body
        page.cleanup()
      }
      if (!text.replace(/Page \d+/g,'').trim()) return {pages,error:'No text. Use fetch with page for a visual inspection.'}
    } finally { await task.destroy() }
  } else {
    if (requested) return {error:'This URL did not return a PDF.'}
    text = new TextDecoder().decode(bytes)
    if (type.includes('html')) {
      const doc = new DOMParser().parseFromString(text,'text/html')
      title = doc.title.slice(0,200)
      for (const node of doc.querySelectorAll('script,style,template,svg,iframe,object')) node.remove()
      const root = doc.querySelector('main,[role=main]') || doc.body
      const seen = new Set()
      for (const a of doc.querySelectorAll('a[href],img[src]')) {
        try {
          const href = new URL(a.getAttribute('href')||a.getAttribute('src'),url)
          if (!/^https?:$/.test(href.protocol) || href.username || href.password ||
              href.href.length>600 || seen.has(href.href)) continue
          seen.add(href.href)
          const label = (a.getAttribute('alt')||a.textContent).replace(/\s+/g,' ').trim().slice(0,100)
          const match = needle && (label+' '+href.href).toLowerCase().includes(needle)
          const rank = (match?10:0)+(/\.pdf([?#]|$)/i.test(href.href)?4:0)+(root.contains(a)?2:0)+(a.matches('a')?1:0)
          links.push({label,url:href.href,rank})
        } catch {}
        if (links.length>=1500) break
      }
      links.sort((a,b)=>b.rank-a.rank)
      links = links.slice(0,32).map(({url,label})=>({url,label}))
      for (const br of root.querySelectorAll('p,br,li,tr,h1,h2,h3,h4,div,section')) br.after('\n')
      text = root.textContent.replace(/[ \t]+/g,' ').replace(/\s*\n\s*/g,'\n').trim()
    }
  }
  if (needle) {
    const index = text.toLowerCase().indexOf(needle,offset)
    if (index<0) return {url,title,links,length:text.length,truncated,pages,error:'Phrase not found in extracted text'}
    offset = Math.max(0,index-600)
  }
  return {url,title,type,links,offset,length:text.length,truncated,pages,matches,text:text.slice(offset,offset+15000)}
}
module.exports = {install,extract}
