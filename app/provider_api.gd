extends RefCounted

# Translate only portable blocks. Provider-private reasoning, tool signatures
# and execution records must never be replayed to another vendor.
static func request(provider: String, model: String, system: String, history: Array, structured: bool) -> Dictionary:
	var openai := provider=="OpenAI"
	var messages := []
	for turn in history:
		var blocks := []
		var assistant: bool = turn.role=="model"
		for part in turn.parts:
			if part.get("thought",false): continue
			if part.get("text",""):
				var kind := "output_text" if assistant else "input_text"
				blocks.append({"type":kind if openai else "text","text":part.text})
			elif part.has("inlineData") and not assistant:
				var media: Dictionary = part.inlineData
				var mime: String = media.mimeType
				var pdf := mime=="application/pdf"
				if not pdf and not mime in ["image/png","image/jpeg","image/webp","image/gif"]:
					if not is_same(turn,history.back()):
						blocks.append({"type":"input_text" if openai else "text","text":"[Earlier %s attachment unavailable]"%mime})
						continue
					return {"error":"Unsupported attachment (%s). Try a PNG, JPEG, WebP or PDF."%mime}
				if openai:
					var url := "data:%s;base64,%s"%[mime,media.data]
					blocks.append({"type":"input_file","filename":"attachment.pdf","file_data":url} if pdf else {"type":"input_image","image_url":url})
				else:
					blocks.append({"type":"document" if pdf else "image","source":{"type":"base64","media_type":mime,"data":media.data}})
		if blocks: messages.append({"role":"assistant" if assistant else "user","content":blocks})
	if openai:
		var body := {"model":model,"instructions":system,"input":messages,"stream":true,"store":false}
		if structured: body.text = {"format":{"type":"json_object"}}
		return {"host":"api.openai.com","path":"/v1/responses","body":body}
	return {"host":"api.anthropic.com","path":"/v1/messages","body":{"model":model,"system":system,"messages":messages,"stream":true,"max_tokens":16384}}

static func consume(client, event: Dictionary):
	match event.get("type",""):
		"response.output_text.delta":
			client.response += str(event.delta)
		"response.completed":
			client.completed = event.response.status=="completed"
			client.trace.model = event.response.get("model",client.trace.model)
			client.trace.reasoning_tokens = int(event.response.get("usage",{}).get("output_tokens_details",{}).get("reasoning_tokens",0))
		"response.failed","response.incomplete","response.refusal.done":
			client.failure = "The response was incomplete. Try a shorter or different request."
		"message_start":
			client.trace.model = event.message.get("model",client.trace.model)
		"content_block_delta":
			if event.delta.type=="text_delta": client.response += str(event.delta.text)
		"message_delta":
			if event.delta.get("stop_reason")!="end_turn":
				client.failure = "The response stopped (%s)."%event.delta.get("stop_reason","unknown")
			else: client.end_turn = true
		"message_stop":
			client.completed = client.end_turn
