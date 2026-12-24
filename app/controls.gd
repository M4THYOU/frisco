extends Control

const BG := &"background"
const SIDE := &"sidebar"
const LINE := &"line"
const HOVER := &"hover"
const CARD := &"card"
const INK := &"ink"
const DIM := &"muted"
const CLEAR := &"clear"
var appearance := preload("res://appearance.gd").new()

var base: Font
var faces := {}
var textures := {}

func load_theme():
	var sf := FontFile.new()
	if sf.load_dynamic_font("/System/Library/Fonts/SFNS.ttf") == OK:
		sf.hinting = TextServer.HINTING_NONE
		sf.subpixel_positioning = TextServer.SUBPIXEL_POSITIONING_ONE_QUARTER
		base = sf
	else:
		base = ThemeDB.fallback_font
	for file in ResourceLoader.list_directory("res://icons"):
		if file.ends_with(".svg"):
			textures[file.get_basename()] = load("res://icons/" + file)
	theme = appearance
	theme.default_font = face(14)
	theme.default_font_size = 14
	var tooltip := surface(CARD, 7, LINE)
	for edge in [SIDE_LEFT,SIDE_RIGHT,SIDE_TOP,SIDE_BOTTOM]:
		tooltip.set_content_margin(edge,7)
	theme.set_stylebox("panel","TooltipPanel",tooltip)
	theme.set_font_size("font_size","TooltipLabel",12)
	for type in ["Button","OptionButton"]:
		for state in ["normal","hover","pressed","hover_pressed","disabled","focus"]:
			var bg := CARD if state in ["normal","disabled"] else HOVER
			var style := surface(CLEAR if state=="focus" else bg, 7, &"focus" if state=="focus" else LINE)
			style.content_margin_left = 8
			style.content_margin_right = 8
			style.content_margin_top = 4
			style.content_margin_bottom = 4
			theme.set_stylebox(state,type,style)
	theme.set_stylebox("panel","PopupMenu",tooltip)
	theme.set_stylebox("hover","PopupMenu",surface(HOVER,4))
	# The trace disclosure is inline with prose.
	for state in ["normal","hover","pressed","hover_pressed","disabled","focus"]:
		var style := surface(HOVER if state in ["hover","hover_pressed"] else CLEAR,3,&"focus" if state=="focus" else CLEAR)
		var original := ThemeDB.get_default_theme().get_stylebox(state, "Button")
		for edge in [SIDE_TOP, SIDE_RIGHT, SIDE_BOTTOM]:
			style.set_content_margin(edge, original.get_margin(edge))
		theme.set_stylebox(state,"TraceButton",style)

func face(px: int, weight := 400, tight := false) -> Font:
	var key := Vector3i(px,weight,int(tight))
	if not faces.has(key):
		var font := FontVariation.new()
		font.base_font = base
		var ts := TextServerManager.get_primary_interface()
		# SF's small text needs slightly heavier strokes here to match WebKit.
		var extra := 30 if px >= 22 else 104
		var width := 104 if px >= 22 else (94 if px == 15 else 96)
		font.variation_opentype = {
			ts.name_to_tag("wght"):weight+extra,
			ts.name_to_tag("opsz"):maxi(17,px),
			ts.name_to_tag("wdth"):width
		}
		if tight:
			font.spacing_glyph = -roundi(px*0.05)
		faces[key] = font
	return faces[key]

func surface(color: StringName, radius := 0, border := CLEAR) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	appearance.paint(color, style.set_bg_color)
	style.set_corner_radius_all(radius)
	style.corner_detail = 14
	style.anti_aliasing = radius > 0
	style.anti_aliasing_size = 0.5
	if border != CLEAR:
		style.set_border_width_all(1)
		appearance.paint(border, style.set_border_color)
	for edge in [SIDE_LEFT,SIDE_RIGHT,SIDE_TOP,SIDE_BOTTOM]:
		style.set_content_margin(edge,0)
	return style

func place(node: Control,x: float,y: float,w: float,h: float):
	node.position = Vector2(x,y)
	node.size = Vector2(maxf(0,w),maxf(0,h))

