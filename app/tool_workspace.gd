extends RefCounted

# The project owns calculations. A tab is a view of one calculation and can
# outlive its source reader. Each re-query produces a new immutable result.
const Spec = preload("res://tool_spec.gd")
const Fields = preload("res://tool_fields.gd")
var ui
var results := {}
var sequence := []
var split := []
var links := []
var ratio := 0.5
var past := []
var future := []
var stamp := 0
var writes := {}
var navigation := 0
var rendered := {}
var scenes := {}
var strips := {}
var playing := {}
var pending := {}
var highlights := {}
var cursor := {}
var drafts := {}
var forms := {}
var rotations := {}
var history_revision := 0

func _init(workspace):
	ui=workspace

func valid(saved: Dictionary) -> bool:
	if not saved: return true
	for key in ["tools","results"]:
		if not saved.get(key) is Dictionary: return false
	for key in ["sequence","split","links","past","future"]:
		if not saved.get(key) is Array: return false
	if not saved.get("playback",{}) is Dictionary: return false
	for id in saved.get("playback",{}):
		var play=saved.playback[id]
		if not play is Dictionary or not play.get("key") is String or not play.get("initial") is bool or not play.get("gesture") is String: return false
	for key in saved.results:
		var item = saved.results[key]
		if not key is String or not item is Dictionary or not item.get("source") is String or not item.get("data") is Dictionary or not item.get("spec") is Dictionary: return false
	for key in saved.tools:
		var tool = saved.tools[key]
		if not key is String or not key.begins_with("tool-") or not tool is Dictionary or not tool.get("title") is String: return false
		for name in ["nodes","controls","hidden"]:
			if not tool.get(name) is Array: return false
		if not tool.get("html") is String or not tool.get("camera") is Dictionary or not tool.get("state") is Dictionary: return false
		if tool.get("result") and not saved.results.has(tool.result): return false
	for key in saved.sequence:
		if not saved.results.has(key): return false
	return true

func snapshot() -> Dictionary:
	# Playback is part of the interface. Its monotonic clock and any in-flight
	# calculation belong to this process only.
	var playback := {}
	for id in playing:
		var player: Dictionary=playing[id]
		playback[id]={"key":player.key,"initial":player.initial,"gesture":player.gesture}
	return {"pages":ui.pages.pages,"rotations":rotations,"forms":forms,"tools":ui.tabs.tools,"results":results,"sequence":sequence,"split":split,"ratio":ratio,"links":links,"past":past,"future":future,"playback":playback}

func restore(saved: Dictionary):
	var tabs=ui.tabs
	if saved:
		forms=saved.get("forms",{})
		rotations=saved.get("rotations",{})
		tabs.tools=saved.tools
		ui.pages.restore(saved.get("pages",[]))
		results=saved.results
		sequence=saved.sequence
		links=saved.links
		past=saved.past
		future=saved.future
		ratio=clampf(saved.get("ratio",0.5),0.2,0.8)
		if saved.split.size()==2 and tabs.active in saved.split and saved.split.all(func(id):return id in tabs.opened): split=saved.split
		for id in saved.get("playback",{}):
			if id not in tabs.opened or not tabs.tools.has(id): continue
			var state: Dictionary=saved.playback[id]
			if tabs.tools[id].controls.any(func(c):return c.id==state.key and c.has("min") and c.min<c.max):
				playing[id]=state.merged({"at":Time.get_ticks_msec()+750})
		if playing: ui.set_process(true)
	# Isolate pre-existing interactive reports once. Keep the old controls,
	# pins and undo history, even if the original file was a closed tab.
	for id in tabs.files.keys():
		var state: Dictionary = tabs.reader_state[id]
		if state.get("detachedReport") or (not state.get("analysis") and not state.get("analyses",[]).any(func(a):return a[1]!=null)): continue
		var key := fresh("file")
		tabs.files[key]=tabs.files[id]
		tabs.derived_from[key]=[id]
		tabs.reader_state[key]=state.duplicate(true)
		tabs.reader_state[key].detachedReport=true
		if tabs.opened.has(id): tabs.opened.insert(tabs.opened.find(id)+1,key)
		else: tabs.closed.append(key)
		for field in ["analysis","analyses","analysisActive"]: state.erase(field)

func fresh(prefix: String) -> String:
	return prefix+"-"+Crypto.new().generate_random_bytes(8).hex_encode()

func visible_ids() -> Array:
	var page: Dictionary=ui.pages.find_page(ui.tabs.active)
	if page: return page.ids
	return split if split.size()==2 and ui.tabs.active in split else [ui.tabs.active]

