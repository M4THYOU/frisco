extends Control

# The preview is a sibling of the Canvas. Document exports and scene review
# never traverse this view or receive its textures.
var looks
var session: RefCounted
var standalone := false
var status: Label
var pictures: Array[TextureRect] = []
var captions: Array[Panel] = []
var bar: Control
var close_button: Button
var model_button: Button
var next_frame := 0

func mount(ui):
	looks=ui.looks
	add_to_group("preview_pane")
	set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	offset_top = 52
	ui.panel(self,ui.BG).set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	bar = Control.new()
	add_child(bar)
	ui.label_at(bar,"Glasses cameras",20,ui.INK,600).size = Vector2(210,36)
	model_button = ui.row(bar,"Make 3D model","",ui.model_from_preview)
	model_button.size = Vector2(122,34)
	close_button = ui.row(bar,"Close","",ui.set_camera_feeds.bind(false),false,13,"Esc")
	close_button.size = Vector2(94,34)
	status = ui.label_at(self,"Starting cameras…",14,ui.DIM)
	status.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	for title in ["Scene","Eye 1","Eye 2"]:
		var picture := TextureRect.new()
		picture.add_to_group("preview_bitmap")
		picture.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		picture.texture_filter = TEXTURE_FILTER_LINEAR
		picture.texture = AtlasTexture.new()
		picture.texture.region = [Rect2(0,0,640,480),Rect2(640,0,320,240),Rect2(640,240,320,240)][pictures.size()]
		picture.texture.filter_clip = true
		add_child(picture)
		pictures.append(picture)
		var caption: Panel = ui.panel(self,ui.BG,6)
		caption.size = Vector2(64,26)
		var label: Label = ui.label_at(caption,title,13,ui.INK,550)
		label.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		captions.append(caption)
	resized.connect(arrange)
	arrange()
	if DisplayServer.get_name()=="headless" and not (ui.gaze_view and ui.gaze_view.native_session):
		status.text = "Camera preview requires a display."
		return
	if ui.gaze_view and not ui.gaze_view.mouse_mode:
		session = ui.gaze_view.native_session
		ui.gaze_view.ended.connect(stop,CONNECT_ONE_SHOT)
	else:
		standalone = true
		if ClassDB.class_exists("GlassesSession"):
			session = ClassDB.instantiate("GlassesSession")
			session.open(Vector2i(960,480),preload("res://gaze.gd").model_path(),{})
	if session:
		session.start_preview(standalone)
	else:
		status.text = "Camera support is unavailable."

func arrange():
	var w := maxf(48,minf(size.x-64,(size.y-152)*2))
	var unit := (w-12)/3
	var left := (size.x-w)/2
	var top := (size.y-unit*1.5)/2+10
	bar.position = Vector2(left,top-58)
	close_button.position.x = w-close_button.size.x
	model_button.position.x = close_button.position.x-134
	model_button.visible = w>=450
	status.position = Vector2(left,top+unit*1.5+14)
	status.size = Vector2(w,28)
	for i in 3:
		var p := pictures[i]
		p.position = Vector2(left,top) if i==0 else Vector2(left+2*unit+12,top+(i-1)*(unit*0.75+6))
		p.size = Vector2(unit*2,unit*1.5) if i==0 else Vector2(unit-8,unit*0.75-6)
		captions[i].position = p.position+Vector2(12,10)

func _process(_delta):
	var now := Time.get_ticks_msec()
	if not session or now<next_frame: return
	next_frame = now+33
	model_button.disabled=looks.request_id!=0
	model_button.text="Building…" if model_button.disabled else ("Scan · Astra" if looks.astra else "Make 3D model")
	var frame: Dictionary = session.preview()
	status.text = frame.status if frame.status else ("Live on this Mac  ·  Scans upload scene thumbnails and crops" if looks.astra else "Live  ·  On this Mac only")
	for p in pictures:
		if p.texture.atlas != frame.get("texture"): p.texture.atlas = frame.get("texture")

func stop():
	if session:
		session.end_preview()
		if standalone: session.close()
		session = null
	for p in pictures: p.texture.atlas = null
	status.text = "Camera session ended. Close this view and try again."

func _exit_tree():
	stop()
