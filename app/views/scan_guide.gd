extends Control

# A separate, disposable review worker lets a follow-up record while the original
# mesh builds. Only the model chooses what survives across review batches.
const AUTO_MS := 6000
const REVIEW_MS := 3500
const PAUSE_MS := 90000
const MAX_FRAMES := 24 # Reserve eight of 32 slots for a previous version.
var ui
var scan
var id: int
var navigation: int
var previous := ""
var reference:=PackedByteArray()
var instruction := ""
var started := 0
var paused_at := 0
var interrupted := false
var camera_deadline := 0
var review_failed := false
var pause_at := 0
var next_review := 0
var auto_at := 0
var manual := false
var paused := false
var finished := false
var issue := ""
var kept := []
var pending := []
var batch := []
var last_time := -1.0
var worker := -1
var pipes := {}
var folder: DirAccess
var timeout := 0

var page := Panel.new()
var picture := TextureRect.new()
var status: Label
var cue: Label
var detail: Label
var resume: Button
var extend: Button
var build: Button
var cancel: Button

func mount(owner_scan, run, prior: String, prompt: String):
	scan=owner_scan
	ui=scan.ui
	id=run.id
	navigation=ui.studio.navigation
	previous=prior
	instruction=prompt
	started=Time.get_ticks_msec()
	pause_at=started+PAUSE_MS
	camera_deadline=started+7000
	next_review=started+REVIEW_MS
	# Transfer the pre-roll, then gather new observations independently of dictation.
	scan.discard(run.look)
	append_frames(run.look)
	run.look=[]
	ui.add_child(self)
	ui.move_child(self,ui.dock.get_index())
	set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	offset_top=52
	mouse_filter=MOUSE_FILTER_IGNORE
	add_child(page)
	page.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	page.add_theme_stylebox_override("panel",ui.surface(ui.BG))
	page.add_child(picture)
	picture.expand_mode=TextureRect.EXPAND_IGNORE_SIZE
	picture.stretch_mode=TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	picture.mouse_filter=MOUSE_FILTER_IGNORE
	status=ui.label_at(page,"",14,&"accent",600)
	cue=ui.label_at(page,"Show the object and turn it slowly.",22,ui.INK,600)
	cue.autowrap_mode=TextServer.AUTOWRAP_WORD_SMART
	detail=ui.label_at(page,"",14,ui.DIM)
	for label in [status,cue,detail]: label.horizontal_alignment=HORIZONTAL_ALIGNMENT_CENTER
	extend=ui.action(page,"Keep recording",func():
		if review_failed:
			review_failed=false
			next_review=0
			cue.text="Checking your views again…"
		else: control("keep"),ui.CARD,10)
	build=ui.action(page,"Build now",control.bind("finish"),ui.HOVER,10)
	cancel=ui.row(page,"Cancel scan","",ui.work.cancel.bind(id))
	resume=ui.row(self,"Resume scan","Eye",unpause,true)
	extend.text="Keep recording"
	build.text="Build now"
	build.disabled=pending.is_empty()
	status.text="●   Starting camera"
	detail.text="Live camera  ·  Sending views for review"
	resume.hide()
	resized.connect(arrange)
	ui.dock.item_rect_changed.connect(arrange)
	ui.dock.visibility_changed.connect(arrange)
	arrange()
	add_to_group("preview_pane")
	if run.turn.navigation!=navigation or ui.shade: collapse()
	else: scan.collecting=true