func panel(parent: Node, color := CLEAR, radius := 0, edge := CLEAR) -> Panel:
	var p := Panel.new()
	p.add_theme_stylebox_override("panel",surface(color,radius,edge))
	parent.add_child(p)
	return p

func label_at(parent: Node, value: String, px := 14, color := INK, weight := 400, tight := false) -> Label:
	var l := Label.new()
	l.text = value
	l.add_theme_font_override("font", face(px,weight,tight))
	l.add_theme_font_size_override("font_size",px)
	if color == DIM: l.theme_type_variation = "MutedLabel"
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	l.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	l.mouse_filter = MOUSE_FILTER_IGNORE
	parent.add_child(l)
	return l

func image_at(parent: Node, image: String, x: float, y: float, px := 17, tint := INK) -> TextureRect:
	var icon := TextureRect.new()
	icon.texture = textures[image]
	icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	icon.texture_filter = TEXTURE_FILTER_LINEAR
	icon.mouse_filter = MOUSE_FILTER_IGNORE
	appearance.paint(tint, icon.set_modulate)
	parent.add_child(icon)
	place(icon,x,y,px,px)
	return icon

func action(parent: Node, title: String, callback: Callable, color := CLEAR, radius := 7) -> Button:
	var btn := Button.new()
	btn.accessibility_name = title
	btn.mouse_default_cursor_shape = CURSOR_POINTING_HAND
	btn.add_theme_stylebox_override("normal",surface(color,radius))
	btn.add_theme_stylebox_override("hover",surface(HOVER,radius))
	btn.add_theme_stylebox_override("pressed",surface(LINE,radius))
	btn.add_theme_stylebox_override("disabled",surface(color,radius))
	btn.add_theme_stylebox_override("focus",surface(CLEAR,radius,&"focus"))
	btn.pressed.connect(callback)
	parent.add_child(btn)
	return btn

func icon_button(parent: Node, image: String, title: String, callback: Callable) -> Button:
	var btn := action(parent,title,callback)
	btn.tooltip_text = title
	var icon := image_at(btn,image,6.5,6.5,17,DIM)
	btn.mouse_entered.connect(func(): icon.modulate = appearance.color(INK))
	btn.mouse_exited.connect(func(): icon.modulate = appearance.color(DIM))
	return btn

func row(parent: Node, title: String, image: String, callback: Callable, selected := false, px := 13, shortcut := "") -> Button:
	var btn := action(parent,title,callback,HOVER if selected else CLEAR)
	btn.custom_minimum_size.y = 35 if px == 14 else 33
	if image:
		image_at(btn,image,9,(btn.custom_minimum_size.y-17)/2)
	var l := label_at(btn,title,px,INK,580 if selected else 400)
	l.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	l.offset_left = 36 if image else 9
	l.offset_right = -9 if not shortcut else -38
	if shortcut:
		var short_label := label_at(btn,shortcut,11,DIM)
		short_label.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
		short_label.offset_right = -9
		short_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	if title.length() > 25:
		btn.tooltip_text = title
	return btn

func column(parent: Node, gap := 0) -> VBoxContainer:
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation",gap)
	col.size_flags_horizontal = SIZE_EXPAND_FILL
	parent.add_child(col)
	return col

func scrollbox(parent: Node) -> ScrollContainer:
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	style_scrollbar(scroll.get_v_scroll_bar())
	parent.add_child(scroll)
	return scroll

func style_scrollbar(bar: VScrollBar):
	bar.add_theme_stylebox_override("scroll",surface(CLEAR))
	for state in ["grabber","grabber_highlight","grabber_pressed"]:
		var grip := surface(&"thumb",4)
		grip.content_margin_left = 6
		bar.add_theme_stylebox_override(state,grip)

func clear_children(node: Node):
	for child in node.get_children():
		node.remove_child(child)
		child.queue_free()

func style_editor(edit: Control, px: int):
	edit.add_theme_font_override("font",face(px))
	edit.add_theme_font_size_override("font_size",px)
	edit.add_theme_stylebox_override("normal",StyleBoxEmpty.new())
	edit.add_theme_stylebox_override("focus",StyleBoxEmpty.new())
