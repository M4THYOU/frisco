extends RefCounted

# Only Frisco can create an angle set. The document contains a normal poster
# and an opaque content ID. The mesh and camera photos never enter the page.
const COUNT := 36
const MAX_BYTES := 2000000
const PREFIX := "data:image/webp;base64,"
static var reference := RegEx.create_from_string('data-cs-turn="([0-9a-f]{64})"')

static func directory(ui) -> String:
	return (ui.project.directory if ui.project.enabled else "user://").path_join("page-renders")

static func save(ui, angles: PackedStringArray) -> String:
	if angles.size()!=COUNT: return ""
	var data:=JSON.stringify(angles)
	if data.length()>MAX_BYTES: return ""
	var digest:=data.sha256_text()
	var root:=directory(ui)
	if DirAccess.make_dir_recursive_absolute(root)!=OK: return ""
	var path:=root.path_join(digest+".turn")
	var file:=FileAccess.open(path+".tmp",FileAccess.WRITE)
	if not file or not file.store_string(data): return ""
	file.close()
	if DirAccess.rename_absolute(path+".tmp",path)!=OK: return ""
	return digest

static func for_page(ui, html: String) -> Dictionary:
	var result:={}
	# Limit both lookup work and aggregate IPC/export size. A missing or
	# damaged sidecar always leaves the self-contained still usable.
	if not "data-cs-turn" in html: return result
	for hit in reference.search_all(html).slice(0,4):
		var digest: String=hit.get_string(1)
		if result.has(digest): continue
		var file:=FileAccess.open(directory(ui).path_join(digest+".turn"),FileAccess.READ)
		if not file or file.get_length()>MAX_BYTES: continue
		var data:=file.get_as_text()
		if data.sha256_text()!=digest: continue
		var angles=JSON.parse_string(data)
		if angles is Array and angles.size()==COUNT and angles[0] is String and angles[0].begins_with(PREFIX) and angles[0] in html:
			result[digest]=angles
	return result
