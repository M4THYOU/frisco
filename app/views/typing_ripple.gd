extends Control

var elapsed := 0.0
var appearance

func _ready():
	custom_minimum_size = Vector2(24,19)
	mouse_filter = MOUSE_FILTER_IGNORE
	accessibility_name = "Typing"
	visibility_changed.connect(func(): set_process(is_visible_in_tree()))
	set_process(is_visible_in_tree())

func _process(delta: float):
	if appearance and appearance.reduced(): return
	elapsed += delta
	queue_redraw()

func _draw():
	var ink := get_theme_color("chat_indicator","Frisco")
	for i in 3:
		var phase := fposmod(elapsed-i*0.18,1.65)/1.65
		var lift := pow(sin(PI*minf(1.0,phase/0.52)),2)
		var color := ink
		color.a *= 0.46+0.49*lift
		draw_circle(Vector2(2.5+i*9,11-3*lift),2.5,color,true)
