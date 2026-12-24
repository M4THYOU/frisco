extends RefCounted

# Resolve IDs captured at submission. Calculate on private reader workers.
# Validate a whole batch before publishing any changes to tabs or controls.
const Spec = preload("res://tool_spec.gd")
var desk
var ui
var run
var aliases := {}
var computed := {}
var patches := []
var next_tools := {}
var rendered := {}
var documents := {}
var forms := {}
var created := []
var affected := []
var arrangement = null
var composition = null
var page_focus := ""
var links = null
var visit := ""
var close := []
var player := []
var history := 0
var history_at := -1
var local_reply := ""
var navigation := 0
var locate := {}
var error := ""
var control_tick := false
var merge := ""
var base_stamp := 0
var author := 0

func _init(workspace, job=null):
	ui = workspace
	desk = ui.studio
	run = job
	navigation = desk.navigation
	base_stamp = run.turn.tool_stamp if run else desk.stamp
	if run:
		author=run.id
		navigation=run.turn.navigation

func ref(key) -> String:
	if not key is String: return ""
	return aliases.get(key,key)

func known(id: String) -> bool:
	return id in created or (id in ui.tabs.opened and (not run or (run.turn.revisions.has(id) and run.turn.revisions[id][0]==ui.tabs.revision(id)[0])))

func result(id: String) -> Dictionary:
	return computed.get(id,desk.results.get(id,{}))

func tool(id: String) -> Dictionary:
	return next_tools.get(id,ui.tabs.tools.get(id,{}))

func set_alias(op: Dictionary, id: String, latest: String):
	aliases[latest]=id
	if op.has("as"):
		var name=op["as"]
		if name is String: name=name.trim_prefix("$")
		if not name is String or name in ["query","new"] or not Spec.symbol.search(name) or aliases.has(name) or desk.results.has(name) or name in ui.tabs.opened:
			error="Use a unique name for each new object."
			return
		aliases[name]=id
		aliases["$"+name]=id

func relevant(id: String):
	if id and id not in affected: affected.append(id)

func peers(id: String) -> Array:
	var current: Array=desk.links if links==null else links
	for ids in current:
		if id in ids: return ids.filter(func(peer):return known(peer) and tool(peer))
	return [id]

func same_domain(a: Dictionary,b: Dictionary) -> bool:
	return a and b and a.source==b.source and a.digest==b.digest and a.sheet==b.sheet

# Reconcile an older representation with a later filter at link time. Keep
# independent groupings, aggregations and projections independent.
func connect_results(joined: Array) -> String:
	var order: Array=desk.sequence+computed.keys()
	for id in joined:
		if not known(id) or not tool(id) or not tool(id).result: continue
		var old:=result(tool(id).result)
		var latest: String=tool(id).result
		for peer in joined:
			if not known(peer) or not tool(peer): continue
			var candidate:=result(tool(peer).result)
			if not same_domain(candidate,old): continue
			if candidate.spec.groupBy!=old.spec.groupBy or candidate.spec.measure!=old.spec.measure or candidate.spec.column!=old.spec.column: continue
			if old.get("project")!=candidate.get("project") or (old.has("lookup") and not candidate.has("lookup")): continue
			if order.find(tool(peer).result)>order.find(latest): latest=tool(peer).result
		if latest!=tool(id).result:
			var issue:=patch(id,{"result":latest})
			if issue: return issue
	return ""

func targets(op: Dictionary) -> Array:
	var raw=op.get("targets")
	var ids := []
	if raw is Array and raw.size()<=8:
		for name in raw:
			var id := ref(name)
			if not known(id) or id in ids: return []
			ids.append(id)
	return ids

func check_layout(op: Dictionary,ids: Array) -> String:
	if not run or op.get("separate_views")==true: return ""
	if ids.any(func(k):return k is String and ui.tabs.is_page(k)) and ids.any(func(k):return k is String and tool(k).get("nodes")):
		return "For a still in a page use design action model_image with model and key. Only set separate_views=true for an explicit request for two separate views."
	return ""

