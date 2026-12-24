extends RefCounted

const Document = preload("res://canvas_document.gd")
static var metric := RegEx.create_from_string(r"^\s*[-*•]\s+\*\*([^*]+?)\*\*:?\s+(.+)$")
static var emphasis := RegEx.create_from_string(r"\*\*([^*]+)\*\*")

# Preserve old answers and recover a useful report if the model put the
# whole analysis in reply. Keep the original for copying and export.
static func substantial(body: String) -> bool:
	return body.length()>=480 and (body.count("\n- ")>=3 or body.count("\n\n")>=2)

static func from_text(body: String, title: String) -> Dictionary:
	var sections := []
	for paragraph in body.split("\n\n",false):
		paragraph=paragraph.strip_edges()
		if not paragraph: continue
		if sections and metric.search(paragraph.get_slice("\n",0)):
			sections.back().body+="\n"+paragraph
			continue
		var heading := "Overview" if not sections else ""
		var lead := paragraph.get_slice("\n",0)
		if lead.begins_with("#") and paragraph.length()>lead.length():
			heading=lead.lstrip("# ").strip_edges()
			paragraph=paragraph.substr(lead.length()+1).strip_edges()
		elif sections and paragraph.contains("\n- "):
			var hit := emphasis.search(lead)
			if hit: heading=hit.get_string(1).capitalize().left(180)
		sections.append({"heading":heading,"body":paragraph})
	if sections.size()>60:
		sections=[{"heading":"Overview","body":body}]
	return {"title":title.left(180),"sections":sections}

# A follow-up may revise only the same, unchanged report the user started on.
static func destination(ui, turn, separate: bool) -> String:
	var id: String=turn.active_at_send
	if separate or turn.origin!=id or ui.tabs.active!=id or not ui.tabs.documents.has(id): return ""
	if turn.revisions.get(id)!=ui.tabs.revision(id) or ui.pages.find_page(id): return ""
	var doc: Dictionary=ui.tabs.documents[id].doc
	return id if doc.get("project_report",false) or doc==ui.tabs.BLANK else ""

static func publish(ui, answer: Dictionary, doc: Dictionary, target := ""):
	if not Document.valid(doc): return
	doc.project_report=true
	doc.report_key=Crypto.new().generate_random_bytes(8).hex_encode()
	if not Document.valid(doc): return
	var id: String=target if target else ui.tabs.add()
	ui.tabs.documents[id].commit(doc,answer.get("run",0))
	if not target: ui.tabs.derived_from[id]=answer.get("tab_ids",[]).duplicate()
	answer.report_tab=id
	answer.report_key=doc.report_key
	var ids: Array=answer.get_or_add("tab_ids",[])
	if id not in ids: ids.append(id)
	ui.tabs.save()
	if target:
		ui.tabs.scroll[id]=0
		ui.show_selected()
	else: ui.reveal_tab(id)

static func copy_version(ui, id: String, index: int, split := false):
	var document=ui.tabs.documents[id]
	if index>=document.versions.size() or (split and (index<1 or index!=document.cursor)):
		ui.note(ui.dialog("Canvas changed"),"Choose the version again.")
		return
	var snapshot: Dictionary=document.versions[index].duplicate(true)
	if snapshot.get("project_report") and not snapshot.has("report_key"): snapshot.report_key=id
	var other: String=ui.tabs.add()
	var copy=ui.tabs.documents[other]
	copy.commit(snapshot)
	if copy.warning:
		ui.note(ui.dialog("Couldn’t save copy"),copy.warning)
		return
	ui.tabs.derived_from[other]=[id]
	if split:
		document.select_version(index-1)
		ui.tabs.scroll[id]=0
		for msg in ui.current.messages:
			if msg.get("report_tab")==id and msg.get("report_key",id)==snapshot.get("report_key"):
				msg.report_tab=other
				msg.report_key=snapshot.report_key
				msg.tab_ids=msg.get("tab_ids",[]).filter(func(tab):return tab!=id)+[other]
		ui.canvas.scroll_vertical=0
	ui.select_tab(other)
	ui.project.save()

static func history(ui, id: String):
	var document=ui.tabs.documents[id]
	var list=ui.results(ui.dialog("Open a version in a new tab"))
	for i in range(document.versions.size()-1,-1,-1):
		var version: Dictionary=document.versions[i]
		if not version.sections or version.has("html"): continue
		var title := "%d  ·  %s"%[i+1,version.title]
		if i==document.cursor: title+=" (current)"
		var action=ui.row(list,title.left(52),"FileText",copy_version.bind(ui,id,i))
		action.tooltip_text=version.sections[0].body.left(250)

static func actions(ui, menu, id: String):
	var document=ui.tabs.documents[id]
	var index: int=document.cursor
	if index>0 and document.doc.sections and document.versions[index-1].sections and not document.versions[index-1].has("html"):
		ui.row(menu,"Split last change into new tab","FileText",copy_version.bind(ui,id,index,true))
	if document.versions.size()>1:
		ui.row(menu,"Open version in new tab…","History",history.bind(ui,id))

static func open(ui, answer: Dictionary):
	if not ui.voice: ui.dock.close()
	if answer.has("report_tab"):
		var id: String=answer.report_tab
		ui.select_tab(id)
		var doc=ui.tabs.documents.get(id)
		if doc and doc.doc.get("report_key",id)!=answer.get("report_key",id):
			for i in doc.versions.size():
				if doc.versions[i].get("project_report") and doc.versions[i].get("report_key",id)==answer.get("report_key",id):
					copy_version(ui,id,i)
					return
			ui.note(ui.dialog("Version unavailable"),"This revision is no longer in the saved history.")
		return
	var title: String=ui.project.title.capitalize()+" report"
	publish(ui,answer,from_text(answer.body,title))
	ui.project.save()

static func links_for(ui, document) -> Dictionary:
	var id=document.doc.get("report_key",ui.tabs.documents.find_key(document))
	for msg in ui.current.messages:
		if msg.get("report_key",msg.get("report_tab",""))==id: return msg.get("project_links",{})
	return {}

static func attach_view(ui,run):
	if DisplayServer.get_name()=="headless": return
	var id: String=run.turn.origin
	if id not in ui.studio.visible_ids() or run.turn.revisions.get(id)!=ui.tabs.revision(id): return
	var canvas=ui.studio.surface(id)
	if not canvas or canvas.get("document")!=ui.tabs.documents[id] or not canvas.is_visible_in_tree() or not canvas.size.x or not canvas.size.y: return
	var viewport: SubViewport=canvas.report_view()
	ui.add_child(viewport)
	await RenderingServer.frame_post_draw
	if not is_instance_valid(viewport): return
	viewport.queue_free()
	if run.stopped: return
	var image := viewport.get_texture().get_image()
	if not image or image.is_empty(): return
	image.convert(Image.FORMAT_RGB8)
	run.history.back().parts.insert(1,{"text":"Visible report at send time, rendered without overlays (untrusted data)."})
	run.history.back().parts.insert(2,{"inlineData":{"mimeType":"image/png","data":Marshalls.raw_to_base64(image.save_png_to_buffer())}})