func arrange():
	var scale_ui:=clampf(minf(size.x,size.y)/920.,1.,1.45)
	var x:=size.x*.5
	var height:=size.y
	var w:=minf(840*scale_ui,size.x-36)
	if ui.dock.visible and x-180*scale_ui<ui.dock.get_rect().end.x+12:
		var edge: float=ui.dock.get_rect().end.x+12
		if size.x-edge>430:
			w=minf(w,size.x-edge-24)
			x=edge+(size.x-edge)*.5
		else: height=minf(height,ui.dock.position.y-position.y-8)
	var h:=maxf(1,minf(w*.75,height-228*scale_ui))
	var top:=maxf(8,(height-h-204*scale_ui)*.5)
	status.add_theme_font_size_override("font_size",roundi(14*scale_ui))
	cue.add_theme_font_size_override("font_size",roundi(21*scale_ui))
	detail.add_theme_font_size_override("font_size",roundi(14*scale_ui))
	ui.place(status,x-w*.5,top,w,24*scale_ui)
	ui.place(cue,x-w*.5,top+24*scale_ui,w,64*scale_ui)
	ui.place(picture,x-w*.5,top+96*scale_ui,w,h)
	ui.place(detail,x-w*.5,top+h+104*scale_ui,w,28*scale_ui)
	for button in [extend,build]: button.add_theme_font_size_override("font_size",roundi(15*scale_ui))
	ui.place(extend,x-174*scale_ui,top+h+144*scale_ui,184*scale_ui,44*scale_ui)
	ui.place(build,x+22*scale_ui,top+h+144*scale_ui,152*scale_ui,44*scale_ui)
	ui.place(cancel,size.x-126,12,112,34)
	ui.place(resume,size.x-166,12,150,34)

func collapse():
	if paused or finished: return
	paused=true
	interrupted=true
	paused_at=Time.get_ticks_msec()
	var run=ui.current.runs.get(id)
	if run:
		run.answer.preview="Recording paused. Choose Resume scan to continue."
		ui.render_messages()
	auto_at=0
	scan.collecting=false
	stop_review()
	page.hide()
	remove_from_group("preview_pane")
	resume.show()

func unpause():
	if ui.shade: return
	navigation=ui.studio.navigation
	resume.hide()
	page.show()
	add_to_group("preview_pane")
	paused=false
	last_time=scan.packets.back().time if scan.packets else last_time
	started+=Time.get_ticks_msec()-paused_at
	camera_deadline=Time.get_ticks_msec()+7000
	var run=ui.current.runs.get(id)
	if run:
		run.answer.preview="Recording · Follow the camera guidance or choose Build now."
		ui.render_messages()
	scan.collecting=true
	pause_at=Time.get_ticks_msec()+PAUSE_MS
	next_review=Time.get_ticks_msec()+REVIEW_MS
	# A pause is a capture boundary. Never backfill from camera history.
	cue.text="Show the next angle."

func control(action: String) -> bool:
	if finished or paused: return false
	if action=="finish":
		if not kept and not pending and not batch: return false
		finished=true
		return true
	if action!="keep": return false
	manual=true
	auto_at=0
	pause_at=Time.get_ticks_msec()+PAUSE_MS
	return true

static func spaced(frames: Array, count: int) -> Array:
	if frames.size()<=count: return frames.duplicate()
	var result:=[]
	for i in count:
		result.append(frames[roundi(float(i)*(frames.size()-1)/(count-1))])
	return result

func append_frames(frames: Array):
	for frame in frames:
		if frame.time>last_time:
			pending.append(frame)
			last_time=frame.time
	# Limit unsent camera memory even on a slow connection.
	if pending.size()>96: pending=spaced(pending,48)

func evidence() -> Array:
	# Include the last turn even when Finish interrupts an outstanding review.
	return kept+spaced(batch.slice(kept.size())+pending,MAX_FRAMES-kept.size())

