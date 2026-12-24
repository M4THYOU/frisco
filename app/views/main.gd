extends "res://workspace.gd"

const ProjectStore = preload("res://project_store.gd")
var project := ProjectStore.new(self)
var project_menu := preload("res://views/projects.gd").new(self)
var canvas := preload("res://views/canvas.gd").new()
var looks:=preload("res://scene_look.gd").new()
var camera_feeds
var camera_revision := 0
var dock := preload("res://views/chat_overlay.gd").new()
var tabs := preload("res://canvas_tabs.gd").new()
var strip := preload("res://views/tab_strip.gd").new()
var page_surface
var readers := {}
var closing_helpers := {}
const FILE_TYPES := ["csv","tsv","txt","json","jsonl","ndjson","html","htm","xml","gpx","md","markdown","pdf","xlsx","xls","xlsm","ods"]
const LIVE_READERS := 2
var preview
var pages := preload("res://tool_pages.gd").new(self)
var studio := preload("res://tool_workspace.gd").new(self)
var extra_canvases := {}
var folder_views := {}
var divider := Control.new()
var resizing_panes := false
var last_url := ""
var opening_t := false
var send_after_dictation := false
var motion_layer := preload("res://views/canvas_motion.gd").new()
var activity := preload("res://views/activity.gd").new()
var protect_until := 0
var design := preload("res://project_design.gd").new(self)
var analysis := preload("res://file_analysis.gd").new(self)
var attention := preload("res://canvas_attention.gd").new(self)

func build_main():
	main = panel(self,BG)
	header = label_at(main,"",14,INK,570)
	rule = panel(main,LINE)
	gaze = action(main,"Eye tracking",toggle_gaze)
	image_at(gaze,"Eye",8,6.5,17,DIM)
	gaze_text = label_at(gaze,"Eye tracking",13,DIM)
	place(gaze_text,32,-1,100,30)
	options = icon_button(main,"Ellipsis","Conversation options",open_options)
	mark = image_at(main,"Mark",0,0,42)
	greeting = label_at(main,"What’s on your mind?",34,INK,540,true)
	greeting.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	transcript = scrollbox(main)
	messages = column(transcript,24)

func build_composer():
	composer = panel(main,CARD,18,LINE)
	editor = TextEdit.new()
	editor.accessibility_name = "Message"
	editor.placeholder_text = "Message Frisco…"
	editor.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	editor.caret_blink = true
	editor.add_theme_constant_override("line_spacing",4)
	style_editor(editor,15)
	composer.add_child(editor)
	editor.text_changed.connect(update_draft)
	grip = Control.new()
	grip.mouse_default_cursor_shape = CURSOR_VSIZE
	grip.tooltip_text = "Resize message box"
	grip.draw.connect(func():
		grip.draw_line(Vector2(4,11),Vector2(11,4),appearance.color(DIM),0.7,true)
		grip.draw_line(Vector2(8,11),Vector2(11,8),appearance.color(DIM),0.7,true))
	grip.gui_input.connect(resize_input)
	composer.add_child(grip)
	files_bar = ScrollContainer.new()
	files_bar.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	composer.add_child(files_bar)
	chips = HBoxContainer.new()
	files_bar.add_child(chips)
	attach = icon_button(composer,"Paperclip","Attach files or images",pick_files)
	model = action(composer,"Chat model",model_picker)
	place(label_at(model,"Models",12,DIM),8,0,90,30)
	image_at(model,"ChevronDown",98,8,14,DIM)
	globe = icon_button(composer,"Globe","Open local preview",service_notice.bind("Local preview"))
	mic = icon_button(composer,"Mic","Dictate",toggle_dictation)
	voice_label = label_at(composer,"",12,DIM)
	voice_label.hide()
	send = action(composer,"Send message",send_or_stop,CLEAR,16)
	send.add_theme_stylebox_override("hover",surface(&"send_hover",16))
	send.add_theme_stylebox_override("pressed",surface(&"send_pressed",16))
	image_at(send,"ArrowUp",7.5,7.5,17,&"chat_muted")
	send.hide()

func build_view():
	looks.ui=self
	add_child(looks)
	build_main()
	build_composer()
	project.prepare()
	main.add_child(canvas)
	canvas.mount(self)
	tabs.start(canvas.document)
	canvas.document = tabs.documents[tabs.active]
	canvas.render()
	if tabs.active!=tabs.FIRST or canvas.document.doc != preload("res://opening_conversation.gd").CANVAS:
		# Restored work starts with a fresh session, never unrelated fictional history.
		chats.front().messages.clear()
		chats.front().title = canvas.document.doc.title
	else:
		for msg in chats.front().messages.slice(-2): msg.tab_ids = [tabs.FIRST]
	project.restore()
	add_child(divider)
	divider.mouse_default_cursor_shape=CURSOR_HSIZE
	divider.hide()
	divider.gui_input.connect(resize_panes)
	divider.draw.connect(func():divider.draw_line(Vector2(4,0),Vector2(4,divider.size.y),appearance.color(LINE),1))
	add_child(motion_layer)
	add_child(activity)
	add_child(dock)
	dock.mount(self)
	editor.text_changed.connect(attention.protect_typing)
	header.hide()
	rule.hide()
	main.add_child(strip)
	main.move_child(strip,0)
	strip.mount(self)
	gaze_text.hide()
	gaze.tooltip_text = "Calibrate eye tracking glasses"
	options.tooltip_text = "More options"
	options.accessibility_name = options.tooltip_text
	var args := PackedStringArray() if ProjectStore.switching else OS.get_cmdline_user_args()
	ProjectStore.switching = false
	if mouse_gaze_default:
		looks.astra=false
		var index := args.find("--scene-photo")
		if index>=0 and index+1<args.size(): looks.load_photo.call_deferred(args[index+1])
	elif "--calibrate-glasses" in args:
		start_gaze.call_deferred(false)
	if project.restored: show_selected.call_deferred()
	if project.enabled: project.resume.call_deferred()
	if args.size()>1 and args[0]=="--project":
		design.open.call_deferred(args[1])
	elif args.size()>1 and args[0]=="--open":
		open_canvases.call_deferred(args.slice(1))
	elif "--preview" in args: select_tab.call_deferred(tabs.WEB)
	elif not project.restored and tabs.is_page(tabs.active): show_selected.call_deferred()

