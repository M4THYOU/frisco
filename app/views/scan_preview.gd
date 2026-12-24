extends Control

# A disposable presentation of the selected photographs. No draft document,
# camera owner, or synthetic progress percentage.
const STAGES := {
	"looking":"Capturing views", "finding":"Finding the object", "waiting":"Looking for a clear view",
	"selecting":"Choosing angles", "separating":"Separating the object",
	"generating":"Building the 3D model", "fitting":"Assembling the mesh"
}
var ui
var navigation: int
var started: int
var stage := "looking"
var photos: Array[Texture2D] = []
var selected := 0
var age := 0.0
var pinned := false
var page := Panel.new()
var field := ColorRect.new()
var effect := ShaderMaterial.new()
var spinner := Control.new()
var title: Label
var subtitle: Label
var toggle: Button
var hide_button: Button
var rail := HBoxContainer.new()
var add_button: Button
var buttons: Array[Button] = []

func mount(workspace, start_ms: int, origin_navigation: int):
	ui = workspace
	started = start_ms
	navigation = origin_navigation
	ui.add_child(self)
	ui.move_child(self,ui.dock.get_index())
	clip_contents = true
	set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	offset_top = 52
	mouse_filter = MOUSE_FILTER_IGNORE
	add_child(page)
	page.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	page.add_theme_stylebox_override("panel",ui.surface(ui.BG))
	page.add_child(field)
	field.mouse_filter = MOUSE_FILTER_IGNORE
	effect.shader = preload("res://views/scan_field.gdshader")
	field.material = effect
	title = ui.label_at(page,"",22,ui.INK,590)
	page.add_child(spinner)
	spinner.mouse_filter=MOUSE_FILTER_IGNORE
	spinner.size=Vector2(24,24)
	spinner.draw.connect(draw_spinner)
	subtitle = ui.label_at(page,"",14,ui.DIM)
	for label in [title,subtitle]: label.horizontal_alignment=HORIZONTAL_ALIGNMENT_CENTER
	page.add_child(rail)
	rail.add_theme_constant_override("separation",8)
	if ui.looks.astra:
		add_button=ui.action(rail,"Add views",ui.looks.view_menu,ui.CARD,9)
		add_button.tooltip_text="Add views from glasses or photos"
		add_button.text="+"
		add_button.add_theme_font_size_override("font_size",26)
		add_button.add_theme_stylebox_override("normal",ui.surface(ui.CARD,9,ui.LINE))
	hide_button = ui.row(page,"Hide preview","ChevronDown",collapse)
	toggle = ui.row(self,"Scan in progress…","Eye",expand,true)
	ui.appearance.mode_changed.connect(colors)
	resized.connect(arrange)
	ui.dock.item_rect_changed.connect(arrange)
	ui.dock.visibility_changed.connect(arrange)
	colors()
	arrange()
	if navigation!=ui.studio.navigation or ui.shade: collapse()
	else: expand()
	_process(0)

func colors():
	effect.set_shader_parameter("ink",ui.appearance.color(ui.INK))
	effect.set_shader_parameter("copper",ui.appearance.color(&"accent"))

func draw_spinner():
	var t := 0. if ui.appearance.reduced() else Time.get_ticks_msec()*.004
	var color: Color=ui.appearance.color(&"accent")
	for i in 12:
		var point := Vector2.RIGHT.rotated(t+i*TAU/12)*9
		spinner.draw_circle(Vector2(12,12)+point,1.+i*.09,Color(color,.18+i*.074),true,-1,true)

func collapse():
	remove_from_group("preview_pane")
	page.hide()
	toggle.show()

func expand():
	add_to_group("preview_pane")
	navigation = ui.studio.navigation
	toggle.hide()
	page.show()

