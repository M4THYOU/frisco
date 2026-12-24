extends RefCounted

# Add text runs directly. Never parse model text as BBCode or trust a link target.
static var spans := RegEx.create_from_string(r"\x60([^\x60\n]+)\x60|\*\*([^*\n]+)\*\*|__([^_\n]+)__|\[(P?[1-9][0-9]*)\]")
static var bullet := RegEx.create_from_string(r"^(\s*)[-*+]\s+")
static var heading := RegEx.create_from_string(r"^#{1,6}\s+")
static var mono := SystemFont.new()

static func render(ui, label: RichTextLabel, body: String, links: Dictionary, px := 14):
	if mono.font_names.is_empty(): mono.font_names=PackedStringArray(["SF Mono","Menlo","Monaco"])
	label.clear()
	var code := false
	var first := true
	for line in body.split("\n"):
		if line.begins_with("```"):
			code=not code
			continue
		if not first: label.add_text("\n")
		first=false
		if code:
			label.push_font(mono,px-1)
			label.add_text(line)
			label.pop()
			continue
		var title := heading.search(line)!=null
		if title:
			label.push_font(ui.face(px+2,610),px+2)
			line=heading.sub(line,"")
		line=bullet.sub(line,"$1•  ")
		var start := 0
		var last_source = null
		for hit in spans.search_all(line):
			var key := hit.get_string()
			var pos := hit.get_start()
			if hit.get_string(4) and not links.has(key): continue
			label.add_text(line.substr(start,pos-start))
			if hit.get_string(4):
				var source=links[key]
				var hint: String=source.name if source is Dictionary else source
				if pos!=start or source!=last_source:
					label.push_font(ui.face(px-2,480),px-2)
					label.push_meta(key,RichTextLabel.META_UNDERLINE_ALWAYS,hint)
					label.add_text((" " if pos==start and pos>0 else "")+"["+hit.get_string(4).trim_prefix("P")+"]")
					label.pop()
					label.pop()
				last_source=source
			else:
				last_source=null
				if hit.get_string(1):
					label.push_font(mono,px-1)
					label.add_text(hit.get_string(1))
				else:
					label.push_font(ui.face(px,610),px)
					label.add_text(hit.get_string(2)+hit.get_string(3))
				label.pop()
			start=hit.get_end()
		label.add_text(line.substr(start))
		if title: label.pop()
