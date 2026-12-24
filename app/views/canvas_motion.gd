extends Control

# One disposable effect on the painted Canvas. No snapshot of the window,
# model-generated shaders, extra provider calls, timers in the commit path
# or ownership of input. The actual surface stays interactive throughout.
const RESOLVE = preload("res://views/resolve.gdshader")
const FLIGHT = preload("res://views/point_flight.gdshader")
const Snapshot = preload("res://views/canvas_transition.gd")
const MAX_POINTS := 12000
const MAX_REGIONS := 6
var ui
var fade: Snapshot
var owner_id := ""
var started := 0
var waiting := false
var departing := false
var painted_at := 0
var ticking := false
var duration := 0.0
var fields: Array[ShaderMaterial] = []
var points: MultiMesh
var flight: ShaderMaterial

func _ready():
	ui=get_parent()
	mouse_filter=MOUSE_FILTER_IGNORE
	mouse_behavior_recursive=MOUSE_BEHAVIOR_DISABLED
	focus_behavior_recursive=FOCUS_BEHAVIOR_DISABLED
	clip_contents=true
	resized.connect(clear)
	ui.appearance.mode_changed.connect(clear)
	clear()

func clear():
	fade=null
	waiting=false
	fields.clear()
	flight=null
	hide()
	set_process(false)
	set_process_input(false)
	ui.clear_children(self)

func _input(event):
	if (event is InputEventMouseButton and event.pressed) or event is InputEventPanGesture or (event is InputEventKey and event.pressed):
		clear()

func allowed() -> bool:
	return not ui.appearance.reduced() and not ui.voice and not ui.shade and not ui.studio.split and not ui.pages.rects

func can_resolve(intent: String) -> bool:
	return allowed() and intent not in ["instant","quiet"] and size.x>=16 and size.y>=16

# Choose before the old document is unmounted. Capturing a snapshot only to
# cover it with particles would copy the outgoing text for no reason.
func prepare_document(reveal: bool, wait: bool, intent: String) -> bool:
	if reveal and can_resolve(intent):
		clear()
		ui.attention.before_motion(ui.attention.surface())
		ui.highlights.clear_focus()
		return true
	capture(wait,intent)
	return false

func capture(wait:=false, intent:=""):
	clear()
	if intent=="instant" or ui.appearance.motion=="off" or ui.voice or ui.studio.split or ui.pages.rects: return
	ui.attention.before_motion(ui.attention.surface())
	fade=Snapshot.new()
	add_child(fade)
	if not fade.capture(ui,wait,intent):
		clear()
		return
	ui.highlights.clear_focus()
	set_process(true)
	show()

func begin(intent: String) -> bool:
	clear()
	if not can_resolve(intent): return false
	ticking=false
	owner_id=ui.tabs.active
	set_process(true)
	set_process_input(true)
	return true

# Reuse only an already-rendered, pane-sized texture. Never capture the
# window, gaze or chat. The helper retains ownership of Chromium surfaces.
func source_texture() -> Dictionary:
	if not allowed() or ui.camera_covers_canvas(): return {}
	var surface=ui.studio.surface(ui.tabs.active)
	if surface==ui.preview and ui.preview and not ui.preview.transitioning():
		var page=ui.preview.page
		if page.texture and page.size==size:
			return {"texture":page.texture,"bgra":ui.preview.surface_format=="bgra"}
	if surface is TextureRect and surface.texture and surface.size==size:
		return {"texture":surface.texture,"bgra":false}
	return {}

func result(plan: Dictionary, source:={}):
	if not begin(plan.get("intent","")): return
	waiting=ui.preview!=null
	departing=not source.is_empty()
	duration=.76
	field(Rect2(Vector2.ZERO,size),false)
	if departing:
		for shader in fields:
			shader.set_shader_parameter("previous",source.texture)
			shader.set_shader_parameter("bgra",source.bgra)
			shader.set_shader_parameter("departure",1.)
	show()

