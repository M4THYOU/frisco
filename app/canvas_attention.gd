extends RefCounted

# Capture semantic evidence during dictation. A tab switch, the time spent
# reviewing a draft, or a retry must never substitute today's live gaze for it.
var ui
var speech := {}
var transcript := ""
var source
var typing_until := 0
var last_stable := {}
var interrupted_target := {}

func _init(workspace):
	ui = workspace

func tracker() -> int:
	return ui.gaze_view.get_instance_id() if ui.gaze_view and ui.gaze_view.stage=="tracking" and not ui.camera_covers_canvas() else 0

func surface():
	if ui.pages.rects or ui.studio.split or ui.tabs.tools.has(ui.tabs.active): return ui.studio.surface(ui.studio.focus_id())
	return ui.preview if ui.preview else ui.canvas

func binding() -> Dictionary:
	var s = surface()
	var id: String=ui.studio.focus_id()
	var result := {"surface":s.get_instance_id(),"epoch":s.epoch,"tracker":tracker(),
		"revision":s.copy.revision if s==ui.page_surface else ui.tabs.revision(id)[1]}
	if ui.tabs.files.has(id) and s==ui.readers.get(id) and s.analysis_token:
		result.sheet = s.analysis_token
	return result

func before_motion(s):
	# The renderer is about to invalidate its hit map. Keep only a recent,
	# settled fixation for speech starting inside this short visual change.
	if not tracker() or s!=surface() or not s.references.recent: return
	var hit: Dictionary = s.references.recent.back()
	if hit.end-hit.start<s.references.dwell_ms or not hit.key: return
	last_stable = {"origin":ui.tabs.active,"at":hit.end,"surface":s.get_instance_id(),
		"epoch":s.epoch,"tracker":tracker(),"spot":ui.gaze_view.dot_position(),
		"candidate":{"key":hit.key,"text":hit.text,"role":hit.role,"before_change":true}}

func previous_target() -> Dictionary:
	var g = ui.gaze_view
	if not last_stable or not tracker() or not g.has_live_dot() or ui.shade: return {}
	if not ui.motion_layer.visible and not (ui.preview and ui.preview.transitioning()): return {}
	if last_stable.origin!=ui.tabs.active or last_stable.surface!=source.get_instance_id() \
			or last_stable.epoch!=source.epoch or last_stable.tracker!=tracker(): return {}
	if Time.get_ticks_msec()-last_stable.at>550 or ui.dock.covers(g.dot_position()) \
			or last_stable.spot.distance_to(g.dot_position())>42: return {}
	return last_stable.candidate

func release_motion():
	# The user may have visited other tabs while dictating.
	for pane in ui.readers.values()+[ui.page_surface]:
		if is_instance_valid(pane): pane.hold_motion(false)
	interrupted_target = {}

func start(prefix: String):
	if not prefix or prefix.strip_edges()!=transcript:
		speech = {}
		transcript = ""
	source = surface()
	interrupted_target = previous_target()
	if ui.preview: ui.preview.hold_motion(true)
	source.references.start_voice(prefix)

func sample(rms: float):
	if rms<0.002 or not tracker(): return
	var s = surface()
	if source!=s:
		source = s
		interrupted_target = {}
		s.references.start_voice("")
	s.references.sample_speech(rms)
	var candidates: Array = s.references.speech_candidates()
	if interrupted_target and not candidates and last_stable.tracker==tracker():
		candidates = [interrupted_target]
	if candidates:
		speech = {"origin":ui.studio.focus_id(),"binding":binding(),"candidates":candidates,
			"timing":s.references.timing(candidates,true),"sample_at":Time.get_ticks_msec(),
			"generation":ui.tabs.revision(ui.studio.focus_id())[0]}

func words(_text: String):
	transcript = ui.editor.text.strip_edges()
	if is_instance_valid(source): source.references.draft = transcript

func capture(question: Dictionary):
	if question.get("detached_voice",false): return
	if not question.has("origin"):
		question.origin = ui.studio.focus_id()
		question.generation = ui.tabs.revision(question.origin)[0]
		if transcript and question.body.strip_edges()==transcript: question.voice_timing=[]
		if speech and transcript and question.body.strip_edges()==transcript:
			question.origin = speech.origin
			question.generation = speech.generation
			question.gaze_binding = speech.binding
			question.gaze_candidates = speech.candidates
			question.voice_timing = speech.get("timing",[])
			question.voice_at = speech.get("sample_at",0)
	speech = {}
	transcript = ""
	source = null
	interrupted_target = {}
	typing_until = 0

func protect_typing():
	if not ui.voice and tracker() and ui.editor.has_focus() and ui.editor.text:
		typing_until = Time.get_ticks_msec()+360

func guards(turn, result: Dictionary) -> bool:
	var now := Time.get_ticks_msec()
	if ui.voice and speech and turn.affects(speech.origin,result): return true
	return (ui.voice!=null or now<ui.protect_until or now<typing_until) and ui.studio.visible_ids().any(func(id):return turn.affects(id,result))
