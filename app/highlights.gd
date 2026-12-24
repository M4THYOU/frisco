extends Control

enum Treatment { MARKER, HALO, BUBBLE, BUTTON, COMPOSER, ELEMENT }

const REACH := 9.0
const ELEMENT_REACH := 8.0 # Match the local webpage's near-miss probes.
const TOOLBAR_REACH := 18.0
const Focus = preload("res://gaze_focus.gd")
var focus := Focus.new()
var layout_state: Array = []
var workspace
var marker := {}
var outline := StyleBoxFlat.new()
var glow: Texture2D
var highlighted_bubble: PanelContainer
var highlighted_button: Button
var original_button_styles := {}
var button_was_flat := false
var composer_highlighted := false

func _ready():
	workspace = get_parent()
	mouse_filter = MOUSE_FILTER_IGNORE
	set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	z_index = 10
	outline.draw_center = false
	outline.set_corner_radius_all(5)
	outline.set_border_width_all(1)
	outline.border_color = Color(0.76,0.45,0.24,0.6)
	# Like the web preview, draw the outline beneath chat and dialogs.
	workspace.main.draw.connect(draw_document_mark)
	workspace.appearance.mode_changed.connect(repaint)
	repaint()
	set_process(false)

func repaint():
	if composer_highlighted: paint_composer(true)
	if is_instance_valid(highlighted_bubble): paint_bubble(highlighted_bubble, true)
	glow = get_theme_icon("pointer_glow", "Frisco")
	queue_redraw()

func refresh():
	set_process(workspace.gaze_view != null)
	if not is_processing():
		clear_focus()

func clear_focus():
	focus.reset()
	show_mark({})

func _process(_delta):
	var gaze = workspace.gaze_view
	if gaze == null or not gaze.has_live_dot() or Time.get_ticks_msec() - gaze.last_eyes > Focus.STALE_MS:
		clear_focus()
		return
	var layout := [size, workspace.main.get_global_rect(), workspace.composer.get_global_rect(), workspace.transcript.scroll_vertical, workspace.shade, workspace.current]
	layout.append_array([workspace.canvas.scroll_vertical,workspace.dock.mode,workspace.canvas.document.revision,workspace.dock.read_in_chat.get_global_rect() if workspace.dock.read_in_chat.visible else Rect2()])
	if layout != layout_state:
		clear_focus()
		layout_state = layout
	if gaze.last_eyes == focus.last_sample: return
	sample(gaze.dot_position(), gaze.last_eyes)

func sample(point: Vector2, now: int):
	var hit := at_point(point)
	var key := target_key(hit)
	var element: bool = hit.get("look") == Treatment.ELEMENT
	var precise: bool = workspace.gaze_view and workspace.gaze_view.get("mouse_mode")
	if precise and not element and marker.get("look") == Treatment.ELEMENT:
		clear_focus()
	focus.observe(key, hit.get("line", -1), now, precise and element)
	if focus.active == key and not hit.is_empty():
		if element:
			workspace.canvas.references.observe(hit.reference, now, precise)
		elif hit.line >= 0:
			var text := instance_from_id(hit.owner) as RichTextLabel
			hit = reading_mark(text, focus.line) if focus.line >= 0 else paragraph_mark(text, key[1])
		show_mark(hit)
	elif focus.active.is_empty() or not is_instance_id_valid(focus.active[0]):
		show_mark({})

func target_key(hit: Dictionary) -> Array:
	if hit.is_empty(): return []
	return [hit.owner, hit.get("paragraph", -1)]

func show_mark(active: Dictionary):
	var look: int = active.get("look", -1)
	set_highlighted_button(instance_from_id(active.owner) as Button if look == Treatment.BUTTON else null)
	if composer_highlighted != (look == Treatment.COMPOSER):
		composer_highlighted = look == Treatment.COMPOSER
		paint_composer(composer_highlighted)
	set_highlighted_bubble(instance_from_id(active.owner) as PanelContainer if look == Treatment.BUBBLE else null)
	var next := active if look in [Treatment.MARKER, Treatment.ELEMENT] or (look == Treatment.HALO and active.get("anchored", false)) else {}
	if next != marker:
		if look == Treatment.ELEMENT or marker.get("look") == Treatment.ELEMENT:
			workspace.main.queue_redraw()
		marker = next
		queue_redraw()