func regions(pane, boxes: Array):
	if pane!=ui.preview or not pane.visible or not boxes or waiting: return
	var areas: Array[Rect2]=[]
	for box in boxes.slice(0,MAX_REGIONS):
		if not box is Array or box.size()!=4: continue
		if not box.all(func(v):return (v is float or v is int) and is_finite(v) and absf(v)<=2): continue
		var rect:=Rect2(Vector2(box[0],box[1])*pane.page.size,Vector2(box[2],box[3])*pane.page.size)
		if not rect.has_area(): continue
		rect=rect.intersection(Rect2(Vector2.ZERO,pane.page.size))
		rect.position+=pane.page.global_position-global_position
		rect=rect.intersection(Rect2(Vector2.ZERO,size))
		if rect.size.x<12 or rect.size.y<12: continue
		if not areas.any(func(other):return other.intersects(rect)): areas.append(rect)
	if not areas or not begin(""): return
	departing=false
	duration=.46
	for area in areas: field(area,true)
	show()

func layer(shader: Shader) -> ShaderMaterial:
	var mat:=ShaderMaterial.new()
	mat.shader=shader
	mat.set_shader_parameter("paper",ui.appearance.color(ui.BG))
	mat.set_shader_parameter("copper",ui.appearance.color(&"accent"))
	fields.append(mat)
	return mat

func field(rect: Rect2, local: bool):
	var veil:=ColorRect.new()
	var mat:=layer(RESOLVE)
	add_child(veil)
	veil.position=rect.position
	veil.size=rect.size
	veil.material=mat
	mat.set_shader_parameter("bounds",rect.size)
	mat.set_shader_parameter("pitch",clampf(rect.size.y/102.,3.2,9.))
	mat.set_shader_parameter("local_edit",local)
	if local: return
	if not points:
		points=MultiMesh.new()
		points.mesh=QuadMesh.new()
		points.transform_format=MultiMesh.TRANSFORM_2D
		points.instance_count=MAX_POINTS
		for i in MAX_POINTS: points.set_instance_transform_2d(i,Transform2D.IDENTITY)
	var cols:=clampi(int(sqrt(MAX_POINTS*rect.size.aspect())),1,MAX_POINTS)
	var rows:=int(float(MAX_POINTS)/cols)
	points.visible_instance_count=cols*rows
	var cloud:=MultiMeshInstance2D.new()
	cloud.multimesh=points
	cloud.position=rect.size*.5
	mat=layer(FLIGHT)
	flight=mat
	mat.set_shader_parameter("grid",Vector2(cols,rows))
	mat.set_shader_parameter("bounds",rect.size)
	mat.set_shader_parameter("origin",global_position)
	mat.set_shader_parameter("screen_size",ui.size)
	cloud.material=mat
	add_child(cloud)

func _process(delta):
	if fade:
		if ui.voice or fade.advance(ui,delta): clear()
		return
	var now:=Time.get_ticks_msec()
	# Start from the first processing frame. Creation and shader setup may
	# have taken time before the Canvas had an opportunity to draw.
	if not ticking:
		ticking=true
		started=now
		painted_at=now
	var age:=(now-started)*.001
	if owner_id!=ui.tabs.active or not allowed():
		clear()
		return
	if waiting:
		var pane=ui.preview
		if not pane or pane.banner.visible or age>2.5:
			clear()
			return
		if pane.viewer_ready and pane.painted():
			waiting=false
			painted_at=now
	var departure:=1.-smoothstep(0.,.33,age) if departing else 0.
	var travel:=0. if waiting else (now-painted_at)*.001
	if departing: travel=minf(travel,maxf(0,age-.26))
	if travel>=duration:
		clear()
		return
	for shader in fields:
		shader.set_shader_parameter("progress",travel/duration)
		if departing: shader.set_shader_parameter("departure",departure)
	if flight: flight.set_shader_parameter("seconds",age)
