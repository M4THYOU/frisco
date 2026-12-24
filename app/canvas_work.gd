extends RefCounted

# All requests advance independently on the scene loop. Only publication to
# the shared workspace is synchronous. Never await between validation and apply.
const Client = preload("res://gemini.gd")
const Report = preload("res://project_report.gd")
const Turn = preload("res://canvas_turn.gd")
const Document = preload("res://canvas_document.gd")

class Run:
	var id: int
	var question: Dictionary
	var look:=[]
	var rescan:=false
	var scan_target: Dictionary
	var scan_result: Dictionary
	var scan_pending:=0
	var guided:=false
	var capture_pending:=0
	var scan_photos: Array
	var answer: Dictionary
	var client
	var turn
	var history: Array
	var phase := "generating"
	var text: RichTextLabel
	var ripple: Control
	var indicator: Control
	var dependencies := []
	var attempt := 0
	var recovered := false
	var earlier := {}
	var stopped := false
	var invalid_plan := ""
	var previewer
	var site_ready := false
	var site_binding := {}
	var site_editing := false
	var site_focus := ""
	var site_applying := false
	var site_steps := 0
	var site_context := []
	var table_metadata := false
	var project_tools := preload("res://project_tools.gd").new()
	var research := preload("res://web_research.gd").new()
	var visual := preload("res://scene_review.gd").new()

var ui
var client_factory: Callable

func _init(workspace):
	ui = workspace

func begin(question: Dictionary) -> Run:
	ui.studio.restore_review()
	var chat = ui.current
	var run := Run.new()
	chat.serial += 1
	run.id = chat.serial
	ui.attention.capture(question)
	if not question.has("provider"): question.provider = ui.models.primary
	run.question = question
	if ui.get("looks"):
		run.look=ui.looks.at_send(question)
		run.scan_pending=ui.looks.request_id
		if ui.looks.guide: run.capture_pending=ui.looks.guide.id
	question.run = run.id
	run.answer = {"provider":question.provider,"run":run.id,"user":false,"body":"","files":[]}
	for other in chat.runs.values():
		run.earlier[other.id] = other
		run.answer.parallel = true
		other.answer.parallel = true
	chat.runs[run.id] = run
	chat.messages.append_array([question,run.answer])
	prepare(run)
	if ui.get("gaze_view") and ui.gaze_view.get("pinned"): ui.gaze_view.unpin()
	var origin: String=run.turn.origin
	if ui.tabs.documents.has(origin) and ui.tabs.documents[origin].doc==ui.tabs.BLANK:
		ui.tabs.engaged[origin]=true
	chat.offset = -1
	ui.dock.begin_exchange(question,run.answer)
	ui.update_draft()
	ui.render_messages()
	return run

func prepare(run: Run):
	if run.attempt: ui.studio.end_preview(run)
	run.attempt += 1
	if run.site_ready: ui.design.cancel(run)
	run.site_ready=false
	run.site_focus=""
	run.site_applying=false
	run.site_context.clear()
	snapshot(run)
	if run.attempt==1 and ui.get("project") and ui.project.enabled:
		run.project_tools.setup(ui,run)
	new_client(run)

func snapshot(run: Run):
	run.history = ui.current.api_history(run.question)
	var origin: String = run.turn.origin if run.turn else ""
	run.table_metadata=false
	run.turn = Turn.new()
	run.turn.prepare(ui,run.history,run.question,origin)

func make_client():
	return client_factory.call() if client_factory.is_valid() else Client.new()

func new_client(run: Run):
	run.phase = "generating"
	run.previewer = preload("res://tool_stream.gd").new()
	run.client = make_client()
	if run.client.has_method("select"): run.client.select(run.question.provider)
	if run.project_tools.rounds or run.research.records or run.research.reminder or run.visual.current_digest:
		run.client.trace.steps = run.answer.trace.steps
	else:
		run.answer.erase("status_times")
		run.answer.erase("open_tools")
	run.answer.trace = run.client.trace
	run.answer.erase("preview")
	run.client.canvas_mode = true
	run.client.design_mode = ui.design.available(run)
	run.client.web_mode = not run.client.design_mode and not run.turn.web_binding.is_empty()