func focus_id() -> String:
	if ui.camera_covers_canvas(): return ui.tabs.active
	var gaze=ui.gaze_view
	if ui.pages.find_page(ui.tabs.active) and gaze and gaze.stage=="tracking" and gaze.has_live_dot() and not ui.shade and not ui.dock.blocks_gaze(gaze):
		var id: String=ui.pages.at(gaze.dot_position())
		var page: Dictionary=ui.pages.find_page(id)
		if ui.pages.web(page) and ui.readers.has(id):
			var key: String=ui.readers[id].target.get("key","")
			var member:=key.get_slice("::",0)
			if member in page.ids: return member
		return id
	if split and gaze and gaze.stage=="tracking" and gaze.has_live_dot() and not ui.shade and not ui.dock.blocks_gaze(gaze):
		var point: Vector2 = gaze.dot_position()
		if point.y>=52: return split[0 if point.x<ui.size.x*ratio else 1]
	return ui.tabs.active

func describe_tool(id: String) -> Dictionary:
	var tool: Dictionary=ui.tabs.tools[id]
	var info := {"id":id,"title":tool.title,"result":tool.result,"state":tool.state,"controls":tool.controls,"hidden":tool.hidden,"select":tool.select}
	for request in drafts:
		if drafts[request].id==id: info.building=request
	if tool.nodes:
		if tool.has("scan"):
			info.can_add_views=tool.scan.has("views") and ui.looks.astra
			info.local_model="Local 3D model. Its named groups hold meshes. Keep the group IDs when editing. Scale and hidden parts are estimates."
			if tool.scan.has("observation"): info.scan_observation=tool.scan.observation
			if tool.scan.get("partial"): info.local_model+=" The camera captured a partial view."
		info.nodes=tool.nodes
		if tool.get("offsets"): info.offsets=tool.offsets
		info.camera=tool.camera.duplicate()
		if rotations.has(id): info.camera.yaw=fmod(info.camera.yaw+rotations[id],360.0)
		info.background=tool.background
	else: info.html=tool.html
	return info

func describe(origin: String, tracked: bool) -> Dictionary:
	var recent := sequence.slice(maxi(0,sequence.size()-16))
	for key in ui.tabs.opened:
		if ui.tabs.tools.has(key):
			var result: String=ui.tabs.tools[key].result
			if result and result not in recent: recent.push_front(result)
	var items := []
	for key in recent:
		var r: Dictionary = results[key]
		var item := {"id":key,"source":r.source,"request":r.get("request",""),"parent":r.get("parent",""),"can_answer":r.has("answer")}
		if tracked:
			item.spec=r.spec
			item.ranked_ids=r.data.groups.map(func(g):return g.id)
			if r.get("project"): item.project=r.project
			if r.get("lookup"): item.lookup=r.lookup
			if r.get("columns"): item.columns=r.columns
		items.append(item)
	var undoable := []
	for index in range(maxi(0,past.size()-16),past.size()):
		var entry: Dictionary=past[index]
		if entry.author and revert_index(entry.author)>=0:
			undoable.append({"request":entry.author,"targets":entry.after.keys()})
	return {"pages":ui.pages.pages,"textures":preload("res://views/scene_geometry.gd").materials().keys(),"visible":visible_ids(),"links":links,"results":items,"active":origin,"undoable":undoable,"can_redo":not future.is_empty()}

func connected(id: String) -> Array:
	var list := [id]
	for pair in links:
		if id in pair:
			for peer in pair:
				if peer not in list and peer in ui.tabs.opened: list.append(peer)
	return list

func surface(id: String):
	if ui.pages.web(ui.pages.find_page(id)): id=ui.pages.anchor(id)
	if scenes.has(id): return scenes[id]
	if id==ui.tabs.WEB: return ui.page_surface
	if ui.readers.has(id): return ui.readers[id]
	if ui.extra_canvases.has(id): return ui.extra_canvases[id]
	return ui.canvas

# Detect collisions at the property level. Commits replay on the current
# revision, so parallel commands for different scene objects can both land.
func fields(op: Dictionary) -> Array:
	var keys := []
	for key in op:
		match key:
			"op","target","as","replace": continue
			"camera","state","set","offsets":
				if op[key] is Dictionary:
					for field in op[key]: keys.append(("state" if key=="set" else key)+"."+str(field))
			"controls","nodes":
				if op[key] is Array:
					for item in op[key]:
						if item is Dictionary and item.has("id"): keys.append("part."+str(item.id))
			"remove":
				if op.remove is Array:
					for name in op.remove: keys.append("part."+str(name))
			"show","hide","hidden": keys.append("hidden")
			"patches": keys.append("html")
			_: keys.append(key)
	return keys

