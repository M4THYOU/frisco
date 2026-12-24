extends RefCounted

# The sandboxed reader owns the table, view state and history. A native job
# binds to one mount, never merely to the current tab or filename.
var ui
var ticket := 0
var responses := {}
var jobs := {}

func _init(workspace):
	ui = workspace

func handles(run) -> bool:
	if run.question.files or not ui.tabs.files.has(run.turn.origin): return false
	var pane = ui.readers.get(run.turn.origin)
	return is_instance_valid(pane) and pane.reader_state.get("detachedReport",false) and not pane.analysis_token.is_empty()

func message(surface, data: Dictionary) -> bool:
	if not data.has("analysisTicket"): return false
	var pending = responses.get(int(data.analysisTicket))
	if pending and pending.surface==surface.get_instance_id() and pending.epoch==data.get("epoch"):
		pending.reply = data.analysisResponse
	return true

func valid(run,job: Dictionary) -> bool:
	var pane = job.pane
	return not run.stopped and is_instance_valid(pane) and pane.connected and pane.is_processing() \
		and ui.readers.get(run.turn.origin)==pane and pane.epoch==job.epoch \
		and pane.analysis_token==job.token and run.turn.origin_available(ui)

func request(run,job: Dictionary,fields: Dictionary) -> Dictionary:
	var stale := {"error":"That sheet changed. Repeat the request on the current table."}
	if not valid(run,job): return stale
	ticket += 1
	var number := ticket
	var pending := {"surface":job.pane.get_instance_id(),"epoch":job.epoch,"reply":null}
	responses[number] = pending
	fields.merge({"ticket":number,"job":run.id,"token":job.token,"epoch":job.epoch})
	job.pane.command("analysis",fields)
	var end := Time.get_ticks_msec()+32000
	while pending.reply==null and valid(run,job) and Time.get_ticks_msec()<end:
		await ui.get_tree().process_frame
	responses.erase(number)
	if not valid(run,job): return stale
	return pending.reply if pending.reply is Dictionary else {"error":"The table took too long to respond. Try again."}

func cancel(run):
	var job = jobs.get(run.id)
	jobs.erase(run.id)
	if job and is_instance_valid(job.pane):
		job.pane.command("analysis",{"kind":"cancel","job":run.id,"token":job.token,"epoch":job.epoch})

func complete(run,response: Dictionary):
	cancel(run)
	# Local answers can contain a private group label or a cell value.
	# Keep them visible in chat without replaying them to a later model.
	run.client.parts = [{"text":"Responded in the local table view."}]
	run.question.tab_ids = [run.turn.origin]
	run.answer.tab_ids = [run.turn.origin]
	run.answer.body = response.get("reply","")
	ui.work.finish(run,response.get("error",""))

func execute(run) -> bool:
	var pane = ui.readers[run.turn.origin]
	var job := {"pane":pane,"epoch":pane.epoch,"token":pane.analysis_token}
	jobs[run.id] = job
	var binding: Dictionary = run.question.get("gaze_binding",{})
	if binding.get("surface")!=pane.get_instance_id() or binding.get("epoch")!=pane.epoch or binding.get("sheet",job.token)!=job.token:
		complete(run,{"error":"That sheet changed. Repeat the request on the current table."})
		return true
	var keys := []
	var tracker: int = ui.attention.tracker()
	var tracked: bool = tracker!=0 and tracker==binding.get("tracker")
	if tracked:
		for hit in run.question.get("gaze_candidates",[]):
			if hit.get("key",""): keys.append(hit.key)
	var response := await request(run,job,{"kind":"begin","text":run.question.body,"keys":keys,"allowModel":true,"blind":not tracked})
	if run.stopped: return true
	if response.has("context") or response.get("blind",false):
		# The planner gets the user instruction, field metadata and controls.
		# It never gets a path, raw rows, group labels or an executable tool.
		var instruction := {"instruction":run.question.body}
		if tracked and response.has("context"):
			if tracker!=ui.attention.tracker():
				complete(run,{"error":"Tracking changed. Repeat the request."})
				return true
			instruction.table = response.context
		var history := [{"role":"user","parts":[{"text":JSON.stringify(instruction)}]}]
		var client = run.client
		client.analysis_mode = true
		client.analysis_blind = response.get("blind",false)
		var error: String = await client.generate(ui.get_tree(),history,func(_text): pass)
		client.http.close()
		if run.stopped: return true
		if error:
			complete(run,{"error":error})
			return true
		var plan = JSON.parse_string(client.response)
		if not plan is Dictionary or not client.completed:
			complete(run,{"error":"I couldn’t interpret that request. Try naming the columns."})
			return true
		if tracked and tracker!=ui.attention.tracker():
			complete(run,{"error":"Tracking changed. Repeat the request."})
			return true
		response = await request(run,job,{"kind":"apply","plan":plan})
		if run.stopped: return true
	elif not response.get("workspace",false):
		run.answer.trace.model = "Local analysis"
	if response.get("workspace",false):
		cancel(run)
		if run.client.get("analysis_mode"): ui.work.new_client(run)
		return false
	complete(run,response)
	return true

