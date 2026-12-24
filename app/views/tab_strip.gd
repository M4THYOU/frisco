extends Panel

const MAX_WIDTH := 244
const MIN_WIDTH := 128
const TOP := 8
const CONTENT_HEIGHT := 40
const CENTER_Y := TOP + CONTENT_HEIGHT / 2
var ui
var tabs
var rail: Array=[]
var chosen: String
var items := Control.new()
var chooser: Button
var first := 0
var signature := []
var selected_rect := Rect2()
var drag_id := ""
var drag_x := 0.0
var dragged := false
var insertion := -1
var slot := 0
var left := 11

func mount(workspace):
	ui = workspace
	tabs = ui.tabs
	add_theme_stylebox_override("panel",ui.surface(&"tab_rail"))
	items.mouse_filter = MOUSE_FILTER_IGNORE
	add_child(items)
	chooser = ui.icon_button(self,"ChevronDown","All tabs",ui.show_tabs)
	ui.appearance.mode_changed.connect(queue_redraw)

# Even icon and button sizes keep the center on a whole pixel at 1× and 2×.
func place_action(button: Button, x: float, box := 30, icon := 16):
	var inset := (box-icon)/2
	ui.place(button,x,CENTER_Y-box/2,box,box)
	ui.place(button.get_child(0),inset,inset,icon,icon)

func arrange(width: float):
	ui.place(self,0,0,width,52)
	place_action(chooser,width-118)
	place_action(ui.gaze,width-80)
	place_action(ui.options,width-44)
	var space := floori(width)-left-130
	rail=ui.pages.rail()
	chosen=ui.pages.anchor(tabs.active)
	var count := mini(rail.size(),maxi(1,space/MIN_WIDTH))
	var active: int = rail.find(chosen)
	first = clampi(first,maxi(0,active-count+1),mini(active,rail.size()-count))
	slot = mini(MAX_WIDTH,space/count)
	ui.place(items,0,0,width-120,52)
	var next := [width,chosen,first,slot]
	for id in rail.slice(first,first+count):
		next.append([id,ui.pages.title(id)])
	if signature==next: return
	signature = next
	ui.highlights.clear_focus()
	ui.clear_children(items)
	for i in count:
		add_tab(rail[first+i],i)
	queue_redraw()

func add_tab(id: String, i: int):
	var selected: bool = chosen==id
	var x := left+slot*i
	var title: String = ui.pages.title(id)
	var btn: Button = ui.action(items,title,ui.select_tab.bind(id))
	btn.tooltip_text = title
	btn.focus_mode = FOCUS_NONE
	btn.gui_input.connect(handle_input.bind(id))
	var normal: StyleBoxFlat = ui.surface(ui.BG if selected else ui.CLEAR,12)
	normal.corner_radius_bottom_left = 0
	normal.corner_radius_bottom_right = 0
	btn.add_theme_stylebox_override("normal",normal)
	var hover: StyleBoxFlat = ui.surface(ui.SIDE if selected else &"tab_hover",12)
	hover.corner_radius_bottom_left = 0
	hover.corner_radius_bottom_right = 0
	btn.add_theme_stylebox_override("hover",hover)
	ui.place(btn,x,TOP,slot,52-TOP)
	if selected: selected_rect = btn.get_rect()
	if not selected and first+i+1<rail.size() and rail[first+i+1]!=chosen:
		var separator: Panel = ui.panel(items,&"tab_divider")
		separator.mouse_filter = MOUSE_FILTER_IGNORE
		ui.place(separator,x+slot-1,CENTER_Y-9,1,18)
	var icon := slot >= 140
	if icon:
		ui.image_at(btn,ui.tab_icon(id),13,CENTER_Y-TOP-8,16,&"accent" if selected else ui.DIM)
	var inset := 37 if icon else 12
	var available := slot-inset-34
	var weight := 500 if selected else 420
	var caption := file_caption(title,available,weight) if tabs.files.has(id) else title
	var label: Label = ui.label_at(btn,caption,13,ui.INK if selected else ui.DIM,weight)
	label.clip_text = true
	ui.place(label,inset,0,available,CONTENT_HEIGHT)
	var close: Button = ui.action(items,"Close "+title,ui.close_tab.bind(id),ui.CLEAR,10)
	close.focus_mode = FOCUS_NONE
	close.tooltip_text = "Close tab"
	close.add_theme_stylebox_override("hover",ui.surface(&"tab_hover",10))
	ui.image_at(close,"X",0,0,14,ui.DIM)
	place_action(close,x+slot-30,22,14)

# Preserve the extension on crowded strips. A workbook, a PDF and a CSV
# with the same base name must remain distinguishable at minimum width.
func file_caption(title: String, width: int, weight: int) -> String:
	var font: Font = ui.face(13,weight)
	if font.get_string_size(title,HORIZONTAL_ALIGNMENT_LEFT,-1,13).x<=width-1: return title
	var ext := title.get_extension()
	if ext.is_empty(): return title
	var suffix := "…"+ext
	var base := title.get_basename()
	for n in range(mini(32,base.length()),0,-1):
		var caption := base.left(n)+suffix
		if font.get_string_size(caption,HORIZONTAL_ALIGNMENT_LEFT,-1,13).x<=width-1: return caption
	return ext

func handle_input(event: InputEvent, id: String):
	if event is InputEventMouseButton:
		if event.pressed and event.button_index==MOUSE_BUTTON_MIDDLE:
			ui.close_tab.call_deferred(id)
		elif event.pressed and event.button_index==MOUSE_BUTTON_RIGHT:
			ui.tab_menu.call_deferred(id)
		elif event.button_index==MOUSE_BUTTON_LEFT:
			if event.pressed:
				if event.double_click and tabs.is_document(id):
					ui.rename_tab.call_deferred(id)
				drag_id = id
				drag_x = event.global_position.x
			else:
				if dragged and insertion>=0:
					ui.reorder_tab.call_deferred(id,tabs.opened.find(rail[insertion]))
				drag_id = ""
				dragged = false
				insertion = -1
				queue_redraw()
	elif event is InputEventMouseMotion and id==drag_id and event.button_mask & MOUSE_BUTTON_MASK_LEFT:
		if absf(event.global_position.x-drag_x)<5 and not dragged: return
		dragged = true
		insertion = clampi(first+floori((event.global_position.x-global_position.x-left)/slot),0,rail.size()-1)
		queue_redraw()

func _draw():
	if not ui or not selected_rect.has_area(): return
	# Small reverse curves join the active tab to the page below.
	var bg: Color = ui.appearance.color(ui.BG)
	for direction in [-1,1]:
		var edge := selected_rect.position.x if direction<0 else selected_rect.end.x
		var corner := PackedVector2Array([Vector2(edge,52)])
		for i in 13:
			var angle := float(i)/12*PI/2
			corner.append(Vector2(edge+direction*8*(1-cos(angle)),44+8*sin(angle)))
		draw_colored_polygon(corner,bg)
	if dragged and insertion>=0:
		var offset := insertion-first+int(insertion>rail.find(drag_id))
		draw_rect(Rect2(left+offset*slot-1,CENTER_Y-15,2,30),ui.appearance.color(&"accent"))
