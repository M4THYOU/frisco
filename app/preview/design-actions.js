// Validate structured model output. Never interpret user speech here.
const properties = (`
  color background-color opacity box-shadow text-shadow
  font-family font-size font-weight font-style line-height letter-spacing word-spacing
  text-align text-transform text-decoration text-decoration-color text-decoration-thickness
  white-space overflow-wrap text-overflow
  width height min-width min-height max-width max-height aspect-ratio box-sizing object-fit object-position
  padding margin gap row-gap column-gap
  border border-width border-color border-style border-radius outline outline-offset
  display align-items align-self justify-content justify-items justify-self align-content
  flex flex-direction flex-wrap flex-grow flex-shrink flex-basis order grid-template-columns grid-template-rows
  overflow overflow-x overflow-y vertical-align
`).trim().split(/\s+/)
for (const side of ['top','right','bottom','left']) {
  properties.push('margin-'+side,'padding-'+side,'border-'+side)
}
const functions = new Set(['rgb','rgba','hsl','hsla','oklch','oklab','clamp','min','max','minmax','fit-content'])

function validate(declarations) {
  if (!declarations || typeof declarations!=='object' || Array.isArray(declarations) ||
      ![null,Object.prototype].includes(Object.getPrototypeOf(declarations)))
    throw Error('Expected a set of style changes.')
  const entries = Object.entries(declarations)
  if (!entries.length || entries.length>24) throw Error('Specify between 1 and 24 style changes.')
  return Object.fromEntries(entries.map(([property,raw]) => {
    if (!properties.includes(property)) throw Error('This style property is not supported.')
    // Chromium checks property-specific syntax separately. Admit only plain
    // tokens and balanced, known functions before writing any stylesheet.
    const invalid = () => { throw Error('Unsupported value for '+property+'.') }
    if (typeof raw!=='string' || raw.length>240 || /[^a-zA-Z0-9 .,#%()\/-]/.test(raw) ||
        /--|\/\//.test(raw) || !raw.trim()) invalid()
    let depth = 0
    for (const [token,name] of raw.matchAll(/([a-zA-Z0-9-]*)\(|\)/g)) {
      if (token===')') {
        if (--depth<0) invalid()
      } else if (!functions.has(name) || ++depth>4) invalid()
    }
    if (depth) invalid()
    return [property,raw.trim()]
  }))
}

module.exports={validate,properties}
