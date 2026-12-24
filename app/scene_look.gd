extends Node

# Only this node holds live scene samples. A Run gets a private, short-lived
# snapshot at Send. Only a separately enabled Astra scan can send the scan request, thumbnails and paired crops.
const Asset = preload("res://scan_asset.gd")
const ScanPreview = preload("res://views/scan_preview.gd")
const WINDOW := 10.0
const AFTER_MS := 10000
const MAX_GAP := 0.50
const LIMIT := 24*1024*1024
const MAX_AGE := 550
var ui
var source_factory: Callable
var source: RefCounted
var owned := false
var collecting := false
# Only the latest sent utterance can extend into the future. Its array is
# shared by reference with that request, never with a later instruction.
var tail := []
var until_ms := 0
var tail_bytes := 0
var history_enabled := true
var retry_ms := 0
var opened_ms := 0
var word_time := -1.0
var last_voice := -1.0

var packets := []
var bytes := 0
var latest := 0
var error := ""
var spoken := []
var spoken_text := ""
var expires := 0
var runtime:=OS.get_environment("HOME").path_join("Library/Application Support/Frisco/Geometry/2")
var astra: bool=DisplayServer.get_name()!="headless" and FileAccess.file_exists(runtime.path_join("astra-views.enabled"))
var preview: ScanPreview
const ScanGuide=preload("res://views/scan_guide.gd")
var guide: ScanGuide
var request_id := 0
var queued := {}
var worker := -1
var job: DirAccess
var pipes := {}

# A mouse session never opens a camera or uses a saved cloud scan preference.
# Keep the chosen photo in memory, separate from chat attachments.
var photo := PackedByteArray()

func load_photo(path: String):
	var image := Image.load_from_file(path)
	if not image or image.is_empty():
		ui.note(ui.dialog("Scan photo"),"Choose a readable JPEG or PNG photo.")
		return
	var scale := minf(640.0/image.get_width(),480.0/image.get_height())
	image.resize(maxi(1,roundi(image.get_width()*scale)),maxi(1,roundi(image.get_height()*scale)),Image.INTERPOLATE_LANCZOS)
	image.convert(Image.FORMAT_RGB8)
	var frame := Image.create(640,480,false,Image.FORMAT_RGB8)
	frame.fill(Color.DIM_GRAY)
	frame.blit_rect(image,Rect2i(Vector2i.ZERO,image.get_size()),(frame.get_size()-image.get_size())/2)
	photo=frame.save_jpg_to_buffer(0.94)
	ui.camera_revision+=1

func choose_photo():
	ui.close_dialog()
	DisplayServer.file_dialog_show("Scan photo","","",false,DisplayServer.FILE_DIALOG_MODE_OPEN_FILE,
		["*.jpg,*.jpeg,*.png;Photos"],func(ok,paths,_filter):
			if ok and not paths.is_empty(): load_photo(paths[0]))

func settings():
	if ui.mouse_gaze_default:
		var menu=ui.dialog("Scan photo")
		ui.note(menu,"Mouse gaze uses no cameras. Choose a photo, then ask Frisco to scan the object. The photo stays local and clears when you change projects or quit.")
		if not FileAccess.file_exists(runtime.path_join("ready")): ui.note(menu,"Run ./setup scans to install local 3D scanning.")
		ui.row(menu,"Choose photo…" if photo.is_empty() else "Replace photo…","FileText",choose_photo)
		if not photo.is_empty():
			ui.row(menu,"Clear photo","",func():
				photo=PackedByteArray()
				ui.camera_revision+=1
				ui.close_dialog())
		return
	var items = ui.dialog("3D scans")
	var status: String=ui.key_status("OpenAI")
	ui.row(items,"OpenAI API key","",ui.key_editor.bind("OpenAI",settings),false,14,status)
	ui.note(items,"During recording, Astra repeatedly sends your scan request and up to 32 thumbnails per review to OpenAI for live guidance. Building sends a final selection request and up to eight paired original and masked crops. Selected crops stay with each model version on this Mac. Adding views sends saved and new images for another build. Images can include nearby objects and readable text. API charges apply.")
	ui.note(items,"While the model tab is open, chat receives the object name and a short description of visible features. The scan photos stay out of chat.")
	var toggle = ui.row(items,"Use local 3D scans" if astra else "Use Astra for scans","",toggle_astra)
	var ready:=FileAccess.file_exists(runtime.path_join("ready"))
	toggle.disabled=guide!=null or request_id!=0 or (not astra and (not ready or status=="Add key"))
	if request_id: ui.note(items,"Wait for the current scan to finish before switching.")
	elif not ready: ui.note(items,"Install the Frisco geometry pack to scan objects.")
	elif not astra and status=="Add key": ui.note(items,"Add your OpenAI key above to enable Astra.")
	ui.row(items,"Back to Settings","",ui.settings)

