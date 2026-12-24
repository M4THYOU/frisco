// Resolve noun phrases against the actual sheet. Aliases must identify a
// single field. In particular, "distance" cannot choose between km and mi.
function words(text) {
  return text.normalize('NFKC').replace(/([a-z])([A-Z])/g,'$1 $2')
    .toLowerCase().replace(/[^\p{L}\p{N}]+/gu,' ').trim()
}

const directions=[
  ['origin','destination'],['from','to'],['source','target'],['source','destination'],
  ['start','end'],['departure','arrival'],['pickup','dropoff']
]

// Preserve order when the task involves directional traffic between two
// endpoints. "origin city" paired with "destination country" is ambiguous.
function endpoint(name) {
  return words(name).replace(/\b(drop off|pick up)\b/g,v=>v.replace(' ',''))
}
export function isDirectionalPair(fromName,toName) {
  const left=endpoint(fromName).split(' '), right=endpoint(toName).split(' ')
  return directions.some(([a,b])=>left.includes(a) && right.includes(b))
}

const units=/ (?:km|kilometer|kilometre|mi|mile|meter|metre|cm|mm|kg|g|mg|lbs?|ms|sec|second|min|minute|hrs?|hour|day|usd|eur|gbp|cad|aud|percent|pct|celsius|fahrenheit|c|f)$/
function singular(name) {
  return name.replace(/\b[a-z]{3,}s\b/g,term=>{
    if (/(?:ss|is|us)$/.test(term) || term==='series' || term==='species') return term
    if (term.endsWith('ies')) return term.slice(0,-3)+'y'
    return term.slice(0,/(ch|sh|ss|x|zz)es$/.test(term) ? -2 : -1)
  })
}

function unique(columns) {
  return columns.length===1 ? columns[0].index : null
}

// The reader creates one immutable schema per sheet. Reusing its normalized
// labels keeps subsequent requests cheap even on thousands of columns.
const labels=new WeakMap()
function catalog(columns) {
  if (labels.has(columns)) return labels.get(columns)
  const names=columns.map(col=>{
    const name=words(col.name)
    const base=singular(name)
    const short=base.replace(units,'').replace(/^(?:number of|num) /,'')
      .replace(/ (?:id|code|name|number|capacity|value|count)$/,'')
    return {...col,name,base,short}
  })
  labels.set(columns,names)
  return names
}

// Use a person's own word for a row only when it also matches an identifier
// in the sheet. A generic count stays "records" without that evidence.
export function rowNoun(text,columns) {
  const plurals=words(text).split(' ').filter(t=>/^[a-z]{2,30}s$/.test(t))
  const names=catalog(columns)
  for (const plural of plurals) {
    const one=singular(plural)
    if (one===plural || ['record','row','count','number'].includes(one)) continue
    if (names.some(c=>c.short===one && / (id|number)$/.test(c.base) && c.sampled>0 && c.unique===c.sampled))
      return {one,plural}
  }
  return null
}

export function fields({columns,selected,spec,active}) {
  const names=catalog(columns)
  const current=active ? spec : null
  function column(text,type) {
    const name=words(text).replace(/^the /,'')
    if (!name) return null
    const accepts=c=>!type || c.type===type
    if (/^(this|that|this column|that column|this field|that field|it)$/.test(name)) {
      return names.some(c=>c.index===selected && accepts(c)) ? selected : null
    }
    const exact=names.filter(c=>c.name===name)
    if (exact.length) return accepts(exact[0]) ? unique(exact) : null
    const letter=name.match(/^column ([a-z]{1,3})$/)
    if (letter) {
      const n=[...letter[1]].reduce((v,c)=>v*26+c.charCodeAt(0)-96,0)-1
      return names.some(c=>c.index===n && accepts(c)) ? n : null
    }
    const term=singular(name.replace(/ (?:column|field)$/,''))
    const close=names.filter(c=>c.base===term)
    if (close.length) return accepts(close[0]) ? unique(close) : null
    return unique(names.filter(c=>c.short===term && accepts(c)))
  }

  function measurement(text,allowDate=false) {
    const i=column(text)
    if (i==null) return null
    const field=names.find(c=>c.index===i)
    if (allowDate && field.type==='date') return i
    if (field.type!=='number' || /(?:^| )(?:id|code|number|identifier|key)$/.test(field.base)) return null
    return i
  }

  // A requested head count and the available capacity can differ. Offer an
  // alternative without applying it. A single count field can have many units.
  function capacity() {
    const choices=names.filter(c=>c.type==='number' && /\bcapacity\b/.test(c.name))
    return choices.length===1 && choices[0].name.length<=40 ? choices[0].name : null
  }

  function pair() {
    const possible=names.filter(c=>c.type!=='date' && !/\b(?:date|time|utc|timestamp)\b/.test(c.name))
      .map(c=>({...c,terms:endpoint(c.name).split(' ')}))
    const pairs=[]
    for (const [a,b] of directions) {
      const left=possible.filter(c=>c.terms.includes(a))
      const right=possible.filter(c=>c.terms.includes(b))
      if (left.length===1 && right.length===1 && left[0].index!==right[0].index &&
          left[0].terms.filter(x=>x!==a).join(' ')===right[0].terms.filter(x=>x!==b).join(' ')) {
        pairs.push([left[0].index,right[0].index])
      }
    }
    return pairs.length===1 ? pairs[0] : null
  }

  function groups(text) {
    const name=text.trim().replace(/^(?:the |each |every )/i,'')
    const single=column(name)
    if (single!=null) return [single]
    if (/^(routes?|lanes?|connections?|city pairs?|airport pairs?|origin destination pairs?)$/i.test(words(name))) return pair()
    const fields=name.split(/,\s*(?:and )?| (?:and|then|to|→) /i)
    if (fields.length<2 || fields.length>3) return null
    const indices=fields.map(v=>column(v))
    return indices.includes(null) || new Set(indices).size!==indices.length ? null : indices
  }

  function currentGroup(text) {
    if (!current?.groupBy?.length) return false
    if (/^(?:these|those|them|this|that|each|the|all|groups?|categories|bars?|ones?)$/i.test(text)) return true
    const indices=groups(text)
    return indices && indices.length===current.groupBy.length && indices.every((c,i)=>c===current.groupBy[i])
  }

  function rows(text) {
    const noun=singular(words(text).replace(/^(?:the |all |each |every )/,''))
    if (/^(?:row|record|entry|item|observation|event|count|frequency|occurrence|sample|data point)$/.test(noun)) return true
    return noun && names.some(c=>c.short===noun && / (id|number)$/.test(c.base) &&
      (c.sampled==null || (c.sampled>0 && c.unique===c.sampled)))
  }

  function date(text) {
    if (text) return column(text,'date')
    if (current?.timeline!=null) return current.timeline
    const dates=names.filter(c=>c.type==='date')
    return unique(dates) ?? unique(dates.filter(c=>/\bdate\b/.test(c.name)))
  }

  return {column,measurement,groups,currentGroup,rows,date,capacity}
}
