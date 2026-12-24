extends Control

const DOTS := 44
const ROW_HEIGHT := 56.0
const MAX_BAR_RADIUS := 25.0
# The meter receives one RMS measurement per 32 ms of captured audio.
const MIN_REFERENCE := 0.004
var reference := MIN_REFERENCE
var noise_floor := 0.00025
var ui
var levels := PackedFloat32Array()
var head := 0
var updated := -1
var last_draw := 0

func mount(workspace):
	ui = workspace
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	levels.resize(DOTS)
	hide()
	set_process(false)

func listen(session: Node):
	levels.fill(0.0)
	head = 0
	reference = MIN_REFERENCE
	noise_floor = 0.00025
	updated = -1
	session.level.connect(sample)
	session.finished.connect(func(_error):
		if ui.voice and ui.voice!=session: return
		hide()
		set_process(false))
	show()
	set_process(true)
	queue_redraw()

func sample(rms: float):
	var now := Time.get_ticks_msec()
	if now-updated>500: levels.fill(0.0)
	updated = now
	head = (head+1)%DOTS
	# Follow quiet intervals quickly and let steady room noise settle slowly.
	var floor_rate := 0.65 if rms < noise_floor else 0.018
	noise_floor = lerpf(noise_floor,rms,floor_rate)
	var above_noise := maxf(0.0,rms-maxf(0.00035,1.65*noise_floor))
	# Scale the display against recent speech peaks. A bounded reference
	# keeps tiny fluctuations from filling the meter during silence.
	reference = maxf(MIN_REFERENCE,maxf(above_noise,reference*0.992))
	levels[head] = pow(above_noise/reference,0.70)
	queue_redraw()

func _process(_dt):
	var now := Time.get_ticks_msec()
	if now-last_draw>=33:
		last_draw = now
		queue_redraw()

func _draw():
	if not ui or not ui.voice: return
	var now := Time.get_ticks_msec()
	var state := ""
	if ui.voice.stopping: state = "Finishing dictation…"
	elif not ui.voice.ready_for_audio: state = "Starting dictation…"
	elif updated<0 or now-updated>500: state = "Waiting for audio…"
	accessibility_name = state if state else "Listening"
	var accent: Color = ui.appearance.color("chat_active")
	var muted: Color = ui.appearance.color("chat_muted")
	var center := Vector2(18,size.y*0.5)
	draw_texture_rect(ui.textures["Mic"],Rect2(center-Vector2(9,9),Vector2(18,size.y*0.5)),false,muted if state else accent)
	if state:
		draw_string(ui.face(13),center+Vector2(21,5),state,HORIZONTAL_ALIGNMENT_LEFT,-1,13,muted)
		return
	for i in DOTS:
		var u := float(i)/(DOTS-1)
		var fade := 1.0-0.7*smoothstep(0.73,1.0,u)
		var level := levels[(head-i+DOTS)%DOTS]
		var shimmer := pow(maxf(0.0,cos(TAU*(u-now/3200.0))),5)
		var strength := minf(1.0,0.52*shimmer+1.6*level)
		var color := muted.lerp(accent,0.25+0.75*strength)
		color.a = (0.48+0.52*strength)*fade
		var dot := center+Vector2(21+i*4.5,0)
		var extent := Vector2(0,level*MAX_BAR_RADIUS*fade)
		if level>0.01:
			draw_line(dot-extent,dot+extent,color,2.1,true)
			draw_circle(dot+extent,1.05,color,true,-1,true)
		draw_circle(dot-extent,1.05,color,true,-1,true)
