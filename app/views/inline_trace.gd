extends VBoxContainer

# Only format prose supplied in Gemini's summary parts. Never feed model
# strings to a markup parser that can load resources or create links.
static var spans := RegEx.create_from_string(r"(?<!\\)(?:\x60([^\x60]+)\x60|\*\*(\S(?:.*?\S)??)\*\*|(?<!\w)__(\S(?:.*?\S)??)__(?!\w)|(?<![\w*])\*([^\s*](?:[^*]*?[^\s*])?)\*(?![\w*])|(?<!\w)_([^\s_](?:[^_]*?[^\s_])?)_(?!\w))")
static var heading := RegEx.create_from_string(r"^#{1,6}\s+(.+)$")
var ui
var message: Dictionary
var mono := SystemFont.new()
var disclosure := Button.new()
var entries := VBoxContainer.new()
var processed := 0
var project_count := 0
var summary: RichTextLabel
var source := ""
var summary_start := 0
var shown_at: Array = []
var tool: Button
var payload: VBoxContainer

func _init(workspace):
	ui = workspace
	mono.font_names = PackedStringArray(["SF Mono","Menlo"])
	add_theme_constant_override("separation",3)
	entries.add_theme_constant_override("separation",6)
	disclosure.theme_type_variation = "TraceButton"
	disclosure.material = ui.dock.ink_material
	disclosure.size_flags_horizontal = SIZE_SHRINK_BEGIN
	disclosure.add_theme_font_size_override("font_size",13)
	disclosure.toggle_mode = true
	disclosure.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	disclosure.accessibility_name = "Reasoning"
	add_child(disclosure)
	add_child(entries)

func configure(turn: Dictionary):
	message = turn
	disclosure.button_pressed = turn.get("reasoning_open",false)
	disclosure.toggled.connect(toggle_reasoning)
	# Rendering the transcript again must not restart an older status.
	if turn.has("shown_at"): shown_at = turn.get_or_add("status_times",[])
	refresh()

func toggle_reasoning(opened: bool):
	message.reasoning_open = opened
	update_fades(Time.get_ticks_msec())

func field(parent: Node, code := false) -> RichTextLabel:
	var text := RichTextLabel.new()
	text.theme_type_variation = "MutedRichText"
	text.material = ui.dock.ink_material
	text.add_theme_font_override("normal_font",mono if code else ui.face(13))
	text.add_theme_font_size_override("normal_font_size",12 if code else 13)
	text.add_theme_font_size_override("italics_font_size",13)
	text.add_theme_constant_override("line_separation",2)
	text.selection_enabled = true
	text.fit_content = true
	text.scroll_active = false
	parent.add_child(text)
	return text

# Some Canvas turns include a draft of the structured response in the summary.
# Hide the envelope as it streams, keeping the original provider parts intact.
static var envelope := RegEx.create_from_string(r'(?m)^\s*(?:`{3}(?:json)?\s*)?\{\s*(?:"(?:reply|action|title|sections|changes|edits|research|pages|after|supersedes|motion|target|user_tabs|reply_tabs|message_links)"\s*:|(?:"[a-z_]*"?)?\s*\z)')

static func summary_prose(value: String) -> String:
	var start := 0
	var prose := ""
	var found := envelope.search(value)
	while found:
		prose += value.substr(start,found.get_start()-start)
		var brace := value.find("{",found.get_start())
		var depth := 1
		var end := brace+1
		while end<value.length() and depth:
			match value[end]:
				"{": depth += 1
				"}": depth -= 1
				'"':
					var chars := preload("res://canvas_document.gd").json_chars.search(value,end+1)
					end = chars.get_end()
					if end>=value.length() or value[end]!='"': return prose.strip_edges()
			end += 1
		if depth: return prose.strip_edges()
		# Later provider prose can follow a complete, fenced draft.
		if value.substr(found.get_start(),brace-found.get_start()).contains("```"):
			while end<value.length() and value[end] in [" ","\t","\r","\n"]: end += 1
			if value.substr(end,3)=="```": end += 3
		start = end
		found = envelope.search(value,start)
	return (prose+value.substr(start)).strip_edges()

