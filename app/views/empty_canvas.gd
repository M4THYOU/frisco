extends Control

var ui
var tab_id: String
var dots := MultiMeshInstance2D.new()
var shader := ShaderMaterial.new()
var talk: Button
var elapsed := 0.0
var morph := 0.0
var activity := 0.0
var volume := 0.0
var last_draw := 0

func mount(workspace, source):
	ui=workspace
	tab_id=ui.tabs.documents.find_key(source) if ui.tabs.documents else ui.tabs.FIRST
	mouse_filter=MOUSE_FILTER_IGNORE
	shader.shader=preload("res://views/aperture.gdshader")
	dots.multimesh=preload("res://views/studio_motor.gd").points()
	dots.material=shader
	morph=1.0 if ui.tabs.engaged.has(tab_id) else 0.0
	shader.set_shader_parameter("amount",morph)
	add_child(dots)
	talk=ui.action(self,"Talk to Frisco",ui.toggle_dictation)
	ui.image_at(talk,"Mic",10,12,20,&"accent")
	ui.place(ui.label_at(talk,"Talk to Frisco",17,ui.INK,540),39,0,122,44)
	ui.place(ui.label_at(talk,"⌘ ⇧ D",13,ui.DIM),164,0,53,44)
	resized.connect(arrange)
	ui.appearance.mode_changed.connect(colors)
	colors()

func colors():
	shader.set_shader_parameter("ink",ui.appearance.color(ui.INK))
	shader.set_shader_parameter("copper",ui.appearance.color(&"accent"))
	shader.set_shader_parameter("voice",ui.appearance.color(&"chat_active"))

func arrange():
	dots.position=Vector2(size.x*.5,size.y*.39)
	# The shader expands unit quads about the origin. Keep that origin inside
	# the visible pane, including on narrow split Canvases.
	shader.set_shader_parameter("extent",minf(size.x*.97,size.y*.99))
	ui.place(talk,roundf((size.x-222)*.5),roundf(size.y*.765)-22,222,44)

func _process(dt):
	if not is_visible_in_tree(): return
	var wave=ui.dock.wave
	var speaking: bool=ui.voice!=null and ui.tabs.active==tab_id
	var waiting:=false
	for run in ui.current.runs.values():
		if run.turn.origin==tab_id:
			waiting=true
			break
	talk.visible=not speaking
	var still: bool=ui.appearance.reduced()
	var active := 1.0 if speaking or waiting else 0.0
	var target := 1.0 if speaking or waiting or ui.tabs.engaged.has(tab_id) else 0.0
	var now:=Time.get_ticks_msec()
	if still and morph==target and activity==active and volume==0: return
	if not still:
		elapsed+=dt*lerpf(1.,.32,morph*(1.-activity))
		if now-last_draw<32: return
	var step:=minf((now-last_draw)*.001,.08)
	last_draw=now
	morph=target if still else move_toward(morph,target,step*.95)
	activity=active if still else move_toward(activity,active,step*(4.5 if active else 1.15))
	var amplitude:=0.0
	if speaking and not still and wave.updated>=0 and now-wave.updated<180:
		amplitude=wave.levels[wave.head]
	volume=0.0 if still else lerpf(volume,amplitude,1.-exp(-step*13.))
	shader.set_shader_parameter("seconds",elapsed)
	shader.set_shader_parameter("amount",morph)
	shader.set_shader_parameter("activity",activity)
	shader.set_shader_parameter("level",volume)
