@abstract
extends "res://controls.gd"

const Chat = preload("res://conversation.gd")
const Client = preload("res://gemini.gd")

var models := preload("res://model_router.gd").new()
var chats: Array[Chat] = []
var current: Chat
var library: Array[String] = []
var enter_sends := true
var draft_height := 64.0

var highlights := preload("res://highlights.gd").new()
var main: Panel
var header: Label
var mouse_gaze_default := false
var gaze_view: Control
var gaze_text: Label
var gaze: Button
var options: Button
var rule: Panel
var mark: TextureRect
var greeting: Label
var transcript: ScrollContainer
var messages: VBoxContainer
var composer: Panel
var editor: TextEdit
var grip: Control
var files_bar: ScrollContainer
var chips: HBoxContainer
var attach: Button
var model: Button
var globe: Button
var voice: Node
var voice_chat: Chat
var voice_prefix := ""
var voice_label: Label
var mic: Button
var send: Button
var shade: Panel
var popover: Panel
var dialog_scroll: ScrollContainer
var dialog_items: VBoxContainer
var dialog_kind := ""
var editing := -1
var draft_before_edit := ""
var files_before_edit: Array[String] = []
var resizing := false
var work = preload("res://canvas_work.gd").new(self)

@abstract func build_view()
@abstract func layout()
@abstract func render_messages()

func _ready():
	update_scale()
	size_startup_window()
	get_window().dpi_changed.connect(update_scale)
	load_theme()
	appearance.mode_changed.connect(func():
		grip.queue_redraw()
		update_draft())
	seed_chats()
	build_view()
	get_window().files_dropped.connect(add_files)
	resized.connect(layout)
	select_chat(chats.front())
	add_child(highlights)
	# Mouse simulation is opt-in. Never substitute a pointer for missing glasses.
	mouse_gaze_default = "--mouse-gaze" in OS.get_cmdline_user_args()
	if mouse_gaze_default: start_gaze(true)

func update_scale():
	var window := get_window()
	var density := maxf(1,DisplayServer.screen_get_scale(window.current_screen))
	window.content_scale_factor = density
	window.min_size = Vector2i(Vector2(430,390)*density)

func size_startup_window():
	# The default window size is in physical pixels. Keep the same usable
	# workspace on Retina displays and leave custom launch sizes alone.
	var window := get_window()
	if OS.has_feature("editor") or DisplayServer.get_name()=="headless" or window.mode!=Window.MODE_WINDOWED:
		return
	var initial := Vector2i(ProjectSettings.get_setting("display/window/size/viewport_width"),
		ProjectSettings.get_setting("display/window/size/viewport_height"))
	if window.size!=initial.max(window.min_size) or "--position" in OS.get_cmdline_args(): return
	var area := DisplayServer.screen_get_usable_rect(window.current_screen)
	var fit := Vector2i(Vector2(initial)*window.content_scale_factor).min(Vector2i(Vector2(area.size)*0.9)).max(window.min_size)
	if fit==window.size: return
	window.size = fit
	window.position = area.position+Vector2i(Vector2(area.size-fit)*0.5)

func seed_chats():
	var first := Chat.new()
	first.title = "Sample · Packing the field kits"
	first.messages.assign(preload("res://opening_conversation.gd").MESSAGES.duplicate(true))
	chats.assign([first])

func resize_input(event: InputEvent):
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		resizing = event.pressed
	if resizing and event is InputEventMouseMotion:
		draft_height = clampf(draft_height-event.relative.y,45,maxf(64,size.y*0.23))
		layout()

func select_chat(chat: Chat):
	if voice and chat != voice_chat: voice.stop()
	close_dialog()
	if current:
		if editing != -1:
			cancel_edit()
		current.offset = transcript.scroll_vertical
	current = chat
	editor.text = current.draft
	editor.clear_undo_history()
	editor.set_caret_line(editor.get_line_count()-1)
	editor.set_caret_column(editor.get_line(editor.get_caret_line()).length())
	render_files()
	render_messages()

