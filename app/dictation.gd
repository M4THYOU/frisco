extends Node

signal level(rms: float)
signal status(label: String)
signal transcript(text: String)
signal finished(error: String)

const MODEL := "gemini-transcribe-live-1"
const ENDPOINT := "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
var bus_name := ""
var previous: Node
var detached := {}
var scene_look := []
var draft := ""
var project := {}
var socket := WebSocketPeer.new()
var player := AudioStreamPlayer.new()
var capture := AudioEffectCapture.new()
var microphone: RefCounted
var last_audio := 0
var setup_sent := false
var manual_turn := false
var final_words := false
var generation_done := false
var ready_for_audio := false
var stopping := false
var ended := false
var committed := ""
var interim := ""
var deadline := 0
var settle := 0
var rate := 0
var phase := 0
var sample_sum := 0.0
var samples := 0
var source: AudioStream = AudioStreamMicrophone.new()
var start_time := 0
var energy := 0.0
var window := 0

func start():
	add_child(player)
	set_process(false)
	status.emit("Starting dictation…")
	var key := []
	var task := WorkerThreadPool.add_task(preload("res://gemini.gd").read_key.bind(key))
	while not WorkerThreadPool.is_task_completed(task):
		await get_tree().process_frame
	WorkerThreadPool.wait_for_task_completion(task)
	if ended: return
	if key.is_empty():
		end("Add a dictation key in Settings → Provider keys.")
		return
	socket.handshake_headers = PackedStringArray(["x-goog-api-key: "+key[0]])
	socket.outbound_buffer_size = 1048576
	if socket.connect_to_url(ENDPOINT) != OK:
		end("Couldn’t start dictation.")
		return
	deadline = Time.get_ticks_msec()+18000
	set_process(true)

func send_event(event: Dictionary):
	if socket.send_text(JSON.stringify(event)) != OK:
		end("The dictation connection couldn’t keep up. Please try again.")

func _process(_dt):
	socket.poll()
	if socket.get_ready_state() == WebSocketPeer.STATE_OPEN:
		if not setup_sent:
			setup_sent = true
			# A table command has explicit push-to-talk boundaries. Pauses while
			# looking at another group must not finalize half an instruction.
			manual_turn = project.has("sheet")
			var setup := {"model":"models/"+MODEL,"generationConfig":{"responseModalities":["TEXT"]},"inputAudioTranscription":{}}
			if manual_turn: setup.realtimeInputConfig = {"automaticActivityDetection":{"disabled":true}}
			send_event({"setup":setup})
		while socket.get_available_packet_count() and not ended:
			var event = JSON.parse_string(socket.get_packet().get_string_from_utf8())
			if not event is Dictionary or event.has("error"):
				end("I couldn’t transcribe this session.")
				return
			if event.has("setupComplete"):
				ready_for_audio = true
				start_time = Time.get_ticks_msec()
				deadline = start_time+300000
				if manual_turn: send_event({"realtimeInput":{"activityStart":{}}})
				open_microphone()
				status.emit("Listening · click to finish")
			var content: Dictionary = event.get("serverContent",{})
			if content.has("inputTranscription"):
				var words := str(content.inputTranscription.get("text","")).strip_edges()
				if words:
					committed = (committed+" "+words).strip_edges()
					interim = ""
					if stopping: final_words = true
			if content.has("interimInputTranscription"):
				interim = str(content.interimInputTranscription.get("text","")).strip_edges()
			if content.has("inputTranscription") or content.has("interimInputTranscription"):
				transcript.emit((committed+" "+interim).strip_edges())
				if stopping: settle = Time.get_ticks_msec()+1500
			if stopping and content.get("turnComplete",false) and committed and interim.is_empty():
				end("")
				return
			if stopping and manual_turn and content.get("generationComplete",false): generation_done = true
		# The transcript and completion notification can arrive separately.
		# Drain this batch before releasing a completed turn. Keep the quiet
		# timeout below for a missing notification or an earlier final segment.
		if stopping and final_words and generation_done and interim.is_empty():
			end("")
			return
		if ready_for_audio and not stopping:
			drain_microphone()
	elif socket.get_ready_state()==WebSocketPeer.STATE_CLOSED:
		end("The connection dropped during dictation.")
		return
	var now := Time.get_ticks_msec()
	if stopping and settle and now>=settle and committed and not interim:
		end("")
	elif now>=deadline:
		if ready_for_audio and not stopping: stop()
		elif stopping and not committed and not interim: end("No speech detected. Check your input device and microphone permission in System Settings.")
		else: end("Dictation timed out. Review any partial text.")

