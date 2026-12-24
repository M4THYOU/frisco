extends Panel

enum Mode { RECENT, HISTORY }
const READ_MS := 9000
const FADE_MS := 1000
const STREAMING := -1
const InlineTrace = preload("res://views/inline_trace.gd")
var mode := Mode.RECENT
var ui
# Rebind only active rows when history is rebuilt. Their timestamps live on the messages.
var recent_rows: Array[Control] = []
var recent_opacity := 0.0
# The transparent "open history" surface must leave each active instruction's
# own stop control reachable, including while the composer is closed.
class OpenHistory extends Button:
	func _has_point(point: Vector2) -> bool:
		if not Rect2(Vector2.ZERO,size).has_point(point): return false
		for job in get_parent().ui.current.runs.values():
			var stop = job.indicator
			if is_instance_valid(stop) and stop.is_visible_in_tree() and stop.get_global_rect().has_point(global_position+point):
				return false
		return true

var pressed_reasoning: InlineTrace
var read_in_chat := OpenHistory.new()
var reading_edge := 0.0
var following_live := false
var ink_material := ShaderMaterial.new()
var wave := preload("res://views/dictation_wave.gd").new()
var handoff := preload("res://views/typing_ripple.gd").new()
var review_voice := false
var live_row: Panel
var clip := Control.new()
var feather := ShaderMaterial.new()
const SPEAKER_WIDTH := 42
const GAP := 12
const GUTTER := SPEAKER_WIDTH + GAP
var draft_author: Label
var words := RichTextLabel.new()
var backdrop := ShaderMaterial.new()

func mount(workspace):
	handoff.appearance = workspace.appearance
	ui = workspace
	add_to_group("chat_overlay")
	mouse_force_pass_scroll_events = false
	ui.transcript.reparent(self,false)
	ui.composer.reparent(self,false)
	backdrop.shader = preload("res://views/chat_backdrop.gdshader")
	feather.shader = preload("res://views/chat_feather.gdshader")
	soften(self)
	add_theme_stylebox_override("panel",wash(&"chat_wash"))
	soften(ui.composer)
	ui.composer.add_theme_stylebox_override("panel",wash(&"chat_entry"))
	for control in [ui.grip,ui.attach,ui.model,ui.globe,ui.mic]:
		control.hide()
	ui.editor.placeholder_text = "Message…"
	ui.editor.text_changed.connect(fit_draft)
	ui.messages.add_theme_constant_override("separation",12)
	ui.messages.size_flags_vertical = SIZE_EXPAND_FILL
	ui.messages.alignment = BoxContainer.ALIGNMENT_END
	ui.messages.minimum_size_changed.connect(schedule_layout)
	ink_material.shader = preload("res://views/chat_ink.gdshader")
	ui.transcript.get_v_scroll_bar().value_changed.connect(update_ink_fade.unbind(1))
	for state in ["normal","hover","pressed","focus"]:
		read_in_chat.add_theme_stylebox_override(state,StyleBoxEmpty.new())
	read_in_chat.flat = true
	read_in_chat.focus_mode = Control.FOCUS_NONE
	read_in_chat.accessibility_name = "Read in chat"
	read_in_chat.gui_input.connect(track_press)
	read_in_chat.pressed.connect(open_at_pointer)
	add_child(read_in_chat)
	add_child(wave)
	wave.mount(ui)
	add_child(handoff)
	handoff.hide()
	live_row = ui.panel(self,&"chat_recent",2)
	soften(live_row)
	# Clip scrolled text without cutting off the background's feather.
	live_row.add_child(clip)
	clip.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	clip.clip_contents = true
	live_row.hide()
	words.accessibility_name = "You, dictation draft"
	words.theme_type_variation = "UserMessage"
	words.scroll_active = false
	words.add_theme_font_override("normal_font",ui.face(14,530))
	words.add_theme_font_size_override("normal_font_size",14)
	words.add_theme_constant_override("line_separation",2)
	clip.add_child(words)
	draft_author = speaker(clip)
	apply_mode()

