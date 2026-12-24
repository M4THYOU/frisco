extends Panel

signal title_changed(value: String)
signal bitmap_received(image: Image)

const Focus = preload("res://gaze_focus.gd")
const Turntable = preload("res://page_turntable.gd")
const HELPER = "Helpers/Frisco Preview.app/Contents/MacOS/Electron"
var ui
var copy := preload("res://webpage_copy.gd").new()
var references := preload("res://gaze_references.gd").new()
var file_path := ""
var artifact
var tool_id := ""
var authored_id := ""
var fork_pending := false
var export_title := ""
var source_editor: TextEdit
var reader_state := {}
var analysis_token := ""
var analysis_focus := ""
const ZOOM_LEVELS := [80,90,100,125,150,175,200]
var magnification := 100
var viewer_ready := false
var opening: Label
var copy_path := "user://trail-notes-copy.json"
var page := TextureRect.new()
var address: LineEdit
var can_go_back := false
var can_go_forward := false
var attempted_url := ""
var banner: Label
var listener := TCPServer.new()
var helper_pid := -1
var profile: DirAccess
var peer: StreamPeerTCP
var secret: String
var connected := false
var started: int
var frame := PackedByteArray()
var remaining := 0
var pixels := Vector2i.ZERO
var wanted := Vector2i.ZERO
var dpr: float
var example := ""
var url := ""
var version := ""
var initial := ""
var loading := false
var epoch := 0
var seq := 0
var query_time := 0
var queried_sample := -1
var request := 0
var focus := Focus.new()
var target := {}
var mark := Control.new()
var shared_surface: RefCounted
var metal_texture: ImageTexture
var metal_handle := 0
var surface_format := "bgra"
# A paint ack releases a GPU handle. Only a stamped paint can end a
# transition and make live DOM geometry authoritative again.
var presentation := 0
var incoming_revision := 0
var displayed_revision := 0
var presentation_started := 0
var motion_info := {}
var pending_regions := []
# A direct style or label update preserves the existing DOM nodes. A
# replacement page invalidates every gaze handle from the previous DOM.
var dom_revision := -1
var frozen := false
var awaiting_frame := false

func _ready():
	ui = get_parent()
	add_to_group("preview_pane")
	add_theme_stylebox_override("panel", ui.surface(ui.SIDE))
	clip_contents = true
	add_child(page)
	page.add_to_group("preview_bitmap")
	page.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	page.focus_mode = FOCUS_ALL
	page.clip_contents = true
	page.mouse_filter = MOUSE_FILTER_STOP
	page.mouse_force_pass_scroll_events = false
	page.gui_input.connect(page_input)
	page.mouse_exited.connect(func(): input_event({"type":"mouseLeave","x":0,"y":0}))
	# Chromium's opaque offscreen bitmap is BGRA. Swizzle at display time.
	var shader := Shader.new()
	shader.code = "shader_type canvas_item; uniform bool bgra = true; void fragment(){vec4 c = texture(TEXTURE, UV); COLOR = bgra ? c.bgra : c;}"
	var mat := ShaderMaterial.new()
	mat.shader = shader
	page.material = mat
	page.add_child(mark)
	mark.mouse_filter = MOUSE_FILTER_IGNORE
	mark.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	mark.draw.connect(draw_mark)
	banner = ui.label_at(self,"",13)
	banner.text_overrun_behavior = TextServer.OVERRUN_NO_TRIMMING
	banner.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	banner.add_theme_stylebox_override("normal",ui.surface(ui.CARD,8,ui.LINE))
	banner.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	banner.hide()

