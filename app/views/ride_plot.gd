extends Control

# Paired plots share the clock, scales and cursor. Empty minutes stay empty.
var ui
var rides: Array
var minutes := 0
var cursor := -1
var floor_hr := 90
var limits := [200,300]

static func samples(text: String) -> Dictionary:
	var header := text.rfind("| Elapsed s |")
	if header<0: return {}
	var lines := text.substr(header).split("\n")
	var fields := lines[0].split("|")
	var hr := fields.find(" HR bpm ")
	var watts := fields.find(" Power W ")
	if hr<0 or watts<0: return {}
	var bins := {}
	var previous := -1
	for i in range(2,lines.size()):
		if not lines[i].begins_with("|"): break
		var row := lines[i].split("|")
		if row.size()!=fields.size(): return {}
		var stamp := row[1].strip_edges()
		if not stamp.is_valid_int(): return {}
		var seconds := int(stamp)
		if seconds<0 or seconds<previous or seconds>=86400: return {}
		previous=seconds
		var minute := floori(seconds/60.0)
		var bucket: Array=bins.get_or_add(minute,[0,0,0,0])
		for channel in 2:
			var raw := row[hr if channel==0 else watts].strip_edges()
			if not raw.is_valid_float(): continue
			var value := raw.to_float()
			if not is_finite(value) or value<0 or value>10000: continue
			bucket[channel]+=value
			bucket[channel+2]+=1
	for b in bins.values():
		for c in 2: b[c]=roundi(b[c]/float(b[c+2])) if b[c+2] else -1
	return bins

static func load_pair(sources: Array) -> Array:
	var result := []
	for s in sources:
		var folder := FriscoFolder.new()
		if folder.attach(s.path)!=s.identity: return []
		var file := folder.read_text(s.name,4194304)
		if not file or file.version!=s.version: return []
		var bins := samples(file.text)
		if not bins: return []
		var ride := {"bins":bins,"label":s.name.get_file().left(10),"key":s.key,"stats":{},"zones":{}}
		if s.has("record"):
			var record := folder.read_text(s.record.name,4194304)
			if record and record.version==s.record.version:
				for line in record.text.split("\n"):
					if not line.begins_with("| "): continue
					var cells: PackedStringArray = line.split("|")
					if cells.size()==4: ride.stats.get_or_add(cells[1].strip_edges(),cells[2].strip_edges())
					if cells.size()==7 and cells[1].strip_edges() in ["Z1","Z2","Z3","Z4","Z5","Z6","Z7"] and "%" in cells[5]:
						var kind := "Power" if " W" in cells[3] else "Heart rate"
						ride.zones[kind+cells[1].strip_edges()]=[cells[3].strip_edges(),cells[4].strip_edges(),cells[5].strip_edges()]
		result.append(ride)
	return result

func setup(workspace, pair: Array):
	ui=workspace
	rides=pair
	for ride in pair:
		for m in ride.bins:
			minutes=maxi(minutes,m+1)
			if ride.bins[m][0]>=0: floor_hr=mini(floor_hr,10*floori(ride.bins[m][0]/10.0))
			for c in 2: limits[c]=maxi(limits[c],50*ceili(ride.bins[m][c]/50.0))
	minutes=60*ceili(minutes/60.0)
	mouse_filter=MOUSE_FILTER_PASS
	mouse_exited.connect(select.bind(-1))
	ui.appearance.mode_changed.connect(queue_redraw)
	fit_height()
	ui.resized.connect(fit_height)
	accessibility_name="Heart rate and power by elapsed minute, "+pair[0].label+" and "+pair[1].label

func fit_height():
	custom_minimum_size.y=clampf(ui.size.y-205,210,maxf(210,ui.size.y*0.51))
	queue_redraw()

func select(m: int):
	if cursor!=m:
		cursor=m
		queue_redraw()

func _gui_input(event):
	if event is InputEventMouseMotion:
		var ratio := (fmod(event.position.x,size.x/2)-35)/(size.x/2-54)
		select(floori(ratio*minutes) if ratio>=0 and ratio<1 else -1)

func readout(side: int, channel: int) -> String:
	var value: int=rides[side].bins.get(cursor,[-1,-1])[channel]
	if value<0: return "—"
	return str(value)+(" bpm" if channel==0 else " W")

func label_at(x: float,y: float,value: String,color: Color,px:=12):
	draw_string(ui.face(px,510),Vector2(x,y),value,HORIZONTAL_ALIGNMENT_LEFT,-1,px,color)

func _draw():
	if size.x<220: return
	var muted: Color=ui.appearance.color(ui.DIM)
	var ink: Color=ui.appearance.color(ui.INK)
	var grid: Color=ui.appearance.color(ui.LINE)
	var w := size.x/2-54
	for side in 2:
		var x := side*size.x/2+35
		label_at(x-32,16,rides[side].label,ink,16)
		if cursor>=0: label_at(x+w-42,16,"%d:%02d"%[floori(cursor/60.0),cursor%60],muted,13)
		for c in 2:
			var low := 0 if c else floor_hr
			var height := (size.y-134)/2
			var top := 60+c*(height+44)
			var color: Color=ui.appearance.color(&"accent" if c==0 else &"chat_active")
			label_at(x-32,top-14,"Heart rate" if c==0 else "Power",color,14)
			label_at(x+w-64,top-14,readout(side,c) if cursor>=0 else ("bpm" if c==0 else "watts"),ink,14)
			for t in 3:
				var y := top+t*height/2
				draw_line(Vector2(x,y),Vector2(x+w,y),grid,1)
				label_at(x-32,y+4,str(roundi(low+(limits[c]-low)*(1-t*0.5))),muted,11)
			var last := Vector2.ZERO
			for m in minutes:
				var v: int=rides[side].bins.get(m,[-1,-1])[c]
				if v<0:
					last=Vector2.ZERO
					continue
				var pt := Vector2(x+w*(m+0.5)/minutes,top+height-height*(v-low)/(limits[c]-low))
				if last!=Vector2.ZERO: draw_line(last,pt,color,1.5,true)
				else: draw_circle(pt,1.2,color)
				if m==cursor: draw_circle(pt,4,color)
				last=pt
			if cursor>=0:
				var pos := x+w*(cursor+0.5)/minutes
				draw_line(Vector2(pos,top),Vector2(pos,top+height),muted,1)
		var stride := maxi(1,ceili((minutes/60.0)*38/w))
		for hour in range(0,roundi(minutes/60.0)+1,stride):
			label_at(x+w*hour*60/minutes-6,size.y-10,str(hour)+"h",muted,11)