# Consecutive provider summaries can share one step. Break on paragraphs,
# keeping a heading with its body and a fenced code block intact.
static func status_blocks(value: String) -> PackedStringArray:
	var blocks := PackedStringArray()
	var block := ""
	var fence := ""
	var heading_only := false
	for raw in summary_prose(value).split("\n"):
		var line := raw.strip_edges()
		if fence:
			if line == fence: fence = ""
		elif line.is_empty():
			if block and not heading_only:
				blocks.append(block)
				block = ""
			continue
		elif line.begins_with("```") or line.begins_with("~~~"):
			fence = line.left(3)
		heading_only = block.is_empty() and (heading.search(line) != null
			or (line.begins_with("**") and line.ends_with("**"))
			or (line.begins_with("__") and line.ends_with("__")))
		if block: block += "\n"
		block += raw
	if block: blocks.append(block)
	return blocks

func format_summary(value: String):
	source = value
	var blocks := status_blocks(value)
	# A partial code fence can turn out to be the hidden response envelope.
	while entries.get_child_count() > summary_start + blocks.size():
		var obsolete := entries.get_child(-1)
		entries.remove_child(obsolete)
		obsolete.queue_free()
		shown_at.pop_back()
	for i in blocks.size():
		var index := summary_start+i
		if index == entries.get_child_count():
			summary = field(entries)
			summary.accessibility_name = "Reasoning summary"
			if index == shown_at.size(): shown_at.append(Time.get_ticks_msec())
		else:
			summary = entries.get_child(index)
			if summary.get_meta("prose") == blocks[i]: continue
			# Only the paragraph still receiving text gets more reading time.
			shown_at[index] = Time.get_ticks_msec()
		summary.set_meta("prose",blocks[i])
		draw_summary(summary,blocks[i],ui,mono)

func update_fades(now: int):
	var summary_alpha := 0.0
	var any_visible := false
	# Keep tool events visible even with the prose disclosure folded.
	var expanded: bool = disclosure.button_pressed and ui.dock.mode==ui.dock.Mode.HISTORY
	for i in entries.get_child_count():
		var entry := entries.get_child(i)
		entry.modulate.a = ui.dock.opacity_for(shown_at[i],now)
		if entry is RichTextLabel:
			summary_alpha = maxf(summary_alpha,entry.modulate.a)
			entry.visible = expanded
		else:
			entry.visible = entry.modulate.a > 0
		any_visible = any_visible or entry.visible
	disclosure.visible = summary_alpha>0
	disclosure.modulate.a = summary_alpha
	entries.visible = any_visible
	visible = disclosure.visible or any_visible
	disclosure.text = ("⌄  " if expanded else "›  ") + "Reasoning"

static func draw_summary(summary: RichTextLabel, value: String, ui, mono: Font):
	summary.clear()
	var fence := ""
	var first := true
	var after_heading := false
	for raw in value.split("\n"):
		var line := raw.strip_edges()
		if fence:
			if line == fence:
				fence = ""
				continue
		elif line.begins_with("```") or line.begins_with("~~~"):
			fence = line.left(3)
			continue
		elif after_heading and line.is_empty():
			continue
		if not first: summary.add_text("\n")
		first = false
		after_heading = false
		if fence:
			summary.push_font(mono,12)
			summary.add_text(raw)
			summary.pop()
			continue
		var match_heading := heading.search(line)
		if match_heading:
			line = match_heading.get_string(1)
			summary.push_font(ui.face(13,590),13)
			after_heading = true
		elif line.begins_with("- ") or line.begins_with("* "):
			line = "• " + line.substr(2)
		var end := 0
		for span in spans.search_all(line):
			summary.add_text(line.substr(end,span.get_start()-end))
			var part := 1
			while span.get_start(part)<0: part += 1
			if part==1: summary.push_font(mono,12)
			elif part<=3:
				summary.push_font(ui.face(13,590),13)
				if span.get_string()==line: after_heading = true
			else: summary.push_italics()
			summary.add_text(span.get_string(part))
			summary.pop()
			end = span.get_end()
		summary.add_text(line.substr(end))
		if match_heading: summary.pop()

func caption(button: Button):
	button.text = button.accessibility_name + ("   ⌃" if button.button_pressed else "   ⌄")