func camera_covers_canvas() -> bool:
	return camera_feeds!=null or looks.showing_preview()

func set_camera_feeds(show_feeds: bool):
	if mouse_gaze_default and show_feeds: return
	if show_feeds and looks.showing_preview(): looks.hide_preview()
	close_dialog()
	camera_revision += 1
	highlights.clear_focus()
	if not gaze_view or gaze_view.mouse_mode:
		looks.stop_tail()
		looks.release()
	if show_feeds and not camera_feeds:
		camera_feeds = preload("res://views/camera_feeds.gd").new()
		add_child(camera_feeds)
		move_child(camera_feeds,dock.get_index())
		camera_feeds.mount(self)
	elif not show_feeds and camera_feeds:
		remove_child(camera_feeds)
		camera_feeds.queue_free()
		camera_feeds = null

func model_from_preview():
	if not camera_feeds or looks.request_id: return
	var prompt:="Make a 3D model of what I’m looking at."
	var run=work.begin({"user":true,"body":prompt,"files":[],"parts":[{"text":prompt}]})
	work.make_model(run,"")

func start_gaze(use_mouse: bool):
	if not use_mouse:
		if camera_feeds: set_camera_feeds(false)
		looks.stop_tail()
		looks.release()
	super.start_gaze(use_mouse)

func toggle_gaze():
	if mouse_gaze_default: close_dialog()
	if camera_feeds: set_camera_feeds(false)
	super.toggle_gaze()

func toggle_demo_recording():
	close_dialog()
	if gaze_view and gaze_view.native_session:
		gaze_view.toggle_demo()
	else:
		note(dialog("Demo recording"),"Calibrate the glasses with the eye button first. Recording saves both eyes, the outward camera and gaze locally in Movies/Frisco.")

func open_options():
	var menu := dialog("","options")
	project_menu.actions(menu)
	row(menu,"Open files…","FileText",pick_canvases,false,13,"⌘ O")
	design.actions(menu)
	if pages.find_page(tabs.active): row(menu,"Separate tabs","FileText",page_action.bind([tabs.active]))
	if studio.split: row(menu,"Show this tab alone","FileText",single_tab)
	if tabs.tools.has(tabs.active):
		studio.menu(menu)
	elif tabs.folders.has(tabs.active):
		project_menu.folder_actions(menu,tabs.active)
	elif preview:
		if tabs.files.has(tabs.active):
			if preview.file_path.get_extension().to_lower() in ["htm","html"]:
				row(menu,"Make editable copy","Pencil",preview.fork)
			else:
				row(menu,"Copy view to Canvas","Pencil",preview.fork).disabled = not preview.viewer_ready or preview.loading
			row(menu,"Reload file","History",reload_file,false,13,"⌘ R")
			if preview.can_magnify():
				row(menu,"Zoom · %d%%" % preview.magnification,"",zoom_menu)
			row(menu,"Show in Finder","Folder",reveal_file)
		else:
			preview.add_actions(menu)
	else:
		studio.surface(tabs.active).add_actions(menu)
	panel(menu,LINE).custom_minimum_size.y = 1
	if mouse_gaze_default:
		row(menu,"Pause mouse gaze" if gaze_view else "Resume mouse gaze","Eye",toggle_gaze)
		row(menu,"Scan photo…","FileText",looks.settings)
	else:
		var recording: bool = gaze_view != null and gaze_view.demo_active
		var demo_button := row(menu,"Stop demo recording" if recording else "Start demo recording","Eye",toggle_demo_recording)
		demo_button.tooltip_text = "Both eyes, outward camera and gaze · Movies/Frisco"
		demo_button.disabled = gaze_view != null and (gaze_view.demo_marker != "" or gaze_view.stage != "tracking")
		row(menu,"Hide camera feeds" if camera_feeds else "Show camera feeds","Eye",set_camera_feeds.bind(not camera_feeds))
		row(menu,"Disable 10 s camera history" if looks.history_enabled else "Enable 10 s camera history","History",looks.toggle_history)
		row(menu,"3D scans…","Eye",looks.settings,false,13,"Astra" if looks.astra else "Local")
	row(menu,"Library","BookOpen",open_library)
	row(menu,"Export chat as Markdown","Share",export_chat)
	if project.enabled: row(menu,"Project settings…","Folder",project_menu.settings)
	row(menu,"Settings","Settings2",settings)

func submit():
	if editing >= 0 and editing < current.messages.size()-2 and not send.disabled:
		var items := dialog("Replace later messages?")
		note(items,"Sending this edit replaces the reply and all later messages in this conversation.")
		row(items,"Replace and send","Check",replace_and_send)
		row(items,"Keep editing","",close_dialog)
		return
	super.submit()

func replace_and_send():
	close_dialog()
	super.submit()

func service_notice(feature: String):
	if feature == "Local preview": select_tab(tabs.WEB)
	else: super.service_notice(feature)

func remember_scroll():
	if canvas.visible:
		var id=tabs.documents.find_key(canvas.document)
		if id!=null: tabs.scroll[id]=canvas.scroll_vertical
	for id in extra_canvases:
		if extra_canvases[id].visible: tabs.scroll[id]=extra_canvases[id].scroll_vertical

func create_surface():
	var surface = preload("res://views/preview.gd").new()
	if project.enabled and project.id!=ProjectStore.DEFAULT: surface.copy_path = project.directory+"/trail-notes-copy.json"
	add_child(surface)
	move_child(surface,divider.get_index())
	return surface

func collect_helper(pid: int, profile: DirAccess):
	# Chromium exits asynchronously after its socket closes. The workspace
	# outlives the pane and can reap that child without blocking a tab switch.
	# Hold the temporary directory through Chromium's final disk writes.
	closing_helpers[pid] = {"profile":profile,"deadline":Time.get_ticks_msec()+3500}
	set_process(true)

func reap_helpers():
	for pid in closing_helpers.keys():
		if not OS.is_process_running(pid):
			closing_helpers.erase(pid)
		elif Time.get_ticks_msec()>closing_helpers[pid].deadline:
			# Only a child we launched for a now-disconnected Canvas.
			# A crashed or suspended renderer must not outlive repeated tab swaps.
			OS.kill(pid)
			closing_helpers.erase(pid)

