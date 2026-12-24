extends RefCounted

const Plot = preload("res://views/ride_plot.gd")
const METRICS = {
	"Average heart rate":"Avg heart rate","Measured average power":"Avg power",
	"Maximum heart rate":"Max heart rate","Strava weighted average power":"Weighted power",
	"Measured maximum power":"Max power","Distance":"Distance","Moving time":"Moving time",
	"Elapsed time":"Elapsed time","Elevation gain":"Elevation gain","Relative Effort":"Relative effort"
}

static var separator := RegEx.create_from_string(r"^:?-+:?$")

static func cells(line: String) -> Array:
	line=line.strip_edges()
	if "|" not in line: return []
	# Split before interpreting inline Markdown, preserving escaped pipes.
	var fields := []
	var value := ""
	var escaped := false
	for ch in line.trim_prefix("|"):
		if escaped:
			value+=ch if ch=="|" else "\\"+ch
			escaped=false
		elif ch=="\\":
			escaped=true
		elif ch=="|":
			fields.append(value.strip_edges())
			value=""
		else:
			value+=ch
	if escaped: value+="\\"
	if value or not line.ends_with("|"): fields.append(value.strip_edges())
	return fields

# Return text and table blocks in reading order. Leave unrelated prose alone.
static func blocks(text: String) -> Array:
	if "|" not in text: return []
	var lines := text.split("\n")
	var result := []
	var start := 0
	var i := 0
	var fenced := false
	while i+1<lines.size():
		if lines[i].strip_edges().begins_with("```"): fenced=not fenced
		if fenced or "|" not in lines[i] or "-" not in lines[i+1]:
			i+=1
			continue
		var header := cells(lines[i])
		var rule := cells(lines[i+1])
		if not header or rule.size()!=header.size() or not rule.all(func(c): return separator.search(c)!=null):
			i+=1
			continue
		var before := "\n".join(lines.slice(start,i)).strip_edges()
		if before: result.append(before)
		var rows := [header]
		i+=2
		while i<lines.size():
			var row := cells(lines[i])
			if row.size()!=header.size(): break
			rows.append(row)
			i+=1
		result.append(rows)
		start=i
	if not result: return []
	var tail := "\n".join(lines.slice(start)).strip_edges()
	if tail: result.append(tail)
	return result

static func draw_table(canvas, col, rows: Array, key: String, links: Dictionary):
	var ui=canvas.ui
	for i in rows.size():
		if i: ui.panel(col,ui.LINE).custom_minimum_size.y=1
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation",12)
		col.add_child(row)
		for j in rows[i].size():
			var field=canvas.report_text(row,rows[i][j],key+"body",links,14,600 if not i or not j else 420)
			field.set_meta("table_cell", [i,j])
			field.set_meta("cell_context", "%s · %s · %s" % [rows[i][0], rows[0][j], rows[i][j]])
			if i==0 and j and rows[i].size()==3: field.add_theme_color_override("default_color",ui.appearance.color(&"chat_active" if j==1 else &"accent"))

# Only use versioned project sources that the agent already read.
static func sources(links: Dictionary, folders) -> Array:
	var found := {}
	for key in links:
		var s: Dictionary=links[key]
		if s.path not in folders or not s.name.ends_with("-telemetry.md"): continue
		var id: String=s.path.path_join(s.name)
		if found.has(id): continue
		var item := s.duplicate()
		item.key=key
		var name: String=s.name.get_file().trim_suffix("-telemetry.md")+".md"
		for record in links.values():
			if record.path==s.path and record.identity==s.identity and record.name.get_file()==name:
				item.record=record
				break
		found[id]=item
	var pair := found.values()
	pair.sort_custom(func(a,b):return a.name<b.name)
	return pair if pair.size()==2 else []

static func populate(canvas, col, pair: Array, links: Dictionary):
	var tree: SceneTree=canvas.get_tree()
	var job := {}
	var task := WorkerThreadPool.add_task(func(): job.data=Plot.load_pair(pair))
	# A tab can disappear while reading. Join only on application shutdown.
	var owner=canvas.ui
	var join := func(): WorkerThreadPool.wait_for_task_completion(task)
	owner.tree_exiting.connect(join,CONNECT_ONE_SHOT)
	while is_instance_valid(owner) and owner.is_inside_tree() and not WorkerThreadPool.is_task_completed(task):
		await tree.process_frame
	if not is_instance_valid(owner) or not owner.is_inside_tree(): return
	owner.tree_exiting.disconnect(join)
	join.call()
	if not is_instance_valid(col) or not col.is_inside_tree(): return
	var ui=canvas.ui
	if not job.data or sources(links,ui.project.folders)!=pair:
		col.get_child(0).text="Ride samples unavailable. Check the linked source files."
		return
	var rides: Array=job.data
	ui.clear_children(col)
	var key := "section:1:"
	canvas.report_text(col,"Heart rate and power",key+"heading",links,24,620)
	canvas.report_text(col,"One-minute averages by elapsed time. Gaps indicate minutes without samples.",key+"body",links,14)
	var plot := Plot.new()
	plot.setup(ui,rides)
	col.add_child(plot)
	var header := ["Metric",rides[0].label+" "+rides[0].key,rides[1].label+" "+rides[1].key]
	var rows := [header]
	for metric in METRICS:
		if rides[0].stats.has(metric) or rides[1].stats.has(metric):
			rows.append([METRICS[metric],rides[0].stats.get(metric,"—"),rides[1].stats.get(metric,"—")])
	var tables := GridContainer.new()
	tables.add_theme_constant_override("h_separation",40)
	tables.add_theme_constant_override("v_separation",24)
	col.add_child(tables)
	var summary=ui.column(tables,9)
	canvas.report_text(summary,"Ride summary",key+"body",links,19,580)
	draw_table(canvas,summary,rows,key,links)
	for kind in ["Heart rate","Power"]:
		var zones := [["Zone",header[1],header[2]]]
		for n in range(1,8):
			var row := ["Z"+str(n)]
			for ride in rides:
				var zone: Array=ride.zones.get(kind+row[0],[])
				row.append("%s  ·  %s\n%s"%[zone[1],zone[2],zone[0]+(" bpm" if kind=="Heart rate" else "")] if zone else "—")
			if row[1]!="—" or row[2]!="—": zones.append(row)
		if zones.size()==1: continue
		var group=ui.column(tables,9)
		canvas.report_text(group,kind+" zones",key+"body",links,19,580)
		draw_table(canvas,group,zones,key,links)
		if kind=="Power":
			canvas.report_text(group,"Source thresholds and time bases may differ. Compare watts on the plots above.",key+"body",links,14)
	var reflow := func():
		var count := tables.get_child_count()
		tables.columns=count if tables.size.x>=count*560 else 1
	tables.resized.connect(reflow)
	reflow.call()
