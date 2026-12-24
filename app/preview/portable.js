const {createHash} = require('node:crypto')
const render = require('./page')

// Only our fixed renderer may run in an exported document. Content is
// already reconstructed by the isolated allowlist and stays outside the
// script. The HTML remains readable even when scripts are disabled.
module.exports = function portable(markup, title, trail, turns) {
  if (!markup || markup.length>400000) return ''
  const data = JSON.stringify(turns || {}).replaceAll('<','\\u003c')
  const script = 'document.currentScript.remove();('+render.toString()+')({html:document.body.innerHTML,trail:'+!!trail+',turns:'+data+'})'
  const hash = createHash('sha256').update(script).digest('base64')
  const name = title.replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('>','&gt;')
  const csp = "default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; base-uri 'none'; form-action 'none'; script-src 'sha256-"+hash+"'"
  return '<!doctype html><html><head><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="'+csp+'">'+
    '<meta name="viewport" content="width=device-width, initial-scale=1"><title>'+name+'</title></head>\n'+
    '<body>'+markup+'<script>'+script+'</script></body></html>'
}
