extends RefCounted

# A page owns placement only. Its members keep their IDs, controls, data,
# revision history and source permissions, including when moved to another page.
var pages := []
var rects := {}
var ui

func _init(workspace):
	ui=workspace

func find_page(id: String) -> Dictionary:
	for page in pages:
		if id in page.ids: return page
	return {}

func anchor(id: String) -> String:
	var page:=find_page(id)
	return page.ids[0] if page else id

func rail() -> Array:
	return ui.tabs.opened.filter(func(id):return anchor(id)==id)

func title(id: String) -> String:
	var page:=find_page(id)
	return page.title if page else ui.tabs.title(id)

func web(page: Dictionary) -> bool:
	return page and page.ids.all(func(id):return ui.tabs.tools.has(id) and ui.tabs.tools[id].html and not ui.tabs.tools[id].nodes)

func restore(saved: Array):
	var seen:={}
	pages=[]
	for page in saved:
		if not page is Dictionary or not page.get("ids") is Array or not page.get("title") is String: continue
		if page.ids.size()<2 or page.ids.size()>8 or not page.get("rows") is Array: continue
		var members: Array=ui.tabs.opened if page.ids[0] in ui.tabs.opened else ui.tabs.closed
		var placed:=[]
		for row in page.rows:
			if not row is Array or row.is_empty(): placed.clear(); break
			for id in row:
				if id in members and id in page.ids and id not in placed and not seen.has(id): placed.append(id)
		if placed.size()!=page.ids.size() or page.rows.reduce(func(n,row):return n+row.size(),0)!=placed.size(): continue
		for id in page.ids: seen[id]=true
		pages.append(page)

func detach(id: String):
	var page:=find_page(id)
	if not page: return
	var next:=pages.duplicate()
	next.erase(page)
	apply_pages(next)

func apply_pages(next: Array):
	var old:=pages
	restore(next)
	for page in old+pages:
		if page in old and page in pages: continue
		for id in page.ids:
			if ui.tabs.tools.has(id) and ui.tabs.tools[id].html: ui.discard_reader(id)
	ui.studio.split=[]
	ui.studio.navigation+=1
	ui.studio.writes.layout=ui.studio.stamp
	ui.show_selected()

func blocks(id: String) -> Array:
	var page:=find_page(id)
	var out:=[]
	if web(page) and anchor(id)==id:
		for key in page.ids:
			var view: Dictionary=ui.studio.rendered[key]
			out.append({"id":key,"html":view.html,"hidden":view.hidden,"selected":ui.tabs.tools[key].select})
	return out

func at(point: Vector2) -> String:
	for id in rects:
		if rects[id].has_point(point): return id
	return ui.tabs.active

func layout(page: Dictionary,area: Rect2):
	rects.clear()
	if not page: return
	var rows: Array=page.rows
	var y:=area.position.y
	for i in rows.size():
		var x:=area.position.x
		var row: Array=rows[i]
		var end:=roundf(area.position.y+area.size.y*(i+1)/rows.size())
		var width:=area.size.x/row.size()
		for j in row.size():
			var right:=roundf(area.position.x+width*(j+1))
			rects[row[j]]=Rect2(x,y,right-x,end-y)
			x=right
		y=end

# Chromium shares one document. Persist control values under the original
# tool IDs so separating a page also restores each tool's own fields.
func form_for(page: Dictionary) -> Dictionary:
	var merged:={"fields":[],"sort":[]}
	for id in page.ids:
		var form: Dictionary=ui.studio.forms.get(id,{})
		for part in ["fields","sort"]:
			for pair in form.get(part,[]):
				var value: Dictionary=pair[1].duplicate()
				if part=="sort" and value.get("column") is String: value.column=id+"::"+value.column
				merged[part].append([id+"::"+pair[0],value])
	return merged

func save_form(id: String, form: Dictionary):
	var group:=find_page(id)
	if not web(group):
		ui.studio.forms[id]=form
		return
	for member in group.ids:
		var local:={"fields":[],"sort":[],"scroll":form.get("scroll",[0,0])}
		var prefix: String=member+"::"
		for part in ["fields","sort"]:
			for pair in form.get(part,[]):
				if not pair[0].begins_with(prefix): continue
				var value: Dictionary=pair[1].duplicate()
				if part=="sort" and value.get("column") is String: value.column=value.column.trim_prefix(prefix)
				local[part].append([pair[0].trim_prefix(prefix),value])
		ui.studio.forms[member]=local