func toggle_astra():
	if guide or request_id or DisplayServer.get_name()=="headless": return
	var previous:=astra
	var flag:=runtime.path_join("astra-views.enabled")
	if astra:
		if DirAccess.remove_absolute(flag)==OK: astra=false
	elif FileAccess.file_exists(runtime.path_join("ready")):
		var file:=FileAccess.open(flag,FileAccess.WRITE)
		if file:
			file.close()
			astra=true
	settings()
	if astra==previous: ui.note(ui.dialog_items,"Couldn’t save the scan preference.")

func toggle_history():
	ui.close_dialog()
	history_enabled=not history_enabled
	retry_ms=0
	if not history_enabled and owned and not ui.voice and not collecting and not until_ms:
		release()

func start_voice():
	stop_tail()
	word_time=-1.0
	last_voice=-1.0

func hear(level: float):
	if level>0.01 and packets: last_voice=packets.back().time

func words(text: String):
	if word_time<0 and "this" in text.to_lower().replace(".","").replace(",","").split(" "):
		word_time=last_voice if last_voice>=0 else (packets.back().time if packets else -1.0)

func stop_tail():
	until_ms=0
	tail_bytes=0
	tail=[]

func discard(frames: Array):
	if is_same(frames,tail): stop_tail()

func release():
	if source and owned: source.close()
	source = null
	owned = false
	reset_buffer()
	error = ""

func reset_buffer():
	packets = []
	bytes = 0
	latest = 0

func _exit_tree():
	if is_instance_valid(guide): cancel(guide.id)
	cancel(request_id)
	release()
	spoken = []

func _process(_delta):
	if ui.mouse_gaze_default: return
	if until_ms and (Time.get_ticks_msec()>=until_ms or not get_window().has_focus()): stop_tail()
	if spoken and Time.get_ticks_msec()>expires:
		spoken=[]
		spoken_text=""
	var shared = null
	if ui.gaze_view and not ui.gaze_view.mouse_mode:
		# Tracking owns all three ports, including during recenter and recovery.
		# Never fall back to a second capture session on the same scene camera.
		shared=ui.gaze_view.native_session
		if not shared:
			release()
			error="The glasses session is unavailable."
			return
	elif ui.camera_feeds: shared=ui.camera_feeds.session
	var listening: bool = ui.voice!=null and not ui.voice.stopping and not ui.voice.ended
	var history: bool=history_enabled and get_window().has_focus() and not (ui.gaze_view and ui.gaze_view.stage!="tracking")
	var active: bool=listening or collecting or until_ms>0
	var capture: bool=active or history
	if shared and not capture and not ui.camera_feeds: shared=null
	if shared!=null and shared!=source:
		if source: stop_tail()
		release()
		source=shared
	elif not shared and (not owned or not capture):
		if source: release()
	if not source and capture:
		if not active and Time.get_ticks_msec()<retry_ms: return
		opened_ms=Time.get_ticks_msec()
		if source_factory.is_valid():
			source=source_factory.call(collecting)
		elif DisplayServer.get_name()!="headless" and ClassDB.class_exists("GlassesSession"):
			source=ClassDB.instantiate("GlassesSession")
			# Only an explicit scan can request macOS camera permission.
			source.open_scene(collecting)
		else:
			if active: error="Connect the glasses and try again."
			return
		owned=true
	if not source: return
	var sample: Dictionary=source.poll_scene()
	if sample.has("jpeg") and not sample.get("error"):
		accept(sample)
		return
	# USB removal can stop delivery without a camera error. Drop stale
	# history and retry at a low rate, even if the app stays focused.
	var now:=Time.get_ticks_msec()
	var stalled:=now-latest>1000 if latest else (owned and not active and now-opened_ms>3000)
	if sample.get("error") or stalled:
		if owned and not active:
			release()
			retry_ms=now+2000
		else:
			reset_buffer()
			error=sample.get("error","The scene camera stopped responding.")

