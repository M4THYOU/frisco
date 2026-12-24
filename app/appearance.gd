extends Theme

signal mode_changed
const FILE := "user://appearance.cfg"
# Each role lists its light and dark values, respectively.
const PALETTE := {
	"tab_rail": ["eae8e3","151514"], "tab_hover": ["dedbd4","363632"], "tab_divider": ["c8c4ba","4a4945"],
	"background": ["fbfaf8","212120"], "sidebar": ["f3f2ee","191918"],
	"card": ["ffffff","292928"], "line": ["dcd9d2","393936"],
	"hover": ["e7e5df","333330"], "bubble": ["efede7","343330"],
	"ink": ["282720","f1efea"], "muted": ["656158","aeaaa2"],
	"accent": ["985222","e4b68f"], "focus": ["95562b","ba805b"],
	"selection": ["c9dcf4","405887"], "thumb": ["aea99f","696963"],
	"send_hover": ["0000000e","ffffff17"], "send_pressed": ["0000001c","ffffff26"],
	"recording": ["b23f37","ed766a"],
	"success": ["247246","90ee90"], "scrim": ["24211c29","00000085"],
	"chat_wash": ["f5f6f7","17191c"],
	"chat_user": ["405675","bacde6"], "chat_reply": ["24272b","f0f1f3"],
	"chat_active": ["326ac3","83b3ff"], "chat_indicator": ["707883","979fa8"],
	"chat_muted": ["565f69","aeb6bf"],
	"chat_hover": ["d9d9d9d9","303030d9"],
	"chat_entry": ["ffffff92","38383874"],
	"chat_recent": ["f5f6f7d9","17191cd9"],
	"clear": ["00000000","00000000"]
}
var light := true
var motion := "system"
var system_reduced := false
var pointer_glow := GradientTexture2D.new()

func _init():
	var config := ConfigFile.new()
	if config.load(FILE) == OK:
		light = config.get_value("appearance", "mode", "light") != "dark"
		motion = config.get_value("appearance","motion","system")
	if OS.get_name()=="macOS":
		var output := []
		system_reduced = OS.execute("/usr/bin/defaults",["read","com.apple.universalaccess","reduceMotion"],output)==0 and output and output[0].strip_edges()=="1"
	for role in PALETTE: add_user_signal("paint_" + role)
	pointer_glow.fill = GradientTexture2D.FILL_RADIAL
	pointer_glow.fill_from = Vector2(0.5, 0.5)
	pointer_glow.fill_to = Vector2(1, 0.5)
	set_icon("pointer_glow", "Frisco", pointer_glow)
	set_constant("pointer_diameter", "Frisco", 48)
	set_type_variation("MutedLabel", "Label")
	set_type_variation("AccentLabel", "Label")
	set_type_variation("UserSpeaker","Label")
	set_type_variation("AssistantMessage", "RichTextLabel")
	set_type_variation("UserMessage","RichTextLabel")
	set_type_variation("MutedRichText", "RichTextLabel")
	set_type_variation("TraceButton", "Button")
	apply_colors()

func choose(use_light: bool):
	if light == use_light: return
	light = use_light
	apply_colors()
	save_appearance()

func choose_motion(value: String):
	motion = value
	save_appearance()
	mode_changed.emit()

func reduced() -> bool:
	return motion=="off" or (motion=="system" and system_reduced)

func save_appearance():
	var config := ConfigFile.new()
	config.set_value("appearance","motion",motion)
	config.set_value("appearance", "mode", "light" if light else "dark")
	if config.save(FILE) != OK: push_warning("Could not save the Frisco appearance preference.")

func color(role: StringName) -> Color:
	return Color(PALETTE[role][0 if light else 1])

# Connect native resource/node setters so existing controls repaint in place.
# Godot removes the signal connection when its target is freed.
func paint(role: StringName, setter: Callable):
	setter.call(color(role))
	connect("paint_" + role, setter)

func update_pointer_glow():
	var copper := color("accent")
	var gradient := Gradient.new()
	gradient.offsets = PackedFloat32Array([0, 0.48, 1])
	gradient.colors = PackedColorArray([Color(copper, 0.30), Color(copper, 0.16), Color(copper, 0)])
	pointer_glow.gradient = gradient

func apply_colors():
	update_pointer_glow()
	for role in PALETTE:
		set_color(role, "Frisco", color(role))
		emit_signal("paint_" + role, color(role))
	for type in ["Label","Button","OptionButton","PopupMenu","TooltipLabel","TextEdit","LineEdit"]:
		for key in ["font_color","font_hover_color","font_focus_color","font_pressed_color","font_hover_pressed_color"]:
			set_color(key,type,color("ink"))
		set_color("font_disabled_color",type,color("muted"))
	set_color("font_color","MutedLabel",color("muted"))
	set_color("font_color","AccentLabel",color("accent"))
	set_color("font_color","UserSpeaker",color("chat_active"))
	set_color("font_color","TraceButton",color("chat_muted"))
	set_color("default_color","RichTextLabel",color("ink"))
	set_color("default_color","UserMessage",color("chat_user"))
	set_color("default_color","AssistantMessage",color("chat_reply"))
	set_color("default_color","MutedRichText",color("chat_muted"))
	for type in ["TextEdit","LineEdit","RichTextLabel"]:
		set_color("selection_color",type,color("selection"))
		set_color("font_selected_color",type,color("ink"))
		set_color("font_placeholder_color",type,color("muted"))
		set_color("caret_color",type,color("ink"))
	set_constant("modulate_arrow","OptionButton",1)
	RenderingServer.set_default_clear_color(color("background"))
	mode_changed.emit()
