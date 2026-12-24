import {context} from './context.js'
import {decode, delimited} from './records.js'
import {describe, readWindow, structured} from './data.js'
import {createAnalysis} from './analysis-engine.js'
import {checkAnalysisTable} from './analysis-values.js'

async function open({table,bytes,ext}) {
  if (table) {
    const {headers,rows}=table
    checkAnalysisTable(headers,rows?.length)
    if (!Array.isArray(rows) || rows.some(r=>!Array.isArray(r) || r.length>headers.length))
      throw Error('This table does not fit the grid.')
    return [structured(headers,rows)]
  }
  if (['json','jsonl','ndjson'].includes(ext)) {
    const {readJson}=await import('../structured/json.js')
    const text=decode(bytes)
    if (ext==='json' && text.length>40*1024*1024) throw Error('This JSON document exceeds the analysis limit.')
    const {table}=readJson(text,ext!=='json')
    if (!table) throw Error('Choose a list of records to analyze.')
    return [structured(table.headers,table.rows)]
  }
  if (['csv','tsv','txt'].includes(ext)) return [delimited(bytes,ext)]
  return (await import('./workbook.js')).workbook(bytes,ext)
}

// No DOM, no formula evaluation and no conversion of workbook content to HTML.
// Large parsed workbooks stay off the render thread throughout the preview.
let book, active, analyze, header
self.onmessage = async ({data,ports:[reply]})=>{
  try {
    const {sheet=0,range,analysis} = data
    if (data.bytes || data.table) {
      book=active=analyze=undefined
      book=await open(data)
      reply.postMessage({value:book.map(s=>s.name)})
    } else {
      const source=book?.[sheet]
      if (!Number.isInteger(sheet) || !source) throw Error('Choose a sheet in the current file.')
      if (analysis) {
        if (active!==source || header!==analysis.header) {
          analyze=createAnalysis(source,analysis.header)
          header=analysis.header
          active=source
        }
        reply.postMessage({value:analyze(analysis)})
      } else {
        reply.postMessage({value:data.focus ? context(source,data.focus) : range ? readWindow(source,range) : describe(source)})
      }
    }
  } catch (error) {
    reply.postMessage({error:error.message || 'Unable to open this spreadsheet.'})
  }
}