func accept(sample: Dictionary):
	var t: float=sample.time
	var n: int=sample.jpeg.size()
	if not is_finite(t) or n<100 or n>512*1024: return
	if packets:
		var dt: float=t-packets.back().time
		if dt<=0: return
		if dt>MAX_GAP: reset_buffer()
	if until_ms:
		if tail and (t<=tail.back().time or t-tail.back().time>MAX_GAP or t-tail[0].time>2*WINDOW):
			stop_tail()
		elif tail.size()>=600 or tail_bytes+n>2*LIMIT:
			stop_tail()
		else:
			tail.append(sample)
			tail_bytes+=n
	packets.append(sample)
	bytes+=n
	latest=Time.get_ticks_msec()
	error=""
	while bytes>LIMIT or packets.size()>300 or t-packets[0].time>WINDOW:
		bytes-=packets.pop_front().jpeg.size()

func recent() -> Array:
	return packets.duplicate() if packets and Time.get_ticks_msec()-latest<MAX_AGE else []

# The provider may copy a short phrase from this instruction. It cannot
# name a target from the workspace, earlier messages or its own guess.
static func named_subject(prompt: String, proposed: String) -> String:
	var words:=RegEx.create_from_string(r"[^\p{L}\p{N}]+")
	var phrase:=words.sub(proposed.to_lower()," ",true).strip_edges()
	var instruction:=" "+words.sub(prompt.to_lower()," ",true).strip_edges()+" "
	if not phrase: return ""
	var first:=phrase.get_slice(" ",0)
	if first in ["a","an","the","my","this","that"]:
		phrase=phrase.substr(first.length()).strip_edges()
	if not phrase or phrase in ["it","object","thing","this","that"]: return ""
	return phrase if " "+phrase+" " in instruction else ""

func pin(session, follow:=false):
	if ui.mouse_gaze_default: return
	session.scene_look=recent()
	if session.scene_look:
		var end: Dictionary=session.scene_look.back().duplicate()
		end.anchor=word_time if word_time>=0 else (last_voice if last_voice>=0 else end.time)
		session.scene_look[-1]=end
	if follow and not request_id and not until_ms:
		tail=session.scene_look
		tail_bytes=bytes if tail else 0
		until_ms=Time.get_ticks_msec()+AFTER_MS

func submitted(session):
	spoken=session.scene_look
	spoken_text=session.draft.strip_edges()
	session.scene_look=[]
	expires=Time.get_ticks_msec()+12000

func at_send(question: Dictionary) -> Array:
	if ui.mouse_gaze_default:
		return [] if photo.is_empty() or question.get("files") else [{"time":0.0,"jpeg":photo}]
	var selection:=spoken if spoken_text and Time.get_ticks_msec()<=expires and question.body==spoken_text else recent()
	if question.get("files") or not is_same(selection,spoken): discard(spoken)
	spoken=[]
	spoken_text=""
	return [] if question.get("files") else selection

func showing_preview() -> bool:
	return (guide!=null and guide.page.visible) or (is_instance_valid(preview) and preview.page.visible)

func hide_preview():
	if guide and guide.page.visible: guide.collapse()
	elif preview: preview.collapse()

func view_menu(target: Dictionary={}):
	var parent=ui.current.runs.get(request_id)
	if target and (not parent or parent.scan_target!=target): parent=null
	if guide or not astra or (not parent and not Asset.current(ui,target)): return
	var items=ui.dialog("Add views")
	ui.note(items,"Show another side of the same object. I’ll use the saved angles and new photos to build an undoable version." + (" The current build will finish first." if parent else ""))
	ui.row(items,"Capture from glasses","Eye",func():
		ui.close_dialog()
		submit_views(parent,target,[]))
	ui.row(items,"Choose photos…","Paperclip",func():
		ui.close_dialog()
		DisplayServer.file_dialog_show("Add photos","","",false,DisplayServer.FILE_DIALOG_MODE_OPEN_FILES,
			["*.png,*.jpg,*.jpeg,*.webp;Photos"],func(ok,paths,_filter):
				if not ok or paths.is_empty(): return
				var files: Array[String]=[]
				files.assign(paths)
				var data:=preload("res://gemini.gd").attach(files)
				if data.has("error"): ui.note(ui.dialog("Add photos"),data.error)
				else: submit_views(parent,target,data.parts)))