func _process(_dt):
	reap_helpers()
	studio.tick()
	if closing_helpers.is_empty() and studio.playing.is_empty(): set_process(false)

func _exit_tree():
	project.save()
	if current:
		for job in current.runs.values():
			job.stopped=true
			job.research.close(self)
			job.visual.stop()
			job.client.stop()
	analysis.shutdown()
	# All panes have disconnected. On app shutdown there is no next frame.
	# Give concurrent helpers a single bounded grace period for their last writes.
	var deadline := Time.get_ticks_msec()+500
	while closing_helpers and Time.get_ticks_msec()<deadline:
		reap_helpers()
		if closing_helpers: OS.delay_msec(10)

func discard_reader(id: String):
	if not readers.has(id): return
	var surface = readers[id]
	readers.erase(id)
	surface.hide()
	surface.queue_free()

func obtain_reader(id: String):
	if readers.has(id): return readers[id]
	# A displayed result may depend on a source and a lookup table.
	# Keep those workers warm so dragging a control never alternates
	# between booting two copies of Chromium on every sample.
	var keep:=studio.visible_ids().duplicate()
	for key in studio.visible_ids():
		if tabs.tools.has(key):
			for source in tabs.derived_from.get(key,[]):
				if source not in keep and keep.size()<4: keep.append(source)
	var capacity:=maxi(LIVE_READERS,keep.filter(func(key):return tabs.files.has(key) or tabs.is_page(key) or (tabs.tools.has(key) and tabs.tools[key].html)).size())
	for key in readers.keys():
		if readers.size()<capacity: break
		if key not in keep and not analysis.pins.has(key): discard_reader(key)
	var surface=create_surface()
	if tabs.tools.has(id):
		surface.authored_id=id
		surface.tool_id=id
		surface.artifact={"doc":studio.rendered[id]}
	elif tabs.is_page(id):
		surface.authored_id=id
		surface.artifact=tabs.documents[id]
	else:
		surface.file_path=tabs.files[id]
		surface.reader_state=tabs.reader_state[id]
		surface.magnification=tabs.magnification.get(id,100)
	readers[id]=surface
	return surface

func is_text(id: String) -> bool:
	return tabs.is_document(id) and not tabs.is_page(id)

func show_selected():
	# A copy or reload may be carrying the outgoing pane until first paint.
	if not motion_layer.fade: motion_layer.clear()
	canvas.references.reset()
	highlights.clear_focus()
	studio.clear_focus()
	var visible_ids:=studio.visible_ids()
	for view in folder_views.values(): view.hide()
	for surface in readers.values()+[page_surface]:
		if not is_instance_valid(surface): continue
		if surface.visible:
			surface.clear_mark()
			surface.references.reset()
			if surface.analysis_token: surface.command("analysis",{"kind":"suspend","token":surface.analysis_token,"epoch":surface.epoch})
		surface.hide()
	for scene in studio.scenes.values()+studio.strips.values(): scene.hide()
	for id in extra_canvases.keys():
		var secondary=extra_canvases[id]
		secondary.hide()
		secondary.status.queue_free()
		secondary.queue_free()
	extra_canvases.clear()
	preview=null
	var composition:=pages.find_page(tabs.active)
	if pages.web(composition):
		for key in composition.ids: studio.ensure_view(key)
		visible_ids=[composition.ids[0]]
	var starts:=[]
	var text_shown:=false
	for id in visible_ids:
		if tabs.folders.has(id):
			if not folder_views.has(id):
				var view := preload("res://views/folder_canvas.gd").new()
				folder_views[id] = view
				main.add_child(view)
				view.mount(self,id)
			folder_views[id].show()
			continue
		if tabs.tools.has(id):
			studio.ensure_view(id)
			if studio.scenes.has(id):
				studio.scenes[id].show()
				continue
			if not studio.rendered.has(id): continue
		if is_text(id):
			var paper=canvas
			if text_shown:
				paper=preload("res://views/canvas.gd").new()
				paper.document.path=""
				main.add_child(paper)
				paper.mount(self)
				extra_canvases[id]=paper
			text_shown=true
			paper.document=tabs.documents[id]
			paper.render()
			paper.show()
			restore_tab_scroll(id,paper)
			continue
		var surface
		if id==tabs.WEB:
			if not is_instance_valid(page_surface):
				page_surface=create_surface()
				if design.pending: design.pane=page_surface
				page_surface.title_changed.connect(page_title_changed)
				starts.append([page_surface,last_url])
			surface=page_surface
		else:
			if not readers.has(id): starts.append([obtain_reader(id),""])
			surface=readers[id]
			readers.erase(id)
			readers[id]=surface
		if id==tabs.active or pages.web(composition): preview=surface
		surface.show()
		if voice: surface.hold_motion(true)
	canvas.visible=text_shown
	layout()
	for pair in starts: pair[0].start(pair[1])
	if dock.mode==dock.Mode.HISTORY and not voice and not shade: editor.grab_focus()

func restore_tab_scroll(id: String,paper):
	await get_tree().process_frame
	await get_tree().process_frame
	if is_instance_valid(paper) and paper.document==tabs.documents.get(id): paper.scroll_vertical=tabs.scroll.get(id,0)

func single_tab():
	close_dialog()
	studio.arrange([tabs.active])

func split_with(id: String):
	close_dialog()
	studio.arrange([tabs.active,id])

func resize_panes(event):
	if event is InputEventMouseButton and event.button_index==1:
		resizing_panes=event.pressed
	if resizing_panes and event is InputEventMouseMotion:
		studio.ratio=clampf(get_local_mouse_position().x/maxf(size.x,1),0.2,0.8)
		layout()

func select_tab(id: String, carry_source := false):
	if gaze_view and gaze_view.get("pinned"): gaze_view.unpin()
	if shade: close_dialog()
	reveal_tab(id,carry_source)

# Completed artifacts can switch the Canvas underneath an open dialog.
func reveal_tab(id: String, carry_source := false):
	if id==tabs.active: return
	if carry_source: motion_layer.capture(true)
	else: motion_layer.clear()
	remember_scroll()
	studio.navigation+=1
	if id not in studio.split: studio.split=[]
	if id in tabs.closed:
		for key in pages.find_page(id).get("ids",[]):
			tabs.select(key)
	tabs.select(id)
	show_selected()