func add_actions(menu: VBoxContainer):
	if artifact:
		ui.row(menu,"Undo page edit","History",ui.restore_page.bind(-1),false,13,"⌘ Z").disabled = artifact.cursor==0
		ui.row(menu,"Redo page edit","History",ui.restore_page.bind(1),false,13,"⇧ ⌘ Z").disabled = artifact.cursor+1>=artifact.versions.size()
		ui.row(menu,"Edit source…","Pencil",edit_source)
		ui.row(menu,"Export HTML…","Share",export_html)
		return
	if ui.design.pane==self and ui.design.active():
		ui.row(menu,"Undo design change","History",ui.design.history.bind(-1),false,13,"⌘ Z").disabled = not ui.design.status.get("undo",false)
		ui.row(menu,"Redo design change","History",ui.design.history.bind(1),false,13,"⇧ ⌘ Z").disabled = not ui.design.status.get("redo",false)
	elif owns_page():
		ui.row(menu,"Undo page edit","History",restore_copy.bind(-1)).disabled = copy.cursor==0
		ui.row(menu,"Redo page edit","History",restore_copy.bind(1)).disabled = copy.cursor+1>=copy.versions.size()
		if copy.doc.has("html"):
			ui.row(menu,"Edit source…","Pencil",edit_source)
			ui.row(menu,"Export HTML…","Share",export_html)
	else:
		ui.row(menu,"Make editable copy","Pencil",fork).disabled = loading or not url
	ui.row(menu,"Change page address","Globe",change_address)
	ui.row(menu,"Back","",menu_command.bind("back")).disabled = not can_go_back
	ui.row(menu,"Forward","",menu_command.bind("forward")).disabled = not can_go_forward
	ui.row(menu,"Reload page","",menu_command.bind("reload"))
	if not (owns_page() and copy.doc.has("html")):
		ui.row(menu,"Open in browser","Share",open_external).disabled = url.is_empty()

func editing_source() -> bool:
	return is_instance_valid(source_editor) and source_editor.is_inside_tree()

func edit_source():
	var items: VBoxContainer = ui.dialog("Edit page source")
	var document = artifact if artifact else copy
	var original: int = document.revision
	var page_epoch := epoch
	var editor := TextEdit.new()
	source_editor = editor
	editor.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	editor.text = document.doc.html
	editor.custom_minimum_size = Vector2(0,clampf(ui.size.y-280,120,500))
	editor.add_theme_font_size_override("font_size",13)
	items.add_child(editor)
	var notice: Label = ui.label_at(items,"",14,ui.DIM)
	notice.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	notice.text_overrun_behavior = TextServer.OVERRUN_NO_TRIMMING
	notice.hide()
	var apply := func():
		notice.show()
		if document.revision!=original or epoch!=page_epoch or ui.preview!=self:
			notice.text = "The page changed. Copy your edits before reopening the latest source."
			return
		var next := {"title":document.doc.title,"html":editor.text,"sections":[]}
		if not preload("res://canvas_page.gd").authorable(next):
			notice.text = "Use a non-empty page up to 200,000 characters, without scripts or embeds."
			return
		if next==document.doc:
			ui.close_dialog()
			return
		# A manual change wins any overlap. Record only its actual span so
		# independent pending edits can still apply when the dialog closes.
		var keys := preload("res://canvas_page.gd").difference(document.doc.html,editor.text)
		if artifact: artifact.commit(next,0,keys)
		else:
			var error: String = copy.save_change(next,-1,0,keys)
			if error:
				notice.text = error
				return
		ui.close_dialog()
		if artifact: refresh_art()
		else: refresh_copy()
	ui.row(items,"Apply","Check",apply)
	editor.grab_focus()

func export_html():
	ui.close_dialog()
	var doc: Dictionary = artifact.doc if artifact else copy.doc
	export_title = doc.title
	command("export",{"title":doc.title,"html":doc.html,"turns":Turntable.for_page(ui,doc.html) if artifact else {}})

func save_html(content: String, title: String):
	if not content:
		ui.note(ui.dialog("Export failed"),"Couldn’t prepare this page. Check the source and try again.")
		return
	DisplayServer.file_dialog_show("Export HTML","",title.validate_filename()+".html",false,DisplayServer.FILE_DIALOG_MODE_SAVE_FILE,["*.html"],func(ok,paths,_filter):
		if ok:
			var file := FileAccess.open(paths[0],FileAccess.WRITE)
			if not file or not file.store_string(content):
				ui.note(ui.dialog("Export failed"),"Choose a writable location and try again."))

func fork():
	ui.close_dialog()
	var options := {}
	if file_path and file_path.get_extension().to_lower() in ["htm","html"]:
		var file := FileAccess.open(file_path,FileAccess.READ)
		if not file or file.get_length()>800000:
			ui.note(ui.dialog("Editable copy"),"This HTML file is unavailable or too large.")
			return
		options.html = file.get_as_text()
	fork_pending = true
	command("fork",options)

