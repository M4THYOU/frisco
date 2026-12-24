extends RefCounted

# The project store belongs to the native workspace. Neither the model nor
# the file reader can set source paths, project IDs or the active project.
const Document = preload("res://canvas_document.gd")
const ROOT := "user://projects"
const DEFAULT := "default"
const UNTITLED := "Untitled project"
static var test_root := ""
static var switching := false
var ui
var root := ""
var id := ""
var directory := ""
var title := UNTITLED
var folders: Array[String] = []
var restored := {}
var previous = null
var warning := ""
var enabled := false
var timer: Timer

func _init(workspace):
	ui = workspace

func valid_id(key: String) -> bool:
	return key==DEFAULT or (key.length()==16 and key.is_valid_hex_number(false) and not key.begins_with("-"))

func read(path: String):
	if not FileAccess.file_exists(path): return null
	var file := FileAccess.open(path,FileAccess.READ)
	return file.get_var(false) if file else null

func write(path: String, data) -> bool:
	var temp := path+".tmp"
	var file := FileAccess.open(temp,FileAccess.WRITE)
	if not file: return false
	var ok := file.store_var(data,false)
	file.close()
	return ok and DirAccess.rename_absolute(temp,path)==OK

func prepare():
	if ui.canvas.document.path!=Document.PATH: return
	if not test_root and ("-s" in OS.get_cmdline_args() or "--script" in OS.get_cmdline_args()): return
	root = test_root if test_root else ROOT
	var key = read(root+"/current")
	id = key if key is String and valid_id(key) else DEFAULT
	directory = root.path_join(id)
	if id!=DEFAULT or test_root:
		ui.canvas.document.path = directory+"/canvas.json"
		ui.design.recent = ""
		ui.design.recent_path = directory+"/website.cfg"
	if DirAccess.make_dir_recursive_absolute(directory)!=OK:
		warning = "Couldn’t create the project folder. Changes may not persist."
		return
	var path := directory+"/workspace"
	if FileAccess.file_exists(path):
		var state = read(path)
		if not valid(state):
			warning = "Couldn’t read this project. The original workspace has been left untouched."
			return
		restored = state
	enabled = true

func valid(state) -> bool:
	if not state is Dictionary or state.get("version")!=1: return false
	for key in ["title","url","website","page_title"]:
		if not state.get(key) is String: return false
	if state.website and not state.website.begins_with("/"): return false
	if not state.get("history") is bool: return false
	for key in ["files","readers","zoom","derived","scroll","chat"]:
		if not state.get(key) is Dictionary: return false
	for key in ["folders","library","opened","closed"]:
		if not state.get(key) is Array: return false
	var chat: Dictionary = state.chat
	if not chat.get("messages") is Array or not chat.get("files") is Array or not chat.get("draft") is String: return false
	if not chat.get("before_files") is Array or not chat.get("before") is String or not chat.get("title") is String: return false
	for key in ["offset","serial","editing"]:
		if not chat.get(key) is int: return false
	if chat.editing < -1 or chat.editing>=chat.messages.size(): return false
	for msg in chat.messages:
		if not msg is Dictionary or not msg.get("body") is String or not msg.get("files") is Array or not msg.get("user") is bool: return false
	for key in state.files:
		if not key is String or not key.begins_with("file-") or not valid_id(key.substr(5)): return false
		if not state.files[key] is String or not state.files[key].begins_with("/") or not state.readers.get(key) is Dictionary: return false
	if state.get("active") not in state.opened: return false
	var studio = state.get("studio",{})
	if not studio is Dictionary or not ui.studio.valid(studio): return false
	var tools = studio.get("tools",{})
	var trees = state.get("folder_tabs",{})
	if not trees is Dictionary: return false
	for id in trees:
		if not id is String or not id.begins_with("folder-") or not valid_id(id.substr(7)): return false
		var tree = trees[id]
		if not tree is Dictionary or not tree.get("path") is String or tree.path not in state.folders: return false
		if not tree.get("expanded") is Dictionary or not tree.get("offset") is int: return false
	var seen := {}
	for key in state.opened+state.closed:
		if not key is String or seen.has(key): return false
		if key not in [ui.tabs.FIRST,ui.tabs.WEB] and not state.files.has(key) and not trees.has(key) and not tools.has(key) and (key==DEFAULT or not valid_id(key)): return false
		seen[key] = true
	return seen.has(ui.tabs.FIRST) and seen.has(state.get("last_text")) and state.last_text!=ui.tabs.WEB and not trees.has(state.last_text) and not state.files.has(state.last_text) and not tools.has(state.last_text)