# The object's descriptor is also used for references during speech and
# parallel operations. Screen placement is semantic, never a gaze coordinate.
func identify(item: Dictionary,id: String):
	var tabs=ui.tabs
	var visible:=visible_ids()
	item.position="background" if id not in visible else ("full" if visible.size()==1 else ("left" if visible[0]==id else "right"))
	if ui.pages.find_page(id): item.composition_id=ui.pages.anchor(id)
	item.revision=tabs.revision(id)[1]
	item.operations=["focus","merge","arrange"]
	if item.has("composition_id"):
		item.operations.append("unmerge")
		var group: Dictionary=ui.pages.find_page(id)
		if id in visible:
			for i in group.rows.size():
				var row: Array=group.rows[i]
				if id in row: item.position="row %d, item %d" % [i+1,row.find(id)+1]
	if forms.has(id):
		var available:=Fields.describe(forms[id],not item.get("result","").is_empty())
		if available:
			item.fields=available
			item.operations.append("input")
	if tabs.derived_from.has(id): item.sources=tabs.derived_from[id].filter(func(key):return key in tabs.opened)
	if tabs.tools.has(id):
		item.operations.append_array(["change","close","link","unlink","select","hide","show"])
		if item.controls:
			item.operations.append("set")
			if item.controls.any(func(c):return c.has("min") and c.min<c.max): item.operations.append_array(["play","pause"])
		if item.result:
			item.operations.append("query")
			if results.get(item.result,{}).get("spec",{}).get("measure")=="sum":
				item.operations.append("compare_totals")
		if item.has("camera"): item.operations.append("camera")
		if playing.has(id): item.playing=playing[id].key
		item.edits=past.filter(func(edit):return edit.after.has(id)).slice(-8).map(func(edit):return edit.author)
	elif tabs.folders.has(id):
		return
	elif tabs.files.has(id):
		if not tabs.reader_state[id].get("detachedReport") and (tabs.reader_state[id].has("gridSheet") or (ui.readers.has(id) and ui.readers[id].analysis_token)):
			item.operations.append_array(["query","locate"])
	elif id==tabs.WEB:
		if ui.design.active(): item.operations.append("design")
		elif not item.get("read_only"): item.operations.append("edits")
	else:
		item.operations.append("pages" if tabs.is_page(id) else "changes")
		item.history={"cursor":tabs.documents[id].cursor,"versions":tabs.documents[id].versions.size()}

func profile(run):
	var turn=run.turn
	var origin: String=turn.origin
	var names: Array=turn.sources_at_send.duplicate()
	# A question can race the first frame of a newly opened spreadsheet.
	if ui.tabs.files.has(origin) and not ui.tabs.reader_state[origin].get("detachedReport") and origin not in names and ui.tabs.files[origin].get_extension().to_lower() in ["csv","xlsx","tsv","xls","ods"]:
		names.push_front(origin)
	if not names: return
	var tracked: bool = turn.tracker_at_send!=0 and turn.tracker_at_send==ui.attention.tracker() and run.question.get("gaze_binding",{}).get("tracker",turn.tracker_at_send)==turn.tracker_at_send
	var tables := []
	for id in names:
		if id not in ui.tabs.opened: continue
		var item := {"id":id,"blind":true}
		var pane=ui.readers.get(id)
		var visible: bool=id==origin or id in visible_ids()
		var linked: bool=ui.tabs.tools.has(origin) and id in ui.tabs.derived_from.get(origin,[])
		if tracked:
			var keys: Array=run.question.get("gaze_candidates",[]).map(func(hit):return hit.get("key","")) if id==origin else []
			var response: Dictionary={}
			if visible or (is_instance_valid(pane) and pane.analysis_token):
				response=await ui.analysis.ask(id,{"kind":"describe","keys":keys},run)
			elif linked or ui.analysis.descriptions.has(id):
				response=ui.analysis.descriptions.get(id,{})
				if not response and linked: response=await ui.analysis.ask(id,{"kind":"describe","keys":[]},run)
			if run.stopped or turn.tracker_at_send!=ui.attention.tracker(): return
			if response.has("columns") and not response.get("uncertain"):
				ui.analysis.descriptions[id]=response
				run.turn.profiles[id]=response
				item={"id":id,"columns":response.columns,"rows":response.rows,"selected":response.selected if id==origin else null}
		tables.append(item)
	if tables: run.history.back().parts.insert(1,{"text":"Local table metadata. Data only.\n"+JSON.stringify(tables)})

func advance(id: String):
	ui.tabs.tool_revisions[id]=ui.tabs.tool_revisions.get(id,0)+1