func menu_command(op: String):
	ui.close_dialog()
	if op=="reload": reload_page()
	else: command(op)

func change_address():
	var menu: VBoxContainer = ui.dialog("Local page address")
	address = ui.field(menu,"http://localhost:3000")
	address.text = attempted_url if banner.visible else url
	address.select_all()
	address.text_submitted.connect(submit_address)
	ui.row(menu,"Open page","Globe",func(): submit_address(address.text))

func submit_address(value: String):
	ui.close_dialog()
	navigate(value)

func arrange():
	ui.place(page,0,0,floor(size.x),floor(size.y))
	ui.place(banner,12,8,size.x-24,54)
	if (viewer_ready or example) and wanted != Vector2i(page.size):
		wanted = Vector2i(page.size)
		clear_mark()
		command("size",{"w":wanted.x,"h":wanted.y})

static func helper_path() -> String:
	var root := OS.get_executable_path().get_base_dir().get_base_dir()
	if OS.has_feature("editor"):
		root = ProjectSettings.globalize_path("res://build/Frisco.app/Contents")
	return root.path_join(HELPER)

func start(first: String):
	initial = first
	var binary := helper_path()
	if not FileAccess.file_exists(binary) or listener.listen(0,"127.0.0.1") != OK:
		fail("Chromium unavailable. Rebuild the native app.")
		return
	secret = Crypto.new().generate_random_bytes(32).hex_encode()
	dpr = get_window().content_scale_factor
	started = Time.get_ticks_msec()
	var service := "-"
	var device := RenderingServer.get_rendering_device()
	if ClassDB.class_exists("PreviewSurface") and device and RenderingServer.get_current_rendering_driver_name()=="metal":
		var receiver: RefCounted = ClassDB.instantiate("PreviewSurface")
		var name_ := "app.frisco.preview."+Crypto.new().generate_random_bytes(16).hex_encode()
		var queue := device.get_driver_resource(RenderingDevice.DRIVER_RESOURCE_COMMAND_QUEUE,RID(),0)
		if receiver.listen(name_,queue):
			shared_surface = receiver
			service = name_
	var refresh := roundi(DisplayServer.screen_get_refresh_rate(get_window().current_screen))
	profile = DirAccess.create_temp("frisco-preview")
	if not profile:
		fail("Couldn't create a temporary folder for Preview.")
		return
	var args := PackedStringArray(["--preview-profile="+profile.get_current_dir(),str(listener.get_local_port()),secret,str(dpr),service,str(refresh)])
	if file_path or artifact:
		opening = ui.label_at(self,"Opening…",14,ui.DIM)
		opening.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		opening.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		opening.mouse_filter = MOUSE_FILTER_IGNORE
		opening.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
		args.insert(0,"--authored-canvas" if artifact else "--file-canvas")
		ui.appearance.mode_changed.connect(update_theme)
	helper_pid = OS.create_process(binary,args)
	if helper_pid < 0:
		fail("Couldn't start Chromium. Close and reopen Preview.")

func update_theme():
	command("theme",{"dark":not ui.appearance.light,"motion":ui.appearance.motion})

func disconnect_helper():
	listener.stop()
	if peer: peer.disconnect_from_host()
	peer=null
	if helper_pid > 0:
		ui.collect_helper(helper_pid,profile)
		helper_pid = -1
	profile = null

func _exit_tree():
	disconnect_helper()

func fail(reason: String):
	if opening: opening.hide()
	banner.text = reason
	banner.show()
	clear_mark()
	set_process(false)
	disconnect_helper()

func command(op: String, fields := {}):
	if not connected or not is_processing() or not peer: return
	fields.op = op
	peer.put_data((JSON.stringify(fields)+"\n").to_utf8_buffer())

func navigate(value: String):
	if not example:
		initial = value
		return
	attempted_url = value
	banner.hide()
	if not ui.shade and ui.dock.mode==ui.dock.Mode.RECENT: page.grab_focus()
	command("go",{"url":value})

func reload_page():
	if banner.visible and ui.design.pane==self and not ui.design.origin:
		ui.design.open(ui.design.directory)
	elif banner.visible: navigate(attempted_url)
	else: command("reload")