func arrange():
	# Scale the preview and its status together, independently of the tab chrome.
	var factor := clampf(minf(size.x,size.y)/1080.,1.,1.35)
	title.add_theme_font_size_override("font_size",roundi(22*factor))
	subtitle.add_theme_font_size_override("font_size",roundi(14*factor))
	spinner.scale=Vector2.ONE*factor
	var w := minf(68*factor,(size.x-24)/maxi(1,rail.get_child_count())-8)
	for b in rail.get_children(): b.custom_minimum_size=Vector2(w,minf(w,54*factor))
	rail.reset_size()
	var left := (size.x-rail.size.x)*.5
	var available := size.y
	# Keep the selected views clickable above the floating conversation.
	if ui.dock.visible and left < ui.dock.get_rect().end.x+16:
		available=minf(available,ui.dock.position.y-position.y-12)
	var side := minf(740*factor,minf(size.x*.78,maxf(48,available-207*factor)))
	var top := maxf(52,(available-side-148*factor)*.5)
	var bottom := top+side+68*factor
	ui.place(field,(size.x-side*1.22)*.5,bottom-side,side*1.22,side)
	effect.set_shader_parameter("bounds",field.size)
	ui.place(title,14*factor,top,size.x,32*factor)
	ui.place(subtitle,0,top+36*factor,size.x,22*factor)
	ui.place(hide_button,size.x-158,14,142,34)
	ui.place(toggle,size.x-188,14,172,34)
	rail.position=Vector2(left,bottom+8).round()

func collect(path: String):
	while photos.size()<8:
		var file := path.path_join("view-%d.png"%photos.size())
		if not FileAccess.file_exists(file): break
		var frame := Image.load_from_file(file)
		DirAccess.remove_absolute(file)
		if not frame or frame.is_empty(): break
		add_view(ImageTexture.create_from_image(frame))

func add_view(photo: Texture2D):
	var i := photos.size()
	photos.append(photo)
	var button: Button=ui.action(rail,"Scan view %d"%(i+1),choose.bind(i))
	if add_button: rail.move_child(add_button,-1)
	button.tooltip_text="Hold view %d"%(i+1)
	var picture := TextureRect.new()
	button.add_child(picture)
	picture.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	picture.offset_left=7
	picture.offset_top=7
	picture.offset_right=-7
	picture.offset_bottom=-7
	picture.expand_mode=TextureRect.EXPAND_IGNORE_SIZE
	picture.stretch_mode=TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	picture.mouse_filter=MOUSE_FILTER_IGNORE
	picture.texture=photo
	buttons.append(button)
	if i==0: show_view(0)
	arrange()

func choose(i: int):
	pinned = not (selected==i and pinned)
	show_view(i)

func show_view(i: int):
	selected=i
	age=0.
	var photo := photos[i]
	var dims := photo.get_size()
	effect.set_shader_parameter("photo",photo)
	effect.set_shader_parameter("aspect",dims*(.84/maxf(dims.x,dims.y)))
	for j in buttons.size():
		var b:=buttons[j]
		b.tooltip_text="Resume animation" if pinned and i==j else "Hold view %d"%(j+1)
		b.add_theme_stylebox_override("normal",ui.surface(ui.CARD,9,&"accent" if i==j else ui.LINE))

func _process(delta):
	if page.visible and navigation!=ui.studio.navigation: collapse()
	if not page.visible: return
	var elapsed := (Time.get_ticks_msec()-started)/1000
	var still: bool = pinned or ui.appearance.reduced()
	if not still: age += delta
	if age>=7.05 and photos.size()>1: show_view((selected+1)%photos.size())
	effect.set_shader_parameter("seconds",0. if still else age)
	effect.set_shader_parameter("still",still)
	effect.set_shader_parameter("reveal",1. if still else clampf(minf(age/1.45,(7.05-age)/1.2 if photos.size()>1 else 1.),0.,1.))
	title.text=STAGES.get(stage,"Scanning")+"…"
	var width := title.get_theme_font("font").get_string_size(title.text,HORIZONTAL_ALIGNMENT_LEFT,-1,title.get_theme_font_size("font_size")).x
	spinner.position = Vector2((size.x-width)*.5-22*spinner.scale.x,title.position.y+4*spinner.scale.y)
	spinner.queue_redraw()
	var detail := "Camera view %d of %d   ·   "%[selected+1,photos.size()] if photos else ""
	subtitle.text=detail+"Elapsed "+"%d:%02d"%[elapsed/60,elapsed%60]

func finish(success: bool):
	set_process(false)
	toggle.hide()
	if success and page.visible and not ui.appearance.reduced():
		mouse_behavior_recursive = MOUSE_BEHAVIOR_DISABLED
		var tween:=create_tween()
		tween.tween_property(self,"modulate:a",0.,.45).set_trans(Tween.TRANS_SINE)
		tween.tween_callback(queue_free)
	else: queue_free()