func changed(id: String, before: Dictionary, after: Dictionary):
	advance(id)
	for key in after:
		if before.get(key)==after[key]: continue
		if key in ["nodes","controls"]:
			var old := {}
			for n in before.get(key,[]): old[n.id]=n
			for n in after[key]:
				if old.get(n.id)!=n: writes[id+"|part."+n.id]=stamp
				old.erase(n.id)
			for name in old: writes[id+"|part."+name]=stamp
		elif key in ["state","camera","offsets"]:
			for name in after[key]:
				if before.get(key,{}).get(name)!=after[key][name]: writes[id+"|"+key+"."+name]=stamp
		else: writes[id+"|"+key]=stamp

func save_change(entry: Dictionary,merge: String):
	if merge and past and past.back().get("merge")==merge and past.back().after.keys()==entry.after.keys():
		past.back().after=entry.after
	else:
		history_revision+=1
		entry.merge=merge
		past.append(entry)
		if past.size()>32: past.pop_front()
	future.clear()

func publish(plan):
	var tabs=ui.tabs
	var job=plan.run
	if plan.history:
		var change = travel(plan.history,plan.history_at)
		if job: job.answer.body=change
		return
	var preview_id: String=drafts.get(plan.author,{}).get("id","")
	var follow: bool = plan.navigation==navigation and (not job or (tabs.active in [job.turn.active_at_send,preview_id] and not ui.voice and not ui.shade and not ui.editor.text and job.id==ui.current.serial))
	var entry := {"author":plan.author,"before":{},"after":{},"created":plan.created.duplicate(),"closed":plan.close.duplicate()}
	if plan.documents: entry.documents=plan.documents
	if plan.forms: entry.forms=plan.forms
	if job and job.turn.created: entry.created.append_array(job.turn.created)
	# Respect navigation for edits. A new artifact always opens when ready.
	if entry.created: follow=true
	if plan.close and split and split.any(func(key):return key in plan.close): entry.split=[split.duplicate(),[]]
	stamp+=1
	for id in plan.computed:
		results[id]=plan.computed[id]
		sequence.append(id)
	for id in plan.next_tools:
		var value: Dictionary=plan.next_tools[id]
		var old: Dictionary=tabs.tools.get(id,{})
		if value==old and id!=preview_id: continue
		if id==preview_id:
			drafts.erase(plan.author)
			tabs.building.erase(id)
		else:
			for draft in drafts.values():
				if draft.id!=id: continue
				for pair in plan.patches:
					if pair[0]==id: draft.overrides.append(pair[1])
		entry.before[id]={} if id==preview_id else old
		entry.after[id]=value
		if not old: tabs.opened.append(id)
		install(id,value,plan.rendered[id])
		if not plan.control_tick: playing.erase(id)
	for id in plan.forms: apply_form(id,plan.forms[id][1])
	if plan.links!=null and plan.links!=links:
		entry.links=[links,plan.links]
		links=plan.links
		writes.layout=stamp
		clear_focus()
	if plan.arrangement!=null and follow:
		entry.split=[split.duplicate(),plan.arrangement.duplicate()]
		writes.layout=stamp
	if plan.composition!=null:
		entry.pages=[ui.pages.pages,plan.composition]
		entry.split=[split.duplicate(),[]]
		if follow: tabs.select(plan.page_focus)
		ui.pages.apply_pages(plan.composition)
	if entry.after or entry.closed or entry.created or entry.has("forms") or entry.has("documents") or entry.has("links") or entry.has("split"):
		save_change(entry,plan.merge)
		if job: job.answer.tool_change=true
	for id in plan.close:
		ui.close_tab(id,false)
	if follow and plan.arrangement!=null:
		arrange(plan.arrangement)
	elif entry.created and plan.composition==null:
		var target: String=plan.visit if plan.visit in entry.created else entry.created.back()
		if tabs.active!=target: ui.reveal_result(target,job.turn if job else null)
		else:
			tabs.save()
			ui.layout()
	elif follow and plan.visit:
		if tabs.active!=plan.visit: ui.select_tab(plan.visit)
	elif entry.after or plan.created:
		tabs.save()
		ui.layout()
	if follow and plan.locate and ui.readers.has(plan.visit):
		var pane=ui.readers[plan.visit]
		plan.locate.merge({"token":pane.analysis_token,"epoch":pane.epoch})
		pane.command("analysis",plan.locate)
	for step in plan.player: animate(step[0],step[1])
	if job:
		job.answer.results=plan.computed.keys()
		if plan.local_reply:
			if not plan.next_tools or plan.locate: job.answer.body=plan.local_reply
			# Never replay computed labels, source values or rendered markup.
			job.client.parts=[{"text":"Local calculation completed. Refer to the result by its ID in the workspace."}]
		for id in plan.affected:
			if id not in job.answer.tab_ids: job.answer.tab_ids.append(id)
			if id not in job.question.tab_ids: job.question.tab_ids.append(id)
	if plan.control_tick: trim_ticks()

