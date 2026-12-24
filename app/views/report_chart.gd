extends Control

# Share a plain, exportable date/value format with the rest of the report.
# Older answers prefixed the number with a bar of block characters.
const Report = preload("res://project_report.gd")
const MONTHS = ["Jan","Feb","Mar","Apr","May","Jun","Jul","Aug","Sep","Oct","Nov","Dec"]
static var point := RegEx.create_from_string(r"^(\d{4}-\d\d-\d\d)$")
static var amount := RegEx.create_from_string(r"^(~?)([0-9]+(?:\.[0-9]+)?)\s*([a-zA-Z%/]+)?(?:\s|$)")
static var bars := RegEx.create_from_string(r"\x60?[█▓▇]+\x60?\s*")
var ui
var points: Array
var peak := 0
var selected := -1
var step := 1
var interval := 1.0

static func parse(block: Dictionary) -> Array:
	var rows := []
	for line in block.body.split("\n",false):
		if line.begins_with("Each bar scales") and "block" in line: continue
		var hit = Report.metric.search(line)
		if not hit: return []
		var date: String=hit.get_string(1).trim_suffix(":")
		if not point.search(date): return []
		var time := Time.get_unix_time_from_datetime_string(date)
		if Time.get_date_string_from_unix_time(time)!=date: return []
		var detail := bars.sub(hit.get_string(2),"")
		var number := amount.search(detail.replace("*",""))
		if not number: return []
		var unit := number.get_string(3)
		var value := number.get_string(2).to_float()
		if not is_finite(value) or value>1e12: return []
		if rows and (unit!=rows[0].unit or time<=rows.back().time): return []
		var short := "%s %d"%[MONTHS[int(date.substr(5,2))-1],int(date.right(2))]
		rows.append({"time":time,"date":date,"short":short,"unit":unit,"value":value,"detail":detail,
			"label":number.get_string().strip_edges()})
	return rows if rows.size()>=2 and rows.size()<=366 else []

func setup(workspace, rows: Array):
	ui=workspace
	points=rows
	step=rows[1].time-rows[0].time
	for i in rows.size():
		if rows[i].value>rows[peak].value: peak=i
		if i: step=mini(step,rows[i].time-rows[i-1].time)
	var rough := maxf(rows[peak].value,0.001)/4
	var base := pow(10,floor(log(rough)/log(10)))
	for multiple in [1,2,2.5,5,10]:
		interval=base*multiple
		if interval>=rough: break
	fit_height()
	ui.resized.connect(fit_height)
	mouse_filter=MOUSE_FILTER_PASS
	mouse_exited.connect(highlight.bind(-1))
	ui.appearance.mode_changed.connect(queue_redraw)
	accessibility_name="Peak %s on %s"%[rows[peak].label,rows[peak].date]

func fit_height():
	custom_minimum_size.y=clampf(ui.size.y-214,176,maxf(176,ui.size.y*0.42))
	queue_redraw()

func highlight(index: int):
	if selected==index: return
	selected=index
	queue_redraw()

func slot() -> float:
	return (size.x-68)*step/float(points.back().time-points[0].time+step)

func center(i: int) -> float:
	return 54+slot()*(0.5+float(points[i].time-points[0].time)/step)

func _gui_input(event):
	if event is InputEventMouseMotion:
		for i in points.size():
			if absf(event.position.x-center(i))<=slot()/2:
				highlight(i)
				return
		highlight(-1)

func _draw():
	if size.x<150: return
	var muted: Color=ui.appearance.color(ui.DIM)
	var accent: Color=ui.appearance.color(&"accent")
	var blue: Color=ui.appearance.color(&"chat_active")
	var font: Font=ui.face(12)
	var active := selected if selected>=0 else peak
	var current: Dictionary=points[active]
	var prefix := "Peak   " if active==peak else ""
	var period: String = ("week of " if step==604800 else "")+current.short+", "+current.date.left(4)
	var bottom := size.y-36
	var span := bottom-42
	draw_string(ui.face(15,580),Vector2(0,18),prefix+current.label+"   ·   "+period,HORIZONTAL_ALIGNMENT_LEFT,size.x,15,ui.appearance.color(ui.INK))
	var ticks := maxi(1,ceili(points[peak].value/interval))
	for n in ticks+1:
		var y := roundf(bottom-span*n/ticks)
		draw_line(Vector2(54,y),Vector2(size.x-14,y),ui.appearance.color(ui.LINE),1)
		draw_string(font,Vector2(0,y+4),str(n*interval).trim_suffix(".0"),HORIZONTAL_ALIGNMENT_RIGHT,44,12,muted)
	var last := -100.0
	var width := clampf(slot()*0.68,1,48)
	for i in points.size():
		var x := center(i)
		var h: float = span*points[i].value/(interval*ticks)
		var color := accent if i==peak else blue
		if i!=active and i!=peak: color.a=0.72 if selected<0 else 0.42
		draw_rect(Rect2(x-width/2,bottom-h,width,h),color)
		if x-last>=66 and x+25<size.x:
			draw_string(font,Vector2(x-26,bottom+23),points[i].short,HORIZONTAL_ALIGNMENT_CENTER,52,12,muted)
			last=x