func stage(ops) -> String:
	if not ops is Array or ops.size()>32: return "Use a smaller group of changes."
	for index in ops.size():
		var op=ops[index]
		if not op is Dictionary or not op.get("op") is String: return "Invalid workspace operation."
		if run and run.stopped: return "Stopped"
		var id := ref(op.get("target",""))
		if op.has("target") and not known(id): return "That tab changed or closed."
		match op.op:
			"compare_totals":
				if ops.size()!=1: return "Compare two saved totals in a separate request."
				var saved:=result(ref(op.get("from","")))
				local_reply=compare_totals(saved,op.get("group"),op.get("against"))
				if not local_reply: return "Choose two different groups from a saved sum with numeric values."
				if known(saved.source): relevant(saved.source)
			"answer":
				# A saved answer is usable even after its reader closes or
				# the file on disk changes. Do not silently query a new file.
				var saved:=result(ref(op.get("from","")))
				if not saved.get("answer"): return "Choose a saved calculation to read."
				var response: String=saved.answer
				if op.has("group"):
					var matches: Array=saved.data.groups.filter(func(group):return group.id==op.group)
					if not matches: return "That item is absent from this result."
					response=matches[0].label+" · "+matches[0].display
				append_reply(response)
				if known(saved.source): relevant(saved.source)
			"query","explain":
				error = await calculate(op,id)
			"create":
				if run and desk.drafts.get(run.id,{}).get("index")==index:
					id=desk.drafts[run.id].id
					if not id in ui.tabs.opened: return "The new tab was closed."
				else: id=desk.fresh("tool")
				set_alias(op,id,"$new")
				created.append(id)
				if not error: error = patch(id,op)
			"change":
				if not tool(id): return "Select an existing tool to change."
				error = await operate(id,op)
			"input":
				if not known(id) or not desk.forms.has(id) or (run and not run.turn.input_records.has(id)):
					return "Open the requested interface to use its controls."
				if not forms.has(id):
					var basis: Dictionary=run.turn.input_records[id] if run else desk.forms[id]
					forms[id]=[basis,basis]
				var next: Dictionary=desk.Fields.update(forms[id][1],op.get("set"))
				if next.has("error"): return next.error
				forms[id][1]=next
			"merge","unmerge":
				if composition!=null or arrangement!=null: return "Make one page layout change at a time."
				var ids:=targets(op) if op.op=="merge" else [id]
				var layout_error:=check_layout(op,ids)
				if layout_error: return layout_error
				if ids.is_empty() or not ids[0]: return "Identify the objects to combine or separate."
				composition=ui.pages.pages.duplicate()
				for page in ui.pages.pages:
					if not page.ids.any(func(k):return k in ids): continue
					composition.erase(page)
					if op.op=="merge":
						for key in page.ids:
							if key not in ids: ids.append(key)
				if op.op=="merge":
					if ids.size()<2 or ids.size()>8: return "Merge two to eight objects."
					var rows: Array=[]
					var used: Array=[]
					var layout=op.get("rows",[ids])
					if not layout is Array: return "Specify rows of object IDs."
					for row in layout:
						if not row is Array or not row: return "Each row needs an object."
						var keys: Array=row.map(func(k):return ref(k))
						for key in keys:
							if key not in ids or key in used: return "Use each page member exactly once."
							used.append(key)
						rows.append(keys)
					if used.size()!=ids.size(): return "Include every page member."
					var title=op.get("title",tool(ids[0]).get("title","") if tool(ids[0]) else ui.tabs.title(ids[0]))
					if not title is String or not title.strip_edges() or title.length()>180: return "Give this page a short title."
					var css=op.get("css","")
					if not css is String or css.length()>6000 or "<" in css or "@" in css or "url(" in css.to_lower(): return "Use local layout CSS only."
					composition.append({"ids":ids,"rows":rows,"title":title,"css":css})
				elif composition==ui.pages.pages: return "This object is already on its own."
				page_focus=ids[0]
				for key in ids: relevant(key)
			"arrange":
				if composition!=null: return "Use merge alone to arrange one page."
				arrangement=targets(op)
				var layout_error:=check_layout(op,arrangement)
				if layout_error: return layout_error
				if arrangement.size() not in [1,2]: return "Choose one or two open tabs."
				for target in arrangement: relevant(target)
			"link","unlink":
				var ids := targets(op)
				if ids.size()<2: return "Choose the tabs to connect."
				if links==null: links=desk.links.duplicate(true)
				var joined := ids.duplicate()
				for pair in links.duplicate():
					if not pair.any(func(key):return key in ids): continue
					links.erase(pair)
					if op.op=="link":
						for key in pair:
							if key not in joined: joined.append(key)
					else:
						var remaining: Array=pair.filter(func(key):return key not in ids)
						if remaining.size()>1: links.append(remaining)
				if op.op=="link":
					if not ids.all(func(key):return not tool(key).is_empty()): return "Connect the generated views of the data."
					links.append(joined)
					error=connect_results(joined)
				for target in ids: relevant(target)
			"focus":
				if not id: return "Choose an open tab."
				visit=id
			"close":
				if not id or id in created or not tool(id): return "Only generated tools can be dismissed this way."
				if id not in close: close.append(id)
			"play","pause":
				if not tool(id): return "Select an existing tool."
				var c=op.get("control","")
				if op.op=="play" and not tool(id).controls.any(func(o):return o.id==c and o.has("min") and o.min<o.max):
					return "Choose a range to animate."
				player.append([id,c if op.op=="play" else ""])
			"undo","redo":
				if ops.size()!=1: return "Undo or redo one change at a time."
				history=-1 if op.op=="undo" else 1
				if op.has("request"):
					if history>0 or not preload("res://canvas_document.gd").valid_index(op.request,1,author-1): return "Choose a previous request."
					history_at=desk.revert_index(int(op.request))
					if history_at<0: return "That change overlaps a newer edit."
				if (desk.past if history<0 else desk.future).is_empty(): return "There is no tool change to undo or redo."
			"locate":
				error=await records(op)
			_:
				return "Unknown operation “"+op.op+"”."
		if error: return error
		relevant(id)
	return validate()

