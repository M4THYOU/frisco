// Runs in Chromium's isolated preload world. No API is exposed to the page.
const {ipcRenderer} = require('electron')
window.addEventListener('keydown', event => {
  if (!event.isTrusted || event.isComposing || event.key !== 't' ||
      event.ctrlKey || event.metaKey || event.altKey || event.shiftKey) return
  const editing = event.composedPath().some(el => el.isContentEditable ||
    el.matches?.('textarea,input,select,[role="textbox"]'))
  if (editing || document.designMode === 'on') return
  event.preventDefault()
  event.stopImmediatePropagation()
  if (!event.repeat) ipcRenderer.send('open-canvas-chat')
}, true)