func new_tab():
	select_tab(tabs.add())

func close_tab(id: String, whole_page:=true):
	var group:=pages.find_page(id)
	if group and whole_page:
		for key in group.ids:
			close_member(key)
		show_selected()
		return
	pages.detach(id)
	close_member(id)
	show_selected()

func close_member(id: String):
	if id==tabs.active: motion_layer.clear()
	if shade: close_dialog()
	remember_scroll()
	studio.navigation+=1
	if id in studio.split: studio.split=[]
	if tabs.tools.has(id): studio.forget(id)
	if id==tabs.WEB: design.pending = false
	if id==tabs.WEB and page_surface:
		last_url = page_surface.url if design.pane!=page_surface and not page_surface.url.begins_with(page_surface.example) else ""
		page_surface.hide()
		page_surface.queue_free()
		page_surface = null
	if folder_views.has(id):
		folder_views[id].hide()
		folder_views[id].queue_free()
		folder_views.erase(id)
	discard_reader(id)
	tabs.close(id)

func reopen_tab():
	if tabs.closed: select_tab(tabs.closed.back())

func reorder_tab(id: String, index: int):
	tabs.move(id,index)
	select_tab(id)
	layout()

func rename_tab(id: String):
	var items := dialog("Rename tab")
	var input := field(items,"Tab title")
	input.max_length = 180
	input.text = pages.title(id)
	input.select_all()
	var rename := func():
		if not input.text.strip_edges(): return
		var group:=pages.find_page(id)
		if group:
			var op:=group.duplicate(true)
			op.op="merge"
			op.targets=op.ids
			op.erase("ids")
			op.title=input.text.strip_edges()
			var plan=preload("res://tool_plan.gd").new(self)
			var issue: String=await plan.stage([op])
			if issue: note(items,issue); return
			studio.publish(plan)
		elif tabs.tools.has(id): studio.direct(id,{"title":input.text.strip_edges()})
		else: tabs.documents[id].rename(input.text)
		close_dialog()
		layout()
	row(items,"Rename","Check",rename)
	input.text_submitted.connect(rename.unbind(1))

func page_action(ids: Array):
	close_dialog()
	var plan=preload("res://tool_plan.gd").new(self)
	var op: Dictionary={"op":"unmerge","target":ids[0]}
	if ids.size()>1:
		op={"op":"merge","targets":ids,"title":(pages.title(ids[0])+" + "+pages.title(ids[1])).left(180)}
	var issue: String=await plan.stage([op])
	if issue: note(dialog("Page layout"),issue)
	else: studio.publish(plan)

func tab_menu(id: String):
	var items := dialog(pages.title(id).left(40))
	if tabs.folders.has(id): project_menu.folder_actions(items,id)
	if is_text(id): preload("res://project_report.gd").actions(self,items,id)
	if pages.anchor(id)!=pages.anchor(tabs.active): row(items,"Merge into current tab","FileText",page_action.bind([pages.anchor(tabs.active),id]))
	if pages.find_page(id): row(items,"Separate tabs","FileText",page_action.bind([id]))
	if id in studio.split: row(items,"Show this tab alone","FileText",func():close_dialog();studio.arrange([id]))
	if pages.find_page(id) or tabs.is_document(id) or tabs.tools.has(id): row(items,"Rename tab","Pencil",rename_tab.bind(id))
	row(items,"Close tab","X",close_tab.bind(id))
	if tabs.closed: row(items,"Reopen closed tab","History",reopen_tab)

func show_tabs():
	var items := dialog("Tabs")
	row(items,"Open files…","Folder",pick_canvases,false,13,"⌘ O")
	var list := results(items)
	for id in pages.rail():
		row(list,pages.title(id),tab_icon(id),select_tab.bind(id),id==pages.anchor(tabs.active))
	if tabs.closed:
		var caption := label_at(list,"Recently closed",12,DIM,530)
		caption.custom_minimum_size.y = 28
		for id in range(tabs.closed.size()-1,-1,-1):
			var key: String = tabs.closed[id]
			if pages.anchor(key)==key: row(list,pages.title(key),"History",select_tab.bind(key))

func tab_icon(id: String) -> String:
	if tabs.folders.has(id): return "Folder"
	return "Globe" if id==tabs.WEB or tabs.is_page(id) else "FileText"

func page_title_changed(value: String):
	if value==tabs.page_title: return
	tabs.page_title = value
	strip.arrange(size.x)

func tab_shortcut(event: InputEventKey) -> bool:
	var rail:=pages.rail()
	var offset := 0
	if event.ctrl_pressed and event.keycode==KEY_TAB:
		offset = -1 if event.shift_pressed else 1
	elif event.is_command_or_control_pressed():
		match event.keycode:
			KEY_N:
				if not project.enabled or event.shift_pressed: return false
				project.switch_to.call_deferred()
			KEY_O:
				if event.shift_pressed: project_menu.choose()
				else: pick_canvases()
			KEY_T:
				if event.shift_pressed: reopen_tab()
			KEY_W: close_tab(tabs.active)
			KEY_BRACKETLEFT,KEY_BRACKETRIGHT:
				if not event.shift_pressed: return false
				offset = -1 if event.keycode==KEY_BRACKETLEFT else 1
			_:
				if event.keycode<KEY_1 or event.keycode>KEY_9: return false
				var index := rail.size()-1 if event.keycode==KEY_9 else event.keycode-KEY_1
				if index<rail.size(): select_tab(rail[index])
	else: return false
	if offset: select_tab(rail[posmod(rail.find(pages.anchor(tabs.active))+offset,rail.size())])
	return true