func update_draft():
	current.draft = editor.text
	var stop_only: bool = current.runs.size()==1 and current.runs.values()[0].get("phase")!="verifying" and current.draft.strip_edges().is_empty() and current.files.is_empty()
	var dictating := voice != null and voice_chat == current
	editor.editable = not dictating
	mic.disabled = voice != null and not dictating
	mic.get_child(0).texture = textures["Stop" if dictating else "Mic"]
	mic.get_child(0).modulate = appearance.color(&"recording" if dictating else DIM)
	send.disabled = dictating or (not stop_only and current.draft.strip_edges().is_empty() and current.files.is_empty())
	send.tooltip_text = "Stop generating" if stop_only else "Send to "+models.primary
	send.accessibility_name = send.tooltip_text
	send.get_child(0).texture = textures["Stop" if stop_only else "ArrowUp"]
	send.visible = not send.disabled

func send_or_stop():
	if current.runs.size()==1 and editor.text.strip_edges().is_empty() and current.files.is_empty():
		work.cancel(current.runs.keys()[0])
	else:
		submit()

func submit():
	update_draft()
	if send.disabled or (editor.text.strip_edges().is_empty() and current.files.is_empty()):
		return
	var prompt := current.draft.strip_edges()
	var paths := current.files.duplicate()
	var attached := Client.attach(paths)
	if attached.has("error"):
		note(dialog("Attachment"), attached.error)
		return
	var parts: Array = attached.parts
	if prompt:
		parts.push_front({"text":prompt})
	if editing != -1:
		var index := editing
		cancel_edit()
		current.replace_from(index)
	else:
		if current.messages.is_empty() and current.title=="New chat":
			current.title = prompt.replace("\n"," ").left(80) if prompt else paths[0].get_file()
		current.files.clear()
		editor.text = ""
	var question := {"user":true,"body":prompt,"files":paths,"parts":parts}
	render_files()
	editor.grab_focus()
	work.send(question)

func at_bottom() -> bool:
	var bar := transcript.get_v_scroll_bar()
	return bar.value + bar.page >= bar.max_value - 36

func restore_scroll(chat: Chat):
	await get_tree().process_frame
	await get_tree().process_frame
	if current==chat:
		transcript.scroll_vertical = chat.offset if chat.offset>=0 else int(transcript.get_v_scroll_bar().max_value)

func edit_message(index: int):
	if voice: return
	if editing!=-1:
		cancel_edit()
	draft_before_edit = current.draft
	files_before_edit = current.files.duplicate()
	editing = index
	current.offset = transcript.scroll_vertical
	editor.text = current.messages[index].body
	current.files.assign(current.messages[index].files)
	render_files()
	editor.grab_focus()

func cancel_edit():
	if voice: voice.end("")
	editing = -1
	editor.text = draft_before_edit
	current.files.assign(files_before_edit)
	render_files()

func render_files():
	clear_children(chips)
	files_bar.visible = editing!=-1 or not current.files.is_empty()
	if editing!=-1:
		row(chips,"Cancel edit","X",cancel_edit,true).custom_minimum_size = Vector2(124,33)
	for file in current.files:
		var chip := row(chips,file.get_file(),"Paperclip",inspect_file.bind(file),true)
		chip.custom_minimum_size = Vector2(162,33)
		icon_button(chips,"X","Remove attachment",func():
			current.files.erase(file)
			render_files()).custom_minimum_size = Vector2(30,30)
	update_draft()
	layout()

func pick_files():
	close_dialog()
	DisplayServer.file_dialog_show("Attach files","", "",false,
		DisplayServer.FILE_DIALOG_MODE_OPEN_FILES,[],func(ok,paths,_filter):
			if ok: add_files(paths))

func add_files(paths: PackedStringArray):
	close_dialog()
	for path in paths:
		if FileAccess.file_exists(path):
			if not current.files.has(path):
				current.files.append(path)
			if not library.has(path):
				library.append(path)
	render_files()