func submit_views(parent,target: Dictionary,parts: Array):
	var prompt:="Add these photos to the scan." if parts else "Add the current glasses view to the scan."
	var run=ui.work.begin({"user":true,"body":prompt,"files":[],"parts":[{"text":prompt}]})
	add_views(run,parent,target,parts)

func add_views(run,parent,target: Dictionary,parts: Array):
	if not astra:
		ui.work.finish(run,"Adding angles requires multi-view scanning in Settings → 3D scans.")
		return
	if parts:
		discard(run.look)
		run.look=[]
		for part in parts:
			if not part.has("inlineData"): continue
			if part.inlineData.mimeType not in ["image/png","image/jpeg","image/webp"]:
				ui.work.finish(run,"Choose JPEG, PNG or WebP photos.")
				return
			run.scan_photos.append(Marshalls.base64_to_raw(part.inlineData.data))
		if not run.scan_photos or run.scan_photos.size()>24 or (run.question.files and run.scan_photos.size()!=run.question.files.size()):
			ui.work.finish(run,"Add 1 to 24 photos at a time, without other attachments.")
			return
	if parent:
		# Record while the original builds. Keep the original run identity even
		# if it publishes (or is cancelled) in the middle of the new capture.
		if not run.scan_photos:
			var prior:=""
			if job and request_id==parent.id and job.file_exists("views.json"):
				prior=job.get_current_dir().path_join("views.json")
			var issue:=await guided_capture(run,prior,parent)
			if run.stopped: return
			if issue:
				ui.work.finish(run,issue)
				return
		while queued.has(parent.id): parent=queued[parent.id]
		queued[parent.id]=run
		run.phase="queued"
		run.answer.preview="Views queued. I’ll update the model when this build finishes."
		ui.render_messages()
		while ui.current.runs.get(parent.id)==parent and not run.stopped:
			await get_tree().process_frame
		queued.erase(parent.id)
		if run.stopped: return
		target=parent.scan_result
	if not Asset.current(ui,target):
		ui.work.finish(run,"The original scan is unavailable or changed. I kept the existing model.")
		return
	run.scan_target=target
	run.rescan=true
	await ui.work.make_model(run,"")

func progress(run, phase: String, message: String):
	if preview: preview.stage=phase
	if run.phase==phase: return
	run.phase=phase
	run.answer.preview=message
	ui.render_messages()

func cancel(id: int):
	if is_instance_valid(guide) and guide.id==id:
		guide.close()
		guide=null
	if id!=request_id: return
	if is_instance_valid(preview): preview.finish(false)
	preview=null
	if not guide: collecting=false
	if worker>0 and OS.is_process_running(worker): OS.kill(worker)
	if owned and not collecting and not ui.voice and not history_enabled and not until_ms: release()
	worker=-1
	pipes.clear()
	job=null
	request_id=0

func write_subject(path: String, hint: String) -> bool:
	var subject:=FileAccess.open(path.path_join("subject"),FileAccess.WRITE)
	if not subject or not subject.store_string(hint): return false
	subject.close()
	return true

func write_input(path: String, frames: Array, final: bool, retained: int=-1, manual:=false) -> bool:
	var file:=FileAccess.open(path.path_join("pending-look"),FileAccess.WRITE)
	if not file: return false
	var anchor: float=frames.back().time
	for sample in frames:
		if sample.has("anchor"): anchor=clampf(sample.anchor,frames[0].time,sample.time)
		if not file.store_double(sample.time-frames[0].time) or not file.store_32(sample.jpeg.size()) or not file.store_buffer(sample.jpeg): return false
	file.close()
	var meta:=FileAccess.open(path.path_join("timing"),FileAccess.WRITE)
	if not meta or not meta.store_string(JSON.stringify({"anchor":anchor-frames[0].time,"final":final,"guided":retained>=0,"retained":retained,"manual":manual})): return false
	meta.close()
	return DirAccess.rename_absolute(path.path_join("pending-look"),path.path_join("look"))==OK

func start_worker(python: String, arguments: PackedStringArray) -> String:
	if astra:
		var keys: Array=[]
		ui.models.read_key(keys,"OpenAI")
		if keys.is_empty(): return "Add an API key in Settings → 3D scans."
		arguments.append("--astra")
		# The scanner inherits an anonymous pipe. No credential in arguments or job files.
		pipes=OS.execute_with_pipe(python,arguments)
		if pipes:
			worker=pipes.pid
			if not pipes.stdio.store_line(keys[0]): return "Couldn’t pass the API key to the scanner."
	else:
		worker=OS.create_process(python,arguments)
	return "" if worker>0 else "The local 3D engine couldn’t start."

