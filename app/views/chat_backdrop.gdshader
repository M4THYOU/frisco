shader_type canvas_item;
#include "res://views/chat_edges.gdshaderinc"
uniform sampler2D page : hint_screen_texture, repeat_disable, filter_linear_mipmap;

// Soften the page just enough that overlapping words don't compete with chat.
void fragment() {
	vec3 behind = textureLod(page, SCREEN_UV, 3.0).rgb;
	COLOR = vec4(mix(behind, COLOR.rgb, 0.78), COLOR.a * coverage(local_pos, panel_size, tail));
}