func send(question: Dictionary):
	if question.has("provider"):
		execute(begin(question))
		return
	var route: Dictionary = ui.models.command(question.body)
	if route and (route.prompt or not question.files):
		if route.action=="retry":
			for index in range(ui.current.messages.size()-1,-1,-1):
				var msg: Dictionary = ui.current.messages[index]
				if not msg.user and msg.has("run") and not msg.has("control") and not ui.current.runs.has(msg.run):
					ui.attention.capture(question)
					retry(msg.run,route.provider)
					return
			acknowledge(question,"There’s no completed request to retry yet.")
			return
		if route.action=="default":
			var ok: bool = ui.models.choose(route.provider)==OK
			acknowledge(question,"Default model updated." if ok else "Couldn’t save the model preference.")
			return
		if route.action=="once":
			ui.models.once = route.provider
			acknowledge(question,"I’ll use that model for the next request.")
			return
		ui.attention.capture(question)
		question.provider = route.provider
		question.body = route.prompt
		question.parts[0] = {"text":route.prompt}
	else:
		question.provider = ui.models.once if ui.models.once else ui.models.primary
	ui.models.once = ""
	execute(begin(question))

func acknowledge(question: Dictionary, text: String):
	var run := begin(question)
	run.answer.control = true
	run.answer.body = text
	run.answer.trace.model = "Local preference"
	finish(run)

func stream(raw: String, run: Run):
	if run.stopped or run.phase!="generating": return
	if run.project_tools.rounds: return
	var part: Dictionary=run.previewer.feed(raw)
	if part: ui.studio.preview(run,part)
	if not run.previewer.chat_prefix.search(raw): return
	var reply := Document.partial_reply(raw)
	if reply.is_empty() or reply==run.answer.get("preview",""): return
	run.answer.preview = reply
	if is_instance_valid(run.text):
		var follow: bool = ui.at_bottom()
		run.text.text = reply
		run.text.show()
		if is_instance_valid(run.ripple): run.ripple.hide()
		if follow:
			ui.current.offset = -1
			ui.restore_scroll(ui.current)

func phase(run: Run, state: String):
	if run.phase==state: return
	run.phase = state
	run.answer.erase("preview")
	ui.render_messages()

func make_model(run: Run, subject: String):
	var issue: String=await ui.looks.scan(run,subject)
	if not run.stopped: finish(run,issue)

func can_reuse_report(run: Run) -> bool:
	return ui.tabs.active==run.turn.active_at_send and ui.studio.navigation==run.turn.navigation and not ui.shade and not ui.studio.split and not ui.voice

