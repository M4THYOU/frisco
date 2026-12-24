extends RefCounted

const MODELS := {"Gemini":"gemini-4-neon","OpenAI":"gpt-5.4","Claude":"claude-sonnet-4-6"}
const ENV := {"Gemini":"GEMINI_API_KEY","OpenAI":"OPENAI_API_KEY","Claude":"ANTHROPIC_API_KEY"}
const FILE := "user://models.cfg"
var primary := "Gemini"
var once := ""

func _init():
	var config := ConfigFile.new()
	if config.load(FILE)==OK:
		var saved = config.get_value("models","primary")
		if saved in MODELS: primary = saved

func choose(provider: String) -> Error:
	if not provider in MODELS: return ERR_INVALID_PARAMETER
	var config := ConfigFile.new()
	config.set_value("models","primary",provider)
	var error := config.save(FILE)
	if error==OK:
		primary = provider
		once = ""
	return error

# One app-owned file, independent of the current project and launch directory.
static var key_file := OS.get_environment("HOME").path_join("Library/Application Support/Frisco/.env")

static func saved_key(provider: String) -> String:
	if not provider in ENV or not FileAccess.file_exists(key_file): return ""
	var prefix: String = ENV[provider]+"="
	for line in FileAccess.get_file_as_string(key_file).split("\n"):
		if line.begins_with(prefix): return line.substr(prefix.length()).strip_edges()
	return ""

static func save_key(provider: String, secret: String) -> bool:
	secret = secret.strip_edges()
	if not provider in ENV or not secret or "\n" in secret or "\r" in secret: return false
	var folder := key_file.get_base_dir()
	if DirAccess.make_dir_recursive_absolute(folder)!=OK: return false
	var prefix: String = ENV[provider]+"="
	var lines := PackedStringArray()
	if FileAccess.file_exists(key_file):
		var previous := FileAccess.open(key_file,FileAccess.READ)
		if not previous: return false
		for line in previous.get_as_text().split("\n",false):
			if not line.begins_with(prefix): lines.append(line)
		previous.close()
	lines.append(prefix+secret)
	# Restrict the empty file before writing secrets. Replace atomically for concurrent readers.
	var path := key_file+"."+Crypto.new().generate_random_bytes(12).hex_encode()
	var file := FileAccess.open(path,FileAccess.WRITE)
	if not file: return false
	var ok := FileAccess.set_unix_permissions(path,FileAccess.UNIX_READ_OWNER | FileAccess.UNIX_WRITE_OWNER)==OK
	if ok: ok = file.store_line("\n".join(lines))
	file.close()
	if ok and DirAccess.rename_absolute(path,key_file)==OK: return true
	DirAccess.remove_absolute(path)
	return false

static func read_key(result: Array, provider: String):
	var key := saved_key(provider)
	if not key: key = OS.get_environment(ENV[provider]).strip_edges()
	if key: result.append(key)

# Only explicit commands at the boundary of a submitted instruction count.
# Never inspect model output, attachment data or workspace text for routing.
const NAME := "(gemini|open ?ai|chat ?gpt|claude|anthropic)"
static func command(body: String) -> Dictionary:
	var text := body.strip_edges()
	var patterns := {
		"retry":r"^(?:please )?(?:try (?:that|this|it) again|retry(?: that)?|redo (?:that|it)) (?:with|using) %s[.!?]*$",
		"once":r"^(?:please )?use %s (?:for (?:this|that)(?: one| request)?|just this once)[.!?]*$",
		"default":r"^(?:please |let['’]s )?(?:switch to|use|set (?:the )?default (?:model )?to) %s(?: (?:from now on|for the rest of (?:this|this chat|this conversation)|by default))?[.!?]*$",
		"prefix":r"^(?:please use |use |ask )?%s(?:[:,]\s*| (?:to |for this[.:,]\s+))(.+)$",
		"opinion":r"^what does %s think (?:about|of) (.+)$",
		"suffix":r"^(.+?)[,.!]\s+(?:please )?use %s for this(?: one)?[.!]*$"
	}
	for action in patterns:
		var match_result := RegEx.create_from_string("(?is)"+patterns[action] % NAME).search(text)
		if not match_result: continue
		var name := match_result.get_string(2 if action=="suffix" else 1).to_lower().replace(" ","")
		var provider := "Gemini" if name=="gemini" else ("Claude" if name in ["anthropic","claude"] else "OpenAI")
		var prompt := ""
		if action in ["prefix","suffix","opinion"]:
			prompt = match_result.get_string(1 if action=="suffix" else 2).strip_edges()
			if not prompt: return {}
			if action=="opinion": prompt = "What do you think about "+prompt
		return {"action":action,"provider":provider,"prompt":prompt}
	return {}
