extends RefCounted

# Store semantic fixations locally. Screen positions and camera data never enter the request.
var recent: Array = []
var spoken: Array = []
var draft := ""
var last_voice_sample := -1
var speech_floor := -1
var excerpts := {}
var dwell_ms := 80

func observe(hit: Dictionary, now: int, precise := false):
	if hit.is_empty(): return
	# Mouse targeting is immediate. Still require a brief hold before speech
	# can refer to an element crossed on the way to another one.
	dwell_ms = 45 if precise else 80
	var last: Dictionary = recent.back() if recent else {}
	if last and last.id == hit.id and last.text == hit.label and now-last.end < 180:
		last.end = now
		return
	recent.append({"id":hit.id,"key":hit.key,"role":hit.tag,"text":hit.label,"start":now,"end":now})
	if recent.size()>40: recent.pop_front()

func start_voice(prefix: String):
	if prefix.is_empty() or prefix.strip_edges()!=draft:
		spoken.clear()
		draft = ""
	last_voice_sample = -1
	# Carry the fixation at the shortcut into the first audio window. A
	# previous instruction can have finished on another object less than
	# a second ago. Include subsequent glances throughout this utterance.
	speech_floor = Time.get_ticks_msec()
	for i in range(recent.size()-1,-1,-1):
		if recent[i].end-recent[i].start>=dwell_ms:
			speech_floor = recent[i].end
			break

func sample_speech(rms: float, now := Time.get_ticks_msec()):
	if rms<0.002: return
	if last_voice_sample >= 0 and now-last_voice_sample<80: return
	var since := maxi(now-1300,maxi(last_voice_sample,speech_floor))
	last_voice_sample = now
	for item in recent:
		if item.end < since or item.end-item.start < dwell_ms: continue
		if spoken.is_empty() or spoken.back().start != item.start:
			# Each interval can occur in several overlapping audio windows.
			if spoken.any(func(seen): return seen.start == item.start): continue
			spoken.append(item)
			if spoken.size()>12: spoken.pop_front()

func request_excerpt(key: String, now: int) -> bool:
	if not key or excerpts.has(key) or not recent or now-recent.back().start<80: return false
	if excerpts.size()>=10: excerpts.erase(excerpts.keys()[0])
	excerpts[key] = {}
	return true

func receive_excerpt(key: String, value: Dictionary):
	if excerpts.has(key) and JSON.stringify(value).length()<14000: excerpts[key] = value

# Local metadata stays separate from candidate dictionaries sent to providers.
func timing(hits: Array, voice: bool) -> Array:
	var intervals := []
	var pool: Array = spoken if voice else recent
	var cursor := pool.size()
	var now := Time.get_ticks_msec()
	for i in range(hits.size()-1,-1,-1):
		while cursor>0:
			cursor-=1
			var item: Dictionary=pool[cursor]
			if item.key!=hits[i].key or item.end-item.start<dwell_ms: continue
			intervals.push_front({"dwell_ms":item.end-item.start,"age_ms":now-item.end})
			break
	return intervals if intervals.size()==hits.size() else []

func candidates(prompt: String) -> Array:
	var use_spoken := not draft.is_empty() and prompt.strip_edges()==draft
	var selected := spoken if use_spoken else recent
	return summarize(selected,use_spoken)

func speech_candidates() -> Array:
	return summarize(spoken,true)

func summarize(selected: Array, use_spoken: bool) -> Array:
	var now := Time.get_ticks_msec()
	var result := []
	for item in selected:
		if not use_spoken and (now-item.end>1800 or item.end-item.start<dwell_ms): continue
		result.append({"key":item.key,"role":item.role,"text":item.text})
	result = result.slice(maxi(0,result.size()-8))
	# Context for the latest fixation only, not every cell crossed en route.
	if result and excerpts.get(result.back().key):
		result.back().excerpt = excerpts[result.back().key]
	return result

func reset():
	recent.clear()
	excerpts.clear()
	spoken.clear()
	draft = ""
	last_voice_sample = -1
	speech_floor = -1