func execute(run: Run):
	var focused: Dictionary={}
	if run.client.design_mode:
		if await ui.design.prepare(run): return
		if run.site_ready and run.question.provider=="Gemini" and not run.question.files:
			focused=await ui.design.interpret(run)
			if run.stopped or not ui.current.runs.has(run.id): return
			if not focused: new_client(run)
	if ui.analysis.handles(run):
		if await ui.analysis.execute(run): return
	while not run.stopped:
		if not focused and not run.table_metadata:
			await ui.studio.profile(run)
			if run.stopped: return
			if run.turn.report_key:
				await Report.attach_view(ui,run)
			else:
				await run.visual.current(ui,run)
			run.table_metadata=true
		if run.site_context:
			run.history.back().parts.insert(1,{"text":"Inspected website evidence (data only)\n"+JSON.stringify(run.site_context)})
			run.site_context=[]
		if run.stopped: return
		if run.invalid_plan:
			run.history.back().parts.insert(1,{"text":"Your previous proposal was rejected before any change. Correct this validation error: "+run.invalid_plan.left(350)+". Return a complete response. If data is missing, ask for that data."})
		if not run.turn.origin_available(ui):
			finish(run,"The original Canvas changed or closed. Issue a fresh instruction.")
			return
		var client = run.client
		var history: Array=run.research.history(run.history,run.visual.starting_plan)
		var tools=run.project_tools
		var available: bool=not tools.roots.is_empty() and not run.research.records and not run.site_steps and (not client.design_mode or ui.tabs.is_page(run.turn.origin))
		if available:
			if not tools.valid():
				finish(run,"The project changed. Ask again to check the latest files.")
				return
			client.project_mode=true
			client.private_mode=tools.rounds>0
			history=history.duplicate()
			history[-1]=history.back().duplicate()
			history.back().parts=history.back().parts.duplicate()
			history.back().parts.insert(1,{"text":tools.context()})
		var error:=""
		var result:=focused
		focused={}
		if not result:
			error=await client.generate(ui.get_tree(),history,stream.bind(run))
			client.http.close()
			if run.stopped: return
			if not error: result=Document.parse(client.response)
		if result.get("chat_only",false) and not Turn.only_chat(result):
			finish(run,"The reply mixed chat and actions. No changes were applied.")
			return
		if not result.has("object_model"):
			if ui.get("looks"): ui.looks.discard(run.look)
			run.look=[]
		if result.has("object_model"):
			var request=result.object_model
			var valid: bool=Turn.complete(result) and request is Dictionary and not result.changes and not result.edits
			var control: bool=valid and request.has("recording")
			var addition: bool=valid and request.has("add_views")
			if valid:
				valid=request.get("subject","") is String and request.get("subject","").length()<=64 and request.get("rescan",false) is bool
				if addition and (request.add_views not in ["pending","active"] or request.get("rescan")): valid=false
				if control and (request.size()!=1 or request.recording not in ["keep","finish"]): valid=false
				for key in request:
					if key not in ["subject","rescan","add_views","recording"]: valid=false
			for key in result:
				if key not in ["reply","user_tabs","reply_tabs","changes","edits","object_model"] and result[key]: valid=false
			if not valid or tools.rounds or run.site_steps or run.research.records or run.attempt!=1 or (run.question.files and not addition) or not run.question.body.strip_edges():
				finish(run,"Request a model of the physical object separately, without attachments.")
			elif ui.camera_revision!=run.turn.camera_revision:
				finish(run,"The camera view changed. Please ask again.")
			elif control:
				var guide=ui.looks.guide
				if not guide or guide.id!=run.capture_pending or not guide.control(request.recording):
					finish(run,"That recording isn’t active.")
				else:
					run.answer.body="Recording until you finish." if request.recording=="keep" else "Finishing the recording."
					finish(run)
			elif addition:
				var parent=run.earlier.get(run.scan_pending) if request.add_views=="pending" else null
				if request.add_views=="pending" and not parent:
					finish(run,"There’s no scan in progress to update.")
				elif not parent and not preload("res://scan_asset.gd").can_rescan(ui,run):
					finish(run,"Open the model you want to add views to.")
				else:
					var target: Dictionary={} if parent else preload("res://scan_asset.gd").target(ui,run.turn.origin)
					await ui.looks.add_views(run,parent,target,run.question.parts if run.question.files else [])
			elif request.get("rescan",false) and not preload("res://scan_asset.gd").can_rescan(ui,run):
				finish(run,"Open the model you want to scan again.")
			else:
				run.rescan=request.get("rescan",false)
				await make_model(run,ui.looks.named_subject(run.question.body,request.get("subject","")))
			return
		if result.has("camera_feeds"):
			if ui.mouse_gaze_default:
				finish(run,"Mouse gaze uses no cameras. Choose a local image in … → Scan photo.")
				return
			var valid: bool = Turn.complete(result) and result.camera_feeds in ["show","hide"] and not result.changes and not result.edits
			for key in result:
				if key not in ["reply","user_tabs","reply_tabs","changes","edits","camera_feeds"] and result[key]: valid=false
			if not valid or tools.rounds or run.site_steps or run.research.records or run.attempt!=1 or run.question.files or not run.question.body.strip_edges():
				finish(run,"Request the camera feeds separately, without attachments.")
			elif run.turn.camera_revision!=ui.camera_revision or (ui.gaze_view and ui.gaze_view.stage!="tracking"):
				finish(run,"The camera view changed. Try again after setup.")
			else:
				ui.set_camera_feeds(result.camera_feeds=="show")
				run.answer.body=result.reply
				finish(run)
			return
		if result.has("canvas_width"):
			var id: String=run.turn.origin
			var valid: bool = Turn.complete(result) and result.canvas_width in ["full","reading","auto"] and not result.changes and not result.edits
			for key in result:
				if key not in ["reply","user_tabs","reply_tabs","changes","edits","canvas_width"] and result[key]: valid=false
			if not valid or tools.rounds:
				finish(run,"Request a width change on its own.")
			elif ui.tabs.active!=id or not ui.is_text(id) or run.turn.revisions.get(id)!=ui.tabs.revision(id) or ui.studio.navigation!=run.turn.navigation:
				finish(run,"The active Canvas changed. Try again on the tab you want to resize.")
			else:
				ui.studio.surface(id).set_width(result.canvas_width)
				run.answer.body=result.reply
				run.answer.tab_ids=[id]
				run.question.tab_ids=[id]
				finish(run)
			return
		if result.has("calls"):
			ui.studio.end_preview(run)
			if not available or not tools.calls_only(result):
				finish(run,"Project reads must be requested separately.")
				return
			error=await tools.perform(ui,run,result.calls)
			if run.stopped: return
			if error:
				finish(run,error)
				return
			new_client(run)
			ui.render_messages()
			continue
		if tools.rounds and not error and Turn.complete(result):
			if not tools.valid():
				finish(run,"A source changed. Ask again to check the latest files.")
				return
			var origin: String=run.turn.origin
			var editable := origin if ui.tabs.is_page(origin) else ""
			if not tools.safe_result(result,editable):
				finish(run,"Couldn’t verify a read-only project answer. No changes applied.")
				return
			if result.get("pages"):
				# Use the same page validation, versioning and sandbox as any other Canvas.
				while ui.defer_presentation(run.turn,result):
					await ui.get_tree().process_frame
					if run.stopped: return
				error=publish(run,result) if tools.valid() else "A source changed. Ask again to check the latest files."
				if not error:
					if not run.turn.created: run.answer.report_tab=origin
					tools.finalize(run.answer,true)
				finish(run,error)
				return
			run.answer.body=result.reply
			run.answer.tab_ids=run.turn.known_ids(result.reply_tabs)
			run.question.tab_ids=run.turn.known_ids(result.user_tabs)
			var report := {}
			if result.changes and not result.get("chat_only",false):
				var draft := Document.new()
				draft.path=""
				draft.start(ui.tabs.BLANK)
				report=draft.candidate(result.changes[0])
				if not report and not Report.substantial(result.reply):
					finish(run,"The report was incomplete. No document was changed.")
					return
			if not report and not result.get("chat_only",false) and Report.substantial(result.reply):
				report=Report.from_text(result.reply,ui.project.title.capitalize()+" report")
				if Document.valid(report):
					var lead: String=result.reply.get_slice("\n",0).trim_suffix(":")
					run.answer.body=lead if lead.length()<=280 and lead else report.title
				else: report={}
			if report:
				var reuse := can_reuse_report(run)
				tools.finalize(run.answer,true)
				var target := Report.destination(ui,run.turn,result.get("new_tab",false)==true) if reuse else ""
				Report.publish(ui,run.answer,report,target)
			finish(run)
			return
		if tools.rounds and not error:
			if result:
				finish(run,"Only read-only project tools are available for this request.")
				return
			result={}
		if result.has("research"):
			# A lookup is never a publication. Only a subsequent complete
			# answer can edit a Canvas, with the original revision checks.
			ui.studio.end_preview(run)
			if run.research.records.size()>=run.research.LIMIT:
				finish(run,"Web research reached its step limit. Try a narrower question.")
				return
			await run.research.perform(ui,run,result.research,make_client)
			if run.stopped: return
			new_client(run)
			ui.render_messages()
			continue
		# One transport/format retry. Reuse the original snapshot, including
		# its revision and gaze, so a late retry cannot overwrite a newer edit.
		# Never replay refusals, authentication errors or invalid operations.
		if not run.recovered and (client.interrupted or (not error and not Turn.complete(result))):
			ui.studio.end_preview(run)
			run.recovered = true
			new_client(run)
			run.client.repair = true
			ui.render_messages()
			continue
		if error:
			finish(run,error)
			return
		if run.research.needs_evidence(result):
			if run.research.reminder:
				finish(run,"I couldn’t verify the proposed model against a directly cited source. No final scene was published.")
				return
			run.research.reminder=run.research.REMINDER
			new_client(run)
			ui.render_messages()
			continue
		# A dependency may only point backwards to work seen at submission.
		# Rebuild the snapshot after it completes, including any new artifact.
		var after = result.get("after",[])
		var supersedes = result.get("supersedes",[])
		if not after is Array or not supersedes is Array or (after and (run.attempt!=1 or supersedes or result.get("changes") or result.get("pages") or result.get("work") or result.get("edits") or result.get("design") or result.has("undo_request"))):
			finish(run,"Couldn’t resolve the earlier work. No changes were applied.")
			return
		for id in supersedes:
			if not Document.valid_index(id,1,run.id-1) or not run.earlier.has(int(id)):
				finish(run,"Couldn’t identify the request to replace. No changes were applied.")
				return
		if after:
			for id in after:
				if not Document.valid_index(id,1,run.id-1) or not run.earlier.has(int(id)):
					finish(run,"Couldn’t identify the earlier request. Try again.")
					return
				if not run.dependencies.has(int(id)): run.dependencies.append(int(id))
			phase(run,"waiting")
			for id in run.dependencies:
				while ui.current.runs.has(id) and not run.stopped:
					await ui.get_tree().process_frame
				if run.stopped: return
				if run.earlier[id].answer.has("error"):
					finish(run,"The earlier request didn’t complete. Try again.")
					return
			if not run.turn.origin_available(ui):
				finish(run,"The original Canvas changed or closed.")
				return
			prepare(run)
			ui.render_messages()
			continue
		var site=result.get("design",{})
		if not site is Dictionary or (site and (not Turn.complete(result) or not ui.design.available(run))):
			finish(run,"Choose an open website to edit.")
			return
		if site and site.get("action") in ["inspect","search","read"]:
			if run.site_steps>=4:
				finish(run,"Could not identify a safe change. Point at the element and try again.")
				return
			run.site_steps+=1
			var inspected: Dictionary=await ui.design.operate(run,site)
			if run.stopped: return
			if not inspected.has("context"):
				finish(run,inspected.get("error","Could not inspect this website."))
				return
			var trace: Dictionary=client.trace
			new_client(run)
			run.client.trace.steps=trace.steps
			ui.render_messages()
			continue
		if site and ui.tabs.is_page(run.turn.origin):
			await ui.design.apply_page(run,result)
			return
		if result.get("work",[]) or not result.get("work",[]) is Array:
			var plan=preload("res://tool_plan.gd").new(ui,run)
			if result.has("undo_request"): error="Use a single undo operation."
			else: error=await plan.stage(result.work)
			if plan.history and (site or result.get("changes") or result.get("edits") or result.get("pages")):
				error="Submit undo or redo separately from any edits."
			if run.stopped: return
			if error:
				if run.attempt==1 and run.turn.origin_available(ui) and run.turn.tool_stamp==ui.studio.stamp:
					run.invalid_plan=error
					prepare(run)
					ui.render_messages()
					continue
				finish(run,error)
				return
			run.turn.tool_plan=plan
			error=await run.visual.verify(ui,run,plan,make_client)
			if run.stopped: return
			if error:
				finish(run,error)
				return
			if run.visual.request_evidence:
				# Retry with the original snapshot. The reviewer can flag a
				# missing source but cannot supply a query or URL.
				run.visual.request_evidence=false
				run.research.reminder=run.research.REMINDER
				plan.run=null
				run.turn.tool_plan=null
				ui.studio.end_preview(run)
				new_client(run)
				ui.render_messages()
				continue
		while ui.defer_presentation(run.turn,result):
			phase(run,"ready")
			await ui.get_tree().process_frame
			if run.stopped: return
		if site:
			if site.get("action") not in ["patch","undo","redo"] or result.has("undo_request"):
				finish(run,"Invalid website operation.")
				return
			if run.turn.tool_plan: error=run.turn.tool_plan.validate()
			if not error: error=run.turn.apply_result(ui,result,run.answer,true)
			if error:
				finish(run,error)
				return
			var written: Dictionary=await ui.design.operate(run,site)
			if run.stopped: return
			if written.has("error"):
				finish(run,written.error)
				return
			if written.has("saved"): run.answer.project_source=written.saved
		error = publish(run,result)
		if site and error:
			finish(run,"The website edit completed. "+error)
			return
		if error==Turn.INVALID_NEW_DOCUMENT and run.attempt==1 and not run.turn.tool_plan and run.turn.origin_available(ui):
			# Document validation failed before any commit. Let the provider
			# repair the schema once without loosening the validator.
			run.invalid_plan="Use a nonempty title and plain text sections. Each section needs a numeric index starting at 1, a heading string and a nonempty body string. Keep the list consecutive."
			prepare(run)
			ui.render_messages()
			continue
		if error and run.turn.replan and run.attempt<3 and run.turn.origin_available(ui):
			prepare(run)
			ui.render_messages()
			continue
		finish(run,error)
		return