func trim_ticks():
	# Do not grow the project on every frame of a slider drag or playback.
	var keep := {}
	for tool in ui.tabs.tools.values(): keep[tool.result]=true
	for entry in past+future:
		for value in entry.before.values()+entry.after.values():
			if value: keep[value.result]=true
	for key in sequence.duplicate():
		if results[key].author or results[key].has("recovered") or keep.has(key): continue
		for child in results.values():
			if child.parent==key: child.parent=results[key].parent
		results.erase(key)
		sequence.erase(key)

func install(id: String,value: Dictionary,view: Dictionary,previewing:=false):
	var tabs=ui.tabs
	var old: Dictionary=tabs.tools.get(id,{})
	tabs.tools[id]=value
	if previewing: advance(id)
	else: changed(id,old,value)
	var r: Dictionary=results.get(value.result,{})
	if r:
		tabs.derived_from[id]=[r.source]
		if r.has("lookup"): tabs.derived_from[id].append(r.lookup.source)
	var before: Dictionary=rendered.get(id,{})
	rendered[id]=view
	if not r: tabs.derived_from.erase(id)
	if not value.camera.spin or old and old.camera.yaw!=value.camera.yaw: rotations.erase(id)
	if scenes.has(id): scenes[id].present(value,view)
	var host: String=ui.pages.anchor(id)
	if ui.pages.web(ui.pages.find_page(id)) and ui.readers.has(host):
		if before and before.html==view.html and before.hidden==view.hidden:
			ui.readers[host].command("emphasize",{"key":highlights.get(id,""),"selected":value.select})
		else:
			ui.readers[host].refresh_art({"intent":"instant"})
	elif ui.readers.has(id):
		var pane=ui.readers[id]
		var previous: Dictionary=pane.artifact.doc
		pane.artifact.doc=view
		if old and previous.html==view.html and previous.title==view.title and old.hidden==value.hidden:
			pane.command("emphasize",{"key":highlights.get(id,""),"selected":value.select})
		else:
			pane.refresh_art({"intent":"instant"} if old and old.html==value.html else {})
	if strips.has(id): strips[id].update(value)

func arrange(ids: Array):
	if ids.is_empty() or not ids.all(func(key):return key in ui.tabs.opened): return
	ui.remember_scroll()
	navigation+=1
	split=ids.duplicate() if ids.size()==2 else []
	ui.tabs.select(ui.tabs.active if ui.tabs.active in ids else ids[0])
	ui.show_selected()

func apply_form(id: String,value: Dictionary):
	forms[id]=value.duplicate(true)
	writes[id+"|form"]=stamp
	var host: String=ui.pages.anchor(id) if ui.pages.web(ui.pages.find_page(id)) else id
	if ui.readers.has(host): ui.readers[host].refresh_art({"intent":"instant"},true)

func travel(direction: int, at := -1) -> String:
	var timeline := past if direction<0 else future
	if not timeline: return "No more changes."
	var entry: Dictionary=timeline[at]
	var backwards:=direction<0
	var dest: Dictionary=entry.before if backwards else entry.after
	var original: Dictionary=entry.after if backwards else entry.before
	var updates := {}
	var views := {}
	var tabs=ui.tabs
	for id in entry.get("forms",{}):
		if not Fields.same_values(forms.get(id,{}),entry.forms[id][1 if backwards else 0]):
			return "A newer input changed this form."
	for id in entry.get("documents",{}):
		if not tabs.documents.has(id) or tabs.documents[id].doc!=entry.documents[id][1 if backwards else 0]:
			return "A later edit changed a document in this request."
	for id in dest:
		if not tabs.tools.has(id): return "That tool is no longer available."
		var next: Dictionary=dest[id]
		if not next: continue
		if original[id] and tabs.tools[id]!=original[id]:
			next=reverse_fields(tabs.tools[id],original[id],next)
			if not next: return "A later edit changed the same property."
		var view:=Spec.render(next,results.get(next.result,{}))
		if view.has("error"): return view.error
		updates[id]=next
		views[id]=view
	history_revision+=1
	timeline.remove_at(at)
	var opposite:=future if backwards else past
	opposite.append(entry)
	stamp+=1
	writes.layout=stamp
	for id in updates:
		playing.erase(id)
		install(id,updates[id],views[id])
	if entry.has("links"): links=entry.links[0 if backwards else 1].duplicate(true)
	for id in entry.get("forms",{}): apply_form(id,entry.forms[id][0 if backwards else 1])
	for id in entry.get("documents",{}):
		tabs.documents[id].commit(entry.documents[id][0 if backwards else 1])
		ui.refresh_document(id)
	for id in (entry.created if backwards else entry.closed):
		if id in tabs.opened: ui.close_tab(id,false)
	for id in (entry.closed if backwards else entry.created):
		if id in tabs.closed: ui.select_tab(id)
	if entry.has("pages"): ui.pages.apply_pages(entry.pages[0 if backwards else 1])
	if entry.has("split"):
		var restore_ids: Array=entry.split[0 if backwards else 1]
		arrange(restore_ids if restore_ids else [tabs.active])
	ui.layout()
	return "Undid the change." if backwards else "Restored the change."