func layout():
	if not current: return
	var width := size.x
	place(main,0,0,width,size.y)
	place(activity,0,52,width,size.y-52)
	place(motion_layer,0,52,width,size.y-52)
	strip.arrange(width)
	var ids:=studio.visible_ids()
	var boundary:=roundf(width*studio.ratio)
	var group:=pages.find_page(tabs.active)
	pages.layout(group,Rect2(0,52,width,size.y-52))
	var unified:=pages.web(group)
	divider.visible=ids.size()==2 and not group
	if divider.visible: place(divider,boundary-4,52,9,size.y-52)
	canvas.visible=false
	canvas.status.hide()
	var header_y:=52
	if unified:
		for key in ids:
			if not studio.strips.has(key): continue
			var bar=studio.strips[key]
			bar.visible=not tabs.tools[key].controls.is_empty()
			if bar.visible:
				var high: float=bar.height_for(width)
				place(bar,0,header_y,width,high)
				header_y+=int(high)
		ids=[ids[0]]
		pages.rects={ids[0]:Rect2(0,52,width,size.y-52)}
	for id in ids:
		var x: float=0.0 if id==ids[0] else boundary+1
		var w: float=boundary if ids.size()==2 and id==ids[0] else width-x
		var top:=header_y
		var bottom:=size.y
		if group and not unified:
			var box: Rect2=pages.rects[id]
			x=box.position.x
			w=box.size.x
			top=int(box.position.y)
			bottom=box.end.y
		if not unified and studio.strips.has(id):
			var controls=studio.strips[id]
			controls.visible=not tabs.tools[id].controls.is_empty()
			if controls.visible:
				var height: float=controls.height_for(w)
				place(controls,x,top,w,height)
				top+=int(height)
		if tabs.folders.has(id):
			if folder_views.has(id): place(folder_views[id],x,top,w,maxf(1,bottom-top))
		elif is_text(id):
			var paper=extra_canvases.get(id,canvas)
			if paper.document!=tabs.documents.get(id): continue
			paper.show()
			paper.arrange(w,bottom-top+52,x)
			paper.position.y+=top-52
			paper.status.position.y+=top-52
			paper.refresh()
		else:
			var surface=studio.surface(id)
			if is_instance_valid(surface) and surface!=canvas:
				place(surface,x,top,w,maxf(1,bottom-top))
				surface.arrange()
	dock.arrange()
	if shade: position_dialog()

func _input(event: InputEvent):
	if event is InputEventMouseButton and event.pressed and not camera_covers_canvas() and (studio.split or pages.rects) and event.position.y>=52 and not shade and not dock.covers(event.position) and not (divider.visible and divider.get_global_rect().has_point(event.position)):
		var id: String=pages.at(event.position) if pages.rects else studio.split[0 if event.position.x<size.x*studio.ratio else 1]
		if id!=tabs.active:
			studio.navigation+=1
			tabs.select(id)
			preview=page_surface if id==tabs.WEB else readers.get(id)
			strip.arrange(size.x)
	# Ignore repeats of the opening key, but let the next T type normally.
	if event is InputEventKey and event.keycode == KEY_T:
		if event.echo and opening_t:
			get_viewport().set_input_as_handled()
			return
		opening_t = false
	if event is InputEventKey and event.pressed and not event.echo and not shade and (not gaze_view or gaze_view.stage == "tracking"):
		if event.is_command_or_control_pressed() and event.shift_pressed and event.keycode==KEY_M:
			model_picker()
			get_viewport().set_input_as_handled()
			return
		if event.is_command_or_control_pressed() and event.keycode==KEY_Z and tabs.tools.has(tabs.active) and dock.mode==dock.Mode.RECENT and not voice and not get_viewport().gui_get_focus_owner() is LineEdit:
			if preview and preview.page.has_focus():
				preview.command("edit",{"command":"redo" if event.shift_pressed else "undo","tool":true})
			else: studio.travel(1 if event.shift_pressed else -1)
			get_viewport().set_input_as_handled()
			return
		if tab_shortcut(event):
			get_viewport().set_input_as_handled()
			return
		if voice and event.keycode in [KEY_ENTER,KEY_KP_ENTER] and event.get_modifiers_mask()==0 and not editor.has_ime_text():
			get_viewport().set_input_as_handled()
			looks.pin(voice,true)
			send_after_dictation = true
			dock.arrange()
			voice.stop()
			return
		var focused := get_viewport().gui_get_focus_owner()
		if event.keycode == KEY_T and event.get_modifiers_mask() == 0 and dock.mode == dock.Mode.RECENT:
			if not (focused is LineEdit or focused is TextEdit or (preview and preview.page.has_focus())):
				opening_t = true
				dock.open()
				get_viewport().set_input_as_handled()
				return
		if event.is_command_or_control_pressed() and event.shift_pressed and event.keycode==KEY_D:
			if not mic.disabled: toggle_dictation()
			get_viewport().set_input_as_handled()
			return
		if event.is_command_or_control_pressed() and event.keycode==KEY_J:
			if dock.mode == dock.Mode.RECENT: dock.open()
			else: dock.close()
			get_viewport().set_input_as_handled()
			return
		if event.keycode == KEY_ESCAPE and (voice or dock.mode != dock.Mode.RECENT) and not editor.has_ime_text():
			send_after_dictation = false
			dock.close()
			get_viewport().set_input_as_handled()
			return
		if event.keycode==KEY_ESCAPE and looks.showing_preview():
			looks.hide_preview()
			get_viewport().set_input_as_handled()
			return
		if event.keycode==KEY_ESCAPE and camera_feeds:
			set_camera_feeds(false)
			get_viewport().set_input_as_handled()
			return
		if event.keycode==KEY_ENTER and dock.mode==dock.Mode.RECENT and not get_viewport().gui_get_focus_owner():
			dock.open()
			get_viewport().set_input_as_handled()
			return
	if preview and not camera_covers_canvas() and not shade and (not gaze_view or gaze_view.stage == "tracking"):
		if preview.shortcut(event):
			get_viewport().set_input_as_handled()
			return
	super._input(event)

func voice_project() -> Dictionary:
	if preview and tabs.is_page(tabs.active) and preview==readers.get(tabs.active):
		return {"surface":preview.get_instance_id(),"epoch":preview.epoch,"origin":tabs.active}
	if preview and tabs.files.has(tabs.active) and preview==readers.get(tabs.active) and preview.analysis_token:
		return {"surface":preview.get_instance_id(),"epoch":preview.epoch,"origin":tabs.active,"sheet":preview.analysis_token}
	if not design.active() or preview!=design.pane: return {}
	return {"surface":preview.get_instance_id(),"epoch":preview.epoch,"url":preview.url}