func show_warning():
	ui.note(ui.dialog("Project storage"),warning)

func restore():
	if not enabled:
		if warning: show_warning.call_deferred()
		return
	var tabs = ui.tabs
	var chat = ui.chats.front()
	if id!=DEFAULT:
		var config := ConfigFile.new()
		if config.load(ui.design.recent_path)==OK:
			ui.design.recent = config.get_value("project","directory","")
		if not FileAccess.file_exists(tabs.base) and not tabs.documents[tabs.FIRST].warning:
			tabs.documents[tabs.FIRST].versions = [tabs.BLANK.duplicate(true)]
		chat.title = "New chat"
		chat.messages.clear()
	if restored:
		var state := restored
		title = state.title
		folders.assign(state.folders)
		ui.library.assign(state.library)
		tabs.opened = state.opened
		tabs.closed = state.closed
		tabs.active = state.active
		tabs.last_text = state.last_text
		tabs.files = state.files
		tabs.folders = state.get("folder_tabs",{})
		tabs.reader_state = state.readers
		tabs.scroll = state.scroll
		tabs.magnification = state.zoom
		if state.get("widths") is Dictionary: tabs.widths = state.widths
		tabs.derived_from = state.derived
		tabs.page_title = state.page_title
		ui.studio.restore(state.get("studio",{}))
		for key in tabs.opened+[tabs.last_text]: tabs.load_document(key)
		ui.last_url = state.url
		if state.website:
			ui.design.recent = state.website
			ui.design.directory = state.website
			ui.design.pending = true
		chat.messages.assign(state.chat.messages)
		chat.files.assign(state.chat.files)
		chat.title = state.chat.title
		chat.draft = state.chat.draft
		chat.serial = state.chat.serial
		chat.offset = state.chat.offset
		ui.editing = state.chat.editing
		ui.draft_before_edit = state.chat.before
		ui.files_before_edit.assign(state.chat.before_files)
	ui.canvas.document = tabs.documents[tabs.last_text]
	ui.canvas.render()
	ui.get_window().title = title+" — Frisco"
	timer = Timer.new()
	ui.add_child(timer)
	timer.timeout.connect(save)
	timer.start(0.4)

func resume():
	if restored.get("history"): ui.dock.open()
	if restored:
		# Wait for both scroll containers to lay out before sampling them.
		await ui.get_tree().process_frame
		if not is_instance_valid(ui) or not ui.is_inside_tree(): return
		await ui.get_tree().process_frame
		if not is_instance_valid(ui) or not ui.is_inside_tree(): return
	restored = {}
	save()

func suggest(value: String):
	if title!=UNTITLED or not value.strip_edges(): return
	title = value.replace("\n"," ").replace("\r"," ").strip_edges().left(70)
	ui.get_window().title = title+" — Frisco"

func messages(chat) -> Array:
	var records := []
	for msg in chat.messages:
		# Keep provider signatures and attachments. Tracking samples, speech
		# bindings, live controls and streaming timers are session-only.
		var item := {}
		for key in ["user","body","files","parts","run","tab_ids","trace","error","parallel","project_source","project_links","report_tab","report_key","report_context","reversible","results","tool_change"]:
			if msg.has(key): item[key] = msg[key]
		if item.has("trace") and chat.runs.has(msg.get("run")) and chat.runs[msg.run].project_tools.rounds:
			item.erase("trace")
		if not msg.user and chat.runs.has(msg.get("run")):
			item.error = "Interrupted when the project closed."
		records.append(item)
	# A rolling window in the existing workspace, never an append-only log.
	var remaining := 64
	for i in range(records.size()-1,-1,-1):
		var msg: Dictionary=chat.messages[i]
		if not msg.user: continue
		if remaining>0 and msg.has("gaze_debug") and var_to_bytes(msg.gaze_debug).size()<=2000:
			records[i].gaze_debug=msg.gaze_debug
		remaining-=1
	return records

