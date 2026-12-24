extends Control

signal ended
signal calibrated

const Focus = preload("res://gaze_focus.gd")
var native_session: RefCounted
var mouse_mode := false
var mouse_inside := true
var pinned := false
var pin_pressed := false
var stage := "setup"
var last_eyes := -10000
var location := Vector2.ZERO
var board: Texture2D
var display := -1
var board_size := Vector2i.ZERO
var error := ""
var recovery := ""
var screen_hint := false
var notice := ""
var notice_until := 0
var state := {}
var demo_active := false
var demo_marker := ""
var diagnostics := "--camera-diagnostics" in OS.get_cmdline_user_args()
var next_report := 0
var samples := 0

static func model_path() -> String:
	var selection := OS.get_environment("FRISCO_PUPIL_DETECTOR")
	if selection == "contrast": return ""
	if selection: return selection
	var path := OS.get_environment("HOME").path_join("Library/Application Support/Frisco/Detectors/Pupil.mlmodelc")
	return path if DirAccess.dir_exists_absolute(path) else ""

func _ready():
	set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	process_priority = -1
	if mouse_mode:
		mouse_filter = MOUSE_FILTER_IGNORE
		stage = "tracking"
		get_window().mouse_exited.connect(func(): mouse_inside = false)
		get_window().mouse_entered.connect(func(): mouse_inside = true)
		return
	if not ClassDB.class_exists("GlassesSession"):
		fail("Glasses support is missing. Run the macOS build.")
		return
	var model := model_path()
	if model and (not model.is_absolute_path() or not DirAccess.dir_exists_absolute(model)):
		fail("Choose an absolute path to a compiled pupil model or use contrast.")
		return
	display = get_window().current_screen
	board_size = Vector2i(size.round())
	native_session = ClassDB.instantiate("GlassesSession")
	var palette := {}
	for role in ["background", "ink", "muted", "accent", "line", "bubble", "success"]:
		palette[role] = get_theme_color(role, "Frisco")
	native_session.open(board_size, model, palette)

func toggle_demo():
	if not native_session or demo_marker or stage != "tracking": return
	if not demo_active:
		var problem: String = native_session.start_demo()
		if problem:
			show_notice(problem)
			return
		demo_active = true
		demo_marker = "START"
	else:
		demo_marker = "END"
	queue_redraw()
	# Timestamp the first submitted marker frame, not the menu click.
	if DisplayServer.get_name() != "headless":
		await RenderingServer.frame_post_draw
	if not native_session or not demo_active: return
	native_session.mark_demo(demo_marker == "START")
	await get_tree().create_timer(0.35).timeout
	if not native_session or not demo_active: return
	if demo_marker == "END": finish_demo()
	demo_marker = ""
	queue_redraw()

func finish_demo():
	demo_active = false
	demo_marker = ""
	show_notice(native_session.stop_demo())
	notice_until = Time.get_ticks_msec() + 5000

func stop():
	cleanup()
	ended.emit()
	queue_free()

func cleanup():
	if diagnostics and native_session: print("Camera tracker closed ",Time.get_ticks_msec())
	if native_session:
		if demo_active: finish_demo()
		native_session.close()
		native_session = null
	state.clear()
	board = null
	last_eyes = -10000
	set_process(false)

func _exit_tree():
	cleanup()

func fail(message: String):
	if diagnostics: print("Camera tracker error ",message)
	cleanup()
	stage = "error"
	error = message
	mouse_filter = MOUSE_FILTER_STOP
	queue_redraw()

# Use logical viewport coordinates, including on Retina displays. Keep sampling
# a stationary pointer for fixation and speech, without repainting the glow.
func sample_mouse(pos: Vector2, active: bool, now: int):
	if not active or not Rect2(Vector2.ZERO,size).has_point(pos):
		if last_eyes >= 0:
			last_eyes = -10000
			queue_redraw()
		return
	if last_eyes >= 0 and location == pos and now-last_eyes < 30: return
	if last_eyes < 0 or location != pos: queue_redraw()
	location = pos
	last_eyes = now

func _process(_dt):
	var window := get_window()
	var now := Time.get_ticks_msec()
	if mouse_mode:
		sample_mouse(location if pinned else window.get_mouse_position(),window.visible and (pinned or (mouse_inside and window.has_focus())),now)
		return
	if display != window.current_screen or board_size != Vector2i(size.round()):
		fail("Display changed. Start calibration again on this display.")
		return
	state = native_session.poll()
	if demo_active and state.get("demo_failed",false): finish_demo()
	if diagnostics:
		if state.has("xy") and state.get("valid",false): samples += 1
		if now>=next_report or stage!=state.get("stage","") or recovery!=state.get("recovery",""):
			print("Camera tracker ",now," ",state.get("stage","")," samples=",samples," ",state.get("recovery",""))
			next_report = now+3000
			samples = 0
	if state.has("error"):
		fail(state.error)
		return
	if state.has("texture"):
		board = state.texture
		queue_redraw()
	if stage != state.stage:
		var previous := stage
		stage = state.stage
		last_eyes = -10000
		mouse_filter = MOUSE_FILTER_IGNORE if stage == "tracking" else MOUSE_FILTER_STOP
		if stage == "tracking":
			board = null
			queue_redraw()
			if previous == "refresh" or not state.status.is_empty():
				show_notice(state.status)
			if previous != "refresh":
				calibrated.emit()
	if stage != "tracking": return
	if recovery != state.get("recovery",""):
		recovery = state.get("recovery","")
		queue_redraw()
	var focused := window.has_focus() and window.visible
	var lost: bool = focused and state.get("screen_lost",false) and not state.valid
	if screen_hint != lost:
		screen_hint = lost
		queue_redraw()
	if not focused or not state.valid:
		if last_eyes >= 0:
			last_eyes = -10000
			queue_redraw()
	elif state.has("xy"):
		observe(state.xy,now)
	elif last_eyes >= 0 and now-last_eyes > Focus.STALE_MS:
		last_eyes = -10000
		queue_redraw()
	if notice and now >= notice_until:
		notice = ""
		queue_redraw()

