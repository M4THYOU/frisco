extends RefCounted

const Page = preload("res://canvas_page.gd")
# Every version is a plain data snapshot. File paths stay outside this model.
const SCREEN_CONTEXT = """
In Frisco, “my screen”, “this screen”, “what’s on screen” and “what I’m looking at” normally mean the current Canvas.
For a visibility check, answer directly and briefly. When content is available, say yes and name something specific from the current document or webpage. Skip disclaimers about screen sharing, direct access or how you receive the content.
Ground the description in the latest Canvas context. If details are missing, describe what is available without guessing the exact gaze target. If the user explicitly asks about another app, the desktop or screen sharing itself, answer that question accurately.
"""
const LIMIT = 100000
const PATH = "user://canvas.json"
var path := PATH
var versions: Array = []
var cursor := 0
var revision := 0
# Bounded local journal. A user operation (including undo) is a barrier.
# Anonymous and older jobs can never overwrite a newer instruction.
var journal: Array = []
var warning := ""
var doc: Dictionary:
	get: return versions[cursor]

func source() -> String:
	return doc.get("html","")

func start(seed: Dictionary):
	versions = [seed]
	if path.is_empty() or not FileAccess.file_exists(path): return
	var saved = parse(FileAccess.get_file_as_string(path))
	if saved.get("versions") is Array and saved.versions.size() <= 32 and valid_index(saved.get("cursor"),0,saved.versions.size()-1):
		if saved.versions.all(valid_snapshot):
			versions = saved.versions
			cursor = int(saved.cursor)
			restore_journal(saved)
			return
	warning = "Couldn’t read saved Canvas. Export edits to keep them."
	path = "" # Never overwrite an unreadable document.

static func parse(raw: String) -> Dictionary:
	var json := JSON.new()
	if json.parse(raw) != OK or not json.data is Dictionary: return {}
	return json.data

static func valid_index(i, low: int, high: int) -> bool:
	return (i is int or i is float) and i >= low and i <= high and i == int(i)

# A new, empty tab can be the first undo point. Model replacements still
# require actual content.
static func valid_snapshot(value) -> bool:
	if value is Dictionary and value.has("html"): return Page.valid(value)
	return valid(value) or (value is Dictionary and value.get("sections")==[] and value.get("title") is String and value.title.length()<=180 and not value.title.strip_edges().is_empty())

func rename(title: String):
	title = title.strip_edges()
	if not title or title.length()>180 or title==doc.title: return
	var renamed := doc.duplicate(true)
	renamed.title = title
	commit(renamed)

static func valid(value) -> bool:
	if not value is Dictionary or not value.get("title") is String or not value.get("sections") is Array: return false
	if value.title.strip_edges().is_empty() or value.title.length()>180 or value.sections.is_empty() or value.sections.size()>60: return false
	for s in value.sections:
		if not s is Dictionary or not s.get("heading") is String or not s.get("body") is String: return false
		if s.heading.length()>180 or s.body.strip_edges().is_empty(): return false
	return JSON.stringify(value).length()<=LIMIT

# Build and validate the entire candidate before publishing anything.
func candidate(update: Dictionary) -> Dictionary:
	if not update.get("title") is String or not update.get("sections") is Array: return {}
	var op = update.get("action")
	if op=="keep":
		return doc if update.title=="" and update.sections.is_empty() else {}
	if op not in ["edit","replace"]: return {}
	var next := doc.duplicate(true) if op=="edit" else {"title":"","sections":[]}
	if update.title: next.title = update.title.strip_edges()
	var used := {}
	for s in update.sections:
		if not s is Dictionary or not valid_index(s.get("index"),1,next.sections.size()+1): return {}
		var i := int(s.index)-1
		if used.has(i): return {}
		used[i] = true
		var block := {"heading":s.get("heading"),"body":s.get("body")}
		if i==next.sections.size(): next.sections.append(block)
		else: next.sections[i] = block
	return next if valid(next) else {}

enum Overlap { NONE, REPLAN, STALE }

func overlap(base_revision: int, author: int, keys: Array) -> Overlap:
	if base_revision==revision: return Overlap.NONE
	if not author or not journal or base_revision<journal[0].revision-1: return Overlap.STALE
	var status := Overlap.NONE
	for entry in journal:
		if entry.revision<=base_revision: continue
		if "*" in keys or "*" in entry.keys or keys.any(func(key): return key in entry.keys):
			if not entry.author or entry.author>=author: return Overlap.STALE
			status = Overlap.REPLAN
	return status

func commit(next: Dictionary, author := 0, keys: Array = ["*"]):
	if not valid_snapshot(next) or next == doc: return
	var previous := doc
	versions.resize(cursor+1)
	versions.append(next)
	if versions.size()>32: versions.pop_front()
	select_version(versions.size()-1,author,keys,previous)

