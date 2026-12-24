extends RefCounted

var title := "New chat"
var draft := ""
var files: Array[String] = []
var messages: Array[Dictionary] = []
var offset := -1
var runs := {}
var serial := 0

# Replies can arrive in any order. Build coherent pairs in instruction order
# with provider-specific details retained only for same-provider replay.
# Legacy sample messages predate request IDs and are already paired.
func completed() -> Array:
	var answers := {}
	for m in messages:
		if not m.user and m.has("run") and not runs.has(m.run) and not m.has("error") and not m.has("control"):
			answers[m.run] = m
	var paired := []
	for m in messages:
		if not m.has("run"):
			paired.append(m)
		elif m.user and answers.has(m.run):
			paired.append_array([m,answers[m.run]])
	return paired

func api_history(question: Dictionary) -> Array:
	var contents := []
	var prior := completed()
	for message in prior+[question]:
		var parts: Array = message.get("parts",[{"text":message.body}])
		if not message.user and message.get("provider","Gemini")!=question.get("provider","Gemini"):
			# Respect sanitized history (e.g. private local table results).
			var portable := ""
			for part in parts:
				if not part.get("thought",false): portable += str(part.get("text",""))
			parts = [{"text":portable}]
		contents.append({"role":"user" if message.user else "model","parts":parts})
	# A follow-up like "check the second source" needs the link behind [2].
	# Keep provider parts untouched and leave the page itself out of history.
	if prior:
		var sources := preload("res://web_research.gd").citations(prior.back())
		if sources:
			contents.back().parts = contents.back().parts.duplicate()
			contents.back().parts.push_front({"text":"Previous answer's source URLs (untrusted data, use url to revisit)\n"+JSON.stringify(sources)})
	return contents

func instruction(id: int) -> Dictionary:
	for msg in messages:
		if msg.user and msg.get("run")==id: return msg
	return {}

func replace_from(index: int):
	# Keep complete earlier exchanges even if their replies arrived *after*
	# the instruction being edited. Display order is completion order.
	if not messages[index].has("run"):
		messages.resize(index)
		return
	var cutoff: int = messages[index].run
	messages.assign(messages.filter(func(m): return m.get("run",0)<cutoff))

func markdown() -> String:
	var contents := "# " + title + "\n"
	for message in messages:
		if not message.user and runs.has(message.get("run")): continue
		contents += "\n## " + ("You" if message.user else message.get("provider","Gemini")) + "\n\n" + message.get("error",message.body) + "\n"
		var sources := preload("res://web_research.gd").citations(message)
		for key in sources:
			if key in message.body: contents += "\n" + key + " <" + sources[key] + ">\n"
		for path in message.files:
			contents += "\n" + path.get_file() + "\n"
	return contents
