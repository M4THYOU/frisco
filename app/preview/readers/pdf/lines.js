// PDF text items may be individual glyphs or font runs. Measure once, before
// the page-level rotation. A gutter splits a baseline into separate columns.
function groupRuns(runs) {
  runs.sort((a,b)=>a.mid-b.mid || a.start-b.start)
  const rows = []
  for (const run of runs) {
    const row = rows.at(-1)
    if (row && run.mid-row[0].mid < 0.4*Math.min(row[0].size,run.size)) row.push(run)
    else rows.push([run])
  }
  const result = []
  for (const row of rows) {
    row.sort((a,b)=>a.start-b.start)
    let group
    for (const run of row) {
      const previous = group?.at(-1)
      if (!previous || run.start-previous.end > 1.45*Math.min(previous.size,run.size)) {
        group = []
        result.push(group)
      }
      group.push(run)
    }
  }
  return result
}

function lineBox(ctx,layer,key,label,x,y,w,h) {
  const line = ctx.target(document.createElement('div'),key,label)
  line.className = 'pdf-line'
  Object.assign(line.style,{left:x+'px',top:y+'px',width:w+'px',height:h+'px'})
  layer.append(line)
  return line
}

export function textLines(ctx,layer,spans,page) {
  const bounds = layer.getBoundingClientRect()
  const rows = [], columns = []
  let order = 0
  for (const span of spans) {
    const text = span.textContent
    if (!text.trim() || !span.isConnected) continue
    const box = span.getBoundingClientRect()
    if (!box.width || !box.height || box.right <= bounds.left || box.left >= bounds.right ||
        box.bottom <= bounds.top || box.top >= bounds.bottom) continue
    const vertical = Math.abs(parseFloat(span.style.getPropertyValue('--rotate')) || 0)%180 === 90
    const size = vertical ? box.width : box.height
    const bucket = vertical ? columns : rows
    bucket.push({span,text,box,order:order++,size,
      mid:(vertical ? box.left : box.top)+size/2,
      start:vertical ? box.top : box.left, end:vertical ? box.bottom : box.right})
  }

  const lines = [...groupRuns(rows),...groupRuns(columns)]
  // Keep the original reading order between lines. Rebuilding spans under
  // line-sized parents allows native text selection and DOM hit testing together.
  lines.sort((a,b)=>a[0].order-b[0].order)
  const fragment = document.createDocumentFragment()
  let index = 0
  for (const group of lines) {
    let l=Infinity, t=Infinity, r=-Infinity, b=-Infinity, label=''
    let previous
    if (group[0].span.dir==='rtl') group.reverse()
    for (const run of group) {
      l = Math.min(l,run.box.left)
      t = Math.min(t,run.box.top)
      r = Math.max(r,run.box.right)
      b = Math.max(b,run.box.bottom)
      // PDF producers often encode spaces as a translation between styled
      // runs. Recover those spaces for clipboard selections and labels alike.
      if (previous && !/\s$/.test(previous.text) && !/^\s/.test(run.text) &&
          Math.max(run.start-previous.end,previous.start-run.end)>0.12*run.size) {
        previous.span.append(' ')
        label+=' '
      }
      label += run.text
      previous = run
    }
    const x=l-bounds.left, y=t-bounds.top
    const line = lineBox(ctx,fragment,'Page '+page+' · line '+(++index),label.replace(/\s+/g,' '),x,y,r-l,b-t)
    for (const {span} of group) {
      // PDF.js expresses the unrotated origin of each run in page percentages.
      span.style.left = (parseFloat(span.style.left)*bounds.width/100-x)+'px'
      span.style.top = (parseFloat(span.style.top)*bounds.height/100-y)+'px'
      line.append(span)
    }
    // Absolute positioning alone leaves no break in a multi-line selection.
    line.append(document.createElement('br'))
  }
  layer.replaceChildren(fragment)
  layer.classList.add('ready')
  return index
}

export function scanLines(ctx,layer,lines,page) {
  // Vision has already resolved page rotation on the raster it received.
  const {width,height} = layer.getBoundingClientRect()
  const measure = document.createElement('canvas').getContext('2d')
  let index = 0
  for (const {x,y,width:w,height:h,text} of lines) {
    if (!text || w<=0 || h<=0) continue
    const line = lineBox(ctx,layer,'Page '+page+' · OCR line '+(++index),text,x*width,y*height,w*width,h*height)
    const span = document.createElement('span')
    span.textContent = text
    const size = h*height
    measure.font = size+'px sans-serif'
    span.style.font = measure.font
    span.style.lineHeight = '1'
    span.style.transform = 'scaleX('+(w*width / Math.max(1,measure.measureText(text).width))+')'
    line.append(span,document.createElement('br'))
  }
  return index
}
