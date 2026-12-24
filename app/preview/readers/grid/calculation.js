// A calculation can finish without changing the selection, the DOM or the
// reader's history. Only an explicit locate command changes the source view.
import {resolveBlind} from './analysis-plan.js'
import {rowNoun} from './analysis-local.js'
import {emptySpec,changeSpec,focusOf,noPin,replyFor,validatePlan,movement,scores} from './analysis-state.js'
import {measure,number} from './analysis-view-common.js'

export function calculation(ctx,{inspector,prefix,query,jump,stats,highlight}) {
  const token=crypto.randomUUID()
  let pending, disposed=false
  const check=()=>{
    if (disposed) throw Error('That sheet changed. Try again on the current sheet.')
  }
  if (!ctx.toolbar.childElementCount) inspector.append(ctx.info)
  ctx.status(stats)
  ctx.save({analysisToken:token,analysisActive:false})
  async function command(m) {
    try {
      if (disposed || m.token!==token) return {error:'The sheet changed.'}
      if (['cancel','suspend','highlight','history'].includes(m.kind)) return
      if (m.kind==='locate') {
        if (!Number.isInteger(m.row) || m.row<1 || !Number.isInteger(m.column) || m.column<0)
          throw Error('Choose a cell within the table.')
        highlight?.(m.rows || [m.row])
        jump(m.row-1,m.column)
        return {ok:true}
      }
      pending ??= query({op:'schema'})
      const schema=await pending
      check()
      const {columns,rows}=schema
      const base=m.base || emptySpec
      const context={columns,rows,active:!!m.base,spec:base,text:m.text,
        selected:focusOf(m.keys || [],token,prefix).selected}
      if (m.kind==='describe') {
        return {prefix,rows,selected:context.selected,uncertain:schema.uncertain,
          columns:columns.slice(0,128).map(({index,name,type,percent})=>({index,name:name.slice(0,180),type,percent}))}
      }
      if (m.prefix && m.prefix!==prefix) throw Error('Select the original worksheet to update this result.')
      if (m.kind==='records') {
        const records=await query({op:'records',spec:base,groupId:m.groupId,limit:m.limit ?? 40,offset:m.offset,
          columns:m.columns,extremes:m.extremes})
        check()
        return records
      }
      if (m.kind!=='calculate') throw Error('Unknown calculation request.')
      let plan={...m.spec,action:'update'}
      if (m.blind && Object.keys(plan).length>1) {
        plan=resolveBlind(plan,context)
        if (plan.action==='reply') return {error:plan.reply}
      }
      if (Object.keys(plan).length>1) validatePlan(plan)
      const spec=changeSpec(base,plan)
      const data=await query({op:'query',spec,stableControls:true})
      check()
      const noun=rowNoun(m.text || '',columns)
      let reply=replyFor({action:'update',measure:spec.measure},spec,data,noPin,columns,noun)
      if (!spec.groupBy.length && spec.measure==='count') {
        const unit=data.total===1 ? noun?.one || 'row' : noun?.plural || 'rows'
        reply=data.total.toLocaleString('en-US')+' '+unit+'.'
      } else if (spec.groupBy.length && data.groups.length) {
        const metric=spec.measure==='distinct'?null:columns[spec.column]
        reply=measure(spec,columns)+' by '+spec.groupBy.map(i=>columns[i].name).join(' / ')+'.\n'+
          data.groups.slice(0,10).map(g=>g.label+' · '+number(g.value,metric)).join('\n')
        if (data.groups.length>10) reply+='\nShowing the first 10 of '+data.groups.length+'.'
      }
      if (m.explain && m.prior)
        reply=movement(m.explain,spec,data,[{spec:m.prior.spec,scores:scores(m.prior.groups)}],columns).reply
      if (data.warnings.length) reply+='\n'+data.warnings.join(' ')
      const largest=Math.max(0,...data.groups.map(g=>Math.abs(g.value)))
      data.groups.forEach((g,i)=>{
        g.rank=i+1
        g.percent=largest?Math.abs(g.value)*100/largest:0
        g.display=number(g.value,spec.measure==='distinct'?null:columns[spec.column])
        // Membership is resolved on demand. Do not cache entire input records.
      })
      if (m.project) {
        if (!Array.isArray(m.project) || m.project.length>24) throw Error('Choose up to 24 fields.')
        const limit=Math.min(200,m.take ?? 200)
        const block=await query({op:'records',spec,columns:m.project,limit,groupId:m.groupId})
        check()
        data.rows=block.rows.map(({row,values})=>({id:'row:'+row,row,values}))
        data.rowCount=block.total
        if (block.total>limit) reply+='\nThe view contains the first '+limit+' matching rows.'
      }
      if (JSON.stringify(data).length>2000000) throw Error('Use fewer groups or columns for this result.')
      return {reply,prefix,spec,data}
    } catch (e) {
      return {error:e.message || 'Could not calculate this result.'}
    }
  }
  globalThis.readerAnalysis=command
  return ()=>{
    disposed=true
    if (globalThis.readerAnalysis===command) delete globalThis.readerAnalysis
    if (inspector.contains(ctx.info)) ctx.toolbar.after(ctx.info)
    ctx.save({analysisToken:null,analysisActive:false})
  }
}
