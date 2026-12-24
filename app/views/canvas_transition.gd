extends Control

# A snapshot owned and driven by Canvas motion. Never read back the
# window, camera, overlay or the compositor.
var elapsed := 0.0
var age := 0.0
var duration := 0.16
var awaiting_content := false
var scroll := 0

func capture(ui, wait: bool, intent: String) -> bool:
	set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	if ui.preview:
		var page = ui.preview.page
		if not page.texture: return false
		var old := TextureRect.new()
		old.texture = page.texture
		old.material = page.material.duplicate()
		old.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		add_child(old)
		old.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	else:
		# Copy only visible native text. It is already shaped and the labels
		# can be rendered at native DPI even with a fractional scale factor.
		var canvas = ui.canvas
		if not canvas.is_visible_in_tree(): return false
		var paper := ColorRect.new()
		paper.color = ui.appearance.color(ui.BG)
		add_child(paper)
		paper.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
		var clip := Control.new()
		clip.clip_contents = true
		add_child(clip)
		clip.position = canvas.global_position-global_position
		clip.size = canvas.size
		for block in canvas.body.get_children():
			for text in block.get_children():
				if text is RichTextLabel and text.get_global_rect().intersects(canvas.get_global_rect()):
					var old = text.duplicate(0)
					clip.add_child(old)
					old.position = text.global_position-canvas.global_position
					old.size = text.size
	awaiting_content = wait
	duration = 0.1 if ui.appearance.reduced() else (0.22 if intent=="recompose" else 0.16)
	scroll = ui.canvas.scroll_vertical
	return true

func advance(ui, dt: float) -> bool:
	age += dt
	# A slow or failed reader must always surface its native loading/error UI.
	if awaiting_content and ui.preview and not ui.preview.banner.visible:
		if age<1.2 and (not ui.preview.page.texture or ui.preview.transitioning()): return false
		awaiting_content = false
	if not ui.preview and ui.canvas.scroll_vertical!=scroll: return true
	elapsed += dt
	var t := clampf(elapsed/duration,0,1)
	modulate.a = 1.0-t*t*(3.0-2.0*t)
	return t>=1