func set_highlighted_button(button: Button):
	if is_instance_valid(highlighted_button):
		if highlighted_button == button: return
		for state in original_button_styles:
			if original_button_styles[state]:
				highlighted_button.add_theme_stylebox_override(state, original_button_styles[state])
			else:
				highlighted_button.remove_theme_stylebox_override(state)
		highlighted_button.flat = button_was_flat
	original_button_styles.clear()
	highlighted_button = button
	if not button: return
	button_was_flat = button.flat
	button.flat = false
	var hover := button.get_theme_stylebox("hover")
	for state in [&"normal", &"disabled", &"pressed"]:
		if button == workspace.send and state == &"pressed": continue
		original_button_styles[state] = button.get_theme_stylebox(state) if button.has_theme_stylebox_override(state) else null
		button.add_theme_stylebox_override(state, hover)

func paint_composer(active: bool):
	var panel: StyleBoxFlat = workspace.composer.get_theme_stylebox("panel")
	var base: Color = workspace.appearance.color("chat_entry")
	panel.bg_color = base.lerp(workspace.appearance.color("chat_hover"), 0.55) if active else base

func set_highlighted_bubble(bubble: PanelContainer):
	if is_instance_valid(highlighted_bubble):
		if highlighted_bubble == bubble: return
		paint_bubble(highlighted_bubble, false)
	highlighted_bubble = bubble
	if bubble: paint_bubble(bubble, true)

func paint_bubble(bubble: PanelContainer, active: bool):
	# Tint the bubble's own surface so padding, corners and scroll clipping
	# follow the actual message, with the text drawn above the highlight.
	var style: StyleBoxFlat = bubble.get_theme_stylebox("panel")
	var base: Color = workspace.appearance.color("bubble")
	style.bg_color = base.lerp(workspace.appearance.color("accent"), 0.23) if active else base

func at_point(point: Vector2, reach := REACH) -> Dictionary:
	# Only the top surface can attract gaze, even at a drawer or modal edge.
	for i in range(workspace.get_child_count()-1, -1, -1):
		var layer = workspace.get_child(i)
		if layer != workspace.shade and layer != workspace.main and not layer.is_in_group("preview_pane") and not layer.is_in_group("chat_overlay"): continue
		if layer.visible and layer.get_global_rect().has_point(point):
			if workspace.motion_layer.fade and layer==workspace.main and point.y>=52: return {}
			return pick(layer, point, reach)
	return {}

func distance_to(rect: Rect2, point: Vector2) -> float:
	return point.distance_to(point.clamp(rect.position, rect.end))

func pick(control: Control, point: Vector2, reach: float, bubble: PanelContainer = null) -> Dictionary:
	if control.is_in_group("preview_bitmap"): return {}
	var bounds := control.get_global_rect()
	if not bounds.has_area() or not bounds.grow(reach).has_point(point): return {}
	if control is RichTextLabel and control.has_meta("gaze_key") and not bubble:
		return element_mark(control, point, minf(reach, ELEMENT_REACH))
	if control.clip_contents and not bounds.has_point(point): return {}
	var clip := clip_bounds(control)
	if not clip.has_point(point): return {}
	if control.is_in_group("user_message_bubbles"): bubble = control as PanelContainer
	var best := {}
	if control is RichTextLabel and not bubble:
		for n in control.get_line_count():
			var line := line_bounds(control, n).intersection(clip)
			if line.position.y > point.y + reach: break
			if not line.has_area(): continue
			var distance := distance_to(line, point)
			if distance > reach or distance >= best.get("distance", INF): continue
			best = reading_mark(control, n)
			if best.is_empty(): continue
			best.distance = distance
			best.paragraph = control.get_character_paragraph(control.get_line_range(n).x)
		return best
	if control is BaseButton or control is TextEdit or control is LineEdit or control == workspace.grip or (not bubble and (control is Label or control is TextureRect)):
		if control is Label:
			if control.text.is_empty(): return {}
			bounds = label_ink(control)
		var visible_bounds := bounds.intersection(clip)
		if not visible_bounds.has_area(): return {}
		var distance := distance_to(visible_bounds, point)
		if distance > reach: return {}
		best = component(control, point)
		if not best.is_empty():
			best.distance = distance
			best.anchored = control is TextureRect or control == workspace.grip
		return best
	for i in range(control.get_child_count()-1, -1, -1):
		var child := control.get_child(i)
		if child is Control and child.visible:
			var child_reach := reach
			if reach > 0 and control == workspace.composer and child is Button and bounds.has_point(point):
				child_reach = TOOLBAR_REACH
			var hit := pick(child, point, child_reach, bubble)
			if not hit.is_empty() and (best.is_empty() or rank_distance(hit, reach) < rank_distance(best, reach)):
				best = hit
	if not best.is_empty(): return best
	if control == bubble or control == workspace.composer:
		var distance := distance_to(bounds.intersection(clip), point)
		if distance <= reach:
			best = bubble_mark(bubble) if control == bubble else component(control, point)
			if not best.is_empty(): best.distance = distance
	return best