func wash(role: StringName) -> StyleBoxFlat:
	var style: StyleBoxFlat = ui.surface(role)
	for side in [SIDE_LEFT,SIDE_TOP,SIDE_RIGHT,SIDE_BOTTOM]:
		style.set_expand_margin(side,12)
	return style

func soften(control: Control):
	control.material = feather
	control.resized.connect(func(): control.set_instance_shader_parameter("panel_size",control.size))
	control.set_instance_shader_parameter("panel_size",control.size)

func track_press(event: InputEvent):
	if not (event is InputEventMouseButton and event.pressed): return
	# Hit-test before opening history, which moves the live rows.
	pressed_reasoning = null
	var point: Vector2 = read_in_chat.global_position + event.position
	for row in recent_rows:
		for child in body(row).get_children():
			if child is InlineTrace and child.disclosure.is_visible_in_tree() and child.disclosure.get_global_rect().has_point(point):
				pressed_reasoning = child
				return

func open_at_pointer():
	var trace := pressed_reasoning
	pressed_reasoning = null
	open()
	if not is_instance_valid(trace) or not trace.is_inside_tree(): return
	trace.disclosure.button_pressed = true
	# History restores its previous scroll offset over two frames.
	await get_tree().process_frame
	await get_tree().process_frame
	if mode==Mode.HISTORY and is_instance_valid(trace) and trace.is_inside_tree():
		ui.transcript.scroll_vertical += roundi(trace.disclosure.global_position.y - ui.transcript.global_position.y)

func open():
	if mode == Mode.RECENT:
		mode = Mode.HISTORY
		apply_mode()
		ui.layout()
		ui.restore_scroll(ui.current)
	if not ui.voice: ui.editor.grab_focus()

func close():
	review_voice = false
	if ui.voice: ui.voice.stop()
	ui.current.offset = -1 if ui.at_bottom() else ui.transcript.scroll_vertical
	mode = Mode.RECENT
	apply_mode()
	ui.layout()

func schedule_layout():
	if mode==Mode.RECENT and not recent_rows.is_empty():
		arrange.call_deferred()

func apply_mode():
	var opened := mode == Mode.HISTORY
	ui.transcript.focus_behavior_recursive = Control.FOCUS_BEHAVIOR_INHERITED if opened else Control.FOCUS_BEHAVIOR_DISABLED
	update_rows()
	live_row.add_theme_stylebox_override("panel",wash(ui.CLEAR if opened else &"chat_recent"))
	if ui.highlights.is_inside_tree(): ui.highlights.clear_focus()

func refresh_visibility():
	var history := mode==Mode.HISTORY
	ui.transcript.visible = history or not recent_rows.is_empty()
	read_in_chat.visible = not history and ui.transcript.visible
	visible = ui.transcript.visible or ui.voice != null

func begin_exchange(user: Dictionary, answer: Dictionary):
	user.submitted_at = Time.get_ticks_msec()
	user.shown_at = STREAMING
	answer.shown_at = STREAMING
	if mode==Mode.HISTORY and not user.get("detached_voice",false): close()

func finish_exchange(user: Dictionary, answer: Dictionary):
	# Active requests remain actionable. Once finished, only the reply gets
	# a fresh reading interval. An older prompt can go straight to its fade.
	var now := Time.get_ticks_msec()
	user.shown_at = maxi(user.submitted_at,now-READ_MS)
	user.erase("submitted_at")
	answer.shown_at = now
	if answer.has("project_source"):
		# The result is already visible on the site. Leave the confirmation
		# briefly, with the complete exchange still available in history.
		user.shown_at = now-READ_MS
		answer.shown_at = now-READ_MS+1200

func speaker(parent: Control) -> Label:
	var label: Label = ui.label_at(parent,"You",13,ui.INK,600)
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	label.custom_minimum_size = Vector2(SPEAKER_WIDTH,19)
	label.size_flags_vertical = SIZE_SHRINK_BEGIN
	label.theme_type_variation = "UserSpeaker"
	return label

func body(row: Control) -> VBoxContainer:
	return row.get_node("Turn/Body")