func append_reply(text: String):
	if local_reply: local_reply+="\n\n"
	local_reply+=text

# Compare the numeric rows behind the displayed sums, keeping group labels and
# values inside the same local reply boundary as a saved answer.
static func compare_totals(saved: Dictionary, group, against) -> String:
	if saved.get("spec",{}).get("measure")!="sum" or not group is String: return ""
	var rows: Array=saved.data.groups
	var selected: Dictionary={}
	var peer: Dictionary={}
	for row in rows:
		if not row.get("valid",0) or row.get("value")==null: continue
		if row.id==group:
			selected=row
		elif row.id==against or (against==null and (peer.is_empty() or row.value>peer.value)):
			peer=row
	if selected.is_empty() or peer.is_empty(): return ""
	var a:=int(selected.valid)
	var b:=int(peer.valid)
	var x:=float(selected.value)/a
	var y:=float(peer.value)/b
	var unit:="row"
	# Use an identifier column as a label only for complete numeric groups.
	if a==selected.count and b==peer.count:
		var ids: Array=saved.get("columns",[]).map(func(col):return str(col.name).to_lower().replace("_"," ")).filter(func(key):return key.ends_with(" id"))
		if ids.size()==1 and ids[0].get_slice_count(" ")==2:
			unit=ids[0].get_slice(" ",0)
	var lead: String="%s vs %s" % [selected.label,peer.label]
	if minf(x,y)>0 and a!=b and not is_equal_approx(x,y):
		# Split the interaction evenly between volume and value.
		var volume:=absf((a-b)*(x+y))
		var rate:=absf((x-y)*(a+b))
		if (a>b)==(x>y):
			lead+=" — both factors favor "+str(selected.label if a>b else peer.label)+"."
			if not is_equal_approx(volume,rate):
				lead+=" The larger factor is "+(unit+" count." if volume>rate else "average per "+unit+".")
		else:
			lead+=" — the two factors pull in opposite directions."
	var counts:="%s count was %d vs %d (%+d)." % [unit.capitalize(),a,b,a-b]
	var means:="Average per %s was %.2f vs %.2f (%+.2f)." % [unit,x,y,x-y]
	var total:="Totals were %s vs %s." % [selected.display,peer.display]
	if a!=selected.count or b!=peer.count: total+=" Only rows with numeric values are included."
	return "\n".join([lead,counts,means,total])