func inspect_file(path: String):
	var content := dialog(path.get_file())
	note(content,path)
	if FileAccess.file_exists(path):
		row(content,"Show in Finder","Folder",func(): OS.shell_show_in_file_manager(path))
	else:
		note(content,"This file has moved or is unavailable.")

func close_dialog():
	if not shade:
		return
	remove_child(shade)
	shade.queue_free()
	shade = null
	popover = null
	dialog_items = null
	dialog_scroll = null
	main.focus_behavior_recursive = FOCUS_BEHAVIOR_INHERITED

func dialog(title: String, kind := "dialog") -> VBoxContainer:
	close_dialog()
	dialog_kind = kind
	shade = panel(self,&"scrim" if kind=="dialog" else CLEAR)
	shade.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	shade.gui_input.connect(func(ev):
		if ev is InputEventMouseButton and ev.pressed and ev.button_index==MOUSE_BUTTON_LEFT:
			close_dialog())
	main.focus_behavior_recursive = FOCUS_BEHAVIOR_DISABLED
	popover = panel(shade,CARD,18 if kind=="dialog" else 10,LINE)
	var inset := 18 if kind=="dialog" else 5
	dialog_scroll = scrollbox(popover)
	dialog_scroll.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	dialog_scroll.follow_focus = true
	dialog_scroll.offset_left = inset
	dialog_scroll.offset_top = inset
	dialog_scroll.offset_right = -inset
	dialog_scroll.offset_bottom = -inset
	var items := column(dialog_scroll,10 if kind=="dialog" else 0)
	dialog_items = items
	items.minimum_size_changed.connect(position_dialog)
	if kind=="dialog":
		var title_row := HBoxContainer.new()
		items.add_child(title_row)
		label_at(title_row,title,17,INK,590).size_flags_horizontal = SIZE_EXPAND_FILL
		icon_button(title_row,"X","Close",close_dialog).custom_minimum_size = Vector2(30,30)
	position_dialog()
	return items

func position_dialog():
	if not popover:
		return
	var h: float = dialog_items.get_combined_minimum_size().y
	match dialog_kind:
		"options":
			var menu_width := minf(258,main.size.x-36)
			place(popover,main.position.x+main.size.x-menu_width-18,46,menu_width,minf(size.y-58,h+10))
		_:
			var w := minf(480,size.x-36)
			h = minf(size.y-24,h+36)
			place(popover,(size.x-w)/2,(size.y-h)/2,w,h)

func note(parent: Node, message: String):
	var text := label_at(parent,message,14,DIM)
	text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	text.text_overrun_behavior = TextServer.OVERRUN_NO_TRIMMING

func field(parent: Node,hint: String) -> LineEdit:
	var input := LineEdit.new()
	style_editor(input,14)
	var well := surface(BG,8,LINE)
	well.content_margin_left = 10
	well.content_margin_right = 10
	input.add_theme_stylebox_override("normal",well)
	input.placeholder_text = hint
	input.custom_minimum_size.y = 38
	parent.add_child(input)
	input.grab_focus()
	return input

func results(parent: Node) -> VBoxContainer:
	var scroll := scrollbox(parent)
	scroll.custom_minimum_size.y = 212
	return column(scroll)

func service_notice(feature: String):
	var items := dialog(feature)
	note(items,feature+" is available in the main Frisco app.")
	row(items,"Back to chat","",close_dialog,true)

func retry_picker(id: int):
	var items := dialog("Try with…")
	for provider in models.MODELS:
		row(items,provider+"   ·   "+models.MODELS[provider],"",retry_with.bind(id,provider))

func retry_with(id: int, provider: String):
	close_dialog()
	work.retry(id,provider)