func open_external():
	ui.close_dialog()
	# Only committed URLs, canonicalized by Chromium. Never open raw field input.
	var allowed := RegEx.new()
	allowed.compile(r"^https?://(?:127\.0\.0\.1|localhost|\[::1\])(?::[0-9]+)?/")
	if allowed.search(url) and OS.shell_open(url) != OK:
		banner.text = "Couldn't open the default browser."
		banner.show()

func _process(_dt):
	if not viewer_ready and not example and Time.get_ticks_msec()-started > 30000:
		fail("Chromium didn't start. Close and reopen Preview.")
		return
	if not peer and listener.is_connection_available():
		peer = listener.take_connection()
		peer.set_no_delay(true)
	if not peer: return
	peer.poll()
	if peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
		if connected: fail("Preview disconnected. Close and reopen it.")
		else: peer = null
		return
	if transitioning() and Time.get_ticks_msec()-presentation_started>8000 and not frozen:
		fail("The Canvas didn’t finish drawing. Reopen the tab to recover.")
		return
	receive()
	update_gaze()

func receive():
	while is_processing() and peer and peer.get_status()==StreamPeerTCP.STATUS_CONNECTED and peer.get_available_bytes() > 0:
		if not remaining:
			if peer.get_available_bytes() < 12: return
			remaining = peer.get_u32()
			pixels = Vector2i(peer.get_u32(),peer.get_u32())
			if remaining <= 0 or remaining > (134217728 if connected else 128):
				fail("Invalid preview packet.")
				return
			frame = PackedByteArray()
		var n := mini(remaining,peer.get_available_bytes())
		if n == 0: return
		var chunk := peer.get_data(n)
		if chunk[0] != OK: return
		frame.append_array(chunk[1])
		remaining -= n
		if remaining: continue
		if pixels == Vector2i.ZERO:
			var data = JSON.parse_string(frame.get_string_from_utf8())
			if not connected:
				if data is Dictionary and data.get("secret") == secret:
					connected = true
					listener.stop()
				else:
					peer.disconnect_from_host()
					peer = null
				continue
			message(data)
		elif connected:
			command("ack")
			if frozen: continue
			if pixels != Vector2i(page.size*dpr): continue
			var byte_count := pixels.x*pixels.y*4
			if byte_count <= 0 or byte_count > 134217728:
				fail("Invalid preview frame size.")
				return
			var bitmap := frame.decompress(byte_count,FileAccess.COMPRESSION_ZSTD)
			if bitmap.size() != byte_count:
				fail("Couldn't decode preview frame.")
				return
			var image := Image.create_from_data(pixels.x,pixels.y,false,Image.FORMAT_RGBA8,bitmap)
			if page.texture and page.texture.get_size() == Vector2(pixels):
				page.texture.update(image)
			else:
				page.texture = ImageTexture.create_from_image(image)
			if opening: opening.hide()
			frame_drawn()
			bitmap_received.emit(image)
			return

func present_surface(data: Dictionary):
	var dimensions := Vector2i(int(data.surface.width),int(data.surface.height))
	if frozen or dimensions != Vector2i(page.size*dpr):
		shared_surface.copy_frame(0)
		command("ack")
		return
	if dimensions.x <= 0 or dimensions.y <= 0 or dimensions.x*dimensions.y > 33554432:
		fail("Invalid preview surface size.")
		return
	if not metal_texture or metal_texture.get_size() != Vector2(dimensions):
		metal_texture = ImageTexture.create_from_image(Image.create_empty(dimensions.x,dimensions.y,false,Image.FORMAT_RGBA8))
		page.texture = metal_texture
		# Submit Godot's initial texture upload before the first external blit.
		page.queue_redraw()
		await RenderingServer.frame_post_draw
		metal_handle = RenderingServer.texture_get_native_handle(metal_texture.get_rid())
		if frozen or dimensions!=Vector2i(page.size*dpr):
			shared_surface.copy_frame(0)
			command("ack")
			return
	if not metal_handle or not shared_surface.copy_frame(metal_handle):
		fail("Couldn’t copy the Chromium surface to the Canvas.")
		return
	command("ack")
	if opening: opening.hide()
	if surface_format != data.format:
		surface_format = data.format
		page.material.set_shader_parameter("bgra",surface_format=="bgra")
	page.queue_redraw()
	frame_drawn()