# Independent requests used by the workspace. Target the original reader even
# when it is behind a different tab. Never accept a path from a model.
var pins := {}
var descriptions := {}
var stopping := false
signal step

func wake():
	if pins: step.emit()

func shutdown():
	stopping=true
	var tree=ui.get_tree()
	if tree and tree.process_frame.is_connected(wake): tree.process_frame.disconnect(wake)
	step.emit()


func ask(id: String, fields: Dictionary, run=null, expected := {}) -> Dictionary:
	var tabs = ui.tabs
	var stale := {"error":"The source sheet changed. Open the original sheet and try again."}
	if stopping or not tabs.files.has(id) or tabs.reader_state[id].get("detachedReport"): return stale
	if run and (not run.turn.revisions.has(id) or tabs.revision(id)[0]!=run.turn.revisions[id][0]): return stale
	var pane = ui.readers.get(id)
	if not is_instance_valid(pane):
		pane = ui.obtain_reader(id)
		pane.hide()
		pane.size=Vector2(980,680)
		pane.start("")
	if not pins: ui.get_tree().process_frame.connect(wake)
	pins[id] = pins.get(id,0)+1
	var answer := await bound_request(id,pane,fields,run,expected)
	pins[id]-=1
	if pins[id]==0: pins.erase(id)
	if not pins and not stopping: ui.get_tree().process_frame.disconnect(wake)
	return answer

func bound_request(id: String,pane,fields: Dictionary,run,expected: Dictionary) -> Dictionary:
	var stale := {"error":"The source changed. Recalculate from the current sheet."}
	var end := Time.get_ticks_msec()+32000
	while not stopping and is_instance_valid(pane) and ui.readers.get(id)==pane and not pane.analysis_token:
		if not pane.is_processing() or Time.get_ticks_msec()>end or (run and run.stopped): return stale
		await step
	if stopping or not is_instance_valid(pane) or ui.readers.get(id)!=pane: return stale
	var digest: String = pane.reader_state.get("digest","")
	if expected.get("digest",digest)!=digest or expected.get("sheet",pane.reader_state.get("gridSheet"))!=pane.reader_state.get("gridSheet"): return stale
	var scope: String = pane.analysis_token
	if run and id==run.turn.origin and run.question.has("gaze_binding"):
		var original: Dictionary = run.question.gaze_binding
		if original.get("sheet",scope)!=scope or original.get("surface")!=pane.get_instance_id() or original.get("epoch")!=pane.epoch: return stale
	ticket+=1
	var number := ticket
	var pending := {"surface":pane.get_instance_id(),"epoch":pane.epoch,"reply":null}
	responses[number] = pending
	fields.merge({"ticket":number,"token":scope,"epoch":pane.epoch})
	pane.command("analysis",fields)
	while not stopping and pending.reply==null and is_instance_valid(pane) and ui.readers.get(id)==pane and pane.analysis_token==scope and pane.connected and pane.is_processing() and Time.get_ticks_msec()<end and not (run and run.stopped):
		await step
	responses.erase(number)
	if stopping or not is_instance_valid(pane) or ui.readers.get(id)!=pane or pane.analysis_token!=scope or not pending.reply is Dictionary: return stale
	var answer: Dictionary = pending.reply
	answer.digest=digest
	answer.sheet=pane.reader_state.get("gridSheet")
	return answer