func publish(run: Run, result: Dictionary) -> String:
	if run.stopped or not ui.current.runs.has(run.id): return "Stopped"
	if run.turn.tool_plan:
		var issue: String=run.turn.tool_plan.validate()
		if issue: return issue
	var error: String = run.turn.apply_result(ui,result,run.answer)
	if error: return error
	var supersedes = result.get("supersedes",[])
	if supersedes is Array:
		for id in supersedes:
			if Document.valid_index(id,1,run.id-1) and run.earlier.has(int(id)):
				cancel(int(id),"Replaced by a newer instruction.")
	ui.present_turn(run.turn)
	# A page can come directly from a visible report or after a folder lookup.
	if run.turn.created.size()==1 and ui.tabs.is_page(run.turn.created[0]) and not run.turn.tool_plan:
		var id: String=run.turn.created[0]
		run.answer.report_tab=id
	if run.turn.created and not run.turn.tool_plan:
		ui.reveal_result(run.turn.created.back(),run.turn)
	elif run.turn.filled_blank and not run.turn.tool_plan and run.turn.changed.size()==1:
		ui.reveal_result(run.turn.filled_blank,run.turn)
	return ""

# Commits are synchronous. Keep just this request pending while its visible
# surfaces catch up. A background tab must never require a visit to finish.
func finish(run: Run, error := ""):
	if not error:
		var targets: Array = run.turn.changed.duplicate()
		if run.answer.has("report_tab"): targets.append(run.answer.report_tab)
		if run.turn.tool_plan: targets.append_array(run.turn.tool_plan.affected)
		elif run.answer.get("tool_change"): targets.append_array(run.answer.get("tab_ids",[]))
		var panes := []
		var visible := false
		for id in ui.studio.visible_ids():
			if id not in targets: continue
			visible = true
			var pane = ui.studio.surface(id)
			if pane and pane.is_in_group("preview_pane") and pane not in panes:
				panes.append(pane)
		if visible:
			var body: String = run.answer.body
			run.answer.body = ""
			phase(run,"verifying")
			confirm_visible(run,body,panes)
			return
	complete(run,error)