# The helper may have accepted a revision before its bitmap or Metal surface
# arrives. Both transports advance displayed_revision through frame_drawn().
func painted() -> bool:
	return page.texture != null and not transitioning() and (not artifact or displayed_revision > 0)

func transitioning() -> bool:
	return presentation!=displayed_revision or awaiting_frame

func retains_target(revision: int) -> bool:
	if revision==artifact.revision: return true
	return dom_revision>=0 and revision>=dom_revision and revision<artifact.revision \
		and motion_info.get("direct",false) and not transitioning()

func frame_drawn():
	if tool_id and displayed_revision!=incoming_revision:
		command("emphasize",{"key":"","selected":ui.tabs.tools.get(tool_id,{}).get("select","")})
	displayed_revision = incoming_revision
	awaiting_frame = false
	if pending_regions and displayed_revision==presentation:
		ui.motion_layer.regions(self,pending_regions)
		pending_regions=[]

func hold_motion(value: bool):
	# If speech begins mid-transition, keep the exact displayed texture.
	# Release transport surfaces normally while the renderer finishes.
	if value and transitioning() and page.texture:
		frozen = true
	elif not value and frozen:
		frozen = false
		awaiting_frame = true
		presentation_started = Time.get_ticks_msec()
		command("redraw")

func next_frame() -> int:
	ui.attention.before_motion(self)
	pending_regions=[]
	if self==ui.preview and presentation>0: ui.motion_layer.clear()
	presentation += 1
	presentation_started = Time.get_ticks_msec()
	clear_mark()
	references.reset()
	return presentation

func owns_page() -> bool:
	return not loading and not example.is_empty() and url.get_slice("#",0)==example and not copy.slots.is_empty()

func refresh_art(motion := {}, restore_fields:=false):
	if not viewer_ready: return
	var form=ui.studio.forms.get(authored_id) if authored_id and (presentation==0 or restore_fields) else null
	var blocks: Array=ui.pages.blocks(tool_id) if tool_id else []
	var group: Dictionary=ui.pages.find_page(tool_id) if blocks else {}
	if blocks and (presentation==0 or restore_fields): form=ui.pages.form_for(group)
	command("art",{"editable":tool_id.is_empty(),"blocks":blocks,"composition":group,"resume":form,"forceForm":restore_fields,"hidden":artifact.doc.get("hidden",[]),"title":artifact.doc.title,"html":artifact.doc.html,"presentation":next_frame(),
		"turns":Turntable.for_page(ui,artifact.doc.html) if not tool_id else {},
		"motion":motion,"preference":ui.appearance.motion,"instant":not visible or opening.visible})

func refresh_copy(motion := {}):
	var serial := next_frame() if owns_page() else 0
	command("copy",{"values":copy.values(),"html":copy.doc.get("html",""),"presentation":serial,
		"motion":motion,"preference":ui.appearance.motion,"instant":not visible})

func restore_copy(direction: int):
	ui.close_dialog()
	var index := copy.cursor+direction
	if index<0 or index>=copy.versions.size(): return
	var error := copy.save_change({},index)
	if error: ui.note(ui.dialog("Page edit"),error)
	else: refresh_copy()