func reverse_fields(current: Dictionary, prior: Dictionary, next: Dictionary) -> Dictionary:
	var value:=current.duplicate(true)
	for key in prior:
		if next[key]==prior[key]: continue
		if key in ["state","camera","offsets"]:
			for name in prior[key].merged(next[key]):
				if prior[key].get(name)==next[key].get(name): continue
				if value[key].get(name)!=prior[key].get(name): return {}
				if next[key].has(name): value[key][name]=next[key][name]
				else: value[key].erase(name)
		elif key in ["nodes","controls"]:
			var before := {}
			var after := {}
			for item in prior[key]: before[item.id]=item
			for item in next[key]: after[item.id]=item
			for name in before.merged(after):
				if before.get(name)==after.get(name): continue
				var i: int=value[key].find_custom(func(item):return item.id==name)
				if (value[key][i] if i>=0 else null)!=before.get(name): return {}
				if not after.has(name): value[key].remove_at(i)
				elif i<0: value[key].append(after[name])
				else: value[key][i]=after[name]
		elif current[key]==prior[key]: value[key]=next[key]
		else: return {}
	return value

func revert_index(author: int) -> int:
	for i in range(past.size()-1,-1,-1):
		if past[i].author==author:
			if i==past.size()-1: return i
			var entry: Dictionary=past[i]
			if entry.created or entry.closed or entry.has("links") or entry.has("split"): return -1
			for id in entry.before:
				if not reverse_fields(ui.tabs.tools[id],entry.after[id],entry.before[id]): return -1
			return i
	return -1

func direct(id: String, patch: Dictionary, gesture := "", playback := false):
	# Keep the last sample of a drag while a previous query is outstanding.
	# Coalesce within the gesture, never across controls or separate actions.
	if not ui.tabs.tools.has(id) or id not in ui.tabs.opened: return
	var name: String = str(patch.get("set",{}).keys().front()) if patch.get("set") else ""
	var key:=id+"|"+name
	if pending.has(key) and name:
		pending[key]=[patch,gesture,playback]
		return
	pending[key]=[]
	var plan=preload("res://tool_plan.gd").new(ui)
	plan.merge=id+"|"+gesture if gesture else ""
	plan.control_tick=playback or not name.is_empty()
	var error: String=await plan.stage([patch.merged({"op":"change","target":id})])
	if not is_instance_valid(ui) or ui.analysis.stopping: return
	var next: Array=pending.get(key,[])
	pending.erase(key)
	if not error and (not playback or playing.has(id)):
		publish(plan)
	elif error and not next and id in ui.tabs.opened:
		playing.erase(id)
		if strips.has(id): strips[id].update(ui.tabs.tools[id])
		if not ui.shade: ui.note(ui.dialog("Couldn’t apply this change"),error)
	if next: direct(id,next[0],next[1],next[2])

func animate(id: String,key: String):
	playing.erase(id)
	if key: playing[id]={"key":key,"at":0,"gesture":"play"+str(Time.get_ticks_usec()),"initial":true}
	if strips.has(id): strips[id].update(ui.tabs.tools[id])
	if key: ui.set_process(true)

func tick():
	var now:=Time.get_ticks_msec()
	for id in playing.keys():
		var play: Dictionary=playing[id]
		if id not in visible_ids() or ui.voice or ui.shade or play.at>now or pending.has(id+"|"+play.key): continue
		var tool: Dictionary=ui.tabs.tools[id]
		var found: Array=tool.controls.filter(func(c):return c.id==play.key)
		if not found: animate(id,""); continue
		var c: Dictionary=found.front()
		var next: float=tool.state[c.id]+c.get("step",1)
		if next>c.max and not play.initial:
			animate(id,"")
			continue
		play.initial=false
		play.at=now+(750 if c.get("ticks") else 125)
		direct(id,{"set":{c.id:(c.min if next>c.max else next)}},play.gesture,true)