func records(op: Dictionary) -> String:
	var r := result(ref(op.get("from","")))
	if not r or not known(r.source): return "Open the original spreadsheet to see the records."
	var block: Dictionary=await ui.analysis.ask(r.source,{"kind":"records","base":r.spec,"prefix":r.prefix,
		"groupId":op.get("group"),"columns":[r.spec.groupBy[0] if r.spec.groupBy else 0],"limit":200},run,r)
	if block.has("error"): return block.error
	if not block.rows: return "No rows match."
	visit=r.source
	locate={"kind":"locate","row":block.rows[0].row,"column":block.columns[0],"rows":block.rows.map(func(row):return row.row)}
	local_reply="Showing "+str(block.rows.size())+" of "+str(block.total)+" matching rows."
	relevant(r.source)
	return ""

func calculate(op: Dictionary, target: String, propagate:=true) -> String:
	if target and not tool(target): return "Choose a generated view to update."
	var previous := ref(op.get("from",tool(target).get("result","")))
	var prior := result(previous)
	if previous and not prior: return "That calculation is unavailable."
	var id := ref(op.get("source",prior.get("source",run.turn.origin if run else "")))
	if not known(id) or not ui.tabs.files.has(id) or (prior and prior.source!=id): return "Choose an open source table."
	var spec=op.get("spec",{})
	if not spec is Dictionary: return "Invalid table calculation."
	var text: String = run.question.body if run else ""
	var blind: bool = run!=null and not run.turn.profiles.has(id)
	var fields := {"kind":"calculate","text":text,"spec":spec,"prefix":prior.get("prefix",""),"blind":blind and not control_tick}
	if prior: fields.base=prior.spec
	if op.op=="explain":
		var before:=result(prior.get("parent",""))
		while before and before.spec.groupBy==prior.spec.groupBy and before.spec.measure==prior.spec.measure and before.spec.column==prior.spec.column and before.data.groups.map(func(g):return g.id)==prior.data.groups.map(func(g):return g.id):
			before=result(before.get("parent",""))
		if not before or not op.get("group") is String: return "Choose a ranked item with a previous result."
		fields.explain=op.group
		fields.prior={"spec":before.spec,"groups":before.data.groups}
	var projection=op.get("project",prior.get("project"))
	if projection!=null:
		if blind and not prior.has("project") and run: return "Identify the table columns before projecting individual rows."
		fields.project=projection
		fields.take=op.get("take",prior.get("take",200))
		if op.has("group"): fields.groupId=op.group
	var expected: Dictionary = prior if prior else (run.turn.profiles.get(id,{}) if run else {})
	var output: Dictionary=await ui.analysis.ask(id,fields,run,expected)
	if output.has("error"): return output.error
	if not output.has("data"): return "The sheet did not return a result."
	if propagate: append_reply(output.reply)
	relevant(id)
	if op.op=="explain": return ""
	var key: String=desk.fresh("result")
	var row := {"source":id,"parent":previous,"spec":output.spec,"data":output.data,"answer":output.reply,"digest":output.digest,"sheet":output.sheet,
		"prefix":output.prefix,"request":text.left(250),"author":author,"columns":expected.get("columns",[])}
	if fields.has("project"):
		row.project=fields.project
		row.take=fields.take
	var lookup=op.get("lookup",prior.get("lookup"))
	if lookup==null and target and propagate:
		for peer in peers(target):
			var other:=result(tool(peer).result)
			if same_domain(row,other) and other.has("lookup") and row.spec.groupBy==other.spec.groupBy:
				lookup=other.lookup
				break
	if lookup!=null:
		if not lookup is Dictionary: return "Specify a table of coordinates."
		var issue := await geocode(row,lookup,prior)
		if issue: return issue
	computed[key]=row
	set_alias(op,key,"$query")
	if error: return error
	if target:
		for peer in (peers(target) if propagate else [target]):
			if not tool(peer): continue
			var other := result(tool(peer).result)
			if peer!=target:
				if not same_domain(row,other): continue
				if other.spec.groupBy!=prior.get("spec",{}).get("groupBy") or other.spec.measure!=prior.spec.measure or other.spec.column!=prior.spec.column or other.get("project")!=prior.get("project"):
					var shared: Dictionary={}
					for field in ["filters","minimum","threshold","clearMinimum","variation","exclude","timeline","through","clearThrough"]:
						if spec.has(field): shared[field]=spec[field]
					if shared:
						var update_error:=await calculate({"op":"query","spec":shared},peer,false)
						if update_error: return update_error
					continue
			var issue := patch(peer,{"result":key})
			if issue: return issue
	return ""