func open_microphone():
	if source is AudioStreamMicrophone and ClassDB.class_exists("FriscoMicrophone"):
		microphone = ClassDB.instantiate("FriscoMicrophone")
		microphone.open()
		return
	AudioServer.add_bus()
	var bus := AudioServer.bus_count-1
	bus_name = "Gemini dictation %d"%get_instance_id()
	AudioServer.set_bus_name(bus,bus_name)
	capture.buffer_length=1.0
	AudioServer.add_bus_effect(bus,capture)
	AudioServer.set_bus_mute(bus,true)
	rate = roundi(AudioServer.get_mix_rate())
	player.bus = bus_name
	player.stream = source
	player.play()

func drain_microphone():
	if microphone:
		var event: Dictionary = microphone.poll()
		if event.has("error"):
			end(event.error)
		elif event.has("pcm"):
			last_audio = Time.get_ticks_msec()
			send_pcm(event.pcm)
		elif (last_audio and Time.get_ticks_msec()-last_audio>6000) or (not last_audio and Time.get_ticks_msec()-start_time>20000):
			end("No microphone audio received. Check your input device and microphone permission.")
		return
	var count := capture.get_frames_available()
	if count==0: return
	var pcm := PackedByteArray()
	for frame in capture.get_buffer(count):
		sample_sum += (frame.x+frame.y)*0.5
		samples += 1
		phase += 16000
		if phase >= rate:
			phase -= rate
			var value := clampf(sample_sum/samples,-1,1)
			var offset := pcm.size()
			pcm.resize(offset+2)
			pcm.encode_s16(offset,roundi(value*32767))
			samples = 0
			sample_sum = 0
	if not pcm.is_empty(): send_pcm(pcm)

func send_pcm(bytes: PackedByteArray):
	# 32 ms per dot from the exact mono signal sent to Gemini, for both
	# native microphone input and the Godot/synthetic audio source.
	for offset in range(0,bytes.size(),2):
		var value := bytes.decode_s16(offset)/32768.0
		energy += value*value
		window += 1
		if window==512:
			level.emit(sqrt(energy/512))
			energy = 0.0
			window = 0
	send_event({"realtimeInput":{"audio":{"mimeType":"audio/pcm;rate=16000","data":Marshalls.raw_to_base64(bytes)}}})

func stop():
	if ended or stopping: return
	if not ready_for_audio:
		end("")
		return
	drain_microphone()
	if ended: return
	close_microphone()
	stopping = true
	status.emit("Finishing dictation…")
	deadline = Time.get_ticks_msec()+8500
	settle = Time.get_ticks_msec()+1500
	if manual_turn: send_event({"realtimeInput":{"activityEnd":{}}})
	else: send_event({"realtimeInput":{"audioStreamEnd":true}})

func close_microphone():
	if microphone:
		microphone.close()
		microphone = null
	if player.playing: player.stop()
	if bus_name:
		var bus := AudioServer.get_bus_index(bus_name)
		if bus>=0: AudioServer.remove_bus(bus)
		bus_name=""

func end(error: String):
	if ended: return
	ended = true
	set_process(false)
	close_microphone()
	socket.close()
	# Capture and transcription can overlap. Release the completed transcripts
	# in Return order, even when a later socket receives turnComplete first.
	if is_instance_valid(previous) and not previous.is_queued_for_deletion():
		await previous.finished
	finished.emit(error)

func _exit_tree():
	close_microphone()
	socket.close()