# The microphone has already closed. Keep its socket alive to collect the
# final words, freezing the target independently of the next recording.
func detach_voice(session):
	var speech: Dictionary=attention.speech
	var origin: String=session.project.get("origin",tabs.WEB)
	session.detached={"user":true,"files":[],"origin":origin,"detached_voice":true,
		"generation":tabs.revision(origin)[0],"gaze_binding":speech.get("binding",attention.binding()),
		"voice_timing":speech.get("timing",[]),"voice_at":speech.get("sample_at",0),
		"gaze_candidates":speech.get("candidates",[]).duplicate(true)}
	send_after_dictation=false
	voice=null
	voice_chat=null
	current.draft=""
	editor.clear()

func send_detached(session,error: String):
	var question: Dictionary=session.detached
	question.body=session.draft.strip_edges()
	question.parts=[{"text":question.body}]
	if not error and not question.body:
		return
	if session.project!=voice_project() or question.gaze_binding.surface!=session.project.surface or question.gaze_binding.epoch!=session.project.epoch:
		error="Project changed. Repeat the instruction on the intended page."
	if error:
		work.finish(work.begin(question),error)
	else:
		looks.submitted(session)
		work.send(question)

func toggle_dictation():
	var previous=voice
	if voice:
		if not (voice.stopping and send_after_dictation and voice.project and voice.project==voice_project() and not current.files and editing<0):
			looks.pin(voice)
			voice.stop()
			return
		detach_voice(voice)
	super.toggle_dictation()
	if not voice: return
	var session=voice
	session.previous=previous
	session.project=voice_project()
	if previous:
		get_window().focus_exited.connect(session.stop, CONNECT_ONE_SHOT)
	dock.review_voice = dock.mode == dock.Mode.RECENT
	attention.start(voice_prefix)
	# Recover the last stable target before dropping the outgoing pixels.
	motion_layer.clear()
	looks.start_voice()
	voice.level.connect(looks.hear)
	voice.level.connect(attention.sample)
	dock.wave.listen(voice)
	voice.transcript.connect(func(words):
		if session!=voice:
			return
		looks.words(words)
		attention.words(words)
		dock.fit_draft())
	var chat := current
	voice.finished.connect(func(error):
		if session.detached:
			send_detached(session,error)
			return
		attention.release_motion()
		protect_until = Time.get_ticks_msec()+180
		if not error and current==chat and session.draft.strip_edges():
			looks.submitted(session)
		else:
			looks.discard(session.scene_look)
		var should_send := send_after_dictation
		send_after_dictation = false
		dock.arrange()
		if should_send and session.project and session.project!=voice_project():
			should_send=false
			dock.review_voice=true
		if should_send and not error and current==chat and not shade:
			dock.review_voice = false
			if not editor.text.strip_edges().is_empty():
				submit()
				return
		if dock.review_voice and editor.text != voice_prefix and not shade:
			dock.open()
		elif dock.mode==dock.Mode.HISTORY and not shade:
			editor.grab_focus()
		dock.review_voice = false)

func message_content(group: VBoxContainer, msg: Dictionary) -> VBoxContainer:
	return dock.bind_row(group,msg)

func make_trace():
	return preload("res://views/inline_trace.gd").new(self)

# A separate caret keeps selection, copying and the provider text untouched.
class StreamCaret extends ColorRect:
	func _process(_dt: float):
		var reply := get_parent() as RichTextLabel
		var line := reply.get_line_count()-1
		if line<0 or not reply.is_visible_in_tree(): return
		position = Vector2(minf(reply.size.x-2,reply.get_line_width(line)+1),reply.get_line_offset(line)+1)

func pending_reply(content: Control, text: RichTextLabel, msg: Dictionary):
	var caret := StreamCaret.new()
	caret.size = Vector2(2,15)
	caret.material = dock.ink_material
	caret.mouse_filter = Control.MOUSE_FILTER_IGNORE
	appearance.paint("chat_active",caret.set_color)
	text.add_child(caret)
	text.text = msg.get("preview","")
	if text.text: return
	var ripple := preload("res://views/typing_ripple.gd").new()
	ripple.appearance = appearance
	content.add_child(ripple)
	current.runs[msg.run].ripple = ripple
	text.hide()
	# If every status has aged out, keep the pending request visible.
	var trace := content.get_child(0)
	ripple.visible = not trace.visible
	trace.visibility_changed.connect(func():
		ripple.visible = not trace.visible and not text.visible)

func style_message(text: RichTextLabel, msg: Dictionary):
	text.material = dock.ink_material
	text.add_theme_font_override("normal_font",face(14,530 if msg.user else 400))
	text.add_theme_font_size_override("normal_font_size",14)
	text.add_theme_constant_override("line_separation",2)
	text.accessibility_name = "You" if msg.user else "Frisco"
	text.theme_type_variation = "UserMessage" if msg.user else "AssistantMessage"

func finish_message(_group: VBoxContainer, text: RichTextLabel, msg: Dictionary, i: int):
	if msg.user: text.get_parent().move_child(text,0)
	elif msg.get("project_links"): preload("res://project_tools.gd").link_sources(self,text,msg)
	else:
		var urls := preload("res://web_research.gd").citations(msg)
		preload("res://views/answer_text.gd").render(self,text,msg.body,urls)
		if urls:
			text.meta_clicked.connect(func(key):
				if urls.has(key): OS.shell_open(urls[key]))
	if not msg.user and (msg.has("report_tab") or (msg.get("project_links") and preload("res://project_report.gd").substantial(msg.body))):
		var button := row(text.get_parent(),"Open in Canvas","FileText",preload("res://project_report.gd").open.bind(self,msg))
		button.material=dock.ink_material
		text.get_parent().move_child(button,text.get_index())
	text.context_menu_enabled = true
	var menu := text.get_menu()
	menu.add_separator()
	menu.add_item("Copy message",100)
	if msg.user and msg.has("gaze_debug"):
		menu.add_item("Copy gaze diagnostics",106)
	if msg.has("reversible") or msg.has("tool_change"):
		# Recheck when opening, since navigating and undo can happen while
		# the transcript stays mounted. Don't compute every old inverse on render.
		menu.about_to_popup.connect(func():
			var index := menu.get_item_index(105)
			if can_revert(msg):
				if index<0: menu.add_item("Undo this change",105)
			elif index>=0: menu.remove_item(index))
	if msg.has("trace"):
		var usage := str(msg.trace.model)
		if msg.trace.reasoning_tokens>0: usage += " · %d reasoning tokens" % int(msg.trace.reasoning_tokens)
		menu.add_item(usage,102)
		menu.set_item_disabled(menu.get_item_index(102),true)
	var run = current.runs.get(msg.get("run"))
	if msg.user and run:
		menu.add_item("Stop this request",104)
		var stop := preload("res://views/run_indicator.gd").new()
		text.add_child(stop)
		stop.mount(run,work)
		text.add_theme_stylebox_override("normal",active_text_style())
	elif msg.user:
		menu.add_item("Edit message",101)
		menu.about_to_popup.connect(func():
			menu.set_item_disabled(menu.get_item_index(101),not current.runs.is_empty()))
	elif not run and msg.has("run") and not msg.has("control"):
		var choices := PopupMenu.new()
		for provider in models.MODELS: choices.add_item(provider)
		choices.index_pressed.connect(func(index: int): work.retry.call_deferred(msg.run,models.MODELS.keys()[index]))
		menu.add_submenu_node_item("Try with…",choices)
	menu.id_pressed.connect(func(id: int):
		if id==100: DisplayServer.clipboard_set(msg.body)
		if id==106 and msg.has("gaze_debug"): DisplayServer.clipboard_set(JSON.stringify(msg.gaze_debug,"  "))
		if id==101 and not current.runs: edit_message(i)
		if id==104: work.cancel(msg.run)
		if id==105: revert(msg))