func geocode(row: Dictionary, lookup: Dictionary, prior: Dictionary) -> String:
	# Join IDs to coordinates that actually exist in a selected sheet. There
	# is no network geocoder and a code such as AP_0001 is never a position.
	var id:=ref(lookup.get("source",""))
	if not known(id) or not ui.tabs.files.has(id): return "Open the table of coordinates first."
	if run and not run.turn.profiles.has(id) and prior.get("lookup")!=lookup: return "Open the coordinate table to identify its fields."
	if not lookup.has_all(["key","lat","lon"]): return "Identify the key, latitude and longitude columns."
	var positions := {}
	var offset := 0
	var expected: Dictionary = prior.get("lookup_basis",{}) if prior.get("lookup",{}).get("source")==id else (run.turn.profiles.get(id,{}) if run else {})
	while offset<10000:
		var block: Dictionary=await ui.analysis.ask(id,{"kind":"records","columns":[lookup.key,lookup.lat,lookup.lon],"limit":200,"offset":offset},run,expected)
		if block.has("error"): return block.error
		expected={"digest":block.digest,"sheet":block.sheet}
		if block.total>10000: return "Use a coordinate table with at most 10,000 locations."
		for record in block.rows:
			var cells: Array=record.values
			if not cells[0] or not cells[1].is_valid_float() or not cells[2].is_valid_float(): continue
			var lat:=float(cells[1])
			var lon:=float(cells[2])
			if not Spec.finite(lat,90) or not Spec.finite(lon,180): return "Check the latitude and longitude values."
			if positions.has(cells[0]) and positions[cells[0]]!=[lat,lon]: return "Two locations have the same ID."
			positions[cells[0]]=[lat,lon]
		offset+=200
		if offset>=block.total: break
	for group in row.data.groups:
		for i in group.keys.size():
			var key=group.keys[i]
			# Validation failures can be sent to the planner for correction.
			# Keep the local join key out of that message.
			if not positions.has(key): return "The coordinate table is missing a location. Supply coordinates for each ID."
			group["lat"+str(i+1)]=positions[key][0]
			group["lon"+str(i+1)]=positions[key][1]
	row.lookup=lookup
	row.lookup_basis=expected
	relevant(id)
	return ""

