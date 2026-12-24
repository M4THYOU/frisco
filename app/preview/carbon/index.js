// Only fixed bundled assets are read here. Keep font bytes out of the editable
// source, model context and undo history. The portable export carries its CSS.
const {readFileSync} = require('node:fs')
const read = name => readFileSync(__dirname+'/'+name)
let css, notices
module.exports = function carbon(request) {
  if (!request.html?.includes('frisco-carbon') &&
      !request.blocks?.some(block=>block.html.includes('frisco-carbon'))) return ''
  if (!css) {
    const faces = [300,400,600].map(weight=>{
      const data = read('plex-'+weight+'.woff2').toString('base64')
      return '@font-face{font-family:"IBM Plex Sans";font-weight:'+weight+';src:url(data:font/woff2;base64,'+data+') format("woff2")}'
    })
    css = faces.join('\n')+'\n'+read('white.css')+'\n'+read('landing.css')
  }
  if (request.capture!=='export') return css
  // A downloaded HTML file travels separately from the app's licenses.
  notices ||= ['ibm-plex-sans-LICENSE.txt','themes-LICENSE.txt']
    .map(name=>'/*\n'+read(name)+'\n*/').join('\n')
  return notices+'\n'+css
}