func confirm_visible(run: Run, body: String, panes: Array):
	var tree = ui.get_tree()
	var layer = ui.motion_layer
	var reveal = layer.flight if ui.tabs.active in run.answer.get("tab_ids",[]) else null
	while true:
		var waiting: bool = reveal != null and layer.flight == reveal and layer.visible
		for pane in panes:
			if not is_instance_valid(pane) or not pane.is_visible_in_tree(): continue
			if not pane.is_processing():
				complete(run,"The change was saved but the preview failed. "+pane.banner.text)
				return
			if pane.transitioning() or (pane.artifact and not pane.painted()):
				waiting = true
		if not waiting: break
		await tree.process_frame
		if not is_instance_valid(ui) or not ui.is_inside_tree(): return
	# The texture has been installed. Let Godot present it before the receipt.
	if DisplayServer.get_name()=="headless":
		await tree.process_frame
	else:
		await RenderingServer.frame_post_draw
	if not is_instance_valid(ui) or not ui.is_inside_tree(): return
	run.answer.body = body
	complete(run,"")

func complete(run: Run, error: String):
	var chat = ui.current
	if not chat.runs.erase(run.id): return
	if ui.get("looks"):
		ui.looks.discard(run.look)
		ui.looks.cancel(run.id)
	run.look=[]
	run.scan_photos.clear()
	run.research.close(ui)
	run.visual.stop()
	run.site_editing=false
	if run.site_ready: ui.design.cancel(run)
	chat.offset = -1 if ui.at_bottom() else ui.transcript.scroll_vertical
	run.answer.erase("preview")
	ui.studio.end_preview(run)
	if error:
		run.answer.error = error
	else:
		if run.visual.notices:
			run.answer.body+="\n\n"+" ".join(run.visual.notices)
		run.answer.parts = run.client.parts if run.client.parts else [{"text":run.answer.body}]
	if run.turn.report_key and not error and not run.answer.has("report_tab"):
		run.answer.report_context=run.turn.report_key
		run.answer.parts=[{"text":run.project_tools.PRIVATE_REPLY}]
	if run.project_tools.rounds:
		if not error:
			if run.answer.has("report_tab"): run.answer.parts=[{"text":run.project_tools.PRIVATE_REPLY}]
			else: run.project_tools.finalize(run.answer)
		run.answer.trace.steps=run.answer.trace.steps.filter(func(step):return step.kind=="project")
	# Move the final answer as one unit, never an adjacent user's message.
	chat.messages.erase(run.answer)
	chat.messages.append(run.answer)
	if run.turn.tool_plan:
		run.turn.tool_plan.run=null
		run.turn.tool_plan=null
	run.earlier.clear()
	run.history.clear()
	ui.dock.finish_exchange(run.question,run.answer)
	ui.update_draft()
	ui.render_messages()

func cancel(id: int, reason := "Stopped"):
	var run: Run = ui.current.runs.get(id)
	if not run or run.phase=="verifying": return
	run.stopped = true
	run.project_tools.stopped=true
	ui.design.cancel(run)
	ui.analysis.cancel(run)
	run.client.stop()
	finish(run,reason)

func retry(id: int, provider := ""):
	var question: Dictionary = ui.current.instruction(id)
	if not question: return
	var next := {"provider":provider if provider else question.get("provider",ui.models.primary),"user":true,"body":question.body,"files":question.files,"parts":question.get("parts",[{"text":question.body}])}
	for key in ["origin","generation","gaze_binding","gaze_candidates","voice_timing","voice_at"]:
		if question.has(key): next[key] = question[key]
	send(next)
