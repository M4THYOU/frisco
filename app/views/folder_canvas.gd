extends Control

const ROW := 38
const BUFFER := 3
var ui
var state: Dictionary
var generation := 0
var cache := {}
var pending := {}
var rows := []
var scroll: ScrollContainer
var list := Control.new()
var heading := Control.new()
var restore := -1
var title: Label
var location: Label
var rule: Panel
var menu: Button
var count: Label
var up: Button
var branch := ""
var positions := {}
var first_visible := -1
var checking := false

func mount(workspace, id: String):
	ui = workspace
	state = ui.tabs.folders[id]
	accessibility_name = ui.tabs.title(id)
	add_child(heading)
	title = ui.label_at(heading,accessibility_name,26,ui.INK,620)
	location = ui.label_at(heading,"",14,ui.DIM)
	up = ui.icon_button(heading,"ArrowUp","Jump to parent folder",jump_to_parent)
	up.hide()
	count = ui.label_at(heading,"",13,ui.DIM)
	count.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	menu = ui.icon_button(heading,"Ellipsis","Folder options",ui.tab_menu.bind(id))
	rule = ui.panel(heading,ui.LINE)
	scroll = ui.scrollbox(self)
	scroll.follow_focus = true
	scroll.add_child(list)
	list.draw.connect(draw_guides)
	ui.appearance.mode_changed.connect(list.queue_redraw)
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.get_v_scroll_bar().value_changed.connect(scrolled)
	resized.connect(arrange)
	arrange()
	restore = state.offset
	rebuild()
	var timer := Timer.new()
	timer.wait_time = 0.5
	timer.timeout.connect(check_folders)
	add_child(timer)
	timer.start()

func arrange():
	var w := clampf(size.x-64,140,860)
	var left := roundf((size.x-w)/2)
	var top := roundf(clampf(size.y*0.07,22,82))
	ui.place(heading,left,top,w,80)
	ui.place(title,10,0,w-102,34)
	ui.place(location,11,39,w-144,22)
	ui.place(up,w-76,3,30,30)
	ui.place(menu,w-40,3,30,30)
	ui.place(count,w-123,39,110,22)
	ui.place(rule,10,76,w-20,1)
	ui.place(scroll,left,top+86,w,maxf(1,size.y-top-100))
	draw_rows()

func check_folders():
	if checking or not is_visible_in_tree() or pending: return
	var stamps := {}
	for path in cache:
		if path==state.path or (positions.has(path) and state.expanded.has(path)):
			stamps[path]=cache[path].get("stamp","")
	checking = true
	ui.project_menu.watch(self,stamps)

func changed_folders(changes: Dictionary):
	checking = false
	for path in changes:
		if pending.has(path) or not cache.has(path): continue
		var depth := 0
		if path!=state.path:
			if not positions.has(path) or not state.expanded.has(path): continue
			depth = rows[positions[path]][1]+1
		pending[path] = true
		ui.project_menu.scan(self,path,generation,depth)

func loaded(path: String, result: Dictionary):
	pending.erase(path)
	var anchor := scroll.scroll_vertical / ROW
	var previous: String = rows[anchor][2] if cache.has(path) and anchor>0 and anchor<rows.size() else ""
	cache[path] = result
	rebuild()
	if previous and restore<0:
		var index := rows.find_custom(func(r): return r[2]==previous)
		if index>=0: scroll.scroll_vertical += (index-anchor)*ROW

func append_branch(path: String, depth: int):
	if not cache.has(path):
		rows.append(["Reading folder…",depth,"",""])
		if not pending.has(path):
			pending[path] = true
			ui.project_menu.scan(self,path,generation,depth)
		return
	var data: Dictionary = cache[path]
	if data.is_empty():
		rows.append(["Folder unavailable. Waiting for it to reconnect.",depth,"",""])
		return
	if data.website:
		rows.append(["Open as trusted website",depth,path,"Globe"])
	if not data.website and data.total==0:
		rows.append(["No supported files in this folder.",depth,"",""])
	for entry in data.directories:
		var child: String = entry[2]
		positions[child] = rows.size()
		rows.append(entry)
		if state.expanded.has(child): append_branch(child,depth+1)
	rows.append_array(data.files)

func rebuild():
	rows.clear()
	positions.clear()
	append_branch(state.path,0)
	branch = ""
	first_visible = -1
	list.custom_minimum_size.y = ROW*rows.size()+12
	draw_rows()
	if restore>=0 and pending.is_empty(): restore_position.call_deferred(generation)

func restore_position(version: int):
	if version!=generation or restore<0: return
	await get_tree().process_frame
	if version!=generation or restore<0: return
	scroll.scroll_vertical = restore
	restore = -1
	state.offset = scroll.scroll_vertical
	draw_rows()