# Give a nearby incumbent a small advantage at shared edges, within the
# same bounded search. A composer fallback never competes with its children.
func rank_distance(hit: Dictionary, reach: float) -> float:
	if hit.look == Treatment.ELEMENT and workspace.gaze_view and workspace.gaze_view.get("mouse_mode"):
		return hit.distance
	return hit.distance - 3.0 if reach > 0 and target_key(hit) == focus.active else float(hit.distance)

# A hard return starts another element. A soft wrap stays inside the same
# full-width box, including the space after the last word on a short line.
func element_mark(text: RichTextLabel, point: Vector2, reach: float) -> Dictionary:
	var clip := clip_bounds(text)
	if not clip.has_point(point): return {}
	var bounds := text.get_global_rect()
	var count := text.get_paragraph_count()
	# Jump to the first paragraph within reach, even far down a long note.
	var first := 0
	var limit := count
	while first + 1 < limit:
		var mid := (first + limit) >> 1
		if bounds.position.y + text.get_paragraph_offset(mid) <= point.y - reach:
			first = mid
		else:
			limit = mid
	var best := {}
	for i in range(first, count):
		var top := bounds.position.y + text.get_paragraph_offset(i)
		if top > point.y + reach: break
		var bottom := bounds.end.y if i+1 == count else bounds.position.y + text.get_paragraph_offset(i+1)
		var area := Rect2(bounds.position.x, top, bounds.size.x, bottom-top).intersection(clip)
		if not area.has_area(): continue
		var distance := distance_to(area, point)
		if distance > reach: continue
		var reference: Dictionary = workspace.canvas.reference(text, i)
		if reference.is_empty(): continue
		var hit := make_mark(text, -1, Treatment.ELEMENT, area, clip)
		hit.paragraph = i
		hit.reference = reference
		hit.distance = distance
		if best.is_empty() or rank_distance(hit, reach) <= rank_distance(best, reach):
			best = hit
	return best

func paragraph_mark(text: RichTextLabel, paragraph: int) -> Dictionary:
	var lines: Array[Rect2] = []
	var clip := clip_bounds(text)
	for n in text.get_line_count():
		if text.get_character_paragraph(text.get_line_range(n).x) != paragraph: continue
		var mark := reading_mark(text, n)
		if not mark.is_empty(): lines.append(mark.rect)
	if lines.is_empty(): return {}
	return {"owner": text.get_instance_id(), "look": Treatment.MARKER, "lines": lines, "clip": clip}

func bubble_mark(bubble: PanelContainer) -> Dictionary:
	return make_mark(bubble, -1, Treatment.BUBBLE, bubble.get_global_rect(), clip_bounds(bubble))

func clip_bounds(control: Control) -> Rect2:
	if not control.is_visible_in_tree(): return Rect2()
	var rect := get_global_rect()
	var ancestor := control.get_parent()
	while ancestor is Control and rect.has_area():
		if ancestor.clip_contents: rect = rect.intersection(ancestor.get_global_rect())
		ancestor = ancestor.get_parent()
	return rect

func label_ink(label: Label) -> Rect2:
	var first := label.get_character_bounds(0)
	var last := label.get_character_bounds(label.text.length()-1)
	if not first.has_area(): return Rect2()
	if last.has_area(): first = first.merge(last)
	return Rect2(label.global_position + first.position, first.size).intersection(label.get_global_rect())