func pick(id: String,key: String):
	if not ui.tabs.tools.has(id): return
	var next: String=key if ui.tabs.tools[id].select!=key else ""
	var changes := [{"op":"change","target":id,"select":next}]
	var plan=preload("res://tool_plan.gd").new(ui)
	if not await plan.stage(changes): publish(plan)

func clear_focus():
	for key in highlights.keys(): highlight(key,"")

func highlight(id: String,key: String):
	if not ui.tabs.tools.has(id) or highlights.get(id,"")==key: return
	if key: highlights[id]=key
	else: highlights.erase(id)
	if ui.pages.web(ui.pages.find_page(id)):
		var pane=ui.readers.get(ui.pages.anchor(id))
		if pane: pane.command("emphasize",{"key":key,"selected":ui.tabs.tools[id].select})
	for peer in connected(id):
		if ui.pages.anchor(peer)==ui.pages.anchor(id) and ui.pages.web(ui.pages.find_page(id)): continue
		if peer==id: continue
		var other: String=key if key else highlights.get(peer,"")
		if scenes.has(peer): scenes[peer].mark(other)
		elif ui.readers.has(peer) and ui.tabs.tools.has(peer):
			ui.readers[peer].command("emphasize",{"key":other,"selected":ui.tabs.tools[peer].select})

func ensure_view(id: String):
	var tool: Dictionary=ui.tabs.tools[id]
	if not rendered.has(id):
		rendered[id]=Spec.render(tool,results.get(tool.result,{}))
		if rendered[id].has("error"):
			ui.tabs.warning=rendered[id].error
			return
	if tool.nodes and not scenes.has(id):
		var scene:=preload("res://views/spatial.gd").new()
		scenes[id]=scene
		ui.add_child(scene)
		ui.move_child(scene,ui.divider.get_index())
		scene.mount(ui,id)
		scene.present(tool,rendered[id])
	if not strips.has(id):
		var strip:=preload("res://views/tool_controls.gd").new()
		strips[id]=strip
		ui.add_child(strip)
		ui.move_child(strip,ui.divider.get_index())
		strip.mount(ui,id)
		strip.update(tool)

func forget(id: String):
	playing.erase(id)
	highlight(id,"")
	for surfaces in [scenes,strips]:
		if surfaces.has(id):
			surfaces[id].hide()
			surfaces[id].queue_free()
			surfaces.erase(id)
	rendered.erase(id)

func menu(items):
	var id: String=ui.tabs.active
	var tool: Dictionary=ui.tabs.tools[id]
	if tool.has("scan"):
		if tool.scan.has("views") and ui.looks.astra:
			ui.row(items,"Add views…","Paperclip",ui.looks.view_menu.bind(preload("res://scan_asset.gd").target(ui,id)))
		ui.row(items,"Reset model view","History",func():
			ui.close_dialog()
			direct(id,{"camera":tool.scan.home.duplicate()}))
		ui.row(items,"Export original GLB…","Share",preload("res://scan_asset.gd").export_original.bind(ui,tool))
	ui.row(items,"Undo change","History",menu_history.bind(-1)).disabled=past.is_empty()
	ui.row(items,"Redo change","History",menu_history.bind(1)).disabled=future.is_empty()
	var source: String=results.get(ui.tabs.tools[ui.tabs.active].result,{}).get("source","")
	if source and source in ui.tabs.opened:
		ui.row(items,"Show source alongside","FileText",show_source.bind(source))

func show_source(source: String):
	ui.close_dialog()
	arrange([source,ui.tabs.active])

func menu_history(direction: int):
	ui.close_dialog()
	travel(direction)

func apply_overrides(draft: Dictionary,base: Dictionary) -> Dictionary:
	var next := base
	for patch in draft.overrides:
		next=Spec.propose(next,patch,results)
		if next.has("error"): return next
	return next

func preview(run,part: Dictionary):
	var tabs=ui.tabs
	var draft: Dictionary=drafts.get(run.id,{})
	if draft and (part.index!=draft.index or draft.id not in tabs.opened): return
	if not draft and (navigation!=run.turn.navigation or tabs.active!=run.turn.active_at_send or ui.current.serial!=run.id or ui.voice or ui.shade or ui.editor.text): return
	var proposal: Dictionary=part.op
	# Render independent geometry immediately, even if the joined query
	# cannot be validated until the rest of the response arrives.
	if proposal.get("result") and not results.has(proposal.result) and proposal.get("nodes") is Array:
		proposal=proposal.duplicate(true)
		proposal.erase("result")
		proposal.erase("controls")
		proposal.nodes=proposal.nodes.filter(func(node):return node is Dictionary and not node.has("each") and not "{{" in JSON.stringify(node))
	var tool:=Spec.propose({},proposal,results)
	if tool.has("error"): return
	if draft:
		tool=apply_overrides(draft,tool)
		if tool.has("error") or tool.nodes.is_empty()!=tabs.tools[draft.id].nodes.is_empty(): return
	var view:=Spec.render(tool,results.get(tool.result,{}))
	if view.has("error") or (not view.nodes and not view.html): return
	if not draft:
		open_draft(run,fresh("tool"),part.index,tool,view)
	else:
		install(draft.id,tool,view,true)
		if draft.id in visible_ids(): ui.layout()

