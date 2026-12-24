extends ScrollContainer

var ui
var document := preload("res://canvas_document.gd").new()
var epoch := 0
var references := preload("res://gaze_references.gd").new()
var gutter := Control.new()
var trailing := Control.new()
var over_bar := false
var fade_at := 0
var stack: VBoxContainer
var lead: Control
var body: VBoxContainer
var undo: Button
var redo: Button
var status: Label
var welcome: Control
var folders: VBoxContainer

func mount(workspace):
	ui = workspace
	accessibility_name = "Canvas"
	horizontal_scroll_mode = SCROLL_MODE_SHOW_NEVER
	# Reserve a fixed edge strip so showing the thumb never reflows the page.
	vertical_scroll_mode = SCROLL_MODE_RESERVE
	var bar := get_v_scroll_bar()
	ui.style_scrollbar(bar)
	bar.modulate.a=0
	bar.value_changed.connect(reveal_bar.unbind(1))
	bar.mouse_entered.connect(func():
		over_bar=true
		reveal_bar())
	bar.mouse_exited.connect(func():
		over_bar=false
		reveal_bar())
	set_process(false)
	add_theme_stylebox_override("panel",StyleBoxEmpty.new())
	status = ui.label_at(ui.main,"",12,ui.DIM)
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	var page := HBoxContainer.new()
	page.add_theme_constant_override("separation",0)
	page.size_flags_horizontal=SIZE_EXPAND_FILL
	add_child(page)
	page.add_child(gutter)
	stack = ui.column(page)
	page.add_child(trailing)
	lead = spacer(stack,0)
	body = ui.column(stack,38)
	# A short tail lets the last section scroll clear of collapsed chat.
	spacer(stack,100)
	document.start(preload("res://opening_conversation.gd").CANVAS.duplicate(true))
	render()

func reveal_bar():
	var bar := get_v_scroll_bar()
	if bar.max_value<=bar.page: return
	bar.modulate.a=1.0 if over_bar else 0.72
	fade_at=Time.get_ticks_msec()+650
	set_process(not over_bar)

func _process(_delta):
	var remaining := fade_at-Time.get_ticks_msec()
	if remaining>0: return
	var alpha := 0.0 if ui.appearance.reduced() else clampf(1.0+remaining/220.0,0,1)
	get_v_scroll_bar().modulate.a=alpha*0.72
	if alpha==0: set_process(false)

func spacer(parent: Control, height: int):
	var blank := Control.new()
	blank.custom_minimum_size.y = height
	parent.add_child(blank)
	return blank

func arrange(width: float, height: float, origin:=0.0):
	var wide := uses_full_width()
	if welcome:
		var folder_space:=minf(140,folders.get_combined_minimum_size().y+38) if folders else 0.0
		welcome.custom_minimum_size.y=maxf(200,height-198-folder_space)
		lead.custom_minimum_size.y=0
		gutter.custom_minimum_size.x=0
		trailing.custom_minimum_size.x=0
		ui.place(status,24,52,width-48,40)
		ui.place(self,origin,92,width,height-92)
		return
	# Keep the article and its tables on the same grid. Only plots and an
	# explicit full-width choice need the whole display.
	var measure := 724
	if ui.tabs.widths.get(ui.tabs.documents.find_key(document),"auto")=="auto":
		measure+=clampi(table_columns-2,0,4)*100
	var w := width-2*clampf(width*0.025,24,64) if wide else minf(measure,width-48)
	for col in prose_columns:
		col.custom_minimum_size.x=minf(724,w) if visual and wide else 0
		col.size_flags_horizontal=SIZE_SHRINK_CENTER if visual and wide else SIZE_EXPAND_FILL
	# Keep the reading column stationary when chat opens beside it.
	var left := origin+roundf(maxf((width-w)/2, minf(564, width-w-48)))
	ui.place(status,left,52,w,40)
	ui.place(self,origin,92,width,height-92)
	gutter.custom_minimum_size.x=left-origin
	trailing.custom_minimum_size.x=maxf(0,width-gutter.custom_minimum_size.x-w-get_v_scroll_bar().get_combined_minimum_size().x)
	lead.custom_minimum_size.y = roundf(clampf((height-550)*0.13,0,64))

func text(parent: Node, value: String, px: int, weight: int) -> RichTextLabel:
	var field := RichTextLabel.new()
	field.selection_enabled = true
	field.fit_content = true
	field.scroll_active = false
	field.add_theme_font_override("normal_font",ui.face(px,weight))
	field.add_theme_font_size_override("normal_font_size",px)
	field.add_theme_constant_override("line_separation",5)
	field.text = value
	parent.add_child(field)
	return field

func add_actions(menu: VBoxContainer):
	preload("res://project_report.gd").actions(ui,menu,ui.tabs.active)
	if document.doc.sections:
		ui.row(menu,"Use reading width" if uses_full_width() else "Use full width","FileText",toggle_width)
	undo = ui.row(menu,"Undo edit","History",restore.bind(-1))
	redo = ui.row(menu,"Redo edit","History",restore.bind(1))
	redo.get_child(0).flip_h = true
	ui.row(menu,"Copy as Markdown","Copy",copy)
	ui.row(menu,"Export as Markdown","Share",export_document)
	refresh()

