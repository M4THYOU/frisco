extends RefCounted

# Candidates are [owner instance ID, paragraph index]. Vector2i would truncate
# Godot's 64-bit IDs. An empty array represents whitespace.
const STALE_MS := 180
const SWITCH_MS := 65
const LINE_WINDOW_MS := 220
var active: Array = []
var challenger: Array = []
var since := 0
var last_sample := -1
var history: Array[Vector2i] = []
var line := -1

func reset():
	active = []
	challenger = []
	history.clear()
	last_sample = -1
	line = -1

func observe(key: Array, row: int, now: int, precise := false):
	if last_sample >= 0 and now - last_sample > STALE_MS: reset()
	if now <= last_sample: return
	last_sample = now
	if key != challenger:
		challenger = key
		since = now
	if key != active:
		if not precise and now - since < SWITCH_MS: return
		active = key
		history.clear()
		line = -1
	if row < 0: return
	history.append(Vector2i(now, row))
	while not history.is_empty() and now - history.front().x > LINE_WINDOW_MS:
		history.pop_front()
	var counts := {}
	for sample in history:
		counts[sample.y] = counts.get(sample.y, 0) + 1
	if counts.get(line, 0) * 2 <= history.size(): line = -1
	if history.size() >= 3 and now - history.front().x >= LINE_WINDOW_MS / 2.0:
		if counts[row] >= 0.8 * history.size(): line = row