func model_picker():
	var items := dialog("Default model")
	for provider in models.MODELS:
		row(items,provider+"   ·   "+models.MODELS[provider],"Check" if provider==models.primary else "",choose_model.bind(provider))
	note(items,"New requests use this model. Work already running keeps its model. For one request, say “Claude, summarize this.”")
	row(items,"Provider keys","",provider_keys)

func choose_model(provider: String):
	if models.choose(provider)!=OK:
		note(dialog("Default model"),"Couldn’t save the preference.")
		return
	close_dialog()
	update_draft()

func key_status(provider: String) -> String:
	if models.saved_key(provider): return "Saved"
	if OS.get_environment(models.ENV[provider]): return "Environment"
	return "Add key"

func provider_keys():
	var items := dialog("Provider keys")
	for provider in models.MODELS:
		row(items,provider,"",key_editor.bind(provider),false,14,key_status(provider))
	note(items,"Keys are stored as plain text in ~/Library/Application Support/Frisco/.env. Each provider bills API usage separately. Saved keys take priority over environment variables.")
	row(items,"Default model · "+models.primary,"",model_picker)

func key_editor(provider: String, back := Callable()):
	if not back.is_valid(): back=provider_keys
	var items := dialog(provider+" API key")
	var input := field(items,"Paste API key")
	input.secret = true
	if provider=="OpenAI":
		note(items,"OpenAI chat and Astra 3D scans share this key. Saving a key does not enable scans or change your chat model.")
	var status := label_at(items,"Saved in your local .env file.",13,DIM)
	var save := func():
		var secret := input.text.strip_edges()
		if not secret or secret.contains("\n") or secret.contains("\r"):
			status.text = "Enter a single API key."
			return
		if not models.save_key(provider,secret):
			status.text = "Couldn’t save the key. Check file permissions."
			return
		input.clear()
		back.call()
	row(items,"Save key","Check",save)
	input.text_submitted.connect(func(_text): save.call())
	row(items,"Cancel","",back)

func settings():
	var items := dialog("Settings")
	var choices := HBoxContainer.new()
	items.add_child(choices)
	label_at(choices,"Appearance",14,INK,550).size_flags_horizontal = SIZE_EXPAND_FILL
	var group := ButtonGroup.new()
	for mode in ["Light","Dark"]:
		var choice := Button.new()
		choice.text = mode
		choice.toggle_mode = true
		choice.button_group = group
		choice.button_pressed = appearance.light == (mode == "Light")
		choice.custom_minimum_size = Vector2(64,32)
		choice.pressed.connect(appearance.choose.bind(mode == "Light"))
		choices.add_child(choice)
	var motion_choices := HBoxContainer.new()
	items.add_child(motion_choices)
	label_at(motion_choices,"Canvas motion",14,INK,550).size_flags_horizontal = SIZE_EXPAND_FILL
	var motion_group := ButtonGroup.new()
	for mode in ["System","Full","Off"]:
		var choice := Button.new()
		choice.text = mode
		choice.toggle_mode = true
		choice.button_group = motion_group
		choice.button_pressed = appearance.motion==mode.to_lower()
		choice.custom_minimum_size = Vector2(64,32)
		choice.pressed.connect(appearance.choose_motion.bind(mode.to_lower()))
		motion_choices.add_child(choice)
	row(items,"Default model · "+models.primary,"",model_picker,false,14,"⌘⇧M")
	row(items,"Provider keys","",provider_keys)
	var scanner = get("looks")
	if scanner: row(items,"3D scans","",scanner.settings,false,14,"Astra" if scanner.astra else "Local")
	note(items,"Google receives dictation audio and web search queries. Your selected provider can receive chat history, attachments, Canvas content, page source, file excerpts and the names of items you look at. Eye video stays local. Projects save chats, drafts and attachments on this Mac.")
	row(items,"Enter to send","Check" if enter_sends else "",func():
		enter_sends = not enter_sends
		settings())
	note(items,"⌘ Return always sends. Shift Return starts a new line.")
	row(items,"Toggle fullscreen","PanelLeft",func():
		close_dialog()
		toggle_fullscreen())

