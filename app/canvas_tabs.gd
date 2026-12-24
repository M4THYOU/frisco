extends RefCounted

# The tab order can change while a reply streams. Only stable local IDs identify
# documents. Closed tabs stay addressable by links in the conversation.
const Document = preload("res://canvas_document.gd")
const FIRST := "notes"
const WEB := "page"
const BLANK := {"title":"New tab","sections":[]}
var documents := {}
# A path is granted by the native picker or a drop, never by generated content.
# File references live in the private project store, outside the manifest.
var files := {}
var folders := {}
var tools := {}
var tool_revisions := {}
var building := {}
var derived_from := {} # Project-local IDs only, never filesystem paths.
var reader_state := {}
var magnification := {}
var widths := {}
var engaged := {} # Blank tabs that received a request since this workspace opened.
var opened: Array = [FIRST]
var closed: Array = []
var active := FIRST
var last_text := FIRST
var page_title := "Trail notes"
var scroll := {}
var warning := ""
var base := ""
var manifest := ""
var generation := {}

func start(original):
	base = original.path
	documents[FIRST] = original
	if not base: return
	manifest = base+".tabs"
	if not FileAccess.file_exists(manifest): return
	var state := Document.parse(FileAccess.get_file_as_string(manifest))
	if not valid_state(state):
		warning = "Couldn’t read saved tabs. Tab changes won’t persist."
		manifest = ""
		return
	opened = state.opened
	closed = state.closed
	active = state.active
	last_text = active
	for id in opened: load_document(id)

func valid_state(state: Dictionary) -> bool:
	if not state.get("opened") is Array or not state.get("closed") is Array: return false
	if state.get("active") not in state.opened: return false
	var names := {}
	var pattern := RegEx.create_from_string("^[a-f0-9]{16}$")
	for id in state.opened+state.closed:
		if not id is String or names.has(id) or (id!=FIRST and not pattern.search(id)): return false
		names[id] = true
	return names.has(FIRST)

func save():
	if not manifest: return
	# Keep a document-only fallback independent of the project workspace.
	var ids := opened.filter(is_document)
	var history := closed.filter(is_document)
	if ids.is_empty():
		ids.append(last_text)
		history.erase(last_text)
	var chosen: String = last_text if ids.has(last_text) else ids[0]
	var file := FileAccess.open(manifest+".tmp",FileAccess.WRITE)
	warning = "Couldn’t save the tab list."
	if not file: return
	var ok := file.store_string(JSON.stringify({"opened":ids,"closed":history,"active":chosen}))
	file.close()
	if ok and DirAccess.rename_absolute(manifest+".tmp",manifest)==OK: warning=""

func load_document(id: String):
	if documents.has(id) or not is_document(id): return
	var document := Document.new()
	document.path = base+"."+id if manifest else ""
	document.start(BLANK.duplicate(true))
	documents[id] = document

func is_document(id: String) -> bool:
	return id!=WEB and not folders.has(id) and not files.has(id) and not tools.has(id)

func is_page(id: String) -> bool:
	return is_document(id) and documents.has(id) and documents[id].doc.has("html")

func open_file(path: String) -> String:
	var existing = files.find_key(path)
	if existing!=null:
		if not opened.has(existing):
			closed.erase(existing)
			opened.append(existing)
		return existing
	var id := "file-"+Crypto.new().generate_random_bytes(8).hex_encode()
	files[id] = path
	reader_state[id] = {}
	opened.append(id)
	return id

func open_folder(path: String) -> String:
	for id in folders:
		if folders[id].path==path: return id
	var id := "folder-"+Crypto.new().generate_random_bytes(8).hex_encode()
	folders[id] = {"path":path,"expanded":{},"offset":0}
	opened.append(id)
	return id

func title(id: String) -> String:
	if folders.has(id):
		var path: String = folders[id].path
		return path.get_file() if path.get_file() else path
	if tools.has(id): return tools[id].title.replace("\n"," ").strip_edges()+(" …" if building.has(id) else "")
	if reader_state.get(id,{}).get("detachedReport"): return files[id].get_file().get_basename()+" · Saved analysis"
	if files.has(id): return files[id].get_file().replace("\n"," ").replace("\r"," ")
	if id==WEB: return page_title
	load_document(id)
	return documents[id].doc.title.replace("\n"," ").replace("\r"," ").strip_edges()

func add() -> String:
	var id := Crypto.new().generate_random_bytes(8).hex_encode()
	load_document(id)
	opened.append(id)
	return id

func select(id: String):
	if not opened.has(id):
		if id!=WEB and not closed.has(id): return
		closed.erase(id)
		load_document(id)
		opened.append(id)
	active = id
	if is_document(id): last_text = id
	save()

func close(id: String):
	var index := opened.find(id)
	if index<0: return
	generation[id] = generation.get(id,0)+1
	opened.remove_at(index)
	closed.append(id)
	if opened.is_empty(): add()
	if active==id:
		var parents: Array = derived_from.get(id,[])
		active = parents[0] if parents.size()==1 and opened.has(parents[0]) else opened[mini(index,opened.size()-1)]
	if is_document(active): last_text=active
	elif not opened.has(last_text):
		for other in opened:
			if is_document(other):
				last_text=other
				break
	save()

func move(id: String, index: int):
	if id not in opened or index<0 or index>=opened.size(): return
	opened.erase(id)
	opened.insert(index,id)
	save()

func revision(id: String) -> Array:
	return [generation.get(id,0),documents[id].revision if is_document(id) else tool_revisions.get(id,0)]
