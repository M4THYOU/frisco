extends RefCounted

# Only complete, independently valid pieces of a new interface can be
# previewed. This scanner never executes a command or edits an existing tab.
# Track string escapes and nesting so text inside a document stays inert.
var offset := 0
var stack := []
var quote := -1
var escaped := false
var field := ""
var member := ""
var index := 0
# Only a positive, leading chat declaration can release prose before EOF.
# Empty operation arrays cannot rule out another operation later in the stream.
static var chat_prefix := RegEx.create_from_string(r'^\s*\{\s*"chat_only"\s*:\s*true\s*,\s*"reply"\s*:\s*"')
var ready := {}
var last := -1

func feed(raw: String) -> Dictionary:
	if raw.length()<offset or raw.length()>1000000: return {}
	while offset<raw.length():
		var i:=offset
		var c:=raw[i]
		offset+=1
		if quote>=0:
			if escaped: escaped=false
			elif c=="\\": escaped=true
			elif c=='"':
				field=raw.substr(quote+1,i-quote-1)
				quote=-1
			elif c==">" and member=="html" and stack==["","work","entry"] and closed.search(raw.substr(maxi(quote,i-14),mini(i-quote,14)+1)):
				ready={"start":start,"end":offset,"tail":'" }',"index":index}
			continue
		if c=='"':
			quote=i
		elif c==":":
			member=field
		elif c in ["[","{"]:
			if stack==["","work"] and c=="{":
				start=i
				member="entry"
			stack.append(member)
			member=""
		elif c in ["}","]"]:
			if stack.is_empty(): return {}
			stack.pop_back()
			if c=="}" and stack==["","work","entry","nodes"]:
				ready={"start":start,"end":offset,"tail":"]}","index":index}
			elif c=="}" and stack==["","work"]:
				ready={"start":start,"end":offset,"tail":"","index":index}
				index+=1
			member=""
		elif c==",":
			member=""
	if stack.is_empty() or not ready or (last>=0 and Time.get_ticks_msec()-last<125): return {}
	last=Time.get_ticks_msec()
	var chunk := ready
	ready={}
	var parser:=JSON.new()
	if parser.parse(raw.substr(chunk.start,chunk.end-chunk.start)+chunk.tail)!=OK: return {}
	var op=parser.data
	if not op is Dictionary or op.get("op")!="create" or not op.get("title") or not (op.get("nodes") or op.get("html")): return {}
	return {"index":chunk.index,"op":op}

var start := 0
static var closed:=RegEx.create_from_string(r"(?i)</(?:h[1-6]|div|p|main|section|header|footer|article|aside|nav|svg|table|ul|li|tr|span|figure|button)>$")