func bind_row(row: Control, message: Dictionary) -> VBoxContainer:
	if message.has("shown_at"):
		row.set_meta("shown_at",message.shown_at)
	var turn := HBoxContainer.new()
	turn.name = "Turn"
	turn.add_theme_constant_override("separation",GAP)
	row.add_child(turn)
	if message.user:
		var author := speaker(turn)
		author.material = ink_material
	else:
		var spacer := Control.new()
		spacer.custom_minimum_size.x = SPEAKER_WIDTH
		spacer.mouse_filter = MOUSE_FILTER_IGNORE
		turn.add_child(spacer)
	var content: VBoxContainer = ui.column(turn,5)
	content.name = "Body"
	return content

func opacity_for(start: int, now: int) -> float:
	if mode==Mode.HISTORY or start==STREAMING: return 1.0
	var remaining := clampf(1.0-float(now-start-READ_MS)/FADE_MS,0.0,1.0)
	return remaining*remaining

func update_rows():
	recent_rows.clear()
	for row in ui.messages.get_children():
		if mode==Mode.HISTORY or row.has_meta("shown_at"):
			recent_rows.append(row)
		else:
			row.hide()
	update_fades(Time.get_ticks_msec())
	refresh_visibility()

func update_fades(now: int):
	recent_opacity = 0.0
	for i in range(recent_rows.size()-1,-1,-1):
		var row := recent_rows[i]
		var alpha := opacity_for(row.get_meta("shown_at",0),now)
		# The trace is a sibling of the reply text. Never fade their shared parent.
		row.get_node("Turn").get_child(0).modulate.a = alpha
		for child in body(row).get_children():
			if child is InlineTrace:
				child.update_fades(now)
			else:
				child.modulate.a = alpha
		row.visible = alpha > 0
		if not row.visible: recent_rows.remove_at(i)
		recent_opacity = maxf(recent_opacity,alpha)
	self_modulate.a = surface_opacity()

func surface_opacity() -> float:
	var opacity := 1.0 if material==backdrop else 0.78
	return opacity if mode==Mode.HISTORY else opacity*recent_opacity

func update_ink_fade():
	var viewport_height := maxf(1,get_viewport_rect().size.y)
	var clipped := minf(28,ui.transcript.scroll_vertical) if mode==Mode.RECENT else 0.0
	ink_material.set_shader_parameter("top",ui.transcript.get_global_rect().position.y/viewport_height)
	ink_material.set_shader_parameter("depth",clipped/viewport_height)

func _process(delta: float):
	if not following_live: return
	update_fades(Time.get_ticks_msec())
	if recent_rows.is_empty():
		arrange()
		return
	var bar: VScrollBar = ui.transcript.get_v_scroll_bar()
	var bottom := maxf(0,bar.max_value-bar.page)
	if bar.value < bottom:
		bar.value = minf(bottom,bar.value+maxf(1,(bottom-bar.value)*(1-exp(-14*delta))))

# Keep the in-progress turn outside persistent history. Gemini may revise
# interim words, so replace the whole draft instead of appending events.
func measure_live_row(width: float) -> float:
	var draft: String = ui.editor.text if ui.voice else ""
	if words.text != draft: words.text = draft
	live_row.visible = not draft.is_empty()
	if not live_row.visible: return 0
	ui.place(draft_author,14,0,SPEAKER_WIDTH,19)
	words.size.x = width-28-GUTTER
	var total := words.get_content_height()
	var skipped := maxi(0,words.get_line_count()-4)
	var ink := 0.0
	for n in range(skipped,words.get_line_count()):
		ink = maxf(ink,words.get_line_width(n))
	# Let the unused right side dissolve, keeping contrast under every word.
	live_row.set_instance_shader_parameter("tail",maxf(14.0,width-14.0-GUTTER-ink))
	var offset := words.get_line_offset(skipped) if skipped else 0.0
	ui.place(words,14+GUTTER,0,width-28-GUTTER,total)
	# Scroll to the newest whole lines, preserving the full draft for review.
	words.position.y = -offset
	return total-offset

