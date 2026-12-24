extends Button

var run
var elapsed := 0.0
var theme_settings

func mount(job, work):
	run = job
	job.indicator = self
	theme_settings = work.ui.appearance
	flat = true
	focus_mode = FOCUS_NONE
	mouse_default_cursor_shape = CURSOR_POINTING_HAND
	disabled = job.phase=="verifying"
	tooltip_text = "Checking the saved change" if disabled else "Stop this request"
	accessibility_name = tooltip_text
	for state in ["normal","hover","pressed","focus"]:
		add_theme_stylebox_override(state,StyleBoxEmpty.new())
	set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	offset_left = -22
	offset_bottom = 20
	pressed.connect(work.cancel.bind(run.id))

func _process(dt: float):
	if not theme_settings.reduced(): elapsed += dt
	if is_visible_in_tree(): queue_redraw()

func _draw():
	if not run: return
	var ink := get_theme_color("chat_active","Frisco")
	var center := size*0.5
	if run.phase=="verifying":
		draw_circle(center,3.0,ink,true,-1,true)
	elif is_hovered():
		draw_rect(Rect2(center-Vector2(3.5,3.5),Vector2(7,7)),ink)
	elif run.phase=="ready":
		draw_circle(center,3.0,ink,true,-1,true)
	elif run.phase=="waiting":
		draw_circle(center,4,ink,false,1.5,true)
	else:
		draw_arc(center,4.7,elapsed*4,elapsed*4+4.2,20,ink,1.6,true)