func scrolled(value: float):
	if restore<0: state.offset = int(value)
	draw_rows()

func activate(path: String, kind: String):
	if kind=="Folder":
		if state.expanded.has(path): state.expanded.erase(path)
		else:
			cache.erase(path)
			state.expanded[path] = true
		rebuild()
	elif kind=="Globe": ui.design.open(path)
	else: ui.open_canvases(PackedStringArray([path]))

func jump_to_parent():
	scroll.scroll_vertical = positions.get(branch,0)*ROW

func update_branch(index: int):
	if rows.is_empty(): return
	var entry: Array = rows[mini(index,rows.size()-1)]
	var path: String = entry[2]
	if entry[3]!="Globe": path = path.get_base_dir()
	if not path: path = state.path
	if branch==path: return
	branch = path
	var home := OS.get_environment("HOME")+"/"
	location.text = "~/"+path.trim_prefix(home) if path.begins_with(home) else path
	location.tooltip_text = path
	up.visible = positions.has(path)
	var data: Dictionary = cache.get(path,{})
	var total: int = data.get("total",0)
	count.text = ("%d item" if total==1 else "%d items")%total if data else ""

func draw_guides():
	var line: Color = ui.appearance.color(ui.LINE)
	for button in list.get_children():
		var index: int = button.get_meta("index")
		if index>=rows.size(): continue
		for level in rows[index][1]:
			var start := Vector2(19+24*level,index*ROW)
			list.draw_line(start,start+Vector2(0,ROW),line,1)

# Reuse real buttons so their hover, keyboard and gaze targets agree.
# Rotate only rows entering the viewport during normal scrolling.
func draw_rows():
	var top := floori(scroll.scroll_vertical/float(ROW))
	update_branch(top)
	var first := maxi(0,top-BUFFER)
	var end := mini(rows.size(),ceili((scroll.scroll_vertical+scroll.size.y)/ROW)+BUFFER)
	var needed := maxi(0,end-first)
	if first_visible==first and list.get_child_count()==needed: return
	var delta := first-first_visible
	if first_visible>=0 and absi(delta)<list.get_child_count():
		for i in absi(delta):
			if delta>0: list.move_child(list.get_child(0),-1)
			else: list.move_child(list.get_child(-1),0)
	var force := first_visible<0
	first_visible = first
	while list.get_child_count()>needed:
		var old := list.get_child(-1)
		list.remove_child(old)
		old.queue_free()
	while list.get_child_count()<needed: make_row()
	for slot in needed:
		var button: Button = list.get_child(slot)
		var index := first+slot
		if not force and button.get_meta("index")==index: continue
		if button.has_focus() and button.get_meta("index")!=index: button.release_focus()
		update_row(button,index)
	list.queue_redraw()

func make_row():
	var target := {}
	var button: Button = ui.action(list,"",func(): activate(target.path,target.kind))
	button.set_meta("target",target)
	button.set_meta("index",-1)
	button.anchor_right = 1
	var arrow: TextureRect = ui.image_at(button,"ChevronDown",0,12,14,ui.DIM)
	arrow.pivot_offset = Vector2(7,7)
	ui.image_at(button,"Folder",0,10,18,&"accent")
	ui.image_at(button,"FileText",0,10,18,ui.DIM)
	var label: Label = ui.label_at(button,"",15)
	label.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	label.offset_right = -12

func update_row(button: Button, index: int):
	var entry: Array = rows[index]
	var indent: int = 12+entry[1]*24
	var path: String = entry[2]
	var kind: String = entry[3]
	var folder := kind=="Folder"
	var target: Dictionary = button.get_meta("target")
	target.path = path
	target.kind = kind
	button.set_meta("index",index)
	button.offset_top = index*ROW
	button.offset_bottom = (index+1)*ROW
	button.accessibility_name = entry[0]
	button.tooltip_text = path
	button.disabled = kind.is_empty()
	var arrow: TextureRect = button.get_child(0)
	arrow.visible = folder
	arrow.position.x = indent
	arrow.rotation_degrees = 0 if state.expanded.has(path) else -90
	var directory: TextureRect = button.get_child(1)
	directory.visible = folder
	directory.position.x = indent+22
	var file: TextureRect = button.get_child(2)
	file.visible = not folder and not button.disabled
	file.position.x = indent+22
	if file.visible: file.texture = ui.textures[kind]
	var label: Label = button.get_child(3)
	label.text = entry[0]
	label.offset_left = indent+(22 if button.disabled else 52)
	label.theme_type_variation = &"MutedLabel" if button.disabled else &""
	label.add_theme_font_override("font",ui.face(15,510 if folder else 400))