func can_revert(msg: Dictionary) -> bool:
	if msg.has("tool_change"): return studio.revert_index(msg.run)>=0
	if msg.reversible!=tabs.active: return false
	if tabs.active==tabs.WEB:
		return page_surface and page_surface.owns_page() and not page_surface.copy.inverse(msg.run).is_empty()
	return tabs.is_document(tabs.active) and not tabs.documents[tabs.active].inverse(msg.run).is_empty()

func revert(msg: Dictionary):
	if not can_revert(msg): return
	if msg.has("tool_change"):
		studio.travel(-1,studio.revert_index(msg.run))
		return
	var document = page_surface.copy if tabs.active==tabs.WEB else tabs.documents[tabs.active]
	var inverse: Dictionary = document.inverse(msg.run)
	if tabs.active==tabs.WEB:
		var error: String = document.save_change(inverse.value,-1,0,inverse.keys)
		if error: note(dialog("Undo"),error)
		else: page_surface.refresh_copy()
	else:
		if not preview: motion_layer.capture()
		document.commit(inverse.value,0,inverse.keys)
		if preview and not tabs.is_page(tabs.active):
			discard_reader(tabs.active)
			show_selected()
		elif preview: preview.refresh_art()
		else: studio.surface(tabs.active).render()
	layout()
	render_messages()

func active_text_style() -> StyleBoxEmpty:
	var style := StyleBoxEmpty.new()
	style.content_margin_right = 26
	return style

func update_transcript():
	# A parallel stream can finish anywhere in the transcript. Preserve
	# unchanged rows, their selection, and their independent fade clocks.
	while messages.get_child_count()>current.messages.size():
		retire_row(messages.get_child(-1))
	var empty := current.messages.is_empty()
	mark.visible = empty
	greeting.visible = empty
	transcript.visible = not empty
	for i in current.messages.size():
		var msg := current.messages[i]
		var run = current.runs.get(msg.get("run"))
		var state := [run.client.get_instance_id(),run.phase] if run else []
		if i<messages.get_child_count():
			var old := messages.get_child(i)
			if is_same(old.get_meta("message",{}),msg) and old.get_meta("state",[])==state:
				if msg.has("shown_at"): old.set_meta("shown_at",msg.shown_at)
				continue
			retire_row(old)
		var group := column(messages,4)
		messages.move_child(group,i)
		group.set_meta("message",msg)
		group.set_meta("state",state)
		var content := message_content(group,msg)
		if msg.get("updated",false):
			var receipt := label_at(content,"Canvas updated",12,DIM,540)
			receipt.theme_type_variation = "AccentLabel"
		if msg.has("trace"):
			var trace_view = make_trace()
			content.add_child(trace_view)
			trace_view.configure(msg)
			if run: run.client.trace_changed.connect(trace_view.refresh)
		for file in msg.files:
			row(content,file.get_file(),"Paperclip",inspect_file.bind(file))
		var text := RichTextLabel.new()
		text.text = msg.body
		style_message(text,msg)
		text.selection_enabled = true
		text.fit_content = true
		text.scroll_active = false
		content.add_child(text)
		if run and not msg.user:
			run.text = text
			if not msg.body:
				pending_reply(content,text,msg)
			continue
		if msg.has("error"):
			note(content,msg.error)
			if msg.has("run"):
				var actions := HBoxContainer.new()
				content.add_child(actions)
				for item in [row(actions,"Retry","History",work.retry.bind(msg.run)),row(actions,"Try with…","",retry_picker.bind(msg.run))]:
					item.custom_minimum_size.x = 108
		finish_message(group,text,msg,i)
	restore_scroll(current)

func retire_row(group: Node):
	messages.remove_child(group)
	group.queue_free()

func render_messages():
	activity.active = not current.runs.is_empty()
	update_transcript()
	mark.hide()
	greeting.hide()
	dock.update_rows()
	dock.arrange()
	canvas.refresh()
	if not canvas.visible: canvas.status.hide()

func restore_scroll(chat: Chat):
	if dock.mode!=dock.Mode.HISTORY: return
	await super.restore_scroll(chat)

func pick_canvases():
	close_dialog()
	var patterns := PackedStringArray()
	for ext in FILE_TYPES: patterns.append("*."+ext)
	DisplayServer.file_dialog_show("Open in Canvas","","",false,DisplayServer.FILE_DIALOG_MODE_OPEN_FILES,
		[",".join(patterns)+";Data files and documents"],func(ok,paths,_filter):
			if ok: open_canvases(paths))

func local_path(path: String) -> String:
	if not path.is_absolute_path(): path = OS.get_environment("PWD").path_join(path)
	return ProjectSettings.globalize_path(path).simplify_path()