func script_path() -> String:
	if OS.has_feature("template"):
		return OS.get_executable_path().get_base_dir().path_join("../Resources/Look/live_look.py").simplify_path()
	return ProjectSettings.globalize_path("res://bin/Look/live_look.py")

func guided_capture(run, prior: String, parent=null) -> String:
	if guide: return "Finish the current recording first."
	if ui.gaze_view and ui.gaze_view.stage!="tracking": return "Finish camera setup first."
	if owned and (error or not packets): release()
	var session:=ScanGuide.new()
	guide=session
	if preview: preview.collapse()
	var prompt: String=run.question.body
	if parent:
		prompt=parent.question.body+"\nAdditional view of the same object: "+prompt
		# A parent's temporary folder may disappear when publication finishes.
		if prior:
			var file:=FileAccess.get_file_as_bytes(prior)
			session.reference=file
			prior=""
	session.mount(self,run,prior,prompt)
	run.phase="recording"
	run.answer.preview="Recording · Follow the camera guidance or choose Build now."
	ui.render_messages()
	var issue:=""
	while not session.finished and not session.issue:
		await get_tree().create_timer(.10).timeout
		if run.stopped or guide!=session: return "Capture stopped."
		if parent and (parent.stopped or (not ui.current.runs.has(parent.id) and not parent.scan_result)):
			issue="The original scan stopped."
			break
		if ui.camera_revision!=run.turn.camera_revision or (ui.gaze_view and ui.gaze_view.stage!="tracking"):
			issue="The camera view changed. Please ask again."
			break
		session.tick(Time.get_ticks_msec(),get_window().has_focus())
	if not issue: issue=session.issue
	if not issue:
		run.look=session.evidence()
		run.guided=true
	session.close()
	guide=null
	return issue

func capture(run) -> String:
	if ui.gaze_view and ui.gaze_view.stage!="tracking": return "Finish camera setup first."
	if owned: release()
	collecting=true
	var until:=Time.get_ticks_msec()+6500
	var issue:=""
	while Time.get_ticks_msec()<until:
		await get_tree().process_frame
		if run.stopped or request_id!=run.id:
			issue="Capture stopped."
			break
		if ui.camera_revision!=run.turn.camera_revision or (ui.gaze_view and ui.gaze_view.stage!="tracking"):
			issue="The camera view changed. Please ask again."
			break
		if error:
			issue=error
			break
		if packets and packets.back().time-packets.front().time>=2.5: break
	if not issue: run.look=recent()
	if request_id==run.id:
		collecting=false
		if owned: release()
	if issue: return issue
	return "" if run.look else "I didn’t get a view from the glasses. Check the scene camera and try again."

