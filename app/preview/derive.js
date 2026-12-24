// Run only on an explicit copy in the isolated file reader. Extract exactly
// the visible logical objects, excluding the virtualization buffer and UI.
// Build a fresh document with text nodes. Never splice file bytes into HTML.
module.exports = function derive() {
  const root = document.getElementById('reader')
  if (!root || document.body.dataset.ready!=='true' || document.body.dataset.transitioning) return ''
  const sheet = root.querySelector('.cg-pane')?.getAttribute('aria-label')
  const doc = document.createDocumentFragment()
  function add(parent,tag,text,key) {
    const el = document.createElement(tag)
    if (text!=null) el.textContent = text
    if (key) el.dataset.csId = key
    parent.append(el)
    return el
  }
  add(doc,'style',`
    :root{color-scheme:light dark;--paper:#fcfbf9;--ink:#282821;--muted:#706d65;--rule:#dedbd4;--accent:#975421}
    @media(prefers-color-scheme:dark){:root{--paper:#212120;--ink:#f1efea;--muted:#aeaaa2;--rule:#393936;--accent:#e4b68f}}
    *{box-sizing:border-box}body{margin:0;background:var(--paper);color:var(--ink);font:16px/1.5 system-ui}
    main{margin:auto;padding:clamp(28px,6vw,96px) clamp(22px,7vw,110px);max-width:96rem}
    header{color:var(--accent);font-size:13px;font-weight:600;margin-bottom:24px;overflow-wrap:anywhere}
    section{overflow:auto;margin:22px 0}table{border-collapse:collapse;text-align:left;font-size:15px;min-width:min(40em,100%);font-variant-numeric:tabular-nums}
    td,th{padding:9px 20px 9px 0;border-bottom:1px solid var(--rule);vertical-align:top;white-space:pre-wrap;min-width:6ch}
    th{color:var(--muted);font-size:13px;font-weight:600;white-space:nowrap}
    th[data-cs-sort]:hover,th[aria-sort]{color:var(--accent)}
    th[data-cs-sort]::after{display:inline-block;content:'↕';margin-left:5px;width:1ch;opacity:.55}
    th[aria-sort="ascending"]::after{content:'↑';opacity:1}
    th[aria-sort="descending"]::after{content:'↓';opacity:1}
    .number{text-align:right}p,h1,h2,h3{max-width:68ch;overflow-wrap:anywhere}p{margin:.45em 0}
    .field{display:grid;grid-template-columns:minmax(7em,34%) 1fr;gap:12px;border-bottom:1px solid var(--rule);padding:.4em 0}
    .field span:first-child{color:var(--muted)}pre{font:14px/1.6 ui-monospace,monospace;white-space:pre-wrap;margin:0;overflow-wrap:anywhere;min-height:1.6em}
  `)
  const main = add(doc,'main')
  const name = [document.title,sheet!==document.title && sheet].filter(Boolean).join(' · ')
  add(main,'header',name+' · Visible excerpt','source')
  const bounds = root.getBoundingClientRect()
  const regions = new Map()
  function visible(el) {
    const box = el.getBoundingClientRect()
    if (!box.height || !box.width || box.bottom<=bounds.top || box.top>=bounds.bottom ||
        box.left>=bounds.right || box.right<=bounds.left) return false
    const clip = el.closest('.cg-pane,.cg-fields,.st-table')
    if (!clip) return true
    if (!regions.has(clip)) regions.set(clip,clip.getBoundingClientRect())
    const b = regions.get(clip)
    return box.bottom>b.top && box.top<b.bottom && box.right>b.left && box.left<b.right
  }
  let table, previous, rows, body, count=0, length=0, tables=0
  for (const el of root.querySelectorAll('[data-gaze-key]')) {
    if (!visible(el)) continue
    const key = el.dataset.gazeKey
    // Gaze labels are capped at 360 characters. Copy the actual line, even
    // when an entire paragraph was typeset as a single run.
    const text = el.textContent
    if (text.length>180000-length || ++count>1600) return ''
    length += text.length
    const source = el.closest('.cg-grid,table')
    if (source) {
      if (previous!==source) {
        table = add(add(main,'section'),'table',null,'grid-'+(++tables))
        rows = new Map()
        body = null
        previous = source
      }
      const header = el.matches('[role=columnheader],th')
      const rowKey = el.dataset.row ?? el.parentElement.rowIndex
      if (!rows.has(rowKey)) {
        if (!body || body.localName==='thead' && !header) body = add(table,header?'thead':'tbody')
        rows.set(rowKey,add(body,'tr',null,'grid-'+tables+'-row-'+rowKey))
      }
      const cell = add(rows.get(rowKey),header?'th':'td',text,key)
      if (header && body.localName==='thead') cell.dataset.csSort=''
      if (el.classList.contains('cg-number')) cell.className = 'number'
      const span = Number(el.getAttribute('aria-colspan') || el.colSpan || 1)
      if (span>1) cell.colSpan = Math.min(span,128)
      const height = Number(el.getAttribute('aria-rowspan') || el.rowSpan || 1)
      if (height>1) cell.rowSpan = Math.min(height,128)
    } else if (el.matches('.st-field')) {
      const field = add(main,'p',null,key)
      field.className = 'field'
      let depth=0
      for (let p=el.parentElement;p && p!==root;p=p.parentElement) if (p.classList.contains('st-children')) depth++
      const label = add(field,'span',el.querySelector('.st-name').textContent)
      label.style.paddingLeft = Math.min(depth,6)+'em'
      if (el.matches('summary')) label.style.fontWeight = '600'
      add(field,'span',el.querySelector('.st-value').textContent)
    } else if (el.matches('.st-line,pre')) add(main,'pre',text,key)
    else if (text.trim()) add(main,el.matches('h1,h2,h3,h4,h5,h6')?el.localName:'p',text,key)
  }
  for (const grid of main.querySelectorAll('table')) {
    const labels = grid.tHead?.rows[0]?.cells
    if (!labels) continue
    for (const label of labels) {
      const values = [...(grid.tBodies[0]?.rows || [])].map(r=>r.cells[label.cellIndex])
        .filter(c=>c && c.colSpan===1 && c.textContent.trim())
      if (values.length && values.every(c=>c.classList.contains('number'))) label.className = 'number'
    }
  }
  if (main.children.length===1) return ''
  const container = document.createElement('div')
  container.append(doc)
  return container.innerHTML
}