func component(control: Control, point := Vector2.INF) -> Dictionary:
	var bounds := control.get_global_rect()
	var clip := clip_bounds(control)
	if not bounds.intersects(clip): return {}
	if control is Button:
		return make_mark(control, -1, Treatment.BUTTON, bounds, clip)
	if control == workspace.editor or control == workspace.composer:
		return make_mark(control, -1, Treatment.COMPOSER, bounds, clip)
	var ink := Rect2()
	if control is Label and not control.text.is_empty(): ink = label_ink(control)
	if ink.has_area():
		return make_mark(control, -1, Treatment.MARKER, marker_bounds(ink), clip)
	var center := bounds.get_center()
	if point.is_finite() and (control is TextEdit or control is LineEdit or control == workspace.composer):
		center = point
	var diameter := clampf(minf(bounds.size.x,bounds.size.y)+10, 22, get_theme_constant("pointer_diameter", "Frisco"))
	return make_mark(control, -1, Treatment.HALO, Rect2(center-Vector2.ONE*diameter/2,Vector2.ONE*diameter),clip)

func line_bounds(text: RichTextLabel, n: int) -> Rect2:
	var style := text.get_theme_stylebox("normal")
	var origin := text.global_position + Vector2(style.get_margin(SIDE_LEFT), style.get_margin(SIDE_TOP)+text.get_line_offset(n))
	return Rect2(origin, Vector2(text.get_line_width(n), text.get_line_height(n)))

func marker_bounds(ink: Rect2) -> Rect2:
	# Allow the feather to extend beyond both ends without diluting a long line.
	return ink.grow_individual(7, 3, 7, 3)

func reading_mark(text: RichTextLabel, n: int) -> Dictionary:
	var line := line_bounds(text, n)
	if line.size.x <= 0: return {}
	# The line pitch includes the gap below the letters. Center the glow on ink.
	line.position.y += 2
	line.size.y = maxf(1, line.size.y - text.get_theme_constant("line_separation") - 2)
	return make_mark(text, n, Treatment.MARKER, marker_bounds(line), clip_bounds(text))

func make_mark(control: Control, line: int, look: Treatment, rect: Rect2, clip: Rect2) -> Dictionary:
	if not rect.intersects(clip): return {}
	return {"line": line, "owner": control.get_instance_id(), "look": look, "rect": rect, "clip": clip}

func draw_glow(rect: Rect2, uv: Rect2, clip: Rect2):
	var visible_rect := rect.intersection(clip)
	if not visible_rect.has_area(): return
	var origin := uv.position + (visible_rect.position-rect.position)/rect.size * uv.size
	var extent := visible_rect.size/rect.size * uv.size
	draw_texture_rect_region(glow, visible_rect, Rect2(origin*glow.get_size(),extent*glow.get_size()))

func draw_element(surface: Control, area: Rect2):
	surface.draw_style_box(outline, area.grow(3))

func draw_document_mark():
	if marker.get("look") == Treatment.ELEMENT:
		var local: Rect2 = marker.rect
		local.position -= workspace.main.global_position
		draw_element(workspace.main, local)

func _draw():
	if marker.is_empty() or marker.look == Treatment.ELEMENT: return
	if marker.has("lines"):
		for line_rect in marker.lines: draw_marker(line_rect)
	else: draw_marker(marker.rect)

func draw_marker(rect: Rect2):
	draw_set_transform(-global_position)
	if rect.size.x <= rect.size.y:
		draw_glow(rect, Rect2(0,0,1,1), marker.clip)
		return
	# Stretch the radial glow's center column along the text. Its rounded
	# ends keep the same falloff as the microphone at any line length.
	var cap := rect.size.y/2
	var middle := Rect2(rect.position+Vector2(cap,0), Vector2(rect.size.x-2*cap,rect.size.y))
	var column := 1.0/glow.get_width()
	draw_glow(Rect2(rect.position,Vector2(cap,rect.size.y)),Rect2(0,0,0.5,1),marker.clip)
	draw_glow(middle,Rect2(0.5-column/2,0,column,1),marker.clip)
	draw_glow(Rect2(middle.end.x,rect.position.y,cap,rect.size.y),Rect2(0.5,0,0.5,1),marker.clip)
