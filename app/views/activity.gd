extends Control

# One peripheral signal, regardless of how many edits are running. No layout
# effect, hit target, status bar or attachment to any particular gaze target.
var active := false:
	set(value):
		if value==active: return
		active = value
		if active: show()
		set_process(true)
var strength := 0.0
var phase := 0.0

func _ready():
	mouse_filter = MOUSE_FILTER_IGNORE
	visible = active
	set_process(active)

func _process(dt: float):
	if not get_parent().appearance.reduced(): phase += dt
	strength = move_toward(strength,1.0 if active else 0.0,dt*4)
	if strength<=0:
		hide()
		set_process(false)
	queue_redraw()

func _draw():
	if size.x<20 or size.y<20: return
	var ink := get_theme_color("chat_active","Frisco")
	var pulse := strength*(0.86+0.14*sin(phase*2.6))
	for i in 10:
		ink.a = pulse*(0.34 if i==0 else 0.11*pow(1.0-i/10.0,2))
		draw_rect(Rect2(Vector2.ZERO,size).grow(-i-0.5),ink,false,1.0)