func report_text(parent: Node, value: String, key: String, links: Dictionary, px := 16, weight := 400):
	var field := text(parent,"",px,weight)
	field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	field.set_meta("gaze_key",key)
	field.set_meta("report_text",value)
	field.add_to_group("canvas_text")
	preload("res://project_tools.gd").link_sources(ui,field,{"body":value,"project_links":links},px)
	return field

func report_body(col: VBoxContainer, block: Dictionary, key: String, links: Dictionary):
	var Report = preload("res://project_report.gd")
	col.add_theme_constant_override("separation",12)
	if block.heading: report_text(col,block.heading,key+"heading",links,23,620)
	var prose := PackedStringArray()
	for line in block.body.split("\n"):
		var hit = Report.metric.search(line)
		if not hit:
			prose.append(line)
			continue
		if not "\n".join(prose).strip_edges().is_empty():
			report_text(col,"\n".join(prose).strip_edges(),key+"body",links)
		prose.clear()
		ui.panel(col,ui.LINE).custom_minimum_size.y=1
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation",18)
		col.add_child(row)
		var caption = report_text(row,hit.get_string(1).trim_suffix(":"),key+"body",links,14,550)
		caption.size_flags_stretch_ratio=0.42
		caption.theme_type_variation="MutedLabel"
		var value: String=hit.get_string(2)
		var end := value.find(" (")
		if end<0: end=value.find(" [P")
		if end>0 and end<=24 and value.left(1).is_valid_int():
			value="**"+value.left(end)+"**"+value.substr(end)
		report_text(row,value,key+"body",links,15)
	if not "\n".join(prose).strip_edges().is_empty():
		report_text(col,"\n".join(prose).strip_edges(),key+"body",links)

var table_columns := 0
var visual := false
var prose_columns: Array[VBoxContainer] = []

func uses_full_width() -> bool:
	var mode=ui.tabs.widths.get(ui.tabs.documents.find_key(document),"auto")
	return mode=="full" or (visual and mode=="auto")

func set_width(mode: String):
	var id=ui.tabs.documents.find_key(document)
	if mode=="auto": ui.tabs.widths.erase(id)
	else: ui.tabs.widths[id]=mode
	ui.layout()
	if ui.project.enabled: ui.project.save()

func toggle_width():
	ui.close_dialog()
	set_width("reading" if uses_full_width() else "full")

const Comparison = preload("res://views/comparison.gd")
const Chart = preload("res://views/report_chart.gd")

func show_chart(col: VBoxContainer, block: Dictionary, rows: Array, key: String, links: Dictionary):
	col.add_theme_constant_override("separation",10)
	var title: String=block.heading.trim_suffix(" (Chart)")
	if not title: title=document.doc.title
	report_text(col,title,key+"heading",links,23,620)
	var plot := Chart.new()
	plot.setup(ui,rows)
	col.add_child(plot)
	var details: VBoxContainer = ui.column(col,6)
	var button: Button = ui.action(col,"",func(): details.visible=not details.visible)
	col.move_child(button,details.get_index())
	button.size_flags_horizontal=Control.SIZE_SHRINK_BEGIN
	button.theme_type_variation="TraceButton"
	var caption := func():
		button.text=("Hide" if details.visible else "Show")+" data and sources  ·  %d"%rows.size()
	details.hide()
	details.visibility_changed.connect(caption)
	caption.call()
	button.pressed.connect(func():
		if details.get_child_count(): return
		var lines := PackedStringArray()
		for point in rows: lines.append("- **"+point.date+":** "+point.detail)
		report_body(details,{"heading":"","body":"\n".join(lines)},key,links))

func render():
	references.reset()
	ui.clear_children(body)
	var report: bool=document.doc.get("project_report",false)
	var links := preload("res://project_report.gd").links_for(ui,document) if report else {}
	var pair := Comparison.sources(links,ui.project.folders) if report else []
	prose_columns.clear()
	var paired := not pair.is_empty()
	table_columns=0
	visual=paired
	if paired:
		var panel: VBoxContainer=ui.column(body,9)
		ui.label_at(panel,"Reading ride samples…",14,ui.DIM)
		Comparison.populate(self,panel,pair,links)
	var chart_count := 1 if paired else 0
	for index in document.doc.sections.size():
		var block: Dictionary=document.doc.sections[index]
		var col: VBoxContainer = ui.column(body,6)
		var key := "section:%d:"%(index+1)
		var blocks := Comparison.blocks(block.body)
		if blocks:
			if block.heading: report_text(col,block.heading,key+"heading",links,22,600)
			for part in blocks:
				if part is Array:
					table_columns=maxi(table_columns,part[0].size())
					Comparison.draw_table(self,col,part,key,links)
				else:
					report_body(col,{"heading":"","body":part},key,links)
			continue
		var rows := Chart.parse(block)
		if rows:
			visual=true
			body.move_child(col,chart_count)
			chart_count+=1
			show_chart(col,block,rows,key,links)
			continue
		prose_columns.append(col)
		if report:
			report_body(col,block,key,links)
			continue
		text(col,block.heading,20,590).set_meta("gaze_key",key+"heading")
		var prose := text(col,block.body,16,400)
		if "**" in block.body or "`" in block.body or "\n- " in block.body or block.body.begins_with("- "):
			preload("res://views/answer_text.gd").render(ui,prose,block.body,{},16)
		prose.set_meta("gaze_key",key+"body")
		prose.add_to_group("canvas_text")
	welcome=null
	folders=null
	if document.doc.sections.is_empty():
		welcome=preload("res://views/empty_canvas.gd").new()
		body.add_child(welcome)
		welcome.mount(ui,document)
		if ui.project.enabled and not ui.project.folders.is_empty():
			folders=ui.column(body,4)
			folders.size_flags_horizontal=SIZE_SHRINK_CENTER
			folders.custom_minimum_size.x=240
			ui.label_at(folders,"Project folders",12,ui.DIM,550)
			ui.project_menu.folder_rows(folders)
	refresh()