func open_draft(run,id: String,index: int,tool: Dictionary,view: Dictionary):
	var tabs=ui.tabs
	drafts[run.id]={"index":index,"id":id,"previous":tabs.active,"split":split.duplicate(),"overrides":[]}
	tabs.building[id]=true
	tabs.opened.append(id)
	install(id,tool,view,true)
	ui.remember_scroll()
	split=[]
	tabs.select(id)
	ui.show_selected()

func show_review(run,plan,id: String):
	# Only a foreground request can change the visible preview. Never
	# navigate back to a tab the user left during a long generation.
	if run.stopped or navigation!=run.turn.navigation or ui.current.serial!=run.id: return
	var tabs=ui.tabs
	var value: Dictionary=plan.next_tools[id]
	var view: Dictionary=plan.rendered[id]
	if id in plan.created and not drafts.has(run.id) and id not in tabs.opened:
		if tabs.active!=run.turn.active_at_send or ui.voice or ui.shade or ui.editor.text: return
		if plan.created.size()!=1 or plan.composition!=null or plan.arrangement!=null: return
		# Some providers return a single complete response without streaming.
		open_draft(run,id,-1,value,view)
	if tabs.active!=id or not scenes.has(id): return
	var pane=scenes[id]
	if pane.is_visible_in_tree(): pane.preview_review(run.id,value,view)

func restore_review(owner:=0):
	for id in scenes:
		var pane=scenes[id]
		if pane.review_owner and (not owner or pane.review_owner==owner) and ui.tabs.tools.has(id):
			pane.present(ui.tabs.tools[id],rendered[id])

func end_preview(run):
	restore_review(run.id)
	if not drafts.has(run.id): return
	var draft: Dictionary=drafts[run.id]
	var tabs=ui.tabs
	var id: String=draft.id
	drafts.erase(run.id)
	tabs.building.erase(id)
	# A newer local or spoken edit owns this object now. Keep its valid
	# state even when the constructor is stopped or a later part is invalid.
	if draft.overrides or links.any(func(pair):return id in pair):
		ui.layout()
		return
	var visible: bool=id in visible_ids()
	if visible: split=[]
	forget(id)
	ui.discard_reader(id)
	tabs.opened.erase(id)
	tabs.closed.erase(id)
	tabs.tools.erase(id)
	tabs.derived_from.erase(id)
	tabs.tool_revisions.erase(id)
	if tabs.opened.is_empty(): tabs.add()
	if tabs.active==id:
		tabs.select(draft.previous if draft.previous in tabs.opened else tabs.opened.back())
		if draft.split and draft.split.all(func(key):return key in tabs.opened): split=draft.split
	if visible: ui.show_selected()
	else: ui.layout()

# Legacy reports stored the operation, never the result. Recover its data
# locally once the original reader can validate the file and worksheet.
func recover_report(source: String):
	if not is_instance_valid(ui) or not ui.is_inside_tree(): return
	var tabs=ui.tabs
	if not tabs.files.has(source) or tabs.reader_state[source].get("detachedReport"): return
	for id in tabs.derived_from:
		if tabs.derived_from[id]!=[source] or not tabs.reader_state.get(id,{}).get("detachedReport"): continue
		var state: Dictionary=tabs.reader_state[id]
		var old=state.get("analysis")
		if not old is Dictionary or not old.get("spec") is Dictionary or old.get("header")!=null: continue
		if results.values().any(func(row):return row.get("recovered")==id): continue
		if not state.get("digest") or tabs.reader_state[source].get("digest")!=state.digest: continue
		var expected:={"digest":state.digest,"sheet":state.get("gridSheet")}
		var output: Dictionary=await ui.analysis.ask(source,{"kind":"calculate","base":old.spec,"spec":{},"prefix":old.prefix},null,expected)
		if not is_instance_valid(ui) or not ui.is_inside_tree() or output.has("error"): return
		if results.values().any(func(row):return row.get("recovered")==id): return
		var key:=fresh("result")
		results[key]={"source":source,"parent":"","spec":output.spec,"data":output.data,"answer":output.reply,"digest":output.digest,
			"sheet":output.sheet,"prefix":output.prefix,"request":"Saved analysis","author":0,"recovered":id}
		sequence.push_front(key)
		return
