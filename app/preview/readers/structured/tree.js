import {MAX_TEXT} from '../grid/records.js'
import {el} from './common.js'

// JSON, JSONL and XML present the same expandable rows. Resolve children on
// demand. A large collection creates a bounded number of controls on open.
export function renderTree(ctx,top) {
  const tree=el('div','st-tree')
  const batch=160
  function entry(item,depth) {
    const {key,name,value,children,size}=item
    const expandable=children && size>0
    const row=el(expandable?'summary':'div','st-field')
    const text=value.length>MAX_TEXT ? value.slice(0,MAX_TEXT)+'…' : value
    row.append(el('span','st-name',name),el('span','st-value '+(item.type||''),text))
    ctx.target(row,key,name.slice(0,120)+' · '+value.slice(0,300))
    if (!expandable) return row
    const branch=el('details','st-branch')
    branch.append(row)
    function populate() {
      const list=el('div','st-children')
      const siblings=children()
      let count=0
      function next() {
        const end=Math.min(count+batch,size)
        for (;count<end;count++) list.append(entry(siblings.next().value,depth+1))
        if (count<size) {
          const more=ctx.button('Show next '+Math.min(batch,size-count),()=>{
            more.remove()
            next()
          })
          list.append(more)
        }
      }
      next()
      branch.append(list)
    }
    if (depth===0 || depth===1 && top.size<12 && size<18) {
      populate()
      branch.open=true
    } else {
      branch.addEventListener('toggle',()=>{
        if (branch.open && branch.childElementCount===1) populate()
      })
    }
    return branch
  }
  tree.append(entry(top,0))
  return tree
}