func refresh():
	if is_instance_valid(undo) and undo.is_inside_tree():
		undo.disabled = document.cursor==0
		redo.disabled = document.cursor+1==document.versions.size()
		for button in [undo,redo]:
			button.modulate.a = 0.45 if button.disabled else 1.0
	status.text = document.warning if document.warning else ui.tabs.warning
	status.visible = not status.text.is_empty()

func restore(delta: int):
	ui.close_dialog()
	ui.motion_layer.capture()
	document.select_version(document.cursor+delta)
	if document.doc.has("html"):
		ui.show_selected()
		return
	render()
	ui.layout()

func copy():
	ui.close_dialog()
	status.show()
	DisplayServer.clipboard_set(document.markdown())
	status.text = "Copied"
	get_tree().create_timer(1.6).timeout.connect(refresh)

func export_document():
	ui.close_dialog()
	var content := document.markdown()
	DisplayServer.file_dialog_show("Export Canvas","",document.doc.title.validate_filename()+".md",
		false,DisplayServer.FILE_DIALOG_MODE_SAVE_FILE,["*.md"],func(ok,paths,_filter):
			if not ok:return
			var file := FileAccess.open(paths[0],FileAccess.WRITE)
			if not file or not file.store_string(content):
				ui.note(ui.dialog("Export failed"),"Choose a writable location and try again."))

func reference(text: RichTextLabel, paragraph: int) -> Dictionary:
	var label := text.get_parsed_text().get_slice("\n",paragraph).strip_edges()
	if label.is_empty(): return {}
	return {"id":[text.get_instance_id(),paragraph],"key":text.get_meta("gaze_key"),
		"label":str(text.get_meta("cell_context",label)).left(360),"tag":"text"}

# Only fields belonging to this Canvas. No window capture or gaze coordinates.
func visible_fields() -> Array:
	var fields := []
	for field in body.find_children("*","RichTextLabel",true,false):
		if field.has_meta("report_text") and field.is_visible_in_tree() and field.get_global_rect().intersects(get_global_rect()):
			fields.append(field)
	return fields

func visible_layout() -> Array:
	var layout := []
	for field in visible_fields():
		var entry := {"key":field.get_meta("gaze_key"),"text":field.get_parsed_text().left(360)}
		if field.has_meta("table_cell"):
			entry.cell=field.get_meta("table_cell")
		layout.append(entry)
		if layout.size()>=256: break
	return layout

# Paint just the visible report at its current scroll position. The window can
# also contain chat, camera previews and other tabs, so never copy its texture.
func report_view() -> SubViewport:
	var viewport := SubViewport.new()
	var scale := minf(1.0,1920.0/maxf(size.x,size.y))
	viewport.size=Vector2i((size*scale).ceil())
	viewport.render_target_update_mode=SubViewport.UPDATE_ONCE
	var paper := ColorRect.new()
	paper.color=ui.appearance.color(ui.BG)
	paper.size=size
	paper.scale=Vector2.ONE*scale
	paper.theme=ui.theme
	viewport.add_child(paper)
	var links := preload("res://project_report.gd").links_for(ui,document)
	for node in body.find_children("*","Control",true,false):
		if not node.is_visible_in_tree() or not node.get_global_rect().intersects(get_global_rect()): continue
		var copy: Control
		if node is RichTextLabel and node.has_meta("report_text"):
			copy=node.duplicate(0)
			preload("res://views/answer_text.gd").render(ui,copy,node.get_meta("report_text"),links,node.get_theme_font_size("normal_font_size"))
		elif node is Chart:
			copy=node.get_script().new()
			copy.setup(ui,node.points)
		elif node is Comparison.Plot:
			copy=node.get_script().new()
			copy.setup(ui,node.rides)
		elif node is Panel and node.size.y<=2:
			copy=node.duplicate(0)
		else: continue
		paper.add_child(copy)
		copy.position=node.global_position-global_position
		copy.size=node.size
	return viewport