func fit_draft():
	if mode != Mode.HISTORY and not ui.voice: return
	var following: bool = ui.at_bottom()
	var previous: float = ui.transcript.size.y
	arrange()
	if mode == Mode.HISTORY and following and previous != ui.transcript.size.y:
		ui.current.offset = -1
		ui.restore_scroll(ui.current)

func arrange():
	refresh_visibility()
	handoff.visible = ui.voice != null and ui.send_after_dictation
	wave.visible = ui.voice != null and not handoff.visible
	var meter_height := 24.0 if handoff.visible else wave.ROW_HEIGHT
	var voice_height := meter_height if ui.voice else 0.0
	var edge := 16
	var bottom: float = ui.size.y - edge
	var available: float = ui.size.x
	var w := minf(520,available-2*edge)
	ui.composer.visible = mode==Mode.HISTORY and not ui.voice
	var draft_height := measure_live_row(w)
	if draft_height: voice_height += ceili(draft_height)+10
	var h := minf(bottom-64,clampf(ui.size.y*0.52,218,520))
	var opened := mode==Mode.HISTORY
	var live_height := 0.0
	var was_live := following_live
	following_live = not opened and not recent_rows.is_empty()
	if not following_live: reading_edge = 0.0
	set_process(following_live)
	if not opened:
		var ink: float = ui.messages.get_combined_minimum_size().y if following_live else 0.0
		live_height = minf(maxf(0,h-voice_height),ink+20) if following_live else 0.0
		# Prevent newly arriving text from growing up over an attended object.
		# Keep the limit for this burst so the log never chases someone's eyes.
		var eyes = ui.gaze_view
		if following_live and eyes and eyes.has_live_dot():
			var point: Vector2 = eyes.dot_position()-ui.global_position
			var desired_top := bottom-live_height-voice_height
			if point.x<w+edge+12 and point.y>desired_top-24 and (not was_live or point.y<position.y):
				reading_edge = maxf(reading_edge,point.y+24)
		if reading_edge:
			live_height = minf(live_height,maxf(44,bottom-reading_edge-voice_height))
		h = live_height+voice_height
	ui.place(self,edge,bottom-h,w if opened or following_live or draft_height else 250.0,h)
	ui.place(handoff,14,h-meter_height,24,19)
	var overlap: bool = ui.preview != null or get_global_rect().intersects(ui.canvas.get_global_rect())
	material = backdrop if overlap else feather
	self_modulate.a = surface_opacity()
	if not opened:
		ui.place(ui.transcript,14,10,w-28,live_height-20)
		update_ink_fade()
		ui.place(read_in_chat,0,0,w,live_height)
		ui.place(live_row,0,live_height+5,w,draft_height)
		ui.place(wave,0,h-wave.ROW_HEIGHT,250,wave.ROW_HEIGHT)
		return
	update_ink_fade()
	var files := 46 if ui.files_bar.visible else 0
	ui.place(wave,0,h-wave.ROW_HEIGHT,250,wave.ROW_HEIGHT)
	if ui.voice:
		ui.place(live_row,0,h-voice_height+5,w,draft_height)
		ui.place(ui.transcript,14,10,w-28,h-voice_height-20)
		return
	ui.editor.size.x = w-62
	var lines: int = clampi(ui.editor.get_total_visible_line_count(),1,5)
	var input_h: float = minf(ui.editor.get_line_height()*lines+16,h-files-80)
	var ch := input_h+files
	ui.place(ui.transcript,14,10,w-28,h-ch-20)
	ui.place(ui.composer,0,h-ch,w,ch)
	ui.place(ui.files_bar,14,4,w-28,44)
	ui.place(ui.editor,14,8+files,w-62,input_h-14)
	ui.place(ui.send,w-39,ch-36,32,32)

# Opening chat can cover a target that was explicitly held on the Canvas.
func blocks_gaze(gaze) -> bool:
	return not gaze.get("pinned") and covers(gaze.dot_position())

func covers(p: Vector2) -> bool:
	return visible and get_global_rect().has_point(p)