# Specific undo is a new change. Invert just this instruction's contribution
# against the latest version. A later overlapping change invalidates the undo.
func inverse(author: int) -> Dictionary:
	if author<=0: return {}
	for entry in journal:
		if entry.author!=author or not entry.has("before"): continue
		var keys: Array = entry.keys
		if "*" in keys: return {"value":entry.before,"keys":["*"]} if entry.revision==revision else {}
		var previous: Dictionary = entry.before
		var next := doc.duplicate(true)
		if doc.has("html"):
			keys = entry.get("ranges",keys)
			# The first layout patch on Trail notes can undo all the way to
			# plain fields. If another patch landed, preserve the newer HTML.
			if not previous.has("html") and entry.revision==revision:
				return {"value":previous,"keys":["*"]}
			var reverse := []
			var delta := 0
			for span in keys:
				if span is String:
					if span!="title" or doc.title!=entry.get("next_title",doc.title): return {}
					next.title = previous.title
					continue
				if not span is Dictionary: return {}
				var start: int = span.start+delta
				reverse.append({"start":start,"end":start+span.replace.length(),"find":span.replace,"replace":span.find})
				delta += span.replace.length()-span.find.length()
			if Page.rebase(reverse,journal,entry.revision,0): return {}
			next.html = Page.splice(doc.html,reverse)
			if "title" in keys:
				if overlap(entry.revision,author,["title"])!=Overlap.NONE: return {}
				reverse.append("title")
			return {"value":next,"keys":reverse} if Page.valid(next) else {}
		if overlap(entry.revision,author,keys)!=Overlap.NONE: return {}
		var removed := []
		for key in keys:
			if key is int:
				if key>previous.sections.size(): removed.append(key-1)
				else: next.sections[key-1] = previous.sections[key-1]
			elif key=="title": next.title=previous.title
			else:
				for i in previous.sections.size():
					if previous.sections[i].heading==key: next.sections[i]=previous.sections[i]
		removed.sort()
		while removed:
			var index: int = removed.pop_back()
			if index!=next.sections.size()-1: return {}
			next.sections.remove_at(index)
		return {"value":next,"keys":keys} if valid_snapshot(next) else {}
	return {}

# Store references to retained versions so selective undo survives a restart
# without duplicating full documents. A discarded version ends that undo.
func saved_journal() -> Array:
	var entries := []
	for entry in journal:
		var item: Dictionary = entry.duplicate()
		if item.has("before"):
			item.index = versions.find(item.before)
			item.erase("before")
		entries.append(item)
	return entries

func restore_journal(saved: Dictionary):
	if not saved.get("journal") is Array or saved.journal.size()>32: return
	var entries := []
	for item in saved.journal:
		if not item is Dictionary or not item.get("keys") is Array: return
		if not valid_index(item.get("revision"),1,2147483647) or not valid_index(item.get("author"),0,2147483647): return
		item.revision = int(item.revision)
		item.author = int(item.author)
		item.erase("before")
		if valid_index(item.get("index"),0,versions.size()-1):
			item.before = versions[int(item.index)]
		item.erase("index")
		for i in item.keys.size():
			if item.keys[i] is float: item.keys[i] = int(item.keys[i])
		entries.append(item)
	journal = entries
	if journal: revision = journal.back().revision

func select_version(index: int, author := 0, keys: Array = ["*"], previous := {}):
	if index<0 or index>=versions.size(): return
	cursor = index
	revision += 1
	journal.append({"revision":revision,"author":author,"keys":keys})
	if previous:
		journal.back().before = previous
		journal.back().next_title = doc.title
	if journal.size()>32: journal.pop_front()
	if path.is_empty(): return
	warning = "Couldn’t save locally. Export to keep this version."
	var file := FileAccess.open(path+".tmp",FileAccess.WRITE)
	if not file: return
	var ok := file.store_string(JSON.stringify({"versions":versions,"cursor":cursor,"journal":saved_journal()}))
	file.close()
	if ok and DirAccess.rename_absolute(path+".tmp",path)==OK: warning=""

func markdown() -> String:
	var text: String = "# "+doc.title+"\n"
	for block in doc.sections:
		if block.heading: text += "\n## "+block.heading+"\n"
		text += "\n"+block.body+"\n"
	return text

# Read only the top-level reply string from an unfinished JSON object.
# Skip quoted values atomically so braces or fake keys in prose stay literal.
static var json_chars := RegEx.create_from_string(r'(?:[^"\\\x00-\x1f]++|\\(?:["\\/bfnrt]|u[0-9a-fA-F]{4}))*')
static var reply_key := RegEx.create_from_string(r'\G"reply"\s*:\s*"')
static var high_surrogate := RegEx.create_from_string(r'(?:^|[^\\])(?:\\\\)*\\u[dD][89aAbB][0-9a-fA-F]{2}$')

static func partial_reply(raw: String) -> String:
	var depth := 0
	var i := 0
	while i < raw.length():
		match raw[i]:
			"{", "[": depth += 1
			"}", "]": depth -= 1
			'"':
				var key := reply_key.search(raw,i) if depth==1 else null
				var start := key.get_end() if key else i+1
				var chars := json_chars.search(raw,start)
				var end := chars.get_end()
				if key:
					var escaped := raw.substr(start,end-start)
					# A surrogate pair can span network events.
					if high_surrogate.search(escaped): escaped = escaped.left(-6)
					var decoded := JSON.new()
					if decoded.parse('"'+escaped+'"')==OK and decoded.data is String:
						return decoded.data
					return ""
				if end==raw.length() or raw[end]!='"': return ""
				i = end
		i += 1
	return ""