func open_canvases(paths: PackedStringArray):
	close_dialog()
	var first := ""
	var missing := PackedStringArray()
	for path in paths:
		if path.get_extension().to_lower() not in FILE_TYPES or not FileAccess.file_exists(path):
			missing.append(path.get_file())
			continue
		if project.enabled: project.suggest(path.get_file().get_basename())
		var id: String = tabs.open_file(local_path(path))
		if not library.has(path): library.append(path)
		if not first: first = id
	if first:
		if tabs.active==first:
			tabs.save()
			layout()
		else:
			select_tab(first)
	if missing:
		note(dialog("Couldn’t open files"),"Check the file type and location of "+", ".join(missing)+".")

func reload_file():
	close_dialog()
	motion_layer.capture(true)
	discard_reader(tabs.active)
	show_selected()

func zoom_menu():
	var items := dialog("Zoom")
	for level in preview.ZOOM_LEVELS:
		var hint := ""
		if level==100: hint="⌘ 0"
		elif level==preview.next_zoom(1) and level>preview.magnification: hint="⌘ +"
		elif level==preview.next_zoom(-1) and level<preview.magnification: hint="⌘ −"
		row(items,"%d%%" % level,"Check" if level==preview.magnification else "",set_zoom.bind(level),level==preview.magnification,13,hint)

func set_zoom(level: int):
	close_dialog()
	tabs.magnification[tabs.active] = level
	preview.magnification = level
	preview.clear_mark()
	preview.command("magnify",{"percent":level})

func reveal_file():
	close_dialog()
	OS.shell_show_in_file_manager(tabs.files[tabs.active])

func add_files(paths: PackedStringArray):
	# Drops on the workspace open data locally. Explicit Attach keeps the
	# existing chat workflow and never runs as a side effect of a preview.
	var sources := PackedStringArray()
	var attachments := PackedStringArray()
	for path in paths:
		if project.enabled and DirAccess.dir_exists_absolute(path): project_menu.add_folder(path,paths.size()==1)
		elif path.get_extension().to_lower() in FILE_TYPES: sources.append(path)
		else: attachments.append(path)
	if sources: open_canvases(sources)
	if attachments: attach_files(attachments)

func attach_files(paths: PackedStringArray):
	dock.open()
	super.add_files(paths)

func pick_files():
	close_dialog()
	DisplayServer.file_dialog_show("Attach files","","",false,DisplayServer.FILE_DIALOG_MODE_OPEN_FILES,[],func(ok,paths,_filter):
		if ok: attach_files(paths))

func inspect_file(path: String):
	super.inspect_file(path)
	if not FileAccess.file_exists(path): return
	if path.get_extension().to_lower() in FILE_TYPES:
		row(dialog_items,"Open in Canvas","FileText",open_canvases.bind(PackedStringArray([path])))
	if not current.files.has(path):
		row(dialog_items,"Attach to chat","Paperclip",attach_files.bind(PackedStringArray([path])))

func open_library():
	var items := dialog("Library")
	if project.enabled:
		row(items,"Add folder…","FolderPlus",project_menu.pick_folder)
		project_menu.folder_rows(items)
	row(items,"Open in Canvas…","Folder",pick_canvases)
	row(items,"Attach files to chat…","Paperclip",pick_files)
	if library:
		var list := results(items)
		for path in library:
			row(list,path.get_file(),"FileText",inspect_file.bind(path))

func defer_presentation(turn, result: Dictionary) -> bool:
	if preview and preview.editing_source() and turn.affects(tabs.active,result): return true
	return attention.guards(turn,result)

func reveal_result(id: String, turn):
	if id==tabs.active: return
	# A result may arrive long after the user moved on. Do not imply that
	# an unrelated tab was the source of the new work.
	var source:=motion_layer.source_texture() if turn and turn.origin==tabs.active else {}
	reveal_tab(id)
	if turn: motion_layer.result(turn.motion,source)

func present_turn(turn):
	for id in turn.changed:
		var replaced: bool=id in turn.replaced
		var reveal: bool=id==turn.filled_blank or (replaced and turn.motion.get("intent")=="recompose")
		refresh_document(id,turn.motion,replaced,reveal)
	layout()

func refresh_document(id: String,motion:={},replaced:=false,reveal:=false):
	if not tabs.is_document(id): return
	if tabs.is_page(id) and readers.has(id):
		readers[id].refresh_art(motion)
		return
	if id not in studio.visible_ids(): return
	var switch_renderer: bool=tabs.is_page(id) or readers.has(id)
	var resolve:=id==tabs.active and motion_layer.prepare_document(reveal,switch_renderer,motion.get("intent",""))
	if switch_renderer:
		discard_reader(id)
		show_selected()
	else:
		var paper=studio.surface(id)
		paper.render()
		if replaced: paper.scroll_vertical=0
	if resolve: motion_layer.result(motion)

func editable_copy(html: String):
	if not html.strip_edges() or html.length()>preload("res://canvas_page.gd").LIMIT:
		note(dialog("Editable copy"),"No readable content fits this view. Try another page or a smaller excerpt.")
		return
	var source: String = tabs.active
	var excerpt: bool = tabs.files.has(source) and preview.file_path.get_extension().to_lower() not in ["htm","html"]
	var title: String = tabs.title(source).left(170)+(" excerpt" if excerpt else " copy")
	var id: String = tabs.add()
	tabs.documents[id].commit({"title":title,"sections":[],"html":html})
	tabs.derived_from[id] = [source]
	select_tab(id,true)

func restore_page(direction: int):
	close_dialog()
	var id: String = tabs.active
	var doc = tabs.documents[id]
	doc.select_version(doc.cursor+direction)
	if not tabs.is_page(id):
		motion_layer.capture()
		discard_reader(id)
		show_selected()
	else:
		preview.refresh_art()
		layout()

func dialog(title: String, kind := "dialog") -> VBoxContainer:
	var items := super.dialog(title,kind)
	dock.focus_behavior_recursive = FOCUS_BEHAVIOR_DISABLED
	if preview:
		preview.clear_mark()
		preview.focus_behavior_recursive = FOCUS_BEHAVIOR_DISABLED
	return items

func close_dialog():
	super.close_dialog()
	dock.focus_behavior_recursive = FOCUS_BEHAVIOR_INHERITED
	if preview: preview.focus_behavior_recursive = FOCUS_BEHAVIOR_INHERITED