func start_tool(index: int, label: String):
	tool = Button.new()
	tool.theme_type_variation = "TraceButton"
	tool.material = ui.dock.ink_material
	tool.alignment = HORIZONTAL_ALIGNMENT_LEFT
	tool.size_flags_horizontal = SIZE_SHRINK_BEGIN
	tool.add_theme_font_size_override("font_size",12)
	tool.toggle_mode = true
	tool.accessibility_name = label
	tool.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	tool.tooltip_text = "Show or hide code and output"
	# Code and its returned output share a single expandable activity.
	var entry = ui.column(entries,4)
	entry.add_child(tool)
	if entry.get_index() == shown_at.size(): shown_at.append(Time.get_ticks_msec())
	payload = ui.column(entry,4)
	var opened: Dictionary = message.get_or_add("open_tools",{})
	tool.button_pressed = opened.get(index,false)
	payload.visible = tool.button_pressed
	caption(tool)
	tool.toggled.connect(caption.bind(tool).unbind(1))
	tool.toggled.connect(payload.set_visible)
	tool.toggled.connect(func(showing: bool): opened[index] = showing)

func source_link(title: String, url: String):
	if not (url.begins_with("https://") or url.begins_with("http://")): return
	var link: Button = ui.action(payload,title,OS.shell_open.bind(url))
	link.theme_type_variation = "TraceButton"
	link.material = ui.dock.ink_material
	link.alignment = HORIZONTAL_ALIGNMENT_LEFT
	link.add_theme_font_size_override("font_size",12)
	link.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	link.text = title
	link.tooltip_text = url

func refresh():
	var steps: Array = message.trace.steps
	if steps.is_empty():
		hide()
		return
	var previous_count := processed
	var follow: bool = ui.current and ui.current.runs.has(message.get("run")) and ui.transcript.is_visible_in_tree() and ui.at_bottom()
	# Gemini appends steps and can extend the last summary in place.
	if processed and steps[processed-1].kind=="summary" and source!=steps[processed-1].text:
		format_summary(steps[processed-1].text)
	while processed<steps.size():
		var step: Dictionary = steps[processed]
		match step.kind:
			"summary":
				summary_start = entries.get_child_count()
				format_summary(step.text)
			"code":
				start_tool(processed,str(step.label).capitalize() + " code")
				field(payload,true).text = step.text
			"project":
				if processed==0 or steps[processed-1].kind!="project":
					start_tool(processed,step.label)
					project_count=0
					tool.tooltip_text = "Show project activity"
				project_count+=1
				if project_count>1:
					tool.accessibility_name="Project activity · %d steps"%project_count
					caption(tool)
					if ui.current.runs.has(message.get("run")): shown_at[tool.get_parent().get_index()]=Time.get_ticks_msec()
				field(payload).text = step.label+"\n"+step.text
			"web":
				var detail: String = step.text.get_slice("\n",0)
				if detail.begins_with("https://") or detail.begins_with("http://"):
					detail = detail.get_slice("/",2)
				if step.get("evidence",{}).has("page"): detail+=" · p. %d" % step.evidence.page
				start_tool(processed,step.label + "  " + detail.left(48))
				tool.clip_text = true
				tool.size_flags_horizontal = SIZE_FILL
				tool.tooltip_text = "Show web activity and sources"
				if step.text: field(payload).text = step.text
				for item in step.get("sources",[]):
					var name: String = item.title if item.title else item.url.get_slice("/",2)
					source_link("[%d]  %s  ↗" % [item.id,name],item.url)
				for query in step.get("queries",[]):
					source_link("Google  ·  "+query,"https://www.google.com/search?q="+query.uri_encode())
			"visual":
				start_tool(processed,step.label)
				tool.tooltip_text = "Show visual check"
				field(payload).text = step.text if step.text else "3D views · "+", ".join(step.views)
			"project":
				if entries.get_child_count()==shown_at.size(): shown_at.append(Time.get_ticks_msec())
				var activity: Label=ui.label_at(entries,step.label,13,ui.DIM)
				activity.material=ui.dock.ink_material
			"result":
				if processed==0 or steps[processed-1].kind!="code":
					start_tool(processed,"Tool output")
				else:
					if processed == previous_count:
						shown_at[tool.get_parent().get_index()] = Time.get_ticks_msec()
					tool.accessibility_name = "Ran " + str(steps[processed-1].label).capitalize()
				if step.label!="OUTCOME_OK": tool.accessibility_name += " · " + str(step.label).capitalize()
				caption(tool)
				ui.label_at(payload,"Output",12,ui.DIM,540)
				field(payload,true).text = step.text
		processed += 1
	update_fades(Time.get_ticks_msec())
	if follow:
		ui.current.offset = -1
		ui.restore_scroll(ui.current)