func message(data: Dictionary):
	if artifact and not tool_id:
		if data.has("canvasDesign"):
			ui.design.receive_page(self,data)
			return
		if int(data.get("toolHistory",0)) in [-1,1] and ui.preview==self and data.get("epoch")==epoch and data.get("revision")==presentation and not transitioning():
			ui.restore_page(int(data.toolHistory))
			return
	if authored_id and data.get("form") is Dictionary and data.get("revision")==presentation and data.get("epoch")==epoch:
		ui.pages.save_form(authored_id,data.form)
	if tool_id and displayed_revision==data.get("revision") and visible and not transitioning():
		if data.get("picked") is String:
			var member: String=data.picked.get_slice("::",0)
			if member in ui.pages.find_page(tool_id).get("ids",[]): ui.studio.pick(member,data.picked.trim_prefix(member+"::"))
			else: ui.studio.pick(tool_id,data.picked)
		if int(data.get("toolHistory",0)) in [-1,1] and ui.preview==self and data.get("epoch")==epoch and page.has_focus():
			ui.studio.travel(int(data.toolHistory))
	if data.has("analysisTicket") and ui.analysis.message(self,data): return
	if ui.design.message(self,data): return
	if data.get("epoch")==epoch:
		if data.has("portable") and export_title:
			var title := export_title
			export_title = ""
			if visible and ui.preview==self and not ui.shade: save_html(data.portable,title)
		if data.has("paintRevision"): incoming_revision = int(data.paintRevision)
		if data.get("settled",-1)==presentation:
			motion_info = data.info
			if motion_info.get("regions") is Array:
				pending_regions=motion_info.regions
			if artifact and not tool_id and not motion_info.get("direct",false):
				dom_revision = artifact.revision
		if data.get("presentationError")==presentation:
			if tool_id and ui.tabs.building.has(tool_id): return
			fail("The page couldn’t be drawn. Reopen the tab to recover.")
			return
	if data.has("surface") and shared_surface:
		present_surface(data)
		return
	if artifact and data.has("artwork"):
		viewer_ready = true
		version = data.version
		update_theme()
		arrange()
		refresh_art()
	if fork_pending and data.has("fork") and data.get("epoch")==epoch:
		fork_pending = false
		if visible and ui.preview==self: ui.editable_copy(data.fork)
	if file_path and data.has("fileViewer") and not viewer_ready:
		viewer_ready = true
		arrange()
		command("read",{"file":file_path,"state":reader_state,"motion":ui.appearance.motion,"dark":not ui.appearance.light,"percent":magnification})
	if file_path and data.get("excerpt") is Dictionary and data.get("epoch")==epoch:
		references.receive_excerpt(data.key,data.excerpt)
	if file_path and data.get("readerState") is Dictionary:
		reader_state.assign(data.readerState)
		var token: String = reader_state.get("analysisToken","") if reader_state.get("analysisToken") else ""
		if analysis_token!=token:
			if analysis_token:
				clear_mark()
				references.reset()
			analysis_token = token
			if token:
				var source=ui.readers.find_key(self)
				if source!=null: ui.studio.recover_report.call_deferred(source)
	if not file_path and data.has("example"):
		example = data.example
		version = data.version
		copy.template = data.get("template","")
		copy.path = copy_path
		copy.load_slots(data.slots)
		refresh_copy()
		arrange()
		if not ui.design.connect_project(self): navigate(initial if initial else example)
	if data.has("loading"):
		loading = data.loading
		if loading:
			fork_pending = false
			export_title = ""
			presentation = 0
			displayed_revision = 0
			incoming_revision = 0
			frozen = false
			awaiting_frame = false
			references.reset()
			clear_mark()
			epoch = int(data.epoch)
			banner.hide()
	if data.has("url"):
		url = data.url
		var caption: String = str(data.get("title","")).replace("\n"," ").strip_edges().left(160)
		if url.get_slice("#",0)==example: caption="Trail notes"
		if not caption: caption=url.get_slice("/",2)
		title_changed.emit(caption if caption else "Local page")
		can_go_back = data.back
		can_go_forward = data.forward
	if visible and data.has("chat") and page.has_focus() and not ui.shade and ui.dock.mode==ui.dock.Mode.RECENT and (not ui.gaze_view or ui.gaze_view.stage=="tracking"):
		ui.opening_t = true
		ui.dock.open()
	if data.has("error"):
		if opening: opening.hide()
		banner.text = data.error
		banner.show()
		clear_mark()
	if data.has("cursor"):
		page.mouse_default_cursor_shape = {"hand":CURSOR_POINTING_HAND,"text":CURSOR_IBEAM,"grab":CURSOR_DRAG}.get(data.cursor,CURSOR_ARROW)
	if data.has("hit") and int(data.seq) == request and int(data.epoch) == epoch:
		request = 0
		if transitioning() or int(data.get("revision",0))!=displayed_revision: return
		if Time.get_ticks_msec()-query_time > Focus.STALE_MS: return
		var h: Dictionary = data.hit
		var key := [int(h.id),epoch] if h else []
		# The mouse is precise. Apply one dwell to the semantic reference
		# instead of waiting for both camera stabilization and a fixation.
		var precise: bool = ui.gaze_view and ui.gaze_view.get("mouse_mode") and (analysis_token or (artifact and not tool_id) or (ui.design.pane==self and ui.design.active()))
		focus.observe(key,-1,query_time,precise)
		if key==focus.active and h and (not file_path or h.get("key","")):
			references.observe(h,query_time,precise)
			if file_path and not h.key.begins_with("ag:") and not h.key.begins_with("analysis:") and references.request_excerpt(h.key,query_time):
				command("excerpt",{"key":h.key})
		if key == focus.active and target != h:
			target = h
			highlight_group(h.get("key",""))
			mark.queue_redraw()