func export_chat():
	close_dialog()
	var body := current.markdown()
	DisplayServer.file_dialog_show("Export Markdown","",current.title.validate_filename()+".md",
		false,DisplayServer.FILE_DIALOG_MODE_SAVE_FILE,["*.md"],func(ok,paths,_filter):
			if not ok: return
			var file := FileAccess.open(paths[0],FileAccess.WRITE)
			if not file or not file.store_string(body):
				note(dialog("Export failed"),"Choose a writable location and try again."))

func toggle_fullscreen():
	var win := get_window()
	win.mode = Window.MODE_WINDOWED if win.mode == Window.MODE_FULLSCREEN else Window.MODE_FULLSCREEN

func _input(event: InputEvent):
	if gaze_view and gaze_view.stage != "tracking": return
	if not event is InputEventKey or not event.pressed or event.echo:
		return
	var cmd: bool = event.is_command_or_control_pressed()
	if gaze_view and not shade and not voice and cmd and event.alt_pressed and event.keycode == KEY_G:
		gaze_view.refresh_tracking(event.shift_pressed)
	elif event.keycode==KEY_ESCAPE:
		if shade: close_dialog()
		elif editing!=-1: cancel_edit()
		else: return
	elif event.keycode==KEY_F11:
		toggle_fullscreen()
	elif event.keycode in [KEY_ENTER,KEY_KP_ENTER] and not shade and editor.has_focus() and not editor.has_ime_text() and not event.shift_pressed and (enter_sends or cmd):
		submit()
	else:
		return
	get_viewport().set_input_as_handled()

func toggle_dictation():
	if voice:
		voice.stop()
		return
	voice_chat = current
	voice_prefix = editor.text
	voice = preload("res://dictation.gd").new()
	add_child(voice)
	var session:=voice
	var prefix:=voice_prefix
	voice.status.connect(func(message):
		if session!=voice: return
		voice_label.text = message
		mic.tooltip_text = message)
	voice.transcript.connect(func(words):
		var space := " " if prefix and not prefix.right(1) in [" ", "\n", "\t"] and words else ""
		session.draft = prefix + space + words
		if session!=voice: return
		voice_chat.draft = session.draft
		if voice_chat == current:
			editor.text = voice_chat.draft
			editor.set_caret_line(editor.get_line_count()-1)
			editor.set_caret_column(editor.get_line(editor.get_caret_line()).length()))
	voice.finished.connect(func(error):
		if session!=voice:
			session.queue_free()
			return
		voice = null
		voice_chat = null
		mic.tooltip_text = "Dictate"
		update_draft()
		layout()
		if error: note(dialog("Dictation"),error)
		session.queue_free())
	update_draft()
	layout()
	start_dictation_session(voice)

func start_dictation_session(session):
	session.start()

func toggle_gaze():
	if gaze_view:
		gaze_view.stop()
	else:
		start_gaze(mouse_gaze_default)

func start_gaze(use_mouse: bool):
	if not use_mouse: close_dialog()
	var layer := CanvasLayer.new()
	layer.layer = 20
	add_child(layer)
	gaze_view = preload("res://gaze.gd").new()
	gaze_view.mouse_mode = use_mouse
	gaze_view.theme = theme
	layer.add_child(gaze_view)
	highlights.refresh()
	if use_mouse:
		gaze_text.text = "Mouse gaze"
		gaze.tooltip_text = "Stop mouse gaze"
	gaze_view.calibrated.connect(func():
		gaze_text.text = "Stop tracking"
		gaze.tooltip_text = "Stop glasses tracking\n⌥⌘G recenters. ⇧⌥⌘G restores calibration.")
	gaze_view.ended.connect(func():
		gaze_view = null
		highlights.refresh()
		gaze_text.text = "Eye tracking"
		gaze.tooltip_text = "Start mouse gaze" if mouse_gaze_default else "Calibrate eye tracking glasses"
		layer.queue_free())