func observe(xy: Vector2, now: int):
	location = xy
	last_eyes = now if Rect2(Vector2.ZERO,Vector2.ONE).has_point(xy) else -10000
	queue_redraw()

func show_notice(message: String):
	notice = message
	notice_until = Time.get_ticks_msec() + 1800
	queue_redraw()

func refresh_tracking(undo: bool):
	if mouse_mode or stage != "tracking": return
	last_eyes = -10000
	if undo:
		native_session.restore()
		show_notice("Original calibration restored")
	else:
		native_session.recenter()
		stage = "refresh"
		mouse_filter = MOUSE_FILTER_STOP

func unpin():
	if pinned:
		pinned = false
		last_eyes = -10000
		queue_redraw()

func _input(ev):
	if mouse_mode:
		# A modified click points without activating the target. This also
		# works for agents that can click a window but cannot park the cursor.
		if ev is InputEventMouseButton and ev.button_index == MOUSE_BUTTON_LEFT:
			if ev.pressed:
				unpin()
				pin_pressed = ev.alt_pressed and ev.shift_pressed
				if pin_pressed:
					pinned = true
					sample_mouse(ev.position,true,Time.get_ticks_msec())
			if pin_pressed:
				get_viewport().set_input_as_handled()
				if not ev.pressed: pin_pressed = false
		elif ev is InputEventKey and ev.pressed and ev.keycode == KEY_ESCAPE:
			unpin()
		return
	if stage == "tracking" or not ev is InputEventKey: return
	get_viewport().set_input_as_handled()
	if not ev.pressed or ev.echo: return
	if ev.keycode == KEY_ESCAPE:
		if stage == "refresh":
			native_session.cancel()
		else:
			stop()
	elif ev.keycode == KEY_SPACE and native_session:
		native_session.space()

func has_live_dot() -> bool:
	return stage == "tracking" and Time.get_ticks_msec()-last_eyes <= Focus.STALE_MS

func dot_position() -> Vector2:
	return location if mouse_mode else location*size

# Match FixedDots.swift and the scene camera detector in FixedRows.inc.
func draw_tracking_rows():
	var dark := get_theme_color("background", "Frisco").get_luminance() < 0.5
	var ink := Color(1, 1, 1, 0.06) if dark else Color(0, 0, 0, 0.10)
	var radius := minf(size.x, size.y) * (0.006 if dark else 0.0045)
	for x in [0.12, 0.30, 0.433, 0.531, 0.731, 0.88]:
		var center := Vector2(x, 0.024) * size
		draw_circle(center, radius, ink, true, -1, true)
		draw_circle(size - center, radius, ink, true, -1, true)

func _draw():
	if board and stage != "tracking":
		draw_texture_rect(board,Rect2(Vector2.ZERO,size),false)
	if stage == "error":
		draw_rect(Rect2(Vector2.ZERO,size),get_theme_color("background","Frisco"))
		draw_multiline_string(ThemeDB.fallback_font,Vector2(24,size.y/2),error+"\n\nEsc to close",HORIZONTAL_ALIGNMENT_CENTER,size.x-48,17,-1,get_theme_color("ink","Frisco"))
	if stage != "tracking": return
	if not mouse_mode:
		draw_tracking_rows()
	if recovery or notice or screen_hint:
		var message := recovery if recovery else notice
		if not message: message = "Face the screen. Keep its top edge in view."
		var font := ThemeDB.fallback_font
		var baseline := Vector2(0,ceilf(size.y*0.024)+28)
		var width := ceilf(font.get_string_size(message,HORIZONTAL_ALIGNMENT_LEFT,-1,14).x)
		draw_rect(Rect2((size.x-width)/2-8,baseline.y-17,width+16,24),get_theme_color("background","Frisco"))
		draw_string(font,baseline,message,HORIZONTAL_ALIGNMENT_CENTER,size.x,14,get_theme_color("ink","Frisco"))
	if has_live_dot() and Rect2(Vector2.ZERO,size).has_point(dot_position()):
		var extent := Vector2.ONE * get_theme_constant("pointer_diameter", "Frisco")
		draw_texture_rect(get_theme_icon("pointer_glow", "Frisco"), Rect2(dot_position()-extent/2, extent), false)

	if pinned:
		draw_arc(location,9,0,TAU,32,Color("b76736"),1.5,true)
	if demo_active and demo_marker:
		var font := ThemeDB.fallback_font
		var center := size * 0.5
		draw_rect(Rect2(center-Vector2(112,46),Vector2(224,92)),Color.BLACK)
		draw_rect(Rect2(center-Vector2(105,39),Vector2(210,78)),Color.WHITE)
		draw_string(font,center+Vector2(-100,8),"SYNC " + demo_marker,HORIZONTAL_ALIGNMENT_CENTER,200,24,Color.BLACK)