func highlight_group(key: String):
	if tool_id:
		var member:=key.get_slice("::",0)
		if member in ui.pages.find_page(tool_id).get("ids",[]): key=key.trim_prefix(member+"::")
		ui.studio.highlight(tool_id,key)
	if not analysis_token: return
	var next := key if key.begins_with("ag:"+analysis_token+":") else ""
	if next==analysis_focus: return
	analysis_focus = next
	command("analysis",{"kind":"highlight","epoch":epoch,"token":analysis_token,"key":next})

func clear_mark():
	request = 0
	queried_sample = -1
	focus.reset()
	highlight_group("")
	if target:
		target = {}
		mark.queue_redraw()

func update_gaze():
	if not visible: return
	var g = ui.gaze_view
	if not g or g.stage!="tracking" or ui.camera_covers_canvas():
		references.reset()
		clear_mark()
		return
	var now := Time.get_ticks_msec()
	if ui.motion_layer.fade or transitioning() or not page.texture or page.texture.get_size() != page.size*dpr or not g.has_live_dot() or now-g.last_eyes > Focus.STALE_MS or ui.shade or ui.dock.covers(g.dot_position()) or banner.visible or not page.get_global_rect().has_point(g.dot_position()):
		clear_mark()
		return
	if now-query_time > Focus.STALE_MS: clear_mark()
	var precise: bool = g.get("mouse_mode") and (analysis_token or (artifact and not tool_id) or (ui.design.pane==self and ui.design.active()))
	var settling: bool = precise and (not references.recent or now-references.recent.back().start<60)
	# One camera exposure cannot provide a whole fixation, even when the
	# renderer polls more often than the scene camera.
	if request or queried_sample==g.last_eyes or now-query_time < (15 if settling else 30): return
	queried_sample = g.last_eyes
	var p: Vector2 = g.dot_position()-page.global_position
	query_time = now
	seq += 1
	request = seq
	command("hit",{"x":p.x,"y":p.y,"seq":seq,"incumbent":0 if precise else target.get("id",0)})

func draw_mark():
	if not target or analysis_focus: return
	var area := Rect2(target.x,target.y,target.w,target.h)
	if ((artifact and not tool_id) or (ui.design.pane==self and ui.design.active())) and not target.button:
		ui.highlights.draw_element(mark,area)
		return
	var style := StyleBoxFlat.new()
	style.set_corner_radius_all(roundi(target.radius) if target.button else 5)
	style.bg_color = Color(0.83,0.49,0.24,0.29 if target.button else 0.18)
	style.shadow_color = Color(0.76,0.45,0.24,0.13)
	style.shadow_size = 5
	mark.draw_style_box(style,area)

func input_event(data: Dictionary):
	command("input",{"event":data})

func modifiers(e: InputEventWithModifiers) -> Array:
	var mods := []
	if e.shift_pressed: mods.append("shift")
	if e.ctrl_pressed: mods.append("control")
	if e.alt_pressed: mods.append("alt")
	if e.meta_pressed: mods.append("meta")
	return mods

func can_magnify() -> bool:
	# PDF has its own page-aware zoom and fit controls.
	return not file_path.is_empty() and file_path.get_extension().to_lower()!="pdf"

func next_zoom(step: int) -> int:
	return ZOOM_LEVELS[clampi(ZOOM_LEVELS.find(magnification)+step,0,ZOOM_LEVELS.size()-1)]

