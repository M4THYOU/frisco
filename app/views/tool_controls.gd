extends ScrollContainer

# A single state variable is shared by the pointer, keyboard and model. The
# strip only exists when an interface declares user controls.
var ui
var tab: String
var line := HFlowContainer.new()
var widgets := {}
var signature := []
var gesture := ""
var updating := false

func mount(workspace,id: String):
	ui=workspace
	tab=id
	vertical_scroll_mode=SCROLL_MODE_DISABLED
	horizontal_scroll_mode=SCROLL_MODE_AUTO
	add_theme_stylebox_override("panel",ui.surface(ui.BG))
	line.size_flags_horizontal=Control.SIZE_EXPAND_FILL
	line.add_theme_constant_override("h_separation",20)
	line.add_theme_constant_override("v_separation",2)
	line.size_flags_vertical=Control.SIZE_EXPAND_FILL
	add_child(line)

func update(tool: Dictionary):
	updating=true
	if signature!=tool.controls:
		signature=tool.controls.duplicate(true)
		widgets.clear()
		ui.clear_children(line)
		for c in tool.controls: add_widget(c,tool.state[c.id])
	for c in tool.controls:
		var value=tool.state[c.id]
		var item: Dictionary=widgets[c.id]
		var input=item.input
		if input is HSlider:
			if not gesture: input.set_value_no_signal(value)
			item.readout.text=caption(c,value)
			if item.has("play"): item.play.text="Pause" if ui.studio.playing.get(tab,{}).get("key")==c.id else "Play"
		elif input is CheckButton: input.set_pressed_no_signal(value)
		elif input is OptionButton: input.select(c.choices.find(value))
		elif not input.has_focus(): input.text=value
	updating=false

func caption(c: Dictionary,value) -> String:
	if c.get("ticks"): return str(c.ticks[clampi(value,0,c.ticks.size()-1)])
	return String.num(value,4).trim_suffix(".0")

func add_widget(c: Dictionary,value):
	var group:=HBoxContainer.new()
	group.add_theme_constant_override("separation",9)
	line.add_child(group)
	group.custom_minimum_size.y=38
	group.add_spacer(false).custom_minimum_size.x=9
	var name_: String=c.get("label",c.id)
	var title: Label=ui.label_at(group,name_,13,ui.INK,520)
	title.text_overrun_behavior=TextServer.OVERRUN_NO_TRIMMING
	var input
	var item:={}
	if c.has("choices"):
		input=OptionButton.new()
		for option in c.choices: input.add_item(str(option))
		input.item_selected.connect(func(i):send(c.id,c.choices[i]))
	elif value is bool:
		input=CheckButton.new()
		input.toggled.connect(func(v):send(c.id,v))
	elif value is String:
		input=LineEdit.new()
		input.custom_minimum_size.x=160
		input.max_length=512
		# Submitting a text filter blurs the field. Commit it only once.
		input.text_submitted.connect(func(_v):input.release_focus())
		input.focus_exited.connect(func():
			if not is_inside_tree() or not visible or not ui.tabs.tools.has(tab) or updating: return
			if ui.tabs.tools[tab].state.get(c.id)!=input.text: send(c.id,input.text))
	else:
		input=HSlider.new()
		input.custom_minimum_size.x=146
		input.step=c.get("step",1)
		input.max_value=c.max
		input.min_value=c.min
		input.max_value=c.max
		input.scrollable=false
		var rail: StyleBoxFlat=ui.surface(ui.LINE,2)
		rail.content_margin_top=2
		rail.content_margin_bottom=2
		input.add_theme_stylebox_override("slider",rail)
		var fill: StyleBoxFlat=ui.surface(&"accent",2)
		fill.content_margin_top=2
		fill.content_margin_bottom=2
		input.add_theme_stylebox_override("grabber_area",fill)
		input.add_theme_stylebox_override("grabber_area_highlight",fill)
		input.drag_started.connect(func(): gesture=str(Time.get_ticks_usec()))
		input.drag_ended.connect(func(_changed):gesture="")
		input.value_changed.connect(func(v):
			item.readout.text=caption(c,v)
			send(c.id,v))
	input.accessibility_name=name_
	input.tooltip_text=name_
	group.add_child(input)
	if input is HSlider:
		var number: Label=ui.label_at(group,"",13,ui.DIM,500)
		number.custom_minimum_size.x=61 if c.get("ticks") else 46
		item.readout=number
		if c.get("bind")=="through" or c.get("animate")==true:
			var play: Button=ui.action(group,"Play or pause "+name_,func():
				ui.studio.animate(tab,"" if ui.studio.playing.has(tab) else c.id))
			play.custom_minimum_size=Vector2(54,30)
			play.size_flags_vertical=Control.SIZE_SHRINK_CENTER
			item.play=play
	input.size_flags_vertical=Control.SIZE_SHRINK_CENTER
	item.input=input
	item.group=group
	widgets[c.id]=item

func height_for(width: float) -> float:
	var rows:=1
	var x:=0.0
	for entry in widgets.values():
		var w: float=entry.group.get_combined_minimum_size().x
		if x>0 and x+w>width:
			x=0
			rows+=1
		x+=w+20
	vertical_scroll_mode=SCROLL_MODE_AUTO if rows>3 else SCROLL_MODE_DISABLED
	return minf(3,rows)*40+14

func send(key: String,value):
	if updating or not is_inside_tree(): return
	ui.studio.playing.erase(tab)
	ui.studio.direct(tab,{"set":{key:value}},gesture)

func _process(_dt):
	if not visible: return
	var gaze=ui.gaze_view
	if not gaze or not gaze.has_live_dot() or ui.shade or ui.dock.covers(gaze.dot_position()) or not get_global_rect().has_point(gaze.dot_position()): return
	for key in widgets:
		var entry=widgets[key]
		if entry.group.get_global_rect().has_point(gaze.dot_position()):
			ui.studio.surface(tab).references.observe({"id":"control/"+key,"key":key,"label":entry.input.accessibility_name,"tag":"control"},gaze.last_eyes,gaze.get("mouse_mode")==true)
			return