func snapshot() -> Dictionary:
	var tabs = ui.tabs
	var chat = ui.current
	var history: bool = ui.dock.mode==ui.dock.Mode.HISTORY
	ui.remember_scroll()
	if history: chat.offset = -1 if ui.at_bottom() else ui.transcript.scroll_vertical
	if chat.title!="New chat" and not chat.title.begins_with("Sample ·"): suggest(chat.title)
	for key in tabs.opened:
		if title!=UNTITLED: break
		if key!=tabs.WEB and tabs.title(key)!="New tab" and tabs.title(key)!=preload("res://opening_conversation.gd").CANVAS.title:
			suggest(tabs.title(key))
	var readers := {}
	for key in tabs.reader_state:
		readers[key] = tabs.reader_state[key].duplicate()
		readers[key].erase("analysisToken")
	var url: String = ui.last_url
	var website := ""
	if ui.design.pending or (is_instance_valid(ui.page_surface) and ui.page_surface==ui.design.pane and (not ui.design.origin or ui.page_surface.url.begins_with(ui.design.origin))):
		website = ui.design.directory
	elif is_instance_valid(ui.page_surface) and ui.page_surface.url and not ui.page_surface.url.begins_with(ui.page_surface.example):
		url = ui.page_surface.url
	return {"version":1,"studio":ui.studio.snapshot(),"title":title,"folders":folders,"library":ui.library,
		"opened":tabs.opened,"closed":tabs.closed,"active":tabs.active,"last_text":tabs.last_text,
		"files":tabs.files,"folder_tabs":tabs.folders,"readers":readers,"widths":tabs.widths,"zoom":tabs.magnification,"derived":tabs.derived_from,
		"scroll":tabs.scroll,"page_title":tabs.page_title,"website":website,"url":url,
		"history":history,"chat":{"messages":messages(chat),"files":chat.files,"draft":ui.editor.text,
		"title":chat.title,"serial":chat.serial,"offset":chat.offset,"editing":ui.editing,
		"before":ui.draft_before_edit,"before_files":ui.files_before_edit}}

func save() -> bool:
	if not enabled or not ui.current: return false
	var state := snapshot()
	var fingerprint := hash(state)
	if fingerprint==previous: return true
	if write(directory+"/workspace",state) and write(directory+"/name",title):
		previous = fingerprint
		if warning: ui.tabs.warning = ""
		warning = ""
		return true
	if not warning:
		warning = "Couldn’t save this project. Check the available disk space."
		ui.tabs.warning = warning
		if ui.is_inside_tree(): ui.note(ui.dialog("Project storage"),warning)
	return false

func recent() -> Array:
	var entries := []
	for key in DirAccess.get_directories_at(root):
		if not valid_id(key): continue
		var dir := root.path_join(key)
		var name = read(dir+"/name")
		if name is String:
			entries.append({"id":key,"name":name,"time":FileAccess.get_modified_time(dir+"/workspace")})
	entries.sort_custom(func(a,b): return a.time>b.time)
	return entries

func switch_to(key: String = ""):
	if not enabled or not ui.is_inside_tree(): return
	ui.close_dialog()
	if key==id: return
	if ui.voice or ui.current.runs:
		ui.note(ui.dialog("Switch project"),"Finish or stop the current request first.")
		return
	if not save() or ui.tabs.warning or ui.tabs.documents.values().any(func(doc): return not doc.warning.is_empty()):
		ui.note(ui.dialog("Switch project"),"Couldn’t save all changes. Keep this project open and check storage.")
		return
	if not key: key = Crypto.new().generate_random_bytes(8).hex_encode()
	elif not valid_id(key) or not valid(read(root.path_join(key)+"/workspace")):
		ui.note(ui.dialog("Open project"),"Couldn’t read that project.")
		return
	if not write(root+"/current",key):
		ui.note(ui.dialog("Switch project"),"Couldn’t save the project selection.")
		return
	enabled = false
	switching = true
	if ui.get_tree().change_scene_to_file("res://workspace.tscn")!=OK:
		switching = false
		enabled = true
		write(root+"/current",id)
		ui.note(ui.dialog("Switch project"),"Couldn’t open the workspace.")