func shortcut(e: InputEvent) -> bool:
	if not e is InputEventKey: return false
	if e.pressed and e.is_command_or_control_pressed():
		if e.keycode==KEY_Z and ((artifact and not tool_id) or (analysis_token and reader_state.get("analysisActive")) or (ui.design.pane==self and ui.design.active())) and not ui.voice and ui.dock.mode==ui.dock.Mode.RECENT:
			if not e.echo: command("edit",{"command":"redo" if e.shift_pressed else "undo"})
			return true
		if can_magnify() and e.keycode in [KEY_EQUAL,KEY_PLUS,KEY_MINUS,KEY_0]:
			ui.set_zoom(100 if e.keycode==KEY_0 else next_zoom(-1 if e.keycode==KEY_MINUS else 1))
			return true
		if not file_path and not artifact and e.keycode == KEY_L:
			change_address()
			return true
		if e.keycode == KEY_R:
			if file_path or artifact: ui.reload_file()
			else: reload_page()
			return true
	if page.has_focus():
		key_input(e)
		return true
	return false

func key_input(e: InputEventKey):
	if frozen: return
	var edit = {KEY_A:"selectAll",KEY_C:"copy",KEY_V:"paste",KEY_X:"cut",KEY_Z:("redo" if e.shift_pressed else "undo")}
	if e.meta_pressed and edit.has(e.keycode):
		if e.pressed: command("edit",{"command":edit[e.keycode]})
		return
	var key: String = {KEY_KP_ENTER:"Return",KEY_ENTER:"Return",KEY_BACKSPACE:"Backspace",
		KEY_PAGEUP:"PageUp",KEY_PAGEDOWN:"PageDown",KEY_META:"Meta",KEY_CTRL:"Control"}.get(e.keycode,OS.get_keycode_string(e.keycode))
	if e.keycode >= 33 and e.keycode <= 126: key = String.chr(e.keycode)
	var mods := modifiers(e)
	if key: input_event({"type":"keyDown" if e.pressed else "keyUp","keyCode":key,"modifiers":mods})
	if e.pressed and not e.meta_pressed and not e.ctrl_pressed:
		var ch := String.chr(e.unicode) if e.unicode >= 32 else ("\r" if key=="Return" else "")
		if ch: input_event({"type":"char","keyCode":ch,"modifiers":mods})

func page_input(e: InputEvent):
	if frozen: return
	if not (e is InputEventMouse or e is InputEventPanGesture): return
	if not page.texture or page.texture.get_size() != page.size*dpr: return
	# A click on an outgoing snapshot must not activate a hidden control.
	if ui.motion_layer.fade and ui.motion_layer.fade.modulate.a>0.5 and e is InputEventMouseButton and e.pressed:
		page.accept_event()
		return
	if tool_id and e is InputEventMouseButton and e.pressed and e.button_index==1:
		command("pick",{"x":e.position.x,"y":e.position.y})
	var mods := modifiers(e)
	var data := {"x":int(e.position.x),"y":int(e.position.y),"modifiers":mods}
	var wheel := Vector2.ZERO
	if e is InputEventPanGesture:
		# Undo Godot's macOS precise-scroll normalization, including momentum.
		wheel = -e.delta/0.03
		data.hasPreciseScrollingDeltas = true
	elif e is InputEventMouseMotion:
		data.type = "mouseMove"
		if e.button_mask & MOUSE_BUTTON_MASK_LEFT: mods.append("leftButtonDown")
	elif e is InputEventMouseButton:
		var name_for := {1:"left",2:"right",3:"middle"}
		if name_for.has(e.button_index):
			if e.pressed:
				clear_mark()
				page.grab_focus()
				if not file_path: banner.hide()
			data.type = "mouseDown" if e.pressed else "mouseUp"
			data.button = name_for[e.button_index]
			data.clickCount = 2 if e.double_click else 1
		elif e.pressed:
			wheel = {4:Vector2.DOWN,5:Vector2.UP,6:Vector2.RIGHT,7:Vector2.LEFT}.get(e.button_index,Vector2.ZERO)*80*e.factor
	if wheel:
		clear_mark()
		data.type = "mouseWheel"
		data.deltaX = wheel.x
		data.deltaY = wheel.y
	if data.has("type"): input_event(data)
	page.accept_event()