func scan(run, hint: String) -> String:
	if ui.mouse_gaze_default:
		if not FileAccess.file_exists(runtime.path_join("ready")): return "Run ./setup scans to install local 3D scanning."
		if not run.look: return "Choose a photo in … → Scan photo, then ask again. Mouse gaze uses no cameras."
	if request_id or guide: return "A 3D model is already in progress. Wait for it or stop that request."
	if not run.scan_photos and ui.gaze_view and ui.gaze_view.stage!="tracking": return "Finish camera setup first."
	var previous:=""
	if run.scan_target:
		var digest: String=ui.tabs.tools[run.scan_target.id].scan.get("views","")
		previous=Asset.views_path(ui,digest)
		if not astra or not previous or not FileAccess.file_exists(previous) or FileAccess.get_sha256(previous)!=digest:
			return "This version has no saved photos. Scan it again to start a new set."
	var python:=runtime.path_join("env/bin/python")
	var script:=script_path()
	if not FileAccess.file_exists(runtime.path_join("ready")) or not FileAccess.file_exists(python) or not FileAccess.file_exists(script):
		return "The local 3D model files are missing on this Mac."
	request_id=run.id
	var diagnostics := "--camera-diagnostics" in OS.get_cmdline_user_args()
	var started := Time.get_ticks_msec()
	var phase := ""
	if astra and not run.scan_photos and not run.guided:
		var issue:=await guided_capture(run,previous)
		if issue or run.stopped or request_id!=run.id: return issue
	preview=ScanPreview.new()
	preview.mount(ui,started,run.turn.navigation)
	if run.scan_target: preview.collapse()
	if diagnostics: print("Camera scan ",started," started")
	if not run.scan_photos and not run.look and (not is_same(run.look,tail) or error):
		discard(run.look)
		progress(run,"looking","Looking through the scene camera…")
		var capture_error:=await capture(run)
		if run.stopped or request_id!=run.id or capture_error: return capture_error
	job=DirAccess.create_temp("frisco-look")
	if not job: return "I couldn’t start a private workspace for this model."
	var path:=job.get_current_dir()
	if previous and job.copy(ProjectSettings.globalize_path(previous),path.path_join("previous.json"))!=OK:
		return "I couldn’t load the saved angles."
	for i in run.scan_photos.size():
		var file:=FileAccess.open(path.path_join("photo-%02d.img"%i),FileAccess.WRITE)
		if not file or not file.store_buffer(run.scan_photos[i]): return "I couldn’t prepare the attached photos."
		file.close()
	if not write_subject(path,run.question.body if astra else hint): return "I couldn’t prepare the camera view. Check the free space on this Mac."
	var sent:=0
	var sequence:=-1
	progress(run,"finding","Finding the object in your view…")
	var arguments:=PackedStringArray(["-I","-B",script,path])
	var issue:=start_worker(python,arguments)
	if issue: return issue
	var deadline:=Time.get_ticks_msec()+(900000 if astra else 120000)
	var status:=path.path_join("status.json")
	while Time.get_ticks_msec()<deadline:
		await get_tree().create_timer(.12).timeout
		if run.stopped or request_id!=run.id: return ""
		var running:=OS.is_process_running(worker)
		var result:=preload("res://canvas_document.gd").parse(FileAccess.get_file_as_string(status)) if FileAccess.file_exists(status) else {}
		if result.get("phase") in ["separating","generating","fitting"]:
			preview.collect(path)
		if diagnostics and phase!=result.get("phase",""):
			phase=result.get("phase","")
			print("Camera scan ",Time.get_ticks_msec()," ",phase," elapsed_ms=",Time.get_ticks_msec()-started)
		# The worker atomically commits a final status before its Python
		# runtime shuts down. Let it quit normally on a finished request.
		if result.get("phase") in ["done","error"]: worker=-1
		if result.get("phase")=="sampling" and int(result.sequence)!=sequence:
			var final:=not is_same(run.look,tail) or error!=""
			if running and not final and (astra or run.look.size()<sent+12):
				progress(run,"waiting","Looking for a clear view…")
				continue
			if not run.look: return "I didn’t get a view from the glasses. Check the scene camera and try again."
			if not write_input(path,run.look,final,0 if run.guided else -1): return "I couldn’t prepare the camera view. Check the free space on this Mac."
			sequence=int(result.sequence)
			sent=run.look.size()
		if result.get("phase") in ["selecting","separating","generating","fitting","done","error"]:
			discard(run.look)
			run.look=[]
		match result.get("phase"):
			"selecting": progress(run,"selecting","Identifying the object and choosing views…")
			"separating": progress(run,"separating","Separating the object from its background…")
			"generating": progress(run,"generating","Building a 3D model from %d views. This can take several minutes." % result.views)
			"fitting": progress(run,"fitting","Building the 3D model on this Mac…")
			"error":
				match result.get("reason"):
					"key": return "Check the API key in Settings → 3D scans."
					"selection": return "I couldn’t select usable views. Please try another scan."
					"provider": return "The scan failed. Check your connection and API access."
					"incomplete": return "The model is incomplete. Try another scan."
					"target":
						if run.scan_target: return "I couldn’t match a useful new angle. I kept the existing model."
						return "I couldn’t identify the requested object. Show it clearly and ask me to scan again."
					"empty": return "I couldn’t separate an object from the background. Which object do you mean?"
					"input": return "The camera view was interrupted. Please try again."
				return "I couldn’t build a model from this view."
			"done":
				if not run.scan_target and not run.turn.origin_available(ui): return "The original Canvas closed before the model was ready."
				var failure := Asset.publish(ui,run,result,path.path_join("model.glb"))
				preview.finish(failure.is_empty())
				preview=null
				return failure
		if not running: return "The local 3D engine stopped before the model was ready."
	return "The 3D model took too long. Please try again."