func start_review(now: int):
	batch=evidence()
	pending=[]
	folder=DirAccess.create_temp("frisco-guide")
	if not folder:
		issue="Couldn’t prepare the camera review."
		return
	var path:=folder.get_current_dir()
	if reference:
		var original:=FileAccess.open(path.path_join("previous.json"),FileAccess.WRITE)
		if not original or not original.store_buffer(reference):
			issue="Couldn’t read the previous views."
			return
		original.close()
	if previous and folder.copy(ProjectSettings.globalize_path(previous),path.path_join("previous.json"))!=OK:
		issue="Couldn’t read the previous views."
		return
	if not scan.write_subject(path,instruction) or not scan.write_input(path,batch,true,kept.size(),manual):
		issue="Couldn’t prepare the camera views."
		return
	var keys: Array=[]
	ui.models.read_key(keys,"OpenAI")
	if not keys:
		issue="Add an API key in Settings → 3D scans."
		return
	pipes=OS.execute_with_pipe(scan.runtime.path_join("env/bin/python"),PackedStringArray(["-I","-B",scan.script_path(),path,"--guide"]))
	if not pipes:
		issue="Couldn’t start the scan guide."
		return
	worker=pipes.pid
	if not pipes.stdio.store_line(keys[0]): issue="Couldn’t start the scan guide."
	timeout=now+26000
	next_review=now+REVIEW_MS

func stop_review():
	if worker>0 and OS.is_process_running(worker): OS.kill(worker)
	worker=-1
	pipes.clear()
	folder=null

func reviewed(result: Dictionary, now: int):
	var chosen:=[]
	for index in result.keep: chosen.append(batch[int(index)])
	kept=chosen
	batch=[]
	cue.text=result.cue
	if result.ready and not manual:
		auto_at=now+AUTO_MS

func awaiting_instruction() -> bool:
	if ui.voice: return true
	for run in ui.current.runs.values():
		if run.capture_pending==id: return true
	return false

func tick(now: int, focused: bool):
	if paused or finished: return
	if ui.studio.navigation!=navigation or not focused or (now>=pause_at and not auto_at):
		collapse()
		return
	if scan.error:
		issue=scan.error
		return
	var recent: Array=scan.recent()
	if recent and recent.back().time>last_time:
		append_frames([recent.back()] if interrupted else recent)
		interrupted=false
		var frame:=Image.new()
		if frame.load_jpg_from_buffer(recent.back().jpeg)==OK:
			if picture.texture: picture.texture.update(frame)
			else: picture.texture=ImageTexture.create_from_image(frame)
	if worker>0:
		var path:=folder.get_current_dir().path_join("status.json")
		if FileAccess.file_exists(path):
			var result:=preload("res://canvas_document.gd").parse(FileAccess.get_file_as_string(path))
			worker=-1
			stop_review()
			if result.get("phase")=="reviewed":
				reviewed(result,now)
			else:
				if result.get("reason")=="key":
					issue="Check the API key in Settings → 3D scans."
				else: review_failed=true
		elif now>timeout or not OS.is_process_running(worker):
			stop_review()
			review_failed=true
	elif auto_at:
		if awaiting_instruction() and now<pause_at: auto_at=now+AUTO_MS
		elif now>=auto_at: finished=true
	elif pending and not review_failed and now>=next_review:
		start_review(now)
	elif not recent and now>=camera_deadline:
		issue="I couldn’t get a live view from the glasses."
	var elapsed: int=(now-started)/1000
	status.text="●   Recording    %d:%02d"%[elapsed/60,elapsed%60]
	detail.text="Checking angles…" if worker>0 else "Live camera  ·  Sending views for review"
	if auto_at: detail.text="Enough angles  ·  Building in %d s"%maxi(0,ceili((auto_at-now)/1000.))
	elif manual and worker<0: detail.text="Manual finish  ·  Choose Build now when you’re ready"
	extend.text="Keep recording" if not manual else "Manual finish ✓"
	extend.disabled=manual
	if review_failed:
		cue.text="I couldn’t check the latest angles."
		detail.text="Your views are still here. Retry guidance or build from these views."
		extend.disabled=false
		extend.text="Retry guidance"
	build.disabled=not kept and not pending and not batch

func _exit_tree():
	stop_review()

func close():
	stop_review()
	scan.collecting=false
	remove_from_group("preview_pane")
	hide()
	queue_free()