func operate(id: String,op: Dictionary) -> String:
	var updates := {}
	var settings=op.get("set",{})
	if not settings is Dictionary: return "Specify the values to change."
	for c in tool(id).controls:
		if not c.get("bind") or not settings.has(c.id): continue
		var value=settings[c.id]
		if c.bind is Dictionary:
			if not Spec.scalar(value): return "Provide a short filter value."
			var filters: Array=updates.get("filters",result(tool(id).result).spec.filters).duplicate(true)
			filters=filters.filter(func(f):return f.column!=c.bind.column or f.op!=c.bind.op)
			if str(value)!="": filters.append({"column":c.bind.column,"op":c.bind.op,"value":str(value)})
			updates.filters=filters
			continue
		if c.bind=="through":
			if value is String and value in c.ticks: value=c.ticks.find(value)
			if not preload("res://canvas_document.gd").valid_index(value,0,c.ticks.size()-1): return "Choose a date on this timeline."
			value=c.ticks[int(value)]
		updates[c.bind]=value
	if updates:
		var issue := await calculate({"spec":updates,"op":"query"},id)
		if issue: return issue
	# Shared selections and identically named variables work the same
	# whether changed by a hand, a keyboard, playback or the planner.
	for peer in peers(id):
		if peer==id: continue
		var shared:={}
		if op.has("select"): shared.select=op.select
		var values:={}
		for key in settings:
			if tool(peer).state.has(key) and not tool(peer).controls.any(func(c):return c.id==key and c.get("bind")):
				values[key]=settings[key]
		if values: shared.set=values
		if shared:
			var issue:=patch(peer,shared)
			if issue: return issue
	return patch(id,op)

func patch(id: String, raw: Dictionary) -> String:
	var op:=raw.duplicate(true)
	if op.get("camera") is Dictionary and op.camera.get("spin")==0 and not op.camera.has("yaw") and desk.rotations.has(id) and tool(id):
		op.camera.yaw=fmod(tool(id).camera.yaw+desk.rotations[id],360.0)
	if op.has("result"):
		if not op.result is String: return "Invalid result reference."
		op.result=ref(op.result)
	var candidate := Spec.propose({} if op.get("op")=="create" else tool(id),op,desk.results.merged(computed))
	if candidate.has("error"): return candidate.error
	next_tools[id]=candidate
	patches.append([id,op])
	relevant(id)
	return ""

func validate() -> String:
	if run and (run.stopped or not run.turn.origin_available(ui)): return "The original tab changed."
	if history and run and desk.history_revision!=run.turn.history_revision: return "An intervening edit changed the undo history."
	if ((composition!=null or links!=null or arrangement!=null) and desk.writes.get("layout",0)>base_stamp): return "The arrangement changed while I worked."
	for id in affected:
		if not known(id): return "A tab closed while I worked."
	for id in forms:
		if not desk.Fields.same_values(desk.forms.get(id,{}),forms[id][0]) or desk.writes.get(id+"|form",0)>base_stamp:
			return "You changed the form while I worked. I kept the new value."
	for id in close:
		if composition!=null or id in next_tools or id==visit or (arrangement and id in arrangement): return "Keep a tab open until you finish that change."
	# Replay only the affected properties over the latest revision. A change
	# to a camera can safely finish alongside a change to another component.
	next_tools.clear()
	for pair in patches:
		var id: String=pair[0]
		var op: Dictionary=pair[1]
		var creating: bool=op.get("op")=="create"
		for field in ([] if creating else desk.fields(op)):
			if desk.writes.get(id+"|"+field,0)>base_stamp: return "A newer edit changed the same property. I kept it."
		var candidate := Spec.propose({} if creating else tool(id),op,desk.results.merged(computed))
		if creating and run and desk.drafts.get(run.id,{}).get("id")==id and not candidate.has("error"):
			candidate=desk.apply_overrides(desk.drafts[run.id],candidate)
		if candidate.has("error"): return candidate.error
		next_tools[id]=candidate
	for id in next_tools:
		var value: Dictionary=next_tools[id]
		var view := Spec.render(value,result(value.result))
		if view.has("error"): return view.error
		rendered[id]=view
	return ""
